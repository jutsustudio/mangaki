import Foundation
import GRDB

struct ProgressRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    static let databaseTableName = "progress"

    var mangaID: String
    var chapterID: String?
    var pageIndex: Int
    var completed: Bool
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case mangaID = "manga_id"
        case chapterID = "chapter_id"
        case pageIndex = "page_index"
        case completed
        case updatedAt = "updated_at"
    }
}
