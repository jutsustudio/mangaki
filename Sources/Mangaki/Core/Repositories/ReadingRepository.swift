import Foundation
import GRDB

/// One row in the reading-history feed — joined from `progress`, `chapter`,
/// and `manga`. Mirrors `LibraryUpdateRow` so the Updates view can render
/// both timelines with the same component.
struct HistoryRow: FetchableRecord, Sendable, Equatable, Identifiable {
    let mangaID: String
    /// `nil` when the chapter row is gone: `progress.chapter_id` is declared
    /// `ON DELETE SET NULL`, so the title keeps its place in the history even
    /// after a catalogue cleanup dropped the chapter.
    let chapterID: String?
    let chapterTitle: String?
    let chapterNumber: Double?
    let pageIndex: Int
    let completed: Bool
    /// Text chapters store scroll progress as a 0…100 percentage in
    /// `pageIndex`, not a page number.
    let isText: Bool
    let updatedAt: Date
    let mangaTitle: String
    let coverURL: String?
    let sourceID: String

    var id: String { "\(mangaID)|\(chapterID ?? "")" }

    var displayChapter: String {
        ChapterLabel.text(title: chapterTitle, number: chapterNumber)
    }

    init(row: Row) {
        self.mangaID       = row["manga_id"]
        self.chapterID     = row["chapter_id"]
        self.chapterTitle  = row["chapter_title"]
        self.chapterNumber = row["chapter_number"]
        self.pageIndex     = row["page_index"]
        self.completed     = (row["completed"] as Int) != 0
        self.isText        = (row["is_text"] as Int) != 0
        self.updatedAt     = row["updated_at"]
        self.mangaTitle    = row["manga_title"]
        self.coverURL      = row["cover_url"]
        self.sourceID      = row["source_id"]
    }
}

/// One row per "the user opened the reader on a chapter and stayed there".
/// Inserted on session end so we never half-write a row with `ended_at` in
/// the future. The Profile screen aggregates these into daily-bar charts,
/// total counts and a reading streak.
struct ReadingSessionRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    static let databaseTableName = "reading_session"

    var id: String
    var mangaID: String
    var chapterID: String
    var sourceID: String?
    var startedAt: Date
    var endedAt: Date
    var completed: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case mangaID = "manga_id"
        case chapterID = "chapter_id"
        case sourceID = "source_id"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case completed
    }
}

/// Aggregated stats shown on the Profile screen.
struct ReadingStats: Sendable {
    let chaptersRead: Int            // unique completed chapters
    let totalSecondsRead: Int        // sum of session durations
    let uniqueTitles: Int            // distinct manga_id with any session
    let currentStreakDays: Int       // consecutive days ending today with ≥1 session
    let dailyChapters: [(date: Date, count: Int)]  // last 30 days, oldest→newest

    static let empty = ReadingStats(
        chaptersRead: 0, totalSecondsRead: 0, uniqueTitles: 0,
        currentStreakDays: 0, dailyChapters: []
    )
}

/// Single owner of everything the app records about reading: the per-manga
/// bookmark (`progress`), the per-chapter read flag (`chapter.read`) and the
/// activity log (`reading_session`).
///
/// The bookmark and the read flag used to be written by unrelated code paths
/// (a debounced progress save and a separate fire-and-forget `markRead`), so a
/// chapter could be finished in the bookmark yet still show as unread, or the
/// other way round. `saveProgress` now writes both in one transaction: a
/// completed bookmark always marks its chapter read.
///
/// Every write posts `didChange` so open screens (title page, Updates) refresh
/// without polling.
actor ReadingRepository {
    /// Posted after any write. `userInfo["mangaID"]` names the affected title.
    static let didChange = Notification.Name("ReadingRepository.didChange")

    private let database: DatabaseManager
    /// Sessions shorter than this are dropped — opening the reader and
    /// immediately backing out is noise, not a "read".
    private static let minSessionSeconds: TimeInterval = 5

    init(database: DatabaseManager) { self.database = database }

    // MARK: - Bookmark

    /// Persist the reader's bookmark. `updatedAt` is the moment the **event**
    /// happened, not the moment the row is written: the position of a chapter
    /// the reader is leaving can land after the new chapter's first save, and
    /// the guard below must not let it roll the bookmark back.
    ///
    /// `completed` also marks the chapter read. That part ignores the guard on
    /// purpose: a late write is stale as a *position*, but "this chapter was
    /// finished" stays true.
    func saveProgress(
        mangaID: String,
        chapterID: String,
        pageIndex: Int,
        completed: Bool,
        isText: Bool = false,
        updatedAt: Date = Date()
    ) async throws {
        try await database.write { db in
            try db.execute(sql: """
                INSERT INTO progress (manga_id, chapter_id, page_index, completed, is_text, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(manga_id) DO UPDATE SET
                    chapter_id = excluded.chapter_id,
                    page_index = excluded.page_index,
                    completed = excluded.completed,
                    is_text = excluded.is_text,
                    updated_at = excluded.updated_at
                WHERE excluded.updated_at >= progress.updated_at
            """, arguments: [mangaID, chapterID, pageIndex, completed, isText, updatedAt])
            // A rejected (stale) write must not drag `last_read_at` backwards
            // either — Library sorts by it.
            if db.changesCount > 0 {
                try db.execute(
                    sql: "UPDATE manga SET last_read_at = ? WHERE id = ?",
                    arguments: [updatedAt, mangaID]
                )
            }
            if completed {
                try db.execute(sql: "UPDATE chapter SET read = 1 WHERE id = ?", arguments: [chapterID])
            }
        }
        notify(mangaID)
    }

    func progress(mangaID: String) async throws -> ProgressRecord? {
        try await database.read { db in
            try ProgressRecord.fetchOne(db, key: ["manga_id": mangaID])
        }
    }

    /// Recent reading activity — one entry per manga (the chapter the user
    /// last had open), ordered by `progress.updated_at` desc. Joined with
    /// chapter and manga so the UI can render cover + title + chapter name
    /// without per-row fetches. The chapter join is `LEFT`: a deleted chapter
    /// must not make the title vanish from History while it still shows as
    /// read in the Library.
    func recentHistory(limit: Int = 200) async throws -> [HistoryRow] {
        try await database.read { db in
            let sql = """
                SELECT
                    p.manga_id      AS manga_id,
                    p.chapter_id    AS chapter_id,
                    c.title         AS chapter_title,
                    c.number        AS chapter_number,
                    p.page_index    AS page_index,
                    p.completed     AS completed,
                    p.is_text       AS is_text,
                    p.updated_at    AS updated_at,
                    m.title         AS manga_title,
                    m.cover_url     AS cover_url,
                    m.source_id     AS source_id
                FROM progress p
                LEFT JOIN chapter c ON c.id = p.chapter_id
                JOIN manga        m ON m.id = p.manga_id
                ORDER BY p.updated_at DESC
                LIMIT ?
            """
            return try HistoryRow.fetchAll(db, sql: sql, arguments: [limit])
        }
    }

    // MARK: - Read flags

    /// Manual toggle from the chapter list. Unmarking also clears the
    /// bookmark's `completed` flag when it points at one of these chapters,
    /// so the title page does not keep treating it as finished.
    func setRead(chapterIDs: [String], read: Bool, mangaID: String) async throws {
        guard !chapterIDs.isEmpty else { return }
        try await database.write { db in
            let placeholders = Array(repeating: "?", count: chapterIDs.count).joined(separator: ",")
            try db.execute(
                sql: "UPDATE chapter SET read = ? WHERE id IN (\(placeholders))",
                arguments: StatementArguments([read] + chapterIDs)
            )
            if !read {
                try db.execute(
                    sql: "UPDATE progress SET completed = 0 WHERE chapter_id IN (\(placeholders))",
                    arguments: StatementArguments(chapterIDs)
                )
            }
        }
        notify(mangaID)
    }

    /// Bulk-mark every chapter of a manga — finishing or re-binging a series.
    func setAllRead(mangaID: String, read: Bool) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE chapter SET read = ? WHERE manga_id = ?",
                arguments: [read, mangaID]
            )
            if !read {
                try db.execute(sql: "UPDATE progress SET completed = 0 WHERE manga_id = ?", arguments: [mangaID])
            }
        }
        notify(mangaID)
    }

    /// Mark every chapter up to and including `chapterNumber` as read. Used by
    /// "mark previous as read" and when resolving progress imported from an
    /// external tracker.
    func markReadUpTo(mangaID: String, chapterNumber: Double) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE chapter SET read = 1 WHERE manga_id = ? AND number <= ?",
                arguments: [mangaID, chapterNumber]
            )
        }
        notify(mangaID)
    }

    // MARK: - Sessions

    /// One row per chapter visit; drives the Profile statistics.
    func logSession(_ session: ReadingSessionRecord) async throws {
        guard session.endedAt.timeIntervalSince(session.startedAt) >= Self.minSessionSeconds else { return }
        try await database.write { db in
            try session.insert(db)
        }
    }

    /// Aggregate everything the Profile screen needs in a single read.
    func stats(daysBack: Int = 30) async throws -> ReadingStats {
        try await database.read { db in
            let now = Date()
            let calendar = Calendar.current
            let startOfToday = calendar.startOfDay(for: now)
            let chartCutoff = calendar.date(byAdding: .day, value: -(daysBack - 1), to: startOfToday) ?? startOfToday

            // Total chapters read = completed sessions, deduped per chapter
            // (one chapter read twice still counts as one "chapters read").
            let chaptersRead = try Int.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT chapter_id) FROM reading_session WHERE completed = 1
                """) ?? 0

            let uniqueTitles = try Int.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT manga_id) FROM reading_session
                """) ?? 0

            // Everything else is summed in Swift. GRDB writes `Date` as TEXT
            // ("yyyy-MM-dd HH:mm:ss.SSS"), and SQLite casts such a string to its
            // leading integer, so `SUM(ended_at - started_at)` was 2026 - 2026
            // for every pair — the profile reported 0 seconds read, always.
            // The table is one row per chapter visit, so a full scan is cheap
            // and it feeds the chart, the total and the streak at once.
            let rows = try Row.fetchAll(db, sql: "SELECT started_at, ended_at FROM reading_session")
            var totalSeconds = 0
            var counts: [Date: Int] = [:]
            var daysWithSession = Set<Date>()
            for row in rows {
                let started: Date = row["started_at"]
                let ended: Date = row["ended_at"]
                totalSeconds += Swift.max(0, Int(ended.timeIntervalSince(started).rounded()))
                let day = calendar.startOfDay(for: started)
                daysWithSession.insert(day)
                if day >= chartCutoff {
                    counts[day, default: 0] += 1
                }
            }

            var daily: [(date: Date, count: Int)] = []
            for offset in 0..<daysBack {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: startOfToday) else { continue }
                daily.append((day, counts[day] ?? 0))
            }
            daily.reverse() // oldest first

            // Streak: consecutive days with at least one session, ending today.
            // If nothing has been read yet today, the streak still counts from
            // yesterday — otherwise it read 0 every midnight until the first
            // chapter. Counted over all sessions, not the chart window, so a
            // 60-day streak doesn't get clipped to 30.
            var cursor = startOfToday
            if !daysWithSession.contains(cursor) {
                cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
            }
            var streak = 0
            while daysWithSession.contains(cursor) {
                streak += 1
                guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
                cursor = previous
            }

            return ReadingStats(
                chaptersRead: chaptersRead,
                totalSecondsRead: totalSeconds,
                uniqueTitles: uniqueTitles,
                currentStreakDays: streak,
                dailyChapters: daily
            )
        }
    }

    private func notify(_ mangaID: String) {
        NotificationCenter.default.post(name: Self.didChange, object: nil, userInfo: ["mangaID": mangaID])
    }
}
