import Foundation

/// Native Swift client for [Komga](https://komga.org), a popular
/// self-hosted manga server. Talks to Komga's REST API at
/// `<baseURL>/api/v1/...` with optional HTTP Basic auth.
///
/// Each configured server registers as its own `MangaSource` instance
/// with id `komga:<config-id>`. Per-server library separation falls out
/// naturally because manga composite IDs prefix with that source ID.
///
/// Komga clients are an App Store-safe use case: users connect to their
/// own legally-acquired libraries.
final class KomgaSource: MangaSource, @unchecked Sendable {
    let id: String
    let displayName: String
    let supportsAuth = true
    let baseURL: URL
    let username: String?
    private let password: String?
    private let transport: SourceTransport
    private static let pageSize = 24
    private static let maxChapterPages = 100   // hard cap, ~10k books
    private static let decoder = JSONDecoder()

    init(config: PersonalServerConfig, password: String?) {
        self.id = config.sourceID
        self.displayName = config.name
        self.baseURL = config.baseURL
        self.username = config.username
        self.password = password
        self.transport = SourceTransport(session: SourceSessionFactory.make(headers: [
            "Accept": "application/json",
            "User-Agent": "Mangaki/\(AppInfo.version) (iOS) KomgaClient"
        ]))
    }

    /// Cover/page images are loaded by Nuke, not by this URLSession, and the
    /// URLs deliberately carry no credentials, so the Basic header is
    /// registered per endpoint for `MangakiImage` to attach. Kept out of
    /// `init` so a throwaway probe (the "Test connection" button) can't
    /// replace the header of an already-saved server on the same endpoint.
    // note: two servers on one host:port share a registration slot; removing
    // one drops the other's image auth until the next launch. Upgrade path:
    // key the registry by source id and resolve it from the image URL prefix.
    func registerImageHeaders() {
        guard let auth = authHeader(), let host = baseURL.host, !host.isEmpty else { return }
        MangakiImage.registerHeaders(["Authorization": auth], forHost: host, port: baseURL.port)
    }

    func unregisterImageHeaders() {
        guard let host = baseURL.host, !host.isEmpty else { return }
        MangakiImage.unregisterHeaders(forHost: host, port: baseURL.port)
    }

    // MARK: - MangaSource

    func mangaList(filter: MangaFilter, cursor: String?) async throws -> MangaPage {
        guard let page = PageCursor.int(cursor) else { return .empty }

        var items: [URLQueryItem] = [
            .init(name: "page", value: String(page)),
            .init(name: "size", value: String(Self.pageSize)),
        ]
        if let q = filter.query, !q.isEmpty {
            items.append(.init(name: "search", value: q))
        }
        // Sort: Komga uses `sort=metadata.titleSort,asc` / `created,desc` etc.
        let sortKey: String
        switch filter.sort {
        case .lastChapter: sortKey = "lastModified,desc"
        case .score:       sortKey = "metadata.titleSort,asc"   // no rating model
        case .createdAt:   sortKey = "createdDate,desc"
        }
        items.append(.init(name: "sort", value: sortKey))

        let response: KomgaPage<KomgaSeries> = try await get(path: "/api/v1/series", query: items)
        let summaries = response.content
            .map { toSummary($0) }
            .filter { filter.allows($0) }
        return MangaPage(
            items: summaries,
            endCursor: response.last ? nil : String(page + 1),
            hasMore: !response.last,
            totalCount: response.totalElements
        )
    }

    func mangaDetails(slug: String) async throws -> MangaDetails {
        // `slug` carries the Komga series ID (UUID).
        let series: KomgaSeries = try await get(path: "/api/v1/series/\(slug)", query: [])
        let summary = toSummary(series)
        let meta = series.metadata
        let people = series.booksMetadata?.authors ?? []
        func names(_ roles: Set<String>) -> String? {
            let found = people.filter { roles.contains($0.role ?? "") }.map(\.name)
            return found.isEmpty ? nil : found.joined(separator: ", ")
        }
        let altTitles = (meta?.alternateTitles ?? []).map(\.title).filter { !$0.isEmpty }
        return MangaDetails(
            summary: summary,
            titleAlt: altTitles.isEmpty ? nil : altTitles.joined(separator: " / "),
            titleOriginal: nil,
            description: meta?.summary,
            author: names(["writer", "author"]),
            artist: names(["penciller", "artist", "inker"]),
            publisher: meta?.publisher,
            year: series.booksMetadata?.releaseDate.flatMap { Int($0.prefix(4)) },
            genres: meta?.genres ?? [],
            tags: meta?.tags ?? [],
            preferredReadingMode: Self.readingMode(meta?.readingDirection)
        )
    }

    func chapters(mangaID: String) async throws -> [ChapterDTO] {
        // Source id is `komga:<uuid>`, so the id must be split against our own
        // prefix rather than at the first colon.
        guard let (_, seriesID) = MangaSummary.decompose(mangaID, knownSourceIDs: [id]) else {
            throw SourceError.notFound
        }
        var all: [KomgaBook] = []
        var page = 0
        while true {
            let response: KomgaPage<KomgaBook> = try await get(
                path: "/api/v1/series/\(seriesID)/books",
                query: [
                    .init(name: "page", value: String(page)),
                    .init(name: "size", value: "100"),
                    .init(name: "sort", value: "metadata.numberSort,desc"),
                ]
            )
            all.append(contentsOf: response.content)
            if response.last { break }
            page += 1
            if page > Self.maxChapterPages { break }
        }
        return all.map { toChapter($0, mangaID: mangaID) }
    }

    func pages(chapterID: String) async throws -> [PageDTO] {
        // chapter id: "komga:<server-id>:<book-id>"
        guard let (_, bookID) = MangaSummary.decompose(chapterID, knownSourceIDs: [id]) else {
            throw SourceError.notFound
        }
        let payload: [FailableDecodable<KomgaPagePayload>] = try await get(path: "/api/v1/books/\(bookID)/pages", query: [])
        return payload.compactMap(\.value).map { p in
            PageDTO(
                id: "\(chapterID):\(p.number)",
                chapterID: chapterID,
                pageIndex: max(0, p.number - 1),
                remoteURL: url(path: "/api/v1/books/\(bookID)/pages/\(p.number)"),
                localPath: nil,
                width: p.width,
                height: p.height,
                headers: authHeaders()
            )
        }
    }

    func image(page: PageDTO) async throws -> Data {
        guard let url = page.remoteURL else { throw SourceError.notFound }
        var request = URLRequest(url: url)
        for (key, value) in page.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        // Cached page rows don't carry headers (see notes for PageRepository),
        // so fall back to this source's own credentials.
        if request.value(forHTTPHeaderField: "Authorization") == nil, let auth = authHeader() {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }

        let (data, _) = try await transport.data(for: request)
        return data
    }

    // MARK: - Helpers

    private func toSummary(_ s: KomgaSeries) -> MangaSummary {
        let status: MangaStatus? = {
            switch s.metadata?.status {
            case "ONGOING":   return .ongoing
            case "ENDED":     return .completed
            case "ABANDONED": return .cancelled
            case "HIATUS":    return .hiatus
            default:          return nil
            }
        }()
        let ageRating = s.metadata?.ageRating
        return MangaSummary(
            id: MangaSummary.compositeID(sourceID: id, remoteID: s.id),
            sourceID: id,
            remoteID: s.id,
            slug: s.id,
            title: s.metadata?.title ?? s.name,
            coverURL: url(path: "/api/v1/series/\(s.id)/thumbnail"),
            rating: nil,
            chaptersCount: s.booksCount,
            nsfw: (ageRating ?? 0) >= 18,
            status: status,
            type: s.metadata?.type.flatMap { MangaType(rawValue: $0.lowercased()) },
            ageRating: ageRating.map(Self.ageRating),
            formats: s.metadata?.readingDirection == "WEBTOON" ? ["WEBTOON"] : []
        )
    }

    /// Komga stores the age as a number of years.
    private static func ageRating(_ years: Int) -> AgeRating {
        switch years {
        case 18...: return .explicit
        case 16...: return .questionable
        case 12...: return .sensitive
        default:    return .general
        }
    }

    /// Komga's `readingDirection`. Unset leaves the reader on its own guess.
    private static func readingMode(_ direction: String?) -> ReadingMode? {
        switch direction {
        case "WEBTOON", "VERTICAL":            return .webtoon
        case "LEFT_TO_RIGHT", "RIGHT_TO_LEFT": return .paged
        default:                               return nil
        }
    }

    private func toChapter(_ b: KomgaBook, mangaID: String) -> ChapterDTO {
        ChapterDTO(
            id: MangaSummary.compositeID(sourceID: id, remoteID: b.id),
            mangaID: mangaID,
            remoteID: b.id,
            title: b.metadata?.title ?? b.name,
            number: b.metadata?.numberSort ?? Double(b.number),
            volume: nil,
            language: nil,
            translator: b.metadata?.authors?
                .first { $0.role == "translator" }?.name,
            publishedAt: ISODate.parse(b.metadata?.releaseDate)
                ?? ISODate.parse(b.created)
                ?? .distantPast,
            pageCount: b.media?.pagesCount,
            isPaid: false
        )
    }

    /// Plain URL — credentials never go into the URL. They would end up in
    /// `page.remote_url` in SQLite, in logs, and in Nuke's cache keys, even
    /// though the password is deliberately kept in the Keychain.
    private func url(path: String) -> URL? {
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        ) else { return nil }
        components.query = nil
        // Strip any user-supplied `user:pass@` from the configured base URL.
        components.user = nil
        components.password = nil
        return components.url
    }

    private func authHeaders() -> [String: String] {
        guard let auth = authHeader() else { return [:] }
        return ["Authorization": auth]
    }

    private func authHeader() -> String? {
        guard let username, !username.isEmpty else { return nil }
        let pair = "\(username):\(password ?? "")"
        guard let data = pair.data(using: .utf8) else { return nil }
        return "Basic \(data.base64EncodedString())"
    }

    private func get<T: Decodable>(path: String, query: [URLQueryItem]) async throws -> T {
        guard var comps = URLComponents(
            url: baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        ) else {
            throw SourceError.networkError(underlying: nil)
        }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw SourceError.notFound }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let auth = authHeader() {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }

        let (data, _) = try await transport.data(for: request)
        return try transport.decode(T.self, from: data, decoder: Self.decoder)
    }
}
