import Foundation

protocol MangaSource: AnyObject, Sendable {
    var id: String { get }
    var displayName: String { get }
    var supportsAuth: Bool { get }

    func mangaList(filter: MangaFilter, cursor: String?) async throws -> MangaPage
    func mangaDetails(slug: String) async throws -> MangaDetails
    func chapters(mangaID: String) async throws -> [ChapterDTO]
    func pages(chapterID: String) async throws -> [PageDTO]
    func image(page: PageDTO) async throws -> Data

    /// Light-novel / web-novel sources return HTML for a chapter body
    /// here. Manga sources return nil and the reader falls through to
    /// image-based `pages()`. Must be in the protocol (not just an
    /// extension default) so dynamic dispatch reaches concrete-type
    /// overrides.
    func chapterText(chapterID: String) async throws -> String?

    /// Optional: fetch taxonomy (labels/genres) for filter UI.
    /// Default impl returns empty.
    func filterTaxonomy() async throws -> FilterTaxonomy

    /// Optional: lookup the aggregate user score (0–10) for a manga by its
    /// URL slug. Used by UpdatesService to backfill ratings for titles that
    /// were imported via channels that don't carry score (e.g. public-profile
    /// bookmarks). Returns `nil` for sources that don't track ratings.
    func score(slug: String) async throws -> Double?
}

extension MangaSource {
    func filterTaxonomy() async throws -> FilterTaxonomy {
        FilterTaxonomy(labels: [])
    }

    func score(slug: String) async throws -> Double? { nil }

    /// Light-novel / web-novel sources return HTML for a chapter's body
    /// here; manga sources return nil and the reader falls through to
    /// image-based `pages()`. The default implementation is `nil` so
    /// existing sources keep working without modification.
    func chapterText(chapterID: String) async throws -> String? { nil }
}

/// Capability: importing a file (CBZ/EPUB/PDF) from the user's device.
/// Implemented only by `LocalSource` — letting callers ask for the capability
/// via protocol dispatch rather than `as? LocalSource` downcasts.
protocol LocalImporting: MangaSource {
    func importFile(at url: URL) async throws -> MangaSummary
}

// MARK: - Filter types

struct MangaFilter: Sendable, Equatable {
    var query: String?
    var type: TriStateSet = .init()              // MANGA, MANHWA, MANHUA, COMICS, OEL_MANGA, RU_MANGA
    var status: TriStateSet = .init()            // ANNOUNCE, ONGOING, FINISHED, HIATUS, CANCELLED
    var translationStatus: TriStateSet = .init() // IN_PROGRESS, FINISHED, FROZEN, ABANDONED
    var rating: TriStateSet = .init()            // GENERAL, SENSITIVE, QUESTIONABLE, EXPLICIT
    var format: TriStateSet = .init()            // DIGEST, DOUJINSHI, IN_COLOR, SINGLE, WEB, WEBTOON, YONKOMA, SHORT
    var labels: TriStateSet = .init()            // dynamic genre slugs
    var sort: MangaSort = .lastChapter

    static let `default` = MangaFilter()

    /// The filter as sent to a source. With 18+ hidden, EXPLICIT goes into
    /// `rating.exclude` so sources can drop those titles server-side (or,
    /// when their list API carries no rating, look it up) instead of the UI
    /// hiding them after the fact and showing half-empty pages.
    func applyingAdultPreference(showAdult: Bool) -> MangaFilter {
        guard !showAdult else { return self }
        var f = self
        f.rating.include.remove(AgeRating.explicit.rawValue)
        f.rating.exclude.insert(AgeRating.explicit.rawValue)
        return f
    }

    /// Number of non-empty filter categories (excluding query and sort).
    var activeCount: Int {
        [type, status, translationStatus, rating, format, labels]
            .filter { !$0.isEmpty }
            .count
    }

    /// Client-side enforcement of the `exclude` tri-state for REST sources
    /// whose APIs only accept additive `include` parameters. Applying it after decoding at least makes the
    /// second tap on a filter chip do something; genre/label excludes stay
    /// server-unsupported because those DTOs don't carry slugs to match on.
    func allows(_ summary: MangaSummary) -> Bool {
        if let value = summary.status, status.exclude.contains(Self.slug(for: value)) { return false }
        if let value = summary.type, type.exclude.contains(Self.slug(for: value)) { return false }
        if let value = summary.ageRating, rating.exclude.contains(Self.slug(for: value)) { return false }
        return true
    }

    private static func slug(for status: MangaStatus) -> String {
        switch status {
        case .ongoing:   return "ONGOING"
        case .completed: return "FINISHED"
        case .hiatus:    return "HIATUS"
        case .cancelled: return "CANCELLED"
        case .announced: return "ANNOUNCE"
        case .licensed:  return "LICENSED"
        }
    }

    private static func slug(for type: MangaType) -> String {
        switch type {
        case .manga:  return "MANGA"
        case .manhwa: return "MANHWA"
        case .manhua: return "MANHUA"
        case .comic:  return "COMICS"
        case .oel:    return "OEL_MANGA"
        case .other:  return "RU_MANGA"
        }
    }

    private static func slug(for rating: AgeRating) -> String {
        switch rating {
        case .general:      return "GENERAL"
        case .sensitive:    return "SENSITIVE"
        case .questionable: return "QUESTIONABLE"
        case .explicit:     return "EXPLICIT"
        }
    }
}

enum MangaSort: String, CaseIterable, Sendable, Identifiable {
    case lastChapter   // newest chapter first — the natural catalog default
    case score         // highest user score first
    case createdAt     // recently added titles first

    var id: String { rawValue }

    var displayName: String {
        let locale = AppSettings.effectiveLocale
        switch self {
        case .lastChapter: return String(localized: "Recently updated", bundle: AppSettings.localizationBundle, locale: locale)
        case .score:       return String(localized: "Top rated", bundle: AppSettings.localizationBundle, locale: locale)
        case .createdAt:   return String(localized: "Recently added", bundle: AppSettings.localizationBundle, locale: locale)
        }
    }

}

struct TriStateSet: Sendable, Equatable {
    var include: Set<String> = []
    var exclude: Set<String> = []

    var isEmpty: Bool { include.isEmpty && exclude.isEmpty }

    enum State { case off, included, excluded }

    func state(of slug: String) -> State {
        if include.contains(slug) { return .included }
        if exclude.contains(slug) { return .excluded }
        return .off
    }

    mutating func cycle(_ slug: String) {
        switch state(of: slug) {
        case .off:
            include.insert(slug)
        case .included:
            include.remove(slug)
            exclude.insert(slug)
        case .excluded:
            exclude.remove(slug)
        }
    }
}

struct FilterTaxonomy: Sendable, Equatable {
    let labels: [LabelEntry]

    static let empty = FilterTaxonomy(labels: [])

    struct LabelEntry: Sendable, Equatable, Identifiable {
        let id: String
        let rootID: String      // Group ID — e.g., TEFCRUw6NQ = Темы
        let slug: String
        let name: String        // localized display name (RU preferred)
    }
}

// MARK: - DTO (intermediate, between Source and DB)

struct MangaSummary: Sendable, Hashable, Identifiable {
    let id: String              // composite: "{sourceID}:{remoteID}"
    let sourceID: String
    let remoteID: String
    let slug: String?
    let title: String
    let coverURL: URL?
    let rating: Double?         // user score (optional — not every source reports it)
    let chaptersCount: Int?
    let nsfw: Bool
    let status: MangaStatus?
    let type: MangaType?
    let ageRating: AgeRating?
    let formats: [String]       // e.g., ["WEBTOON", "IN_COLOR"]
    /// Library reading status, set when importing from a tracker/profile.
    var libraryStatus: LibraryStatus? = nil
    /// Last-read chapter number reported by an external tracker on import.
    /// Stored as text since trackers return it that way ("83", "12.5"). Resolved
    /// to a real `progress` row when chapters are next fetched.
    var importedProgressChapter: String? = nil
}

enum AgeRating: String, Codable, Sendable {
    case general      = "GENERAL"        // 0+
    case sensitive    = "SENSITIVE"      // 12+
    case questionable = "QUESTIONABLE"   // 16+
    case explicit     = "EXPLICIT"       // 18+

    var label: String {
        switch self {
        case .general: return "0+"
        case .sensitive: return "12+"
        case .questionable: return "16+"
        case .explicit: return "18+"
        }
    }

    var isAdult: Bool { self == .questionable || self == .explicit }
}

struct MangaDetails: Sendable, Hashable {
    let summary: MangaSummary
    let titleAlt: String?
    let titleOriginal: String?
    let description: String?
    let author: String?
    let artist: String?
    let publisher: String?
    let year: Int?
    let genres: [String]
    let tags: [String]
    let preferredReadingMode: ReadingMode?
}

struct MangaPage: Sendable {
    let items: [MangaSummary]
    let endCursor: String?
    let hasMore: Bool
    let totalCount: Int?

    /// Returned when a cursor can't be parsed: an empty page stops the scroll
    /// loop, whereas restarting from the first page would loop forever.
    static let empty = MangaPage(items: [], endCursor: nil, hasMore: false, totalCount: nil)
}

/// Offset/page cursors are passed around as strings. `startAt` captures the
/// difference between 0-based sources (Komga) and 1-based
/// ones.
enum PageCursor {
    /// A missing cursor decodes to `startAt` (first page). A cursor that is
    /// present but unparsable or below `startAt` returns `nil`, and the caller
    /// should return `.empty` instead of restarting the list.
    static func int(_ raw: String?, startAt: Int = 0) -> Int? {
        guard let raw else { return startAt }
        guard let value = Int(raw), value >= startAt else { return nil }
        return value
    }
}

struct ChapterDTO: Sendable, Hashable, Identifiable {
    let id: String
    let mangaID: String
    let remoteID: String
    let title: String?
    let number: Double
    let volume: Int?
    let language: String?
    let translator: String?
    let publishedAt: Date
    let pageCount: Int?
    /// Source-side paywall flag. Renders as a lock badge in the chapter
    /// list and blocks reader open. Free for sources without paywalls.
    var isPaid: Bool = false
}

struct PageDTO: Sendable, Hashable, Identifiable {
    let id: String
    let chapterID: String
    let pageIndex: Int
    let remoteURL: URL?
    let localPath: URL?
    let width: Int?
    let height: Int?
    /// Extra request headers needed to fetch `remoteURL` (e.g. the Basic
    /// authorisation header for a personal Komga server). Credentials must
    /// never be embedded in `remoteURL` itself — that URL is persisted to
    /// SQLite, logged, and used as the Nuke cache key.
    var headers: [String: String] = [:]
}

// MARK: - Decoding helpers

/// Decodes a list element-by-element and keeps the ones that succeed.
/// A single malformed node in a 20-item search page should drop that card,
/// not fail the whole page (which used to surface as "Network error" in UI).
struct FailableDecodable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

// MARK: - Errors

enum SourceError: LocalizedError {
    case unauthorized
    case forbidden
    case notFound
    case networkError(underlying: Error?)
    case decodingError(underlying: Error)
    case rateLimited(retryAfter: TimeInterval?)
    case ageVerificationRequired
    case fileCorrupted(reason: String)

    var errorDescription: String? {
        switch self {
        case .unauthorized:          return String(localized: "Authorization required")
        case .forbidden:             return String(localized: "Access denied")
        case .notFound:              return String(localized: "Not found")
        case .networkError(let u):
            if let u {
                let msg = u.localizedDescription
                return String(localized: "Network error: \(msg)")
            }
            return String(localized: "Network error")
        case .decodingError(let u):
            let msg = u.localizedDescription
            return String(localized: "Response parsing error: \(msg)")
        case .rateLimited:           return String(localized: "Too many requests")
        case .ageVerificationRequired: return String(localized: "Age verification required")
        case .fileCorrupted(let r):  return String(localized: "File corrupted: \(r)")
        }
    }
}

extension SourceError {
    /// Parses the delta-seconds form of `Retry-After` (the only form these
    /// APIs emit). Returns `nil` when the header is missing or malformed.
    static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After"),
              let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return max(0, seconds)
    }

    /// Shared mapping for non-2xx responses, so each source doesn't repeat the
    /// same switch. 401/403 are distinct cases now (they used to collapse into
    /// "network error"), and 429 carries the server's `Retry-After`.
    static func http(_ response: HTTPURLResponse) -> SourceError {
        switch response.statusCode {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 429: return .rateLimited(retryAfter: retryAfter(from: response))
        default:  return .networkError(underlying: nil)
        }
    }
}
