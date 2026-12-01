import Foundation
import GRDB

struct ChapterRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable, Sendable {
    static let databaseTableName = "chapter"

    var id: String
    var mangaID: String
    var remoteID: String
    var title: String?
    var number: Double
    var volume: Int?
    var language: String?
    var translator: String?
    var publishedAt: Date
    var pageCount: Int?
    var read: Bool
    var isPaid: Bool
    var downloadStatus: DownloadStatus
    var downloadLocalPath: String?
    var lastFetchedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case mangaID = "manga_id"
        case remoteID = "remote_id"
        case title, number, volume, language, translator
        case publishedAt = "published_at"
        case pageCount = "page_count"
        case read
        case isPaid = "is_paid"
        case downloadStatus = "download_status"
        case downloadLocalPath = "download_local_path"
        case lastFetchedAt = "last_fetched_at"
    }

    var displayTitle: String {
        ChapterLabel.text(title: title, number: number)
    }
}

/// Human label for a chapter row: the source's title when it supplied one,
/// otherwise "Chapter 12" / "Chapter 12.5". With the "Number chapters"
/// setting on, a title that doesn't mention its own number gets a
/// "Ch. 12 · " prefix — some sources ship bare names ("Fried egg").
///
/// Lives in one place because the chapter list, the updates feed and the
/// reading history each used to format this themselves — three copies of the
/// same rule, and only some of them followed the in-app language.
enum ChapterLabel {
    static func text(title: String?, number: Double?) -> String {
        text(title: title, number: number, numbered: UserDefaults.standard.bool(forKey: AppSettings.chapterNumbers))
    }

    static func text(title: String?, number: Double?, numbered: Bool) -> String {
        let locale = AppSettings.effectiveLocale
        if let title, !title.isEmpty {
            guard numbered, let number, !mentions(number, in: title) else { return title }
            return String(localized: "Ch. \(Self.number(number)) · \(title)", bundle: AppSettings.localizationBundle, locale: locale)
        }
        guard let number else { return String(localized: "Chapter", bundle: AppSettings.localizationBundle, locale: locale) }
        return String(localized: "Chapter \(Self.number(number))", bundle: AppSettings.localizationBundle, locale: locale)
    }

    /// Whether `title` already carries the chapter number as a standalone
    /// number ("Глава 12", "12. Начало", "Ch.12,5") — "112" or "1.2" don't count.
    static func mentions(_ number: Double, in title: String) -> Bool {
        let target = Self.number(number)
        return title
            .split { !($0.isNumber || $0 == "." || $0 == ",") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,")).replacingOccurrences(of: ",", with: ".") }
            .contains { $0 == target || Double($0) == number }
    }

    /// `"12"` / `"12.5"` — the number alone, for titles that add their own
    /// "ch." prefix ("Continue · ch. 12") instead of the word "Chapter".
    static func number(_ n: Double) -> String {
        n == floor(n) ? String(format: "%.0f", n) : String(format: "%.1f", n)
    }
}
