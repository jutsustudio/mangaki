import XCTest
import GRDB
@testable import Mangaki

/// Library filters and sorts run over a real database: the chapter totals come
/// from one grouped query, so the SQL and the in-memory pass are checked together.
final class LibraryFilterTests: XCTestCase {
    private var dbPath: String!
    private var database: DatabaseManager!

    override func setUp() async throws {
        dbPath = NSTemporaryDirectory() + "mangaki-test-\(UUID().uuidString).sqlite"
        database = DatabaseManager()
        try await database.open(path: dbPath)

        // a: 3 chapters, 1 read · b: 2 chapters, none read · c: all read
        // d: no chapters fetched yet, never opened · e: other source, finished
        try await seedManga("a", title: "Alpha", source: "local", status: "ongoing", lastRead: Date(timeIntervalSince1970: 300))
        try await seedManga("b", title: "Bravo", source: "local", status: "ongoing", lastRead: nil)
        try await seedManga("c", title: "Charlie", source: "local", status: "completed", lastRead: Date(timeIntervalSince1970: 100))
        try await seedManga("d", title: "Delta", source: "local", status: nil, lastRead: nil)
        try await seedManga("e", title: "Echo", source: "komga:1", status: "completed", lastRead: Date(timeIntervalSince1970: 200))
        try await seedChapters("a", read: [true, false, false], newest: 50)
        try await seedChapters("b", read: [false, false], newest: 90)
        try await seedChapters("c", read: [true, true], newest: 10)
        try await seedChapters("e", read: [true], newest: 70)
    }

    override func tearDown() async throws {
        database = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
    }

    func testChapterStatsCountUnreadAndNewest() async throws {
        let stats = try await ChapterRepository(database: database).libraryChapterStats()
        XCTAssertEqual(stats["a"], LibraryChapterStats(total: 3, unread: 2, latestChapterAt: Date(timeIntervalSince1970: 50)))
        XCTAssertEqual(stats["c"]?.unread, 0)
        XCTAssertNil(stats["d"], "a title whose chapters were never fetched has no totals")
    }

    func testProgressFilters() async throws {
        let r1 = try await titles(progress: .hasUnread)
        XCTAssertEqual(r1, ["Alpha", "Bravo"])
        let r2 = try await titles(progress: .started)
        XCTAssertEqual(r2, ["Alpha"])
        let r3 = try await titles(progress: .notStarted)
        XCTAssertEqual(r3, ["Bravo", "Delta"])
        let r4 = try await titles(progress: .fullyRead)
        XCTAssertEqual(r4, ["Charlie", "Echo"])
    }

    func testFiltersCombine() async throws {
        var filters = LibraryFilters()
        filters.publication = .completed
        let r5 = try await titles(filters: filters)
        XCTAssertEqual(r5, ["Charlie", "Echo"])
        filters.sourceID = "komga:1"
        let r6 = try await titles(filters: filters)
        XCTAssertEqual(r6, ["Echo"])
    }

    func testSorts() async throws {
        let r7 = try await titles(sort: .latestChapter)
        XCTAssertEqual(r7, ["Bravo", "Echo", "Alpha", "Charlie", "Delta"])
        // Unread ties (Charlie, Delta, Echo all 0) fall back to title order.
        let r8 = try await titles(sort: .unread)
        XCTAssertEqual(r8, ["Alpha", "Bravo", "Charlie", "Delta", "Echo"])
        let r9 = try await titles(sort: .recent)
        XCTAssertEqual(r9.prefix(3), ["Alpha", "Echo", "Charlie"])
        let r10 = try await titles(sort: .title, reversed: true)
        XCTAssertEqual(r10, ["Echo", "Delta", "Charlie", "Bravo", "Alpha"])
    }

    func testSavedFiltersSurviveUnknownFields() throws {
        let json = #"{"progress":"started","sourceID":"local","futureField":42,"publication":"bogus"}"#
        let filters = try JSONDecoder().decode(LibraryFilters.self, from: Data(json.utf8))
        XCTAssertEqual(filters.progress, .started)
        XCTAssertEqual(filters.sourceID, "local")
        XCTAssertNil(filters.publication, "an unknown value drops only that field")
    }

    // MARK: - Helpers

    private func titles(
        filters: LibraryFilters = LibraryFilters(),
        progress: LibraryProgressFilter? = nil,
        sort: LibrarySort = .title,
        reversed: Bool = false
    ) async throws -> [String] {
        var filters = filters
        if let progress { filters.progress = progress }
        let all = try await MangaRepository(database: database).library()
        let stats = try await ChapterRepository(database: database).libraryChapterStats()
        let query = LibraryQuery(filters: filters, search: "", sort: sort, reversed: reversed)
        return LibraryViewModel.compute(all, query: query, stats: stats, downloaded: [:]).map(\.title)
    }

    private func seedManga(_ id: String, title: String, source: String, status: String?, lastRead: Date?) async throws {
        try await database.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO source (id, name, enabled, nsfw) VALUES (?, ?, 1, 0)",
                           arguments: [source, source])
            try db.execute(sql: """
                INSERT INTO manga (id, source_id, remote_id, title, status, in_library,
                                   added_to_library_at, last_read_at, last_fetched_at)
                VALUES (?, ?, ?, ?, ?, 1, ?, ?, ?)
            """, arguments: [id, source, id, title, status, Date(), lastRead, Date()])
        }
    }

    private func seedChapters(_ mangaID: String, read: [Bool], newest: TimeInterval) async throws {
        try await database.write { db in
            for (index, isRead) in read.enumerated() {
                try db.execute(sql: """
                    INSERT INTO chapter (id, manga_id, remote_id, number, published_at, read, last_fetched_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: ["\(mangaID)-\(index)", mangaID, "\(index)", Double(index + 1),
                                 Date(timeIntervalSince1970: newest - Double(index)), isRead, Date()])
            }
        }
    }
}
