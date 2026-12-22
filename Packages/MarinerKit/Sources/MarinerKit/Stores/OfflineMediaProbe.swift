import AVFoundation
import Foundation

/// Shared off-main probe for local offline media playability.
///
/// The probe stays independent of download and playback orchestration so any
/// feature can ask whether one local file is playable without knowing about
/// stores or global caches. Missing, empty, corrupt or unsupported files
/// return false; cancellation, permission and transient system failures
/// propagate so callers can retry instead of recording a permanent verdict.
actor OfflineMediaProbe {
    static let shared = OfflineMediaProbe()

    private init() {}

    func isPlayable(_ url: URL) async throws -> Bool {
        try Task.checkCancellation()
        guard url.isFileURL else { return false }
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        } catch {
            if Task.isCancelled || Self.isCancellation(error) { throw CancellationError() }
            if Self.isPermanentUnavailability(error) { return false }
            throw error
        }
        try Task.checkCancellation()
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            return false
        }
        let asset = AVURLAsset(url: url)
        do {
            let playable = try await asset.load(.isPlayable)
            try Task.checkCancellation()
            return playable
        } catch {
            if Task.isCancelled || Self.isCancellation(error) { throw CancellationError() }
            if Self.isPermanentUnavailability(error) { return false }
            throw error
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let avError = error as? AVError, avError.code == .operationCancelled {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain
            && nsError.code == URLError.cancelled.rawValue
    }

    /// Only errors that prove the file is absent, malformed or unplayable are
    /// permanent. Permission, file protection and unknown system errors stay
    /// transient so a later retry can recover.
    static func isPermanentUnavailability(_ error: Error) -> Bool {
        if let avError = error as? AVError {
            switch avError.code {
            case .fileFormatNotRecognized, .fileFailedToParse, .failedToLoadMediaData,
                 .decodeFailed, .undecodableMediaData, .invalidSourceMedia,
                 .noLongerPlayable, .incompatibleAsset, .formatUnsupported,
                 .noSourceTrack, .decoderNotFound, .contentIsProtected,
                 .contentIsNotAuthorized, .contentIsUnavailable,
                 .fileTypeDoesNotSupportSampleReferences:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError,
                 NSFileReadCorruptFileError:
                return true
            default:
                return false
            }
        }
        if nsError.domain == NSPOSIXErrorDomain, let code = Int32(exactly: nsError.code) {
            switch code {
            case ENOENT, ENOTDIR:
                return true
            default:
                return false
            }
        }
        if nsError.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: nsError.code) {
            case .fileDoesNotExist, .badURL, .unsupportedURL:
                return true
            default:
                return false
            }
        }
        return false
    }
}
