import Foundation
import Testing
@testable import MarinerKit

private final class SlowDecodeControl: @unchecked Sendable {
    let started = Signal()
    let proceed = DispatchSemaphore(value: 0)
}

private enum SlowDecodeState {
    static let control = SlowDecodeControl()
}

private struct SlowDecodable: Decodable {
    let value: String

    private enum CodingKeys: String, CodingKey {
        case value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(String.self, forKey: .value)
        SlowDecodeState.control.started.fire()
        _ = SlowDecodeState.control.proceed.wait(timeout: .now() + 5)
    }
}

@Suite("Legacy listing response transport", .timeLimit(.minutes(2)))
struct LegacyResponseTransportTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!
    private let libraryJSON = #"{"id":"lib","name":"TV","type":"tv","path":"/media/tv","scan_status":"idle","item_count":2}"#
    private let legacyEntryJSON = #"{"kind":"tv","show":{"id":"s1","library_id":"lib","title":"Harbor Lights"},"seasons":[{"season":{"id":"sea1","show_id":"s1","season_number":1},"episodes":[{"id":"e1","library_id":"lib","title":"Pilot","favorited":false}]}]}"#
    private let summaryEntryJSON = #"{"kind":"tv","show":{"id":"s2","library_id":"lib","title":"Summary Show"},"episode_count":4}"#

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("MarinerLegacyTransportTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private func entries(in directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
    }

    private func waitForEntries(in directory: URL, count: Int) async -> [URL] {
        for _ in 0..<250 {
            let current = entries(in: directory)
            if current.count >= count { return current }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return entries(in: directory)
    }

    private func client(
        _ stub: StubSession,
        directory: URL,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: "secret",
            deviceToken: "device",
            session: stub.session,
            retryPolicy: retryPolicy,
            responseTemporaryDirectory: directory
        )
    }

    private func client(
        _ stub: StreamingStubSession,
        directory: URL,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: "secret",
            deviceToken: "device",
            session: stub.session,
            retryPolicy: retryPolicy,
            responseTemporaryDirectory: directory
        )
    }

    private func request(_ client: MarinerClient) throws -> URLRequest {
        try client.makeRequest(path: "/api/v1/bounded")
    }

    private func homeJSON() -> String {
        #"{"libraries":[\#(libraryJSON)],"featured":[\#(legacyEntryJSON)],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[{"library":\#(libraryJSON),"recently_added":[\#(summaryEntryJSON)]}]}"#
    }

    private var browseJSON: String {
        #"{"items":[\#(legacyEntryJSON)],"total":1,"offset":0,"limit":1,"next_cursor":null}"#
    }

    private var searchJSON: String {
        #"{"items":[\#(legacyEntryJSON)],"people":[],"total":1,"offset":0,"limit":20}"#
    }

    @Test("public legacy listing methods preserve embedded seasons and summaries")
    func publicLegacySeasons() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let stub = StubSession { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/home"):
                return .init(status: 200, json: homeJSON())
            case ("POST", "/api/v1/browse"):
                return .init(status: 200, json: browseJSON)
            case ("GET", "/api/v1/search"):
                return .init(status: 200, json: searchJSON)
            case ("GET", "/api/v1/smart-playlists/p1/items"):
                return .init(status: 200, json: browseJSON)
            default:
                return .init(status: 500, json: #"{"code":"unexpected","message":"unexpected"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = client(stub, directory: directory)

        let home = try await client.home()
        guard case let .tv(homeShow, homeSeasons) = try #require(home.featured.first) else {
            Issue.record("expected legacy home entry")
            return
        }
        #expect(homeShow.id == "s1")
        #expect(homeSeasons.map(\.id) == ["sea1"])
        #expect(homeSeasons.first?.season.id == "sea1")
        #expect(homeSeasons.first?.episodes.first?.id == "e1")
        guard case let .tv(rowShow, rowSeasons) = try #require(
            home.recentlyAdded.first?.recentlyAdded.first
        ) else {
            Issue.record("expected summary home entry")
            return
        }
        #expect(rowShow.listingEpisodeCount == 4)
        #expect(rowSeasons.isEmpty)

        let browse = try await client.browse(BrowseRequest(scope: .all))
        guard case let .tv(_, browseSeasons) = try #require(browse.items.first) else {
            Issue.record("expected legacy browse entry")
            return
        }
        #expect(browseSeasons.first?.episodes.first?.title == "Pilot")

        let search = try await client.search(query: "harbor")
        guard case let .tv(_, searchSeasons) = try #require(search.items.first) else {
            Issue.record("expected legacy search entry")
            return
        }
        #expect(searchSeasons.first?.id == "sea1")

        let playlist = try await client.smartPlaylistItems(id: "p1")
        guard case let .tv(_, playlistSeasons) = try #require(playlist.items.first) else {
            Issue.record("expected legacy playlist entry")
            return
        }
        #expect(playlistSeasons.first?.episodes.first?.id == "e1")
        #expect(try await client.smartPlaylistPreview(rules: nil, sorts: []) == 1)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("card stores preserve embedded seasons returned by the network")
    @MainActor
    func cardStoresPreserveSeasons() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let stub = StubSession { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/home"):
                return .init(status: 200, json: homeJSON())
            case ("POST", "/api/v1/browse"):
                return .init(status: 200, json: browseJSON)
            default:
                return .init(status: 500, json: #"{"code":"unexpected","message":"unexpected"}"#)
            }
        }
        defer { stub.invalidate() }
        let client = client(stub, directory: directory)

        let home = HomeStore()
        await home.load(client: client)
        guard case let .loaded(feed) = home.state,
              case let .tv(_, seasons) = try #require(feed.featured.first)
        else {
            Issue.record("expected loaded legacy home feed")
            return
        }
        #expect(seasons.first?.episodes.first?.id == "e1")

        let browse = BrowseStore(scope: .all)
        await browse.load(client: client)
        guard case let .tv(_, browseSeasons) = try #require(browse.items.first) else {
            Issue.record("expected legacy browse store item")
            return
        }
        #expect(browseSeasons.first?.episodes.first?.id == "e1")
    }

    @Test("keeps legacy bodies at the spill threshold in memory and spills above it")
    func spillBoundary() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let threshold = 2048
        let limit = 4096
        let exact = Data(repeating: 0x41, count: threshold)
        let exactStub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": String(threshold),
                ],
                body: exact,
                chunkSize: 256
            )
        }
        defer { exactStub.invalidate() }
        let exactClient = client(exactStub, directory: directory)
        let exactResult = try await exactClient.boundedTransport.fetch(
            try request(exactClient),
            maxBytes: limit,
            spillThreshold: threshold
        )
        #expect(!exactResult.rejected)
        #expect(!exactResult.spilledToDisk)
        #expect(exactResult.data == exact)
        #expect(!FileManager.default.fileExists(atPath: directory.path))

        let unknownStub = StubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: exact,
                chunkSize: 256
            )
        }
        defer { unknownStub.invalidate() }
        let unknownClient = client(unknownStub, directory: directory)
        let unknownResult = try await unknownClient.boundedTransport.fetch(
            try request(unknownClient),
            maxBytes: limit,
            spillThreshold: threshold
        )
        #expect(!unknownResult.rejected)
        #expect(!unknownResult.spilledToDisk)
        #expect(unknownResult.data == exact)

        let over = Data(repeating: 0x42, count: threshold + 1)
        let overStub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": String(over.count),
                ],
                body: over,
                chunkSize: 256
            )
        }
        defer { overStub.invalidate() }
        let overClient = client(overStub, directory: directory)
        let overResult = try await overClient.boundedTransport.fetch(
            try request(overClient),
            maxBytes: limit,
            spillThreshold: threshold
        )
        #expect(!overResult.rejected)
        #expect(overResult.spilledToDisk)
        #expect(overResult.data == over)
        #expect(entries(in: directory).isEmpty)

        let unknownOverStub = StubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: over,
                chunkSize: 256
            )
        }
        defer { unknownOverStub.invalidate() }
        let unknownOverClient = client(unknownOverStub, directory: directory)
        let unknownOverResult = try await unknownOverClient.boundedTransport.fetch(
            try request(unknownOverClient),
            maxBytes: limit,
            spillThreshold: threshold
        )
        #expect(!unknownOverResult.rejected)
        #expect(unknownOverResult.spilledToDisk)
        #expect(unknownOverResult.data == over)
        #expect(entries(in: directory).isEmpty)
    }

    @Test("spilled full-fidelity decode succeeds through the legacy decode path")
    func spilledDecode() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let body = Data(
            (homeJSON() + String(repeating: " ", count: 600)).utf8
        )
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Content-Length": String(body.count),
                ],
                body: body,
                chunkSize: 128
            )
        }
        defer { stub.invalidate() }
        let client = client(stub, directory: directory)
        let result = try await client.send(
            try request(client),
            as: HomeResponse.self,
            maxBytes: 4096,
            spillThreshold: 512
        )
        guard case let .tv(_, seasons) = try #require(result.value.featured.first) else {
            Issue.record("expected decoded legacy entry")
            return
        }
        #expect(seasons.first?.episodes.first?.id == "e1")
        #expect(entries(in: directory).isEmpty)
    }

    @Test("enforces the delivered-byte ceiling before writing and never retries")
    func deliveredByteCap() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let limit = 1024
        let threshold = 512
        let exact = Data(repeating: 0x43, count: limit)
        let exactStub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": String(limit),
                ],
                body: exact,
                chunkSize: 128
            )
        }
        defer { exactStub.invalidate() }
        let exactClient = client(exactStub, directory: directory)
        let exactResult = try await exactClient.boundedTransport.fetch(
            try request(exactClient),
            maxBytes: limit,
            spillThreshold: threshold
        )
        #expect(!exactResult.rejected)
        #expect(exactResult.spilledToDisk)
        #expect(exactResult.data == exact)
        #expect(entries(in: directory).isEmpty)

        let over = Data(repeating: 0x44, count: limit + 1)
        let missingLengthLog = RequestLog()
        let missingLengthStub = StubSession { request in
            missingLengthLog.append(request)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: over,
                chunkSize: 128
            )
        }
        defer { missingLengthStub.invalidate() }
        let missingLengthClient = client(
            missingLengthStub,
            directory: directory,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await missingLengthClient.perform(
                try request(missingLengthClient),
                maxBytes: limit,
                spillThreshold: threshold
            )
        }
        #expect(missingLengthLog.requests.count == 1)
        #expect(entries(in: directory).isEmpty)

        let lyingLog = RequestLog()
        let lyingStub = StubSession { request in
            lyingLog.append(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": "128",
                ],
                body: over,
                chunkSize: 128
            )
        }
        defer { lyingStub.invalidate() }
        let lyingClient = client(
            lyingStub,
            directory: directory,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await lyingClient.perform(
                try request(lyingClient),
                maxBytes: limit,
                spillThreshold: threshold
            )
        }
        #expect(lyingLog.requests.count == 1)
        #expect(entries(in: directory).isEmpty)

        let declaredDirectory = temporaryDirectory()
        defer { remove(declaredDirectory) }
        let declaredLog = RequestLog()
        let declaredStub = StubSession { request in
            declaredLog.append(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": String(limit + 1),
                ],
                body: Data("{}".utf8)
            )
        }
        defer { declaredStub.invalidate() }
        let declaredClient = client(
            declaredStub,
            directory: declaredDirectory,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await declaredClient.perform(
                try request(declaredClient),
                maxBytes: limit,
                spillThreshold: threshold
            )
        }
        #expect(declaredLog.requests.count == 1)
        #expect(!FileManager.default.fileExists(atPath: declaredDirectory.path))
    }

    @Test("overrun on an open spilled stream cancels early and removes the file")
    func openStreamOverrun() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let probe = StreamingResponseProbe()
        let log = RequestLog()
        let stub = StreamingStubSession { request in
            log.append(request)
            return .init(
                status: 200,
                headers: ["Content-Type": "application/octet-stream"],
                chunks: [
                    Data(repeating: 0x45, count: 512),
                    Data(repeating: 0x45, count: 512),
                    Data(repeating: 0x45, count: 1),
                ],
                probe: probe
            )
        }
        defer { stub.invalidate() }
        let client = client(
            stub,
            directory: directory,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        let task = Task {
            try await client.perform(
                try request(client),
                maxBytes: 1024,
                spillThreshold: 512
            )
        }
        let stopped = await probe.stopped.wait()
        if stopped {
            await #expect(throws: MarinerError.invalidResponse) {
                _ = try await task.value
            }
        } else {
            task.cancel()
            _ = try? await task.value
            Issue.record("oversized legacy stream was not cancelled before completion")
        }
        #expect(stopped)
        #expect(probe.deliveredBytes == 1025)
        #expect(entries(in: directory).isEmpty)
        #expect(log.requests.count == 1)
    }

    @Test("partial cancellation removes the active spool without retrying")
    func partialCancellation() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let probe = StreamingResponseProbe()
        let log = RequestLog()
        let stub = StreamingStubSession { request in
            log.append(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": "4096",
                ],
                chunks: [Data(repeating: 0x46, count: 600)],
                probe: probe
            )
        }
        defer { stub.invalidate() }
        let client = client(
            stub,
            directory: directory,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        let task = Task {
            try await client.perform(
                try request(client),
                maxBytes: 8192,
                spillThreshold: 512
            )
        }
        #expect(await probe.started.wait())
        let files = await waitForEntries(in: directory, count: 1)
        #expect(files.count == 1)
        if let file = files.first {
            let permissions = try #require(
                FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            )
            #expect(permissions.intValue & 0o777 == 0o600)
            let backup = try file.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(backup.isExcludedFromBackup == true)
        }
        task.cancel()
        #expect(await probe.stopped.wait())
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(entries(in: directory).isEmpty)
        #expect(log.requests.count == 1)
    }

    @Test("concurrent spilled legacy transfers use unique files and clean up")
    func concurrentSpills() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let firstProbe = StreamingResponseProbe()
        let secondProbe = StreamingResponseProbe()
        let stub = StreamingStubSession { request in
            let probe = request.url?.path.hasSuffix("/first") == true ? firstProbe : secondProbe
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": "512",
                ],
                chunks: [Data(repeating: 0x47, count: 512)],
                probe: probe
            )
        }
        defer { stub.invalidate() }
        let client = client(stub, directory: directory)
        let firstRequest = try client.makeRequest(path: "/api/v1/legacy/first")
        let secondRequest = try client.makeRequest(path: "/api/v1/legacy/second")
        let first = Task {
            try await client.perform(firstRequest, maxBytes: 1024, spillThreshold: 128)
        }
        let second = Task {
            try await client.perform(secondRequest, maxBytes: 1024, spillThreshold: 128)
        }
        #expect(await firstProbe.started.wait())
        #expect(await secondProbe.started.wait())
        let files = await waitForEntries(in: directory, count: 2)
        #expect(files.count == 2)
        #expect(Set(files).count == 2)

        first.cancel()
        second.cancel()
        #expect(await firstProbe.stopped.wait())
        #expect(await secondProbe.stopped.wait())
        await #expect(throws: CancellationError.self) {
            _ = try await first.value
        }
        await #expect(throws: CancellationError.self) {
            _ = try await second.value
        }
        #expect(entries(in: directory).isEmpty)
    }

    @Test("legacy error bodies stay bounded in memory and keep retry rules")
    func errorBodies() async throws {
        let unauthorizedDirectory = temporaryDirectory()
        defer { remove(unauthorizedDirectory) }
        let unauthorizedStub = StubSession { _ in
            .init(
                status: 401,
                headers: ["Content-Type": "application/json"],
                body: Data(#"{"code":"unauthorized","message":"authentication required"}"#.utf8)
            )
        }
        defer { unauthorizedStub.invalidate() }
        await #expect(throws: MarinerError.unauthorized) {
            _ = try await client(unauthorizedStub, directory: unauthorizedDirectory).home()
        }
        #expect(!FileManager.default.fileExists(atPath: unauthorizedDirectory.path))

        let retryDirectory = temporaryDirectory()
        defer { remove(retryDirectory) }
        let log = RequestLog()
        let oversized = Data(repeating: 0x20, count: 70 * 1024)
        let retryStub = StubSession { request in
            log.append(request)
            return .init(
                status: 503,
                headers: ["Content-Type": "application/json"],
                body: oversized
            )
        }
        defer { retryStub.invalidate() }
        let retryClient = client(
            retryStub,
            directory: retryDirectory,
            retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
        )
        do {
            _ = try await retryClient.home()
            Issue.record("expected server failure")
        } catch let error as MarinerError {
            #expect(error == .server(
                status: 503,
                code: nil,
                message: AppLanguage.strings.requestFailed(status: 503)
            ))
        }
        #expect(log.requests.count == 2)
        #expect(!FileManager.default.fileExists(atPath: retryDirectory.path))
    }

    @Test("spool creation failure and decode failure fail closed without retries")
    func failClosed() async throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let blocked = root.appendingPathComponent("blocked")
        try Data("blocked".utf8).write(to: blocked)
        let creationLog = RequestLog()
        let validBody = Data(
            (#"{"libraries":[],"featured":[],"continue_watching":[],"up_next":[],"favorites":[],"recently_added":[]}"#
                + String(repeating: " ", count: 600)).utf8
        )
        let creationStub = StubSession { request in
            creationLog.append(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Content-Length": String(validBody.count),
                ],
                body: validBody,
                chunkSize: 128
            )
        }
        defer { creationStub.invalidate() }
        let creationClient = client(
            creationStub,
            directory: blocked,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await creationClient.send(
                try request(creationClient),
                as: HomeResponse.self,
                maxBytes: 4096,
                spillThreshold: 512
            )
        }
        #expect(creationLog.requests.count == 1)
        #expect(try Data(contentsOf: blocked) == Data("blocked".utf8))

        let decodeDirectory = temporaryDirectory()
        defer { remove(decodeDirectory) }
        let decodeLog = RequestLog()
        let malformedBody = Data(
            ("not-json" + String(repeating: " ", count: 600)).utf8
        )
        let decodeStub = StubSession { request in
            decodeLog.append(request)
            return .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Content-Length": String(malformedBody.count),
                ],
                body: malformedBody,
                chunkSize: 128
            )
        }
        defer { decodeStub.invalidate() }
        let decodeClient = client(
            decodeStub,
            directory: decodeDirectory,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        do {
            _ = try await decodeClient.send(
                try request(decodeClient),
                as: HomeResponse.self,
                maxBytes: 4096,
                spillThreshold: 512
            )
            Issue.record("expected decoding failure")
        } catch let error as MarinerError {
            if case .decoding = error {
            } else {
                Issue.record("expected decoding error, got \(error)")
            }
        }
        #expect(decodeLog.requests.count == 1)
        #expect(entries(in: decodeDirectory).isEmpty)
    }

    @Test("cancellation after synchronous spilled decode releases the permit once and drops the result")
    func cancellationAfterSpilledDecode() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let gate = MarinerLegacyDecodeGate(limit: 1)
        let body = Data(#"{"value":"hello"}"#.utf8)
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "application/json",
                    "Content-Length": String(body.count),
                ],
                body: body
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            token: "secret",
            deviceToken: "device",
            session: stub.session,
            retryPolicy: RetryPolicy(),
            responseTemporaryDirectory: directory,
            legacyDecodeGate: gate
        )
        let task = Task {
            try await client.send(
                try request(client),
                as: SlowDecodable.self,
                maxBytes: 4096,
                spillThreshold: 8
            )
        }
        #expect(await SlowDecodeState.control.started.wait(timeout: 5))
        #expect(await gate.activePermitCount == 1)
        task.cancel()
        SlowDecodeState.control.proceed.signal()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(await gate.activePermitCount == 0)
        #expect(entries(in: directory).isEmpty)
    }
}
