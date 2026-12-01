import Foundation
import UIKit
import Combine
import os.log

private let readerLog = Logger.mangaki("reader")

@MainActor
final class ReaderViewModel: ObservableObject {
    let mangaID: String
    let mangaTitle: String
    let mangaType: MangaType?

    @Published private(set) var chapterID: String
    @Published private(set) var chapterTitle: String
    @Published private(set) var pages: [PageDTO] = []
    @Published private(set) var pageDimensions: [Int: CGSize] = [:]
    @Published private(set) var loadError: String?
    /// Set when the underlying source is a light novel and returns HTML
    /// content instead of image pages. Mutually exclusive with `pages`
    /// being non-empty; the reader uses it to pick a text-based VC.
    @Published private(set) var chapterHTML: String? = nil
    @Published var currentPageIndex: Int = 0
    @Published var readingMode: ReadingMode = .auto
    @Published var direction: ReadingDirection = .auto
    /// `true` between the first tap on prev/next and the moment the new
    /// chapter's content is in place. Used to swallow extra taps that used
    /// to skip a chapter when the reader is slow.
    @Published private(set) var isSwappingChapter = false

    /// Viewport size in pixels, written by the reader VC after layout. Used by
    /// `prefetchAroundCurrent` to build `ImageRequest`s with the same `Resize`
    /// processors the visible cell uses — otherwise the prefetched data would
    /// have a different cache key and never be reused by the cell.
    var viewportPixels: CGSize = .zero
    /// Width of the webtoon strip in pixels before `contentWidthScale`; less
    /// than the viewport where the strip is capped (iPad).
    var webtoonViewportPixelWidth: CGFloat = 0

    private static let preloadRetryCooldown: TimeInterval = 20

    /// Called from Webtoon cell when image is loaded and natural size is known.
    /// Triggers layout invalidation if size differs from cached estimate.
    func setPageSize(_ size: CGSize, at index: Int) {
        guard size.width > 0, size.height > 0 else { return }
        let aspect = size.height / size.width
        let normalized = CGSize(width: 1, height: aspect)
        if let existing = pageDimensions[index],
           abs((existing.height / max(existing.width, 1)) - aspect) <= 0.01 {
            return
        }
        pageDimensions[index] = normalized
    }

    var resolvedMode: ReadingMode {
        if readingMode != .auto { return readingMode }

        // Primary: use manga type (strong, reliable hint).
        // Manhwa/Manhua are vertical-scroll webtoons by convention.
        if let type = mangaType {
            switch type {
            case .manhwa, .manhua: return .webtoon
            case .manga, .comic, .oel, .other: return .paged
            }
        }
        // Fallback: aspect ratio of first page (not every source reports dimensions)
        if let first = pages.first, let h = first.height, let w = first.width, w > 0 {
            return Double(h) / Double(w) > 2.0 ? .webtoon : .paged
        }
        return .paged
    }

    var resolvedDirection: ReadingDirection {
        if direction != .auto { return direction }
        // Japanese manga reads RTL
        return mangaType == .manga ? .rtl : .ltr
    }

    private let source: MangaSource
    private let readingRepo: ReadingRepository
    private let pageRepo: PageRepository
    private let settingsService: SettingsService
    /// Bookmark, read flags and session log for this reader.
    private let tracker: ReadingTracker
    /// Adjacent chapters in reading order — used to prefetch the next
    /// chapter's pages once the reader nears the end of the current one.
    let chaptersInBook: [ChapterRecord]
    private let prefetcher = PagePrefetcher()

    /// Overrides come from the per-manga `settings` table and don't change
    /// while the reader is open — read them once per reader session.
    private var didLoadOverrides = false
    /// Background page refresh task — owned so chapter swaps can cancel it
    /// before its result writes pages from the wrong chapter onto `self.pages`.
    private var refreshTask: Task<Void, Never>?
    /// In-flight chapter swap. Cancelled when the reader closes so a slow
    /// network load doesn't keep running against a dead view.
    private var swapTask: Task<Void, Never>?
    /// Identifies the in-flight chapter swap so only the newest one clears
    /// `isSwappingChapter` when it finishes.
    private var swapToken: UUID?
    /// Earliest next retry for a failed adjacent-chapter preload.
    private var nextPreloadRetryAt: Date?
    private var prevPreloadRetryAt: Date?

    /// Pre-loaded full page lists for the chapters immediately before and
    /// after the current one. Populated by `prefetchNextChapterIfNeeded()`
    /// once the user reads past 70% — used by the reader VCs to render
    /// the next/previous chapter's first page as a continuation of the
    /// swipe gesture, with no intermediate "loading" placeholder.
    @Published private(set) var preloadedNextPages: [PageDTO] = []
    @Published private(set) var preloadedPrevPages: [PageDTO] = []
    private(set) var preloadedNextChapterID: String?
    private var preloadedPrevChapterID: String?

    init(
        mangaID: String, chapterID: String,
        mangaTitle: String, chapterTitle: String,
        mangaType: MangaType? = nil,
        chaptersInBook: [ChapterRecord] = [],
        source: MangaSource,
        readingRepo: ReadingRepository,
        pageRepo: PageRepository,
        settingsService: SettingsService
    ) {
        self.mangaID = mangaID
        self.chapterID = chapterID
        self.mangaTitle = mangaTitle
        self.chapterTitle = chapterTitle
        self.mangaType = mangaType
        self.chaptersInBook = chaptersInBook
        self.source = source
        self.readingRepo = readingRepo
        self.pageRepo = pageRepo
        self.settingsService = settingsService
        self.tracker = ReadingTracker(mangaID: mangaID, chapterID: chapterID, repository: readingRepo)
    }

    /// Write the bookmark and the session now. Called when the reader closes
    /// or the app goes to background — otherwise a quick page turn followed
    /// by Close would lose the last position.
    func flushReading() {
        tracker.flush()
    }

    /// Where the reader is in the open chapter, or `nil` before content loads.
    private var currentPosition: ReadingPosition? {
        if isNovelMode { return .scroll(novelScrollProgress) }
        guard !pages.isEmpty else { return nil }
        return .page(index: currentPageIndex, count: pages.count)
    }

    /// `true` once `load()` has resolved the chapter as text-content (the
    /// reader chrome uses this to swap to `NovelReaderViewController`).
    var isNovelMode: Bool { chapterHTML != nil }

    /// Scroll position through the current novel chapter (0…1). Set by
    /// `NovelReaderViewController` as the user scrolls and used by the
    /// reader chrome to drive the bottom progress bar / line.
    @Published private(set) var novelScrollProgress: Float = 0

    /// Cap on the rendered page / cell width as a fraction of viewport
    /// width. Defaults to 1.0 (fill); the user dials this down on iPad
    /// where a full-width manhwa is uncomfortably large. Persisted per
    /// manga so the next chapter opens at the same width.
    @Published var contentWidthScale: Float = 1.0

    func reportNovelScrollProgress(_ value: Float) {
        let clamped = max(0, min(1, value))
        guard abs(novelScrollProgress - clamped) >= 0.005 || clamped >= ReadingPosition.textCompletionThreshold else { return }
        novelScrollProgress = clamped
        tracker.update(.scroll(clamped))
    }

    func load() async {
        // Snapshot the chapter we were asked to load. Rapid prev/next
        // taps cancel the parent Task; this method respects cancellation
        // and also bails if the live chapterID drifts away mid-load
        // (defensive belt-and-braces against detached Task writes).
        let requestedID = chapterID

        if !didLoadOverrides {
            didLoadOverrides = true
            await loadOverrides()
        }
        if Task.isCancelled || requestedID != chapterID { return }

        // 1. Try text content first — light-novel sources implement
        //    `chapterText` and won't have image pages. The page cache
        //    can hold stale image-pages rows for a chapter that has
        //    since been rerouted to text content, so we check text
        //    before the image cache.
        do {
            if let html = try await source.chapterText(chapterID: requestedID), !html.isEmpty {
                if Task.isCancelled || requestedID != chapterID { return }
                await applyNovelChapter(html, chapterID: requestedID)
                return
            }
        } catch {
            // Optional for image sources — a failure here is expected and
            // must not block the image path.
            readerLog.debug("chapterText unavailable: \(error.localizedDescription, privacy: .public)")
        }
        if Task.isCancelled || requestedID != chapterID { return }

        // 2. Cache-first for image pages. If the chapter has been read
        //    before, return immediately and refresh in background.
        let cached = await cachedPages(chapterID: requestedID)
        if !cached.isEmpty {
            if Task.isCancelled || requestedID != chapterID { return }
            self.pages = cached
            clampCurrentPageIndex()
            await restoreSavedPosition()
            if Task.isCancelled || requestedID != chapterID { return }
            prefetchAroundCurrent()
            prefetchNextChapterIfNeeded()
            refreshTask?.cancel()
            refreshTask = Task { [weak self] in await self?.refreshPages(requestedID: requestedID) }
            return
        }
        if Task.isCancelled || requestedID != chapterID { return }

        // 3. Fall through to the network fetch for image pages.
        await refreshPages(requestedID: requestedID)
        if Task.isCancelled || requestedID != chapterID { return }
        prefetchAroundCurrent()
        prefetchNextChapterIfNeeded()
    }

    /// Re-run the cache-first load. Used by the failure screen's Retry button.
    func reload() async {
        loadError = nil
        await load()
    }

    private func applyNovelChapter(_ html: String, chapterID: String) async {
        // Read the bookmark *before* publishing the HTML: the reader VC
        // installs the novel view as soon as `chapterHTML` changes, and it
        // restores scroll from `novelScrollProgress` on its first render.
        let saved = await savedProgress(chapterID: chapterID)
        guard !Task.isCancelled, chapterID == self.chapterID else { return }
        if let saved, (0...100).contains(saved.pageIndex) {
            novelScrollProgress = Float(saved.pageIndex) / 100
        } else {
            // No bookmark, or a leftover image-page index from a chapter
            // that used to be image-based — start from the top.
            novelScrollProgress = 0
        }
        chapterHTML = html
        reportOpeningPosition()
    }

    /// Background refresh — re-fetches page URLs from the source and updates
    /// state if they differ from the cache. Tolerates network failure: leaves
    /// existing `pages` in place.
    ///
    /// `requestedID` is the chapter we were asked to refresh. If `chapterID`
    /// changed under us (user advanced to the next chapter), the result is
    /// silently dropped — otherwise we'd splat the wrong chapter's pages
    /// onto the now-current chapter.
    private func refreshPages(requestedID: String) async {
        do {
            let fresh = try await source.pages(chapterID: requestedID)
            if Task.isCancelled { return }
            do { try await pageRepo.upsert(fresh) }
            catch { readerLog.error("page cache write failed: \(error.localizedDescription, privacy: .public)") }
            guard requestedID == self.chapterID else { return }
            guard !fresh.isEmpty else {
                // A source that answers with zero pages (paywalled, broken
                // parser) used to leave the spinner running forever because
                // an empty result "equalled" the empty cache. Surface it
                // instead so the failure screen offers Retry.
                if pages.isEmpty { loadError = String(localized: "This chapter has no pages") }
                return
            }
            if !pagesEqual(self.pages, fresh) {
                self.pages = fresh
                // Page lists can shrink when a chapter is re-uploaded —
                // clamp before observers read the index.
                clampCurrentPageIndex()
                await restoreSavedPosition()
            }
            loadError = nil
        } catch is CancellationError {
            // Chapter swap cancelled this fetch — leave state alone.
            return
        } catch let err as URLError where err.code == .cancelled {
            return
        } catch let err as SourceError {
            guard requestedID == self.chapterID else { return }
            // Surface the message so the failure screen can show *why*
            // (e.g. "Early-access chapter — free after …").
            if self.pages.isEmpty { loadError = err.localizedDescription }
        } catch {
            guard requestedID == self.chapterID else { return }
            if self.pages.isEmpty { loadError = error.localizedDescription }
        }
    }

    /// Distinguishes "no rows in cache" from "the DB read failed". A failing
    /// read used to look like a cache miss and triggered a needless refetch.
    private func cachedPages(chapterID: String) async -> [PageDTO] {
        do {
            return try await pageRepo.pages(chapterID: chapterID)
        } catch {
            readerLog.error("page cache read failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private func savedProgress(chapterID: String) async -> ProgressRecord? {
        do {
            guard let saved = try await readingRepo.progress(mangaID: mangaID),
                  saved.chapterID == chapterID else { return nil }
            return saved
        } catch {
            readerLog.error("progress read failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func restoreSavedPosition() async {
        guard !pages.isEmpty else { return }
        if let saved = await savedProgress(chapterID: chapterID) {
            self.currentPageIndex = max(0, min(saved.pageIndex, pages.count - 1))
        }
        reportOpeningPosition()
    }

    /// Bookmark the chapter as soon as it is on screen, so closing right away
    /// still points Continue at it. A landing on the last page is not
    /// reported: opening a chapter at its end is not reading it.
    private func reportOpeningPosition() {
        guard let position = currentPosition, !position.isAtEnd else { return }
        tracker.update(position)
    }

    /// Keep the bookmark inside the list after a page-list change.
    private func clampCurrentPageIndex() {
        guard !pages.isEmpty else { currentPageIndex = 0; return }
        let clamped = max(0, min(currentPageIndex, pages.count - 1))
        if clamped != currentPageIndex { currentPageIndex = clamped }
    }

    private func pagesEqual(_ a: [PageDTO], _ b: [PageDTO]) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { $0.remoteURL == $1.remoteURL }
    }

    // MARK: - Prefetching

    /// Pixel size of a webtoon page's image request. Width = cell width in
    /// pixels; height follows the panel's own aspect ratio when it is known
    /// (measured on screen or reported by the source) and falls back to the
    /// 4×-width cap. Cells and prefetchers must both go through this method
    /// so the Nuke cache key stays identical.
    func webtoonRequestSize(widthPixels: CGFloat, at index: Int) -> CGSize {
        guard let page = pages[safe: index] else {
            return CGSize(width: widthPixels, height: widthPixels * 4)
        }
        return webtoonImageSize(for: page, measured: pageDimensions[index], widthPixels: widthPixels)
    }

    /// Warm Nuke's image cache around the current page. Cheap, idempotent —
    /// fine to call on every page change.
    func prefetchAroundCurrent() {
        // Before the first layout the viewport is still zero, and prefetching
        // with it builds `Resize` processors the visible cell will never match:
        // the warmed entries sit under a different cache key and every page is
        // fetched a second time. The VC calls this again once it knows the size.
        guard viewportPixels != .zero else { return }
        let ahead = 3, behind = 1
        let lo = max(0, currentPageIndex - behind)
        let hi = min(pages.count - 1, currentPageIndex + ahead)
        guard lo <= hi else { return }
        if resolvedMode == .webtoon {
            // Every panel gets its own size, matching what its cell will ask
            // for — a single viewport here would miss the cache.
            let width = webtoonViewportPixelWidth * CGFloat(contentWidthScale)
            let requests = (lo...hi).compactMap { index in
                pages[safe: index]?.imageRequest(
                    viewportPixels: webtoonRequestSize(widthPixels: width, at: index)
                )
            }
            prefetcher.prefetch(requests: requests)
        } else {
            let window = Array(pages[lo...hi])
            prefetcher.prefetch(pages: window, viewportPixels: viewportPixels)
        }
    }

    /// Preload the **full** page lists for the adjacent chapters once the
    /// user is past 70% of the current one. Storing the pages (not just
    /// warming Nuke) lets the reader VCs show "first page of next chapter"
    /// as the swipe target with zero loading flash — the swap of chapter
    /// context happens after the gesture lands.
    func prefetchNextChapterIfNeeded() {
        guard !pages.isEmpty else { return }
        let progress = Double(currentPageIndex) / Double(max(pages.count - 1, 1))
        guard progress >= 0.7 else { return }
        let now = Date()
        if let next = nextChapter(),
           preloadedNextChapterID != next.id,
           (nextPreloadRetryAt ?? .distantPast) <= now {
            preloadedNextChapterID = next.id
            preloadFullChapter(next, into: \.preloadedNextPages)
        }
        if let prev = previousChapter(),
           preloadedPrevChapterID != prev.id,
           (prevPreloadRetryAt ?? .distantPast) <= now {
            preloadedPrevChapterID = prev.id
            preloadFullChapter(prev, into: \.preloadedPrevPages)
        }
    }

    private func preloadFullChapter(_ chapter: ChapterRecord, into slot: ReferenceWritableKeyPath<ReaderViewModel, [PageDTO]>) {
        let viewport = viewportPixels
        let isWebtoon = resolvedMode == .webtoon
        let webtoonWidth = webtoonViewportPixelWidth * CGFloat(contentWidthScale)
        Task { [weak self, pageRepo, prefetcher, source] in
            var loaded: [PageDTO] = []
            do {
                let cached = try await pageRepo.pages(chapterID: chapter.id)
                if !cached.isEmpty {
                    loaded = cached
                } else {
                    let fresh = try await source.pages(chapterID: chapter.id)
                    if !fresh.isEmpty {
                        do { try await pageRepo.upsert(fresh) }
                        catch { readerLog.error("preload cache write failed: \(error.localizedDescription, privacy: .public)") }
                        loaded = fresh
                    }
                }
            } catch {
                readerLog.error("adjacent preload failed: \(error.localizedDescription, privacy: .public)")
            }
            // Warm the first 3 pages so the swipe target renders from
            // cache, not over the network.
            if !loaded.isEmpty {
                let head = Array(loaded.prefix(3))
                if isWebtoon, webtoonWidth > 0 {
                    let requests = head.compactMap {
                        $0.imageRequest(viewportPixels: makeWebtoonRequestSize(for: $0, widthPixels: webtoonWidth))
                    }
                    prefetcher.prefetch(requests: requests)
                } else {
                    prefetcher.prefetch(pages: head, viewportPixels: viewport)
                }
            }
            let chapterID = chapter.id
            await MainActor.run { [weak self] in
                guard let self else { return }
                // Stash on the right slot (next / prev). Re-check the
                // chapter ID — if the user already swapped past, drop.
                let isNext = slot == \.preloadedNextPages
                let expectedID = isNext ? self.preloadedNextChapterID : self.preloadedPrevChapterID
                guard expectedID == chapterID else { return }
                if loaded.isEmpty {
                    // Failed preload must be retryable — clearing the marker
                    // lets a later page turn try again. The cooldown keeps a
                    // dead network from being hammered on every scroll tick.
                    if isNext {
                        self.preloadedNextChapterID = nil
                        self.nextPreloadRetryAt = Date().addingTimeInterval(Self.preloadRetryCooldown)
                    } else {
                        self.preloadedPrevChapterID = nil
                        self.prevPreloadRetryAt = Date().addingTimeInterval(Self.preloadRetryCooldown)
                    }
                } else {
                    self[keyPath: slot] = loaded
                }
            }
        }
    }

    /// In the chapter list — sorted desc by number — the "next" chapter to
    /// read is the one with a smaller number (earlier in the reading order
    /// is later in the array).
    /// Walks toward smaller indices (next chapters in reading order, since
    /// the list is sorted descending) and skips paywalled entries.
    private func nextChapter() -> ChapterRecord? { chapter(after: chapterID) }

    /// First readable chapter after `id` in reading order.
    func chapter(after id: String) -> ChapterRecord? {
        guard let idx = chaptersInBook.firstIndex(where: { $0.id == id }) else { return nil }
        var i = idx - 1
        while i >= 0 {
            if !chaptersInBook[i].isPaid { return chaptersInBook[i] }
            i -= 1
        }
        return nil
    }

    private func previousChapter() -> ChapterRecord? {
        guard let idx = chaptersInBook.firstIndex(where: { $0.id == chapterID }) else { return nil }
        var i = idx + 1
        while i < chaptersInBook.count {
            if !chaptersInBook[i].isPaid { return chaptersInBook[i] }
            i += 1
        }
        return nil
    }

    var hasNextChapter: Bool { nextChapter() != nil }

    /// Public peek — used by the reader to display the adjacent chapter's
    /// title on the swipe-past-end sentinel page.
    func nextChapterRecord() -> ChapterRecord? { nextChapter() }
    func previousChapterRecord() -> ChapterRecord? { previousChapter() }

    /// Language the source tagged the open chapter with, such as "ru".
    var chapterLanguage: String? { chaptersInBook.first(where: { $0.id == chapterID })?.language }
    var hasPreviousChapter: Bool { previousChapter() != nil }

    /// Switch the reader to a different chapter of the same manga without
    /// dismissing. Saves current progress, resets per-chapter state, then
    /// loads the new chapter (cache-first via `PageRepository`).
    func goToNextChapter() async {
        guard !isSwappingChapter, let next = nextChapter() else { return }
        await beginChapterSwap(to: next)
    }

    func goToPreviousChapter() async {
        guard !isSwappingChapter, let prev = previousChapter() else { return }
        await beginChapterSwap(to: prev)
    }

    /// Jump to any chapter picked from the in-reader chapter list.
    func openChapter(id: String) async {
        guard !isSwappingChapter, id != chapterID,
              let chapter = chaptersInBook.first(where: { $0.id == id }),
              !chapter.isPaid else { return }
        await beginChapterSwap(to: chapter)
    }

    /// Holds `isSwappingChapter` for the duration of the load so extra taps
    /// (toolbar or the novel footer card) are ignored instead of skipping a
    /// chapter. The UI's `await goToNextChapter()` still completes only when
    /// the new chapter has actually been loaded.
    private func beginChapterSwap(to chapter: ChapterRecord) async {
        let token = UUID()
        swapToken = token
        isSwappingChapter = true

        let task: Task<Void, Never> = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadChapter(chapter)
        }
        swapTask = task
        await task.value

        if swapToken == token {
            swapToken = nil
            swapTask = nil
            isSwappingChapter = false
        }
    }

    /// Abort background work when the reader is dismissed: a load or swap
    /// that finishes after the screen is gone would only burn traffic and
    /// feed the image cache.
    func cancelPendingWork() {
        refreshTask?.cancel()
        refreshTask = nil
        swapTask?.cancel()
        swapTask = nil
        prefetcher.stopAll()
    }

    private func loadChapter(_ chapter: ChapterRecord) async {
        // Cancelled before we even ran — a rapid-tap chain queued us
        // and then a newer tap cancelled this swap. Don't mutate state.
        if Task.isCancelled { return }

        // Reset per-chapter state up-front, before any awaits. Doing
        // this synchronously means observers see a consistent
        // "transitioning to new chapter" snapshot — chapterID + cleared
        // pages/HTML — before any await yields control to another task.
        refreshTask?.cancel()
        refreshTask = nil
        tracker.switchChapter(to: chapter.id, forward: isForward(chapter.id))

        prefetcher.stopAll()
        preloadedNextPages = []
        preloadedPrevPages = []
        preloadedNextChapterID = nil
        preloadedPrevChapterID = nil
        nextPreloadRetryAt = nil
        prevPreloadRetryAt = nil
        pages = []
        pageDimensions = [:]
        currentPageIndex = 0
        novelScrollProgress = 0
        chapterHTML = nil
        chapterID = chapter.id
        chapterTitle = chapter.displayTitle
        loadError = nil

        if Task.isCancelled { return }
        await load()
    }

    /// Atomic chapter swap used by the seamless paged/webtoon transitions.
    /// Unlike `loadChapter`, this does **not** clear `pages` to `[]` first —
    /// it swaps in the preloaded list directly so the visible swipe target
    /// (first/last page of the adjacent chapter) stays on screen with no
    /// blank flash. If the preload didn't run, falls back to `loadChapter`.
    func swapChapter(toID newChapterID: String, startingPageIndex: Int = 0) async {
        guard !isSwappingChapter,
              newChapterID != chapterID,
              let chapter = chaptersInBook.first(where: { $0.id == newChapterID }) else { return }

        // Pick the right preloaded list (next vs prev) — fall back to the
        // slow path if neither matches (shouldn't happen, but defensive).
        let preloaded: [PageDTO]
        if newChapterID == preloadedNextChapterID, !preloadedNextPages.isEmpty {
            preloaded = preloadedNextPages
        } else if newChapterID == preloadedPrevChapterID, !preloadedPrevPages.isEmpty {
            preloaded = preloadedPrevPages
        } else {
            await beginChapterSwap(to: chapter)
            return
        }

        adoptChapter(chapter, pages: preloaded, landing: startingPageIndex, dimensions: [:])
    }

    /// Make an already-displayed chapter the current one. The webtoon reader
    /// shows adjacent chapters in one continuous strip and calls this when
    /// the scroll position crosses into another chapter, so the switch
    /// happens without reloading anything on screen.
    func enterDisplayedChapter(id: String, pages loaded: [PageDTO], pageIndex: Int, dimensions: [Int: CGSize]) {
        guard !isSwappingChapter, id != chapterID, !loaded.isEmpty,
              let chapter = chaptersInBook.first(where: { $0.id == id }) else { return }
        adoptChapter(chapter, pages: loaded, landing: pageIndex, dimensions: dimensions)
    }

    private func adoptChapter(_ chapter: ChapterRecord, pages preloaded: [PageDTO], landing startingPageIndex: Int, dimensions: [Int: CGSize]) {
        // Record the chapter being left: crossing into the next chapter
        // finishes it, pulling back into the previous one keeps its position.
        refreshTask?.cancel()
        refreshTask = nil
        tracker.switchChapter(to: chapter.id, forward: isForward(chapter.id))

        // Atomic swap. `chapterID` and `currentPageIndex` move first, so
        // observers that react to `$pages` already see the new chapter and
        // the correct landing index — otherwise webtoon could record the
        // old offset against the new chapter and mark it read (M9).
        prefetcher.stopAll()
        chapterID = chapter.id
        chapterTitle = chapter.displayTitle
        loadError = nil
        novelScrollProgress = 0
        pageDimensions = dimensions
        let landing = max(0, min(startingPageIndex, preloaded.count - 1))
        if currentPageIndex != landing { currentPageIndex = landing }
        pages = preloaded
        reportOpeningPosition()

        preloadedNextPages = []
        preloadedPrevPages = []
        preloadedNextChapterID = nil
        preloadedPrevChapterID = nil
        nextPreloadRetryAt = nil
        prevPreloadRetryAt = nil

        // Background refresh of the new chapter's pages — keeps the cache
        // fresh in case the source updated.
        let requestedID = chapter.id
        refreshTask = Task { [weak self] in
            await self?.refreshPages(requestedID: requestedID)
        }

        prefetchAroundCurrent()
        prefetchNextChapterIfNeeded()
    }

    func setCurrentPage(_ index: Int) {
        guard !pages.isEmpty else { return }
        let clamped = max(0, min(index, pages.count - 1))
        if clamped != currentPageIndex { currentPageIndex = clamped }
        tracker.update(.page(index: clamped, count: pages.count))
        prefetchAroundCurrent()
        prefetchNextChapterIfNeeded()
    }

    /// `chapterID` comes after the open chapter in reading order. The list is
    /// sorted by number descending, so "after" is a smaller index.
    private func isForward(_ otherID: String) -> Bool {
        guard let from = chaptersInBook.firstIndex(where: { $0.id == chapterID }),
              let to = chaptersInBook.firstIndex(where: { $0.id == otherID }) else { return false }
        return to < from
    }

    func jump(toPageRatio ratio: Float) {
        guard !pages.isEmpty else { return }
        let target = Int((Float(pages.count - 1) * ratio).rounded())
        setCurrentPage(target)
    }

    /// Persist the user's mode/direction picks against this manga so the
    /// next time they open *any* chapter of the same title the reader opens
    /// in the same layout. Called from `ReaderSettingsSheet` on every change.
    func persistOverrides() {
        let modeRaw = readingMode.rawValue
        let dirRaw  = direction.rawValue
        let key = SettingsKey.readerOverride(mangaID: mangaID)
        let payload = "\(modeRaw)|\(dirRaw)"
        Task { [settingsService] in
            do { try await settingsService.setString(key, payload) }
            catch { readerLog.error("persist reader override failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Persist the user's content-width pick for this manga. Stored as a
    /// raw-Float string so it can be reused for any future per-manga
    /// numeric settings without a new column.
    func persistContentWidth() {
        let key = SettingsKey.readerContentWidth(mangaID: mangaID)
        let payload = String(contentWidthScale)
        Task { [settingsService] in
            do { try await settingsService.setString(key, payload) }
            catch { readerLog.error("persist content width failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func loadOverrides() async {
        let overrideKey = SettingsKey.readerOverride(mangaID: mangaID)
        if let raw = try? await settingsService.string(overrideKey) {
            let parts = raw.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                if let mode = ReadingMode(rawValue: String(parts[0])) { self.readingMode = mode }
                if let dir  = ReadingDirection(rawValue: String(parts[1])) { self.direction = dir }
            }
        }
        let widthKey = SettingsKey.readerContentWidth(mangaID: mangaID)
        if let raw = try? await settingsService.string(widthKey),
           let value = Float(raw) {
            self.contentWidthScale = max(0.5, min(1.0, value))
        }
    }
}

/// Image-request size for a webtoon panel: width is the cell width in pixels,
/// height follows the panel's own aspect ratio when the source reports it and
/// falls back to the 4×-width cap the cells used historically. Kept outside
/// the view model so prefetchers on any isolation domain can compute it.
private func makeWebtoonRequestSize(for page: PageDTO, widthPixels: CGFloat) -> CGSize {
    webtoonImageSize(for: page, measured: nil, widthPixels: widthPixels)
}

/// Same as above, preferring the aspect ratio measured on screen.
func webtoonImageSize(for page: PageDTO, measured: CGSize?, widthPixels: CGFloat) -> CGSize {
    let aspect: CGFloat
    if let measured {
        aspect = measured.height / max(measured.width, 1)
    } else if let h = page.height, let w = page.width, w > 0 {
        aspect = CGFloat(h) / CGFloat(w)
    } else {
        aspect = 4
    }
    return CGSize(width: widthPixels, height: widthPixels * min(max(aspect, 1), 4))
}
