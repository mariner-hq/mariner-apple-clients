import Foundation
import Observation

@MainActor
@Observable
public final class DevicesStore {
    public private(set) var devices: [UserDevice] = []
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    public private(set) var authExpired = false

    public init() {}

    public func load(client: MarinerClient) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            devices = try await client.devices()
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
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
        errorMessage = nil
        do {
            try await action()
            await load(client: client)
            return errorMessage == nil
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            errorMessage = error.localizedDescription
        }
        return false
    }
}
