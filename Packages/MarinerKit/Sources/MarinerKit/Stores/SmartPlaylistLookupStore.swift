import Foundation
import Observation

/// Read-only lookup data shared by the smart-playlist detail summary and rule
/// editor: genre options, person search hits and resolved person names.
@MainActor
@Observable
public final class SmartPlaylistLookupStore {
    public private(set) var genres: [Genre] = []
    public private(set) var peopleResults: [Person] = []
    public private(set) var personNames: [String: String] = [:]

    private var genresState = StoreLoadState()
    private var searchState = StoreLoadState()
    private var personAuthExpired = false
    @ObservationIgnored private var personGeneration: UInt64 = 0

    public var genresLoading: Bool { genresState.isLoading }
    public var genresError: String? { genresState.errorMessage }
    public var searchLoading: Bool { searchState.isLoading }
    public var searchError: String? { searchState.errorMessage }
    public var authExpired: Bool {
        genresState.authExpired || searchState.authExpired || personAuthExpired
    }

    public init() {}

    public func loadGenres(client: MarinerClient) async {
        guard let id = genresState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable { try await client.genres() }
        if genresState.finishRequest(id), let value = outcome?.applyPrimary(to: &genresState) {
            genres = value
        }
    }

    /// Searches people with the Web picker's two-character threshold; a shorter
    /// or cleared query cancels ownership of any in-flight search.
    public func searchPeople(query: String, client: MarinerClient) async {
        guard !Task.isCancelled else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            if let id = searchState.startRequest() {
                _ = searchState.finishRequest(id)
            }
            peopleResults = []
            return
        }
        guard let id = searchState.startRequest() else { return }
        let outcome = await StoreOperation.cancellable {
            try await client.search(query: trimmed, type: nil, offset: 0, limit: 8)
        }
        guard searchState.finishRequest(id), let response = outcome?.applyPrimary(to: &searchState) else {
            return
        }
        peopleResults = response.people
        for person in response.people {
            personNames[person.id] = person.name
        }
    }

    /// Resolves stored person ids to display names; a newer request fences an
    /// older one, and missing ids fall back to the id at the call site.
    public func loadPersonNames(ids: [String], client: MarinerClient) async {
        var seen = Set<String>()
        let missing = ids.compactMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, personNames[trimmed] == nil, seen.insert(trimmed).inserted else {
                return nil
            }
            return trimmed
        }
        guard !missing.isEmpty else { return }
        personGeneration &+= 1
        let generation = personGeneration
        personAuthExpired = false
        for id in missing {
            guard generation == personGeneration, !Task.isCancelled else { return }
            do {
                let person = try await client.person(id: id)
                guard generation == personGeneration, !Task.isCancelled else { return }
                personNames[id] = person.name
            } catch {
                if case MarinerError.unauthorized = error {
                    guard generation == personGeneration else { return }
                    personAuthExpired = true
                    return
                }
            }
        }
    }
}
