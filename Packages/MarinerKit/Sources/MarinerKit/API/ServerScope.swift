import Foundation

/// Compare path segments as bytes: Swift String equality would also accept
/// Unicode-equivalent spellings that a reverse proxy may route differently.
struct ServerScope: Sendable {
    private let base: URL
    private let mount: [String]

    init?(_ base: URL) {
        guard Self.isWebURL(base), base.query == nil, base.fragment == nil,
              let segments = Self.segments(base), !segments.contains(where: { $0.contains("/") })
        else { return nil }
        self.base = base
        mount = segments
    }

    func contains(_ url: URL) -> Bool {
        guard Self.isWebURL(url), Self.sameOrigin(base, url),
              let segments = Self.segments(url)
        else { return false }
        return segments.starts(with: mount) { $0.utf8.elementsEqual($1.utf8) }
    }

    private static func effectivePort(of url: URL) -> Int? {
        if let port = url.port { return port }
        // Foundation also reports nil for an explicit port that overflows Int.
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.rangeOfPort == nil else { return nil }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host()?.lowercased() == rhs.host()?.lowercased()
            && effectivePort(of: lhs) == effectivePort(of: rhs)
    }

    static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty, !host.contains("%"),
              url.user == nil, url.password == nil,
              let port = effectivePort(of: url), (1...65535).contains(port)
        else { return false }
        return true
    }

    /// Validate before relative resolution can remove dot segments. An encoded
    /// slash in an item ID is legal, but must never hide traversal or match a
    /// mount boundary. Reject nested encoding rather than guessing decode depth.
    static func safePath(_ encoded: String) -> Bool {
        guard let path = encoded.removingPercentEncoding,
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.utf8.contains(UInt8(ascii: "\\")),
              !path.utf8.contains(UInt8(ascii: "%"))
        else { return false }
        return !path.utf8.split(separator: UInt8(ascii: "/")).contains { segment in
            let name = segment.prefix { $0 != UInt8(ascii: ";") }
            return name.elementsEqual(".".utf8) || name.elementsEqual("..".utf8)
        }
    }

    private static func segments(_ url: URL) -> [String]? {
        let path = url.absoluteURL.path(percentEncoded: true)
        guard safePath(path) else { return nil }
        var parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.first == "" { parts.removeFirst() }
        while parts.last == "" { parts.removeLast() }
        return parts.compactMap { $0.removingPercentEncoding }
    }
}
