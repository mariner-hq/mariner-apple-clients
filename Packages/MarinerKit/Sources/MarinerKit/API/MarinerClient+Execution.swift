import Foundation

extension MarinerClient {
    func send<T: Decodable>(
        _ request: URLRequest,
        as type: T.Type,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (value: T, response: HTTPURLResponse) {
        let (data, response) = try await perform(request, unauthorizedContext: unauthorizedContext)
        let value = try Self.decode(type, from: data)
        return (value, response)
    }

    func perform(
        _ request: URLRequest,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(
                    for: request, delegate: MarinerRedirectPolicy(scope: scope)
                )
            } catch {
                try Task.checkCancellation()
                if let urlError = error as? URLError, RetryPolicy.isTransient(urlError),
                   retryPolicy.allowsRetry(of: request, attempt: attempt) {
                    try await waitBeforeRetry(attempt: attempt)
                    attempt += 1
                    continue
                }
                throw Self.transportError(error)
            }

            guard let http = response as? HTTPURLResponse else {
                throw MarinerError.invalidResponse
            }
            if (200..<300).contains(http.statusCode) {
                return (data, http)
            }
            try Task.checkCancellation()
            if retryPolicy.allowsRetry(of: request, attempt: attempt),
               RetryPolicy.isTransient(status: http.statusCode) {
                try await waitBeforeRetry(attempt: attempt)
                attempt += 1
                continue
            }
            throw Self.mapError(
                data: data,
                response: http,
                unauthorizedContext: unauthorizedContext
            )
        }
    }

    func waitBeforeRetry(attempt: Int) async throws {
        try Task.checkCancellation()
        let delay = retryPolicy.delay(after: attempt)
        if delay > .zero { try await Task.sleep(for: delay) }
    }
}
