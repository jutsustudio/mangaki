import CryptoKit
import Foundation
import GRDB
import Network
import os.log
import UIKit

/// Processing is serial, one chapter at a time: sources share a global `RateLimiter`, so
/// parallel chapters only hold more page lists in memory without adding throughput.
actor DownloadCoordinator {
    // MARK: - Tuning

    /// Write a progress row at most every Nth page…
    fileprivate static let progressWritePageInterval = 5
    /// …or every M seconds, whichever fires first. The final page always writes.
    fileprivate static let progressWriteMinInterval: TimeInterval = 1.0
    /// Anything smaller is a truncated body or an error page that came back with a 200.
    fileprivate static let minImageBytes = 1024
    fileprivate static let freeSpaceCheckPageInterval = 10
    /// Don't start new chapters below this free space: iOS fails the write with `ENOSPC`,
    /// which reaches the user as an opaque "the file couldn't be saved" mid-chapter.
    fileprivate static let minFreeBytes: Int64 = 200 * 1024 * 1024
    /// Fallback when `AppSettings.downloadsCapBytes` was never written.
    fileprivate static let defaultCapBytes: Int64 = 5 * 1024 * 1024 * 1024
    private static var safePathCharacters: CharacterSet {
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    }

    private static let log = Logger.mangaki("downloads")

    private let database: DatabaseManager
    private let sourceRegistry: SourceRegistry
    private let fileManager = FileManager.default
    private let backgroundActivity = BackgroundTaskHandle()

    private var isRunning = false
    /// Set when work arrives while the loop is winding down; the loop consumes it before
    /// clearing `isRunning`, so an `enqueue` landing between `nextItem() == nil` and the
    /// loop's exit is not lost until relaunch.
    private var wakePending = false
    /// Set by `stopForBackgroundExpiration()`: the current chapter stops at the next page
    /// boundary and the loop exits, because iOS is about to suspend the process.
    private var stopForExpiration = false

    /// The loop is serial, so at most one item is in flight; cancelling or pausing it is
    /// a flag flip, every other item is handled in the DB.
    private var activeItemID: String?
    private var cancelActive = false
    private var pauseActive = false

    /// The file ↔ DB cross-check walks the whole store, so it runs on the first queue
    /// pass of each process, not on every `resume()`.
    private var didReconcileStorage = false

    /// Set when a chapter was put back because the volume is nearly full. The queue
    /// parks instead of failing every remaining chapter; the next `resume()` retries.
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
            // The loop is between its last `nextItem()` and its exit; make it come back around.
            wakePending = true
            return
        }
        isRunning = true
        Task { [weak self] in
            guard let self else { return }
            await self.runQueue()
        }
    }

    /// Returns items left in `downloading` by a kill or crash to the queue. `nextItem()`
    /// only selects `queued`, so such a row would otherwise be stranded forever.
    /// Already-written pages are kept: `download` skips pages that are on disk and valid.
    /// Internal (not private) so the regression test can drive it directly.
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

    /// Idempotent per chapter: an existing item is reused, because two rows would share one
    /// directory and cancelling one would delete the other's files.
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
                    // Trust the row only while the files exist: iOS can purge the cache.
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

    /// Deletes partial files and the DB row.
    func cancel(itemID: String) async throws {
        if activeItemID == itemID { cancelActive = true }
        guard let item = try await fetchItem(id: itemID) else {
            // Already gone; the flag above still tells the in-flight worker.
            return
        }
        try await removeItems([item])
    }

    /// A running chapter stops at the next page boundary and keeps the pages it wrote.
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

    func resumeItem(itemID: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE download_item SET status = ?, error_message = NULL WHERE id = ? AND status = ?",
                arguments: [DownloadStatus.queued.rawValue, itemID, DownloadStatus.paused.rawValue]
            )
        }
        resume()
    }

    func deleteCompleted(itemID: String) async throws {
        let item = try await fetchItem(id: itemID)
        guard let item else { return }
        try await removeItems([item])
    }

    /// One DB transaction for all rows instead of hundreds of sequential ones.
    func deleteCompletedMany(itemIDs: [String]) async throws {
        try await removeItems(withIDs: itemIDs)
    }

    func cancelMany(itemIDs: [String]) async throws {
        try await removeItems(withIDs: itemIDs)
    }

    /// Run before a personal server is removed: its manga rows cascade away with the
    /// source, which would leave the chapter files on disk with nothing able to open them.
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

    func clearAll(status: DownloadStatus) async throws {
        let items: [DownloadItemRecord] = try await database.read { db in
            try DownloadItemRecord
                .filter(Column("status") == status.rawValue)
                .fetchAll(db)
        }
        try await removeItems(items)
    }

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

    /// Chapter status follows only when the item actually changed; otherwise a completed or
    /// paused chapter would be left at "queued" with nothing in the queue.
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

    /// After `v006` there is at most one row per chapter, so `LIMIT 1` loses nothing.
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

    /// For the `BGProcessingTask` handler: `resume()` is fire-and-forget, and a handler that
    /// returns immediately would let iOS suspend the process mid-chapter.
    /// Returns `true` when nothing is left queued.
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

    /// Stops at the next page boundary without failing the chapter, and parks the queue.
    /// Called from a `BGTask` expiration handler (arbitrary queue, about a second of budget):
    /// the row stays `downloading` and the next `resume()`/launch requeues it via
    /// `requeueInterrupted()`.
    func stopForBackgroundExpiration() {
        stopForExpiration = true
        cancelActive = true
    }

    // MARK: - Reads (for the Downloads UI)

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

    /// Single JOIN: this runs every 1.5 s while the Downloads screen is visible.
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
            // No suspension between this check and `isRunning = false`, so a later
            // `resume()` starts a fresh run instead of being overwritten.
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
            // Expiration during `nextItem()`: don't start a chapter iOS is about to freeze;
            // the row stays `downloading` and is requeued on the next pass.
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

    /// Never throws: every exit completes the row, marks it failed, leaves it
    /// paused/cancelled, or re-queues it because the network is not allowed.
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
            // `pause()`/`cancel()` can run between `nextItem()` and here while the actor is
            // suspended; re-read so a paused or deleted row is not downloaded.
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

            // File names are only index + extension; the recorded remote URL per index stops
            // a source that reorders or replaces pages from reusing the previous bytes.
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

                // Throttled: the UI polls every 1.5 s anyway.
                let isFinal = completed == pages.count
                let timeOK = Date().timeIntervalSince(lastWrite) >= Self.progressWriteMinInterval
                let countOK = completed % Self.progressWritePageInterval == 0
                if isFinal || timeOK || countOK {
                    try await updateProgress(itemID: item.id, completed: completed)
                    lastWrite = Date()
                }
            }

            // Pages the source dropped (or that changed extension) would linger and count against the cap.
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
            // `cancel()`/`removeItems` already dropped the row (or is about to); clean the disk in
            // case a page write raced the deletion. A surviving row means a legacy duplicate
            // shares the directory, so leave the files.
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
            // Park the queue instead of failing every remaining chapter; retried after space is freed.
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

    /// Size alone is not enough: an HTML error page served with 200 would be reused by every
    /// retry, so the file must also start with a real image signature.
    private func isUsableImageFile(at url: URL) -> Bool {
        guard let size = try? fileManager.attributesOfItem(atPath: url.path)[.size] as? Int,
              size >= Self.minImageBytes,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 12)) ?? Data()
        return Self.looksLikeImage(head)
    }

    /// Offline reading depends on these rows: sources return `localPath: nil`, and `ImageLoader`
    /// renders a local page only if `PageDTO` carries one.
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

    /// Returns false when the row is no longer `downloading` (paused, cancelled or deleted
    /// meanwhile). The chapter is only touched when the row transitioned, so a removed
    /// download cannot come back as completed.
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
            // Fallback write: a transient writer-lock error would leave the row in `downloading`,
            // which `nextItem()` never selects, so the UI shows a stuck chapter with no retry.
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

    /// Re-queues without recording an error; for a network that became unavailable or metered.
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

    /// Rows first, files second: a crash in between leaves only orphan files (swept by
    /// `removeOrphanDirectoriesIfNeeded()`), never a `completed` row pointing at missing files.
    private func removeItems(_ items: [DownloadItemRecord]) async throws {
        guard !items.isEmpty else { return }
        for item in items where item.id == activeItemID { cancelActive = true }
        let ids = items.map(\.id)
        let chapterIDs = items.map(\.chapterID)
        try await database.write { db in
            try Self.deleteDownloadItems(db: db, ids: ids)
            try Self.resetChapters(db: db, chapterIDs: chapterIDs)
        }

        // `v006` makes `chapter_id` unique, so no row should survive; the check keeps files if one does.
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

    /// Clears download state for chapters with no item left, including `page.local_path`:
    /// a stale path renders a blank page and `PageRepository.upsert` would preserve it.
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

    /// Falls back to the 5 GB default for reads before `registerDefaults()`.
    private static func downloadsCapBytes() -> Int64 {
        guard let stored = UserDefaults.standard.object(forKey: AppSettings.downloadsCapBytes) as? Int,
              stored > 0 else { return defaultCapBytes }
        return Int64(stored)
    }

    /// Runs before a queue pass; evicts the oldest completed chapters first when over the cap.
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

    /// Sweeps chapter directories no row refers to (cancelled/failed downloads, deletes that
    /// crashed mid-way). The reverse case, a `completed` chapter with missing files, is
    /// handled by `ChapterRepository.reconcileDownloadedFiles()` at bootstrap.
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
                // An expected path under this directory means a legacy nested layout; keep it.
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

    /// Wi-Fi-only means "not metered": `isExpensive` covers cellular and personal hotspot,
    /// `isConstrained` Low Data Mode. Read per check so the Settings toggle applies at the next page.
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
        // The queue parks itself on a metered path; regaining an allowed network is the only wake-up (no timer).
        if !wasAllowed, canUseNetwork { resume() }
    }

    // MARK: - Paths

    /// Plain ids keep a `:` → `_` spelling; anything that could escape the download root or add
    /// a path level (`/`, `\`, NUL, control characters, `..`) becomes a stable hash, so the
    /// layout is always `manga/<manga>/<chapter>/`.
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

    /// Signature sniffing; an HTML error page behind a 200 matches none of these.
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

/// Holds the `beginBackgroundTask` identifier for the chapter in flight: the few extra seconds
/// let a page finish instead of leaving a torn write. The expiration handler ends the task
/// itself; hopping back to the coordinator would race with queue shutdown.
private final class BackgroundTaskHandle: @unchecked Sendable {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    @MainActor
    func begin() {
        guard identifier == .invalid else { return }
        let started = UIApplication.shared.beginBackgroundTask(withName: "mangaki.download") { [self] in
            Task { @MainActor in self.end() }
        }
        // `.invalid` means iOS refused (already backgrounded, out of time).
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
    /// Non-image bytes (HTML error page behind a 200, truncated body); never written to disk,
    /// so a retry refetches instead of skipping a stub.
    case invalidImage(Int)
    case emptyChapter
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
