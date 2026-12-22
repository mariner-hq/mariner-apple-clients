import Foundation

/// Normalises the address a person types into a Mariner server base URL.
public enum ServerAddress {
    /// Accepts `host`, `host:port`, or a full `http(s)://` URL. A missing
    /// scheme defaults to `http://` so LAN servers work without setup. Query
    /// strings, fragments, and trailing slashes are dropped; a path prefix
    /// (a reverse proxy mount) is preserved.
    public static func normalize(_ input: String) -> URL? {
        normalize(input, removingLegacyCredentials: false)
    }

    private static func normalize(_ input: String, removingLegacyCredentials: Bool) -> URL? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        let address = raw.prefix { $0 != "?" && $0 != "#" }
        if !address.contains("://") {
            guard !address.contains(":/") else { return nil }
            raw = "http://\(raw)"
        }

        guard var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              removingLegacyCredentials || (components.user == nil && components.password == nil),
              !host.contains(where: \.isWhitespace)
        else { return nil }

        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil

        while components.percentEncodedPath.hasSuffix("/") {
            components.percentEncodedPath.removeLast()
        }

        guard let url = components.url, ServerScope(url) != nil else { return nil }
        return url
    }

    private static let addressKey = "mariner.lastServerAddress"

    /// Older releases stored every keystroke. Replace that value before display.
    public static func restoreLastAddress(in defaults: UserDefaults = .standard) -> String? {
        guard let raw = defaults.string(forKey: addressKey) else { return nil }
        let clean = normalize(raw, removingLegacyCredentials: true)?.absoluteString
        if clean != raw { defaults.set(clean, forKey: addressKey) }
        return clean
    }

    public static func remember(_ address: String, in defaults: UserDefaults = .standard) {
        guard let clean = normalize(address) else { return }
        defaults.set(clean.absoluteString, forKey: addressKey)
    }

    /// The normalized effective address when it will use plain HTTP, including
    /// schemes inferred for hosts entered without one. Returns nil for HTTPS,
    /// incomplete input and unsupported addresses.
    public static func effectiveHTTPAddress(_ input: String) -> String? {
        guard let url = normalize(input), url.scheme?.lowercased() == "http" else {
            return nil
        }
        return url.absoluteString
    }

    /// True when the entered address resolves to plain HTTP, including inferred
    /// defaults for loopback, LAN and `.local` hosts.
    public static func usesHTTP(_ input: String) -> Bool {
        effectiveHTTPAddress(input) != nil
    }

    /// True for a plain-HTTP address that is not loopback or `.local`; callers
    /// show a warning before sending credentials over an untrusted network.
    public static func isCleartextRemote(_ input: String) -> Bool {
        guard let url = normalize(input),
              url.scheme?.lowercased() == "http",
              let host = url.host()?.lowercased()
        else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return false
        }
        return true
    }
}
