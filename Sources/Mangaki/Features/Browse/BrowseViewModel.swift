import Foundation
import SwiftUI

@MainActor
final class BrowseViewModel: ObservableObject {
    @Published private(set) var items: [MangaSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = true
    @Published private(set) var taxonomy: FilterTaxonomy = .empty
    @Published var filter: MangaFilter = .default
    @Published var error: String?

    /// Multi-source search results. Populated only when the search query is
    /// non-empty — each enabled source is queried in parallel and
    /// its results show up in a separate section.
    @Published private(set) var globalResults: [SourceResultGroup] = []
    @Published private(set) var globalQuery: String = ""

    var isGlobalSearching: Bool { !globalQuery.isEmpty }

    struct SourceResultGroup: Identifiable, Equatable {
        let sourceID: String
        let sourceName: String
        var items: [MangaSummary] = []
        var isLoading: Bool = false
        var error: String? = nil
        var id: String { sourceID }
    }

    private var deps: AppDependencies?
    private var endCursor: String?
    private var searchTask: Task<Void, Never>?
    private var globalSearchTask: Task<Void, Never>?
    /// In-flight catalog page fetch — kept so source/filter/sort changes can
    /// cancel it before its result splats stale rows onto a freshly cleared
    /// list (visible symptom: brief flicker of a previous source's results).
    private var pageFetchTask: Task<Void, Never>?
    private var inflight = false
    /// Bumped whenever the visible query changes (source switch, filter,
    /// sort, reset). A fetch resolving under an older generation must not
    /// touch `isLoading`/`inflight` — otherwise it clears the flags of the
    /// request that replaced it, and the sentinel at the bottom of the grid
    /// fires a duplicate request (or no request at all).
    private var generation = 0
    private(set) var sourceID: String = ""
    private var taxonomyLoaded = false

    func initialLoad(deps: AppDependencies, sourceID: String) async {
        self.deps = deps
        if self.sourceID != sourceID {
            // Cancel any in-flight page fetch from the previous source — its
            // result would otherwise leak rows into this source's now-cleared
            // list.
            cancelFetch()
            self.sourceID = sourceID
            items = []
            endCursor = nil
            hasMore = true
            taxonomyLoaded = false
            taxonomy = .empty
            error = nil
        }
        if items.isEmpty {
            await fetchNextPage(reset: true)
        }
        if !taxonomyLoaded {
            await loadTaxonomy()
        }
    }

    func search(query: String, deps: AppDependencies) async {
        self.deps = deps
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        globalSearchTask?.cancel()

        if trimmed.isEmpty {
            // Cleared search — drop global results, return to single-source.
            globalQuery = ""
            globalResults = []
            filter.query = nil
            searchTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
                await self?.resetAndRefetch()
            }
            return
        }

        // Run multi-source aggregated search.
        globalQuery = trimmed
        filter.query = trimmed
        globalSearchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)  // debounce
            guard !Task.isCancelled, let self else { return }
            await self.runGlobalSearch(query: trimmed)
        }
    }

    /// Query every enabled source in parallel. Each group renders
    /// independently — a slow or failed source doesn't block the others.
    private func runGlobalSearch(query: String) async {
        guard let deps else { return }
        let sources = deps.sourceRegistry.enabledSources().filter { $0.id != SourceID.localRawValue }
        // Seed result groups in registry order so UI is stable across reruns.
        globalResults = sources.map { source in
            SourceResultGroup(
                sourceID: source.id,
                sourceName: source.displayName,
                items: [],
                isLoading: true,
                error: nil
            )
        }
        await withTaskGroup(of: (String, Result<[MangaSummary], Error>).self) { group in
            for source in sources {
                let sourceFilter = filter.applyingAdultPreference(showAdult: Self.showAdult)
                group.addTask { [sourceFilter] in
                    var f = sourceFilter
                    f.query = query
                    do {
                        let page = try await source.mangaList(filter: f, cursor: nil)
                        return (source.id, .success(page.items))
                    } catch {
                        return (source.id, .failure(error))
                    }
                }
            }
            for await (sourceID, result) in group {
                // Bail if search query changed mid-flight (user kept typing).
                // Cancel remaining sources so their DB upserts (stale data
                // under the new query) don't fire.
                if globalQuery != query {
                    group.cancelAll()
                    return
                }
                guard let idx = globalResults.firstIndex(where: { $0.sourceID == sourceID }) else { continue }
                switch result {
                case .success(let items):
                    globalResults[idx].items = items
                    // Fire-and-forget upsert — don't block the consumer loop
                    // on a DB write; later groups may finish faster.
                    Task { try? await deps.mangaRepository.upsertMany(items) }
                case .failure(let err):
                    globalResults[idx].error = (err as? SourceError)?.localizedDescription
                        ?? err.localizedDescription
                }
                globalResults[idx].isLoading = false
            }
        }
    }

    // note: the App Store build has no 18+ toggle, so adult titles are always
    // excluded; bring back a setting here if that ever changes.
    private static let showAdult = false

    func applyFilter(_ newFilter: MangaFilter) async {
        // Preserve query, replace everything else
        var f = newFilter
        f.query = filter.query
        filter = f
        await resetAndRefetch()
    }

    func resetFilter() async {
        let q = filter.query
        filter = .default
        filter.query = q
        await resetAndRefetch()
    }

    func setSort(_ sort: MangaSort) async {
        guard filter.sort != sort else { return }
        filter.sort = sort
        await resetAndRefetch()
    }

    private func resetAndRefetch() async {
        // Cancel anything in flight — filter/sort/search change makes its
        // result stale.
        cancelFetch()
        error = nil
        endCursor = nil
        hasMore = true
        items = []
        await fetchNextPage(reset: true)
    }

    /// Invalidate the current request generation and clear its UI flags.
    /// The cancelled task returns without touching state — `fetchNextPage`
    /// only clears flags when its own generation is still current.
    private func cancelFetch() {
        pageFetchTask?.cancel()
        pageFetchTask = nil
        generation &+= 1
        inflight = false
        isLoading = false
    }

    func loadMoreIfNeeded() async {
        guard hasMore, !isLoading, !inflight else { return }
        await fetchNextPage(reset: false)
    }

    private func loadTaxonomy() async {
        guard let deps else { return }
        guard let source = deps.sourceRegistry.source(id: sourceID) else { return }
        do {
            let tax = try await source.filterTaxonomy()
            taxonomy = tax
            taxonomyLoaded = true
        } catch {
            // ignore — UI shows fallback static filters
        }
    }

    private func fetchNextPage(reset: Bool) async {
        guard let deps, hasMore, !inflight else { return }
        guard let source = deps.sourceRegistry.source(id: sourceID) else { return }
        inflight = true
        isLoading = true

        // Snapshot the state this fetch was started against — sourceID and
        // filter can change mid-flight; we'll bail before writing if they did.
        let requestedGeneration = generation
        let requestedSourceID = sourceID
        let requestedFilter = filter
        let requestedCursor = endCursor

        let task = Task<Void, Never> { [weak self] in
            do {
                let page = try await source.mangaList(
                    filter: requestedFilter.applyingAdultPreference(showAdult: Self.showAdult),
                    cursor: requestedCursor
                )
                guard let self, !Task.isCancelled else { return }
                guard self.isCurrent(
                    generation: requestedGeneration,
                    sourceID: requestedSourceID,
                    filter: requestedFilter
                ) else { return }

                try? await deps.mangaRepository.upsertMany(page.items)
                let enriched = await self.enrichFromCache(page.items, deps: deps)
                guard !Task.isCancelled else { return }
                guard self.isCurrent(
                    generation: requestedGeneration,
                    sourceID: requestedSourceID,
                    filter: requestedFilter
                ) else { return }

                if reset {
                    if self.items != enriched { self.items = enriched }
                } else {
                    let existingIDs = Set(self.items.map(\.id))
                    let toAppend = enriched.filter { !existingIDs.contains($0.id) }
                    if !toAppend.isEmpty { self.items.append(contentsOf: toAppend) }
                }
                if self.endCursor != page.endCursor { self.endCursor = page.endCursor }
                if self.hasMore != page.hasMore { self.hasMore = page.hasMore }
            } catch is CancellationError {
                return
            } catch let err as URLError where err.code == .cancelled {
                return
            } catch let err as SourceError {
                if case .networkError(let underlying) = err {
                    if let u = underlying as? URLError, u.code == .cancelled { return }
                    if underlying is CancellationError { return }
                }
                guard let self, self.isCurrent(
                    generation: requestedGeneration,
                    sourceID: requestedSourceID,
                    filter: requestedFilter
                ) else { return }
                self.error = err.localizedDescription
                self.hasMore = false
            } catch {
                guard let self, self.isCurrent(
                    generation: requestedGeneration,
                    sourceID: requestedSourceID,
                    filter: requestedFilter
                ) else { return }
                self.error = error.localizedDescription
                self.hasMore = false
            }
        }
        pageFetchTask = task
        await task.value

        // Only the fetch that still owns the visible state may clear the
        // flags — a newer generation has already taken over otherwise.
        if generation == requestedGeneration {
            isLoading = false
            inflight = false
            pageFetchTask = nil
        }
    }

    private func isCurrent(generation: Int, sourceID: String, filter: MangaFilter) -> Bool {
        generation == self.generation
            && self.sourceID == sourceID
            && self.filter == filter
    }

    /// Merge in cached fields (type/status) from DB if available — search responses
    /// often omit these, but details fetch persists them.
    private func enrichFromCache(_ items: [MangaSummary], deps: AppDependencies) async -> [MangaSummary] {
        let cached = (try? await deps.mangaRepository.fetchMany(ids: items.map(\.id))) ?? [:]
        return items.map { item in
            guard let record = cached[item.id] else { return item }
            let cachedType = record.type.flatMap(MangaType.init(rawValue:))
            let cachedStatus = record.status.flatMap(MangaStatus.init(rawValue:))
            if cachedType == nil && cachedStatus == nil { return item }
            return MangaSummary(
                id: item.id, sourceID: item.sourceID, remoteID: item.remoteID,
                slug: item.slug, title: item.title, coverURL: item.coverURL,
                rating: item.rating, chaptersCount: item.chaptersCount,
                nsfw: record.nsfw || item.nsfw,
                status: cachedStatus ?? item.status,
                type: cachedType ?? item.type,
                ageRating: item.ageRating,  // not persisted yet
                formats: item.formats
            )
        }
    }
}
