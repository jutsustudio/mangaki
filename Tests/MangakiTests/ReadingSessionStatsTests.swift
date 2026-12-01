import XCTest
import GRDB
@testable import Mangaki

/// The Profile screen's numbers are computed by `ReadingRepository.stats`
/// from the `reading_session` event log. Two defects lived here: total time read
/// was always 0 (the sum was pushed into SQLite, which cast the TEXT-encoded
/// dates to their leading integer, so every pair read `2026 - 2026`), and the
/// streak was clipped to the 30-day chart window.
///
/// The tests seed a throwaway database the same way `DownloadOfflineTests` does
/// and assert on real elapsed seconds, deduplication, the streak and the chart.
final class ReadingSessionStatsTests: XCTestCase {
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

    // MARK: - Totals

    func testStatsSumRealSecondsAndDeduplicateChapters() async throws {
        let repo = ReadingRepository(database: database)
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date())

        // Two visits to the same chapter today (one chapter, two sessions), a
        // chapter yesterday, an unfinished chapter two days ago, and one
        // session four days ago — gap on day -3.
        let seeds: [SessionSeed] = [
            SessionSeed(id: "s1", mangaID: "example:m1", chapterID: "example:c1",
                        startedAt: day(0, hour: 10, from: startOfToday), seconds: 90, completed: true),
            SessionSeed(id: "s2", mangaID: "example:m1", chapterID: "example:c1",
                        startedAt: day(0, hour: 11, from: startOfToday), seconds: 120, completed: true),
            SessionSeed(id: "s3", mangaID: "example:m2", chapterID: "example:c2",
                        startedAt: day(-1, hour: 9, from: startOfToday), seconds: 30, completed: true),
            SessionSeed(id: "s4", mangaID: "example:m1", chapterID: "example:c3",
                        startedAt: day(-2, hour: 9, from: startOfToday), seconds: 60, completed: false),
            SessionSeed(id: "s5", mangaID: "example:m3", chapterID: "example:c4",
                        startedAt: day(-4, hour: 9, from: startOfToday), seconds: 15, completed: true),
        ]
        try await insert(seeds)

        let stats = try await repo.stats()

        XCTAssertEqual(stats.totalSecondsRead, 315,
                       "total time is the sum of real session durations, not 0")
        XCTAssertEqual(stats.chaptersRead, 3,
                       "only completed sessions count, deduplicated per chapter (c1 visited twice)")
        XCTAssertEqual(stats.uniqueTitles, 3)

        XCTAssertEqual(stats.dailyChapters.count, 30)
        assertSameDay(stats.dailyChapters[29].date, startOfToday)
        XCTAssertEqual(stats.dailyChapters[29].count, 2, "two sessions today")
        XCTAssertEqual(stats.dailyChapters[28].count, 1)
        XCTAssertEqual(stats.dailyChapters[27].count, 1)
        XCTAssertEqual(stats.dailyChapters[26].count, 0, "no session on day -3")
        XCTAssertEqual(stats.dailyChapters[25].count, 1)
    }

    // MARK: - Streak

    func testStreakCountsConsecutiveDaysEndingToday() async throws {
        let repo = ReadingRepository(database: database)
        let startOfToday = Calendar.current.startOfDay(for: Date())

        let seeds: [SessionSeed] = [
            SessionSeed(id: "t1", mangaID: "example:m1", chapterID: "example:c1",
                        startedAt: day(0, hour: 9, from: startOfToday), seconds: 20, completed: true),
            SessionSeed(id: "t2", mangaID: "example:m1", chapterID: "example:c2",
                        startedAt: day(-1, hour: 9, from: startOfToday), seconds: 20, completed: true),
            SessionSeed(id: "t3", mangaID: "example:m1", chapterID: "example:c3",
                        startedAt: day(-2, hour: 9, from: startOfToday), seconds: 20, completed: true),
            // Breaks the streak: nothing on day -3, a session on day -4.
            SessionSeed(id: "t4", mangaID: "example:m1", chapterID: "example:c4",
                        startedAt: day(-4, hour: 9, from: startOfToday), seconds: 20, completed: true),
        ]
        try await insert(seeds)

        let stats = try await repo.stats()
        XCTAssertEqual(stats.currentStreakDays, 3,
                       "streak must stop at the first empty day, not skip over it")
    }

    func testStreakFallsBackToYesterdayWhenTodayIsEmpty() async throws {
        let repo = ReadingRepository(database: database)
        let startOfToday = Calendar.current.startOfDay(for: Date())

        try await insert([
            SessionSeed(id: "y1", mangaID: "example:m1", chapterID: "example:c1",
                        startedAt: day(-1, hour: 9, from: startOfToday), seconds: 20, completed: true),
            SessionSeed(id: "y2", mangaID: "example:m1", chapterID: "example:c2",
                        startedAt: day(-2, hour: 9, from: startOfToday), seconds: 20, completed: true),
        ])

        let stats = try await repo.stats()
        XCTAssertEqual(stats.currentStreakDays, 2,
                       "a streak must survive midnight until the day is over")
    }

    // MARK: - Chart window

    func testChartWindowDoesNotClipTotalsOrStreak() async throws {
        let repo = ReadingRepository(database: database)
        let startOfToday = Calendar.current.startOfDay(for: Date())

        // Five consecutive days of reading; the chart is asked for three.
        let seeds: [SessionSeed] = (0..<5).map { offset in
            SessionSeed(id: "w\(offset)", mangaID: "example:m1", chapterID: "example:c\(offset)",
                        startedAt: day(-offset, hour: 9, from: startOfToday), seconds: 10, completed: true)
        }
        try await insert(seeds)

        let stats = try await repo.stats(daysBack: 3)

        XCTAssertEqual(stats.dailyChapters.count, 3, "the chart honours daysBack")
        XCTAssertEqual(stats.totalSecondsRead, 50,
                       "a narrow chart window must not change the lifetime total")
        XCTAssertEqual(stats.currentStreakDays, 5,
                       "a streak is counted over all sessions, not clipped to the chart window")
    }

    // MARK: - log()

    func testLogDropsSessionsShorterThanFiveSeconds() async throws {
        let repo = ReadingRepository(database: database)
        let start = Date().addingTimeInterval(-120)

        // Opening the reader and backing out immediately is noise, not reading.
        try await repo.logSession(ReadingSessionRecord(
            id: "short", mangaID: "example:m1", chapterID: "example:c1", sourceID: "example",
            startedAt: start, endedAt: start.addingTimeInterval(2), completed: true
        ))
        try await repo.logSession(ReadingSessionRecord(
            id: "long", mangaID: "example:m1", chapterID: "example:c2", sourceID: "example",
            startedAt: start, endedAt: start.addingTimeInterval(30), completed: true
        ))

        let stats = try await repo.stats()
        XCTAssertEqual(stats.totalSecondsRead, 30)
        XCTAssertEqual(stats.chaptersRead, 1)
    }

    // MARK: - Helpers

    /// One row of the fixture. `Sendable` so the seeding closure does not have
    /// to capture the test case.
    private struct SessionSeed: Sendable {
        let id: String
        let mangaID: String
        let chapterID: String
        let startedAt: Date
        let seconds: TimeInterval
        let completed: Bool
    }

    /// `reading_session` has no foreign keys, so the rows can be written
    /// directly without inventing a manga tree first.
    private func insert(_ seeds: [SessionSeed]) async throws {
        try await database.write { db in
            for seed in seeds {
                try db.execute(sql: """
                    INSERT INTO reading_session
                        (id, manga_id, chapter_id, source_id, started_at, ended_at, completed)
                    VALUES (?, ?, ?, 'example', ?, ?, ?)
                    """, arguments: [
                        seed.id,
                        seed.mangaID,
                        seed.chapterID,
                        seed.startedAt,
                        seed.startedAt.addingTimeInterval(seed.seconds),
                        seed.completed,
                    ])
            }
        }
    }

    private func day(_ offset: Int, hour: Int, from startOfToday: Date) -> Date {
        let calendar = Calendar.current
        let dayStart = calendar.date(byAdding: .day, value: offset, to: startOfToday) ?? startOfToday
        return calendar.date(byAdding: .hour, value: hour, to: dayStart) ?? dayStart
    }

    private func assertSameDay(_ lhs: Date, _ rhs: Date, line: UInt = #line) {
        XCTAssertEqual(lhs.timeIntervalSince1970, rhs.timeIntervalSince1970,
                       accuracy: 1, "expected the same calendar day", line: line)
    }
}
