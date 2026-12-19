import Foundation

/// Minimal JSON value used by the preferences endpoints, whose `value` field
/// is registry-typed (bool, number, string, list).
public enum JSONValue: Codable, Sendable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        // Type probing is intentional control flow: each decode failure tries
        // the next JSON kind before rejecting the payload.
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        if case let .number(value) = self { return Int(exactly: value.rounded(.towardZero)) }
        return nil
    }

    public var doubleValue: Double? {
        if case let .number(value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case let .object(value) = self { return value }
        return nil
    }
}

public struct PreferenceValue: Decodable, Sendable, Hashable, Identifiable {
    public let key: String
    public let value: JSONValue
    public let source: String
    public let kind: String
    public let section: String
    public let options: [String]
    public let hidden: Bool
    public let min: Int?
    public let max: Int?

    public var id: String { key }

    public var isProfileSourced: Bool { source == "profile" }

    public var boolValue: Bool? {
        if case let .bool(value) = value { return value }
        return nil
    }

    public var intValue: Int? {
        value.intValue
    }

    public var stringValue: String? {
        value.stringValue
    }
}

/// Local slider state that tracks a drag without writing until editing ends,
/// while allowing non-touch adjustments (VoiceOver increments, keyboard) to
/// commit immediately and skipping duplicate commits.
public struct PreferenceSliderDraft: Equatable, Sendable {
    public let bounds: ClosedRange<Int>
    public private(set) var value: Int
    public private(set) var lastCommitted: Int

    public init(initialValue: Int, bounds: ClosedRange<Int>) {
        self.bounds = bounds
        let clamped = Self.clamp(initialValue, to: bounds)
        self.value = clamped
        self.lastCommitted = clamped
    }

    /// Updates the visible draft value while the finger is dragging.
    public mutating func drag(to rawValue: Double) {
        value = Self.clamp(rawValue, to: bounds)
    }

    /// Commits the rounded, clamped draft when it differs from the last
    /// committed or confirmed value; returns nil when nothing changed.
    @discardableResult
    public mutating func commit(_ rawValue: Double) -> Int? {
        value = Self.clamp(rawValue, to: bounds)
        guard value != lastCommitted else { return nil }
        lastCommitted = value
        return value
    }

    /// Resynchronizes the draft with a server or rollback value when the
    /// viewer is not dragging.
    public mutating func synchronize(with serverValue: Int) {
        let clamped = Self.clamp(serverValue, to: bounds)
        value = clamped
        lastCommitted = clamped
    }

    private static func clamp(_ rawValue: Double, to bounds: ClosedRange<Int>) -> Int {
        guard let rounded = Int(exactly: rawValue.rounded()) else {
            return rawValue > 0 ? bounds.upperBound : bounds.lowerBound
        }
        return clamp(rounded, to: bounds)
    }

    private static func clamp(_ value: Int, to bounds: ClosedRange<Int>) -> Int {
        min(max(value, bounds.lowerBound), bounds.upperBound)
    }
}

public struct PreferencesResponse: Decodable, Sendable, Hashable {
    public let preferences: [PreferenceValue]

    public init(preferences: [PreferenceValue]) {
        self.preferences = preferences
    }
}

public struct PreferenceAppliedResponse: Decodable, Sendable, Hashable {
    public let key: String
    public let value: JSONValue
    public let source: String
    public let applied: Bool
}

struct UpdatePreferenceRequest: Encodable, Sendable {
    let value: JSONValue
}
