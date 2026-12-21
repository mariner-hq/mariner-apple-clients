import Foundation
import MarinerKit

/// Transient sign-in form state. Passwords live only in this value while the
/// sign-in screen is visible; nothing here is persisted.
struct MacLoginForm: Equatable, Sendable {
    var serverAddress: String
    var username: String
    var password: String

    init(restoredAddress: String? = ServerAddress.restoreLastAddress()) {
        serverAddress = restoredAddress ?? ""
        username = ""
        password = ""
    }

    var canSubmit: Bool {
        !serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var showsCleartextWarning: Bool {
        ServerAddress.isCleartextRemote(serverAddress)
    }
}
