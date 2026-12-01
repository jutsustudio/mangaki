import Foundation
import SwiftUI

@MainActor
final class DownloadsViewModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        let id: String              // download_item.id
        let mangaID: String
        let mangaTitle: String
        let mangaCoverURL: String?
        let chapterTitle: String
        let status: DownloadStatus
        let progress: Double
        let completedPages: Int
        let totalPages: Int?
        let queuedAt: Date
        let completedAt: Date?
        let errorMessage: String?
    }

    /// One bucket of downloads for a single manga, covering every status.
    /// The Downloads landing renders one row per group; drilling in shows
    /// per-status sections scoped to that manga.
    struct MangaGroup: Identifiable, Equatable {
        let mangaID: String
        let mangaTitle: String
        let mangaCoverURL: String?
        let active: [Row]          // downloading + queued
        let paused: [Row]
        let failed: [Row]
        let completed: [Row]

        var id: String { mangaID }
        var hasActive: Bool { !active.isEmpty }
        var hasPaused: Bool { !paused.isEmpty }
        var hasFailed: Bool { !failed.isEmpty }

        /// Newest known timestamp across the group — used to sort by recency.
        var mostRecentAt: Date {
            let all = active + paused + failed + completed
            return all.map { $0.completedAt ?? $0.queuedAt }.max() ?? .distantPast
        }

        /// Average in-flight progress across `active`. Returns `nil` if no
        /// active chapters — landing row hides the progress bar in that case.
        var activeProgress: Double? {
            guard !active.isEmpty else { return nil }
            return active.map(\.progress).reduce(0, +) / Double(active.count)
        }
    }

    @Published private(set) var groups: [MangaGroup] = []
    @Published private(set) var storageUsedBytes: Int64 = 0
    @Published private(set) var storageCapBytes: Int64 = 5 * 1024 * 1024 * 1024
    @Published private(set) var sort: SortOption = .recent

    private var deps: AppDependencies?
    private let pollingTask = PollingTask()
    private var storageDigest: Int?
    /// Last feed snapshot — `sort` re-buckets it without a DB round-trip.
    private var lastRows: [Row] = []

    enum SortOption: String, CaseIterable, Identifiable {
        case recent       // newest first
        case mangaTitle   // alphabetical by manga
        var id: String { rawValue }
        var label: String {
            switch self {
            case .recent: return String(localized: "Newest first")
            case .mangaTitle: return String(localized: "By title")
            }
        }
    }

    var hasAnyItems: Bool { !groups.isEmpty }
    /// Polling-arming signal — keep refreshing only while a chapter actually
    /// makes progress. Paused/failed/completed rows don't change on their own,
    /// so including them made the 1.5s loop spin forever.
    private var hasActiveWork: Bool {
        groups.contains { $0.hasActive }
    }
    var storageRatio: Double {
        guard storageCapBytes > 0 else { return 0 }
        return min(1, Double(storageUsedBytes) / Double(storageCapBytes))
    }

    func start(deps: AppDependencies) async {
        self.deps = deps
        // `refresh` re-arms polling itself when something is actually
        // downloading — no extra idle tick when the queue is empty.
        await refresh()
    }

    func refresh() async {
        guard let deps else { return }
        let rows = await loadRows(deps: deps)
        applyGroups(rows)
        await refreshStorage(deps: deps)
        // Re-arm when work shows up while the view was elsewhere (enqueued
        // from MangaDetail). Paused-only groups don't qualify — they can't
        // change until the user acts.
        if hasActiveWork { kickPolling() }
    }

    // MARK: - Actions on individual rows

    /// Change the grouping order without a DB round-trip. Called from the
    /// picker, which used to update `sort` and leave `groups` untouched until
    /// the next refresh (invisible while polling is idle).
    func setSort(_ newSort: SortOption) {
        guard newSort != sort else { return }
        sort = newSort
        applyGroups(lastRows)
    }

    func cancel(_ row: Row) async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.cancel(itemID: row.id)
        await refresh()
    }

    func pauseItem(_ row: Row) async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.pause(itemID: row.id)
        await refresh()
    }

    func resumeItem(_ row: Row) async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.resumeItem(itemID: row.id)
        await refresh()
    }

    func deleteCompleted(_ row: Row) async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.deleteCompleted(itemID: row.id)
        await refresh()
    }

    func retryFailed(_ row: Row) async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.retry(itemID: row.id)
        await refresh()
    }

    // MARK: - Bulk actions

    func clearAllCompleted() async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.clearAll(status: .completed)
        await refresh()
    }

    func clearAllFailed() async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.clearAll(status: .failed)
        await refresh()
    }

    func retryAllFailed() async {
        guard let deps else { return }
        try? await deps.downloadCoordinator.retryAllFailed()
        await refresh()
    }

    /// Delete every completed chapter for one manga — used by swipe on
    /// the title row and by the drill-in's "Delete all from this title".
    func deleteAllCompleted(mangaID: String) async {
        guard let deps else { return }
        let ids = group(mangaID: mangaID)?.completed.map(\.id) ?? []
        try? await deps.downloadCoordinator.deleteCompletedMany(itemIDs: ids)
        await refresh()
    }

    /// Cancel every active/queued/paused chapter for one manga.
    func cancelAllInFlight(mangaID: String) async {
        guard let deps else { return }
        let group = group(mangaID: mangaID)
        let ids = ((group?.active ?? []) + (group?.paused ?? [])).map(\.id)
        try? await deps.downloadCoordinator.cancelMany(itemIDs: ids)
        await refresh()
    }

    // MARK: - Lookups

    /// Drill-in view reads from the published list so deletes inside it
    /// propagate without an extra fetch.
    func group(mangaID: String) -> MangaGroup? {
        groups.first { $0.mangaID == mangaID }
    }

    // MARK: - Loading

    private func loadRows(deps: AppDependencies) async -> [Row] {
        let feed = await deps.downloadCoordinator.feedRows()
        return feed.map { fr in
            let total = fr.totalPages
            let progress: Double
            if let total, total > 0 {
                progress = Double(fr.completedPages) / Double(total)
            } else if fr.status == .completed {
                progress = 1
            } else {
                progress = 0
            }
            return Row(
                id: fr.itemID,
                mangaID: fr.mangaID,
                mangaTitle: fr.mangaTitle,
                mangaCoverURL: fr.mangaCoverURL,
                chapterTitle: fr.chapterTitle,
                status: fr.status,
                progress: progress,
                completedPages: fr.completedPages,
                totalPages: total,
                queuedAt: fr.queuedAt,
                completedAt: fr.completedAt,
                errorMessage: fr.errorMessage
            )
        }
    }

    private func applyGroups(_ rows: [Row]) {
        lastRows = rows
        // Within a manga, ordering by recency is always the most useful —
        // alphabetical-by-title only applies to the groups themselves.
        let chapterSort: (Row, Row) -> Bool = {
            ($0.completedAt ?? $0.queuedAt) > ($1.completedAt ?? $1.queuedAt)
        }

        var order: [String] = []
        var buckets: [String: [Row]] = [:]
        for row in rows {
            if buckets[row.mangaID] == nil { order.append(row.mangaID) }
            buckets[row.mangaID, default: []].append(row)
        }

        let nextGroups: [MangaGroup] = order.compactMap { mangaID in
            guard let bucket = buckets[mangaID], let first = bucket.first else { return nil }
            let sorted = bucket.sorted(by: chapterSort)
            return MangaGroup(
                mangaID: mangaID,
                mangaTitle: first.mangaTitle,
                mangaCoverURL: first.mangaCoverURL,
                active:    sorted.filter { $0.status == .downloading || $0.status == .queued },
                paused:    sorted.filter { $0.status == .paused },
                failed:    sorted.filter { $0.status == .failed },
                completed: sorted.filter { $0.status == .completed }
            )
        }

        let ordered: [MangaGroup]
        switch sort {
        case .recent:
            ordered = nextGroups.sorted { $0.mostRecentAt > $1.mostRecentAt }
        case .mangaTitle:
            ordered = nextGroups.sorted { $0.mangaTitle.lowercased() < $1.mangaTitle.lowercased() }
        }
        if groups != ordered { groups = ordered }
    }

    private func refreshStorage(deps: AppDependencies) async {
        let cap = UserDefaults.standard.integer(forKey: AppSettings.downloadsCapBytes)
        let nextCap = Int64(cap > 0 ? cap : 5 * 1024 * 1024 * 1024)
        if storageCapBytes != nextCap { storageCapBytes = nextCap }

        // Only rescan disk when the completed set changed — completed downloads
        // are the only ones contributing to on-disk size (in-flight pages are
        // negligible).
        var hasher = Hasher()
        for group in groups {
            for row in group.completed { hasher.combine(row.id) }
        }
        let digest = hasher.finalize()
        guard digest != storageDigest else { return }
        let used = Int64(await directorySize())
        storageDigest = digest
        if storageUsedBytes != used { storageUsedBytes = used }
    }

    private nonisolated func directorySize() async -> Int {
        await Task.detached(priority: .utility) {
            Self.directorySizeSync()
        }.value
    }

    /// Sum page sizes as the enumerator walks — `enumerator.allObjects`
    /// materialized every URL up front, which for a 200×20 library is tens of
    /// thousands of objects per refresh.
    private nonisolated static func directorySizeSync() -> Int {
        let fm = FileManager.default
        guard let dir = try? AppDirectories.url(AppDirectories.downloads, create: false),
              let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total = 0
        while let fileURL = enumerator.nextObject() as? URL {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
            total += values?.fileSize ?? 0
        }
        return total
    }

    private func startPolling() {
        pollingTask.start(interval: 1.5) { [weak self] in
            guard let self else { return false }
            await self.refresh()
            return self.hasActiveWork
        }
    }

    /// Re-arm polling if user enqueues a new download elsewhere.
    func kickPolling() {
        if !pollingTask.isRunning { startPolling() }
    }
}
