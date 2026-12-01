import Foundation
import GRDB

actor MangaRepository {
    private let database: DatabaseManager

    init(database: DatabaseManager) {
        self.database = database
    }

    func upsert(_ summary: MangaSummary) async throws {
        try await database.write { db in
            try Self.upsert([summary], in: db, now: Date())
        }
    }

    /// One transaction: global search delivers 100+ rows, and per-row writes stall the UI.
    func upsertMany(_ summaries: [MangaSummary]) async throws {
        guard !summaries.isEmpty else { return }
        try await database.write { db in
            try Self.upsert(summaries, in: db, now: Date())
        }
    }

    /// Summary and details go in one transaction so a failure cannot leave them out of sync.
    func upsertDetails(_ details: MangaDetails) async throws {
        // An empty id would create a row under the `""` primary key that later lookups trip over.
        guard !details.summary.id.isEmpty else { return }
        // Sources don't reliably distinguish genres from tags; merge and de-dupe, keeping order.
        var seen = Set<String>()
        let combined = (details.genres + details.tags).filter { seen.insert($0).inserted }
        let genresJSON = MangaRecord.encode(genres: combined)

        try await database.write { db in
            let now = Date()
            let summary = details.summary
            let existing = try MangaRecord.fetchOne(db, key: summary.id)
            var record = existing?.applying(summary, now: now)
                ?? MangaRecord.make(from: summary, inLibrary: false, now: now)

            // Absent detail fields keep the stored value; genres are written unconditionally
            // because an empty list is a real value.
            record.titleAlt = details.titleAlt ?? record.titleAlt
            record.titleOriginal = details.titleOriginal ?? record.titleOriginal
            record.description = details.description ?? record.description
            record.author = details.author ?? record.author
            record.artist = details.artist ?? record.artist
            record.publisher = details.publisher ?? record.publisher
            record.year = details.year ?? record.year
            record.genres = genresJSON

            if existing == nil {
                try Self.ensureSourceRow(db, sourceID: record.sourceID)
                try record.insert(db)
            } else {
                try record.update(db)
            }
        }
    }

    func setInLibrary(_ mangaID: String, inLibrary: Bool) async throws {
        try await database.write { db in
            if inLibrary {
                try db.execute(
                    sql: """
                        UPDATE manga
                        SET in_library = 1, added_to_library_at = COALESCE(added_to_library_at, ?)
                        WHERE id = ?
                    """,
                    arguments: [Date(), mangaID]
                )
            } else {
                // `library_status` and the per-manga reader overrides belong to "my copy of
                // this title", so they are cleared too; a re-added title starts fresh.
                try db.execute(
                    sql: """
                        UPDATE manga
                        SET in_library = 0, added_to_library_at = NULL, library_status = NULL
                        WHERE id = ?
                    """,
                    arguments: [mangaID]
                )
                let keys = SettingsKey.allKeys(mangaID: mangaID)
                let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ",")
                try db.execute(
                    sql: "DELETE FROM settings WHERE key IN (\(placeholders))",
                    arguments: StatementArguments(keys)
                )
            }
        }
    }

    /// Returns the remote ids of the titles that remain. For Local imports, whose rows
    /// are worthless once their files are pruned.
    func pruneOutsideLibrary(sourceID: String) async throws -> Set<String> {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM manga WHERE source_id = ? AND in_library = 0",
                arguments: [sourceID]
            )
            return Set(try String.fetchAll(
                db,
                sql: "SELECT remote_id FROM manga WHERE source_id = ?",
                arguments: [sourceID]
            ))
        }
    }

    func library() async throws -> [MangaRecord] {
        try await database.read { db in
            try MangaRecord
                .filter(Column("in_library") == true)
                .order(Column("last_read_at").desc, Column("added_to_library_at").desc)
                .fetchAll(db)
        }
    }

    func fetch(id: String) async throws -> MangaRecord? {
        try await database.read { db in
            try MangaRecord.fetchOne(db, key: id)
        }
    }

    func fetchMany(ids: [String]) async throws -> [String: MangaRecord] {
        guard !ids.isEmpty else { return [:] }
        let records = try await database.read { db in
            try MangaRecord.filter(keys: ids).fetchAll(db)
        }
        return Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
    }

    /// `library_status` is only filled when NULL, never overwriting a local choice.
    /// The imported progress chapter is always refreshed: the import is the source of
    /// truth for the latest read marker. Returns the number imported.
    @discardableResult
    func importToLibrary(_ summaries: [MangaSummary]) async throws -> Int {
        guard !summaries.isEmpty else { return 0 }
        return try await database.write { db in
            let now = Date()
            let existing = try MangaRecord.fetchAll(db, keys: summaries.map(\.id))
            var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            for summary in summaries {
                if let current = byID[summary.id] {
                    var record = current.applying(summary, now: now)
                    record.inLibrary = true
                    if record.libraryStatus == nil, let s = summary.libraryStatus?.rawValue {
                        record.libraryStatus = s
                    }
                    if let chapter = summary.importedProgressChapter {
                        record.importedProgressChapter = chapter
                    }
                    if record.addedToLibraryAt == nil { record.addedToLibraryAt = now }
                    byID[summary.id] = record
                    try record.update(db)
                } else {
                    let record = MangaRecord.make(from: summary, inLibrary: true, now: now)
                    try Self.ensureSourceRow(db, sourceID: record.sourceID)
                    try record.insert(db)
                    byID[summary.id] = record
                }
            }
            return summaries.count
        }
    }

    /// Lets the updates service skip titles polled within the cooldown window.
    /// One transaction: 200 separate writes serialize through GRDB's writer lock.
    func markChapterCheckCompletedMany(_ mangaIDs: [String], at date: Date) async throws {
        guard !mangaIDs.isEmpty else { return }
        try await database.write { db in
            let placeholders = Array(repeating: "?", count: mangaIDs.count).joined(separator: ",")
            try db.execute(
                sql: "UPDATE manga SET last_chapter_check_at = ? WHERE id IN (\(placeholders))",
                arguments: StatementArguments([date] + mangaIDs)
            )
        }
    }

    func setRatings(_ ratings: [(id: String, rating: Double)]) async throws {
        guard !ratings.isEmpty else { return }
        try await database.write { db in
            for entry in ratings {
                try db.execute(
                    sql: "UPDATE manga SET rating = ? WHERE id = ?",
                    arguments: [entry.rating, entry.id]
                )
            }
        }
    }

    /// Library titles still missing a rating, in the order the backfill should
    /// try them: never-attempted first, then the attempts that waited longest.
    /// `rating_attempted_at` is persisted so a title whose source had no score does not
    /// return to the front of the queue after every relaunch.
    func unratedForBackfill(limit: Int) async throws -> [MangaRecord] {
        guard limit > 0 else { return [] }
        return try await database.read { db in
            try MangaRecord.fetchAll(db, sql: """
                SELECT * FROM manga
                WHERE in_library = 1 AND rating IS NULL AND slug IS NOT NULL
                ORDER BY rating_attempted_at NULLS FIRST
                LIMIT ?
            """, arguments: [limit])
        }
    }

    /// Written after every attempt, successful or not, so failures are retried on a
    /// later pass instead of hammering the same first N titles.
    func markRatingsAttempted(_ mangaIDs: [String], at date: Date = Date()) async throws {
        guard !mangaIDs.isEmpty else { return }
        try await database.write { db in
            let placeholders = Array(repeating: "?", count: mangaIDs.count).joined(separator: ",")
            try db.execute(
                sql: "UPDATE manga SET rating_attempted_at = ? WHERE id IN (\(placeholders))",
                arguments: StatementArguments([date] + mangaIDs)
            )
        }
    }

    func clearImportedProgressChapter(_ mangaID: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE manga SET imported_progress_chapter = NULL WHERE id = ?",
                arguments: [mangaID]
            )
        }
    }

    /// Any non-nil status also sets `in_library = 1` and stamps `added_to_library_at`:
    /// picking a status from Browse implicitly adds the title. `nil` clears the status
    /// but keeps the title in the library.
    func setLibraryStatus(_ mangaID: String, status: LibraryStatus?) async throws {
        try await database.write { db in
            if let status {
                let now = Date()
                try db.execute(
                    sql: """
                        UPDATE manga
                        SET library_status = ?,
                            in_library = 1,
                            added_to_library_at = COALESCE(added_to_library_at, ?)
                        WHERE id = ?
                    """,
                    arguments: [status.rawValue, now, mangaID]
                )
            } else {
                try db.execute(
                    sql: "UPDATE manga SET library_status = NULL WHERE id = ?",
                    arguments: [mangaID]
                )
            }
        }
    }

    // MARK: - Batch helpers

    /// Prefetches existing rows once instead of one `fetchOne` per summary.
    private static func upsert(_ summaries: [MangaSummary], in db: Database, now: Date) throws {
        let existing = try MangaRecord.fetchAll(db, keys: summaries.map(\.id))
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for summary in summaries {
            if let current = byID[summary.id] {
                let record = current.applying(summary, now: now)
                byID[summary.id] = record
                try record.update(db)
            } else {
                let record = MangaRecord.make(from: summary, inLibrary: false, now: now)
                byID[summary.id] = record
                try ensureSourceRow(db, sourceID: record.sourceID)
                try record.insert(db)
            }
        }
    }

    /// `manga.source_id` has a foreign key onto `source`, but runtime sources (personal
    /// servers) may have no row yet. A placeholder beats losing the insert to an FK
    /// violation; the bootstrap/Sources seed refines it later.
    private static func ensureSourceRow(_ db: Database, sourceID: String) throws {
        try db.execute(
            sql: "INSERT OR IGNORE INTO source (id, name, enabled) VALUES (?, ?, 0)",
            arguments: [sourceID, sourceID]
        )
    }
}
