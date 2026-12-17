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
    public let mediaItemId: String?
    public let showId: String?

    public init(mediaItemId: String? = nil, showId: String? = nil) {
        self.mediaItemId = mediaItemId
        self.showId = showId
    }
}

/// A collection member target: a media item or a TV show.
public enum CollectionTarget: Sendable, Hashable {
    case item(String)
    case show(String)

    public var id: String {
        switch self {
        case let .item(id), let .show(id): id
        }
    }

    public var containsItemId: String? {
        if case let .item(id) = self { return id }
        return nil
    }

    public var containsShowId: String? {
        if case let .show(id) = self { return id }
        return nil
    }
}
