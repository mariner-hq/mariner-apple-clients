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

    func install(url: URL, headers: [String: String])
    func clearItem()
    func play()
    func pause()
    func seek(toSeconds seconds: Double) async
    func seekNow(toSeconds seconds: Double)
    func setVolume(_ volume: Float)
    func setPlaybackRate(_ rate: Double)
    func applyPlaybackQualityPreference(_ cap: PlaybackQualityCap?)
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
}

/// Production `PlaybackPlayer` backed by AVFoundation and the shared
/// observation bridge.
@MainActor
public final class AVPlaybackPlayer: PlaybackPlayer {
    public var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    private let bridge = PlayerObservationBridge()
    private let player = AVPlayer()
    private var preferredRate: Double = 1

    private let includesFailureDetails: Bool

    public init() { includesFailureDetails = true }

    /// AVFoundation diagnostics can contain file paths and private media URLs.
    /// Viewer-facing engines provide their own localized fallback for nil.
    public init(includesFailureDetails: Bool) {
        self.includesFailureDetails = includesFailureDetails
    }

    public var avPlayer: AVPlayer { player }
    public var playbackRate: Double { preferredRate }
    public var supportsPlaybackRate: Bool { true }
    public var supportsPlaybackQualityPreference: Bool { true }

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
        let asset = PlaybackAssetFactory.makeAsset(url: url, headers: headers)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.defaultRate = Float(preferredRate)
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

    public func assetDurationSeconds(for url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let seconds = try? await asset.load(.duration).seconds,
              seconds.isFinite,
              seconds > 0
        else { return nil }
        return seconds
    }
}
