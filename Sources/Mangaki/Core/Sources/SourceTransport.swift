import Foundation

/// Shared HTTP transport for source backends. Every source used to repeat the
/// same `URLSession.data(for:)` + status-code dance, and the copies had drifted
/// apart (some collapsed cancellation into `.networkError`, some mapped 401/403
/// differently). Everything that talks to a source API now goes through here so
/// feature code can match on `SourceError` only.
///
/// `rateLimiter` is optional: catalogue/API clients pass one, while callers
/// that already gate requests themselves (a GraphQL client that waits before
/// building the body) or that fetch media in parallel (page images) pass `nil`
/// or `rateLimited: false`.
struct SourceTransport: Sendable {
    let session: URLSession
    let rateLimiter: RateLimiter?

    init(session: URLSession, rateLimiter: RateLimiter? = nil) {
        self.session = session
        self.rateLimiter = rateLimiter
    }

    /// Performs the request and normalises the failure modes:
    /// cancellation → `CancellationError` (callers already special-case it),
    /// any other transport failure → `.networkError`, non-2xx → `.http(_:)`.
    func data(for request: URLRequest, rateLimited: Bool = true) async throws -> (Data, HTTPURLResponse) {
        if rateLimited, let limiter = rateLimiter {
            try await limiter.wait()
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SourceError.networkError(underlying: error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw SourceError.networkError(underlying: nil)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SourceError.http(http)
        }
        return (data, http)
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data, decoder: JSONDecoder) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw SourceError.decodingError(underlying: error)
        }
    }
}

/// Builds a source's `URLSession` from its API headers. Sources differ only in
/// the headers they send (UA/Referer/Content-Type); timeout and defaults are
/// shared so a request never hangs for the 60 s system default.
enum SourceSessionFactory {
    static func make(headers: [String: String], timeout: TimeInterval = 20) -> URLSession {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = headers
        config.timeoutIntervalForRequest = timeout
        return URLSession(configuration: config)
    }
}
