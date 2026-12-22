import Foundation
import MarinerKit

/// Transient sign-in form state. Passwords live only in this value while the
/// sign-in screen is visible; nothing here is persisted.
struct MacLoginForm: Equatable, Sendable {
    var serverAddress: String
    var username: String
    var password: String

    init(restoredAddress: String? = MacLoginForm.restoredAddressForLaunch()) {
        serverAddress = restoredAddress ?? ""
        username = ""
        password = ""
    }

    /// Restores the saved server address for normal launches. Hosted test
    /// views start empty so they never read or rewrite the real defaults store.
    static func restoredAddressForLaunch() -> String? {
        #if DEBUG
        if MacHostedTestRunner.isActive { return nil }
        #endif
        return ServerAddress.restoreLastAddress()
    }

    var canSubmit: Bool {
        !serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var effectiveHTTPAddress: String? {
        ServerAddress.effectiveHTTPAddress(serverAddress)
    }

    var showsCleartextWarning: Bool {
        effectiveHTTPAddress != nil
    }
}
