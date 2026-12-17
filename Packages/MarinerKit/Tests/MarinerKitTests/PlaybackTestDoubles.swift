import Foundation
import Testing
@testable import MarinerKit

@MainActor
final class FakePlaybackPlayer: PlaybackPlayer {
    var eventHandler: (@MainActor (PlaybackPlayerEvent) -> Void)?
    var currentTimeSeconds: Double = 0
    var itemDurationSeconds: Double = 0
    var hasItem = false
    var isExternalPlaybackAllowed = false
    var assetDuration: Double?
    var installed: [(url: URL, headers: [String: String])] = []
    var playCalls = 0
    var pauseCalls = 0
    var clearCalls = 0
    var seekCalls: [Double] = []
    var seekNowCalls: [Double] = []
    var volumeCalls: [Float] = []
    var assetDurationRequests: [URL] = []

    func install(url: URL, headers: [String: String]) {
        hasItem = true
        installed.append((url, headers))
    }

    func clearItem() {
        hasItem = false
        clearCalls += 1
    }

    func play() {
        playCalls += 1
    }

    func pause() {
        pauseCalls += 1
    }

    func seek(toSeconds seconds: Double) async {
        seekCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func seekNow(toSeconds seconds: Double) {
        seekNowCalls.append(seconds)
        currentTimeSeconds = seconds
    }

    func setVolume(_ volume: Float) {
        volumeCalls.append(volume)
    }

    func assetDurationSeconds(for url: URL) async -> Double? {
        assetDurationRequests.append(url)
        return assetDuration
    }
}

@MainActor
final class FakePlaybackService: PlaybackService {
    var streamURLResult: URL?
    var headers: [String: String] = [:]
    var startResults: [Result<HlsSession, Error>] = []
    var startCalls: [(itemId: String, startSeconds: Double, clientSessionId: String)] = []
    var waitPaths: [String] = []
    var waitError: Error?
    var resolvedBaseURL: URL? = URL(string: "http://mariner.test")
    var resolvedOverrides: [String: URL] = [:]
    var endCalls: [(sessionId: String, clientSessionId: String)] = []
    var endError: Error?
    var savedStates: [(itemId: String, position: Double, duration: Double)] = []
    var saveError: Error?

    func streamURL(itemId: String) -> URL? {
        streamURLResult
    }

    func startHlsSession(
        itemId: String,
        startSeconds: Double,
        clientSessionId: String
    ) async throws -> HlsSession {
        startCalls.append((itemId, startSeconds, clientSessionId))
        guard !startResults.isEmpty else { throw MarinerError.invalidResponse }
        return try startResults.removeFirst().get()
    }

    func waitForPlaylist(path: String) async throws {
        waitPaths.append(path)
        if let waitError { throw waitError }
    }

    func resolvedURL(forPath path: String) -> URL? {
        if let override = resolvedOverrides[path] { return override }
        guard let resolvedBaseURL else { return nil }
        return URL(string: path, relativeTo: resolvedBaseURL)?.absoluteURL
    }

    func mediaRequestHeaders() -> [String: String] {
        headers
    }

    func endHlsSession(sessionId: String, clientSessionId: String) async throws {
        endCalls.append((sessionId, clientSessionId))
        if let endError { throw endError }
    }

    func savePlaybackState(
        itemId: String,
        position: Double,
        duration: Double
    ) async throws {
        savedStates.append((itemId, position, duration))
        if let saveError { throw saveError }
    }
}

@MainActor
final class FakePartyEventSource: PartyEventSource {
    var fetchResults: [Result<PartyDetail, Error>] = []
    var streams: [() -> AsyncThrowingStream<PartyRoomEvent, Error>] = []
    var fetchIds: [String] = []
    var streamIds: [String] = []

    func fetchParty(id: String) async throws -> PartyDetail {
        fetchIds.append(id)
        guard !fetchResults.isEmpty else { throw MarinerError.invalidResponse }
        return try fetchResults.removeFirst().get()
    }

    func eventStream(id: String) -> AsyncThrowingStream<PartyRoomEvent, Error> {
        streamIds.append(id)
        guard !streams.isEmpty else {
            return AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }
        return streams.removeFirst()()
    }
}

func fakePlaybackPlan(_ mode: PlaybackMode) -> PlaybackPlan {
    PlaybackPlan(
        mode: mode,
        reason: mode == .direct ? .directSupported : .probeUnavailable
    )
}

func fakePartyStream(
    events: [PartyRoomEvent],
    error: Error? = nil
) -> AsyncThrowingStream<PartyRoomEvent, Error> {
    AsyncThrowingStream { continuation in
        for event in events {
            _ = continuation.yield(event)
        }
        continuation.finish(throwing: error)
    }
}

func fakePartySession(
    id: String = "party-session",
    startSeconds: Double = 60
) -> PartySessionInfo {
    PartySessionInfo(
        sessionId: id,
        sessionStartSeconds: startSeconds,
        tierNames: ["720p"],
        subtitleTrackId: nil
    )
}

func fakePartyTransport(
    playing: Bool = true,
    positionSeconds: Double = 180,
    session: PartySessionInfo? = fakePartySession()
) -> PartyTransport {
    PartyTransport(
        playing: playing,
        positionSeconds: positionSeconds,
        pausedBy: nil,
        session: session
    )
}

func fakePartyDetail(
    id: String = "p1",
    transport: PartyTransport? = nil
) -> PartyDetail {
    PartyDetail(
        id: id,
        itemId: "m1",
        itemTitle: "Arrival",
        posterUrl: "/poster.jpg",
        state: "live",
        createdBy: PartyMember(userId: "u1", displayName: "Nour", avatarKey: nil),
        seats: [],
        durationSeconds: 600,
        recentChat: [],
        transport: transport
    )
}
