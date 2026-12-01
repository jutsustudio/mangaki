import UIKit
import Nuke
import Combine

/// Vertical strip reader. Adjacent chapters are laid out one after another
/// (one collection-view section each), so reading past the last panel flows
/// straight into the next chapter; the view model's current chapter follows
/// whichever chapter is under the middle of the screen.
final class WebtoonReaderViewController: UICollectionViewController, PageNavigating, UICollectionViewDataSourcePrefetching, UICollectionViewDelegateFlowLayout {
    var onPageChange: (() -> Void)?
    private let viewModel: ReaderViewModel
    private let prefetcher: ImagePrefetcher
    private var invalidateTask: Task<Void, Never>?
    private var observers = Set<AnyCancellable>()
    /// True while we're driving a scroll programmatically (e.g. from the
    /// bottom slider). Suppresses `scrollViewDidScroll` echoing the change
    /// back to the view model.
    private var isProgrammaticScroll = false
    /// Guards against re-entrant chapter loads while a full (non-seamless)
    /// load is replacing the strip.
    private var isAdvancingChapter = false

    /// One chapter in the strip.
    private struct Segment {
        let chapterID: String
        let title: String
        var pages: [PageDTO]
        /// Measured page aspect ratios (width 1), by page index.
        var sizes: [Int: CGSize]
    }
    // note: segments are never trimmed while the reader is open; page lists
    // are small and images live in Nuke's bounded cache. Trim from the top
    // with an offset correction if very long sessions show memory pressure.
    private var segments: [Segment] = []
    /// Chapter the strip last synced to. A view-model chapter change that
    /// the strip did not cause itself (first load, chapter list, toolbar)
    /// rebuilds the strip around the new chapter.
    private var stripChapterID: String?

    private static let separatorHeight: CGFloat = 72
    private static let endFooterHeight: CGFloat = 160
    /// How far past the top (previous chapter) or the bottom (next chapter
    /// not loaded yet) a pull has to go to load the chapter the slow way.
    private static let pullThreshold: CGFloat = 90

    init(viewModel: ReaderViewModel) {
        self.viewModel = viewModel
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = .zero
        self.prefetcher = ImagePrefetcher(
            pipeline: AppDependencies.shared.imageLoader.pipeline,
            destination: .memoryCache
        )
        super.init(collectionViewLayout: layout)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.register(WebtoonPageCell.self, forCellWithReuseIdentifier: WebtoonPageCell.reuseID)
        for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
            collectionView.register(ChapterSeparatorView.self, forSupplementaryViewOfKind: kind, withReuseIdentifier: ChapterSeparatorView.reuseID)
        }
        collectionView.prefetchDataSource = self
        collectionView.delegate = self

        if !viewModel.pages.isEmpty {
            segments = [currentChapterSegment()]
            stripChapterID = viewModel.chapterID
        }

        // `@Published` emits in `willSet`: synchronously, `viewModel.pages`
        // still holds the old list, so `reloadData` saw the old count and
        // `scrollToItem` aborted the app on an index past it. Hopping to the
        // next main-queue turn runs this after the assignment.
        viewModel.$pages
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWithViewModel() }
            .store(in: &observers)

        viewModel.$preloadedNextPages
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.appendPreloadedNextChapter() }
            .store(in: &observers)

        // Slider / programmatic jumps change `currentPageIndex` — scroll the
        // strip to match. Guarded by `isProgrammaticScroll` so the scroll
        // delegate doesn't bounce the value back mid-animation.
        viewModel.$currentPageIndex
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] index in
                guard let self, !self.isProgrammaticScroll,
                      let section = self.currentSection else { return }
                guard self.pageAtReadingLine() != IndexPath(item: index, section: section) else { return }
                self.scrollTo(index: index)
            }
            .store(in: &observers)

        DispatchQueue.main.async { [weak self] in
            self?.scrollTo(index: self?.viewModel.currentPageIndex ?? 0)
        }
    }

    override func willMove(toParent parent: UIViewController?) {
        super.willMove(toParent: parent)
        // Detaching the old reader on a content-type / mode change is not
        // guaranteed to deliver `viewDidDisappear` before the VC is dropped;
        // stopping here guarantees no downloads outlive the reader.
        if parent == nil {
            prefetcher.stopPrefetching()
            invalidateTask?.cancel()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // The reader may be closed while a long chapter is still pulling
        // images; without this the prefetcher keeps downloading into memory.
        prefetcher.stopPrefetching()
        invalidateTask?.cancel()
    }

    // MARK: - Strip ↔ view model

    private var currentSection: Int? {
        segments.firstIndex { $0.chapterID == viewModel.chapterID }
    }

    private func currentChapterSegment() -> Segment {
        Segment(chapterID: viewModel.chapterID, title: viewModel.chapterTitle,
                pages: viewModel.pages, sizes: viewModel.pageDimensions)
    }

    private func syncWithViewModel() {
        let pages = viewModel.pages
        if viewModel.chapterID == stripChapterID, let section = currentSection, !pages.isEmpty {
            // The strip moved into this chapter itself, or a background
            // refresh brought new page URLs for it.
            guard !samePages(segments[section].pages, pages) else { return }
            segments[section].pages = pages
            isProgrammaticScroll = true
            collectionView.reloadSections([section])
            unlockProgrammaticScroll()
            return
        }

        // A jump (first load, chapter list, toolbar, slow-path load):
        // rebuild the strip around the new chapter.
        prefetcher.stopPrefetching()
        // Reloading with the old content offset would emit
        // `scrollViewDidScroll` with a stale page number, which used to mark
        // the freshly swapped-in chapter as read (M9).
        isProgrammaticScroll = true
        segments = pages.isEmpty ? [] : [currentChapterSegment()]
        stripChapterID = pages.isEmpty ? nil : viewModel.chapterID
        collectionView.reloadData()
        guard !pages.isEmpty else {
            collectionView.setContentOffset(.zero, animated: false)
            unlockProgrammaticScroll()
            return
        }
        collectionView.layoutIfNeeded()
        let index = min(max(0, viewModel.currentPageIndex), pages.count - 1)
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: false)
        unlockProgrammaticScroll()
        appendPreloadedNextChapter()
    }

    /// Put the preloaded next chapter under the current one once its page
    /// list is in, so scrolling simply carries on into it.
    private func appendPreloadedNextChapter() {
        guard let last = segments.last, last.chapterID == viewModel.chapterID,
              let next = viewModel.nextChapterRecord(),
              viewModel.preloadedNextChapterID == next.id,
              !viewModel.preloadedNextPages.isEmpty,
              !segments.contains(where: { $0.chapterID == next.id }) else { return }
        segments.append(Segment(chapterID: next.id, title: next.displayTitle,
                                pages: viewModel.preloadedNextPages, sizes: [:]))
        collectionView.insertSections([segments.count - 1])
    }

    private func samePages(_ a: [PageDTO], _ b: [PageDTO]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.remoteURL == $1.remoteURL }
    }

    private func recordSize(_ size: CGSize, chapterID: String, item: Int) {
        guard size.width > 0, size.height > 0,
              let section = segments.firstIndex(where: { $0.chapterID == chapterID }) else { return }
        let aspect = size.height / size.width
        if let existing = segments[section].sizes[item], abs(existing.height - aspect) <= 0.01 { return }
        segments[section].sizes[item] = CGSize(width: 1, height: aspect)
        // The view model prefetches the current chapter and must build the
        // same image requests as the cells.
        if chapterID == viewModel.chapterID { viewModel.setPageSize(size, at: item) }
        scheduleLayoutInvalidation()
    }

    private func scheduleLayoutInvalidation() {
        invalidateTask?.cancel()
        invalidateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)  // coalesce rapid updates
            guard !Task.isCancelled, let self else { return }
            self.collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    private func unlockProgrammaticScroll() {
        // Reset on the next runloop so subsequent user gestures register again.
        DispatchQueue.main.async { [weak self] in
            self?.isProgrammaticScroll = false
        }
    }

    // MARK: - Tap / key navigation

    func navigateNext() {
        guard let section = currentSection else { return }
        let next = viewModel.currentPageIndex + 1
        if next < segments[section].pages.count {
            viewModel.setCurrentPage(next)
        } else if section + 1 < segments.count {
            moveAcrossChapters(to: IndexPath(item: 0, section: section + 1))
        } else if viewModel.hasNextChapter, !isAdvancingChapter {
            loadAdjacentChapter(.next)
        }
    }

    func navigatePrevious() {
        guard let section = currentSection else { return }
        let prev = viewModel.currentPageIndex - 1
        if prev >= 0 {
            viewModel.setCurrentPage(prev)
        } else if section > 0 {
            let last = max(0, segments[section - 1].pages.count - 1)
            moveAcrossChapters(to: IndexPath(item: last, section: section - 1))
        } else if viewModel.hasPreviousChapter, !isAdvancingChapter {
            loadAdjacentChapter(.previous)
        }
    }

    /// Scroll into another chapter of the strip; `scrollViewDidScroll`
    /// then makes it the current chapter.
    private func moveAcrossChapters(to path: IndexPath) {
        collectionView.scrollToItem(at: path, at: .top, animated: false)
    }

    // MARK: - DataSource

    override func numberOfSections(in cv: UICollectionView) -> Int {
        segments.count
    }

    override func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        segments[safe: section]?.pages.count ?? 0
    }

    override func collectionView(_ cv: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = cv.dequeueReusableCell(withReuseIdentifier: WebtoonPageCell.reuseID, for: indexPath) as? WebtoonPageCell,
              let segment = segments[safe: indexPath.section],
              let page = segment.pages[safe: indexPath.item] else {
            return UICollectionViewCell()
        }
        let chapterID = segment.chapterID
        let item = indexPath.item
        cell.configure(page: page, requestSize: requestSize(at: indexPath)) { [weak self] size in
            Task { @MainActor in
                self?.recordSize(size, chapterID: chapterID, item: item)
            }
        }
        return cell
    }

    override func collectionView(_ cv: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        guard let view = cv.dequeueReusableSupplementaryView(
            ofKind: kind, withReuseIdentifier: ChapterSeparatorView.reuseID, for: indexPath
        ) as? ChapterSeparatorView, let segment = segments[safe: indexPath.section] else {
            return UICollectionReusableView()
        }
        if kind == UICollectionView.elementKindSectionHeader {
            view.configure(text: segment.title, loading: false)
        } else if viewModel.chapter(after: segment.chapterID) != nil {
            // The next chapter's page list is still on its way.
            view.configure(text: String(localized: "Loading next chapter…"), loading: true)
        } else {
            view.configure(text: String(localized: "This is the last available chapter"), loading: false)
        }
        return view
    }

    // MARK: - Style

    var isScrolling: Bool { collectionView.isDragging || collectionView.isDecelerating }

    func applyReaderStyle() {
        collectionView.backgroundColor = ReaderBackground.current.color
        guard let layout = collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let gap = CGFloat(max(0, UserDefaults.standard.double(forKey: AppSettings.readerWebtoonGap)))
        if layout.minimumLineSpacing != gap {
            layout.minimumLineSpacing = gap
            layout.invalidateLayout()
        }
    }

    // MARK: - Layout

    private var pageWidth: CGFloat {
        AdaptiveLayout.webtoonWidth(in: collectionView.bounds.width, traits: traitCollection)
            * CGFloat(viewModel.contentWidthScale)
    }

    /// Page heights follow the width, so rotating or resizing the window
    /// would leave the old offset on another page. Keep the point under the
    /// middle of the screen there instead.
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard let cv = collectionView,
              let path = cv.indexPathForItem(at: CGPoint(x: cv.bounds.midX, y: cv.bounds.midY))
                ?? cv.indexPathsForVisibleItems.min(),
              let frame = cv.layoutAttributesForItem(at: path)?.frame, frame.height > 0 else { return }
        let fraction = (cv.bounds.midY - frame.minY) / frame.height
        let oldWidth = pageWidth
        isProgrammaticScroll = true
        let restore = { [weak self] in
            guard let self, let cv = self.collectionView else { return }
            self.isProgrammaticScroll = true
            cv.collectionViewLayout.invalidateLayout()
            cv.layoutIfNeeded()
            guard let frame = cv.layoutAttributesForItem(at: path)?.frame else { return }
            let y = frame.minY + frame.height * fraction - cv.bounds.height / 2
            let bottom = max(0, cv.contentSize.height - cv.bounds.height)
            cv.setContentOffset(CGPoint(x: 0, y: min(max(0, y), bottom)), animated: false)
        }
        coordinator.animate(alongsideTransition: { _ in restore() }, completion: { [weak self] _ in
            restore()
            guard let self else { return }
            // Pages on screen were decoded for the narrower strip.
            if self.pageWidth > oldWidth {
                self.collectionView.reconfigureItems(at: self.collectionView.indexPathsForVisibleItems)
            }
            self.unlockProgrammaticScroll()
        })
    }

    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = pageWidth
        if let measured = segments[safe: indexPath.section]?.sizes[indexPath.item] {
            return CGSize(width: width, height: width * (measured.height / max(measured.width, 1)))
        }
        // Heuristic default — for webtoon mode, use long aspect
        let defaultAspect: CGFloat = (viewModel.mangaType == .manhwa || viewModel.mangaType == .manhua) ? 1.6 : 1.45
        return CGSize(width: width, height: width * defaultAspect)
    }

    /// Centre the (now potentially narrower) cells horizontally so the
    /// margins on a tablet split evenly left and right.
    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, insetForSectionAt section: Int) -> UIEdgeInsets {
        let sideInset = (cv.bounds.width - pageWidth) / 2
        return UIEdgeInsets(top: 0, left: sideInset, bottom: 0, right: sideInset)
    }

    /// A chapter title between chapters.
    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> CGSize {
        section == 0 ? .zero : CGSize(width: cv.bounds.width, height: Self.separatorHeight)
    }

    /// Under the last chapter of the strip: "loading next" or "last chapter".
    func collectionView(_ cv: UICollectionView, layout: UICollectionViewLayout, referenceSizeForFooterInSection section: Int) -> CGSize {
        section == segments.count - 1 ? CGSize(width: cv.bounds.width, height: Self.endFooterHeight) : .zero
    }

    // MARK: - Prefetch

    /// Width of a page cell in pixels. Prefetches and cells must build their
    /// `ImageRequest` from this exact value (plus `webtoonImageSize`) or
    /// Nuke stores the same page under two different cache keys.
    private func webtoonPixelWidth() -> CGFloat {
        let scale = view.window?.windowScene?.screen.scale ?? UIScreen.main.scale
        return pageWidth * scale
    }

    private func requestSize(at path: IndexPath) -> CGSize {
        let width = webtoonPixelWidth()
        guard let segment = segments[safe: path.section], let page = segment.pages[safe: path.item] else {
            return CGSize(width: width, height: width * 4)
        }
        return webtoonImageSize(for: page, measured: segment.sizes[path.item], widthPixels: width)
    }

    private func imageRequests(_ paths: [IndexPath]) -> [ImageRequest] {
        paths.compactMap { path in
            segments[safe: path.section]?.pages[safe: path.item]?
                .imageRequest(viewportPixels: requestSize(at: path))
        }
    }

    func collectionView(_ cv: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        prefetcher.startPrefetching(with: imageRequests(indexPaths))
    }

    func collectionView(_ cv: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        prefetcher.stopPrefetching(with: imageRequests(indexPaths))
    }

    // MARK: - Scroll → page index

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isProgrammaticScroll, let path = pageAtReadingLine(),
              let segment = segments[safe: path.section] else { return }
        if segment.chapterID != viewModel.chapterID {
            // Scrolled into a neighbouring chapter of the strip.
            stripChapterID = segment.chapterID
            viewModel.enterDisplayedChapter(id: segment.chapterID, pages: segment.pages,
                                            pageIndex: path.item, dimensions: segment.sizes)
            onPageChange?()
            return
        }
        if path.item != viewModel.currentPageIndex {
            viewModel.setCurrentPage(path.item)
            onPageChange?()
        }
    }

    /// Page under the middle of the screen. At the very bottom it is the
    /// last page: the final panel is often shorter than half a screen, so
    /// its centre never reaches the middle and the chapter would never count
    /// as finished. `nil` while the middle is on a chapter separator.
    private func pageAtReadingLine() -> IndexPath? {
        let cv = collectionView!
        guard let lastSection = segments.indices.last else { return nil }
        let atBottom = cv.contentSize.height > cv.bounds.height
            && cv.contentOffset.y + cv.bounds.height >= cv.contentSize.height - 2
        if atBottom {
            let lastItem = segments[lastSection].pages.count - 1
            return lastItem >= 0 ? IndexPath(item: lastItem, section: lastSection) : nil
        }
        let point = CGPoint(x: cv.bounds.midX, y: cv.contentOffset.y + cv.bounds.height / 2)
        return cv.indexPathForItem(at: point)
    }

    override func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard !isAdvancingChapter, !segments.isEmpty else { return }
        // Fallbacks for when there is nothing more in the strip: pulling
        // past the top opens the previous chapter, pulling past the bottom
        // loads the next one if its preload has not arrived (or failed).
        let bottomEdge = max(scrollView.contentSize.height - scrollView.bounds.height, 0)
        if currentSection == segments.count - 1, viewModel.hasNextChapter,
           scrollView.contentOffset.y - bottomEdge >= Self.pullThreshold {
            loadAdjacentChapter(.next)
        } else if currentSection == 0, viewModel.hasPreviousChapter,
                  scrollView.contentOffset.y <= -Self.pullThreshold {
            loadAdjacentChapter(.previous)
        }
    }

    private enum SwapDirection { case next, previous }

    /// Loads an adjacent chapter that is not in the strip yet; the strip is
    /// then rebuilt around it.
    private func loadAdjacentChapter(_ direction: SwapDirection) {
        isAdvancingChapter = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch direction {
            case .next:
                if let next = self.viewModel.nextChapterRecord() {
                    if !self.viewModel.preloadedNextPages.isEmpty {
                        await self.viewModel.swapChapter(toID: next.id, startingPageIndex: 0)
                    } else {
                        await self.viewModel.goToNextChapter()
                    }
                }
            case .previous:
                if let prev = self.viewModel.previousChapterRecord() {
                    if !self.viewModel.preloadedPrevPages.isEmpty {
                        // Land on the LAST page of the previous chapter —
                        // pulling up continues "from where it ended".
                        let lastIdx = max(0, self.viewModel.preloadedPrevPages.count - 1)
                        await self.viewModel.swapChapter(toID: prev.id, startingPageIndex: lastIdx)
                    } else {
                        await self.viewModel.goToPreviousChapter()
                    }
                }
            }
            // Reset on next runloop after the pages observer fires reload.
            DispatchQueue.main.async { [weak self] in
                self?.isAdvancingChapter = false
            }
        }
    }

    private func scrollTo(index: Int) {
        // Bound by what the collection view has loaded, not the model: right
        // after a page swap the model is ahead until `reloadData` runs.
        guard let section = currentSection, index >= 0,
              index < collectionView.numberOfItems(inSection: section) else { return }
        isProgrammaticScroll = true
        collectionView.scrollToItem(at: IndexPath(item: index, section: section), at: .top, animated: false)
        unlockProgrammaticScroll()
    }
}

final class WebtoonPageCell: UICollectionViewCell {
    static let reuseID = "WebtoonPageCell"
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var task: ImageTask?
    /// Page this cell currently represents. The completion of a cancelled
    /// request can still fire after reuse; comparing IDs keeps the previous
    /// page's image from flashing over the new one.
    private var pageID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)

        spinner.color = .brandText.withAlphaComponent(0.5)
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(spinner)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(page: PageDTO, requestSize: CGSize, onSizeKnown: @escaping (CGSize) -> Void) {
        task?.cancel()
        task = nil
        pageID = page.id
        imageView.image = nil
        guard let request = page.imageRequest(viewportPixels: requestSize) else {
            spinner.stopAnimating()
            return
        }
        spinner.startAnimating()
        let requestedPageID = page.id
        task = AppDependencies.shared.imageLoader.pipeline.loadImage(with: request) { [weak self] result in
            guard let self, self.pageID == requestedPageID else { return }
            self.spinner.stopAnimating()
            if case .success(let response) = result {
                self.imageView.image = response.image
                onSizeKnown(response.image.size)
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        task = nil
        pageID = nil
        imageView.image = nil
        spinner.stopAnimating()
    }
}

/// Quiet label between chapters of the strip (the next chapter's title) and
/// under its end ("loading next chapter" or "last chapter").
final class ChapterSeparatorView: UICollectionReusableView {
    static let reuseID = "ChapterSeparatorView"
    private let label = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textAlignment = .center
        label.numberOfLines = 2
        spinner.hidesWhenStopped = true

        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            // Upper part, so the page-number badge never covers it.
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, loading: Bool) {
        let color: UIColor = ReaderBackground.current == .white ? .black : .white
        label.textColor = color.withAlphaComponent(0.55)
        spinner.color = color.withAlphaComponent(0.55)
        label.text = text
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
    }
}
