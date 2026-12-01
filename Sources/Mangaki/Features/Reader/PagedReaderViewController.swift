import UIKit
import Combine

final class PagedReaderViewController: UIPageViewController, PageNavigating {
    var onPageChange: (() -> Void)?
    private let viewModel: ReaderViewModel
    private var pagesObserver: AnyCancellable?
    private var pageIndexObserver: AnyCancellable?
    /// Pages currently visible — guards against the observer echoing back
    /// when WE drove the change via setViewControllers.
    private(set) var visibleSpread: ClosedRange<Int> = 0...0
    /// Two facing pages at a time, as decided at the last layout.
    private var usesSpreads = false
    /// Pages found to be wider than tall; a drawn double page stands alone.
    private var widePageIDs = Set<String>()
    private var isTransitioning = false

    init(viewModel: ReaderViewModel) {
        self.viewModel = viewModel
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal, options: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ReaderBackground.current.color
        dataSource = self
        delegate = self
        showCurrentPage(animated: false)

        // Reload current page VC if background refresh updates pages —
        // otherwise we'd keep showing the stale cached URL. Suppress during
        // chapter swaps: the swipe gesture already landed on the right
        // image and recreating the VC would force a re-fetch + brief flash.
        // `@Published` emits in `willSet`; hop a turn so `showCurrentPage`
        // reads the new list rather than the one being replaced.
        pagesObserver = viewModel.$pages
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pages in
                guard let self else { return }
                guard !self.isAdvancingChapter, !pages.isEmpty else { return }
                self.showCurrentPage(animated: false)
            }

        // Slider / programmatic jumps update `currentPageIndex` — sync the
        // page VC to match. Skip echoes from our own swipe-driven updates.
        pageIndexObserver = viewModel.$currentPageIndex
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] index in
                guard let self else { return }
                guard !self.visibleSpread.contains(index) else { return }
                self.jumpTo(index: index)
            }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let spreads = AdaptiveLayout.showsSpreads(in: view.bounds.size, traits: traitCollection)
        guard spreads != usesSpreads else { return }
        usesSpreads = spreads
        guard !isAdvancingChapter else { return }
        // Leaving a spread, stay on its first page so none is skipped.
        show(spread(containing: spreads ? viewModel.currentPageIndex : visibleSpread.lowerBound))
    }

    private func jumpTo(index: Int) {
        guard index >= 0, index < viewModel.pages.count else { return }
        let target = spread(containing: index)
        let direction: UIPageViewController.NavigationDirection =
            index > visibleSpread.upperBound ? .forward : .reverse
        visibleSpread = target
        setViewControllers([makePageVC(target)], direction: direction, animated: false)
    }

    private func showCurrentPage(animated: Bool) {
        // The page list can shrink under us (background refresh of a
        // re-uploaded chapter) — never build a VC for an out-of-range index.
        show(spread(containing: viewModel.currentPageIndex), animated: animated)
    }

    private func show(_ target: ClosedRange<Int>, animated: Bool = false) {
        visibleSpread = target
        setViewControllers([makePageVC(target)], direction: .forward, animated: animated)
        if target.upperBound != viewModel.currentPageIndex { viewModel.setCurrentPage(target.upperBound) }
        onPageChange?()
    }

    // MARK: - Spreads

    /// May share the screen with a facing page.
    private func canPair(_ index: Int, in pages: [PageDTO]) -> Bool {
        guard index > 0, let page = pages[safe: index] else { return false }
        if let width = page.width, let height = page.height, width > height { return false }
        return !widePageIDs.contains(page.id)
    }

    private func pair(_ index: Int, in pages: [PageDTO]) -> ClosedRange<Int>? {
        usesSpreads && canPair(index, in: pages) && canPair(index + 1, in: pages)
            ? index...(index + 1) : nil
    }

    private func spread(startingAt index: Int, in pages: [PageDTO]) -> ClosedRange<Int> {
        pair(index, in: pages) ?? index...index
    }

    private func spread(endingAt index: Int, in pages: [PageDTO]) -> ClosedRange<Int> {
        pair(index - 1, in: pages) ?? index...index
    }

    /// The opening page stands alone like a cover, the rest pair up from it.
    private func spread(containing index: Int, in pages: [PageDTO]) -> ClosedRange<Int> {
        guard !pages.isEmpty else { return 0...0 }
        let index = max(0, min(index, pages.count - 1))
        var current = spread(startingAt: 0, in: pages)
        while current.upperBound < index {
            current = spread(startingAt: current.upperBound + 1, in: pages)
        }
        return current
    }

    private func spread(containing index: Int) -> ClosedRange<Int> {
        spread(containing: index, in: viewModel.pages)
    }

    private func makePageVC(_ spread: ClosedRange<Int>, in pages: [PageDTO]? = nil) -> PageContentViewController {
        let list = pages ?? viewModel.pages
        let vc = PageContentViewController(
            pages: spread.compactMap { list[safe: $0] }, index: spread.lowerBound,
            rightToLeft: isRTL, contentWidthScale: viewModel.contentWidthScale
        )
        vc.onImageSize = { [weak self] page, size in self?.noteSize(size, of: page) }
        return vc
    }

    /// Most sources do not report page sizes, so a wide page shows itself
    /// only once loaded. Split the pair it landed in.
    private func noteSize(_ size: CGSize, of page: PageDTO) {
        guard size.width > size.height, widePageIDs.insert(page.id).inserted, usesSpreads else { return }
        splitWidePages()
    }

    private func splitWidePages() {
        guard !isTransitioning, !isAdvancingChapter,
              let current = viewControllers?.first as? PageContentViewController else { return }
        let hasWide = current.pages.count > 1 && current.pages.contains { widePageIDs.contains($0.id) }
        if hasWide {
            let first = current.index
            show(first...first)
        } else {
            // Setting the same controller drops the neighbours it cached.
            setViewControllers([current], direction: .forward, animated: false)
        }
    }

    func navigateNext() {
        let next = visibleSpread.upperBound + 1
        if next < viewModel.pages.count {
            turn(to: spread(startingAt: next, in: viewModel.pages), direction: isRTL ? .reverse : .forward)
        } else if viewModel.nextChapterRecord() != nil, !isAdvancingChapter {
            // Seamless transition — render the preloaded first page of the
            // next chapter as the navigation target, then atomically swap
            // VM context once it lands. No "Next chapter…" placeholder.
            advanceToAdjacentChapter(.next)
        }
    }

    func navigatePrevious() {
        let prev = visibleSpread.lowerBound - 1
        if prev >= 0 {
            turn(to: spread(endingAt: prev, in: viewModel.pages), direction: isRTL ? .forward : .reverse)
        } else if viewModel.previousChapterRecord() != nil, !isAdvancingChapter {
            advanceToAdjacentChapter(.previous)
        }
    }

    private func turn(to target: ClosedRange<Int>, direction: UIPageViewController.NavigationDirection) {
        isTransitioning = true
        setViewControllers([makePageVC(target)], direction: direction, animated: true) { [weak self] _ in
            guard let self else { return }
            self.isTransitioning = false
            self.visibleSpread = target
            self.viewModel.setCurrentPage(target.upperBound)
            self.onPageChange?()
            self.splitWidePagesIfNeeded()
        }
    }

    private func splitWidePagesIfNeeded() {
        guard usesSpreads, let current = viewControllers?.first as? PageContentViewController,
              current.pages.count > 1, current.pages.contains(where: { widePageIDs.contains($0.id) }) else { return }
        splitWidePages()
    }

    func applyReaderStyle() {
        view.backgroundColor = ReaderBackground.current.color
    }

    private enum AdjacentDirection { case next, previous }

    private func advanceToAdjacentChapter(_ direction: AdjacentDirection) {
        isAdvancingChapter = true
        let preloaded: [PageDTO]
        let chapterID: String
        let landing: ClosedRange<Int>
        let animationDirection: UIPageViewController.NavigationDirection
        switch direction {
        case .next:
            guard let next = viewModel.nextChapterRecord() else { isAdvancingChapter = false; return }
            preloaded = viewModel.preloadedNextPages
            chapterID = next.id
            landing = spread(containing: 0, in: preloaded)
            animationDirection = isRTL ? .reverse : .forward
        case .previous:
            guard let prev = viewModel.previousChapterRecord() else { isAdvancingChapter = false; return }
            preloaded = viewModel.preloadedPrevPages
            chapterID = prev.id
            // Land on the LAST page of the previous chapter — that's the
            // natural continuation when reading backwards.
            landing = spread(containing: preloaded.count - 1, in: preloaded)
            animationDirection = isRTL ? .forward : .reverse
        }

        if !preloaded.isEmpty {
            let vc = makePageVC(landing, in: preloaded)
            setViewControllers([vc], direction: animationDirection, animated: true) { [weak self] _ in
                guard let self else { return }
                self.visibleSpread = landing
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.viewModel.swapChapter(toID: chapterID, startingPageIndex: landing.upperBound)
                    self.onPageChange?()
                    self.isAdvancingChapter = false
                }
            }
        } else {
            // Preload didn't run (user jumped straight to last page) — slow
            // path: full load.
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch direction {
                case .next:     await self.viewModel.goToNextChapter()
                case .previous: await self.viewModel.goToPreviousChapter()
                }
                self.isAdvancingChapter = false
            }
        }
    }

    /// Re-entrancy guard for chapter swaps — tap-to-advance can fire
    /// faster than `goToNextChapter` completes; ignore taps in that window.
    private var isAdvancingChapter = false
}

extension PagedReaderViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    /// For RTL (Japanese manga), visually swap before/after so swiping right
    /// goes backwards in reading order and swiping left advances — same
    /// behaviour native Japanese readers expect.
    private var isRTL: Bool { viewModel.resolvedDirection == .rtl }

    private func neighbour(of current: PageContentViewController, forward: Bool) -> ClosedRange<Int>? {
        let pages = viewModel.pages
        if forward {
            let next = current.spread.upperBound + 1
            return next < pages.count ? spread(startingAt: next, in: pages) : nil
        }
        let previous = current.spread.lowerBound - 1
        return previous >= 0 && previous < pages.count ? spread(endingAt: previous, in: pages) : nil
    }

    func pageViewController(_ pvc: UIPageViewController, willTransitionTo pending: [UIViewController]) {
        isTransitioning = true
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        // If user landed on the End sentinel, let them swipe back to the
        // last real page of the current chapter. In LTR that's via the
        // `before` side (reading-backward).
        if vc is EndOfMangaViewController {
            if !isRTL, let last = viewModel.pages.indices.last {
                return makePageVC(spread(containing: last))
            }
            return nil
        }
        guard let current = vc as? PageContentViewController else { return nil }
        // In reading order, "before" is the previous page or — at index 0 —
        // the **last** page of the previous chapter. For RTL the visual
        // direction inverts so we look at the next chapter instead.
        if let target = neighbour(of: current, forward: isRTL) { return makePageVC(target) }
        let adjacentPages = isRTL ? viewModel.preloadedNextPages : viewModel.preloadedPrevPages
        if !adjacentPages.isEmpty {
            // Crossing onto a real adjacent chapter.
            let edgeIndex = isRTL ? 0 : adjacentPages.count - 1
            return makePageVC(spread(containing: edgeIndex, in: adjacentPages), in: adjacentPages)
        }
        // No adjacent chapter — on the reading-forward side, surface the
        // "End of available chapters" sentinel so the swipe gives a clear
        // terminal state instead of bouncing into the previous page.
        // In RTL, the LEFT (`before`) side is reading-forward; in LTR, the
        // LEFT side is reading-backward (no sentinel).
        if isRTL, viewModel.nextChapterRecord() == nil {
            return EndOfMangaViewController()
        }
        return nil
    }
    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        // Mirror of the `before` handler — let user swipe back from the
        // End sentinel in RTL mode (where `after` is reading-backward).
        if vc is EndOfMangaViewController {
            if isRTL, let last = viewModel.pages.indices.last {
                return makePageVC(spread(containing: last))
            }
            return nil
        }
        guard let current = vc as? PageContentViewController else { return nil }
        if let target = neighbour(of: current, forward: !isRTL) { return makePageVC(target) }
        let adjacentPages = isRTL ? viewModel.preloadedPrevPages : viewModel.preloadedNextPages
        if !adjacentPages.isEmpty {
            let edgeIndex = isRTL ? adjacentPages.count - 1 : 0
            return makePageVC(spread(containing: edgeIndex, in: adjacentPages), in: adjacentPages)
        }
        // Reading-forward side in LTR — show the End sentinel.
        if !isRTL, viewModel.nextChapterRecord() == nil {
            return EndOfMangaViewController()
        }
        return nil
    }
    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted: Bool) {
        isTransitioning = false
        defer { splitWidePagesIfNeeded() }
        guard finished, transitionCompleted,
              let current = pvc.viewControllers?.first as? PageContentViewController,
              let page = current.pages.first else { return }

        // Same chapter — ordinary page change.
        if page.chapterID == viewModel.chapterID {
            visibleSpread = current.spread
            viewModel.setCurrentPage(current.spread.upperBound)
            onPageChange?()
            return
        }

        // Crossed a chapter boundary — atomic swap, no UI flash.
        guard !isAdvancingChapter else { return }
        isAdvancingChapter = true
        let targetChapterID = page.chapterID
        let targetIndex = current.spread.upperBound
        visibleSpread = current.spread
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.viewModel.swapChapter(toID: targetChapterID, startingPageIndex: targetIndex)
            self.onPageChange?()
            self.isAdvancingChapter = false
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Terminal sentinel page surfaced by the dataSource at the very end of a
/// manga's reading flow (last page of the last available chapter, on the
/// reading-forward side). Without it, swiping past the last page bounces
/// back into the previous frame — which reads as the chapter playing in
/// reverse to anyone who doesn't expect bounce semantics.
final class EndOfMangaViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let icon = UIImageView(image: UIImage(systemName: "book.closed.fill"))
        icon.tintColor = .white.withAlphaComponent(0.55)
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true
        icon.widthAnchor.constraint(equalToConstant: 56).isActive = true

        let title = UILabel()
        title.text = String(localized: "End of available chapters")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white

        let subtitle = UILabel()
        subtitle.text = String(localized: "Pull-to-refresh in Updates to check for new chapters.")
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .white.withAlphaComponent(0.55)
        subtitle.numberOfLines = 0
        subtitle.textAlignment = .center

        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(subtitle)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])
    }
}
