import XCTest
import GRDB
@testable import Mangaki

/// Regression cover for the two defects that made offline reading — the point
/// of the app — not work end to end:
///
///   1. a download interrupted by a kill stayed `downloading` forever, and
///      `nextItem()` only ever selects `queued`, so the queue never saw it again;
///   2. nothing wrote `page.local_path`, so a finished download left no row
///      pointing at the files on disk, and a refresh in the reader would have
///      erased any that existed.
final class DownloadOfflineTests: XCTestCase {
    private var dbPath: String!
    private var database: DatabaseManager!

    override func setUp() async throws {
        dbPath = NSTemporaryDirectory() + "mangaki-test-\(UUID().uuidString).sqlite"
        database = DatabaseManager()
        try await database.open(path: dbPath)
    }

    override func tearDown() async throws {
        database = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
    }

    // MARK: - Interrupted downloads

    func testInterruptedDownloadReturnsToQueue() async throws {
        let coordinator = DownloadCoordinator(
            database: database,
            sourceRegistry: await SourceRegistry()
        )
        try await seedChapter(id: "ch-1", mangaID: "local:manga-1")
        try await insertItem(id: "item-1", chapterID: "ch-1", status: .downloading)

        await coordinator.requeueInterrupted()

        let status = try await status(ofItem: "item-1")
        XCTAssertEqual(status, DownloadStatus.queued.rawValue,
                       "a download stranded in `downloading` by a kill must be picked up again")
    }

    func testQueueRecoveryLeavesOtherStatesAlone() async throws {
        let coordinator = DownloadCoordinator(
            database: database,
            sourceRegistry: await SourceRegistry()
        )
        try await seedChapter(id: "ch-2", mangaID: "local:manga-1")
        try await seedChapter(id: "ch-3", mangaID: "local:manga-1")
        try await insertItem(id: "done", chapterID: "ch-2", status: .completed)
        try await insertItem(id: "held", chapterID: "ch-3", status: .paused)

        await coordinator.requeueInterrupted()

        let done = try await status(ofItem: "done")
        let held = try await status(ofItem: "held")
        XCTAssertEqual(done, DownloadStatus.completed.rawValue, "completed must not be requeued")
        XCTAssertEqual(held, DownloadStatus.paused.rawValue, "a deliberate pause must survive restart")
    }

    // MARK: - Offline page paths

    func testRefreshingPagesKeepsLocalPaths() async throws {
        let repo = PageRepository(database: database)
        try await seedChapter(id: "ch-4", mangaID: "local:manga-1")

        // What the coordinator writes once a chapter finishes downloading.
        try await database.write { db in
            try db.execute(sql: """
                INSERT INTO page (id, chapter_id, page_index, remote_url, local_path)
                VALUES ('p0', 'ch-4', 0, 'https://cdn/0.jpg', '/tmp/ch-4/0000.jpg')
            """)
        }

        // What the reader does on open: refresh the page list from the source,
        // which always reports localPath == nil.
        try await repo.upsert([
            PageDTO(id: "p0", chapterID: "ch-4", pageIndex: 0,
                    remoteURL: URL(string: "https://cdn/0.jpg"), localPath: nil,
                    width: nil, height: nil),
            PageDTO(id: "p1", chapterID: "ch-4", pageIndex: 1,
                    remoteURL: URL(string: "https://cdn/1.jpg"), localPath: nil,
                    width: nil, height: nil),
        ])

        let pages = try await repo.pages(chapterID: "ch-4")
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages[0].localPath?.path, "/tmp/ch-4/0000.jpg",
                       "a network refresh must not erase the downloaded file's path")
        XCTAssertNil(pages[1].localPath, "a page that was never downloaded stays remote-only")
    }

    // MARK: - Schema

    func testDownloadStatusIsIndexed() async throws {
        // The library badge query filters chapters by download_status on every
        // render; without an index that is a full table scan.
        let indexed = try await database.read { db in
            try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'index' AND tbl_name = 'chapter'
            """)
        }
        XCTAssertTrue(indexed.contains("idx_chapter_download_status"))
    }

    // MARK: - Helpers

    /// `local` is the one source seeded by v001, and foreign keys are on, so
    /// rows must hang off it rather than an invented source id.
    private func seedChapter(id: String, mangaID: String) async throws {
        let now = Date()
        try await database.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO manga
                    (id, source_id, remote_id, title, in_library, last_fetched_at)
                VALUES (?, 'local', 'manga-1', 'Test', 0, ?)
            """, arguments: [mangaID, now])
            try db.execute(sql: """
                INSERT INTO chapter
                    (id, manga_id, remote_id, number, published_at,
                     last_fetched_at, download_status)
                VALUES (?, ?, ?, 1.0, ?, ?, 'none')
            """, arguments: [id, mangaID, id, now, now])
        }
    }

    private func insertItem(id: String, chapterID: String, status: DownloadStatus) async throws {
        try await database.write { db in
            try db.execute(sql: """
                INSERT INTO download_item
                    (id, chapter_id, manga_id, status, priority, completed_pages, queued_at)
                VALUES (?, ?, 'local:manga-1', ?, 0, 0, ?)
            """, arguments: [id, chapterID, status.rawValue, Date()])
        }
    }

    private func status(ofItem id: String) async throws -> String? {
        try await database.read { db in
            try String.fetchOne(db, sql: "SELECT status FROM download_item WHERE id = ?",
                                arguments: [id])
        }
    }
}
