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
    case audioSelectionChanged(PlaybackAudioSelection)
    case audioSelectionApplyFailed(PlaybackAudioSelection)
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

public enum PlaybackSeekability: Equatable, Sendable {
    case none
    case nominal
    case speculative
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
    func isPlayerTimeSeekable(_ seconds: Double) -> Bool
    func nativeSeekability(for seconds: Double) -> PlaybackSeekability
    func seekAndReportCompletion(toSeconds seconds: Double) async -> Bool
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

    /// Existing conformers that can seek their whole installed item keep the
    /// previous native seek behavior.
    func isPlayerTimeSeekable(_ seconds: Double) -> Bool { true }

    /// Legacy conformers map their existing nominal predicate into one
    /// classification snapshot; they never report speculative seekability.
    func nativeSeekability(for seconds: Double) -> PlaybackSeekability {
        isPlayerTimeSeekable(seconds) ? .nominal : .none
    }

    /// Existing conformers only report completion for their implicit success;
    /// AVPlaybackPlayer reports AVPlayer's finished flag.
    func seekAndReportCompletion(toSeconds seconds: Double) async -> Bool {
        await seek(toSeconds: seconds)
        return true
    }
}

/// Production `PlaybackPlayer` backed by AVFoundation and the shared
/// observation bridge.
@MainActor
public final class AVPlaybackPlayer: PlaybackPlayer {
    private struct LoadedAudioOption {
        let model: PlaybackAudioOption
        let option: AVMediaSelectionOption
    }

    private static let audioSelectionSettleTimeout = Duration.seconds(2)

    public var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    private let bridge = PlayerObservationBridge()
    private let player: AVPlayer
    private var preferredRate: Double = 1
    private var audioLoadGeneration = 0
    private var audioItem: AVPlayerItem?
    private var audioGroup: AVMediaSelectionGroup?
    private var audioOptions: [LoadedAudioOption] = []
    private var audioOptionsByID: [String: AVMediaSelectionOption] = [:]
    private var audioSelection = PlaybackAudioSelection.empty
    private var pendingAudioSelectionID: String?
    private var pendingAudioTimeout: Task<Void, Never>?
    private var pendingSeekOperation: NativeSeekOperation?
    private var nextSeekOperationID = 0

    private let includesFailureDetails: Bool

    public init() {
        self.player = AVPlayer()
        self.includesFailureDetails = true
    }

    /// AVFoundation diagnostics can contain file paths and private media URLs.
    /// Viewer-facing engines provide their own localized fallback for nil.
    public init(includesFailureDetails: Bool) {
        self.player = AVPlayer()
        self.includesFailureDetails = includesFailureDetails
    }

    init(player: AVPlayer, includesFailureDetails: Bool) {
        self.player = player
        self.includesFailureDetails = includesFailureDetails
    }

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
        retirePendingSeekOperation()
        bridge.invalidate()
        player.pause()
        resetAudioSelection()
        let asset = PlaybackAssetFactory.makeAsset(url: url, headers: headers)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.defaultRate = Float(preferredRate)
        let audioGeneration = audioLoadGeneration
        // Queued observer callbacks must retain this installation's handler,
        // never look up the replacement item's handler when they run.
        let emit = eventHandler
        let includesFailureDetails = self.includesFailureDetails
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
                emit?(.itemStatus(mapped, message: includesFailureDetails ? message : nil))
            },
            onEnd: {
                emit?(.reachedEnd)
            },
            onFailure: { message in
                emit?(.playbackFailed(message: includesFailureDetails ? message : nil))
            },
            onMediaSelectionChange: { [weak self] in
                self?.mediaSelectionDidChange(
                    expectedItem: item,
                    expectedGeneration: audioGeneration,
                    emit: emit
                )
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
        retirePendingSeekOperation()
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
        _ = await seekAndReportCompletion(toSeconds: seconds)
    }

    public func seekNow(toSeconds seconds: Double) {
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    /// Margin kept away from the speculative live-edge frontier. AVPlayer's
    /// live seekable range holds back three target durations, but seeking
    /// closer than two target durations to the loaded edge can complete while
    /// leaving playback waiting to minimize stalls. The same margin also stays
    /// clear of an advertised loaded edge that can precede decodable media.
    static let bufferedSeekSafetyMargin: Double = 0.5

    enum NativeSeekability: Equatable, Sendable {
        case none
        case nominal
        case speculative

        var playbackSeekability: PlaybackSeekability {
            switch self {
            case .none: .none
            case .nominal: .nominal
            case .speculative: .speculative
            }
        }
    }

    /// The public predicate stays nominal only: AVPlayer's advertised
    /// seekable ranges. Speculative loaded-only targets are exposed separately
    /// through `nativeSeekability(for:)` so one snapshot drives engine planning.
    /// Direct and offline assets keep their existing seekable behavior.
    public func isPlayerTimeSeekable(_ seconds: Double) -> Bool {
        nativeSeekability(for: seconds) == .nominal
    }

    public func nativeSeekability(for seconds: Double) -> PlaybackSeekability {
        guard let item = player.currentItem else { return .none }
        return Self.nativeSeekability(
            seconds: seconds,
            seekableRanges: item.seekableTimeRanges,
            loadedRanges: item.loadedTimeRanges
        ).playbackSeekability
    }

    static func nativeSeekability(
        seconds: Double,
        seekableRanges: [NSValue],
        loadedRanges: [NSValue]
    ) -> NativeSeekability {
        guard seconds.isFinite, seconds >= 0 else { return .none }
        let tolerance = 0.001
        let seekable = validRanges(seekableRanges)
        if seekable.contains(where: { contains(seconds, in: $0, upperTolerance: tolerance, tolerance: tolerance) }) {
            return .nominal
        }
        let positiveSeekable = seekable.filter { $0.end - $0.start > tolerance }
        guard let nominalUpper = positiveSeekable.map(\.end).max(), nominalUpper > tolerance else {
            return .none
        }
        guard seconds > nominalUpper + tolerance else { return .none }

        let loaded = validRanges(loadedRanges).sorted { $0.start < $1.start }
        var reach = nominalUpper
        for range in loaded {
            if range.start > reach + tolerance { break }
            if range.end > reach { reach = range.end }
        }
        guard reach > nominalUpper + tolerance else { return .none }
        guard seconds <= reach - Self.bufferedSeekSafetyMargin else { return .none }

        let targetDurationEstimate = (reach - nominalUpper) / 3
        let speculativeUpper = nominalUpper
            + targetDurationEstimate
            - Self.bufferedSeekSafetyMargin
        guard seconds <= speculativeUpper else { return .none }
        return .speculative
    }

    private struct TimeRange {
        let start: Double
        let end: Double
    }

    private static func validRanges(_ values: [NSValue]) -> [TimeRange] {
        values.compactMap { value in
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = CMTimeRangeGetEnd(range).seconds
            guard start.isFinite, end.isFinite, end >= start else { return nil }
            return TimeRange(start: start, end: end)
        }
    }

    private static func contains(
        _ seconds: Double,
        in range: TimeRange,
        upperTolerance: Double,
        tolerance: Double
    ) -> Bool {
        seconds >= range.start - tolerance
            && seconds <= range.end + upperTolerance
    }

    public func seekAndReportCompletion(toSeconds seconds: Double) async -> Bool {
        guard seconds.isFinite, seconds >= 0, !Task.isCancelled else { return false }
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        retirePendingSeekOperation()
        nextSeekOperationID &+= 1
        let operation = NativeSeekOperation(
            id: nextSeekOperationID,
            item: player.currentItem,
            completion: NativeSeekCompletion()
        )
        pendingSeekOperation = operation
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                operation.completion.install(continuation)
                guard !Task.isCancelled else {
                    cancelOwnedPendingSeek(operation, cancelPendingSeeks: false)
                    return
                }
                player.seek(
                    to: time,
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                ) { [weak self] finished in
                    operation.completion.finish(finished)
                    Task { @MainActor [weak self] in
                        self?.clearPendingSeekOperation(operation)
                    }
                }
                if Task.isCancelled {
                    cancelOwnedPendingSeek(operation)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelOwnedPendingSeek(operation)
            }
        }
    }

    private func retirePendingSeekOperation() {
        guard let pending = pendingSeekOperation else { return }
        pendingSeekOperation = nil
        if !pending.completion.isFinished,
           let item = pending.item,
           player.currentItem === item {
            item.cancelPendingSeeks()
        }
        pending.completion.finish(false)
    }

    private func clearPendingSeekOperation(_ operation: NativeSeekOperation) {
        if pendingSeekOperation === operation {
            pendingSeekOperation = nil
        }
    }

    private func cancelOwnedPendingSeek(
        _ operation: NativeSeekOperation,
        cancelPendingSeeks: Bool = true
    ) {
        guard pendingSeekOperation === operation else {
            operation.completion.finish(false)
            return
        }
        pendingSeekOperation = nil
        if cancelPendingSeeks,
           !operation.completion.isFinished,
           let item = operation.item,
           player.currentItem === item {
            item.cancelPendingSeeks()
        }
        operation.completion.finish(false)
    }

    public func setVolume(_ volume: Float) {
        player.volume = volume
    }

    public func setPlaybackRate(_ rate: Double) {
        guard PlaybackSpeed.isValid(rate) else { return }
        preferredRate = rate
        player.defaultRate = Float(rate)
        // Keep the existing zero-rate guard so a lagging status cannot start a
        // paused player. If the rate is transiently nonzero while already
        // paused, clear it instead of applying the new rate.
        guard player.rate != 0 else { return }
        if player.timeControlStatus == .paused {
            player.rate = 0
            return
        }
        player.rate = Float(rate)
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
        clearPendingAudioSelection()
        guard let group = loadedGroup else {
            audioItem = item
            audioGroup = nil
            audioOptions = []
            audioOptionsByID = [:]
            audioSelection = .empty
            return .empty
        }

        let defaultOption = group.defaultOption
        var loadedOptions: [LoadedAudioOption] = []
        var optionsByID: [String: AVMediaSelectionOption] = [:]
        let displayLocale = AppLanguage.locale.foundationLocale
        for mediaOption in group.options {
            guard mediaOption.isPlayable,
                  mediaOption.hasMediaCharacteristic(.audible)
            else { continue }
            let id = UUID().uuidString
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
            loadedOptions.append(LoadedAudioOption(model: option, option: mediaOption))
        }

        audioItem = item
        audioGroup = group
        audioOptions = loadedOptions
        audioOptionsByID = optionsByID
        let effective = item.currentMediaSelection.selectedMediaOption(in: group)
        let snapshot = selectionSnapshot(selected: effective)
        audioSelection = snapshot
        return snapshot
    }

    public func selectAudioOption(_ id: String) -> PlaybackAudioApplyOutcome {
        guard let item = player.currentItem,
              let audioItem, item === audioItem,
              let group = audioGroup,
              let requested = audioOptionsByID[id]
        else { return .unavailable }
        clearPendingAudioSelection()
        item.select(requested, in: group)
        let effective = item.currentMediaSelection.selectedMediaOption(in: group)
        let snapshot = selectionSnapshot(selected: effective)
        audioSelection = snapshot
        guard let effective,
              Self.optionsMatch(effective, requested),
              snapshot.selectedOptionID == id
        else {
            pendingAudioSelectionID = id
            scheduleAudioSelectionTimeout(
                id: id,
                generation: audioLoadGeneration,
                emit: eventHandler
            )
            return .pending(snapshot)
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
        clearPendingAudioSelection()
        audioItem = nil
        audioGroup = nil
        audioOptions = []
        audioOptionsByID = [:]
        audioSelection = .empty
    }

    private func clearPendingAudioSelection() {
        pendingAudioSelectionID = nil
        pendingAudioTimeout?.cancel()
        pendingAudioTimeout = nil
    }

    private func mediaSelectionDidChange(
        expectedItem: AVPlayerItem,
        expectedGeneration: Int,
        emit: (@MainActor (PlaybackPlayerEvent) -> Void)?
    ) {
        guard audioLoadGeneration == expectedGeneration,
              player.currentItem === expectedItem,
              audioItem === expectedItem,
              let group = audioGroup
        else { return }
        let effective = expectedItem.currentMediaSelection.selectedMediaOption(in: group)
        let snapshot = selectionSnapshot(selected: effective)
        if let pendingID = pendingAudioSelectionID {
            if snapshot.selectedOptionID == pendingID {
                clearPendingAudioSelection()
                publishAudioSelection(snapshot, failed: false, emit: emit)
            } else if snapshot != audioSelection {
                clearPendingAudioSelection()
                publishAudioSelection(snapshot, failed: true, emit: emit)
            }
        } else if snapshot != audioSelection {
            publishAudioSelection(snapshot, failed: false, emit: emit)
        }
    }

    private func scheduleAudioSelectionTimeout(
        id: String,
        generation: Int,
        emit: (@MainActor (PlaybackPlayerEvent) -> Void)?
    ) {
        pendingAudioTimeout?.cancel()
        pendingAudioTimeout = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.audioSelectionSettleTimeout)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.audioSelectionTimedOut(id: id, generation: generation, emit: emit)
        }
    }

    private func audioSelectionTimedOut(
        id: String,
        generation: Int,
        emit: (@MainActor (PlaybackPlayerEvent) -> Void)?
    ) {
        guard audioLoadGeneration == generation,
              pendingAudioSelectionID == id,
              let item = player.currentItem,
              let audioItem, item === audioItem,
              let group = audioGroup
        else { return }
        let effective = item.currentMediaSelection.selectedMediaOption(in: group)
        let snapshot = selectionSnapshot(selected: effective)
        clearPendingAudioSelection()
        if snapshot.selectedOptionID == id {
            publishAudioSelection(snapshot, failed: false, emit: emit)
        } else {
            publishAudioSelection(snapshot, failed: true, emit: emit)
        }
    }

    private func publishAudioSelection(
        _ snapshot: PlaybackAudioSelection,
        failed: Bool,
        emit: (@MainActor (PlaybackPlayerEvent) -> Void)?
    ) {
        audioSelection = snapshot
        emit?(failed ? .audioSelectionApplyFailed(snapshot) : .audioSelectionChanged(snapshot))
    }

    private func selectionSnapshot(selected: AVMediaSelectionOption?) -> PlaybackAudioSelection {
        let selectedID = selected.flatMap { optionID(matching: $0) }
        return PlaybackAudioSelection(
            options: audioOptions.map(\.model),
            selectedOptionID: selectedID
        )
    }

    private func optionID(matching option: AVMediaSelectionOption) -> String? {
        for entry in audioOptions where Self.optionsMatch(entry.option, option) {
            return entry.model.id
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
