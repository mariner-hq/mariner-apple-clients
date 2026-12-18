import Foundation

/// A selection owns both its save and the following boot. Background reads
/// cannot supersede it. A newer selection or a session reset can.
struct AppearanceRequests {
    private var active: UUID?
    private var selecting = false

    mutating func begin(selection: Bool = false) -> UUID? {
        guard !Task.isCancelled, selection || !selecting else { return nil }
        let id = UUID()
        active = id
        selecting = selection
        return id
    }

    var isPending: Bool { active != nil }

    func accepts(_ id: UUID) -> Bool {
        owns(id) && !Task.isCancelled
    }

    func owns(_ id: UUID) -> Bool { active == id }

    mutating func finish(_ id: UUID) {
        if active == id { self = AppearanceRequests() }
    }
}

/// Standalone stores can follow successive clients. Once bound by the app,
/// even a task that starts after its session was retired must be rejected.
enum AppearanceSession: Equatable {
    case standalone(UUID? = nil)
    case bound(UUID?)

    /// A resumed request may verify ownership but must never rebind the store.
    func matches(_ client: MarinerClient) -> Bool {
        switch self {
        case .standalone(let id), .bound(let id): id == client.cacheNamespace
        }
    }

    mutating func accept(_ client: MarinerClient, onChange: () -> Void) -> Bool {
        guard !Task.isCancelled else { return false }
        switch self {
        case .bound(let id):
            return id == client.cacheNamespace
        case .standalone(let id):
            if let id, id != client.cacheNamespace { onChange() }
            self = .standalone(client.cacheNamespace)
            return true
        }
    }
}
