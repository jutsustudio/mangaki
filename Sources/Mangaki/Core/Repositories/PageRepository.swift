import Foundation
import GRDB

/// Persistent cache for chapter page URLs.
///
/// Fetching a chapter's page list is a separate request per
/// chapter open, so reopening a previously-read chapter would round-trip the
/// page list every time. Caching here makes warm opens instant: the reader
/// renders from the local snapshot, then refreshes in the background.
actor PageRepository {
    private let database: DatabaseManager

    init(database: DatabaseManager) { self.database = database }

    func pages(chapterID: String) async throws -> [PageDTO] {
        try await database.read { db in
            try PageRecord
                .filter(Column("chapter_id") == chapterID)
                .order(Column("page_index"))
                .fetchAll(db)
        }.map { record in
            PageDTO(
                id: record.id,
                chapterID: record.chapterID,
                pageIndex: record.pageIndex,
                remoteURL: record.remoteURL.flatMap(URL.init(string:)),
                localPath: record.localPath.map { AppDirectories.resolve(storedPath: $0) },
                width: record.width,
                height: record.height
            )
        }
    }

    /// Replace the cached pages for a chapter. Pages are append-only per
    /// chapter in normal flow, but during reader refresh we want to overwrite
    /// to pick up updated URLs/dimensions.
    /// Existing `local_path` values survive the replace. Sources always report
    /// `localPath: nil`, so a plain delete-and-reinsert would wipe the paths
    /// `DownloadCoordinator` wrote and silently break offline reading the first
    /// time the reader refreshed a downloaded chapter.
    ///
    /// Paths are carried over by page **id**, not by index: a source that
    /// inserts or reorders a page shifts every index after it, and matching by
    /// index glued the wrong downloaded image onto a slot.
    func upsert(_ pages: [PageDTO]) async throws {
        guard !pages.isEmpty else { return }
        let chapterIDs = Set(pages.map(\.chapterID))
        guard chapterIDs.count == 1, let chapterID = chapterIDs.first else {
            throw PageCacheError.mixedChapters
        }
        try await database.write { db in
            let existingPaths = try Row.fetchAll(
                db,
                sql: "SELECT id, local_path FROM page WHERE chapter_id = ? AND local_path IS NOT NULL",
                arguments: [chapterID]
            ).reduce(into: [String: String]()) { acc, row in
                let id: String = row["id"]
                let path: String = row["local_path"]
                acc[id] = path
            }
            try db.execute(
                sql: "DELETE FROM page WHERE chapter_id = ?",
                arguments: [chapterID]
            )
            for page in pages {
                let record = PageRecord(
                    id: page.id,
                    chapterID: chapterID,
                    pageIndex: page.pageIndex,
                    remoteURL: page.remoteURL?.absoluteString,
                    localPath: page.localPath.map(AppDirectories.storedPath(for:)) ?? existingPaths[page.id],
                    width: page.width,
                    height: page.height
                )
                try record.insert(db)
            }
        }
    }
}

enum PageCacheError: LocalizedError {
    /// `upsert` deletes one chapter's cache before inserting, so a mixed batch
    /// would leave the wrong chapter's pages behind.
    case mixedChapters

    var errorDescription: String? {
        switch self {
        case .mixedChapters:
            return String(localized: "Page cache update spans more than one chapter.")
        }
    }
}
