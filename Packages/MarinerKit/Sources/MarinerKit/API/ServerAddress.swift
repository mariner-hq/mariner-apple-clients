import Foundation

/// Normalises the address a person types into a Mariner server base URL.
public enum ServerAddress {
    /// Accepts `host`, `host:port`, or a full `http(s)://` URL. A missing
    /// scheme defaults to `http://` so LAN servers work without setup. Query
    /// strings, fragments, and trailing slashes are dropped; a path prefix
    /// (a reverse proxy mount) is preserved.
    public static func normalize(_ input: String) -> URL? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        if !raw.contains("://") {
            raw = "http://\(raw)"
        }

        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else { return nil }

        components.scheme = scheme
        components.query = nil
        components.fragment = nil

        while components.path.count > 1 && components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        if components.path == "/" {
            components.path = ""
        }

        return components.url
    }

    /// True for a plain-HTTP address that is not loopback or `.local`; callers
    /// show a warning before sending credentials over an untrusted network.
    public static func isCleartextRemote(_ input: String) -> Bool {
        guard let url = normalize(input),
              url.scheme?.lowercased() == "http",
              let host = url.host?.lowercased()
        else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return false
        }
        return true
    }
}
