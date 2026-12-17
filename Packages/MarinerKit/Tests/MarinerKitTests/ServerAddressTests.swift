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
}
