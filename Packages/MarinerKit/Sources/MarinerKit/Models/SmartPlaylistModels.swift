import Foundation

public struct SmartPlaylist: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let rules: JSONValue
    public let sorts: [String]?
}
