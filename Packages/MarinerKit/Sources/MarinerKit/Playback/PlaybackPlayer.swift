import AVFoundation
import Foundation

public enum PlaybackPlayerItemStatus: Equatable, Sendable {
    case unknown
    case readyToPlay
    case failed
}

public enum PlaybackPlayerTimeControlStatus: Equatable, Sendable {
    case paused
    case waitingToPlay
    case playing
}

/// Normalized player events emitted by the AVFoundation boundary.
public enum PlaybackPlayerEvent: Equatable, Sendable {
    case itemStatus(PlaybackPlayerItemStatus, message: String?)
    case playbackFailed(message: String?)
    case reachedEnd
    case timeControl(PlaybackPlayerTimeControlStatus)
    case timeMoved(Double)
}

/// Solo AVPlayer playback speeds offered by the player controls. Party
/// playback stays at normal speed and never exposes these choices.
public enum PlaybackSpeed: Sendable {
    public static let choices: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    public static let range: ClosedRange<Double> = 0.5...2

    public static func isValid(_ rate: Double) -> Bool {
        rate.isFinite && range.contains(rate)
    }
}

/// Injectable playback boundary so engines can be driven by a fake player in
/// tests without loading real media.
@MainActor
public protocol PlaybackPlayer: AnyObject {
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)? { get set }
    var currentTimeSeconds: Double { get }
    var itemDurationSeconds: Double { get }
    var hasItem: Bool { get }
    var isExternalPlaybackAllowed: Bool { get set }
    var supportsPlaybackRate: Bool { get }
    var supportsPlaybackQualityPreference: Bool { get }
    var supportsAudioTrackSelection: Bool { get }

    func install(url: URL, headers: [String: String])
    func clearItem()
    func play()
    func pause()
    func seek(toSeconds seconds: Double) async
    func seekNow(toSeconds seconds: Double)
    func setVolume(_ volume: Float)
    func setPlaybackRate(_ rate: Double)
    func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?)
    func loadAudioOptions() async -> PlaybackAudioSelection?
    func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome
    func assetDurationSeconds(for url: URL) async -> Double?
}

public extension PlaybackPlayer {
    /// Existing third-party conformers keep normal speed and never advertise
    /// the speed controls through the no-op default.
    var supportsPlaybackRate: Bool { false }
    func setPlaybackRate(_ rate: Double) {}

    /// Existing third-party conformers do not advertise quality preferences,
    /// and the engine never calls the no-op setter when this is false.
    var supportsPlaybackQualityPreference: Bool { false }
    func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?) {}

    /// Existing third-party conformers do not expose native audible options,
    /// so the engine never loads or applies audio selections through them.
    var supportsAudioTrackSelection: Bool { false }
    func loadAudioOptions() async -> PlaybackAudioSelection? { nil }
    func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome { .unavailable }
}

/// Production `PlaybackPlayer` backed by AVFoundation and the shared
/// observation bridge.
@MainActor
public final class AVPlaybackPlayer: PlaybackPlayer {
    public var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    private let bridge = PlayerObservationBridge()
    private let player = AVPlayer()
    private var preferredRate: Double = 1
    private var audioLoadGeneration = 0
    private var audioItem: AVPlayerItem?
    private var audioGroup: AVMediaSelectionGroup?
    private var audioOptions: [PlaybackAudioOption] = []
    private var audioOptionsByID: [String: AVMediaSelectionOption] = [:]

    public init() {}

    public var avPlayer: AVPlayer { player }
    public var playbackRate: Double { preferredRate }
    public var supportsPlaybackRate: Bool { true }
    public var supportsPlaybackQualityPreference: Bool { true }
    public var supportsAudioTrackSelection: Bool { true }

    public var currentTimeSeconds: Double {
        player.currentTime().seconds
    }

    public var itemDurationSeconds: Double {
        player.currentItem?.duration.seconds ?? 0
    }

    public var hasItem: Bool {
        player.currentItem != nil
    }

    public var isExternalPlaybackAllowed: Bool {
        get { player.allowsExternalPlayback }
        set { player.allowsExternalPlayback = newValue }
    }

    public func install(url: URL, headers: [String: String]) {
        bridge.invalidate()
        player.pause()
        resetAudioSelection()
        let asset = PlaybackAssetFactory.makeAsset(url: url, headers: headers)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.defaultRate = Float(preferredRate)
        // Queued observer callbacks must retain this installation's handler,
        // never look up the replacement item's handler when they run.
        let emit = eventHandler
        bridge.observeItem(
            item,
            onStatus: { status, message in
                let mapped: PlaybackPlayerItemStatus
                switch status {
                case .unknown:
                    mapped = .unknown
                case .readyToPlay:
                    mapped = .readyToPlay
                case .failed:
                    mapped = .failed
                @unknown default:
                    mapped = .unknown
                }
                emit?(.itemStatus(mapped, message: message))
            },
            onEnd: {
                emit?(.reachedEnd)
            },
            onFailure: { message in
                emit?(.playbackFailed(message: message))
            }
        )
        bridge.observePlayer(
            player,
            onTimeControl: { status in
                let mapped: PlaybackPlayerTimeControlStatus
                switch status {
                case .paused:
                    mapped = .paused
                case .waitingToPlayAtSpecifiedRate:
                    mapped = .waitingToPlay
                case .playing:
                    mapped = .playing
                @unknown default:
                    mapped = .paused
                }
                emit?(.timeControl(mapped))
            },
            onTime: { seconds in
                emit?(.timeMoved(seconds))
            }
        )
    }

    public func clearItem() {
        bridge.invalidate()
        player.pause()
        resetAudioSelection()
        player.replaceCurrentItem(with: nil)
    }

    public func play() {
        player.defaultRate = Float(preferredRate)
        player.play()
    }

    public func pause() {
        player.pause()
    }

    public func seek(toSeconds seconds: Double) async {
        await player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    public func seekNow(toSeconds seconds: Double) {
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    public func setVolume(_ volume: Float) {
        player.volume = volume
    }

    public func setPlaybackRate(_ rate: Double) {
        guard PlaybackSpeed.isValid(rate) else { return }
        preferredRate = rate
        player.defaultRate = Float(rate)
        if player.rate != 0 {
            player.rate = Float(rate)
        }
    }

    public func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?) {
        guard let item = player.currentItem else { return }
        if let cap {
            item.preferredMaximumResolution = CGSize(
                width: cap.maxWidth,
                height: cap.maxHeight
            )
            item.preferredPeakBitRate = cap.peakBitRate
        } else {
            item.preferredMaximumResolution = .zero
            item.preferredPeakBitRate = 0
        }
    }

    public func loadAudioOptions() async -> PlaybackAudioSelection? {
        guard let item = player.currentItem else { return nil }
        let generation = audioLoadGeneration
        let asset = item.asset
        let loadedGroup: AVMediaSelectionGroup?
        do {
            loadedGroup = try await asset.loadMediaSelectionGroup(for: .audible)
        } catch {
            return nil
        }
        guard generation == audioLoadGeneration, player.currentItem === item else {
            return nil
        }
        guard let group = loadedGroup else {
            audioItem = item
            audioGroup = nil
            audioOptions = []
            audioOptionsByID = [:]
            return .empty
        }

        let defaultOption = group.defaultOption
        var options: [PlaybackAudioOption] = []
        var optionsByID: [String: AVMediaSelectionOption] = [:]
        let displayLocale = AppLanguage.locale.foundationLocale
        for mediaOption in group.options {
            guard mediaOption.isPlayable,
                  mediaOption.hasMediaCharacteristic(.audible)
            else { continue }
            let id = Self.optionID(for: mediaOption)
            guard optionsByID[id] == nil else { continue }
            let languageTag = mediaOption.extendedLanguageTag?.trimmedNonEmpty
                ?? mediaOption.locale?.identifier.trimmedNonEmpty
            let languageCode = Self.normalizedLanguageCode(
                extendedLanguageTag: mediaOption.extendedLanguageTag,
                locale: mediaOption.locale
            )
            let isDefault = defaultOption.map { Self.optionsMatch($0, mediaOption) } ?? false
            let option = PlaybackAudioOption(
                id: id,
                displayName: mediaOption.displayName(with: displayLocale),
                languageCode: languageCode,
                languageTag: languageTag,
                isAudioDescription: mediaOption.hasMediaCharacteristic(.describesVideoForAccessibility),
                isOriginal: mediaOption.hasMediaCharacteristic(.isOriginalContent),
                isDefault: isDefault
            )
            optionsByID[id] = mediaOption
            options.append(option)
        }

        audioItem = item
        audioGroup = group
        audioOptions = options
        audioOptionsByID = optionsByID
        let effective = item.currentMediaSelection.selectedMediaOption(in: group)
        return selectionSnapshot(selected: effective)
    }

    public func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome {
        guard let item = player.currentItem,
              let audioItem, item === audioItem,
              let group = audioGroup,
              let requested = audioOptionsByID[id]
        else { return .unavailable }
        item.select(requested, in: group)
        let effective = item.currentMediaSelection.selectedMediaOption(in: group)
        let snapshot = selectionSnapshot(selected: effective)
        guard let effective,
              Self.optionsMatch(effective, requested),
              snapshot.selectedOptionID == id
        else {
            return .notApplied(snapshot)
        }
        return .applied(snapshot)
    }

    public func assetDurationSeconds(for url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let seconds = try? await asset.load(.duration).seconds,
              seconds.isFinite,
              seconds > 0
        else { return nil }
        return seconds
    }

    private func resetAudioSelection() {
        audioLoadGeneration += 1
        audioItem = nil
        audioGroup = nil
        audioOptions = []
        audioOptionsByID = [:]
    }

    private func selectionSnapshot(selected: AVMediaSelectionOption?) -> PlaybackAudioSelection {
        let selectedID = selected.flatMap { optionID(matching: $0) }
        return PlaybackAudioSelection(options: audioOptions, selectedOptionID: selectedID)
    }

    private func optionID(matching option: AVMediaSelectionOption) -> String? {
        for (id, candidate) in audioOptionsByID where Self.optionsMatch(option, candidate) {
            return id
        }
        return nil
    }

    private static func optionsMatch(
        _ lhs: AVMediaSelectionOption,
        _ rhs: AVMediaSelectionOption
    ) -> Bool {
        if lhs === rhs { return true }
        guard let lhsObject = lhs.propertyList() as? NSObject,
              let rhsObject = rhs.propertyList() as? NSObject
        else { return false }
        return lhsObject.isEqual(rhsObject)
    }

    private static func optionID(for option: AVMediaSelectionOption) -> String {
        let propertyList = option.propertyList()
        if PropertyListSerialization.propertyList(propertyList, isValidFor: .binary),
           let data = try? PropertyListSerialization.data(
               fromPropertyList: propertyList,
               format: .binary,
               options: 0
           ) {
            return data.base64EncodedString()
        }
        let tag = option.extendedLanguageTag ?? option.locale?.identifier ?? ""
        let name = option.displayName(with: AppLanguage.locale.foundationLocale)
        return "\(option.mediaType.rawValue)|\(tag)|\(name)"
    }

    private static func normalizedLanguageCode(
        extendedLanguageTag: String?,
        locale: Locale?
    ) -> String? {
        let raw = extendedLanguageTag?.trimmedNonEmpty ?? locale?.identifier.trimmedNonEmpty
        guard let raw else { return nil }
        guard let code = Locale(identifier: raw).language.languageCode?.identifier
            .trimmedNonEmpty?
            .lowercased()
        else { return nil }
        let unreliable: Set<String> = ["und", "mul", "zxx", "mis"]
        return unreliable.contains(code) ? nil : code
    }
}
