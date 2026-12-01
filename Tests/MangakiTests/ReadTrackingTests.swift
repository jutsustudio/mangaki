import XCTest
import GRDB
@testable import Mangaki

/// Chapters stayed unread after being read: the read flag was only set when
/// the reader reported the last page as current, which a webtoon's short
/// final panel or a swipe into the next chapter never did. These tests pin
/// the rules now owned by `ReadingTracker` and `ReadingRepository`.
@MainActor
final class ReadTrackingTests: XCTestCase {
    private let mangaID = "local:m1"
    private let chapterIDs = ["local:c1", "local:c2", "local:c3"]

    private var dbPath: String!
    private var database: DatabaseManager!
    private var repo: ReadingRepository!

    override func setUp() async throws {
        dbPath = NSTemporaryDirectory() + "mangaki-test-\(UUID().uuidString).sqlite"
        database = DatabaseManager()
        try await database.open(path: dbPath)
        repo = ReadingRepository(database: database)
        try await seed()
    }

    override func tearDown() async throws {
        repo = nil
        database = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
    }

    // MARK: - Repository

    func testCompletedBookmarkMarksChapterRead() async throws {
        try await repo.saveProgress(mangaID: mangaID, chapterID: "local:c1", pageIndex: 9, completed: true)
        let read = try await readChapters()
        XCTAssertEqual(read, ["local:c1"])
    }

    func testStaleCompletedWriteStillMarksRead() async throws {
        // The position is stale, the fact that the chapter was finished isn't.
        let newer = Date(timeIntervalSince1970: 1_700_000_000)
        try await repo.saveProgress(mangaID: mangaID, chapterID: "local:c2", pageIndex: 0, completed: false, updatedAt: newer)
        try await repo.saveProgress(mangaID: mangaID, chapterID: "local:c1", pageIndex: 9, completed: true,
                                    updatedAt: newer.addingTimeInterval(-10))
        let read = try await readChapters()
        XCTAssertEqual(read, ["local:c1"])
        let bookmark = try await repo.progress(mangaID: mangaID)
        XCTAssertEqual(bookmark?.chapterID, "local:c2")
    }

    func testUnmarkingClearsBookmarkCompletion() async throws {
        try await repo.saveProgress(mangaID: mangaID, chapterID: "local:c1", pageIndex: 9, completed: true)
        try await repo.setRead(chapterIDs: ["local:c1"], read: false, mangaID: mangaID)
        let read = try await readChapters()
        XCTAssertEqual(read, [])
        let bookmark = try await repo.progress(mangaID: mangaID)
        XCTAssertEqual(bookmark?.completed, false)
    }

    func testMarkReadUpTo() async throws {
        try await repo.markReadUpTo(mangaID: mangaID, chapterNumber: 2)
        let read = try await readChapters()
        XCTAssertEqual(read, ["local:c1", "local:c2"])
    }

    // MARK: - Tracker

    func testReachingLastPageMarksReadWithoutLeaving() async throws {
        let tracker = ReadingTracker(mangaID: mangaID, chapterID: "local:c1", repository: repo)
        tracker.update(.page(index: 0, count: 10))
        tracker.update(.page(index: 9, count: 10))
        try await waitUntil { try await self.readChapters() == ["local:c1"] }
    }

    func testMovingToNextChapterMarksTheOneLeftRead() async throws {
        // The webtoon case: the last page never became "current".
        let tracker = ReadingTracker(mangaID: mangaID, chapterID: "local:c1", repository: repo)
        tracker.update(.page(index: 7, count: 10))
        tracker.switchChapter(to: "local:c2", forward: true)
        try await waitUntil { try await self.readChapters() == ["local:c1"] }
    }

    func testGoingBackDoesNotMarkRead() async throws {
        let tracker = ReadingTracker(mangaID: mangaID, chapterID: "local:c2", repository: repo)
        tracker.update(.page(index: 3, count: 10))
        tracker.switchChapter(to: "local:c1", forward: false)
        tracker.update(.page(index: 2, count: 10))
        tracker.flush()
        try await waitUntil {
            let bookmark = try await self.repo.progress(mangaID: self.mangaID)
            return bookmark?.chapterID == "local:c1" && bookmark?.pageIndex == 2
        }
        let read = try await readChapters()
        XCTAssertEqual(read, [])
    }

    func testTextChapterCompletesNearTheEnd() async throws {
        let tracker = ReadingTracker(mangaID: mangaID, chapterID: "local:c3", repository: repo)
        tracker.update(.scroll(0.96))
        try await waitUntil { try await self.readChapters() == ["local:c3"] }
        let bookmark = try await repo.progress(mangaID: mangaID)
        XCTAssertEqual(bookmark?.pageIndex, 96)
        XCTAssertEqual(bookmark?.completed, true)
    }

    // MARK: - Helpers

    private func readChapters() async throws -> [String] {
        try await database.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM chapter WHERE read = 1 ORDER BY number")
        }
    }

    /// Tracker writes run on their own tasks; poll the database briefly.
    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("condition not met within 2 s")
    }

    private func seed() async throws {
        let now = Date()
        let (mangaID, chapterIDs) = (mangaID, chapterIDs)
        try await database.write { db in
            try db.execute(sql: """
                INSERT INTO manga (id, source_id, remote_id, title, in_library, last_fetched_at)
                VALUES (?, 'local', 'm1', 'Tracking Test', 1, ?)
                """, arguments: [mangaID, now])
            for (offset, chapterID) in chapterIDs.enumerated() {
                try db.execute(sql: """
                    INSERT INTO chapter (id, manga_id, remote_id, number, published_at, last_fetched_at, download_status)
                    VALUES (?, ?, ?, ?, ?, ?, 'none')
                    """, arguments: [chapterID, mangaID, chapterID, Double(offset + 1), now, now])
            }
        }
    }
}
