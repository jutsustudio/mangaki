import UIKit
import SwiftUI
import Combine

final class ReaderViewController: UIViewController {
    private let viewModel: ReaderViewModel
    private var modeContainer: UIViewController?

    private let topBar = ReaderToolbar(position: .top)
    private let bottomBar = ReaderToolbar(position: .bottom)
    private let pageNumberLabel = PaddedLabel()
    private let loadingIndicator = UIActivityIndicatorView(style: .large)

    private var isChromeVisible = false
    private var observers: [AnyCancellable] = []
    private var failureView: UIView?
    private var loadTask: Task<Void, Never>?
    /// Set when the touch that ends in a tap landed on a moving scroll view:
    /// that tap only stops the fling and must not open the chrome or turn
    /// a page.
    private var tapStoppedScroll = false
    private var backgroundObserver: NSObjectProtocol?

    init(viewModel: ReaderViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { !isChromeVisible }
    override var prefersHomeIndicatorAutoHidden: Bool { !isChromeVisible }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ReaderBackground.current.color

        setupToolbars()
        setupPageNumber()
        setupGestures()
        setupLoadingIndicator()
        setupDimOverlay()
        setupObservers()
        observeBackgrounding()

        applyDim()
        applyKeepScreenOn()
        applyReaderStyle()
        startLoad()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyKeepScreenOn()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Push viewport size to the VM so the prefetcher can build
        // `ImageRequest`s with the same `Resize` processors the visible
        // cell uses (matching cache key → prefetched bytes get reused).
        let scale = view.window?.windowScene?.screen.scale ?? UIScreen.main.scale
        let pixels = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        if pixels.width > 0, pixels.height > 0 {
            let changed = viewModel.viewportPixels != pixels
            viewModel.viewportPixels = pixels
            viewModel.webtoonViewportPixelWidth =
                AdaptiveLayout.webtoonWidth(in: view.bounds.width, traits: traitCollection) * scale
            // `load()` runs before the first layout, so its prefetch was skipped
            // for want of a viewport. Run it now that the size is known —
            // otherwise the opening pages are fetched twice, once cold. Same
            // when the window resizes (rotation / split view).
            if changed { viewModel.prefetchAroundCurrent() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // `viewWillDisappear` also fires when another controller covers the
        // reader; saving there too is harmless (identical writes are skipped).
        viewModel.flushReading()
        if isBeingDismissed
            || presentingViewController?.isBeingDismissed == true
            || parent?.isBeingDismissed == true {
            loadTask?.cancel()
            viewModel.cancelPendingWork()
            stopObserving()
        }
        if UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        appliedKeepScreenOn = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Fallback for dismissals that don't flip `isBeingDismissed` before
        // `viewWillDisappear` (SwiftUI fullScreenCover hosts the reader in a
        // container). Once the reader is out of the window it can't come back.
        if view.window == nil {
            loadTask?.cancel()
            viewModel.cancelPendingWork()
            viewModel.flushReading()
            stopObserving()
        }
    }

    /// The block-based defaults observer is retained by the notification
    /// centre; release it by hand when the reader goes away for good.
    private func stopObserving() {
        if let dimObserver {
            NotificationCenter.default.removeObserver(dimObserver)
            self.dimObserver = nil
        }
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
            self.backgroundObserver = nil
        }
    }

    /// The app can be killed from the background without the reader ever
    /// being dismissed — save the bookmark and the session on the way out.
    private func observeBackgrounding() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewModel.flushReading() }
        }
    }

    private func startLoad() {
        loadTask?.cancel()
        loadingIndicator.startAnimating()
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.viewModel.load()
            guard !Task.isCancelled else { return }
            self.loadingIndicator.stopAnimating()
            self.updateOverlayState()
            self.refreshFromViewModel()
        }
    }

    // MARK: - Observers

    /// Subscriptions live for the whole controller lifetime. They used to be
    /// re-created on every `viewDidLayoutSubviews` pass, which both leaked
    /// allocations and dropped mode changes that arrived mid-rebuild.
    private func setupObservers() {
        // Mode / direction toggles in the settings sheet rebuild the inner
        // reader so the change takes effect immediately, without dismissing.
        viewModel.$readingMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in self?.reinstallModeReader() }
            .store(in: &observers)
        viewModel.$direction
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in self?.reinstallModeReader() }
            .store(in: &observers)

        // Content-width slider triggers a rebuild of the inner reader —
        // PagedReader caches the scale at PageContentViewController init,
        // and WebtoonReader needs `invalidateLayout` to pick up the new
        // cell width. Rebuild covers both cheaply.
        viewModel.$contentWidthScale
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in self?.rebuildModeReader() }
            .store(in: &observers)

        viewModel.$chapterTitle
            .removeDuplicates()
            .sink { [weak self] _ in self?.refreshFromViewModel() }
            .store(in: &observers)

        viewModel.$isSwappingChapter
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshFromViewModel() }
            .store(in: &observers)

        // A chapter swap resets the page and the list without a scroll, so
        // the counter kept the old chapter's "5 / 5". Deferred a tick because
        // `@Published` emits before the value is stored.
        Publishers.CombineLatest(viewModel.$currentPageIndex, viewModel.$pages.map(\.count))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.refreshFromViewModel() }
            .store(in: &observers)

        // Single source of truth for the overlay (spinner / failure /
        // installed inner reader). `@Published` emits the *new* value
        // before the property is actually assigned — so a sink that
        // re-reads the property via the view-model would observe the
        // old value. `.receive(on: DispatchQueue.main)` defers each
        // delivery to the next run-loop tick, by which time all
        // assignments have completed and re-reads return the truth.
        Publishers.CombineLatest3(
            viewModel.$pages.map(\.isEmpty).removeDuplicates(),
            viewModel.$chapterHTML.map { $0 != nil }.removeDuplicates(),
            viewModel.$loadError.removeDuplicates()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _ in self?.updateOverlayState() }
        .store(in: &observers)

        // Scroll position in novel mode drives the bottom slider since
        // there's no page count to count up.
        viewModel.$novelScrollProgress
            .removeDuplicates()
            .sink { [weak self] _ in self?.refreshFromViewModel() }
            .store(in: &observers)
    }

    private func updateOverlayState() {
        let hasPages = !viewModel.pages.isEmpty
        let hasText = viewModel.isNovelMode
        if hasPages || hasText {
            loadingIndicator.stopAnimating()
            removeFailureView()
            // Reinstall if the inner reader's type doesn't match the
            // content type. Happens after a fresh load when the mode flips
            // text↔image; image→image swaps keep the existing reader.
            let currentlyNovel = modeContainer is NovelReaderViewController
            let currentlyWebtoon = modeContainer is WebtoonReaderViewController
            let wantsWebtoon = !hasText && viewModel.resolvedMode == .webtoon
            if modeContainer == nil
                || currentlyNovel != hasText
                || (!hasText && currentlyWebtoon != wantsWebtoon) {
                detachModeContainer()
                installModeReader()
            }
            return
        }
        if viewModel.loadError != nil {
            loadingIndicator.stopAnimating()
            showLoadFailure()
        } else {
            removeFailureView()
            loadingIndicator.startAnimating()
        }
    }

    /// Tear down the embedded inner reader without installing a new one.
    /// Used during content-type changes so the next `installModeReader()`
    /// starts from a clean slate.
    private func detachModeContainer() {
        guard let child = modeContainer else { return }
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
        modeContainer = nil
    }

    private func removeFailureView() {
        failureView?.removeFromSuperview()
        failureView = nil
    }

    /// Mode / direction changed. Text reader ignores both, and a rebuild
    /// before any content arrived would only flash the spinner.
    private func reinstallModeReader() {
        guard modeContainer != nil, !viewModel.isNovelMode else { return }
        rebuildModeReader()
    }

    private func rebuildModeReader() {
        detachModeContainer()
        if viewModel.pages.isEmpty && !viewModel.isNovelMode {
            // Chapter swap in flight — show the top-level spinner until
            // content arrives, then the content observers reinstall.
            loadingIndicator.startAnimating()
            return
        }
        loadingIndicator.stopAnimating()
        installModeReader()
        refreshFromViewModel()
    }

    // MARK: - Chrome

    /// Optional "3 / 20" badge shown while the chrome is hidden.
    private func setupPageNumber() {
        pageNumberLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        pageNumberLabel.textColor = .white
        pageNumberLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        pageNumberLabel.layer.cornerRadius = 10
        pageNumberLabel.layer.masksToBounds = true
        pageNumberLabel.isUserInteractionEnabled = false
        pageNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(pageNumberLabel, belowSubview: topBar)
        NSLayoutConstraint.activate([
            pageNumberLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pageNumberLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            pageNumberLabel.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    private func updatePageNumberVisibility() {
        let enabled = UserDefaults.standard.bool(forKey: AppSettings.readerPageNumber)
        pageNumberLabel.alpha = enabled && !isChromeVisible && !viewModel.pages.isEmpty ? 1 : 0
    }

    /// Background, page gap and page-number badge follow the settings sheet
    /// live, without rebuilding the inner reader.
    private var appliedStyle: (ReaderBackground, Double)?

    private func applyReaderStyle() {
        updatePageNumberVisibility()
        let style = (ReaderBackground.current, UserDefaults.standard.double(forKey: AppSettings.readerWebtoonGap))
        guard appliedStyle.map({ $0 != style }) ?? true else { return }
        appliedStyle = style
        view.backgroundColor = style.0.color
        (modeContainer as? PageNavigating)?.applyReaderStyle()
    }

    private func setupLoadingIndicator() {
        loadingIndicator.color = .brandText
        loadingIndicator.hidesWhenStopped = true
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingIndicator)
        NSLayoutConstraint.activate([
            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    /// Black overlay between the inner reader and the chrome that lets
    /// the user dim the page below the system minimum brightness. Pure
    /// app-local effect — system brightness is never modified. Reacts
    /// live to the AppSettings.readerBrightness UserDefaults key.
    private let dimOverlay = UIView()
    private var dimObserver: NSObjectProtocol?
    private var lastBrightnessRaw: Double?

    private func setupDimOverlay() {
        dimOverlay.backgroundColor = .black
        dimOverlay.isUserInteractionEnabled = false
        dimOverlay.translatesAutoresizingMaskIntoConstraints = false
        // Insert below the chrome so the toolbars stay readable when the
        // user dims aggressively.
        view.insertSubview(dimOverlay, belowSubview: pageNumberLabel)
        NSLayoutConstraint.activate([
            dimOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            dimOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dimOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        applyDim()
        // Both settings live in `UserDefaults`; refresh only when the value
        // we care about actually changed (a slider drag posts the
        // notification on every tick).
        dimObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            // `queue: .main` guarantees the main thread; the block itself is
            // `@Sendable`, so hop back onto the actor explicitly.
            MainActor.assumeIsolated {
                self?.applyDim()
                self?.applyKeepScreenOn()
                self?.applyReaderStyle()
            }
        }
    }

    private func applyDim() {
        // 1.0 = no dim, 0.3 = 70% black overlay. Floor at 0.2 so the user
        // can never fully black out the screen and lose the chrome too.
        let raw = UserDefaults.standard.object(forKey: AppSettings.readerBrightness) as? Double ?? 1.0
        guard raw != lastBrightnessRaw else { return }
        lastBrightnessRaw = raw
        let brightness = max(0.2, min(1.0, raw))
        dimOverlay.alpha = CGFloat(1.0 - brightness)
    }

    /// Keep-screen-on is a user setting and defaults to `true` when the key
    /// was never written. The reader used to disable the idle timer
    /// unconditionally, ignoring the toggle in Settings.
    private var appliedKeepScreenOn: Bool?

    private func applyKeepScreenOn() {
        let enabled = UserDefaults.standard.object(forKey: AppSettings.readingKeepScreen) as? Bool ?? true
        guard appliedKeepScreenOn != enabled else { return }
        appliedKeepScreenOn = enabled
        UIApplication.shared.isIdleTimerDisabled = enabled
    }

    private func setupToolbars() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.alpha = 0
        bottomBar.alpha = 0
        view.addSubview(topBar)
        view.addSubview(bottomBar)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        topBar.onClose = { [weak self] in self?.dismiss(animated: true) }
        topBar.onPreviousChapter = { [weak self] in
            Task { await self?.viewModel.goToPreviousChapter() }
        }
        topBar.onNextChapter = { [weak self] in
            Task { await self?.viewModel.goToNextChapter() }
        }
        bottomBar.onSliderValue = { [weak self] value in
            guard let self else { return }
            if self.viewModel.isNovelMode,
               let novel = self.modeContainer as? NovelReaderViewController {
                novel.scrollToProgress(value)
            } else {
                self.viewModel.jump(toPageRatio: value)
            }
        }
        bottomBar.onSettings = { [weak self] in self?.presentSettings() }
        topBar.onChapterList = { [weak self] in self?.presentChapterList() }
    }

    private func setupGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    /// The middle of the screen opens the chrome. In paged mode the edges
    /// turn pages (per the tap-zones setting); in webtoon mode they do
    /// nothing, so a stray touch while scrolling never jumps a page.
    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        if isChromeVisible {
            toggleChrome(false)
            return
        }
        guard !tapStoppedScroll else { return }
        let location = gesture.location(in: view)
        let x = location.x / max(view.bounds.width, 1)
        let y = location.y / max(view.bounds.height, 1)
        let navigator = modeContainer as? PageNavigating
        let zones = modeContainer is PagedReaderViewController ? ReaderTapZones.current : .off
        switch zones {
        case .off:
            if (0.25...0.75).contains(x), (0.2...0.8).contains(y) { toggleChrome(true) }
        case .edges, .inverted:
            // Right-to-left manga reads forward with a tap on the left edge.
            let rtl = modeContainer is PagedReaderViewController && viewModel.resolvedDirection == .rtl
            let leftGoesForward = (zones == .inverted) != rtl
            if x < 0.3 {
                leftGoesForward ? navigator?.navigateNext() : navigator?.navigatePrevious()
            } else if x > 0.7 {
                leftGoesForward ? navigator?.navigatePrevious() : navigator?.navigateNext()
            } else {
                toggleChrome(true)
            }
        }
    }

    /// Public hook for child readers (e.g. `NovelReaderViewController`) that
    /// host their own gesture recognisers — WKWebView's scrollView absorbs
    /// taps before they reach the parent recogniser, so the child forwards
    /// here directly.
    func toggleChromeFromChild() {
        toggleChrome(!isChromeVisible)
    }

    private func toggleChrome(_ visible: Bool) {
        isChromeVisible = visible
        UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseInOut, animations: {
            self.topBar.alpha = visible ? 1 : 0
            self.bottomBar.alpha = visible ? 1 : 0
            self.updatePageNumberVisibility()
            self.setNeedsStatusBarAppearanceUpdate()
            self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        })
    }

    private func installModeReader() {
        // Single install path — `updateOverlayState()` and
        // `rebuildModeReader()` are the only callers, and both detach first.
        // A second unconditional install used to leave an orphaned child VC
        // stacked on top of the live one (double image decoding, a dead
        // slider in novel mode).
        guard modeContainer == nil else { return }

        // Text content takes precedence — novel-mode sources never have
        // image pages, so check that branch first.
        if viewModel.isNovelMode {
            installChild(NovelReaderViewController(viewModel: viewModel))
            return
        }
        guard !viewModel.pages.isEmpty else {
            loadingIndicator.startAnimating()
            return
        }
        let resolved = viewModel.resolvedMode
        let child: UIViewController & PageNavigating
        switch resolved {
        case .webtoon:
            child = WebtoonReaderViewController(viewModel: viewModel)
        default:
            child = PagedReaderViewController(viewModel: viewModel)
        }
        installChild(child)
    }

    /// Embed the inner reader as a child view controller, full-bleed,
    /// behind the chrome layer. Shared between paged / webtoon / novel
    /// mode installs.
    private func installChild(_ child: UIViewController & PageNavigating) {
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(child.view, at: 0)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        child.didMove(toParent: self)
        modeContainer = child
        child.onPageChange = { [weak self] in self?.refreshFromViewModel() }
        child.applyReaderStyle()
    }

    private func showLoadFailure() {
        guard failureView == nil else { return }

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = viewModel.loadError ?? String(localized: "Failed to load chapter")
        label.textColor = .brandText
        label.font = .preferredFont(forTextStyle: .headline)
        label.textAlignment = .center
        label.numberOfLines = 0

        let retry = UIButton(type: .system)
        retry.setTitle(String(localized: "Retry"), for: .normal)
        retry.titleLabel?.font = .preferredFont(forTextStyle: .body)
        retry.tintColor = .brandAccent
        retry.addTarget(self, action: #selector(retryLoad), for: .touchUpInside)

        stack.addArrangedSubview(label)
        stack.addArrangedSubview(retry)
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])
        failureView = stack
        toggleChrome(true)
    }

    @objc private func retryLoad() {
        removeFailureView()
        startLoad()
    }

    func refreshFromViewModel() {
        topBar.titleText = viewModel.mangaTitle
        topBar.subtitleText = viewModel.chapterTitle
        topBar.canGoPreviousChapter = viewModel.hasPreviousChapter && !viewModel.isSwappingChapter
        topBar.canGoNextChapter = viewModel.hasNextChapter && !viewModel.isSwappingChapter

        if viewModel.isNovelMode {
            // Text content has no discrete page count — surface scroll
            // position instead.
            bottomBar.sliderValue = viewModel.novelScrollProgress
            bottomBar.pageCountText = Double(viewModel.novelScrollProgress).formatted(.percent.precision(.fractionLength(0)).locale(AppSettings.effectiveLocale))
        } else {
            let total = max(viewModel.pages.count, 1)
            let current = viewModel.currentPageIndex
            bottomBar.sliderValue = Float(current + 1) / Float(total)
            let spread = (modeContainer as? PagedReaderViewController)?.visibleSpread
            if let spread, spread.count > 1, spread.contains(current) {
                bottomBar.pageCountText = "\(spread.lowerBound + 1)–\(spread.upperBound + 1) / \(total)"
            } else {
                bottomBar.pageCountText = "\(current + 1) / \(total)"
            }
            pageNumberLabel.text = bottomBar.pageCountText
        }
        updatePageNumberVisibility()
    }

    private func presentChapterList() {
        viewModel.flushReading()
        let list = ReaderChapterList(
            mangaID: viewModel.mangaID,
            currentID: viewModel.chapterID,
            chapters: viewModel.chaptersInBook
        ) { [weak self] id in
            Task { await self?.viewModel.openChapter(id: id) }
        }
        presentPanel(list, from: topBar.chapterListButton)
    }

    private func presentSettings() {
        let sheet = ReaderSettingsSheet(viewModel: viewModel) { [weak self] in
            self?.viewModel.persistOverrides()
        }
        presentPanel(sheet, from: bottomBar.settingsButton)
    }

    /// A popover beside its button where there is room, so the page stays in
    /// view; UIKit turns it into the usual sheet in compact width.
    private func presentPanel(_ content: some View, from button: UIView) {
        let host = UIHostingController(rootView: content)
        host.modalPresentationStyle = .popover
        // The default glass is unreadable over a white page.
        host.view.backgroundColor = UIColor(DesignColors.bgSecondary)
        host.preferredContentSize = CGSize(width: 400, height: 640)
        if let popover = host.popoverPresentationController {
            popover.sourceItem = button
            popover.adaptiveSheetPresentationController.detents = [.medium(), .large()]
            popover.adaptiveSheetPresentationController.prefersGrabberVisible = true
        }
        present(host, animated: true)
    }

    // MARK: - Hardware keyboard

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override var keyCommands: [UIKeyCommand]? {
        let inputs = [
            UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow,
            UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
            UIKeyCommand.inputEscape, " "
        ]
        return inputs.map {
            let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(handleKey(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    private var scrollingContent: UIScrollView? {
        (modeContainer as? WebtoonReaderViewController)?.collectionView
            ?? (modeContainer as? NovelReaderViewController)?.scrollView
    }

    /// Arrows follow the reading direction, like a swipe: the left arrow
    /// moves forward in right-to-left manga.
    @objc private func handleKey(_ command: UIKeyCommand) {
        guard presentedViewController == nil else { return }
        let navigator = modeContainer as? PageNavigating
        let rtl = modeContainer is PagedReaderViewController && viewModel.resolvedDirection == .rtl
        // A strip or a text column scrolls by screens: its pages are taller
        // than the viewport, so a page turn would skip part of them.
        let advance = { (forward: Bool) in
            if let content = self.scrollingContent {
                content.scrollByScreen(forward: forward)
            } else if forward {
                navigator?.navigateNext()
            } else {
                navigator?.navigatePrevious()
            }
        }
        switch command.input {
        case UIKeyCommand.inputLeftArrow:
            rtl ? navigator?.navigateNext() : navigator?.navigatePrevious()
        case UIKeyCommand.inputRightArrow:
            rtl ? navigator?.navigatePrevious() : navigator?.navigateNext()
        case UIKeyCommand.inputUpArrow: advance(false)
        case UIKeyCommand.inputDownArrow, " ": advance(true)
        case UIKeyCommand.inputEscape: dismiss(animated: true)
        default: break
        }
    }
}

extension ReaderViewController: UIGestureRecognizerDelegate {
    /// Runs on touch-down, while a fling is still moving: by the time the
    /// tap is recognised the scroll view has already stopped.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        tapStoppedScroll = (modeContainer as? PageNavigating)?.isScrolling ?? false
        return true
    }

    /// Double-tap-to-zoom on a page must not also count as a single tap.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
    }
}

protocol PageNavigating: AnyObject {
    var onPageChange: (() -> Void)? { get set }
    /// True while the content is still moving from a drag or fling.
    var isScrolling: Bool { get }
    func navigateNext()
    func navigatePrevious()
    /// Re-read background / page gap from `AppSettings`.
    func applyReaderStyle()
}

extension PageNavigating {
    var isScrolling: Bool { false }
    func applyReaderStyle() {}
}

extension ReaderBackground {
    var color: UIColor {
        switch self {
        case .black: return .black
        case .gray: return UIColor(white: 0.16, alpha: 1)
        case .white: return .white
        }
    }
}

/// Label with horizontal padding for the page-number badge.
final class PaddedLabel: UILabel {
    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 8, dy: 0))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 16, height: size.height)
    }
}

private extension UIScrollView {
    /// Scrolls by most of a screen, leaving some overlap to keep the place.
    func scrollByScreen(forward: Bool) {
        let top = -adjustedContentInset.top
        let bottom = max(top, contentSize.height + adjustedContentInset.bottom - bounds.height)
        let y = contentOffset.y + (forward ? 1 : -1) * bounds.height * 0.85
        setContentOffset(CGPoint(x: contentOffset.x, y: min(max(y, top), bottom)), animated: true)
    }
}
