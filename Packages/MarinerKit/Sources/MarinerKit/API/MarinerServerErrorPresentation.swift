import Foundation

/// Maps untrusted HTTP failure diagnostics onto typed localized guidance.
/// Server-supplied messages are display text only for explicit credential
/// rejection operations with a confirmed 401 and only when they look like a
/// short plain localized line.
enum MarinerServerErrorPresentation {
    private static let maxCredentialMessageBytes = 200
    private static let maxCredentialMessageScalars = 120
    private static let maxCredentialMessageCombiningMarks = 8
    private static let maxCredentialMessageWordLength = 32
    private static let allowedCredentialPunctuation: Set<Unicode.Scalar> = [
        ".", ",", "'", "’", "-", "!",
    ]
    private static let sensitiveCredentialPatterns = [
        "bearer", "authorization", "cookie", "token", "secret", "api key",
        "apikey", "api-key", "stack trace", "traceback", "exception", "panic",
        "segfault", "backtrace", "sqlstate", "sqlite", "internal server error",
        "x-mariner", "header", "debug", "fatal", "errno", "database", "query",
        "sql", "trace", "warning", "internal", "jwt",
    ]

    static func safeCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 64 else { return nil }
        for scalar in trimmed.unicodeScalars {
            let value = scalar.value
            let alpha = (0x41...0x5A).contains(value) || (0x61...0x7A).contains(value)
            let digit = (0x30...0x39).contains(value)
            let punctuation = value == 0x5F || value == 0x2D || value == 0x2E
            guard alpha || digit || punctuation else { return nil }
        }
        return trimmed
    }

    static func safeCredentialMessage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= maxCredentialMessageBytes,
              trimmed.unicodeScalars.count <= maxCredentialMessageScalars
        else { return nil }

        var combiningMarks = 0
        for scalar in trimmed.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || (0x7F...0x9F).contains(value) { return nil }
            if value == 0x061C || (0x200B...0x200F).contains(value)
                || (0x2028...0x202E).contains(value)
                || (0x2060...0x2069).contains(value) || value == 0xFEFF {
                return nil
            }
            let category = scalar.properties.generalCategory
            let isMark = category == .nonspacingMark
                || category == .spacingMark
                || category == .enclosingMark
            if isMark {
                combiningMarks += 1
                guard combiningMarks <= maxCredentialMessageCombiningMarks else {
                    return nil
                }
                continue
            }
            if CharacterSet.alphanumerics.contains(scalar)
                || CharacterSet.whitespaces.contains(scalar)
                || allowedCredentialPunctuation.contains(scalar) {
                continue
            }
            return nil
        }

        let folded = trimmed.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        for pattern in sensitiveCredentialPatterns where folded.contains(pattern) {
            return nil
        }
        let words = trimmed.split(whereSeparator: {
            $0.isWhitespace || ",.!".contains($0)
        })
        for word in words {
            guard word.unicodeScalars.count <= maxCredentialMessageWordLength else {
                return nil
            }
            guard !word.contains(where: \.isNumber) else { return nil }
        }
        return trimmed
    }

    static func guidanceMessage(status: Int, strings: AppStrings) -> String {
        let errors = strings.errors
        switch status {
        case 400, 422:
            return errors.requestRejected
        case 403:
            return errors.forbidden
        case 404:
            return errors.notFound
        case 408, 504:
            return errors.transportTimeout
        case 409:
            return errors.conflict
        case 413:
            return errors.quotaExceeded
        case 429:
            return errors.rateLimited
        case 503:
            return errors.serviceUnavailable
        case 507:
            return errors.insufficientStorage
        case 500, 502, 505...:
            return errors.serverFailure
        default:
            return status >= 500 ? errors.serverFailure : errors.requestRejected
        }
    }

    /// Maps a non-credential HTTP failure to localized guidance. Only error
    /// codes present in the verified Mariner server `ApiError` mapping are
    /// listed; unknown or forged codes fall back to status semantics.
    static func guidanceMessage(status: Int, code: String?, strings: AppStrings) -> String {
        let errors = strings.errors
        switch code {
        case "too_many_requests":
            return errors.rateLimited
        case "service_unavailable":
            return errors.serviceUnavailable
        case "payload_too_large":
            return errors.quotaExceeded
        case "insufficient_storage":
            return errors.insufficientStorage
        case "conflict":
            return errors.conflict
        case "forbidden":
            return errors.forbidden
        case "not_found":
            return errors.notFound
        case "unprocessable_entity", "bad_request":
            return errors.requestRejected
        case "bad_gateway", "internal_server_error":
            return errors.serverFailure
        default:
            return guidanceMessage(status: status, strings: strings)
        }
    }

    /// Only explicit credential endpoints with a confirmed 401 may display a
    /// validated plain server message. A response body that merely claims a
    /// credential-related code on another status or endpoint never does.
    static func credentialRejectionMessage(
        status: Int,
        serverMessage: String?,
        strings: AppStrings
    ) -> String {
        guard status == 401 else {
            return guidanceMessage(status: status, strings: strings)
        }
        return safeCredentialMessage(serverMessage)
            ?? strings.errors.invalidCredentialsFallback
    }
}
