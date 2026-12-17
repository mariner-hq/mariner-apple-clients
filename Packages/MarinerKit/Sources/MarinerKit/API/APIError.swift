import Foundation

/// Standard error body returned by every Mariner endpoint.
public struct APIErrorBody: Decodable, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// Errors surfaced by `MarinerClient`. Each case carries a message that is safe
/// to show to a person -- no raw status codes or decoding internals.
public enum MarinerError: Error, Sendable, Equatable, LocalizedError {
    case invalidServerAddress
    case invalidResponse
    case unauthorized
    case rateLimited(retryAfterSeconds: Int?)
    case server(status: Int, code: String?, message: String)
    case transport(String)
    case encoding
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerAddress:
            "Enter a valid server address, for example http://localhost:7797."
        case .invalidResponse:
            "The server returned an unexpected response."
        case .unauthorized:
            "Your session is no longer valid. Sign in again."
        case .rateLimited:
            "Too many attempts. Wait a moment and try again."
        case let .server(_, _, message):
            message
        case let .transport(message):
            message
        case .encoding:
            "Could not prepare the request."
        case .decoding:
            "The server returned data this version of Mariner does not understand."
        }
    }

    /// True when the server rejected the supplied credentials or session.
    public var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }
}
