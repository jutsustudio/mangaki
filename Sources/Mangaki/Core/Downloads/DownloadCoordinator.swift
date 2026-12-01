import CryptoKit
import Foundation
import GRDB
import Network
import os.log
import UIKit

/// Manages the chapter download queue: enqueue / cancel / pause / delete, the
/// on-disk page store, and reconciliation between that store and the DB.
///
/// Processing is serial — one chapter at a time. Sources share a global
/// `RateLimiter`, so running chapters in parallel only holds more page lists
/// in memory without adding throughput.
actor DownloadCoordinator {
    // MARK: - Tuning

    /// Write a progress row to the DB at most every Nth page…
    fileprivate static let progressWritePageInterval = 5
    /// …or every M seconds, whichever fires first. The final page always
    /// writes regardless so the chapter never appears stuck at 99 %.
    fileprivate static let progressWriteMinInterval: TimeInterval = 1.0
    /// Anything smaller than this is not a page. Real chapter images are tens
    /// of kilobytes; a few hundred bytes means a truncated body or an error
    /// page that came back with a 200.
    fileprivate static let minImageBytes = 1024
    /// Re-check the volume's free space every N pages of a chapter.
    fileprivate static let freeSpaceCheckPageInterval = 10
    /// Don't start new chapters below this much free space. iOS fails the
    /// write with `ENOSPC` otherwise, which reaches the user as an opaque
    /// "the file couldn't be saved" halfway through a chapter.
    fileprivate static let minFreeBytes: Int64 = 200 * 1024 * 1024
    /// Fallback when `AppSettings.downloadsCapBytes` was never written.
    fileprivate static let defaultCapBytes: Int64 = 5 * 1024 * 1024 * 1024
    /// Characters a download directory component may contain verbatim.
    private static var safePathCharacters: CharacterSet {
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    }

    private static let log = Logger.mangaki("downloads")

    private let database: DatabaseManager
    private let sourceRegistry: SourceRegistry
    private let fileManager = FileManager.default
    private let backgroundActivity = BackgroundTaskHandle()

    private var isRunning = false
    /// Set when work arrives while the loop is winding down. The loop consumes
    /// it before clearing `isRunning`, so an `enqueue` that lands between
    /// `nextItem() == nil` and the loop's exit is not lost until relaunch.
    private var wakePending = false
    /// Set by `stopForBackgroundExpiration()`. The current chapter stops at the
    /// next page boundary and the loop exits instead of starting another one —
    /// iOS is about to suspend the process.
    private var stopForExpiration = false

    /// The loop is serial, so at most one item is in flight. Cancelling or
    /// pausing that item is a flag flip; every other item is handled in the DB.
    private var activeItemID: String?
    private var cancelActive = false
    private var pauseActive = false

    /// The one-off file ↔ DB cross-check runs on the first queue pass of each
    /// process, not on every `resume()` (it walks the whole download store).
    private var didReconcileStorage = false

    /// Set when a chapter had to be put back because the volume is nearly
    /// full. The queue parks instead of failing every remaining chapter with
    /// the same error; the next explicit `resume()` retries.
    private var storageBlocked = false

    private var pathMonitor: NWPathMonitor?
    private var networkAvailable = true
    private var networkMetered = false

    init(database: DatabaseManager, sourceRegistry: SourceRegistry) {
        self.database = database
        self.sourceRegistry = sourceRegistry
    }

    // MARK: - Public API

    func resume() {
        startNetworkMonitoringIfNeeded()
        storageBlocked = false
        stopForExpiration = false
        guard !isRunning else {
            // The loop is between its last `nextItem()` and its exit; make it
            // come back around instead of leaving the new row queued forever.
            wakePending = true
            return
        }
        isRunning = true
        Task { [weak self] in
            guard let self else { return }
            await self.runQueue()
        }
    }

    /// Return items left in `downloading` by a kill or crash to the queue.
    ///
    /// `nextItem()` only ever selects `queued`, and the status is flipped to
    /// `downloading` before the first byte is fetched. Without this, a process
    /// death mid-chapter strands the row forever: the queue never sees it
    /// again and the loop exits with the chapter unfinished. Already-written
    /// pages are kept — `download` skips pages that are on disk and valid.
    /// Internal rather than private so the regression test can drive it
    /// directly — the failure it guards against only appears across a process
    /// restart, which a test cannot stage any other way.
    func requeueInterrupted() async {
        do {
            try await database.write { db in
                try db.execute(
                    sql: "UPDATE download_item SET status = ?, started_at = NULL WHERE status = ?",
                    arguments: [DownloadStatus.queued.rawValue, DownloadStatus.downloading.rawValue]
                )
            }
        } catch {
            Self.log.error("requeueInterrupted failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Queue a chapter. Idempotent per chapter: an existing queued / running /
    /// completed item is reused instead of inserting a second row for the same
    /// chapter (two rows share one directory, so cancelling one deleted the
    /// other's files and `removeItems` reset the chapter while a live item
    /// still referenced it).
    func enqueue(chapter: ChapterRecord) async throws {
        try await database.write { db in
            if let existing = try DownloadItemRecord
                .filter(Column("chapter_id") == chapter.id)
                .order(Column("queued_at"))
                .fetchOne(db)
            {
                let status = DownloadStatus(rawValue: existing.status) ?? .none
                switch status {
                case .queued, .downloading:
                    return
                case .completed:
                    // Trust the row only while the files are still there: iOS
                    // can purge the cache, after which "completed" would turn
                    // the tap into a no-op.
                    if let dir = try? Self.chapterPath(
                        mangaID: existing.mangaID, chapterID: existing.chapterID
                    ), Self.directoryExists(at: dir.path) {
                        return
                    }
                default:
                    break
                }
                try db.execute(
                    sql: """
                        UPDATE download_item
                        SET status = ?, error_message = NULL,
                            started_at = NULL, completed_at = NULL
                        WHERE id = ?
                    """,
                    arguments: [DownloadStatus.queued.rawValue, existing.id]
                )
            } else {
                let item = DownloadItemRecord(
                    id: UUID().uuidString,
                    chapterID: chapter.id, mangaID: chapter.mangaID,
                    status: DownloadStatus.queued.rawValue, priority: 0,
                    totalPages: chapter.pageCount, completedPages: 0,
                    errorMessage: nil,
                    queuedAt: Date(), startedAt: nil, completedAt: nil
                )
                try item.insert(db)
            }
            try db.execute(
                sql: "UPDATE chapter SET download_status = ? WHERE id = ?",
                arguments: [DownloadStatus.queued.rawValue, chapter.id]
            )
        }
        resume()
    }

    /// Cancel a queued or in-progress download. Deletes partial files + DB row.
    func cancel(itemID: String) async throws {
        if activeItemID == itemID { cancelActive = true }
        guard let item = try await fetchItem(id: itemID) else {
            // Already gone — the in-flight worker still needs to hear about it,
            // which the flag above did.
            return
        }
        try await removeItems([item])
    }

    /// Pause a queued or running download. A running chapter stops at the next
    /// page boundary and keeps the pages it already wrote for the resume.
    func pause(itemID: String) async throws {
        if activeItemID == itemID { pauseActive = true }
        try await database.write { db in
            try db.execute(
                sql: "UPDATE download_item SET status = ? WHERE id = ? AND status IN (?, ?)",
                arguments: [
                    DownloadStatus.paused.rawValue, itemID,
                    DownloadStatus.queued.rawValue, DownloadStatus.downloading.rawValue,
                ]
            )
        }
    }

    /// Resume a paused download — moves back to queued.
    func resumeItem(itemID: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE download_item SET status = ?, error_message = NULL WHERE id = ? AND status = ?",
                arguments: [DownloadStatus.queued.rawValue, itemID, DownloadStatus.paused.rawValue]
            )
        }
        resume()
    }

    /// Delete a completed download — removes files and clears chapter status.
    func deleteCompleted(itemID: String) async throws {
        let item = try await fetchItem(id: itemID)
        guard let item else { return }
        try await removeItems([item])
    }

    /// Bulk-delete N completed downloads for one manga. One DB transaction for
    /// all rows instead of 200 sequential ones — used by the per-manga
    /// drill-in's "Delete all from this title" action.
    func deleteCompletedMany(itemIDs: [String]) async throws {
        try await removeItems(withIDs: itemIDs)
    }

    /// Bulk-cancel in-flight (queued/downloading/paused) items for one manga.
    func cancelMany(itemIDs: [String]) async throws {
        try await removeItems(withIDs: itemIDs)
    }

    /// Every download of one source, files included — run before a personal
    /// server is removed. Its manga rows go with the source (cascade), and
    /// without this the chapter files would stay on disk with nothing able
    /// to open them.
    func removeAll(sourceID: String) async throws {
        let items: [DownloadItemRecord] = try await database.read { db in
            try DownloadItemRecord.fetchAll(db, sql: """
                SELECT download_item.* FROM download_item
                JOIN manga ON manga.id = download_item.manga_id
                WHERE manga.source_id = ?
            """, arguments: [sourceID])
        }
        try await removeItems(items)
    }

    /// Bulk: remove all items with the given status, files included.
    func clearAll(status: DownloadStatus) async throws {
        let items: [DownloadItemRecord] = try await database.read { db in
            try DownloadItemRecord
                .filter(Column("status") == status.rawValue)
                .fetchAll(db)
        }
        try await removeItems(items)
    }

    /// Retry all failed downloads — set them back to queued.
    func retryAllFailed() async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE download_item SET status = ?, error_message = NULL WHERE status = ?",
                arguments: [DownloadStatus.queued.rawValue, DownloadStatus.failed.rawValue]
            )
            try db.execute(sql: """
                UPDATE chapter
                SET download_status = ?
                WHERE id IN (SELECT chapter_id FROM download_item WHERE status = ?)
            """, arguments: [DownloadStatus.queued.rawValue, DownloadStatus.queued.rawValue])
        }
        resume()
    }

    /// Retry a single failed download — set it back to queued. Chapter status
    /// follows only when the item actually changed (retrying a completed or
    /// paused row used to leave its chapter stuck at "queued" with an empty
    /// queue behind it).
    func retry(itemID: String) async throws {
        let changed = try await database.write { db -> Bool in
            try db.execute(
                sql: "UPDATE download_item SET status = ?, error_message = NULL WHERE id = ? AND status = ?",
                arguments: [DownloadStatus.queued.rawValue, itemID, DownloadStatus.failed.rawValue]
            )
            guard db.changesCount > 0 else { return false }
            try db.execute(sql: """
                UPDATE chapter SET download_status = ?
                WHERE id IN (SELECT chapter_id FROM download_item WHERE id = ?)
            """, arguments: [DownloadStatus.queued.rawValue, itemID])
            return true
        }
        guard changed else { return }
        resume()
    }

    /// The id of the item for a chapter in a given status, if one exists.
    ///
    /// One `SELECT ... LIMIT 1` instead of materialising every row and
    /// filtering in Swift — the chapter detail screen asks this on each tap.
    /// After `v006` there is at most one row per chapter anyway.
    func itemID(forChapterID chapterID: String, status: DownloadStatus) async -> String? {
        do {
            return try await database.read { db in
                try String.fetchOne(
                    db,
                    sql: "SELECT id FROM download_item WHERE chapter_id = ? AND status = ? LIMIT 1",
                    arguments: [chapterID, status.rawValue]
                )
            }
        } catch {
            Self.log.error(
                "itemID(forChapter:\(chapterID, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    /// Run the queue to completion, or until the caller is cancelled.
    ///
    /// Used by the `BGProcessingTask` handler: `resume()` is fire-and-forget,
    /// and a background handler that returns immediately would let iOS suspend
    /// the process mid-chapter. Returns `true` when nothing is left queued.
    func drainQueue() async -> Bool {
        resume()
        while !Task.isCancelled {
            guard isRunning else {
                let pending: Bool
                do {
                    pending = try await database.read { db in
                        try Bool.fetchOne(db, sql: """
                            SELECT EXISTS(
                                SELECT 1 FROM download_item WHERE status IN (?, ?)
                            )
                        """, arguments: [
                            DownloadStatus.queued.rawValue,
                            DownloadStatus.downloading.rawValue,
                        ]) ?? false
                    }
                } catch {
                    Self.log.error(
                        "drainQueue pending check failed: \(error.localizedDescription, privacy: .public)"
                    )
                    return false
                }
                return !pending
            }
            // Suspending here releases the actor, so the queue keeps running.
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    /// Stop at the next page boundary without failing the chapter, and park the
    /// queue. Called from a `BGTask` expiration handler, which runs on an
    /// arbitrary queue and gets roughly a second of budget: the row stays
    /// `downloading` and the next `resume()`/launch requeues it through
    /// `requeueInterrupted()`. Completed pages are kept.
    func stopForBackgroundExpiration() {
        stopForExpiration = true
        cancelActive = true
    }

    // MARK: - Reads (for the Downloads UI)

    /// One row per download item, joined with the chapter + manga it
    /// belongs to. Keeps the GRDB join inside this actor so view models
    /// don't reach into `database.read` directly.
    struct FeedRow: Sendable, Equatable {
        let itemID: String
        let mangaID: String
        let chapterID: String
        let mangaTitle: String
        let mangaCoverURL: String?
        let chapterTitle: String
        let status: DownloadStatus
        let completedPages: Int
        let totalPages: Int?
        let queuedAt: Date
        let completedAt: Date?
        let errorMessage: String?
    }

    /// Single JOIN instead of three fetches + two dictionaries: this runs every
    /// 1.5 s while the Downloads screen is visible, and used to materialise
    /// every item, chapter and manga on each poll.
    func feedRows() async -> [FeedRow] {
        do {
            return try await database.read { db -> [FeedRow] in
                let rows = try Row.fetchAll(db, sql: """
                    SELECT
                        d.id            AS item_id,
                        d.manga_id      AS manga_id,
                        d.chapter_id    AS chapter_id,
                        d.status        AS status,
                        d.completed_pages AS completed_pages,
                        d.total_pages   AS total_pages,
                        d.queued_at     AS queued_at,
                        d.completed_at  AS completed_at,
                        d.error_message AS error_message,
                        m.title         AS manga_title,
                        m.cover_url     AS manga_cover_url,
                        c.title         AS chapter_title,
                        c.number        AS chapter_number
                    FROM download_item d
                    LEFT JOIN manga   m ON m.id = d.manga_id
                    LEFT JOIN chapter c ON c.id = d.chapter_id
                    ORDER BY d.queued_at
                """)
                return rows.map { row in
                    let mangaTitle: String? = row["manga_title"]
                    let chapterTitle: String? = row["chapter_title"]
                    let chapterNumber: Double? = row["chapter_number"]
                    let status: String = row["status"]
                    return FeedRow(
                        itemID: row["item_id"],
                        mangaID: row["manga_id"],
                        chapterID: row["chapter_id"],
                        mangaTitle: mangaTitle ?? String(localized: "Unknown"),
                        mangaCoverURL: row["manga_cover_url"],
                        chapterTitle: Self.chapterTitle(title: chapterTitle, number: chapterNumber),
                        status: DownloadStatus(rawValue: status) ?? .none,
                        completedPages: row["completed_pages"],
                        totalPages: row["total_pages"],
                        queuedAt: row["queued_at"],
                        completedAt: row["completed_at"],
                        errorMessage: row["error_message"]
                    )
                }
            }
        } catch {
            Self.log.error("feedRows failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    // MARK: - Queue

    private func runQueue() async {
        await requeueInterrupted()
        if !didReconcileStorage {
            await enforceStorageCap()
            await removeOrphanDirectoriesIfNeeded()
            didReconcileStorage = true
        }
        while true {
            wakePending = false
            await processQueueLoop()
            // No suspension between this check and `isRunning = false`, so a
            // `resume()` that lands afterwards starts a fresh run instead of
            // being overwritten here.
            if !wakePending {
                isRunning = false
                return
            }
        }
    }

    private func processQueueLoop() async {
        while !Task.isCancelled && !stopForExpiration {
            guard !storageBlocked, canUseNetwork else { return }
            let item: DownloadItemRecord?
            do {
                item = try await nextItem()
            } catch {
                Self.log.error("nextItem failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard let item else { return }
            // An expiration while `nextItem()` was suspended: don't start a
            // chapter iOS is about to freeze. The row stays `downloading` and
            // is requeued on the next pass.
            guard !stopForExpiration, !Task.isCancelled else { return }
            await process(item)
        }
    }

    private func nextItem() async throws -> DownloadItemRecord? {
        try await database.write { db in
            guard var item = try DownloadItemRecord
                .filter(Column("status") == DownloadStatus.queued.rawValue)
                .order(Column("priority").desc, Column("queued_at"))
                .fetchOne(db)
            else { return nil }
            item.status = DownloadStatus.downloading.rawValue
            item.startedAt = Date()
            try item.update(db)
            return item
        }
    }

    /// Download one chapter. Never throws: every exit either completes the row,
    /// marks it failed, leaves it paused/cancelled by request, or puts it back
    /// in the queue because the network is not allowed right now.
    private func process(_ item: DownloadItemRecord) async {
        activeItemID = item.id
        cancelActive = false
        pauseActive = false
        await backgroundActivity.begin()
        await download(item)
        await backgroundActivity.end()
        activeItemID = nil
        cancelActive = false
        pauseActive = false
    }

    private func download(_ item: DownloadItemRecord) async {
        do {
            // `pause()` / `cancel()` can run between `nextItem()` (which flips
            // the row to `downloading`) and this call, while the actor is
            // suspended. Re-read so a row that is already paused or gone is not
            // downloaded anyway.
            guard try await isStillDownloading(item.id) else { return }
            try ensureFreeSpace()
            let source: MangaSource? = await MainActor.run {
                sourceRegistry.source(forCompositeID: item.mangaID)
            }
            guard let source else {
                await fail(item, reason: String(localized: "Source not found"))
                return
            }
            let pages = try await source.pages(chapterID: item.chapterID)
            guard !pages.isEmpty else { throw DownloadError.emptyChapter }

            let chapterDir = try createChapterDirectory(for: item)
            try await updateTotalPages(itemID: item.id, total: pages.count)

            // Remote URL on record per page index, so a source that reorders or
            // replaces pages doesn't leave the previous bytes accepted as the
            // new page (the file name is only the index + extension).
            let recordedURLs = try await storedRemoteURLs(chapterID: item.chapterID)
            let filesBefore = Set((try? fileManager.contentsOfDirectory(atPath: chapterDir.path)) ?? [])

            var localPaths: [String: URL] = [:]
            var expectedFiles: Set<String> = []
            var completed = 0
            var lastWrite = Date(timeIntervalSince1970: 0)

            for page in pages {
                try throwIfStopped()
                guard canUseNetwork else { throw Stop.networkDeferred }
                if completed > 0, completed % Self.freeSpaceCheckPageInterval == 0 {
                    try ensureFreeSpace()
                }

                let ext = Self.fileExtension(for: page)
                let fileName = String(format: "%04d.%@", page.pageIndex, ext)
                let destURL = chapterDir.appendingPathComponent(fileName)
                expectedFiles.insert(fileName)

                let remote = page.remoteURL?.absoluteString
                let unchanged = recordedURLs[page.pageIndex] == remote
                if !(unchanged && isUsableImageFile(at: destURL)) {
                    let data = try await source.image(page: page)
                    guard data.count >= Self.minImageBytes, Self.looksLikeImage(data) else {
                        throw DownloadError.invalidImage(page.pageIndex)
                    }
                    try data.write(to: destURL, options: .atomic)
                }
                localPaths[page.id] = destURL
                completed += 1

                // Throttle progress writes so a 200-page download doesn't
                // emit 200 DB writes — the UI polls every 1.5 s anyway.
                let isFinal = completed == pages.count
                let timeOK = Date().timeIntervalSince(lastWrite) >= Self.progressWriteMinInterval
                let countOK = completed % Self.progressWritePageInterval == 0
                if isFinal || timeOK || countOK {
                    try await updateProgress(itemID: item.id, completed: completed)
                    lastWrite = Date()
                }
            }

            // Pages the source no longer returns (or that moved extension) would
            // otherwise linger and be counted against the storage cap forever.
            for stale in filesBefore.subtracting(expectedFiles) {
                try? fileManager.removeItem(at: chapterDir.appendingPathComponent(stale))
            }

            try throwIfStopped()
            try await persistLocalPaths(pages: pages, localPaths: localPaths)
            let finished = try await markCompleted(item: item, chapterDir: chapterDir)
            if !finished {
                // Paused, cancelled or deleted between the last page and here.
                Self.log.notice("download \(item.id, privacy: .public) finished but the row was no longer downloading")
            }
        } catch Stop.cancelled {
            // `cancel()`/`removeItems` already dropped the row (or is about to);
            // finish the job on disk in case a page write raced the deletion.
            // A row that still exists means a legacy duplicate shares the
            // directory — leave the files for it.
            if (try? await fetchItem(id: item.id)) == nil,
               let dir = try? chapterDirectory(for: item) {
                try? fileManager.removeItem(at: dir)
            }
        } catch Stop.paused {
            // Row already says `paused`; the pages written so far are reused.
        } catch Stop.networkDeferred {
            do { try await deferItem(item) }
            catch {
                Self.log.error("deferring \(item.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        } catch DownloadError.notEnoughSpace {
            // Park the queue instead of turning every remaining chapter into a
            // `failed` row: the user can free space and the row is retried.
            storageBlocked = true
            Self.log.notice("download queue parked: not enough free space")
            do { try await deferItem(item) }
            catch {
                Self.log.error("deferring \(item.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        } catch {
            await fail(item, reason: error.localizedDescription)
        }
    }

    /// Stop the chapter without failing it.
    private enum Stop: Error {
        case cancelled
        case paused
        case networkDeferred
    }

    private func throwIfStopped() throws {
        if cancelActive { throw Stop.cancelled }
        if pauseActive { throw Stop.paused }
    }

    /// True when the file on disk can serve as a page: big enough and starting
    /// with a real image signature. Size alone accepted an HTML error page
    /// served with 200 as a downloaded page, and that stub was then reused by
    /// every retry.
    private func isUsableImageFile(at url: URL) -> Bool {
        guard let size = try? fileManager.attributesOfItem(atPath: url.path)[.size] as? Int,
              size >= Self.minImageBytes,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 12)) ?? Data()
        return Self.looksLikeImage(head)
    }

    /// Point `page.local_path` at the downloaded files.
    ///
    /// Without this the chapter is on disk but nothing in the database refers
    /// to it: `ImageLoader` can render a local page, but only if `PageDTO`
    /// carries a `localPath`, and every source returns `nil` there. Offline
    /// reading depends entirely on these rows existing.
    private func persistLocalPaths(pages: [PageDTO], localPaths: [String: URL]) async throws {
        guard !localPaths.isEmpty else { return }
        try await database.write { db in
            for page in pages {
                guard let local = localPaths[page.id] else { continue }
                try db.execute(sql: """
                    INSERT INTO page (id, chapter_id, page_index, remote_url, local_path, width, height)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(chapter_id, page_index) DO UPDATE SET
                        local_path = excluded.local_path,
                        remote_url = COALESCE(excluded.remote_url, page.remote_url)
                """, arguments: [
                    page.id, page.chapterID, page.pageIndex,
                    page.remoteURL?.absoluteString, AppDirectories.storedPath(for: local),
                    page.width, page.height,
                ])
            }
        }
    }

    private func storedRemoteURLs(chapterID: String) async throws -> [Int: String] {
        try await database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT page_index, remote_url FROM page
                WHERE chapter_id = ? AND remote_url IS NOT NULL
            """, arguments: [chapterID])
            var result: [Int: String] = [:]
            result.reserveCapacity(rows.count)
            for row in rows {
                let index: Int = row["page_index"]
                let remote: String = row["remote_url"]
                result[index] = remote
            }
            return result
        }
    }

    private func updateTotalPages(itemID: String, total: Int) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE download_item SET total_pages = ? WHERE id = ?",
                arguments: [total, itemID]
            )
        }
    }

    private func updateProgress(itemID: String, completed: Int) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE download_item SET completed_pages = ? WHERE id = ?",
                arguments: [completed, itemID]
            )
        }
    }

    /// Returns false when the row is no longer `downloading` — paused,
    /// cancelled or deleted while the last pages were being written. The
    /// chapter is only touched for the row that made the transition, so a
    /// removed download can't "come back" as completed.
    private func markCompleted(item: DownloadItemRecord, chapterDir: URL) async throws -> Bool {
        try await database.write { db -> Bool in
            try db.execute(sql: """
                UPDATE download_item
                SET status = ?, completed_at = ?, completed_pages = total_pages
                WHERE id = ? AND status = ?
            """, arguments: [
                DownloadStatus.completed.rawValue, Date(), item.id,
                DownloadStatus.downloading.rawValue,
            ])
            guard db.changesCount > 0 else { return false }
            try db.execute(sql: """
                UPDATE chapter SET download_status = ?, download_local_path = ? WHERE id = ?
            """, arguments: [DownloadStatus.completed.rawValue, AppDirectories.storedPath(for: chapterDir), item.chapterID])
            return true
        }
    }

    private func markFailed(item: DownloadItemRecord, error: String) async throws -> Bool {
        try await database.write { db -> Bool in
            try db.execute(sql: """
                UPDATE download_item SET status = ?, error_message = ?
                WHERE id = ? AND status = ?
            """, arguments: [
                DownloadStatus.failed.rawValue, error, item.id,
                DownloadStatus.downloading.rawValue,
            ])
            guard db.changesCount > 0 else { return false }
            try db.execute(
                sql: "UPDATE chapter SET download_status = ? WHERE id = ?",
                arguments: [DownloadStatus.failed.rawValue, item.chapterID]
            )
            return true
        }
    }

    private func fail(_ item: DownloadItemRecord, reason: String) async {
        Self.log.error("download \(item.id, privacy: .public) failed: \(reason, privacy: .public)")
        do {
            _ = try await markFailed(item: item, error: reason)
        } catch {
            Self.log.error("markFailed for \(item.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            // A transient writer-lock error would otherwise leave the row in
            // `downloading`, where `nextItem()` never sees it again and the UI
            // shows a chapter stuck at 47 % with no retry.
            try? await database.write { db in
                try db.execute(
                    sql: "UPDATE download_item SET status = ?, error_message = ? WHERE id = ? AND status = ?",
                    arguments: [
                        DownloadStatus.failed.rawValue, reason, item.id,
                        DownloadStatus.downloading.rawValue,
                    ]
                )
                try db.execute(
                    sql: "UPDATE chapter SET download_status = ? WHERE id = ?",
                    arguments: [DownloadStatus.failed.rawValue, item.chapterID]
                )
            }
        }
    }

    /// Put the chapter back in the queue without recording an error — used when
    /// the network became unavailable or metered mid-download.
    private func deferItem(_ item: DownloadItemRecord) async throws {
        try await database.write { db in
            try db.execute(sql: """
                UPDATE download_item SET status = ?, started_at = NULL
                WHERE id = ? AND status = ?
            """, arguments: [
                DownloadStatus.queued.rawValue, item.id, DownloadStatus.downloading.rawValue,
            ])
        }
    }

    // MARK: - Deletion

    private func fetchItem(id: String) async throws -> DownloadItemRecord? {
        try await database.read { db in
            try DownloadItemRecord.fetchOne(db, key: id)
        }
    }

    private func isStillDownloading(_ itemID: String) async throws -> Bool {
        let raw: String? = try await database.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT status FROM download_item WHERE id = ?",
                arguments: [itemID]
            )
        }
        return raw == DownloadStatus.downloading.rawValue
    }

    private func removeItems(withIDs itemIDs: [String]) async throws {
        guard !itemIDs.isEmpty else { return }
        let items: [DownloadItemRecord] = try await database.read { db in
            try DownloadItemRecord.filter(keys: itemIDs).fetchAll(db)
        }
        try await removeItems(items)
    }

    /// Delete rows first, files second. A crash between the two steps then
    /// leaves only orphan files, which `removeOrphanDirectoriesIfNeeded()`
    /// sweeps on the next launch — never a `completed` row pointing at a
    /// directory that is gone.
    private func removeItems(_ items: [DownloadItemRecord]) async throws {
        guard !items.isEmpty else { return }
        for item in items where item.id == activeItemID { cancelActive = true }
        let ids = items.map(\.id)
        let chapterIDs = items.map(\.chapterID)
        try await database.write { db in
            try Self.deleteDownloadItems(db: db, ids: ids)
            try Self.resetChapters(db: db, chapterIDs: chapterIDs)
        }

        // `v006` makes `chapter_id` unique, so a surviving row should not
        // exist here — but the check is cheap and keeps files when an older
        // database was not migrated yet.
        let survivingChapters: Set<String>
        do {
            survivingChapters = try await database.read { db in
                let placeholders = Self.sqlPlaceholders(count: chapterIDs.count)
                return Set(try String.fetchAll(db, sql: """
                    SELECT DISTINCT chapter_id FROM download_item
                    WHERE chapter_id IN (\(placeholders))
                """, arguments: StatementArguments(chapterIDs)))
            }
        } catch {
            Self.log.error(
                "checking remaining rows after delete failed: \(error.localizedDescription, privacy: .public)"
            )
            return
        }
        for item in items where !survivingChapters.contains(item.chapterID) {
            try? fileManager.removeItem(at: chapterDirectory(for: item))
        }
    }

    private static func deleteDownloadItems(db: Database, ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try db.execute(
            sql: "DELETE FROM download_item WHERE id IN (\(sqlPlaceholders(count: ids.count)))",
            arguments: StatementArguments(ids)
        )
    }

    /// Clear chapter download state for every chapter that has no download
    /// item left, and drop the `page.local_path` rows of those chapters.
    ///
    /// Leaving `page.local_path` behind pointed the reader at files the delete
    /// had just removed: Nuke failed, the page rendered blank, and a source
    /// refresh could not repair it because `PageRepository.upsert` preserves
    /// the column.
    private static func resetChapters(db: Database, chapterIDs: [String]) throws {
        guard !chapterIDs.isEmpty else { return }
        let placeholders = sqlPlaceholders(count: chapterIDs.count)
        try db.execute(sql: """
            UPDATE page SET local_path = NULL
            WHERE chapter_id IN (
                SELECT c.id FROM chapter c
                WHERE c.id IN (\(placeholders))
                  AND NOT EXISTS (SELECT 1 FROM download_item d WHERE d.chapter_id = c.id)
            )
        """, arguments: StatementArguments(chapterIDs))
        try db.execute(sql: """
            UPDATE chapter SET download_status = ?, download_local_path = NULL
            WHERE id IN (\(placeholders))
              AND NOT EXISTS (SELECT 1 FROM download_item d WHERE d.chapter_id = chapter.id)
        """, arguments: StatementArguments([DownloadStatus.none.rawValue] + chapterIDs))
    }

    private static func sqlPlaceholders(count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    // MARK: - Storage

    /// `AppSettings.downloadsCapBytes`, with the registered 5 GB default as a
    /// fallback for reads that happen before `registerDefaults()`.
    private static func downloadsCapBytes() -> Int64 {
        guard let stored = UserDefaults.standard.object(forKey: AppSettings.downloadsCapBytes) as? Int,
              stored > 0 else { return defaultCapBytes }
        return Int64(stored)
    }

    /// Apply the user's storage cap before a queue pass: when the download
    /// store is already over it, the oldest completed chapters go first. The
    /// setting was previously display-only, so the cap never actually held.
    private func enforceStorageCap() async {
        let cap = Self.downloadsCapBytes()
        guard cap > 0, let root = try? Self.downloadRootPath() else { return }
        var used = directorySize(at: root)
        guard used >= cap else { return }

        let completed: [DownloadItemRecord]
        do {
            completed = try await database.read { db in
                try DownloadItemRecord
                    .filter(Column("status") == DownloadStatus.completed.rawValue)
                    .order(Column("completed_at"))
                    .fetchAll(db)
            }
        } catch {
            Self.log.error("storage cap scan failed: \(error.localizedDescription, privacy: .public)")
            return
        }

        var victims: [DownloadItemRecord] = []
        for item in completed {
            guard used >= cap else { break }
            victims.append(item)
            if let dir = try? chapterDirectory(for: item) {
                used -= directorySize(at: dir)
            }
        }
        guard !victims.isEmpty else { return }
        Self.log.notice("storage cap reached — evicting \(victims.count) completed chapter(s)")
        do { try await removeItems(victims) }
        catch {
            Self.log.error("storage cap eviction failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func ensureFreeSpace() throws {
        guard let free = freeSpaceBytes(), free < Self.minFreeBytes else { return }
        throw DownloadError.notEnoughSpace
    }

    private func freeSpaceBytes() -> Int64? {
        guard let root = try? Self.downloadRootPath() else { return nil }
        return (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    private func directorySize(at root: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// Sweep chapter directories no row refers to — leftovers of cancelled or
    /// failed downloads, and of deletes that crashed between the DB and the
    /// filesystem. Nothing in the UI can show or remove those, so they used to
    /// sit in the container forever.
    ///
    /// The other direction (a `completed` chapter whose files are gone) is
    /// repaired by `ChapterRepository.reconcileDownloadedFiles()` at bootstrap,
    /// before the queue starts; it is not repeated here.
    private func removeOrphanDirectoriesIfNeeded() async {
        do {
            let expected: Set<String> = try await database.read { db in
                var paths: Set<String> = []
                for item in try DownloadItemRecord.fetchAll(db) {
                    if let url = try? Self.chapterPath(mangaID: item.mangaID, chapterID: item.chapterID) {
                        paths.insert(url.standardizedFileURL.path)
                    }
                }
                let completedPaths = try String.fetchAll(db, sql: """
                    SELECT download_local_path FROM chapter
                    WHERE download_status = ? AND download_local_path IS NOT NULL
                """, arguments: [DownloadStatus.completed.rawValue])
                for path in completedPaths {
                    paths.insert(AppDirectories.resolve(storedPath: path).standardizedFileURL.path)
                }
                return paths
            }
            Self.removeOrphanDirectories(keeping: expected)
        } catch {
            Self.log.error("reconcile: orphan scan failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func removeOrphanDirectories(keeping expected: Set<String>) {
        let fm = FileManager.default
        guard let root = try? downloadRootPath(),
              let mangaDirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        for mangaDir in mangaDirs {
            guard let chapterDirs = try? fm.contentsOfDirectory(
                at: mangaDir, includingPropertiesForKeys: nil
            ) else { continue }
            for chapterDir in chapterDirs {
                let path = chapterDir.standardizedFileURL.path
                guard !expected.contains(path) else { continue }
                // A directory that an expected chapter path sits *under* is
                // part of a legacy nested layout (ids used to be appended
                // verbatim); keep it rather than deleting a real chapter.
                guard !expected.contains(where: { $0.hasPrefix(path + "/") }) else { continue }
                try? fm.removeItem(at: chapterDir)
                log.notice("reconcile: removed orphan directory \(chapterDir.lastPathComponent, privacy: .public)")
            }
            if (try? fm.contentsOfDirectory(atPath: mangaDir.path))?.isEmpty ?? false {
                try? fm.removeItem(at: mangaDir)
            }
        }
    }

    private static func directoryExists(at path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    // MARK: - Networking

    /// Wi-Fi-only means "not metered": `NWPath.isExpensive` is true for
    /// cellular and personal hotspot, `isConstrained` for Low Data Mode. Read
    /// on every check so flipping the Settings toggle takes effect at the next
    /// page boundary.
    private var canUseNetwork: Bool {
        guard networkAvailable else { return false }
        guard networkMetered else { return true }
        return !Self.wifiOnly
    }

    private static var wifiOnly: Bool {
        guard let stored = UserDefaults.standard.object(forKey: AppSettings.downloadsWifiOnly) as? Bool
        else { return true }
        return stored
    }

    private func startNetworkMonitoringIfNeeded() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let metered = path.isExpensive || path.isConstrained
            Task { await self?.networkChanged(available: available, metered: metered) }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
    }

    private func networkChanged(available: Bool, metered: Bool) {
        let wasAllowed = canUseNetwork
        networkAvailable = available
        networkMetered = metered
        // The queue parks itself on a metered path. Coming back onto Wi-Fi is
        // the only event that can wake it again — there is no timer.
        if !wasAllowed, canUseNetwork { resume() }
    }

    // MARK: - Paths

    /// Stable, filesystem-safe directory name for a source id.
    ///
    /// Plain ids (the usual `source:remote` shape) keep the historical
    /// `:` → `_` spelling so chapters downloaded by older builds stay
    /// readable. Anything that could escape the download root or create an
    /// extra path level — `/`, `\`, NUL, control characters, a bare `..` — is
    /// replaced by a stable hash, so the store is always exactly
    /// `manga/<manga>/<chapter>/`.
    private static func safePathComponent(_ raw: String) -> String {
        let legacy = raw.replacingOccurrences(of: ":", with: "_")
        let isPlain = !legacy.isEmpty
            && legacy != "."
            && legacy != ".."
            && legacy.count <= 128
            && legacy.unicodeScalars.allSatisfy { safePathCharacters.contains($0) }
        guard isPlain else {
            let digest = SHA256.hash(data: Data(raw.utf8))
            return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        }
        return legacy
    }

    private static func downloadRootPath() throws -> URL {
        try AppDirectories.url(AppDirectories.downloads, create: false)
    }

    private static func chapterPath(mangaID: String, chapterID: String) throws -> URL {
        try downloadRootPath()
            .appendingPathComponent(safePathComponent(mangaID), isDirectory: true)
            .appendingPathComponent(safePathComponent(chapterID), isDirectory: true)
    }

    private func chapterDirectory(for item: DownloadItemRecord) throws -> URL {
        try Self.chapterPath(mangaID: item.mangaID, chapterID: item.chapterID)
    }

    private func createChapterDirectory(for item: DownloadItemRecord) throws -> URL {
        let dir = try chapterDirectory(for: item)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        var url = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return dir
    }

    // MARK: - Page helpers

    private static func chapterTitle(title: String?, number: Double?) -> String {
        if let title, !title.isEmpty { return title }
        guard let number else { return String(localized: "Chapter") }
        let n = number == floor(number)
            ? String(format: "%.0f", number)
            : String(format: "%.1f", number)
        return String(localized: "Chapter \(n)")
    }

    private static func fileExtension(for page: PageDTO) -> String {
        guard let ext = page.remoteURL?.pathExtension.lowercased(),
              !ext.isEmpty,
              ext.count <= 5,
              ext.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) })
        else { return "jpg" }
        return ext
    }

    /// Content sniffing for the formats the sources actually serve. An HTML
    /// error page behind a 200 has none of these signatures.
    private static func looksLikeImage(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }

        func matches(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            guard data.count >= offset + bytes.count else { return false }
            let start = data.startIndex + offset
            return data[start..<(start + bytes.count)].elementsEqual(bytes)
        }

        if matches([0xFF, 0xD8, 0xFF]) { return true }                       // JPEG
        if matches([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return true } // PNG
        if matches([0x47, 0x49, 0x46, 0x38]) { return true }                 // GIF8
        if matches([0x42, 0x4D]) { return true }                             // BMP
        if matches(Array("RIFF".utf8)), matches(Array("WEBP".utf8), at: 8) { return true }
        if matches(Array("ftyp".utf8), at: 4) { return true }                // HEIC / AVIF
        return false
    }
}

/// Holds the identifier of the `beginBackgroundTask` acquired for the chapter
/// in flight. iOS grants a handful of extra seconds after the app is
/// backgrounded — enough to finish a page instead of leaving a torn write.
///
/// The expiration handler runs on the main thread and ends the task itself;
/// hopping back to the coordinator from there would race with the queue
/// shutting down.
private final class BackgroundTaskHandle: @unchecked Sendable {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    @MainActor
    func begin() {
        guard identifier == .invalid else { return }
        let started = UIApplication.shared.beginBackgroundTask(withName: "mangaki.download") { [self] in
            Task { @MainActor in self.end() }
        }
        // `beginBackgroundTask` returns `.invalid` when it refuses (already in
        // the background and out of time) — download in the foreground then.
        identifier = started
    }

    @MainActor
    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

enum DownloadError: LocalizedError {
    /// The source returned bytes that are not an image — an HTML error
    /// page served with a 200, or a truncated body. Treated as a failure
    /// rather than written to disk, so a retry can fetch it again instead of
    /// skipping over a stub file forever.
    case invalidImage(Int)
    /// The source reported no pages for the chapter.
    case emptyChapter
    /// The volume is too full to start (or continue) a chapter.
    case notEnoughSpace

    var errorDescription: String? {
        switch self {
        case .invalidImage(let index):
            return String(localized: "Page \(index + 1) is not a valid image")
        case .emptyChapter:
            return String(localized: "No pages found for this chapter")
        case .notEnoughSpace:
            return String(localized: "Not enough free space")
        }
    }
}
