import Observation
import Synchronization

/// Compatibility access for callers without a SwiftUI environment. Track
/// synchronous reads even outside the main actor (for example API errors).
final class RuntimeSnapshot<Value: Sendable>: Observable, Sendable {
    private let registrar = ObservationRegistrar()
    private let storage: Mutex<Value>

    init(_ initial: Value) {
        storage = Mutex(initial)
    }

    var value: Value {
        get {
            registrar.access(self, keyPath: \.value)
            return storage.withLock { $0 }
        }
        set {
            registrar.withMutation(of: self, keyPath: \.value) {
                storage.withLock { $0 = newValue }
            }
        }
    }
}
