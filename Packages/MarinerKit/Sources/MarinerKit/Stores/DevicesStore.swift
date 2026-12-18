import Foundation
import Observation

@MainActor
@Observable
public final class DevicesStore {
    private enum Mutation {
        case rename(id: String, name: String?)
        case merge(sourceId: String, targetId: String)
        case revoke(id: String)
    }

    public private(set) var devices: [UserDevice] = []
    private var loadState = StoreLoadState()
    @ObservationIgnored private var pendingLoadMutations: [Mutation] = []
    @ObservationIgnored private var renameSequence: UInt64 = 0
    @ObservationIgnored private var lastAppliedRename: [String: UInt64] = [:]
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    public init() {}

    public func load(client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        pendingLoadMutations.removeAll()
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { try await client.devices() }
        guard loadState.finishRequest(id) else { return }
        let mutations = pendingLoadMutations
        pendingLoadMutations.removeAll()
        guard let outcome else { return }
        if let value = outcome.applyPrimary(to: &loadState, since: revision) {
            var merged = value
            for mutation in mutations {
                apply(mutation, to: &merged)
            }
            devices = merged
        }
    }

    @discardableResult
    public func rename(id: String, name: String?, client: MarinerClient) async -> Bool {
        renameSequence &+= 1
        let order = renameSequence
        return await mutate(
            .rename(id: id, name: name),
            renameOrder: (id, order),
            client: client
        ) {
            try await client.renameDevice(id: id, name: name)
        }
    }

    @discardableResult
    public func merge(id: String, into targetId: String, client: MarinerClient) async -> Bool {
        await mutate(.merge(sourceId: id, targetId: targetId), client: client) {
            try await client.mergeDevice(id: id, targetId: targetId)
        }
    }

    @discardableResult
    public func revoke(id: String, client: MarinerClient) async -> Bool {
        await mutate(.revoke(id: id), client: client) {
            try await client.revokeDevice(id: id)
        }
    }

    private func mutate(
        _ mutation: Mutation,
        renameOrder: (id: String, order: UInt64)? = nil,
        client: MarinerClient,
        action: () async throws -> Void
    ) async -> Bool {
        loadState.errorMessage = nil
        let revision = loadState.authRevision
        let outcome = await StoreOperation.cancellable { try await action() }
        guard let outcome else { return false }
        if let renameOrder,
           !outcome.isUnauthorized,
           renameOrder.order < (lastAppliedRename[renameOrder.id] ?? 0) {
            return false
        }
        guard outcome.applyMutation(to: &loadState, since: revision) != nil else { return false }
        if let renameOrder {
            lastAppliedRename[renameOrder.id] = renameOrder.order
        }
        record(mutation)
        if !loadState.isLoading {
            await load(client: client)
        }
        return loadState.errorMessage == nil
    }

    private func record(_ mutation: Mutation) {
        if loadState.isLoading {
            pendingLoadMutations.append(mutation)
        }
        apply(mutation, to: &devices)
    }

    private func apply(_ mutation: Mutation, to list: inout [UserDevice]) {
        switch mutation {
        case let .rename(id, name):
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            let old = list[index]
            list[index] = UserDevice(
                id: old.id,
                kind: old.kind,
                label: old.label,
                name: name,
                platform: old.platform,
                browser: old.browser,
                activeSessionCount: old.activeSessionCount,
                sessionCount: old.sessionCount,
                lastSeenAt: old.lastSeenAt
            )
        case let .merge(sourceId, targetId):
            guard let sourceIndex = list.firstIndex(where: { $0.id == sourceId }) else { return }
            let source = list[sourceIndex]
            list.remove(at: sourceIndex)
            guard let targetIndex = list.firstIndex(where: { $0.id == targetId }) else { return }
            let target = list[targetIndex]
            list[targetIndex] = UserDevice(
                id: target.id,
                kind: target.kind,
                label: target.label,
                name: target.name,
                platform: target.platform,
                browser: target.browser,
                activeSessionCount: target.activeSessionCount + source.activeSessionCount,
                sessionCount: target.sessionCount + source.sessionCount,
                lastSeenAt: max(target.lastSeenAt, source.lastSeenAt)
            )
        case let .revoke(id):
            list.removeAll { $0.id == id }
        }
    }
}
