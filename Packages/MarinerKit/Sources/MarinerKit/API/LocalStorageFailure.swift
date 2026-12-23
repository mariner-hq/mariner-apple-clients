import Foundation

/// Classifies local filesystem failures into path-free typed device errors.
/// Server responses, transport errors, cancellation, caller-authored errors
/// and already-typed Mariner errors are never reclassified.
enum LocalStorageFailure {
    private static let maxDepth = 4

    static func classify(_ error: Error) -> DownloadTransferError? {
        if error is CancellationError { return nil }
        if let failure = error as? DownloadTransferError { return failure }
        if error is MarinerError || error is URLError { return nil }
        let cocoa = error as NSError
        if cocoa.domain == NSURLErrorDomain { return nil }
        return classify(cocoa, depth: 0)
    }

    /// Preserves typed, server and cancellation errors while turning known
    /// local filesystem failures into a typed device error.
    static func mapStaging(_ error: Error) -> Error {
        if let failure = error as? MarinerError { return failure }
        if let failure = error as? DownloadTransferError { return failure }
        if error is CancellationError { return error }
        if let classified = classify(error) { return classified }
        return MarinerError.invalidResponse
    }

    /// For local-only storage operations, keeps explicit Mariner validation
    /// and cancellation while classifying anything else as a device failure
    /// instead of exposing a raw filesystem error.
    static func mapLocal(_ error: Error) -> Error {
        if let failure = error as? MarinerError { return failure }
        if let failure = error as? DownloadTransferError { return failure }
        if error is CancellationError { return error }
        return classify(error) ?? DownloadTransferError.localStorageFailed
    }

    private static func classify(_ error: NSError, depth: Int) -> DownloadTransferError? {
        guard depth < maxDepth else { return nil }
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        switch error.domain {
        case NSCocoaErrorDomain:
            if error.code == NSFileWriteOutOfSpaceError { return .storageFull }
            if let underlying, let classified = classify(underlying, depth: depth + 1) {
                return classified
            }
            return isLocalCocoaFailure(error.code) ? .localStorageFailed : nil
        case NSPOSIXErrorDomain:
            return classifyPOSIX(error.code)
        default:
            guard let underlying else { return nil }
            return classify(underlying, depth: depth + 1)
        }
    }

    private static func isLocalCocoaFailure(_ code: Int) -> Bool {
        if (512..<768).contains(code) { return true }
        return code == NSFileReadNoPermissionError || code == NSFileReadUnknownError
    }

    private static func classifyPOSIX(_ code: Int) -> DownloadTransferError? {
        switch code {
        case Int(ENOSPC), Int(EDQUOT):
            return .storageFull
        case Int(EACCES), Int(EPERM), Int(EROFS), Int(EIO), Int(EFBIG),
             Int(ENOMEM), Int(EMFILE), Int(ENFILE), Int(ESTALE):
            return .localStorageFailed
        default:
            return nil
        }
    }
}
