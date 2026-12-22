import Foundation

extension MarinerClient {
    /// A 401 means different things depending on the endpoint: rejected
    /// rejected credentials or an expired/invalid session.
    enum UnauthorizedContext {
        case credentials
        case session
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw MarinerError.decoding(String(describing: error))
        }
    }

    static func mapError(
        data: Data,
        response: HTTPURLResponse,
        unauthorizedContext: UnauthorizedContext
    ) -> MarinerError {
        let status = response.statusCode
        if status == 401 {
            switch unauthorizedContext {
            case .session:
                return .unauthorized
            case .credentials:
                // Best-effort error body decode; non-JSON bodies use the fallback text.
                let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
                return .server(
                    status: status,
                    code: body?.code,
                    message: body?.message.trimmedNonEmpty
                        ?? AppLanguage.strings.errors.invalidCredentialsFallback
                )
            }
        }
        if status == 429 {
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            return .rateLimited(retryAfterSeconds: retryAfter)
        }
        // Best-effort error body decode; non-JSON bodies use the status fallback.
        let body = try? JSONDecoder().decode(APIErrorBody.self, from: data)
        let message = body?.message.trimmedNonEmpty
            ?? AppLanguage.strings.requestFailed(status: status)
        return .server(status: status, code: body?.code, message: message)
    }

    static func transportError(_ error: Error) -> Error {
        if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
            return CancellationError()
        }
        if let typed = error as? MarinerError { return typed }
        guard let urlError = error as? URLError else { return MarinerError.invalidResponse }
        return MarinerError.transport(message(for: urlError))
    }

    private static func message(for error: URLError) -> String {
        let errors = AppLanguage.strings.errors
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost:
            return errors.transportOffline
        case .timedOut:
            return errors.transportTimeout
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return errors.transportConnect
        case .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired,
             .appTransportSecurityRequiresSecureConnection:
            return errors.tlsHint
        default:
            return error.localizedDescription
        }
    }

    /// Extracts the `mariner_device` value from the login response cookies.
    static func deviceToken(from response: HTTPURLResponse) -> String? {
        var cookieHeaders: [String] = []
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String,
                  key.caseInsensitiveCompare("Set-Cookie") == .orderedSame
            else { continue }
            cookieHeaders.append(String(describing: value))
        }
        if let combined = response.value(forHTTPHeaderField: "Set-Cookie") {
            cookieHeaders.append(combined)
        }
        guard let url = response.url, !cookieHeaders.isEmpty else { return nil }
        for header in cookieHeaders {
            let cookies = HTTPCookie.cookies(
                withResponseHeaderFields: ["Set-Cookie": header],
                for: url
            )
            if let value = cookies.first(where: { $0.name == "mariner_device" })?.value,
               !value.isEmpty {
                return value
            }
        }
        return nil
    }
}
