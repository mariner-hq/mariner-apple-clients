import Foundation

extension MarinerClient {
    static let maxErrorBodyBytes = 64 * 1024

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
        maxBytes: Int? = nil,
        unauthorizedContext: UnauthorizedContext = .session
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            do {
                if let maxBytes {
                    (data, response) = try await boundedResponse(
                        for: request,
                        maxBytes: maxBytes,
                        unauthorizedContext: unauthorizedContext
                    )
                } else {
                    (data, response) = try await session.data(
                        for: request, delegate: MarinerRedirectPolicy(scope: scope)
                    )
                }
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

    private func boundedResponse(
        for request: URLRequest,
        maxBytes: Int,
        unauthorizedContext: UnauthorizedContext
    ) async throws -> (data: Data, response: URLResponse) {
        let (bytes, response) = try await session.bytes(
            for: request,
            delegate: MarinerRedirectPolicy(scope: scope)
        )
        let isSuccess = (response as? HTTPURLResponse)
            .map { (200..<300).contains($0.statusCode) } ?? true
        let allowed = isSuccess ? maxBytes : min(maxBytes, Self.maxErrorBodyBytes)
        let (data, exceeded) = try await Self.readBounded(
            bytes,
            expectedLength: response.expectedContentLength,
            maxBytes: allowed
        )
        if exceeded {
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw Self.mapError(
                    data: Data(),
                    response: http,
                    unauthorizedContext: unauthorizedContext
                )
            }
            throw MarinerError.invalidResponse
        }
        return (data, response)
    }

    private static func readBounded(
        _ bytes: URLSession.AsyncBytes,
        expectedLength: Int64,
        maxBytes: Int
    ) async throws -> (data: Data, exceeded: Bool) {
        let task = bytes.task
        return try await withTaskCancellationHandler {
            if expectedLength > Int64(maxBytes) {
                task.cancel()
                return (Data(), true)
            }
            var data = Data()
            if expectedLength > 0 {
                data.reserveCapacity(Int(min(expectedLength, Int64(maxBytes))))
            }
            var iterator = bytes.makeAsyncIterator()
            while let byte = try await iterator.next() {
                guard data.count < maxBytes else {
                    task.cancel()
                    return (data, true)
                }
                data.append(byte)
            }
            return (data, false)
        } onCancel: {
            task.cancel()
        }
    }

    func waitBeforeRetry(attempt: Int) async throws {
        try Task.checkCancellation()
        let delay = retryPolicy.delay(after: attempt)
        if delay > .zero { try await Task.sleep(for: delay) }
    }
}
