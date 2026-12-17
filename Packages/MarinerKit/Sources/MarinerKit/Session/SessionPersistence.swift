import Foundation
import Security

/// Everything needed to restore a signed-in session on the next launch. The
/// session token and device token live in the Keychain; no password is ever
/// stored.
public struct PersistedSession: Codable, Sendable, Equatable {
    public let serverURL: URL
    public let token: String
    public let deviceToken: String?
    public let user: User

    public init(serverURL: URL, token: String, deviceToken: String?, user: User) {
        self.serverURL = serverURL
        self.token = token
        self.deviceToken = deviceToken
        self.user = user
    }
}

public protocol SessionPersistence: Sendable {
    func load() -> PersistedSession?
    func save(_ session: PersistedSession) throws
    func clear()
}

public struct KeychainError: Error, LocalizedError, Sendable {
    public let status: Int32

    public var errorDescription: String? {
        AppLanguage.strings.keychainSave(status: status)
    }
}

/// Stores the session as one generic-password Keychain item. Device-only so a
/// session token never syncs to another device through iCloud Keychain.
public struct KeychainSessionPersistence: SessionPersistence {
    public let service: String
    public let account: String

    public init(
        service: String = "com.marinerhq.mariner",
        account: String = "session"
    ) {
        self.service = service
        self.account = account
    }

    public func load() -> PersistedSession? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        do {
            return try JSONDecoder().decode(PersistedSession.self, from: data)
        } catch {
            // A corrupt historical record must not loop forever; drop it so
            // the next sign-in can store a clean session.
            SecItemDelete(baseQuery as CFDictionary)
            MarinerLog.session.error("Dropped unreadable keychain session record")
            return nil
        }
    }

    public func save(_ session: PersistedSession) throws {
        let data = try JSONEncoder().encode(session)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError(status: updateStatus)
        }

        var insert = baseQuery
        insert.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError(status: addStatus)
        }
    }

    public func clear() {
        let status = SecItemDelete(baseQuery as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            MarinerLog.session.error("Keychain session clear failed with status \(status, privacy: .public)")
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Test-only / previews implementation backed by memory.
public final class InMemorySessionPersistence: SessionPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PersistedSession?

    public init(initial: PersistedSession? = nil) {
        self.stored = initial
    }

    public func load() -> PersistedSession? {
        lock.withLock { stored }
    }

    public func save(_ session: PersistedSession) throws {
        lock.withLock { stored = session }
    }

    public func clear() {
        lock.withLock { stored = nil }
    }
}
