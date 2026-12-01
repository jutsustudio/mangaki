import Foundation
import GRDB

struct MangaRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "manga"

    var id: String
    var sourceID: String
    var remoteID: String
    var slug: String?
    var title: String
    var titleAlt: String?
    var titleOriginal: String?
    var description: String?
    var coverURL: String?
    var author: String?
    var artist: String?
    var publisher: String?
    var status: String?
    var type: String?
    var ageRating: String?
    var rating: Double?
    var year: Int?
    var nsfw: Bool
    var inLibrary: Bool
    var libraryStatus: String?
    var importedProgressChapter: String?
    var addedToLibraryAt: Date?
    var lastReadAt: Date?
    var lastChapterCheckAt: Date?
    var lastFetchedAt: Date
    /// JSON-encoded `[String]` of genre / tag names as supplied by the
    /// source. Decoded on demand via `genresList`.
    var genres: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sourceID = "source_id"
        case remoteID = "remote_id"
        case slug, title
        case titleAlt = "title_alt"
        case titleOriginal = "title_original"
        case description
        case coverURL = "cover_url"
        case author, artist, publisher, status, type
        case ageRating = "age_rating"
        case rating, year, nsfw
        case inLibrary = "in_library"
        case libraryStatus = "library_status"
        case importedProgressChapter = "imported_progress_chapter"
        case addedToLibraryAt = "added_to_library_at"
        case lastReadAt = "last_read_at"
        case lastChapterCheckAt = "last_chapter_check_at"
        case lastFetchedAt = "last_fetched_at"
        case genres
    }

    /// Decoded genre list. Returns `[]` for nil/empty/broken JSON — never
    /// surfaces a "parsing error" to the UI. Memoised because the detail
    /// screen reads this from `body`, i.e. once per render of the same row.
    var genresList: [String] {
        guard let raw = genres, !raw.isEmpty else { return [] }
        return GenreListCache.shared.list(for: raw)
    }

    static func encode(genres: [String]) -> String? {
        guard !genres.isEmpty else { return nil }
        guard let data = try? JSONEncoder().encode(genres) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension MangaRecord {
    /// Construct a fresh record from a source-supplied summary. Fields not
    /// present in the summary (description, author, year, etc.) default to nil
    /// and get populated later by `upsertDetails`.
    static func make(from summary: MangaSummary, inLibrary: Bool, now: Date = Date()) -> MangaRecord {
        MangaRecord(
            id: summary.id,
            sourceID: summary.sourceID,
            remoteID: summary.remoteID,
            slug: summary.slug,
            title: summary.title,
            titleAlt: nil, titleOriginal: nil, description: nil,
            coverURL: summary.coverURL?.absoluteString,
            author: nil, artist: nil, publisher: nil,
            status: summary.status?.rawValue, type: summary.type?.rawValue,
            ageRating: summary.ageRating?.rawValue,
            rating: summary.rating, year: nil,
            nsfw: summary.nsfw,
            inLibrary: inLibrary,
            libraryStatus: summary.libraryStatus?.rawValue,
            importedProgressChapter: summary.importedProgressChapter,
            addedToLibraryAt: inLibrary ? now : nil,
            lastReadAt: nil,
            lastChapterCheckAt: nil,
            lastFetchedAt: now,
            genres: nil
        )
    }

    /// Apply an incoming summary onto an existing record. Returns the updated
    /// copy; caller persists. Only overwrites fields when the incoming value
    /// is non-nil — preserves existing data for unspecified fields.
    func applying(_ summary: MangaSummary, now: Date = Date()) -> MangaRecord {
        var record = self
        record.title = summary.title
        if let slug = summary.slug { record.slug = slug }
        if let cover = summary.coverURL?.absoluteString { record.coverURL = cover }
        if let rating = summary.rating { record.rating = rating }
        if let status = summary.status?.rawValue { record.status = status }
        if let type = summary.type?.rawValue { record.type = type }
        record.nsfw = summary.nsfw
        if let age = summary.ageRating?.rawValue { record.ageRating = age }
        record.lastFetchedAt = now
        return record
    }
}

enum MangaStatus: String, Codable, Sendable, CaseIterable {
    case ongoing, completed, hiatus, cancelled, licensed, announced

    /// Publication status of the work, not the reader's progress — hence
    /// "Finished" rather than the library's "Completed".
    var displayName: String {
        let locale = AppSettings.effectiveLocale
        switch self {
        case .ongoing:   return String(localized: "Ongoing", bundle: AppSettings.localizationBundle, locale: locale)
        case .completed: return String(localized: "Finished", bundle: AppSettings.localizationBundle, locale: locale)
        case .hiatus:    return String(localized: "Hiatus", bundle: AppSettings.localizationBundle, locale: locale)
        case .cancelled: return String(localized: "Cancelled", bundle: AppSettings.localizationBundle, locale: locale)
        case .licensed:  return String(localized: "Licensed", bundle: AppSettings.localizationBundle, locale: locale)
        case .announced: return String(localized: "Announced", bundle: AppSettings.localizationBundle, locale: locale)
        }
    }

}

enum MangaType: String, Codable, Sendable, CaseIterable {
    case manga, manhwa, manhua, comic, oel, other

}

/// User-curated reading status for a manga in the local library.
enum LibraryStatus: String, Codable, Sendable, CaseIterable, Identifiable {
    case reading, planning, completed, onHold, dropped, rereading

    var id: String { rawValue }

    var displayName: String {
        let locale = AppSettings.effectiveLocale
        switch self {
        case .reading:   return String(localized: "Reading", bundle: AppSettings.localizationBundle, locale: locale)
        case .planning:  return String(localized: "Planning", bundle: AppSettings.localizationBundle, locale: locale)
        case .completed: return String(localized: "Completed", bundle: AppSettings.localizationBundle, locale: locale)
        case .onHold:    return String(localized: "On hold", bundle: AppSettings.localizationBundle, locale: locale)
        case .dropped:   return String(localized: "Dropped", bundle: AppSettings.localizationBundle, locale: locale)
        case .rereading: return String(localized: "Rereading", bundle: AppSettings.localizationBundle, locale: locale)
        }
    }

    /// SF Symbol name for badges and menus.
    var iconName: String {
        switch self {
        case .reading:   return "book.fill"
        case .planning:  return "bookmark.fill"
        case .completed: return "checkmark.circle.fill"
        case .onHold:    return "pause.circle.fill"
        case .dropped:   return "xmark.circle.fill"
        case .rereading: return "arrow.clockwise.circle.fill"
        }
    }

}

enum ReadingMode: String, Codable, Sendable {
    case auto, paged, webtoon
}

enum ReadingDirection: String, Codable, Sendable {
    case auto, ltr, rtl
}

enum DownloadStatus: String, Codable, Sendable {
    case none, queued, downloading, completed, failed, paused
}

/// One-entry memo for `MangaRecord.genresList`.
///
/// `MangaRecord` is a value type decoded by GRDB, so there is nowhere on the
/// record itself to hold a decoded copy without writing a custom `init(from:)`
/// for all thirty columns. A single shared entry is enough in practice: the
/// detail screen asks for the same record over and over, and a different
/// record simply replaces it. Locked because rows are decoded on the reader
/// pool and rendered on the main one.
private final class GenreListCache: @unchecked Sendable {
    static let shared = GenreListCache()

    private let lock = NSLock()
    private var cachedRaw: String?
    private var cachedValue: [String] = []

    func list(for raw: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if cachedRaw == raw { return cachedValue }

        let decoded = raw.data(using: .utf8)
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        cachedRaw = raw
        cachedValue = decoded
        return decoded
    }
}
