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
    /// Set for light-novel sources that return HTML instead of image pages; exclusive with non-empty `pages`.
    @Published private(set) var chapterHTML: String? = nil
    @Published var currentPageIndex: Int = 0
    @Published var readingMode: ReadingMode = .auto
    @Published var direction: ReadingDirection = .auto
    /// `true` from the first prev/next tap until the new chapter's content is in place; extra taps are swallowed.
    @Published private(set) var isSwappingChapter = false

    /// Viewport in pixels, written by the reader VC after layout. `prefetchAroundCurrent` needs it
    /// to match the visible cell's `Resize` processors, else the cache key differs.
    var viewportPixels: CGSize = .zero
    /// Width of the webtoon strip in pixels before `contentWidthScale`; less
    /// than the viewport where the strip is capped (iPad).
    var webtoonViewportPixelWidth: CGFloat = 0

    private static let preloadRetryCooldown: TimeInterval = 20

    /// Publishes the size only when its aspect differs from the cached estimate, which triggers layout invalidation.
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

        // Manhwa/Manhua are vertical-scroll webtoons by convention.
        if let type = mangaType {
            switch type {
            case .manhwa, .manhua: return .webtoon
            case .manga, .comic, .oel, .other: return .paged
            }
        }
        // Not every source reports dimensions.
        if let first = pages.first, let h = first.height, let w = first.width, w > 0 {
            return Double(h) / Double(w) > 2.0 ? .webtoon : .paged
        }
        return .paged
    }

    var resolvedDirection: ReadingDirection {
        if direction != .auto { return direction }
        return mangaType == .manga ? .rtl : .ltr
    }

    private let source: MangaSource
    private let readingRepo: ReadingRepository
    private let pageRepo: PageRepository
    private let settingsService: SettingsService
    private let tracker: ReadingTracker
    let chaptersInBook: [ChapterRecord]
    private let prefetcher = PagePrefetcher()

    /// Per-manga overrides don't change while the reader is open; read once.
    private var didLoadOverrides = false
    /// Owned so chapter swaps can cancel it before it writes the wrong chapter's pages.
    private var refreshTask: Task<Void, Never>?
    /// Cancelled when the reader closes.
    private var swapTask: Task<Void, Never>?
    /// Only the newest swap clears `isSwappingChapter`.
    private var swapToken: UUID?
    /// Earliest next retry for a failed adjacent-chapter preload.
    private var nextPreloadRetryAt: Date?
    private var prevPreloadRetryAt: Date?

    /// Full page lists of the adjacent chapters, filled by `prefetchNextChapterIfNeeded()` past 70%;
    /// the readers show them as the swipe target with no loading placeholder.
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

    /// Writes the bookmark and session now, so a quick page turn followed by Close keeps the last position.
    func flushReading() {
        tracker.flush()
    }

    /// Where the reader is in the open chapter, or `nil` before content loads.
    private var currentPosition: ReadingPosition? {
        if isNovelMode { return .scroll(novelScrollProgress) }
        guard !pages.isEmpty else { return nil }
        return .page(index: currentPageIndex, count: pages.count)
    }

    var isNovelMode: Bool { chapterHTML != nil }

    /// Scroll position through the current novel chapter (0…1).
    @Published private(set) var novelScrollProgress: Float = 0

    /// Rendered page / cell width as a fraction of viewport width; persisted per manga.
    @Published var contentWidthScale: Float = 1.0

    func reportNovelScrollProgress(_ value: Float) {
        let clamped = max(0, min(1, value))
        guard abs(novelScrollProgress - clamped) >= 0.005 || clamped >= ReadingPosition.textCompletionThreshold else { return }
        novelScrollProgress = clamped
        tracker.update(.scroll(clamped))
    }

    func load() async {
        // Rapid prev/next taps cancel the parent Task; also bail if `chapterID` drifts mid-load.
        let requestedID = chapterID

        if !didLoadOverrides {
            didLoadOverrides = true
            await loadOverrides()
        }
        if Task.isCancelled || requestedID != chapterID { return }

        // Text first: the page cache can hold stale image rows for a chapter rerouted to text.
        do {
            if let html = try await source.chapterText(chapterID: requestedID), !html.isEmpty {
                if Task.isCancelled || requestedID != chapterID { return }
                await applyNovelChapter(html, chapterID: requestedID)
                return
            }
        } catch {
            // Image sources don't implement it; must not block the image path.
            readerLog.debug("chapterText unavailable: \(error.localizedDescription, privacy: .public)")
        }
        if Task.isCancelled || requestedID != chapterID { return }

        // Cache-first for image pages, refreshed in the background.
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

        await refreshPages(requestedID: requestedID)
        if Task.isCancelled || requestedID != chapterID { return }
        prefetchAroundCurrent()
        prefetchNextChapterIfNeeded()
    }

    func reload() async {
        loadError = nil
        await load()
    }

    private func applyNovelChapter(_ html: String, chapterID: String) async {
        // Read the bookmark before publishing the HTML: the novel view restores scroll
        // from `novelScrollProgress` on its first render.
        let saved = await savedProgress(chapterID: chapterID)
        guard !Task.isCancelled, chapterID == self.chapterID else { return }
        if let saved, (0...100).contains(saved.pageIndex) {
            novelScrollProgress = Float(saved.pageIndex) / 100
        } else {
            // No bookmark, or a stale image-page index: start from the top.
            novelScrollProgress = 0
        }
        chapterHTML = html
        reportOpeningPosition()
    }

    /// Re-fetches page URLs and updates state if they differ from the cache; network failure keeps
    /// existing `pages`. The result is dropped if `chapterID` moved on from `requestedID`.
    private func refreshPages(requestedID: String) async {
        do {
            let fresh = try await source.pages(chapterID: requestedID)
            if Task.isCancelled { return }
            do { try await pageRepo.upsert(fresh) }
            catch { readerLog.error("page cache write failed: \(error.localizedDescription, privacy: .public)") }
            guard requestedID == self.chapterID else { return }
            guard !fresh.isEmpty else {
                // Zero pages (paywalled, broken parser) must surface as an error so Retry is offered.
                if pages.isEmpty { loadError = String(localized: "This chapter has no pages") }
                return
            }
            if !pagesEqual(self.pages, fresh) {
                self.pages = fresh
                // Re-uploaded chapters can shrink; clamp before observers read the index.
                clampCurrentPageIndex()
                await restoreSavedPosition()
            }
            loadError = nil
        } catch is CancellationError {
            return
        } catch let err as URLError where err.code == .cancelled {
            return
        } catch let err as SourceError {
            guard requestedID == self.chapterID else { return }
            // The failure screen shows why (e.g. "Early-access chapter — free after …").
            if self.pages.isEmpty { loadError = err.localizedDescription }
        } catch {
            guard requestedID == self.chapterID else { return }
            if self.pages.isEmpty { loadError = error.localizedDescription }
        }
    }

    /// Distinguishes "no rows in cache" from "the DB read failed".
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

    /// Cells and prefetchers must both use this so the Nuke cache key stays identical.
    func webtoonRequestSize(widthPixels: CGFloat, at index: Int) -> CGSize {
        guard let page = pages[safe: index] else {
            return CGSize(width: widthPixels, height: widthPixels * 4)
        }
        return webtoonImageSize(for: page, measured: pageDimensions[index], widthPixels: widthPixels)
    }

    /// Cheap and idempotent; safe on every page change.
    func prefetchAroundCurrent() {
        // A zero viewport builds `Resize` processors the cell never matches (wrong cache key,
        // every page fetched twice). The VC calls this again once it knows the size.
        guard viewportPixels != .zero else { return }
        let ahead = 3, behind = 1
        let lo = max(0, currentPageIndex - behind)
        let hi = min(pages.count - 1, currentPageIndex + ahead)
        guard lo <= hi else { return }
        if resolvedMode == .webtoon {
            // Per-panel sizes, matching each cell's request.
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

    /// Stores the full page lists (not just warm cache) so the readers can show the adjacent
    /// chapter's first page as the swipe target; the context swap happens after the gesture lands.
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
            // First 3 pages, so the swipe target renders from cache.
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
                // Drop if the user already swapped past this chapter.
                let isNext = slot == \.preloadedNextPages
                let expectedID = isNext ? self.preloadedNextChapterID : self.preloadedPrevChapterID
                guard expectedID == chapterID else { return }
                if loaded.isEmpty {
                    // Clearing the marker makes a failed preload retryable; the cooldown spares a dead network.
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

    private func nextChapter() -> ChapterRecord? { chapter(after: chapterID) }

    /// First unpaid chapter after `id`: the list is sorted descending, so "after" is a smaller index.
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

    func nextChapterRecord() -> ChapterRecord? { nextChapter() }
    func previousChapterRecord() -> ChapterRecord? { previousChapter() }

    /// Language the source tagged the open chapter with, such as "ru".
    var chapterLanguage: String? { chaptersInBook.first(where: { $0.id == chapterID })?.language }
    var hasPreviousChapter: Bool { previousChapter() != nil }

    /// Takes the preloaded pages when there are any, so the screen never goes blank.
    func goToNextChapter() async {
        guard !isSwappingChapter, let next = nextChapter() else { return }
        await swapChapter(toID: next.id)
    }

    func goToPreviousChapter() async {
        guard !isSwappingChapter, let prev = previousChapter() else { return }
        await swapChapter(toID: prev.id)
    }

    func openChapter(id: String) async {
        guard !isSwappingChapter, id != chapterID,
              let chapter = chaptersInBook.first(where: { $0.id == id }),
              !chapter.isPaid else { return }
        await beginChapterSwap(to: chapter)
    }

    /// Holds `isSwappingChapter` for the whole load so extra taps don't skip a chapter.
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

    /// A load or swap finishing after dismissal would only burn traffic.
    func cancelPendingWork() {
        refreshTask?.cancel()
        refreshTask = nil
        swapTask?.cancel()
        swapTask = nil
        prefetcher.stopAll()
    }

    private func loadChapter(_ chapter: ChapterRecord) async {
        // A newer rapid tap may have cancelled this swap before it ran.
        if Task.isCancelled { return }

        // Reset synchronously, before any await, so observers see a consistent
        // "transitioning" snapshot (new chapterID, cleared pages/HTML).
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

    /// Unlike `loadChapter`, swaps the preloaded list in without clearing `pages`, so the
    /// swipe target stays on screen. Falls back to a full load if the preload didn't run.
    func swapChapter(toID newChapterID: String, startingPageIndex: Int = 0) async {
        guard !isSwappingChapter,
              newChapterID != chapterID,
              let chapter = chaptersInBook.first(where: { $0.id == newChapterID }) else { return }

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

    /// The webtoon reader shows adjacent chapters in one strip and calls this when scrolling
    /// crosses into another one, so nothing on screen reloads.
    func enterDisplayedChapter(id: String, pages loaded: [PageDTO], pageIndex: Int, dimensions: [Int: CGSize]) {
        guard !isSwappingChapter, id != chapterID, !loaded.isEmpty,
              let chapter = chaptersInBook.first(where: { $0.id == id }) else { return }
        adoptChapter(chapter, pages: loaded, landing: pageIndex, dimensions: dimensions)
    }

    private func adoptChapter(_ chapter: ChapterRecord, pages preloaded: [PageDTO], landing startingPageIndex: Int, dimensions: [Int: CGSize]) {
        // Crossing into the next chapter finishes the one being left; going back keeps its position.
        refreshTask?.cancel()
        refreshTask = nil
        tracker.switchChapter(to: chapter.id, forward: isForward(chapter.id))

        // `chapterID` and `currentPageIndex` move first so `$pages` observers see the new
        // chapter and landing index (else webtoon records the old offset against the new chapter).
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

    /// The list is sorted descending, so "after" the open chapter is a smaller index.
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

    /// Per-manga, so any chapter of the title opens in the same layout.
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

/// Webtoon panel request size: cell width in pixels, height from the panel's aspect ratio
/// (fallback and cap: 4× width). Outside the view model so any isolation domain can call it.
private func makeWebtoonRequestSize(for page: PageDTO, widthPixels: CGFloat) -> CGSize {
    webtoonImageSize(for: page, measured: nil, widthPixels: widthPixels)
}

/// Same, preferring the aspect ratio measured on screen.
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
