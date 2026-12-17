import Foundation
import Observation

@MainActor
@Observable
public final class PersonDetailStore {
    public private(set) var person: Person?
    public private(set) var authExpired = false

    public init() {}

    public func load(personId: String, client: MarinerClient) async {
        let outcome = await StoreOperation.run { try await client.person(id: personId) }
        switch outcome {
        case let .success(value):
            person = value
            authExpired = false
        case .unauthorized:
            authExpired = true
        case .failure:
            person = nil
            MarinerLog.store.info("Person detail could not be loaded")
        }
    }
}
