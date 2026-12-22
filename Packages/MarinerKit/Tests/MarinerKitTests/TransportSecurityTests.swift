import Foundation
import Testing
@testable import MarinerKit

@Suite("Server trust boundary")
struct TransportSecurityTests {
    @Test("Only normalized server addresses survive edits and migration")
    func addresses() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "mariner.lastServerAddress"
        defaults.set("https://user:pass@server.test/mount/?secret=value#private", forKey: key)
        #expect(ServerAddress.restoreLastAddress(in: defaults) == "https://server.test/mount")
        #expect(defaults.string(forKey: key) == "https://server.test/mount")
        ServerAddress.remember("[::1]:7797/proxy/?x=y#frag", in: defaults)
        #expect(defaults.string(forKey: key) == "http://[::1]:7797/proxy")
        #expect(!ServerAddress.isCleartextRemote("[::1]:7797"))
        ServerAddress.remember("printer.local:7797/mount/?x=y#frag", in: defaults)
        #expect(ServerAddress.restoreLastAddress(in: defaults) == "http://printer.local:7797/mount")
        #expect(defaults.string(forKey: key) == "http://printer.local:7797/mount")
        defaults.set("https://media.example.com:8443/mount/", forKey: key)
        #expect(ServerAddress.restoreLastAddress(in: defaults) == "https://media.example.com:8443/mount")
        defaults.set("http://media.example.com:7797/mount/", forKey: key)
        #expect(ServerAddress.restoreLastAddress(in: defaults) == "http://media.example.com:7797/mount")
        ServerAddress.remember("[2001:db8::1]:7797/proxy/", in: defaults)
        #expect(defaults.string(forKey: key) == "http://[2001:db8::1]:7797/proxy")
        ServerAddress.remember("[::1]:7797/proxy/?x=y#frag", in: defaults)
        for invalid in ["https://user@server.test", "user:pass@server.test", "ftp://server.test",
                        "http://server.test:99999", "http://server.test/%2e%2e", "https://host%2fevil"] {
            #expect(ServerAddress.normalize(invalid) == nil)
            ServerAddress.remember(invalid, in: defaults)
            #expect(defaults.string(forKey: key) == "http://[::1]:7797/proxy")
        }
        defaults.set("file:///private", forKey: key)
        #expect(ServerAddress.restoreLastAddress(in: defaults) == nil)
        #expect(defaults.object(forKey: key) == nil)
    }

    @Test("Encoded traversal and malformed references never become authenticated requests")
    func adversarialURLs() throws {
        let base = try #require(URL(string: "https://example.test/mount"))
        let client = MarinerClient(baseURL: base, token: "token", deviceToken: "device")
        let copy = client
        #expect(copy.cacheNamespace == client.cacheNamespace)
        #expect(client.authenticated(token: "other", deviceToken: nil).cacheNamespace != client.cacheNamespace)
        for path in ["../other", "%2E./other", "%252e%252e/other", "x%2f..%2f..%2fother",
                     "x%5c..%5cother", "file:///private", "data:text/plain,value", "//evil.test/path",
                     "https://example.test/mount/../other", "https://user@example.test/mount/x"] {
            #expect(client.resolvedURL(forPath: path) == nil)
        }
        for address in ["https://example.test/mount-sibling", "https://example.test/mount/../other",
                        "https://example.test/mount/%2E%2e/other", "https://example.test:444/mount",
                        "https://example.test//mount/a", "http://example.test/mount",
                        "https://user@example.test/mount", "https://evil.test/mount"] {
            let url = try #require(URL(string: address))
            #expect(client.mediaRequest(for: url).headers.isEmpty)
            #expect(throws: MarinerError.invalidServerAddress) {
                try client.makeRequest(path: address, method: "POST", body: Data([1]))
            }
        }
        let scoped = try #require(URL(string: "https://EXAMPLE.test:443/mount/video"))
        #expect(client.mediaRequest(for: scoped).headers == ["Authorization": "Bearer token"])
    }

    @Test("Cross-scope redirects never replay a login, mutation, body stream or credentials")
    func redirects() throws {
        let base = try #require(URL(string: "https://example.test/mount"))
        let policy = MarinerRedirectPolicy(scope: ServerScope(base))
        let origin = base.appending(path: "api/v1/auth/login")
        let read = URLRequest(url: origin)
        var login = read
        login.httpMethod = "POST"
        login.httpBody = Data([42])
        for target in ["https://example.test/other", "https://example.test/mount2",
                       "https://cdn.test/image", "http://example.test/mount", "https://example.test:8443/mount"] {
            var next = URLRequest(url: try #require(URL(string: target)))
            next.setValue("Bearer token", forHTTPHeaderField: "Authorization")
            next.setValue("device", forHTTPHeaderField: "X-Mariner-Device")
            let clean = try #require(policy.redirect(next, from: origin, original: read))
            #expect(clean.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(clean.value(forHTTPHeaderField: "X-Mariner-Device") == nil)
            #expect(policy.redirect(next, from: origin, original: login) == nil)
            next.httpBodyStream = InputStream(data: Data([42]))
            #expect(policy.redirect(next, from: origin, original: read) == nil)
            var replay = login
            replay.url = next.url
            #expect(policy.redirect(replay, from: origin, original: login) == nil)
        }
        var local = login
        local.url = base.appending(path: "login")
        #expect(policy.redirect(local, from: origin, original: login)?.httpBody == Data([42]))
        for target in ["https://user@example.test/mount", "file:///private", "https://example.test/mount/%2e./escape"] {
            let next = URLRequest(url: try #require(URL(string: target)))
            #expect(policy.redirect(next, from: origin, original: read) == nil)
        }
    }

    @Test("Production adapter scopes both playlist polling and engine installation")
    @MainActor
    func playback() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            if request.url?.path.hasSuffix("/hls") == true {
                return .init(json: #"{"session_id":"sess1","master_playlist_url":"https://cdn.test/master.m3u8","active_tiers":[],"duration_seconds":3600,"start_seconds":0}"#)
            }
            return .init(status: 200, headers: [:], body: Data("#EXTM3U".utf8))
        }
        defer { stub.invalidate() }
        let base = try #require(URL(string: "http://media.local:7797/proxy"))
        let client = MarinerClient(baseURL: base, token: "token", deviceToken: "device", session: stub.session)
        let player = FakePlaybackPlayer()
        let service = ClientPlaybackService(client: client)
        let engine = PlaybackEngine(player: player, service: service, recordsProgress: false, clientSessionId: "test")
        await engine.prepareForLoad(itemId: "m1")
        try await engine.startDirect(itemId: "m1", resume: 0, knownDuration: 100, volume: nil)
        #expect(player.installed.first?.url.path == "/proxy/api/v1/items/m1/stream")
        #expect(player.installed.first?.headers == ["Authorization": "Bearer token"])
        try await engine.startHls(itemId: "m1", resume: 0, knownDuration: 100, volume: nil)
        let poll = try #require(log.requests.last)
        #expect(poll.url?.host == "cdn.test")
        #expect(poll.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(poll.value(forHTTPHeaderField: "X-Mariner-Device") == nil)
        #expect(player.installed.last?.url == poll.url)
        #expect(player.installed.last?.headers.isEmpty == true)
    }
}
