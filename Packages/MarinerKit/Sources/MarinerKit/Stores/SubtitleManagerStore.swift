import Foundation
import Observation

/// Why a provider subtitle search did not produce candidates.
public enum SubtitleSearchFailure: Sendable, Equatable {
    case noResults
    case disabled
    case failed
}

/// Why downloading a provider subtitle failed.
public enum SubtitleDownloadFailure: Sendable, Equatable {
    case quotaExceeded
    case disabled
    case failed
}

public enum SubtitlePreviewFailure: Sendable, Equatable {
    case failed
}

public enum SubtitleDeleteFailure: Sendable, Equatable {
    case failed
}

private enum SubtitleRequestOutcome<Value> {
    case success(Value)
    case unauthorized
    case failure(Error)
    case cancelled
}

@MainActor
private func runSubtitleRequest<Value>(
    _ operation: () async throws -> Value
) async -> SubtitleRequestOutcome<Value> {
    guard !Task.isCancelled else { return .cancelled }
    do {
        let value = try await operation()
        return Task.isCancelled ? .cancelled : .success(value)
    } catch {
        if Task.isCancelled || error is CancellationError
            || (error as? URLError)?.code == .cancelled {
            return .cancelled
        }
        if case MarinerError.unauthorized = error {
            return .unauthorized
        }
        return .failure(error)
    }
}

/// Owns detail subtitle management for one item and one account session:
/// available tracks, provider search, preview, download and downloaded-track
/// deletion. Every request is fenced by the bound session, item generation and
/// a per-operation token so cancellation, account changes and newer actions
/// never publish stale state. Successful mutations post
/// `.subtitleTracksDidChange` with the item id and call `onTracksChanged`.
@MainActor
@Observable
public final class SubtitleManagerStore {
    public private(set) var tracks: [SubtitleTrack] = []
    public private(set) var isLoadingTracks = false
    public private(set) var tracksLoadFailed = false
    public private(set) var hasLoadedTracks = false

    public private(set) var candidates: [SubtitleCandidate] = []
    public private(set) var isSearching = false
    public private(set) var hasSearched = false
    public private(set) var searchFailure: SubtitleSearchFailure?

    public private(set) var previewCandidate: SubtitleCandidate?
    public private(set) var previewText: String?
    public private(set) var isPreviewing = false
    public private(set) var previewFailure: SubtitlePreviewFailure?

    public private(set) var downloadingCandidateIds: Set<String> = []
    public private(set) var downloadFailure: SubtitleDownloadFailure?

    public private(set) var deletingTrackIds: Set<String> = []
    public private(set) var deleteFailure: SubtitleDeleteFailure?

    public private(set) var authExpired = false
    @ObservationIgnored public var onTracksChanged: (@MainActor (String) -> Void)?

    @ObservationIgnored private var sessionNamespace: UUID?
    @ObservationIgnored private var boundItemId: String?
    @ObservationIgnored private var itemGeneration = 0
    @ObservationIgnored private var authRevision: UInt64 = 0
    @ObservationIgnored private var tracksToken: UUID?
    @ObservationIgnored private var searchToken: UUID?
    @ObservationIgnored private var previewToken: UUID?
    @ObservationIgnored private var downloadTokens: [String: UUID] = [:]
    @ObservationIgnored private var deleteTokens: [String: UUID] = [:]
    @ObservationIgnored private let textProcessor: any SubtitleTextProcessing

    public init() {
        textProcessor = LiveSubtitleTextProcessing()
    }

    init(textProcessor: any SubtitleTextProcessing) {
        self.textProcessor = textProcessor
    }

    /// Loads the item's discoverable subtitle tracks. Calling with a new item
    /// or account namespace resets the store and rejects all older responses.
    public func loadTracks(
        itemId: String,
        client: MarinerClient,
        force: Bool = false
    ) async {
        let namespace = client.cacheNamespace
        if sessionNamespace != namespace || boundItemId != itemId {
            resetState()
            sessionNamespace = namespace
            boundItemId = itemId
            itemGeneration &+= 1
        } else if hasLoadedTracks && !force && !tracksLoadFailed && !isLoadingTracks {
            return
        }
        guard !Task.isCancelled else { return }
        let generation = itemGeneration
        let token = UUID()
        let revision = authRevision
        tracksToken = token
        isLoadingTracks = true
        tracksLoadFailed = false
        let outcome = await runSubtitleRequest {
            try await client.subtitles(itemId: itemId)
        }
        guard tracksToken == token,
              sessionNamespace == namespace,
              boundItemId == itemId,
              itemGeneration == generation else { return }
        tracksToken = nil
        isLoadingTracks = false
        switch outcome {
        case let .success(loaded):
            tracks = loaded
            hasLoadedTracks = true
            tracksLoadFailed = false
            recordSuccess(since: revision)
        case .unauthorized:
            recordExpiry()
        case .failure:
            tracksLoadFailed = true
        case .cancelled:
            break
        }
    }

    /// Searches configured providers for the bound item. A 404 or empty
    /// response is an honest no-results state, 422 means provider downloads are
    /// disabled, and any other failure is retryable.
    @discardableResult
    public func search(client: MarinerClient) async -> Bool {
        guard let itemId = boundItem(for: client), !Task.isCancelled else { return false }
        let namespace = client.cacheNamespace
        let generation = itemGeneration
        let revision = authRevision
        let token = UUID()
        searchToken = token
        isSearching = true
        searchFailure = nil
        let outcome = await runSubtitleRequest {
            try await client.searchSubtitles(itemId: itemId)
        }
        guard searchToken == token,
              sessionNamespace == namespace,
              boundItemId == itemId,
              itemGeneration == generation else { return false }
        searchToken = nil
        isSearching = false
        switch outcome {
        case let .success(found):
            hasSearched = true
            recordSuccess(since: revision)
            if found.isEmpty {
                candidates = []
                searchFailure = .noResults
                return true
            }
            candidates = found
            searchFailure = nil
            return true
        case .unauthorized:
            recordExpiry()
            return false
        case let .failure(error):
            hasSearched = true
            candidates = []
            searchFailure = Self.searchFailure(for: error)
            return false
        case .cancelled:
            return false
        }
    }

    /// Previews one candidate as readable text without saving it. A newer
    /// preview supersedes an older in-flight one; only the newest may publish.
    @discardableResult
    public func preview(_ candidate: SubtitleCandidate, client: MarinerClient) async -> Bool {
        guard let itemId = boundItem(for: client), !Task.isCancelled else { return false }
        let namespace = client.cacheNamespace
        let generation = itemGeneration
        let revision = authRevision
        let token = UUID()
        previewToken = token
        previewCandidate = candidate
        previewText = nil
        previewFailure = nil
        isPreviewing = true
        let outcome = await runSubtitleRequest {
            try await client.previewSubtitle(itemId: itemId, candidate: candidate)
        }
        guard isCurrentPreview(
            token: token,
            namespace: namespace,
            itemId: itemId,
            generation: generation
        ) else { return false }
        switch outcome {
        case let .success(vtt):
            if Task.isCancelled {
                finishPreviewLoading(token: token)
                return false
            }
            let readable: String
            do {
                readable = try await textProcessor.previewText(vtt)
            } catch is CancellationError {
                guard isCurrentPreview(
                    token: token,
                    namespace: namespace,
                    itemId: itemId,
                    generation: generation
                ) else { return false }
                finishPreviewLoading(token: token)
                return false
            } catch {
                guard isCurrentPreview(
                    token: token,
                    namespace: namespace,
                    itemId: itemId,
                    generation: generation
                ) else { return false }
                finishPreviewLoading(token: token)
                previewText = nil
                previewFailure = .failed
                return false
            }
            if Task.isCancelled {
                finishPreviewLoading(token: token)
                return false
            }
            guard isCurrentPreview(
                token: token,
                namespace: namespace,
                itemId: itemId,
                generation: generation
            ) else { return false }
            finishPreviewLoading(token: token)
            if readable.isEmpty {
                previewText = nil
                previewFailure = .failed
                return false
            }
            recordSuccess(since: revision)
            previewText = readable
            previewFailure = nil
            return true
        case .unauthorized:
            finishPreviewLoading(token: token)
            recordExpiry()
            return false
        case .failure:
            finishPreviewLoading(token: token)
            previewText = nil
            previewFailure = .failed
            return false
        case .cancelled:
            finishPreviewLoading(token: token)
            return false
        }
    }

    public func clearPreview() {
        previewToken = nil
        previewCandidate = nil
        previewText = nil
        isPreviewing = false
        previewFailure = nil
    }

    /// Downloads one candidate into the item's subtitle library. The returned
    /// track is merged into the list and playback is notified. A 429 maps to
    /// the per-item downloaded-subtitle quota feedback.
    @discardableResult
    public func download(_ candidate: SubtitleCandidate, client: MarinerClient) async -> Bool {
        guard let itemId = boundItem(for: client), !Task.isCancelled else { return false }
        let key = candidate.id
        guard !downloadingCandidateIds.contains(key) else { return false }
        let namespace = client.cacheNamespace
        let generation = itemGeneration
        let revision = authRevision
        let token = UUID()
        downloadingCandidateIds.insert(key)
        downloadTokens[key] = token
        downloadFailure = nil
        let outcome = await runSubtitleRequest {
            try await client.downloadSubtitle(itemId: itemId, candidate: candidate)
        }
        guard downloadTokens[key] == token,
              sessionNamespace == namespace,
              boundItemId == itemId,
              itemGeneration == generation else { return false }
        downloadTokens[key] = nil
        downloadingCandidateIds.remove(key)
        switch outcome {
        case let .success(track):
            recordSuccess(since: revision)
            if let index = tracks.firstIndex(where: { $0.id == track.id }) {
                tracks[index] = track
            } else {
                tracks.append(track)
            }
            downloadFailure = nil
            notifyTracksChanged(itemId: itemId)
            return true
        case .unauthorized:
            recordExpiry()
            return false
        case let .failure(error):
            downloadFailure = Self.downloadFailure(for: error)
            return false
        case .cancelled:
            return false
        }
    }

    /// Deletes a provider-downloaded track only. Embedded and sidecar tracks
    /// are rejected locally before any server call, matching the server rule.
    @discardableResult
    public func delete(trackId: String, client: MarinerClient) async -> Bool {
        guard let itemId = boundItem(for: client), !Task.isCancelled else { return false }
        guard let track = tracks.first(where: { $0.id == trackId }),
              track.source == "downloaded" else { return false }
        guard !deletingTrackIds.contains(trackId) else { return false }
        let namespace = client.cacheNamespace
        let generation = itemGeneration
        let revision = authRevision
        let token = UUID()
        deletingTrackIds.insert(trackId)
        deleteTokens[trackId] = token
        deleteFailure = nil
        let outcome = await runSubtitleRequest {
            try await client.deleteSubtitle(itemId: itemId, trackId: trackId)
        }
        guard deleteTokens[trackId] == token,
              sessionNamespace == namespace,
              boundItemId == itemId,
              itemGeneration == generation else { return false }
        deleteTokens[trackId] = nil
        deletingTrackIds.remove(trackId)
        switch outcome {
        case .success:
            recordSuccess(since: revision)
            tracks.removeAll { $0.id == trackId }
            deleteFailure = nil
            notifyTracksChanged(itemId: itemId)
            return true
        case .unauthorized:
            recordExpiry()
            return false
        case .failure:
            deleteFailure = .failed
            return false
        case .cancelled:
            return false
        }
    }

    private func boundItem(for client: MarinerClient) -> String? {
        guard sessionNamespace == client.cacheNamespace else {
            resetState()
            sessionNamespace = client.cacheNamespace
            boundItemId = nil
            itemGeneration &+= 1
            return nil
        }
        return boundItemId
    }

    private func isCurrentPreview(
        token: UUID,
        namespace: UUID,
        itemId: String,
        generation: Int
    ) -> Bool {
        previewToken == token
            && sessionNamespace == namespace
            && boundItemId == itemId
            && itemGeneration == generation
    }

    private func finishPreviewLoading(token: UUID) {
        guard previewToken == token else { return }
        previewToken = nil
        isPreviewing = false
    }

    private func notifyTracksChanged(itemId: String) {
        NotificationCenter.default.post(name: .subtitleTracksDidChange, object: itemId)
        onTracksChanged?(itemId)
    }

    private func recordExpiry() {
        authRevision &+= 1
        authExpired = true
    }

    private func recordSuccess(since revision: UInt64) {
        if revision == authRevision { authExpired = false }
    }

    private func resetState() {
        authRevision &+= 1
        tracks = []
        isLoadingTracks = false
        tracksLoadFailed = false
        hasLoadedTracks = false
        tracksToken = nil
        candidates = []
        isSearching = false
        hasSearched = false
        searchFailure = nil
        searchToken = nil
        previewCandidate = nil
        previewText = nil
        isPreviewing = false
        previewFailure = nil
        previewToken = nil
        downloadingCandidateIds = []
        downloadTokens = [:]
        downloadFailure = nil
        deletingTrackIds = []
        deleteTokens = [:]
        deleteFailure = nil
        authExpired = false
    }

    private static func searchFailure(for error: Error) -> SubtitleSearchFailure {
        guard let mariner = error as? MarinerError else { return .failed }
        switch mariner {
        case let .server(status, _, _):
            if status == 404 { return .noResults }
            if status == 422 { return .disabled }
            return .failed
        default:
            return .failed
        }
    }

    private static func downloadFailure(for error: Error) -> SubtitleDownloadFailure {
        guard let mariner = error as? MarinerError else { return .failed }
        switch mariner {
        case .rateLimited:
            return .quotaExceeded
        case let .server(status, _, _):
            return status == 422 ? .disabled : .failed
        default:
            return .failed
        }
    }
}
