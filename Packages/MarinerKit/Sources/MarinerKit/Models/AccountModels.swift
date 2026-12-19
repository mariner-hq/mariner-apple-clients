import Foundation

/// A viewer profile as exposed by `GET /api/v1/auth/me` and login.
public struct UserProfile: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let kind: String
    public let avatarKey: String?
    public let maxContentRating: String?
    public let themeId: String?

    public init(
        id: String,
        displayName: String,
        kind: String,
        avatarKey: String? = nil,
        maxContentRating: String? = nil,
        themeId: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.avatarKey = avatarKey
        self.maxContentRating = maxContentRating
        self.themeId = themeId
    }
}

/// A Mariner account as exposed by the API. Password and PIN hashes never
/// appear in responses.
public struct User: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let username: String
    public let displayName: String?
    public let isAdmin: Bool
    public let profile: UserProfile

    public init(
        id: String,
        username: String,
        displayName: String? = nil,
        isAdmin: Bool,
        profile: UserProfile
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.isAdmin = isAdmin
        self.profile = profile
    }

    /// Profile display name, account display name, then username.
    public var effectiveDisplayName: String {
        if let profile = profile.displayName.trimmedNonEmpty {
            return profile
        }
        if let displayName = displayName?.trimmedNonEmpty {
            return displayName
        }
        return username
    }
}

/// Response body of `POST /api/v1/auth/login`.
public struct AuthResponse: Decodable, Sendable, Hashable {
    public let token: String
    public let user: User

    public init(token: String, user: User) {
        self.token = token
        self.user = user
    }
}

/// Login result including the server-issued device token (when the login
/// response set the `mariner_device` cookie; native clients resend it through
/// `X-Mariner-Device`).
public struct LoginResult: Sendable, Hashable {
    public let auth: AuthResponse
    public let deviceToken: String?

    public init(auth: AuthResponse, deviceToken: String?) {
        self.auth = auth
        self.deviceToken = deviceToken
    }
}

extension String {
    /// The string without leading/trailing whitespace, or nil when empty.
    public var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Built-in avatar manifest mirroring the server's WebP assets. Unknown keys
/// fall back to initials instead of requesting a missing portrait.
public enum AvatarCatalog {
    public static let portraitKeys: [String] = ["38", "39"]

    public static let crewKeys: [String] = [
        "1", "1-1", "1-2",
        "2", "2-1", "2-2",
        "3", "3-1", "3-2",
        "4", "4-1", "4-2",
        "5", "5-1", "5-2",
        "6", "6-1", "6-2",
        "7", "7-1", "7-2",
        "8", "8-1", "8-2",
        "9", "9-1", "9-2",
        "10", "10-1", "10-2",
        "11", "11-1",
        "12", "12-1", "12-2",
        "13", "13-1", "13-2",
        "14", "14-1", "14-2",
        "15", "15-1", "15-2",
        "16", "16-1",
        "17", "17-1",
        "18", "18-1",
        "19", "19-1",
        "20", "20-1",
        "21", "21-1",
        "22", "22-1",
        "23", "23-1",
        "24", "24-1",
        "25", "25-1",
        "26", "26-1",
        "27", "27-1",
        "28", "28-1",
        "29", "29-1",
        "30", "30-1",
        "31",
        "32", "33", "34", "35", "36", "37",
    ]

    public static let keys: [String] = portraitKeys + crewKeys

    /// The key when it names a built-in avatar, otherwise nil for initials.
    public static func normalizedKey(_ key: String?) -> String? {
        guard let trimmed = key?.trimmedNonEmpty, keys.contains(trimmed) else { return nil }
        return trimmed
    }
}
