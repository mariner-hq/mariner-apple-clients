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

public enum PersonSortOption: String, Sendable, CaseIterable, Identifiable {
    case credits
    case name
    case recent

    public var id: String { rawValue }
}

public enum PersonRoleFilter: String, Sendable, CaseIterable, Identifiable {
    case all
    case actor
    case director
    case writer

    public var id: String { rawValue }

    public var serverValue: String? {
        self == .all ? nil : rawValue
    }
}
