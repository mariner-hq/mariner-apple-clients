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
    /// Network staging only. A local file copy has no byte progress callback.
    public private(set) var originalTransfer: DownloadLocalTransfer?
    public private(set) var originalErrorMessage: String?

    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    typealias ExportStager = @Sendable (URL, String, Int?) async throws -> URL

    @ObservationIgnored private var loadToken: UUID?
    @ObservationIgnored private var originalToken: UUID?
    @ObservationIgnored private var originalTask: Task<Void, Never>?
    @ObservationIgnored private var originalDiscarded = false
    @ObservationIgnored private let cleanup: StagedOriginalCleanup
    @ObservationIgnored private let stageExport: ExportStager

    public convenience init() {
        let staging = OriginalStaging.system
        let cleanup = StagedOriginalCleanup(root: staging.root)
        self.init(staging: staging, cleanup: cleanup, stageExport: nil)
    }

    init(
        staging: OriginalStaging,
        cleanup: StagedOriginalCleanup,
        stageExport: ExportStager? = nil
    ) {
        self.cleanup = cleanup
        self.stageExport = stageExport ?? { source, filename, expectedBytes in
            try await Self.stageSavedCopy(
                at: source,
                filename: filename,
                expectedBytes: expectedBytes,
                staging: staging,
                cleanup: cleanup
            )
        }
    }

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
        if let savedFileURL {
            prepareExport(from: savedFileURL, filename: original.filename, expectedBytes: expectedBytes)
            return
        }
        let transfer = DownloadLocalTransfer(phase: .saving, expectedBytes: expectedBytes.map(Int64.init))
        beginOriginalStaging(transfer: transfer) { progress in
            try await client.stageOriginalDownload(
                itemId: itemId,
                filename: original.filename,
                expectedBytes: expectedBytes,
                progress: progress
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
        let stageExport = stageExport
        beginOriginalStaging { _ in
            try await stageExport(fileURL, filename, expectedBytes)
        }
    }

    public func clearOriginalError() {
        originalErrorMessage = nil
    }

    private func beginOriginalStaging(
        transfer: DownloadLocalTransfer? = nil,
        _ operation: @escaping @Sendable (@escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL
    ) {
        guard !isDownloadingOriginal else { return }
        if let previous = originalFileURL {
            scheduleCleanup(previous)
            originalFileURL = nil
        }
        originalErrorMessage = nil
        originalTransfer = transfer
        originalDiscarded = false
        isDownloadingOriginal = true
        let token = UUID()
        originalToken = token
        originalTask?.cancel()
        let cleanup = cleanup
        let progress: @Sendable (Int64, Int64?) -> Void = { [weak self] received, expected in
            Task { @MainActor in
                guard let self, self.originalToken == token,
                      let previous = self.originalTransfer,
                      received > previous.receivedBytes else { return }
                self.originalTransfer = DownloadLocalTransfer(
                    phase: .saving,
                    receivedBytes: received,
                    expectedBytes: expected ?? previous.expectedBytes
                )
            }
        }
        originalTask = Task { [weak self] in
            defer {
                if let self, self.originalToken == token {
                    self.originalToken = nil
                    self.originalTransfer = nil
                    self.originalDiscarded = false
                    self.isDownloadingOriginal = false
                    self.originalTask = nil
                }
            }
            do {
                let url = try await operation(progress)
                guard !Task.isCancelled,
                      let self,
                      self.originalToken == token,
                      !self.originalDiscarded
                else {
                    _ = await cleanup.discard(url)
                    return
                }
                self.originalFileURL = url
            } catch {
                guard let self, self.originalToken == token, !self.originalDiscarded else { return }
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if let failure = error as? MarinerError {
                    if failure.isUnauthorized {
                        self.loadState.recordExpiry()
                    }
                    self.originalErrorMessage = failure.localizedDescription
                } else if let failure = error as? DownloadTransferError {
                    self.originalErrorMessage = failure.localizedDescription
                } else if let failure = LocalStorageFailure.classify(error) {
                    self.originalErrorMessage = failure.localizedDescription
                } else {
                    self.originalErrorMessage = AppLanguage.strings.downloads.transferFailed
                }
            }
        }
    }

    /// A delayed activity completion must not discard a newer export.
    public func finishSharing(_ url: URL, failed: Bool = false) {
        guard originalFileURL == url else { return }
        discardOriginal()
        if failed { originalErrorMessage = AppLanguage.strings.downloads.shareFailed }
    }

    /// Cancels an in-flight original transfer or removes a completed staged
    /// file. Staging stays active until an in-flight copy actually stops so a
    /// second export cannot overlap it and a late attempt cannot replace the
    /// active share. Cleanup runs off the main actor.
    public func discardOriginal() {
        let staged = originalFileURL
        originalErrorMessage = nil
        originalFileURL = nil
        if originalTask != nil {
            originalDiscarded = true
            originalTask?.cancel()
            originalTransfer = nil
            if let staged { scheduleCleanup(staged) }
            return
        }
        originalToken = nil
        originalTask = nil
        originalTransfer = nil
        originalDiscarded = false
        isDownloadingOriginal = false
        if let staged { scheduleCleanup(staged) }
    }

    private func scheduleCleanup(_ url: URL) {
        let cleanup = cleanup
        Task.detached(priority: .utility) {
            _ = await cleanup.discard(url)
        }
    }

    private nonisolated static func stageSavedCopy(
        at source: URL,
        filename: String,
        expectedBytes: Int?,
        staging: OriginalStaging,
        cleanup: StagedOriginalCleanup
    ) async throws -> URL {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let url = try MarinerClient.stageOriginalExport(
                from: source,
                filename: filename,
                expectedBytes: expectedBytes,
                staging: staging
            )
            if Task.isCancelled {
                _ = await cleanup.discard(url)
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
}
