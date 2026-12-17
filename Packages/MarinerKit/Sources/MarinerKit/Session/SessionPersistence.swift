import CryptoKit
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
    private let record: any SessionRecord
    private let removalKey: String

    public init(
        service: String = "com.marinerhq.mariner",
        account: String = "session"
    ) {
        self.init(service: service, account: account, record: KeychainRecord(service: service, account: account))
    }

    init(service: String, account: String, record: any SessionRecord) {
        self.service = service
        self.account = account
        self.record = record
        let identifier = Data("\(service.utf8.count):\(service)\(account)".utf8)
        removalKey = "mariner.pendingRemoval." + Data(SHA256.hash(data: identifier)).base64EncodedString()
    }

    public func load() -> PersistedSession? {
        // Never consult a record whose removal failed, even before first
        // unlock. Retry deletion on each launch until Keychain is available.
        if UserDefaults.standard.bool(forKey: removalKey) {
            clear()
            return nil
        }
        guard let data = record.read() else { return nil }
        do {
            return try JSONDecoder().decode(PersistedSession.self, from: data)
        } catch {
            clear()
            MarinerLog.session.error("Unreadable keychain session record")
            return nil
        }
    }

    public func save(_ session: PersistedSession) throws {
        try record.write(JSONEncoder().encode(session))
        UserDefaults.standard.removeObject(forKey: removalKey)
    }

    public func clear() {
        // The only value outside Keychain is a non-secret deletion intent.
        // Mark before deleting so interruption or a locked item fails closed.
        UserDefaults.standard.set(true, forKey: removalKey)
        let status = record.delete()
        guard status == errSecSuccess || status == errSecItemNotFound else {
            MarinerLog.session.error("Keychain session clear failed with status \(status, privacy: .public)")
            return
        }
        UserDefaults.standard.removeObject(forKey: removalKey)
    }
}

protocol SessionRecord: Sendable {
    func read() -> Data?
    func write(_ data: Data) throws
    func delete() -> OSStatus
}

private struct KeychainRecord: SessionRecord {
    let service: String
    let account: String

    func read() -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    func write(_ data: Data) throws {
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

    func delete() -> OSStatus {
        SecItemDelete(baseQuery as CFDictionary)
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
