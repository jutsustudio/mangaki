import Foundation
import GRDB

enum Migrator {
    static let shared = build()

    private static func build() -> DatabaseMigrator {
        var m = DatabaseMigrator()

#if DEBUG
        // Opt-in, not automatic. This wipes the whole library — every downloaded
        // chapter, all progress and reading history — the moment a migration is
        // added. A debug build on a device with a real library is not rare
        // enough to make that the default. Set MANGAKI_ERASE_DB=1 when you
        // actually want the reset.
        m.eraseDatabaseOnSchemaChange = ProcessInfo.processInfo.environment["MANGAKI_ERASE_DB"] == "1"
#endif

        m.registerMigration("v001_initial") { db in
            // MARK: - source (source registry)
            //
            // Populated at bootstrap. Only `local` is
            // seeded enabled here — every other source must be opted-in via
            // the Sources screen.
            try db.create(table: "source") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("base_url", .text)
                t.column("enabled", .integer).notNull().defaults(to: 0)
                t.column("icon_url", .text)
                t.column("description", .text)
                t.column("language", .text)
                t.column("nsfw", .integer).notNull().defaults(to: 0)
                t.column("config", .text)
                t.column("last_sync_at", .integer)
            }

            // MARK: - manga
            try db.create(table: "manga") { t in
                t.column("id", .text).primaryKey()              // {sourceID}:{remoteID}
                t.column("source_id", .text).notNull().references("source", onDelete: .cascade)
                t.column("remote_id", .text).notNull()
                t.column("slug", .text)
                t.column("title", .text).notNull()
                t.column("title_alt", .text)
                t.column("title_original", .text)
                t.column("description", .text)
                t.column("cover_url", .text)
                t.column("author", .text)
                t.column("artist", .text)
                t.column("publisher", .text)
                t.column("status", .text)                       // ongoing/finished/...
                t.column("type", .text)                         // manga/manhwa/...
                t.column("age_rating", .text)                   // GENERAL/SENSITIVE/QUESTIONABLE/EXPLICIT
                t.column("rating", .double)                     // user score 0–10
                t.column("year", .integer)
                t.column("nsfw", .integer).notNull().defaults(to: 0)
                t.column("in_library", .integer).notNull().defaults(to: 0)
                t.column("library_status", .text)               // reading/planning/completed/onHold/dropped/rereading
                t.column("imported_progress_chapter", .text)
                t.column("added_to_library_at", .integer)
                t.column("last_read_at", .integer)
                t.column("last_chapter_check_at", .integer)
                t.column("last_fetched_at", .integer).notNull()
                t.uniqueKey(["source_id", "remote_id"])
            }
            try db.create(index: "idx_manga_library", on: "manga", columns: ["in_library", "added_to_library_at"])
            try db.create(index: "idx_manga_last_read", on: "manga", columns: ["in_library", "last_read_at"])
            try db.create(index: "idx_manga_library_status", on: "manga", columns: ["in_library", "library_status"])
            try db.create(index: "idx_manga_source", on: "manga", columns: ["source_id"])
            try db.create(index: "idx_manga_title", on: "manga", columns: ["title"])

            // MARK: - chapter
            try db.create(table: "chapter") { t in
                t.column("id", .text).primaryKey()
                t.column("manga_id", .text).notNull().references("manga", onDelete: .cascade)
                t.column("remote_id", .text).notNull()
                t.column("title", .text)
                t.column("number", .double).notNull()
                t.column("volume", .integer)
                t.column("language", .text)
                t.column("translator", .text)
                t.column("published_at", .integer).notNull()
                t.column("page_count", .integer)
                t.column("read", .integer).notNull().defaults(to: 0)
                t.column("is_paid", .integer).notNull().defaults(to: 0)
                t.column("download_status", .text).notNull().defaults(to: "none")
                t.column("download_local_path", .text)
                t.column("last_fetched_at", .integer).notNull()
                t.uniqueKey(["manga_id", "remote_id"])
            }
            try db.create(index: "idx_chapter_manga", on: "chapter", columns: ["manga_id", "number"])
            try db.create(index: "idx_chapter_unread", on: "chapter", columns: ["manga_id", "read"])
            try db.create(index: "idx_chapter_published", on: "chapter", columns: ["published_at"])

            // MARK: - page (reader cache)
            try db.create(table: "page") { t in
                t.column("id", .text).primaryKey()
                t.column("chapter_id", .text).notNull().references("chapter", onDelete: .cascade)
                t.column("page_index", .integer).notNull()
                t.column("remote_url", .text)
                t.column("local_path", .text)
                t.column("width", .integer)
                t.column("height", .integer)
                t.uniqueKey(["chapter_id", "page_index"])
            }

            // MARK: - progress
            try db.create(table: "progress") { t in
                t.column("manga_id", .text).primaryKey().references("manga", onDelete: .cascade)
                t.column("chapter_id", .text).references("chapter", onDelete: .setNull)
                t.column("page_index", .integer).notNull().defaults(to: 0)
                t.column("completed", .integer).notNull().defaults(to: 0)
                t.column("updated_at", .integer).notNull()
            }

            // MARK: - download_item
            try db.create(table: "download_item") { t in
                t.column("id", .text).primaryKey()
                t.column("chapter_id", .text).notNull().references("chapter", onDelete: .cascade)
                t.column("manga_id", .text).notNull().references("manga", onDelete: .cascade)
                t.column("status", .text).notNull()
                t.column("priority", .integer).notNull().defaults(to: 0)
                t.column("total_pages", .integer)
                t.column("completed_pages", .integer).notNull().defaults(to: 0)
                t.column("error_message", .text)
                t.column("queued_at", .integer).notNull()
                t.column("started_at", .integer)
                t.column("completed_at", .integer)
            }
            try db.create(index: "idx_download_status", on: "download_item", columns: ["status", "priority", "queued_at"])

            // MARK: - settings (key/value)
            try db.create(table: "settings") { t in
                t.column("key", .text).primaryKey()
                t.column("value", .text).notNull()
                t.column("updated_at", .integer).notNull()
            }

            // Seed only Local — every other source arrives via the remote
            // manifest fetch on first launch and starts disabled.
            try db.execute(sql: """
                INSERT INTO source (id, name, base_url, enabled, language) VALUES
                ('local', 'Local files', '', 1, 'any')
            """)
        }

        // MARK: - v002_genres
        // Persist per-manga genre / tag list so it can be shown on the detail
        // screen. JSON-encoded `[String]` (newline-free, comma-safe). All
        // sources already supply the data via `MangaDetails.genres` — we
        // were just dropping it on the floor.
        m.registerMigration("v002_genres") { db in
            try db.execute(sql: "ALTER TABLE manga ADD COLUMN genres TEXT")
        }

        // MARK: - v003_source_order
        // User-controlled ordering of sources. Drives the order they appear
        // in Sources, Browse search sections, and any source-picker UI.
        // Existing rows get a stable default (alphabetical-by-name index)
        // so the migration is non-disruptive.
        m.registerMigration("v003_source_order") { db in
            try db.execute(sql: "ALTER TABLE source ADD COLUMN display_order INTEGER NOT NULL DEFAULT 0")
            // Seed display_order = current alphabetical position so the
            // first launch on an upgraded DB doesn't randomise the list.
            let rows = try Row.fetchAll(db, sql: "SELECT id FROM source ORDER BY name")
            for (idx, row) in rows.enumerated() {
                let id: String = row["id"]
                try db.execute(
                    sql: "UPDATE source SET display_order = ? WHERE id = ?",
                    arguments: [idx, id]
                )
            }
        }

        // MARK: - v004_reading_session
        // Per-chapter reading event log. One row per "the user entered the
        // reader and stayed there for at least a moment". Drives the
        // Profile / Statistics screen — daily chapter counts, total time,
        // streak. Keeps `progress` (current bookmark) separate from
        // `reading_session` (historical activity) so neither pollutes
        // the other.
        m.registerMigration("v004_reading_session") { db in
            try db.create(table: "reading_session") { t in
                t.column("id", .text).primaryKey()
                t.column("manga_id", .text).notNull()
                t.column("chapter_id", .text).notNull()
                t.column("source_id", .text)
                t.column("started_at", .integer).notNull()
                t.column("ended_at", .integer).notNull()
                t.column("completed", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "idx_reading_session_started", on: "reading_session", columns: ["started_at"])
            try db.create(index: "idx_reading_session_manga", on: "reading_session", columns: ["manga_id"])
        }

        // MARK: - v005_download_indexes
        // `chapter.download_status` had no index while being the predicate of
        // the per-render library badge query (`ChapterRepository.downloadedCountsByManga`,
        // `WHERE download_status = ? GROUP BY manga_id`) — a full chapter scan on
        // every library screen. The FK columns behind delete cascades were
        // likewise unindexed, so removing one manga scanned all downloads and
        // all progress rows.
        m.registerMigration("v005_download_indexes") { db in
            try db.create(
                index: "idx_chapter_download_status", on: "chapter",
                columns: ["download_status", "manga_id"], ifNotExists: true
            )
            try db.create(
                index: "idx_download_item_chapter", on: "download_item",
                columns: ["chapter_id"], ifNotExists: true
            )
            try db.create(
                index: "idx_download_item_manga", on: "download_item",
                columns: ["manga_id"], ifNotExists: true
            )
            try db.create(
                index: "idx_progress_chapter", on: "progress",
                columns: ["chapter_id"], ifNotExists: true
            )
            try db.create(
                index: "idx_progress_updated", on: "progress",
                columns: ["updated_at"], ifNotExists: true
            )
        }

        // MARK: - v006_download_dedupe_and_rating_attempts
        //
        // `download_item` used to allow several rows per chapter: `enqueue`
        // deduped, but a direct INSERT (or an older build) could add a second
        // row, after which cancelling one deleted the other's files and
        // `removeItems` reset a chapter that a live row still referenced.
        // Collapse the duplicates, then make the schema enforce what `enqueue`
        // was doing by hand.
        //
        // `manga.rating_attempted_at` lets `backfillRatings` remember failed
        // attempts across launches instead of re-querying the same first
        // titles after every restart.
        m.registerMigration("v006_download_dedupe_and_rating_attempts") { db in
            // Keep one row per chapter: an active one first (it is the row the
            // queue is working on), then a completed one (its files are on
            // disk), then the most recently touched of the rest.
            try db.execute(sql: """
                DELETE FROM download_item
                WHERE id NOT IN (
                    SELECT id FROM (
                        SELECT id,
                               ROW_NUMBER() OVER (
                                   PARTITION BY chapter_id
                                   ORDER BY
                                       CASE status
                                           WHEN 'downloading' THEN 0
                                           WHEN 'queued' THEN 1
                                           WHEN 'completed' THEN 2
                                           WHEN 'paused' THEN 3
                                           WHEN 'failed' THEN 4
                                           ELSE 5
                                       END,
                                       COALESCE(completed_at, started_at, queued_at) DESC,
                                       queued_at DESC,
                                       id
                               ) AS keep_rank
                        FROM download_item
                    )
                    WHERE keep_rank = 1
                )
            """)

            // The surviving row is now authoritative; a chapter left pointing
            // at the status of a row we just deleted would show a stale badge.
            try db.execute(sql: """
                UPDATE chapter
                SET download_status = COALESCE(
                    (SELECT d.status FROM download_item d
                     WHERE d.chapter_id = chapter.id LIMIT 1),
                    download_status
                )
                WHERE EXISTS (
                    SELECT 1 FROM download_item d WHERE d.chapter_id = chapter.id
                )
            """)

            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_download_item_chapter_unique
                ON download_item(chapter_id)
            """)

            try db.execute(sql: "ALTER TABLE manga ADD COLUMN rating_attempted_at INTEGER")
        }

        m.registerMigration("v007_progress_is_text") { db in
            try db.execute(sql: "ALTER TABLE progress ADD COLUMN is_text INTEGER NOT NULL DEFAULT 0")
        }

        return m
    }
}
