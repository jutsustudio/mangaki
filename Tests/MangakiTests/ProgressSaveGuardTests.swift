import XCTest
import GRDB
@testable import Mangaki

/// The reader writes its bookmark from two places that can race: the chapter it
/// just left is saved from a detached task, the chapter now open is saved from a
/// debounced task. The detached write can land *after* the debounced one, and
/// the old unconditional upsert rolled `progress` back to the previous chapter.
///
/// `saveProgress` now carries the time of the **event** and only applies a write
/// whose `updated_at` is not older than the stored one. These tests drive the
/// ordering through the public API on a throwaway database.
final class ProgressSaveGuardTests: XCTestCase {
    private let mangaID = "local:m1"
    private let chapterOneID = "local:c1"
    private let chapterTwoID = "local:c2"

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

    // MARK: - Ordering

    func testStaleWriteDoesNotOverwriteNewerProgress() async throws {
        try await seedMangaAndChapters()
        let repo = ReadingRepository(database: database)

        // Whole-second dates: GRDB stores dates as TEXT with millisecond
        // precision, so these round-trip exactly and comparisons stay readable.
        let newer = Date(timeIntervalSince1970: 1_700_000_000)
        try await repo.saveProgress(
            mangaID: mangaID, chapterID: chapterTwoID, pageIndex: 12,
            completed: true, updatedAt: newer
        )

        let older = newer.addingTimeInterval(-300)
        try await repo.saveProgress(
            mangaID: mangaID, chapterID: chapterOneID, pageIndex: 3,
            completed: false, updatedAt: older
        )

        let stored = try await repo.progress(mangaID: mangaID)
        XCTAssertEqual(stored?.chapterID, chapterTwoID,
                       "a late write for the chapter just left must not roll the bookmark back")
        XCTAssertEqual(stored?.pageIndex, 12)
        XCTAssertEqual(stored?.completed, true)
        XCTAssertEqual(stored?.updatedAt, newer)

        // Library sorting reads `last_read_at`; a rejected write must not drag
        // it backwards either.
        let lastReadAt: Date? = try await readLastReadAt()
        XCTAssertEqual(lastReadAt, newer)
    }

    func testNewerWriteReplacesOlderProgress() async throws {
        try await seedMangaAndChapters()
        let repo = ReadingRepository(database: database)

        let older = Date(timeIntervalSince1970: 1_700_000_000)
        try await repo.saveProgress(
            mangaID: mangaID, chapterID: chapterOneID, pageIndex: 3,
            completed: false, updatedAt: older
        )

        let newer = older.addingTimeInterval(60)
        try await repo.saveProgress(
            mangaID: mangaID, chapterID: chapterTwoID, pageIndex: 0,
            completed: true, updatedAt: newer
        )

        let stored = try await repo.progress(mangaID: mangaID)
        XCTAssertEqual(stored?.chapterID, chapterTwoID, "forward progress must still be written")
        XCTAssertEqual(stored?.updatedAt, newer)

        let lastReadAt: Date? = try await readLastReadAt()
        XCTAssertEqual(lastReadAt, newer)
    }

    func testEqualTimestampWriteStillApplies() async throws {
        // The guard is `>=`, not `>`: re-saving the same event (a retry, or the
        // debounce firing twice with the recorded stamp) must be idempotent
        // instead of silently dropped. Otherwise the last page of a chapter
        // would never be recorded.
        try await seedMangaAndChapters()
        let repo = ReadingRepository(database: database)

        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try await repo.saveProgress(
            mangaID: mangaID, chapterID: chapterOneID, pageIndex: 1,
            completed: false, updatedAt: stamp
        )
        try await repo.saveProgress(
            mangaID: mangaID, chapterID: chapterOneID, pageIndex: 20,
            completed: true, updatedAt: stamp
        )

        let stored = try await repo.progress(mangaID: mangaID)
        XCTAssertEqual(stored?.pageIndex, 20)
        XCTAssertEqual(stored?.completed, true)
    }

    // MARK: - Helpers

    /// `local` is the only source seeded by v001 and foreign keys are on, so
    /// the manga and its chapters have to hang off it.
    private func seedMangaAndChapters() async throws {
        let now = Date()
        let mangaID = self.mangaID
        let chapterIDs = [chapterOneID, chapterTwoID]
        try await database.write { db in
            try db.execute(sql: """
                INSERT INTO manga
                    (id, source_id, remote_id, title, in_library, last_fetched_at)
                VALUES (?, 'local', 'm1', 'Ordering Test', 1, ?)
                """, arguments: [mangaID, now])
            for chapterID in chapterIDs {
                try db.execute(sql: """
                    INSERT INTO chapter
                        (id, manga_id, remote_id, number, published_at,
                         last_fetched_at, download_status)
                    VALUES (?, ?, ?, 1.0, ?, ?, 'none')
                    """, arguments: [chapterID, mangaID, chapterID, now, now])
            }
        }
    }

    private func readLastReadAt() async throws -> Date? {
        try await database.read { db in
            try Date.fetchOne(db, sql: "SELECT last_read_at FROM manga WHERE id = ?",
                              arguments: ["local:m1"])
        }
    }
}
