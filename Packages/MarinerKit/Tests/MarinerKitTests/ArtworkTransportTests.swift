import Foundation
import Testing
@testable import MarinerKit

@Suite("Artwork transport")
struct ArtworkTransportTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    private func client(_ stub: StubSession) -> MarinerClient {
        MarinerClient(
            baseURL: baseURL,
            token: "secret",
            deviceToken: "device",
            session: stub.session
        )
    }

    @Test("rejects an oversized declared body before accepting it")
    func declaredOversize() async {
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: [
                    "Content-Type": "image/jpeg",
                    "Content-Length": "1025",
                ],
                body: Data(repeating: 0x2A, count: 1025)
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.fetchImageData(path: "/art/poster", maxBytes: 1024)
        }
    }

    @Test("rejects a streamed body over the byte ceiling without a content length")
    func streamedOversize() async {
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "image/jpeg"],
                body: Data(repeating: 0x2A, count: 4096),
                chunkSize: 512
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.fetchImageData(path: "/art/poster", maxBytes: 1024)
        }
    }

    @Test("accepts a body exactly at the byte ceiling")
    func exactCeiling() async throws {
        let body = Data(repeating: 0x2A, count: 1024)
        let stub = StubSession { _ in
            .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: body)
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let data = try await client.fetchImageData(path: "/art/poster", maxBytes: 1024)
        #expect(data == body)
    }

    @Test("oversized error responses still map to the HTTP status")
    func oversizedErrorMapsStatus() async {
        let stub = StubSession { _ in
            .init(
                status: 401,
                headers: ["Content-Type": "application/json"],
                body: Data(repeating: 0x20, count: 2048)
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        await #expect(throws: MarinerError.unauthorized) {
            _ = try await client.fetchImageData(path: "/art/poster", maxBytes: 1024)
        }
    }

    @Test("does not retry an oversized image response")
    func oversizedIsNotRetried() async {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(
                status: 200,
                headers: ["Content-Type": "image/jpeg"],
                body: Data(repeating: 0x2A, count: 2048)
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            session: stub.session,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.invalidResponse) {
            _ = try await client.fetchImageData(path: "/art/poster", maxBytes: 1024)
        }
        #expect(log.requests.count == 1)
    }

    @Test("drains a transient bounded image failure once before returning bytes")
    func boundedRetry() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return log.requests.count == 1
                ? .init(status: 503, json: #"{"code":"busy","message":"try later"}"#)
                : .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([1, 2, 3]))
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            session: stub.session,
            retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
        )
        let data = try await client.fetchImageData(path: "/art/poster", maxBytes: 1024)
        #expect(data == Data([1, 2, 3]))
        #expect(log.requests.count == 2)
    }

    @Test("oversized transient error bodies keep the status retry path")
    func oversizedTransientRetry() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return log.requests.count == 1
                ? .init(
                    status: 503,
                    headers: ["Content-Type": "application/json"],
                    body: Data(repeating: 0x20, count: 2048)
                )
                : .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([1, 2, 3]))
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: baseURL,
            session: stub.session,
            retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
        )
        let data = try await client.fetchImageData(path: "/art/poster", maxBytes: 1024)
        #expect(data == Data([1, 2, 3]))
        #expect(log.requests.count == 2)
    }

    @Test("transfers a representative 1 MiB image in network-sized chunks")
    func representativeChunkedTransfer() async throws {
        let body = Data(repeating: 0x5A, count: 1024 * 1024)
        let stub = StubSession { _ in
            .init(
                status: 200,
                headers: ["Content-Type": "image/jpeg"],
                body: body,
                chunkSize: 64 * 1024
            )
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let data = try await client.fetchImageData(path: "/art/poster", maxBytes: body.count)
        #expect(data == body)
    }

    @Test("cancelling a bounded image fetch throws cancellation")
    func boundedCancellation() async {
        let barrier = ResponseBarrier()
        let stub = StubSession { _ in
            barrier.hold(.init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([1])))
        }
        defer { stub.invalidate() }
        let client = client(stub)
        let task = Task { try await client.fetchImageData(path: "/art/poster", maxBytes: 1024) }
        await barrier.waitForRequest()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        barrier.release()
    }

}
