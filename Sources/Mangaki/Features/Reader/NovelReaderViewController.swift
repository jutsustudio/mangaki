import UIKit
import WebKit
import Combine

/// Text-content reader for light-novel sources. Hosts a `WKWebView` that
/// renders `viewModel.chapterHTML` via the `NovelChapterHTML` template,
/// reports scroll progress back to the view-model, and forwards taps /
/// in-page `mangaki://` links to the parent reader's chrome.
final class NovelReaderViewController: UIViewController, PageNavigating, WKNavigationDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onPageChange: (() -> Void)?

    private let viewModel: ReaderViewModel
    private let webView: WKWebView
    private var contentObserver: AnyCancellable?
    private var fontObserver: NSObjectProtocol?
    private var fontDebounceTask: Task<Void, Never>?
    /// Font value the current DOM was rendered with — lets us ignore the
    /// flood of unrelated `UserDefaults` writes (brightness drag, any
    /// `@AppStorage` elsewhere).
    private var renderedFontRaw: String?
    /// Scroll fraction to apply once the freshly loaded HTML settles.
    private var pendingRestoreRatio: CGFloat?
    var scrollView: UIScrollView { webView.scrollView }
    /// Scroll fraction held while the window is being resized.
    private var resizeRatio: CGFloat?

    /// Page background matched to design token `bgPrimary`.
    private static let pageBg = UIColor.brandBackground

    init(viewModel: ReaderViewModel) {
        self.viewModel = viewModel
        let config = WKWebViewConfiguration()
        let pref = WKWebpagePreferences()
        pref.allowsContentJavaScript = false
        config.defaultWebpagePreferences = pref
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupWebView()
        attachChromeTap()
        renderCurrent()

        contentObserver = viewModel.$chapterHTML
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.renderCurrent() }

        // Re-render when the user changes the font-size in the settings
        // sheet. `didChangeNotification` fires for *every* defaults write, so
        // the handler filters to the one key we render with and debounces
        // slider-driven bursts.
        fontObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            // The block is `@Sendable`; `queue: .main` guarantees the actor.
            MainActor.assumeIsolated {
                self?.handleFontChangeNotification()
            }
        }
    }

    deinit {
        if let fontObserver { NotificationCenter.default.removeObserver(fontObserver) }
        fontDebounceTask?.cancel()
    }

    private func setupWebView() {
        view.backgroundColor = Self.pageBg
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.isOpaque = false
        webView.backgroundColor = Self.pageBg
        webView.scrollView.backgroundColor = Self.pageBg
        webView.scrollView.indicatorStyle = .white
        webView.scrollView.delegate = self
        webView.navigationDelegate = self
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    /// WKWebView's scrollView consumes touches before they bubble to the
    /// parent reader's view-level tap recogniser, so we add our own with
    /// `cancelsTouchesInView = false` to ensure every tap toggles the
    /// chrome. No left/right page zones — text scrolls vertically.
    private func attachChromeTap() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleChromeTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        webView.scrollView.addGestureRecognizer(tap)
    }

    /// Text reflows to the new width, so keep the reading position by ratio.
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard renderedChapterID != nil, pendingRestoreRatio == nil, resizeRatio == nil else { return }
        resizeRatio = currentScrollRatio()
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            // The web view reports its reflowed height a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard let self, let ratio = self.resizeRatio else { return }
                self.resizeRatio = nil
                self.scrollToProgress(Float(ratio))
            }
        }
    }

    // MARK: - Rendering

    private func handleFontChangeNotification() {
        let raw = UserDefaults.standard.string(forKey: AppSettings.readerNovelFont)
        guard raw != renderedFontRaw else { return }
        fontDebounceTask?.cancel()
        fontDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            self?.renderCurrent()
        }
    }

    /// Chapter whose HTML is currently in the web view. Used to tell a
    /// same-chapter re-render (font change → keep the live scroll offset)
    /// from a chapter switch (→ use the bookmark instead).
    private var renderedChapterID: String?

    private func renderCurrent() {
        let fontRaw = UserDefaults.standard.string(forKey: AppSettings.readerNovelFont)
        let fontSize = fontRaw.flatMap(NovelFontSize.init(rawValue:)) ?? .medium
        renderedFontRaw = fontRaw ?? NovelFontSize.medium.rawValue

        let body = viewModel.chapterHTML
        if body != nil {
            // Keep the reader in place on a re-render (font change). On a
            // chapter switch the old DOM must not leak its offset into the
            // new chapter — fall back to the restored bookmark then.
            let live = renderedChapterID == viewModel.chapterID ? currentScrollRatio() : 0
            pendingRestoreRatio = live > 0.01 ? live : CGFloat(viewModel.novelScrollProgress)
            renderedChapterID = viewModel.chapterID
        } else {
            pendingRestoreRatio = nil
            renderedChapterID = nil
        }

        let html: String
        if let body {
            let title = viewModel.chapterTitle.isEmpty ? viewModel.mangaTitle : viewModel.chapterTitle
            let nav = NovelChapterHTML.NavCopy(
                hasPrev: viewModel.hasPreviousChapter,
                hasNext: viewModel.hasNextChapter,
                prevTitle: viewModel.previousChapterRecord()?.displayTitle,
                nextTitle: viewModel.nextChapterRecord()?.displayTitle
            )
            html = NovelChapterHTML.page(
                title: title, body: body, nav: nav, fontSize: fontSize, language: viewModel.chapterLanguage
            )
        } else {
            html = NovelChapterHTML.loadingPlaceholder()
        }
        webView.loadHTMLString(html, baseURL: nil)
    }

    private func currentScrollRatio() -> CGFloat {
        let sv = webView.scrollView
        let scrollable = sv.contentSize.height - sv.bounds.height
            + sv.adjustedContentInset.top + sv.adjustedContentInset.bottom
        guard scrollable > 1 else { return 0 }
        let y = sv.contentOffset.y + sv.adjustedContentInset.top
        return max(0, min(1, y / scrollable))
    }

    /// Jump the chapter to a relative scroll position (0…1). Driven by
    /// the bottom slider in novel mode.
    func scrollToProgress(_ progress: Float) {
        let sv = webView.scrollView
        let scrollable = sv.contentSize.height - sv.bounds.height
            + sv.adjustedContentInset.bottom + sv.adjustedContentInset.top
        guard scrollable > 1 else { return }
        let clamped = CGFloat(max(0, min(1, progress)))
        let y = clamped * scrollable - sv.adjustedContentInset.top
        sv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
    }

    /// Restoring on `didFinish` alone can be too early: the HTML layout may
    /// not have its final height yet, so retry a few runloops.
    private func restorePendingScroll(attempt: Int = 0) {
        guard let ratio = pendingRestoreRatio else { return }
        let sv = webView.scrollView
        let scrollable = sv.contentSize.height - sv.bounds.height
            + sv.adjustedContentInset.top + sv.adjustedContentInset.bottom
        if scrollable > 1 {
            pendingRestoreRatio = nil
            scrollToProgress(Float(ratio))
        } else if attempt < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.restorePendingScroll(attempt: attempt + 1)
            }
        } else {
            pendingRestoreRatio = nil
        }
    }

    // MARK: - WKNavigationDelegate

    /// In-app `mangaki://prev`/`next` URLs drive chapter navigation;
    /// any other link opens in the system browser. Same-page anchors and
    /// the initial `loadHTMLString` load are allowed through.
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.navigationType == .linkActivated,
              let url = navigationAction.request.url else {
            decisionHandler(.allow); return
        }
        if url.scheme == "mangaki" {
            switch url.host {
            case "next": navigateNext()
            case "prev": navigatePrevious()
            default: break
            }
            decisionHandler(.cancel)
            return
        }
        UIApplication.shared.open(url)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        restorePendingScroll()
    }

    /// Jetsam can kill the web content process on very long chapters; without
    /// this the view stays black forever.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        renderCurrent()
    }

    // MARK: - PageNavigating

    func navigateNext() {
        guard viewModel.hasNextChapter, !viewModel.isSwappingChapter else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { @MainActor [weak self] in
            await self?.viewModel.goToNextChapter()
            self?.onPageChange?()
        }
    }
    func navigatePrevious() {
        guard viewModel.hasPreviousChapter, !viewModel.isSwappingChapter else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        Task { @MainActor [weak self] in
            await self?.viewModel.goToPreviousChapter()
            self?.onPageChange?()
        }
    }

    // MARK: - Gestures + scroll

    @objc private func handleChromeTap(_: UITapGestureRecognizer) {
        (parent as? ReaderViewController)?.toggleChromeFromChild()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard resizeRatio == nil else { return }
        viewModel.reportNovelScrollProgress(Float(currentScrollRatio()))
    }
}
