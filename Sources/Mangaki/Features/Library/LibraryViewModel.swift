import Foundation
import SwiftUI

/// How far the reader has got through a title's chapter list.
enum LibraryProgressFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case all
    case hasUnread     // at least one unread chapter
    case started       // some chapters read, some left
    case notStarted    // nothing read yet
    case fullyRead     // every known chapter read

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all:        return String(localized: "Any progress")
        case .hasUnread:  return String(localized: "Has unread")
        case .started:    return String(localized: "Started")
        case .notStarted: return String(localized: "Not started")
        case .fullyRead:  return String(localized: "Fully read")
        }
    }

    var iconName: String {
        switch self {
        case .all:        return "circle.dashed"
        case .hasUnread:  return "circle.fill"
        case .started:    return "circle.lefthalf.filled"
        case .notStarted: return "circle"
        case .fullyRead:  return "checkmark.circle"
        }
    }

    func matches(_ stats: LibraryChapterStats?, lastReadAt: Date?) -> Bool {
        let total = stats?.total ?? 0
        let unread = stats?.unread ?? 0
        let read = total - unread
        switch self {
        case .all:        return true
        case .hasUnread:  return unread > 0
        case .started:    return read > 0 && unread > 0
        case .notStarted: return read == 0 && lastReadAt == nil
        case .fullyRead:  return total > 0 && unread == 0
        }
    }
}

/// Every library filter except the free-text search. Persisted as one JSON
/// blob so adding a field never needs a new defaults key.
struct LibraryFilters: Codable, Equatable, Sendable {
    var status: LibraryStatus?        // reader's own shelf (chip strip)
    var progress: LibraryProgressFilter = .all
    var sourceID: String?
    var publication: MangaStatus?
    var downloadedOnly = false

    /// Filters set from the menu — the chip strip shows its own state.
    var menuFilterCount: Int {
        (progress != .all ? 1 : 0)
        + (sourceID != nil ? 1 : 0)
        + (publication != nil ? 1 : 0)
        + (downloadedOnly ? 1 : 0)
    }

    mutating func resetMenuFilters() {
        progress = .all
        sourceID = nil
        publication = nil
        downloadedOnly = false
    }

    // Tolerant decoding: a field added later must not wipe the saved filters.
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try? c.decodeIfPresent(LibraryStatus.self, forKey: .status)
        progress = (try? c.decodeIfPresent(LibraryProgressFilter.self, forKey: .progress)) ?? .all
        sourceID = try? c.decodeIfPresent(String.self, forKey: .sourceID)
        publication = try? c.decodeIfPresent(MangaStatus.self, forKey: .publication)
        downloadedOnly = (try? c.decodeIfPresent(Bool.self, forKey: .downloadedOnly)) ?? false
    }
}

enum LibrarySort: String, CaseIterable, Identifiable, Sendable {
    case recent        // last read desc (default)
    case title         // alphabetical
    case addedAt       // date added desc
    case latestChapter // newest chapter desc
    case unread        // most unread chapters first
    case rating        // score desc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .recent:        return String(localized: "Recently read")
        case .title:         return String(localized: "By title")
        case .addedAt:       return String(localized: "Recently added")
        case .latestChapter: return String(localized: "Latest chapter")
        case .unread:        return String(localized: "Unread count")
        case .rating:        return String(localized: "By rating")
        }
    }

    var iconName: String {
        switch self {
        case .recent:        return "clock"
        case .title:         return "textformat"
        case .addedAt:       return "plus.square.on.square"
        case .latestChapter: return "sparkles"
        case .unread:        return "circle.fill"
        case .rating:        return "star"
        }
    }
}

/// Everything `LibraryViewModel.compute` needs, so the filter/sort pass is a
/// pure function the tests can drive without a database.
struct LibraryQuery: Equatable {
    var filters = LibraryFilters()
    var search = ""
    var sort: LibrarySort = .recent
    var reversed = false
}

@MainActor
final class LibraryViewModel: ObservableObject {
    @Published private(set) var allItems: [MangaRecord] = [] { didSet { recompute() } }
    @Published var importError: String?
    @Published private(set) var loadError: String?

    @Published var filters: LibraryFilters { didSet { persist(); recompute() } }
    @Published var sort: LibrarySort { didSet { persist(); recompute() } }
    @Published var sortReversed: Bool { didSet { persist(); recompute() } }
    @Published var searchQuery: String = "" { didSet { recompute() } }

    /// Pre-computed visible list — filter+search+sort cached so SwiftUI body
    /// re-evals don't re-run a 500-row lowercased() scan on each render.
    @Published private(set) var items: [MangaRecord] = []
    /// Counts per shelf over the titles the other filters let through, so the
    /// chips agree with what tapping them shows. `nil` key = no shelf.
    @Published private(set) var statusCounts: [LibraryStatus?: Int] = [:]
    /// Per-manga count of fully-downloaded chapters. Used by `MangaCard`
    /// to show an offline-availability indicator.
    @Published private(set) var downloadedCounts: [String: Int] = [:] { didSet { recompute() } }
    @Published private(set) var chapterStats: [String: LibraryChapterStats] = [:] { didSet { recompute() } }
    /// Sources and publication statuses that occur in the library — the
    /// filter menu only offers choices that can match something.
    @Published private(set) var sourceOptions: [(id: String, name: String)] = []
    @Published private(set) var publicationOptions: [MangaStatus] = []
    /// Chapters queued or downloading; badges the Downloads button.
    @Published private(set) var activeDownloads = 0

    private var deps: AppDependencies?
    private var sourceNames: [String: String] = [:]
    /// Ratings backfill hits up to 200 endpoints. `.task` on the tab re-runs on
    /// every appearance, so without this guard hopping in and out of Library
    /// would stack parallel storms that keep writing after the view is gone.
    private static var didRunRatingsBackfill = false

    private static let filtersKey = "library.filters"
    private static let sortKey = "library.sort"
    private static let sortReversedKey = "library.sortReversed"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        filters = defaults.data(forKey: Self.filtersKey)
            .flatMap { try? JSONDecoder().decode(LibraryFilters.self, from: $0) } ?? LibraryFilters()
        sort = defaults.string(forKey: Self.sortKey).flatMap(LibrarySort.init(rawValue:)) ?? .recent
        sortReversed = defaults.bool(forKey: Self.sortReversedKey)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(filters) {
            defaults.set(data, forKey: Self.filtersKey)
        }
        defaults.set(sort.rawValue, forKey: Self.sortKey)
        defaults.set(sortReversed, forKey: Self.sortReversedKey)
    }

    private func recompute() {
        let query = LibraryQuery(filters: filters, search: searchQuery, sort: sort, reversed: sortReversed)
        let next = Self.compute(allItems, query: query, stats: chapterStats, downloaded: downloadedCounts)
        if items != next { items = next }

        var countQuery = query
        countQuery.filters.status = nil
        let pool = Self.filter(allItems, query: countQuery, stats: chapterStats, downloaded: downloadedCounts)
        let counts = Self.statusCounts(pool)
        if statusCounts != counts { statusCounts = counts }
    }

    // MARK: - Pure filter / sort

    nonisolated static func compute(
        _ all: [MangaRecord],
        query: LibraryQuery,
        stats: [String: LibraryChapterStats],
        downloaded: [String: Int]
    ) -> [MangaRecord] {
        sorted(filter(all, query: query, stats: stats, downloaded: downloaded),
               by: query.sort, reversed: query.reversed, stats: stats)
    }

    nonisolated static func filter(
        _ all: [MangaRecord],
        query: LibraryQuery,
        stats: [String: LibraryChapterStats],
        downloaded: [String: Int]
    ) -> [MangaRecord] {
        let f = query.filters
        let needle = query.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.filter { item in
            if let status = f.status, item.libraryStatus != status.rawValue { return false }
            if let source = f.sourceID, item.sourceID != source { return false }
            if let publication = f.publication, item.status != publication.rawValue { return false }
            if f.downloadedOnly, (downloaded[item.id] ?? 0) == 0 { return false }
            if !f.progress.matches(stats[item.id], lastReadAt: item.lastReadAt) { return false }
            if !needle.isEmpty {
                return item.title.lowercased().contains(needle)
                    || (item.titleAlt?.lowercased().contains(needle) ?? false)
                    || (item.author?.lowercased().contains(needle) ?? false)
            }
            return true
        }
    }

    nonisolated static func sorted(
        _ items: [MangaRecord],
        by sort: LibrarySort,
        reversed: Bool,
        stats: [String: LibraryChapterStats]
    ) -> [MangaRecord] {
        // Ties (and titles missing the sort key) fall back to the title, so
        // the order is stable between refreshes instead of shuffling.
        func byTitle(_ a: MangaRecord, _ b: MangaRecord) -> Bool {
            a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
        func desc<T: Comparable>(_ a: T, _ b: T, _ x: MangaRecord, _ y: MangaRecord) -> Bool {
            a != b ? a > b : byTitle(x, y)
        }
        let result: [MangaRecord]
        switch sort {
        case .recent:
            // Last read first; never-read titles after them, newest added first.
            result = items.sorted {
                let a = $0.lastReadAt ?? .distantPast, b = $1.lastReadAt ?? .distantPast
                if a != b { return a > b }
                return desc($0.addedToLibraryAt ?? .distantPast, $1.addedToLibraryAt ?? .distantPast, $0, $1)
            }
        case .title:
            result = items.sorted(by: byTitle)
        case .addedAt:
            result = items.sorted {
                desc($0.addedToLibraryAt ?? .distantPast, $1.addedToLibraryAt ?? .distantPast, $0, $1)
            }
        case .latestChapter:
            result = items.sorted {
                desc(stats[$0.id]?.latestChapterAt ?? .distantPast,
                     stats[$1.id]?.latestChapterAt ?? .distantPast, $0, $1)
            }
        case .unread:
            result = items.sorted { desc(stats[$0.id]?.unread ?? 0, stats[$1.id]?.unread ?? 0, $0, $1) }
        case .rating:
            result = items.sorted { desc($0.rating ?? 0, $1.rating ?? 0, $0, $1) }
        }
        return reversed ? result.reversed() : result
    }

    private static func statusCounts(_ items: [MangaRecord]) -> [LibraryStatus?: Int] {
        var counts: [LibraryStatus?: Int] = [:]
        for item in items {
            let status = item.libraryStatus.flatMap(LibraryStatus.init(rawValue:))
            counts[status, default: 0] += 1
        }
        return counts
    }

    // MARK: - Loading

    func start(deps: AppDependencies) async {
        self.deps = deps
        await refresh()
        guard !Self.didRunRatingsBackfill else { return }
        Self.didRunRatingsBackfill = true
        // `backfillRatings` is an actor method — the DB and network work runs
        // off the main actor even though the owning task is main-actor bound.
        Task { [weak self] in
            await deps.updatesService.backfillRatings()
            await self?.refresh()
        }
    }

    func refresh() async {
        guard let deps else { return }
        do {
            let next = try await deps.mangaRepository.library()
            if allItems != next { allItems = next }
            let counts = (try? await deps.chapterRepository.downloadedCountsByManga()) ?? [:]
            if downloadedCounts != counts { downloadedCounts = counts }
            let stats = (try? await deps.chapterRepository.libraryChapterStats()) ?? [:]
            if chapterStats != stats { chapterStats = stats }
            await refreshActiveDownloads()
            let sources = (try? await deps.sourcesRepository.all()) ?? []
            // The Local row's stored name is English; show it in the user's language.
            let localName = String(localized: "Local files", bundle: AppSettings.localizationBundle, locale: AppSettings.effectiveLocale)
            sourceNames = Dictionary(
                sources.map { ($0.id, $0.id == SourceID.localRawValue ? localName : $0.name) },
                uniquingKeysWith: { a, _ in a }
            )
            rebuildOptions()
            if loadError != nil { loadError = nil }
        } catch {
            // A transient read failure must not look like an empty library.
            // Keep the last good list on screen and surface the error instead.
            loadError = error.localizedDescription
        }
    }

    func refreshActiveDownloads() async {
        guard let deps else { return }
        let count = (try? await deps.chapterRepository.activeDownloadCount()) ?? 0
        if activeDownloads != count { activeDownloads = count }
    }

    private func rebuildOptions() {
        let ids = Set(allItems.map(\.sourceID))
        sourceOptions = ids
            .map { (id: $0, name: sourceNames[$0] ?? SourceBranding.resolve($0).label) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let present = Set(allItems.compactMap(\.status))
        publicationOptions = MangaStatus.allCases.filter { present.contains($0.rawValue) }
    }

    func importFiles(_ urls: [URL]) async {
        guard let deps else { return }
        importError = nil
        importError = await LocalFileImport.run(urls, deps: deps).lastError
        await refresh()
    }
}
