import Foundation
import GRDB

struct PageRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "page"

    var id: String
    var chapterID: String
    var pageIndex: Int
    var remoteURL: String?
    var localPath: String?
    var width: Int?
    var height: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case chapterID = "chapter_id"
        case pageIndex = "page_index"
        case remoteURL = "remote_url"
        case localPath = "local_path"
        case width, height
    }
}
