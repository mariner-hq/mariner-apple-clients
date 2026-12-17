import Foundation

public struct CollectionSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let itemCount: Int
    public let containsTarget: Bool?

    public init(id: String, name: String, itemCount: Int, containsTarget: Bool? = nil) {
        self.id = id
        self.name = name
        self.itemCount = itemCount
        self.containsTarget = containsTarget
    }
}

public struct CollectionNameRequest: Encodable, Sendable {
    public let name: String
}

public struct CollectionItemRequest: Encodable, Sendable {
    public let mediaItemId: String
    public let showId: String?

    public init(mediaItemId: String, showId: String? = nil) {
        self.mediaItemId = mediaItemId
        self.showId = showId
    }
}
