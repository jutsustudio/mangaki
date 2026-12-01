import Foundation
import GRDB

struct DownloadItemRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "download_item"

    var id: String
    var chapterID: String
    var mangaID: String
    var status: String
    var priority: Int
    var totalPages: Int?
    var completedPages: Int
    var errorMessage: String?
    var queuedAt: Date
    var startedAt: Date?
    var completedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case chapterID = "chapter_id"
        case mangaID = "manga_id"
        case status, priority
        case totalPages = "total_pages"
        case completedPages = "completed_pages"
        case errorMessage = "error_message"
        case queuedAt = "queued_at"
        case startedAt = "started_at"
        case completedAt = "completed_at"
    }
}
