import Foundation
import Observation

@MainActor
@Observable
public final class DevicesStore {
    public private(set) var devices: [UserDevice] = []
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { try await client.devices() }
        guard loadState.finishRequest(id) else { return }
        guard let outcome else { return }
        if let value = outcome.applyPrimary(to: &loadState, since: revision) {
            devices = value
        }
    }

    @discardableResult
    public func rename(id: String, name: String?, client: MarinerClient) async -> Bool {
        await mutate(client: client) {
            try await client.renameDevice(id: id, name: name)
        }
    }

    @discardableResult
    public func merge(id: String, into targetId: String, client: MarinerClient) async -> Bool {
        await mutate(client: client) {
            try await client.mergeDevice(id: id, targetId: targetId)
        }
    }

    @discardableResult
    public func revoke(id: String, client: MarinerClient) async -> Bool {
        await mutate(client: client) {
            try await client.revokeDevice(id: id)
        }
    }

    private func mutate(
        client: MarinerClient,
        action: () async throws -> Void
    ) async -> Bool {
        loadState.errorMessage = nil
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { try await action() }
        guard let outcome else { return false }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else { return false }
        guard !loadState.authExpired else { return false }
        await load(client: client)
        return loadState.errorMessage == nil
    }
}
