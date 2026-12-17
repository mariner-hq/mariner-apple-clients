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
        guard !loadState.isLoading else { return }
        loadState.beginLoad()
        defer { loadState.finishLoad() }
        let outcome = await StoreOperation.run { try await client.devices() }
        if let value = outcome.applyPrimary(to: &loadState) {
            devices = value
        }
    }

    @discardableResult
    public func rename(id: String, name: String?, client: MarinerClient) async -> Bool {
        await mutate(client: client) { try await client.renameDevice(id: id, name: name) }
    }

    @discardableResult
    public func merge(id: String, into targetId: String, client: MarinerClient) async -> Bool {
        await mutate(client: client) { try await client.mergeDevice(id: id, targetId: targetId) }
    }

    @discardableResult
    public func revoke(id: String, client: MarinerClient) async -> Bool {
        await mutate(client: client) { try await client.revokeDevice(id: id) }
    }

    private func mutate(
        client: MarinerClient,
        action: () async throws -> Void
    ) async -> Bool {
        loadState.errorMessage = nil
        let outcome = await StoreOperation.run { try await action() }
        guard outcome.applyMutation(to: &loadState) != nil else { return false }
        await load(client: client)
        return loadState.errorMessage == nil
    }
}
