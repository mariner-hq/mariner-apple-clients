import Foundation
import Testing
@testable import MarinerKit

@Suite("ServerAddress")
struct ServerAddressTests {
    @Test("keeps an http URL and drops trailing slashes")
    func httpURL() {
        let url = ServerAddress.normalize("http://localhost:7797/")
        #expect(url?.absoluteString == "http://localhost:7797")
    }

    @Test("adds http:// when the scheme is missing")
    func missingScheme() {
        let url = ServerAddress.normalize("192.168.1.20:7797")
        #expect(url?.absoluteString == "http://192.168.1.20:7797")
    }

    @Test("keeps a reverse-proxy path prefix")
    func pathPrefix() {
        let url = ServerAddress.normalize("https://media.example.com/mariner/")
        #expect(url?.absoluteString == "https://media.example.com/mariner")
    }

    @Test("strips query strings and fragments")
    func stripsQueryAndFragment() {
        let url = ServerAddress.normalize("https://media.example.com/?x=1#top")
        #expect(url?.absoluteString == "https://media.example.com")
    }

    @Test("rejects empty and unsupported schemes")
    func rejectsInvalid() {
        #expect(ServerAddress.normalize("   ") == nil)
        #expect(ServerAddress.normalize("ftp://example.com") == nil)
        #expect(ServerAddress.normalize("http://") == nil)
    }

    @Test("flags cleartext non-local servers but not loopback or local names")
    func cleartextRemote() {
        #expect(!ServerAddress.isCleartextRemote("http://localhost:7797"))
        #expect(!ServerAddress.isCleartextRemote("http://127.0.0.1:7797"))
        #expect(!ServerAddress.isCleartextRemote("http://media.local:7797"))
        #expect(!ServerAddress.isCleartextRemote("https://media.example.com"))
        #expect(ServerAddress.isCleartextRemote("http://media.example.com:7797"))
        #expect(!ServerAddress.isCleartextRemote("not a url"))
    }

    @Test("preserves supported hosts, schemes, ports and mount prefixes")
    func preservesSupportedAddresses() throws {
        let cases: [(input: String, expected: String)] = [
            ("http://media.example.com:7797/mount/", "http://media.example.com:7797/mount"),
            ("https://media.example.com:8443/mount/", "https://media.example.com:8443/mount"),
            ("media.example.com:443/mount/", "http://media.example.com:443/mount"),
            ("192.168.1.20:7797", "http://192.168.1.20:7797"),
            ("printer.local", "http://printer.local"),
            ("printer.local:7797/proxy/", "http://printer.local:7797/proxy"),
            ("localhost:7797/mount/", "http://localhost:7797/mount"),
            ("127.0.0.1:7797/mount", "http://127.0.0.1:7797/mount"),
            ("http://[2001:db8::1]:7797/proxy/", "http://[2001:db8::1]:7797/proxy"),
            ("[2001:db8::1]:7797/proxy/", "http://[2001:db8::1]:7797/proxy"),
            ("https://[2001:db8::1]:8443/proxy/", "https://[2001:db8::1]:8443/proxy"),
            ("HTTPS://media.example.com/mount/", "https://media.example.com/mount"),
        ]
        for entry in cases {
            let url = try #require(ServerAddress.normalize(entry.input), "\(entry.input)")
            #expect(url.absoluteString == entry.expected, "\(entry.input)")
            #expect(url.scheme == (entry.expected.hasPrefix("https") ? "https" : "http"), "\(entry.input)")
        }
    }

    @Test("identifies effective HTTP including inferred local and loopback hosts before credentials")
    func effectiveHTTPAddress() throws {
        #expect(ServerAddress.effectiveHTTPAddress("printer.local") == "http://printer.local")
        #expect(ServerAddress.effectiveHTTPAddress("printer.local:7797/proxy/") == "http://printer.local:7797/proxy")
        #expect(ServerAddress.effectiveHTTPAddress("http://localhost:7797/mount/") == "http://localhost:7797/mount")
        #expect(ServerAddress.effectiveHTTPAddress("192.168.1.20:7797") == "http://192.168.1.20:7797")
        #expect(ServerAddress.effectiveHTTPAddress("[2001:db8::1]:7797/proxy") == "http://[2001:db8::1]:7797/proxy")
        #expect(ServerAddress.usesHTTP("printer.local"))
        #expect(ServerAddress.usesHTTP("http://media.example.com:7797"))
        #expect(!ServerAddress.usesHTTP("https://media.example.com:8443/mount"))
        #expect(ServerAddress.effectiveHTTPAddress("https://media.example.com") == nil)
        #expect(ServerAddress.effectiveHTTPAddress("ftp://media.example.com") == nil)
        #expect(ServerAddress.effectiveHTTPAddress("") == nil)
        #expect(ServerAddress.effectiveHTTPAddress("http://") == nil)
    }
}
