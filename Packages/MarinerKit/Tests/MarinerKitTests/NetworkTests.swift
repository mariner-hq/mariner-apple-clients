import Foundation
import Testing
@testable import MarinerKit

/// Every test that installs a `MockURLProtocol` handler lives under this one
/// serialized suite: the protocol stub is process-global, so two concurrent
/// suites would otherwise overwrite each other's handler.
@Suite("Network", .serialized)
struct NetworkTests {
}

extension SessionStore.State {
    var isSignedOut: Bool {
        if case .signedOut = self { return true }
        return false
    }
}
