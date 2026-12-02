import Foundation

/// Client for [Komga](https://komga.org)'s REST API at `<baseURL>/api/v1/...` with
/// optional HTTP Basic auth. Each configured server is its own `MangaSource` with id
/// `komga:<config-id>`, which keeps libraries separate via the composite ID prefix.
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

    /// Images are loaded by Nuke, not this URLSession, and their URLs carry no
    /// credentials, so the Basic header is registered per endpoint for `MangakiImage`
    /// to attach. Not in `init`: a throwaway "Test connection" probe must not replace
    /// the header of a saved server on the same endpoint.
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
        // `slug` is the Komga series UUID.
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
        // Source id is `komga:<uuid>`: split against it, not at the first colon.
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
        // Cached page rows carry no headers; fall back to this source's credentials.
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

    /// Unset direction leaves the reader on its own guess.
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
            // Komga falls back to the file name ("0001") when a book has no title; the
            // number already says that, so show no title then.
            title: b.metadata?.title.flatMap { $0 == b.name ? nil : $0 },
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

    /// Credentials never go into the URL: it is persisted in `page.remote_url`,
    /// logged, and used as Nuke's cache key, while the password lives in the Keychain.
    private func url(path: String) -> URL? {
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        ) else { return nil }
        components.query = nil
        // Drop `user:pass@` the user may have typed into the base URL.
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
