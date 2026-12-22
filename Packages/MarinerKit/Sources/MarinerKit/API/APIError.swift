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
    /// The server is temporarily unavailable (for example maintenance,
    /// capacity, a dependency, or the event stream subscriber cap).
    case unavailable(retryAfterSeconds: Int?)
    case server(status: Int, code: String?, message: String)
    case transport(String)
    case encoding
    case decoding(String)

    public var errorDescription: String? {
        let catalogue = AppLanguage.strings
        let errors = catalogue.errors
        switch self {
        case .invalidServerAddress:
            return errors.invalidServerAddress
        case .invalidResponse:
            return errors.invalidResponse
        case .unauthorized:
            return errors.unauthorized
        case .rateLimited:
            return errors.rateLimited
        case .unavailable:
            return errors.serviceUnavailable
        case let .server(status, code, message):
            if let message = message.trimmedNonEmpty { return message }
            if status == 401 {
                return errors.invalidCredentialsFallback
            }
            return MarinerServerErrorPresentation.guidanceMessage(
                status: status,
                code: code,
                strings: catalogue
            )
        case let .transport(message):
            return message
        case .encoding:
            return errors.encoding
        case .decoding:
            return errors.decoding
        }
    }

    /// True when the server rejected the supplied credentials or session.
    public var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }
}
