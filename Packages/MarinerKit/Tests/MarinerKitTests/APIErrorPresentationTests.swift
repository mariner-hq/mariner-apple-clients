import Foundation
import Testing
@testable import MarinerKit

@Suite("API error presentation")
struct APIErrorPresentationTests {
    private func response(
        status: Int,
        headers: [String: String] = [:]
    ) throws -> HTTPURLResponse {
        let url = try #require(URL(string: "https://mariner.test/api/v1/items/m1"))
        return try #require(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ))
    }

    private func map(
        status: Int,
        body: String = "",
        headers: [String: String] = [:],
        context: MarinerClient.UnauthorizedContext = .session
    ) throws -> MarinerError {
        try mapData(status: status, data: Data(body.utf8), headers: headers, context: context)
    }

    private func mapData(
        status: Int,
        data: Data,
        headers: [String: String] = [:],
        context: MarinerClient.UnauthorizedContext = .session
    ) throws -> MarinerError {
        MarinerClient.mapError(
            data: data,
            response: try response(status: status, headers: headers),
            unauthorizedContext: context
        )
    }

    @Test("client statuses map to localized guidance and preserve only safe codes")
    func clientStatusGuidance() throws {
        let errors = AppStrings.english.errors
        let cases: [(Int, String, String)] = [
            (400, "bad_request", errors.requestRejected),
            (403, "forbidden", errors.forbidden),
            (404, "not_found", errors.notFound),
            (409, "conflict", errors.conflict),
            (413, "payload_too_large", errors.quotaExceeded),
            (422, "unprocessable_entity", errors.requestRejected),
            (422, "invalid_credentials", errors.requestRejected),
            (507, "insufficient_storage", errors.insufficientStorage),
        ]
        for (status, code, expected) in cases {
            let body = #"{"code":"\#(code)","message":"SELECT * FROM secrets WHERE token='abc'"}"#
            let error = try map(status: status, body: body)
            #expect(error == .server(status: status, code: code, message: expected))
            #expect(error.errorDescription == expected)
        }
    }

    @Test("server failures map to guidance without echoing raw upstream text")
    func serverStatusGuidance() throws {
        let errors = AppStrings.english.errors
        let cases: [(Int, String, String)] = [
            (500, "internal_server_error", errors.serverFailure),
            (502, "bad_gateway", errors.serverFailure),
        ]
        for (status, code, expected) in cases {
            let body = #"{"code":"\#(code)","message":"database at /var/lib/mariner/secret.db"}"#
            let error = try map(status: status, body: body)
            #expect(error == .server(status: status, code: code, message: expected))
            #expect(error.errorDescription == expected)
        }
        for status in [408, 504] {
            let error = try map(status: status, body: "<html>gateway timeout at /secret</html>")
            #expect(error == .server(
                status: status,
                code: nil,
                message: errors.transportTimeout
            ))
            #expect(error.errorDescription == errors.transportTimeout)
        }
    }

    @Test("claimed invalid_credentials codes never select server text")
    func claimedCredentialCode() throws {
        let errors = AppStrings.english.errors
        let cases: [(Int, String)] = [
            (400, errors.requestRejected),
            (403, errors.forbidden),
            (404, errors.notFound),
            (409, errors.conflict),
            (422, errors.requestRejected),
            (500, errors.serverFailure),
            (502, errors.serverFailure),
        ]
        for (status, expected) in cases {
            let body = #"{"code":"invalid_credentials","message":"invalid username or password"}"#
            let error = try map(status: status, body: body)
            #expect(error == .server(
                status: status,
                code: "invalid_credentials",
                message: expected
            ))
            #expect(error.errorDescription == expected)
        }

        let validationFailure = try map(
            status: 422,
            body: #"{"code":"invalid_credentials","message":"invalid username or password"}"#,
            context: .credentials
        )
        #expect(validationFailure == .server(
            status: 422,
            code: "invalid_credentials",
            message: errors.requestRejected
        ))
        #expect(validationFailure.errorDescription == errors.requestRejected)
    }

    @Test("429 throttling and 503 unavailability stay distinct and hide raw text")
    func rateLimitedVersusUnavailable() throws {
        let errors = AppStrings.english.errors
        let secret = "/var/lib/mariner/job.secret?token=abc"
        let limited = try map(
            status: 429,
            body: #"{"code":"too_many_requests","message":"\#(secret)"}"#,
            headers: ["Retry-After": "42"]
        )
        let unavailable = try map(
            status: 503,
            body: #"{"code":"service_unavailable","message":"\#(secret)"}"#,
            headers: ["Retry-After": "7"]
        )
        #expect(limited == .rateLimited(retryAfterSeconds: 42))
        #expect(unavailable == .unavailable(retryAfterSeconds: 7))
        #expect(limited.errorDescription == errors.rateLimited)
        #expect(unavailable.errorDescription == errors.serviceUnavailable)
        #expect(limited.errorDescription != unavailable.errorDescription)
        #expect(limited.errorDescription?.contains("secret") == false)
        #expect(unavailable.errorDescription?.contains("secret") == false)

        let malformedHeader = try map(
            status: 503,
            body: #"{"code":"service_unavailable","message":"retry"}"#,
            headers: ["Retry-After": "soon"]
        )
        #expect(malformedHeader == .unavailable(retryAfterSeconds: nil))
        #expect(malformedHeader.errorDescription == errors.serviceUnavailable)
    }

    @Test("paths, URLs with secrets, long text, bidi and markup never reach guidance")
    func adversarialDiagnostics() throws {
        let errors = AppStrings.english.errors
        let payloads = [
            "/var/lib/mariner/private.db",
            "https://user:secret@example.test/path?token=abc",
            String(repeating: "secret diagnostic text ", count: 2000),
            "failed\u{202E}gnp.exe\u{202C}",
            "\u{2066}spoofed\u{2069}",
            "<script>alert('secret')</script>",
            "line one\nline two",
        ]
        for payload in payloads {
            let data = try JSONSerialization.data(withJSONObject: [
                "code": "unprocessable_entity",
                "message": payload,
            ])
            let error = try mapData(status: 422, data: data)
            #expect(error == .server(
                status: 422,
                code: "unprocessable_entity",
                message: errors.requestRejected
            ))
            let description = try #require(error.errorDescription)
            #expect(description == errors.requestRejected)
            for marker in ["/var", "https://", "secret", "script", "\u{202E}", "\u{2066}", "\n"] {
                #expect(!description.contains(marker))
            }
        }

        let serverData = try JSONSerialization.data(withJSONObject: [
            "code": "internal_server_error",
            "message": "/var/lib/mariner/private.db",
        ])
        let serverError = try mapData(status: 500, data: serverData)
        #expect(serverError == .server(
            status: 500,
            code: "internal_server_error",
            message: errors.serverFailure
        ))
        #expect(serverError.errorDescription == errors.serverFailure)
    }

    @Test("malformed and non-JSON error bodies fall back to typed guidance")
    func malformedBodies() throws {
        let errors = AppStrings.english.errors
        let malformedBodies: [Data] = [
            Data(),
            Data("<html>path /var/lib/mariner/secret</html>".utf8),
            Data("not json".utf8),
            Data(#"{"code":"not_found"}"#.utf8),
            Data(#"{"code":123,"message":"secret"}"#.utf8),
            Data(#"{"code":"../secret","message":"secret"}"#.utf8),
            Data([0xFF, 0xFE, 0x00]),
        ]
        for data in malformedBodies {
            let error = try mapData(status: 422, data: data)
            #expect(error == .server(
                status: 422,
                code: nil,
                message: errors.requestRejected
            ))
            #expect(error.errorDescription == errors.requestRejected)
        }

        let notFound = try map(status: 404, body: "<html>missing</html>")
        #expect(notFound == .server(status: 404, code: nil, message: errors.notFound))
        let forbidden = try map(status: 403, body: "not json")
        #expect(forbidden == .server(status: 403, code: nil, message: errors.forbidden))
        let server = try map(status: 500, body: "not json")
        #expect(server == .server(status: 500, code: nil, message: errors.serverFailure))

        let longCode = String(repeating: "a", count: 65)
        let boundedCode = try map(
            status: 404,
            body: #"{"code":"\#(longCode)","message":"secret"}"#
        )
        #expect(boundedCode == .server(status: 404, code: nil, message: errors.notFound))
        #expect(MarinerServerErrorPresentation.safeCode(" not_found ") == "not_found")
        #expect(MarinerServerErrorPresentation.safeCode("bad code") == nil)
        #expect(MarinerServerErrorPresentation.safeCode("../../secret") == nil)
    }

    @Test("session expiry ignores crafted bodies and never signs in as credentials")
    func sessionExpiry() throws {
        let error = try map(
            status: 401,
            body: #"{"code":"unauthorized","message":"token=/var/lib/mariner/secret"}"#
        )
        #expect(error == .unauthorized)
        #expect(error.isUnauthorized)
        #expect(error.errorDescription == AppStrings.english.errors.unauthorized)
        #expect(error.errorDescription?.contains("secret") == false)

        let malformed = try map(status: 401, body: "<html>secret</html>")
        #expect(malformed == .unauthorized)
    }

    @Test("credential rejection keeps only a short plain server message")
    func credentialMessages() throws {
        let errors = AppStrings.english.errors
        let plain = try map(
            status: 401,
            body: #"{"code":"unauthorized","message":"invalid username or password"}"#,
            context: .credentials
        )
        #expect(plain == .server(
            status: 401,
            code: "unauthorized",
            message: "invalid username or password"
        ))
        #expect(plain.isUnauthorized == false)
        #expect(plain.errorDescription == "invalid username or password")

        let pin = try map(
            status: 401,
            body: #"{"code":"unauthorized","message":"  incorrect PIN  "}"#,
            context: .credentials
        )
        #expect(pin == .server(status: 401, code: "unauthorized", message: "incorrect PIN"))
        #expect(pin.isUnauthorized == false)

        let legitimateLocalizedMessages = [
            "invalid username or password",
            "incorrect PIN",
            "Nom d’utilisateur ou mot de passe incorrect.",
            "Benutzername oder Passwort ungültig.",
            "Benutzername oder Passwort ungu\u{0308}ltig.",
            "اسم المستخدم أو كلمة المرور غير صحيحة.",
            "Usuario o contraseña incorrectos.",
            "Usuário ou senha inválidos.",
        ]
        for message in legitimateLocalizedMessages {
            let data = try JSONSerialization.data(withJSONObject: [
                "code": "unauthorized",
                "message": message,
            ])
            let error = try mapData(status: 401, data: data, context: .credentials)
            #expect(error == .server(
                status: 401,
                code: "unauthorized",
                message: message
            ))
            #expect(error.errorDescription == message)
            #expect(error.isUnauthorized == false)
        }
        for locale in AppLocale.allCases {
            let localized = AppStrings.forLocale(locale)
            for message in [
                localized.errors.invalidCredentialsFallback,
                localized.account.pinError,
            ] {
                #expect(
                    MarinerServerErrorPresentation.safeCredentialMessage(message) == message,
                    "\(locale.rawValue) must preserve localized credential copy"
                )
            }
        }

        let unsafeMessages = [
            "/var/lib/mariner/secret.db",
            "https://user:pass@example.test/login?token=abc",
            "reset password: token=abc",
            "user@example.test",
            "secret%2Fpath",
            "failed\u{202E}message",
            "line one\nline two",
            String(repeating: "a", count: 121),
            String(repeating: "é", count: 101),
            String(repeating: "ا", count: 101),
            "<img src=x onerror=alert(1)>",
            "<b>invalid username or password</b>",
            "Bearer abc123",
            "invalid Bearer credentials",
            "Authorization: Bearer abc",
            "invalid token abc123",
            "invalid secret abc123",
            "API key invalid",
            "invalid " + String(repeating: "a", count: 40),
            "invalid " + String(repeating: "b", count: 200),
            "invalid eyJhbGciOiJIUzI1NiJ9",
            "invalid HTTP500",
            "401",
            "Bea\u{0301}rer abc123",
            "e" + String(repeating: "\u{0301}", count: 5000),
            "e" + String(repeating: "\u{0301}", count: 20),
        ]
        for message in unsafeMessages {
            let data = try JSONSerialization.data(withJSONObject: [
                "code": "unauthorized",
                "message": message,
            ])
            let error = try mapData(status: 401, data: data, context: .credentials)
            #expect(error == .server(
                status: 401,
                code: "unauthorized",
                message: errors.invalidCredentialsFallback
            ))
            #expect(error.errorDescription == errors.invalidCredentialsFallback)
            #expect(error.isUnauthorized == false)
        }

        let unsafeCode = try map(
            status: 401,
            body: #"{"code":"../secret","message":"invalid username or password"}"#,
            context: .credentials
        )
        #expect(unsafeCode == .server(
            status: 401,
            code: nil,
            message: "invalid username or password"
        ))

        let malformed = try map(status: 401, body: "<html>secret</html>", context: .credentials)
        #expect(malformed == .server(
            status: 401,
            code: nil,
            message: errors.invalidCredentialsFallback
        ))
        #expect(malformed.isUnauthorized == false)
    }

    @Test("direct malformed server errors fall back to localized guidance")
    func directServerErrorFallback() {
        let errors = AppStrings.english.errors
        let rejected = MarinerError.server(status: 422, code: nil, message: "  ")
        #expect(rejected.errorDescription == errors.requestRejected)
        let invalidCredentials = MarinerError.server(
            status: 401,
            code: "unauthorized",
            message: ""
        )
        #expect(invalidCredentials.errorDescription == errors.invalidCredentialsFallback)
        let notFound = MarinerError.server(status: 404, code: "not_found", message: " ")
        #expect(notFound.errorDescription == errors.notFound)
        let claimedValidation = MarinerError.server(
            status: 422,
            code: "invalid_credentials",
            message: ""
        )
        #expect(claimedValidation.errorDescription == errors.requestRejected)
        let claimedNotFound = MarinerError.server(
            status: 404,
            code: "invalid_credentials",
            message: ""
        )
        #expect(claimedNotFound.errorDescription == errors.notFound)
        let claimedServer = MarinerError.server(
            status: 500,
            code: "invalid_credentials",
            message: ""
        )
        #expect(claimedServer.errorDescription == errors.serverFailure)
    }

    @Test("unknown transport failures use the localized generic fallback")
    func unknownTransportFailure() {
        let expected = MarinerError.transport(AppStrings.english.errors.transportFailed)
        #expect(MarinerClient.transportError(URLError(.unknown)) as? MarinerError == expected)
        #expect(MarinerClient.transportError(URLError(.badServerResponse)) as? MarinerError == expected)
        #expect(expected.errorDescription == AppStrings.english.errors.transportFailed)
    }

    @Test("all six locales keep throttling and unavailability distinct and localized")
    func allLocalesGuidance() {
        for locale in AppLocale.allCases {
            let strings = AppStrings.forLocale(locale)
            let errors = strings.errors
            #expect(!errors.serviceUnavailable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!errors.rateLimited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(
                errors.serviceUnavailable != errors.rateLimited,
                "\(locale.rawValue) must distinguish throttling from unavailable"
            )
            #expect(
                errors.downloadPreparationFailed != errors.serverFailure,
                "\(locale.rawValue) must keep download preparation guidance distinct"
            )
            let cases: [(Int, String)] = [
                (400, errors.requestRejected),
                (403, errors.forbidden),
                (404, errors.notFound),
                (408, errors.transportTimeout),
                (409, errors.conflict),
                (413, errors.quotaExceeded),
                (422, errors.requestRejected),
                (429, errors.rateLimited),
                (500, errors.serverFailure),
                (503, errors.serviceUnavailable),
                (504, errors.transportTimeout),
                (507, errors.insufficientStorage),
            ]
            for (status, expected) in cases {
                let guidance = MarinerServerErrorPresentation.guidanceMessage(
                    status: status,
                    code: nil,
                    strings: strings
                )
                #expect(guidance == expected, "\(locale.rawValue) status \(status)")
                #expect(!guidance.contains("secret"))
            }
            let fallback = MarinerServerErrorPresentation.credentialRejectionMessage(
                status: 401,
                serverMessage: "https://user:secret@example.test",
                strings: strings
            )
            #expect(fallback == errors.invalidCredentialsFallback)
            let ignoredOnValidation = MarinerServerErrorPresentation.credentialRejectionMessage(
                status: 422,
                serverMessage: "invalid username or password",
                strings: strings
            )
            #expect(ignoredOnValidation == errors.requestRejected)
        }
    }

    @Test("GET 503 retries within the attempt budget and surfaces unavailable")
    func retriesServerUnavailable() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(
                status: 503,
                headers: ["Retry-After": "3"],
                json: #"{"code":"service_unavailable","message":"/var/lib/mariner/secret"}"#
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://mariner.test")),
            token: "token",
            session: stub.session,
            retryPolicy: RetryPolicy(maxAttempts: 2, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.unavailable(retryAfterSeconds: 3)) {
            _ = try await client.home()
        }
        #expect(log.requests.count == 2)
    }

    @Test("GET 429 is not retried and keeps rate-limit semantics")
    func doesNotRetryThrottling() async throws {
        let log = RequestLog()
        let stub = StubSession { request in
            log.append(request)
            return .init(
                status: 429,
                headers: ["Retry-After": "5"],
                json: #"{"code":"too_many_requests","message":"slow down at /var/lib/mariner/secret"}"#
            )
        }
        defer { stub.invalidate() }
        let client = MarinerClient(
            baseURL: try #require(URL(string: "https://mariner.test")),
            token: "token",
            session: stub.session,
            retryPolicy: RetryPolicy(maxAttempts: 3, baseDelayMilliseconds: 0)
        )
        await #expect(throws: MarinerError.rateLimited(retryAfterSeconds: 5)) {
            _ = try await client.home()
        }
        #expect(log.requests.count == 1)
    }
}
