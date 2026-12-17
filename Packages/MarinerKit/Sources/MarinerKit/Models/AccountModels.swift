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
