import Foundation
import Observation

@MainActor
@Observable
public final class PersonDetailStore {
    public private(set) var person: Person?
    private var loadState = StoreLoadState()
    public var isLoading: Bool { loadState.isLoading }
    public var errorMessage: String? { loadState.errorMessage }
    public var authExpired: Bool { loadState.authExpired }

    private var activePersonId: String?

    public init() {}

    public func load(personId: String, client: MarinerClient) async {
        guard let id = loadState.startRequest() else { return }
        if activePersonId != personId {
            activePersonId = personId
            person = nil
        }
        let outcome = await StoreOperation.cancellable { try await client.person(id: personId) }
        if loadState.finishRequest(id), activePersonId == personId,
           let value = outcome?.applyPrimary(to: &loadState) {
            person = value
        }
    }
}
