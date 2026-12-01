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
        return URLSession(configuration: config, delegate: RedirectAuthGuard.shared, delegateQueue: nil)
    }
}

/// Strips `Authorization` when a redirect leaves the original origin
/// (scheme + host + port). URLSession copies request headers onto the
/// redirected request, so a server — or anything in front of it — that
/// answers 302 to another host would otherwise receive the Basic credentials.
/// Shared by source sessions and Nuke's data loader.
final class RedirectAuthGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = RedirectAuthGuard()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Self.sanitized(request, from: task.originalRequest?.url ?? response.url))
    }

    static func sanitized(_ request: URLRequest, from original: URL?) -> URLRequest {
        guard let original, let target = request.url, !keepsAuth(from: original, to: target) else { return request }
        var copy = request
        copy.setValue(nil, forHTTPHeaderField: "Authorization")
        return copy
    }

    /// Same origin, or the same host upgraded from plain http on 80 to
    /// https on 443 (a reverse proxy forcing TLS) — credentials only get
    /// safer on that hop.
    static func keepsAuth(from a: URL, to b: URL) -> Bool {
        guard a.host?.lowercased() == b.host?.lowercased() else { return false }
        let from = (a.scheme?.lowercased(), effectivePort(a))
        let to = (b.scheme?.lowercased(), effectivePort(b))
        if from == to { return true }
        return from == ("http", 80) && to == ("https", 443)
    }

    private static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }
}
