import Foundation
import Observation

/// Loads download options plus the subtitle tracks and verified technical
/// summary that shape the dialog. Also owns the authenticated original-file
/// staging transfer so cancellation and temporary-file cleanup stay out of
/// views.
@MainActor
@Observable
public final class DownloadOptionsStore {
    public private(set) var options: DownloadOptions?
    public private(set) var tracks: [SubtitleTrack] = []
    public private(set) var technicalInfo: TechnicalInfo?
    /// Fallback display title when the presenting view could not supply one.
    /// Read-only metadata from the item endpoint; absent on older failures.
    public private(set) var itemTitle: String?
    public private(set) var tracksErrorMessage: String?
    public private(set) var isLoadingTracks = false
    public private(set) var originalFileURL: URL?
    public private(set) var isDownloadingOriginal = false
    public private(set) var originalErrorMessage: String?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    @ObservationIgnored private var loadToken: UUID?
    @ObservationIgnored private var originalToken: UUID?
    @ObservationIgnored private var originalTask: Task<Void, Never>?

    public init() {}

    public func load(
        itemId: String,
        client: MarinerClient,
        includeTitle: Bool = false
    ) async {
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        let token = UUID()
        loadToken = token
        tracksErrorMessage = nil
        itemTitle = nil
        isLoadingTracks = true
        defer {
            if loadToken == token { isLoadingTracks = false }
        }

        async let optionsOutcome = StoreOperation.cancellable {
            try await client.downloadOptions(itemId: itemId)
        }
        async let tracksOutcome = StoreOperation.cancellable {
            try await client.subtitles(itemId: itemId)
        }
        async let technicalOutcome = StoreOperation.cancellable {
            try await client.technicalInfo(itemId: itemId)
        }
        let titleTask: Task<StoreOutcome<MediaItem>?, Never>? = includeTitle
            ? Task {
                await StoreOperation.cancellable {
                    try await client.item(id: itemId)
                }
            }
            : nil
        let (optionsResult, tracksResult, technicalResult) =
            await (optionsOutcome, tracksOutcome, technicalOutcome)
        let titleResult = await titleTask?.value

        guard loadToken == token else { return }
        loadState.finishLoad()
        isLoadingTracks = false
        if let titleResult, case let .success(media) = titleResult {
            itemTitle = media.displayTitle
        }

        if let optionsResult {
            if let value = optionsResult.applyPrimary(to: &loadState) {
                options = value
            }
        }
        if let tracksResult {
            switch tracksResult {
            case let .success(value):
                tracks = value
            case .unauthorized:
                loadState.recordExpiry()
            case let .failure(message):
                tracksErrorMessage = message
            }
        }
        if let technicalResult {
            switch technicalResult {
            case let .success(value):
                technicalInfo = value
            case .unauthorized:
                loadState.recordExpiry()
            case .failure:
                technicalInfo = nil
            }
        }
    }

    /// Stages the original source file in a protected temporary folder with a
    /// sanitized filename. The view presents the returned URL in the native
    /// share/save sheet and calls `discardOriginal()` when finished. When the
    /// caller already has a published offline original, that file is copied
    /// instead of downloading the source again.
    public func prepareOriginal(
        itemId: String,
        original: DownloadOriginal,
        client: MarinerClient,
        savedFileURL: URL? = nil
    ) {
        let expectedBytes = original.sizeBytes > 0 ? original.sizeBytes : nil
        beginOriginalStaging { [savedFileURL] in
            if let savedFileURL {
                return try await Self.stageSavedCopy(
                    at: savedFileURL,
                    filename: original.filename,
                    expectedBytes: expectedBytes
                )
            }
            return try await Self.stageOriginal(
                itemId: itemId,
                original: original,
                client: client
            )
        }
    }

    /// Stages a temporary export copy of an offline original already on this
    /// device without any network request. Dismissing the sheet removes only
    /// this copy.
    public func prepareExport(
        from fileURL: URL,
        filename: String,
        expectedBytes: Int? = nil
    ) {
        beginOriginalStaging {
            try await Self.stageSavedCopy(
                at: fileURL,
                filename: filename,
                expectedBytes: expectedBytes
            )
        }
    }

    public func clearOriginalError() {
        originalErrorMessage = nil
    }

    private func beginOriginalStaging(
        _ operation: @escaping @Sendable () async throws -> URL
    ) {
        guard !isDownloadingOriginal else { return }
        if let previous = originalFileURL {
            Self.removeStaged(previous)
            originalFileURL = nil
        }
        originalErrorMessage = nil
        isDownloadingOriginal = true
        let token = UUID()
        originalToken = token
        originalTask?.cancel()
        originalTask = Task { [weak self] in
            do {
                let url = try await operation()
                guard !Task.isCancelled,
                      let self,
                      self.originalToken == token
                else {
                    Self.removeStaged(url)
                    return
                }
                self.originalFileURL = url
                self.isDownloadingOriginal = false
                self.originalTask = nil
            } catch {
                guard let self, self.originalToken == token else { return }
                self.isDownloadingOriginal = false
                self.originalTask = nil
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if let failure = error as? MarinerError {
                    if failure.isUnauthorized {
                        self.loadState.recordExpiry()
                    }
                    self.originalErrorMessage = failure.localizedDescription
                } else if let failure = error as? DownloadTransferError {
                    self.originalErrorMessage = failure.localizedDescription
                } else {
                    self.originalErrorMessage = AppLanguage.strings.downloads.originalFailed
                }
            }
        }
    }

    /// Cancels an in-flight original transfer and removes any staged file.
    public func discardOriginal() {
        originalToken = nil
        originalTask?.cancel()
        originalTask = nil
        isDownloadingOriginal = false
        originalErrorMessage = nil
        if let originalFileURL {
            Self.removeStaged(originalFileURL)
        }
        originalFileURL = nil
    }

    private nonisolated static func stageOriginal(
        itemId: String,
        original: DownloadOriginal,
        client: MarinerClient
    ) async throws -> URL {
        try await client.stageOriginalDownload(
            itemId: itemId,
            filename: original.filename,
            expectedBytes: original.sizeBytes > 0 ? original.sizeBytes : nil
        )
    }

    private nonisolated static func stageSavedCopy(
        at source: URL,
        filename: String,
        expectedBytes: Int?
    ) async throws -> URL {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let url = try MarinerClient.stageOriginalExport(
                from: source,
                filename: filename,
                expectedBytes: expectedBytes
            )
            if Task.isCancelled {
                removeStaged(url)
                throw CancellationError()
            }
            return url
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private nonisolated static func removeStaged(_ url: URL) {
        MarinerClient.removeStagedOriginalFile(at: url)
    }
}
