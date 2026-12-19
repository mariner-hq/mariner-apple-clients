import Foundation

public struct Person: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let headshotUrl: String?
    public let creditCount: Int

    public init(id: String, name: String, headshotUrl: String? = nil, creditCount: Int) {
        self.id = id
        self.name = name
        self.headshotUrl = headshotUrl
        self.creditCount = creditCount
    }
}

public struct Genre: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let itemCount: Int
    public let imageUrl: String?

    public init(id: String, name: String, itemCount: Int, imageUrl: String? = nil) {
        self.id = id
        self.name = name
        self.itemCount = itemCount
        self.imageUrl = imageUrl
    }
}

public struct SearchResponse: Decodable, Sendable, Hashable {
    public let items: [LibraryEntry]
    public let people: [Person]
    public let suggestion: String?
    public let total: Int
    public let offset: Int
    public let limit: Int

    public var hasMore: Bool {
        offset + items.count < total
    }
}

public struct PaginatedPeopleResponse: Decodable, Sendable, Hashable {
    public let people: [Person]
    public let total: Int
    public let offset: Int
    public let limit: Int

    public var hasMore: Bool {
        offset + people.count < total
    }
}

public enum PersonSortOption: String, Sendable, CaseIterable, Identifiable, Hashable {
    case credits
    case name
    case recent

    public var id: String { rawValue }

    /// The server's natural direction for this sort field. `recent` is
    /// one-directional, so the server rejects an explicit direction for it.
    public var serverDirection: String? {
        switch self {
        case .credits: "desc"
        case .name: "asc"
        case .recent: nil
        }
    }
}

/// One role accepted by the people directory's comma-separated `role` filter.
/// `actor` matches any cast credit; `director` and `writer` match crew jobs.
public enum PersonRole: String, Sendable, CaseIterable, Identifiable, Hashable {
    case actor
    case director
    case writer

    public var id: String { rawValue }

    /// Comma-separated role value in stable UI order, or nil when unfiltered.
    public static func serverValue(for roles: Set<PersonRole>) -> String? {
        let values = allCases.filter(roles.contains).map(\.rawValue)
        return values.isEmpty ? nil : values.joined(separator: ",")
    }
}

/// Compatibility single-role selector retained for callers that predate
/// multi-role directory filters. New code uses `PersonRole` sets.
public enum PersonRoleFilter: String, Sendable, CaseIterable, Identifiable, Hashable {
    case all
    case actor
    case director
    case writer

    public var id: String { rawValue }

    public var serverValue: String? {
        self == .all ? nil : rawValue
    }

    public var role: PersonRole? {
        switch self {
        case .all: nil
        case .actor: .actor
        case .director: .director
        case .writer: .writer
        }
    }

    public init(role: PersonRole) {
        switch role {
        case .actor: self = .actor
        case .director: self = .director
        case .writer: self = .writer
        }
    }
}

public extension LibraryEntry {
    /// The character or crew job this person holds on a credited entry.
    /// TV entries roll episodes up into their show and carry no per-person
    /// role, matching the server's credits page semantics.
    func creditRole(forPersonId personId: String) -> String? {
        let id = personId.trimmedNonEmpty
        guard let id else { return nil }
        let item: MediaItem
        switch self {
        case let .movie(value), let .music(value):
            item = value
        case .tv:
            return nil
        }
        if let cast = item.cast?.first(where: { $0.personId == id }),
           let character = cast.characterName?.trimmedNonEmpty {
            return character
        }
        if let crew = item.crew?.first(where: { $0.personId == id }),
           let job = crew.job.trimmedNonEmpty {
            return job
        }
        return nil
    }
}
