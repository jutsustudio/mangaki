import Foundation

@MainActor
final class UpdatesViewModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case updates    // new chapters in library titles
        case history    // recently-read across all library titles
        var id: String { rawValue }
        var label: String {
            switch self {
            case .updates: return String(localized: "New")
            case .history: return String(localized: "History")
            }
        }
    }

    @Published var mode: Mode = .updates
    @Published private(set) var sections: [DaySection] = []
    @Published private(set) var historySections: [HistorySection] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastSyncSummary: UpdatesService.Summary?
    @Published var errorMessage: String?

    private var deps: AppDependencies?
    private let calendar = Calendar.current

    struct DaySection: Identifiable, Equatable {
        let date: Date           // start of day
        let rows: [LibraryUpdateRow]
        var id: Date { date }

        static func == (lhs: DaySection, rhs: DaySection) -> Bool {
            lhs.date == rhs.date
                && lhs.rows.count == rhs.rows.count
                && lhs.rows.indices.allSatisfy { Self.rowEquals(lhs.rows[$0], rhs.rows[$0]) }
        }

        /// `LibraryUpdateRow` isn't Equatable, and comparing only IDs meant a
        /// chapter that just finished downloading kept its stale row (the
        /// `sections != next` guard swallowed the update).
        private static func rowEquals(_ lhs: LibraryUpdateRow, _ rhs: LibraryUpdateRow) -> Bool {
            lhs.chapterID == rhs.chapterID
                && lhs.mangaID == rhs.mangaID
                && lhs.chapterTitle == rhs.chapterTitle
                && lhs.chapterNumber == rhs.chapterNumber
                && lhs.publishedAt == rhs.publishedAt
                && lhs.pageCount == rhs.pageCount
                && lhs.downloadStatus == rhs.downloadStatus
                && lhs.mangaTitle == rhs.mangaTitle
                && lhs.coverURL == rhs.coverURL
        }
    }

    struct HistorySection: Identifiable, Equatable {
        let date: Date
        let rows: [HistoryRow]
        var id: Date { date }

        static func == (lhs: HistorySection, rhs: HistorySection) -> Bool {
            lhs.date == rhs.date
                && lhs.rows.count == rhs.rows.count
                && lhs.rows.indices.allSatisfy { Self.rowEquals(lhs.rows[$0], rhs.rows[$0]) }
        }

        /// Same trap as `DaySection`: reading progress lives in fields a
        /// IDs-only comparison can't see.
        private static func rowEquals(_ lhs: HistoryRow, _ rhs: HistoryRow) -> Bool {
            lhs.mangaID == rhs.mangaID
                && lhs.chapterID == rhs.chapterID
                && lhs.chapterTitle == rhs.chapterTitle
                && lhs.chapterNumber == rhs.chapterNumber
                && lhs.pageIndex == rhs.pageIndex
                && lhs.completed == rhs.completed
                && lhs.updatedAt == rhs.updatedAt
                && lhs.mangaTitle == rhs.mangaTitle
                && lhs.coverURL == rhs.coverURL
                && lhs.sourceID == rhs.sourceID
        }
    }

    var isEmpty: Bool {
        switch mode {
        case .updates: return sections.isEmpty
        case .history: return historySections.isEmpty
        }
    }

    func start(deps: AppDependencies) async {
        self.deps = deps
        await loadCached()
        await loadHistory()
        // Kick off a background refresh on first open — `refreshLibrary`
        // respects its own 15-minute cooldown per title, so this only hits
        // the network when actually needed.
        Task { [weak self] in await self?.refresh() }
    }

    func loadCached() async {
        guard let deps else { return }
        let rows = (try? await deps.chapterRepository.recentUnreadInLibrary()) ?? []
        let next = group(rows)
        if sections != next { sections = next }
    }

    func loadHistory() async {
        guard let deps else { return }
        let rows = (try? await deps.readingRepository.recentHistory()) ?? []
        let next = groupHistory(rows)
        if historySections != next { historySections = next }
    }

    /// `userInitiated` (pull-to-refresh, the Refresh button) ignores the
    /// per-title cooldown; the automatic refresh on opening the tab keeps it.
    func refresh(userInitiated: Bool = false) async {
        guard let deps, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let summary = try await deps.updatesService.refreshLibrary(force: userInitiated)
            lastSyncSummary = summary
        } catch is CancellationError {
            // Leaving the tab cancels the refresh — not a user-facing error.
        } catch {
            errorMessage = error.localizedDescription
        }
        await loadCached()
        await loadHistory()
    }

    private func group(_ rows: [LibraryUpdateRow]) -> [DaySection] {
        let buckets = Dictionary(grouping: rows) { row in
            calendar.startOfDay(for: row.publishedAt)
        }
        return buckets
            .map { DaySection(date: $0.key, rows: $0.value) }
            .sorted { $0.date > $1.date }
    }

    private func groupHistory(_ rows: [HistoryRow]) -> [HistorySection] {
        let buckets = Dictionary(grouping: rows) { row in
            calendar.startOfDay(for: row.updatedAt)
        }
        return buckets
            .map { HistorySection(date: $0.key, rows: $0.value) }
            .sorted { $0.date > $1.date }
    }
}
