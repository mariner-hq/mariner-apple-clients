import Foundation
import Testing
@testable import MarinerKit

@Suite("Stub sessions")
struct StubSessionTests {
    private let baseURL = URL(string: "http://mariner.test:7797")!

    @Test("separate stub sessions keep handlers isolated under concurrency")
    func isolatedSessions() async throws {
        let stubA = StubSession { request in
            #expect(request.value(forHTTPHeaderField: MockURLProtocol.sessionHeader) == nil)
            return .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("alpha".utf8))
        }
        let stubB = StubSession { _ in
            .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("beta".utf8))
        }
        defer {
            stubA.invalidate()
            stubB.invalidate()
        }

        let clientA = MarinerClient(baseURL: baseURL, token: "a", session: stubA.session)
        let clientB = MarinerClient(baseURL: baseURL, token: "b", session: stubB.session)

        async let dataA = clientA.fetchData(path: "api/v1/sample")
        async let dataB = clientB.fetchData(path: "api/v1/sample")
        let (first, second) = try await (dataA, dataB)
        #expect(String(data: first, encoding: .utf8) == "alpha")
        #expect(String(data: second, encoding: .utf8) == "beta")

        stubA.setHandler { _ in
            .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("alpha-updated".utf8))
        }
        let updatedA = try await clientA.fetchData(path: "api/v1/sample")
        let unchangedB = try await clientB.fetchData(path: "api/v1/sample")
        #expect(String(data: updatedA, encoding: .utf8) == "alpha-updated")
        #expect(String(data: unchangedB, encoding: .utf8) == "beta")
    }

    @Test("an unregistered stub session does not inherit another test's handler")
    func invalidatedSessionIsIsolated() async {
        let isolated = StubSession()
        defer { isolated.invalidate() }
        let client = MarinerClient(baseURL: baseURL, session: isolated.session)
        isolated.invalidate()

        await #expect(throws: MarinerError.self) {
            _ = try await client.fetchData(path: "api/v1/sample")
        }
    }
}
