import Foundation
import Observation

@MainActor
@Observable
public final class PersonDetailStore {
    public private(set) var person: Person?
    public private(set) var authExpired = false

    public init() {}

    public func load(personId: String, client: MarinerClient) async {
        do {
            person = try await client.person(id: personId)
            authExpired = false
        } catch MarinerError.unauthorized {
            authExpired = true
        } catch {
            person = nil
        }
    }
}
