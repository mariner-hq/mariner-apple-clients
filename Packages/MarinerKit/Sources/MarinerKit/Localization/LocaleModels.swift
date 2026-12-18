import Foundation

/// Shipped interface locales, matching the server web bundles and order.
public enum AppLocale: String, CaseIterable, Sendable, Hashable {
    case en
    case fr
    case de
    case ar
    case es
    case pt

    public var nativeName: String {
        switch self {
        case .en: "English"
        case .fr: "Français"
        case .de: "Deutsch"
        case .ar: "العربية"
        case .es: "Español"
        case .pt: "Português"
        }
    }

    public var direction: LocaleDirection {
        self == .ar ? .rtl : .ltr
    }

    public var foundationLocale: Locale {
        Locale(identifier: rawValue)
    }
}

public enum LocaleDirection: String, Sendable, Equatable {
    case ltr
    case rtl
}

/// Payload embedded in `/api/v1/locale/boot.js` before the SPA boots.
public struct LocaleBootPayload: Decodable, Sendable, Equatable {
    public let serverDefault: String
    public let acceptLanguage: String
    public let profileLanguage: String

    public init(serverDefault: String = "en", acceptLanguage: String = "", profileLanguage: String = "") {
        self.serverDefault = serverDefault
        self.acceptLanguage = acceptLanguage
        self.profileLanguage = profileLanguage
    }

    /// Extracts the JSON payload from `window.__MARINER_LOCALE__=<json>;`.
    public static func parseBootScript(_ script: String) throws -> LocaleBootPayload {
        let prefix = "window.__MARINER_LOCALE__="
        guard let start = script.range(of: prefix) else {
            throw MarinerError.decoding("locale boot script shape")
        }
        let remainder = script[start.upperBound...]
        guard let end = remainder.lastIndex(of: ";") else {
            throw MarinerError.decoding("locale boot script terminator")
        }
        let json = String(remainder[..<end])
        do {
            return try JSONDecoder().decode(LocaleBootPayload.self, from: Data(json.utf8))
        } catch {
            throw MarinerError.decoding(String(describing: error))
        }
    }
}

public enum LocaleSource: String, Sendable, Equatable {
    case profile
    case device
    case server
    case fallback
}

public struct LocaleResolution: Sendable, Equatable {
    public let locale: AppLocale
    public let direction: LocaleDirection
    public let source: LocaleSource

    public init(locale: AppLocale, source: LocaleSource) {
        self.locale = locale
        self.direction = locale.direction
        self.source = source
    }
}

/// Pure locale resolution mirroring the web client: profile override, then
/// device `Accept-Language`, then the server default, then English.
public enum LocaleResolver {
    public static let defaultLocale: AppLocale = .en

    public static func matchLocale(_ tag: String) -> AppLocale? {
        let base = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? ""
        return AppLocale(rawValue: base)
    }

    /// Highest-weight supported locale from an `Accept-Language` header.
    /// Regional tags map to their base language; `q=0` and malformed entries
    /// are ignored; ties keep header order.
    public static func matchAcceptLanguage(_ header: String) -> AppLocale? {
        var candidates: [(locale: AppLocale, quality: Double, order: Int)] = []
        for (order, segment) in header.split(separator: ",").enumerated() {
            let parts = segment.split(separator: ";").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard let tag = parts.first, !tag.isEmpty, tag != "*" else { continue }
            guard let locale = matchLocale(tag) else { continue }
            var quality = 1.0
            var rejected = false
            for param in parts.dropFirst() {
                guard param.lowercased().hasPrefix("q=") else { continue }
                guard let parsed = Double(param.dropFirst(2)),
                      parsed.isFinite, parsed >= 0, parsed <= 1
                else {
                    rejected = true
                    break
                }
                if parsed <= 0 {
                    rejected = true
                    break
                }
                quality = parsed
            }
            if rejected { continue }
            candidates.append((locale, quality, order))
        }
        candidates.sort { lhs, rhs in
            lhs.quality != rhs.quality ? lhs.quality > rhs.quality : lhs.order < rhs.order
        }
        return candidates.first?.locale
    }

    public static func resolve(
        profileLanguage: String?,
        acceptLanguage: String?,
        serverDefault: String?
    ) -> LocaleResolution {
        if let profile = profileLanguage.flatMap(matchLocale) {
            return LocaleResolution(locale: profile, source: .profile)
        }
        if let accept = acceptLanguage, let device = matchAcceptLanguage(accept) {
            return LocaleResolution(locale: device, source: .device)
        }
        if let server = serverDefault.flatMap(matchLocale) {
            return LocaleResolution(locale: server, source: .server)
        }
        return LocaleResolution(locale: defaultLocale, source: .fallback)
    }
}
