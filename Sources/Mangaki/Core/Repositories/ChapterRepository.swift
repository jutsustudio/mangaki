import Foundation
import GRDB

/// Flat row shape used by the Updates feed — chapter + the manga fields the UI needs.
struct LibraryUpdateRow: FetchableRecord, Sendable, Equatable, Identifiable {
    let chapterID: String
    let mangaID: String
    let chapterTitle: String?
    let chapterNumber: Double
    let publishedAt: Date
    let pageCount: Int?
    let downloadStatus: DownloadStatus
    let mangaTitle: String
    let coverURL: String?

    var id: String { chapterID }

    var displayChapter: String {
        ChapterLabel.text(title: chapterTitle, number: chapterNumber)
    }

    init(row: Row) {
        self.chapterID      = row["chapter_id"]
        self.mangaID        = row["manga_id"]
        self.chapterTitle   = row["chapter_title"]
        self.chapterNumber  = row["chapter_number"]
        self.publishedAt    = row["published_at"]
        self.pageCount      = row["page_count"]
        let rawStatus: String = row["download_status"]
        self.downloadStatus = DownloadStatus(rawValue: rawStatus) ?? .none
        self.mangaTitle     = row["manga_title"]
        self.coverURL       = row["cover_url"]
    }
}

/// Per-title chapter totals for the library grid's filters and sorts.
struct LibraryChapterStats: Equatable, Sendable {
    var total: Int
    var unread: Int
    var latestChapterAt: Date?

    var read: Int { total - unread }
}

actor ChapterRepository {
    private let database: DatabaseManager
    init(database: DatabaseManager) { self.database = database }

    func upsert(_ chapters: [ChapterDTO]) async throws {
        guard !chapters.isEmpty else { return }
        try await database.write { db in
            let now = Date()
            // One prefetch for the batch: a chapter list is 50–2000 rows and
            // the per-row `fetchOne` was the dominant cost of a refresh.
            let existing = try ChapterRecord.fetchAll(db, keys: chapters.map(\.id))
            var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            for c in chapters {
                do {
                    if var record = byID[c.id] {
                        record.title = c.title ?? record.title
                        record.number = c.number
                        record.volume = c.volume ?? record.volume
                        record.language = c.language ?? record.language
                        record.translator = c.translator ?? record.translator
                        record.pageCount = c.pageCount ?? record.pageCount
                        record.publishedAt = c.publishedAt
                        record.isPaid = c.isPaid
                        record.lastFetchedAt = now
                        byID[c.id] = record
                        try record.update(db)
                    } else {
                        let record = ChapterRecord(
                            id: c.id, mangaID: c.mangaID, remoteID: c.remoteID,
                            title: c.title, number: c.number, volume: c.volume,
                            language: c.language, translator: c.translator,
                            publishedAt: c.publishedAt, pageCount: c.pageCount,
                            read: false, isPaid: c.isPaid, downloadStatus: .none,
                            downloadLocalPath: nil, lastFetchedAt: now
                        )
                        byID[c.id] = record
                        try record.insert(db)
                    }
                } catch {
                    // A single row can still lose to UNIQUE(manga_id, remote_id)
                    // when the source re-issued a chapter under a new id. SQLite
                    // rolls back just this statement, so keep the rest of the
                    // list instead of freezing the whole chapter list.
                    continue
                }
            }
        }
    }

    func chapter(id: String) async throws -> ChapterRecord? {
        try await database.read { db in
            try ChapterRecord.fetchOne(db, key: id)
        }
    }

    func chapters(mangaID: String) async throws -> [ChapterRecord] {
        try await database.read { db in
            try ChapterRecord
                .filter(Column("manga_id") == mangaID)
                .order(Column("number").desc, Column("volume").desc)
                .fetchAll(db)
        }
    }

    /// Map mangaID → set of chapter IDs we already have stored. Used by
    /// the updates service to detect genuinely new chapters per refresh
    /// without an N+1 query per title.
    func knownChapterIDs(forMangaIDs mangaIDs: [String]) async throws -> [String: Set<String>] {
        guard !mangaIDs.isEmpty else { return [:] }
        return try await database.read { db in
            let placeholders = Array(repeating: "?", count: mangaIDs.count).joined(separator: ",")
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT manga_id, id FROM chapter WHERE manga_id IN (\(placeholders))",
                arguments: StatementArguments(mangaIDs)
            )
            var result: [String: Set<String>] = [:]
            for row in rows {
                let mid: String = row["manga_id"]
                let cid: String = row["id"]
                result[mid, default: []].insert(cid)
            }
            return result
        }
    }

    /// Recent unread chapters from titles currently in the library.
    /// Joined with manga so the UI can show cover + manga title without an extra fetch.
    func recentUnreadInLibrary(limit: Int = 200) async throws -> [LibraryUpdateRow] {
        try await database.read { db in
            let sql = """
                SELECT
                    c.id            AS chapter_id,
                    c.manga_id      AS manga_id,
                    c.title         AS chapter_title,
                    c.number        AS chapter_number,
                    c.published_at  AS published_at,
                    c.page_count    AS page_count,
                    c.download_status AS download_status,
                    m.title         AS manga_title,
                    m.cover_url     AS cover_url
                FROM chapter c
                JOIN manga   m ON m.id = c.manga_id
                WHERE m.in_library = 1 AND c.read = 0
                ORDER BY c.published_at DESC, c.number DESC
                LIMIT ?
            """
            return try LibraryUpdateRow.fetchAll(db, sql: sql, arguments: [limit])
        }
    }

    /// Map `manga_id → completed-download count`. One query, used by the
    /// library grid to badge titles that have offline chapters available.
    /// Rows without a recorded directory are skipped: `download_status` is a
    /// claim, `download_local_path` is what `reconcileDownloadedFiles` verified
    /// at launch.
    func downloadedCountsByManga() async throws -> [String: Int] {
        try await database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT manga_id, COUNT(*) AS n
                FROM chapter
                WHERE download_status = ? AND download_local_path IS NOT NULL
                GROUP BY manga_id
                """, arguments: [DownloadStatus.completed.rawValue])
            var result: [String: Int] = [:]
            result.reserveCapacity(rows.count)
            for row in rows {
                let id: String = row["manga_id"]
                let n: Int = row["n"]
                result[id] = n
            }
            return result
        }
    }

    /// Map `manga_id → chapter totals` for every library title, in one
    /// grouped query. Feeds the library's progress filters and the
    /// "latest chapter" / "unread" sorts. Titles whose chapter list was never
    /// fetched have no entry.
    func libraryChapterStats() async throws -> [String: LibraryChapterStats] {
        try await database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT c.manga_id,
                       COUNT(*) AS total,
                       SUM(CASE WHEN c.read = 0 THEN 1 ELSE 0 END) AS unread,
                       MAX(c.published_at) AS latest
                FROM chapter c
                JOIN manga m ON m.id = c.manga_id
                WHERE m.in_library = 1
                GROUP BY c.manga_id
                """)
            var result: [String: LibraryChapterStats] = [:]
            result.reserveCapacity(rows.count)
            for row in rows {
                let id: String = row["manga_id"]
                result[id] = LibraryChapterStats(
                    total: row["total"],
                    unread: row["unread"],
                    latestChapterAt: row["latest"]
                )
            }
            return result
        }
    }

    /// Number of chapters waiting in or going through the download queue.
    /// Drives the badge on the Library's Downloads button.
    func activeDownloadCount() async throws -> Int {
        try await database.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM download_item WHERE status IN (?, ?)
                """, arguments: [DownloadStatus.queued.rawValue, DownloadStatus.downloading.rawValue]) ?? 0
        }
    }

    /// Cross-check "downloaded" chapters against the filesystem.
    ///
    /// The database lives in the app container and is included in iCloud
    /// backups; the page images are explicitly excluded from them. After a
    /// device migration or a restore, every chapter still says `completed` and
    /// the reader opens blank pages that cannot be re-downloaded, because the
    /// `download_item` is already terminal. Run once at bootstrap: chapters
    /// whose files are gone go back to `none`, their page paths are cleared and
    /// the stale queue row is dropped so the user can fetch them again.
    ///
    /// Only `completed` is inspected on purpose — a `downloading` row has no
    /// directory yet and is recovered by `DownloadCoordinator.requeueInterrupted`.
    /// Returns how many chapters were reset.
    @discardableResult
    func reconcileDownloadedFiles() async throws -> Int {
        let fileManager = FileManager.default
        let rows: [(chapterID: String, directory: String?, pagePath: String?)] = try await database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT c.id AS chapter_id, c.download_local_path AS chapter_path,
                       p.local_path AS page_path
                FROM chapter c
                LEFT JOIN page p ON p.chapter_id = c.id AND p.local_path IS NOT NULL
                WHERE c.download_status = ?
                """, arguments: [DownloadStatus.completed.rawValue])
            .map { ($0["chapter_id"], $0["chapter_path"], $0["page_path"]) }
        }
        guard !rows.isEmpty else { return 0 }

        // Group per chapter so a chapter is judged once: one missing page means
        // the offline copy is incomplete and must be re-downloaded wholesale.
        struct ChapterFiles {
            var directory: String?
            var pagePaths: [String] = []
        }
        var files: [String: ChapterFiles] = [:]
        for (chapterID, directory, pagePath) in rows {
            var entry = files[chapterID] ?? ChapterFiles(directory: directory)
            if let pagePath { entry.pagePaths.append(pagePath) }
            files[chapterID] = entry
        }

        var broken: [String] = []
        for (chapterID, entry) in files {
            if !entry.pagePaths.isEmpty {
                let allPresent = entry.pagePaths.allSatisfy {
                    fileManager.fileExists(atPath: AppDirectories.resolve(storedPath: $0).path)
                }
                if !allPresent { broken.append(chapterID) }
                continue
            }
            // No page rows to check — fall back to the directory the
            // coordinator recorded on completion.
            if let directory = entry.directory,
               fileManager.fileExists(atPath: AppDirectories.resolve(storedPath: directory).path) {
                continue
            }
            broken.append(chapterID)
        }
        guard !broken.isEmpty else { return 0 }

        try await database.write { [broken] db in
            let placeholders = Array(repeating: "?", count: broken.count).joined(separator: ",")
            try db.execute(
                sql: """
                    UPDATE chapter
                    SET download_status = ?, download_local_path = NULL
                    WHERE id IN (\(placeholders))
                """,
                arguments: StatementArguments([DownloadStatus.none.rawValue] + broken)
            )
            try db.execute(
                sql: "UPDATE page SET local_path = NULL WHERE chapter_id IN (\(placeholders))",
                arguments: StatementArguments(broken)
            )
            try db.execute(
                sql: "DELETE FROM download_item WHERE chapter_id IN (\(placeholders))",
                arguments: StatementArguments(broken)
            )
        }
        return broken.count
    }
}
