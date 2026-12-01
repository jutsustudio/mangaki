import UIKit
import Nuke

final class PageContentViewController: UIViewController, UIScrollViewDelegate {
    /// One page, or two facing pages in reading order.
    let pages: [PageDTO]
    /// Index of the first page in the chapter.
    let index: Int
    /// Page and natural size, once its image is in.
    var onImageSize: ((PageDTO, CGSize) -> Void)?

    var spread: ClosedRange<Int> { index...(index + max(0, pages.count - 1)) }
    /// Cap on the rendered image width as a fraction of viewport width
    /// (0.5…1.0). 1.0 fills the screen edge-to-edge; lower values leave
    /// margins so manhwa pages don't blow out on iPad.
    private let contentWidthScale: CGFloat

    private let scrollView = UIScrollView()
    private let pagesView: FacingPagesView
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let errorLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private var tasks: [ImageTask] = []
    private var pendingLoads = 0
    /// Viewport the images were requested for.
    private var loadedViewport: CGSize = .zero
    /// Incremented per load attempt so a cancelled request's completion can't
    /// overwrite the state of the retry that replaced it.
    private var loadGeneration = 0

    init(pages: [PageDTO], index: Int, rightToLeft: Bool, contentWidthScale: Float = 1.0) {
        self.pages = pages
        self.index = index
        self.pagesView = FacingPagesView(count: max(1, pages.count), rightToLeft: rightToLeft)
        self.contentWidthScale = CGFloat(max(0.5, min(1.0, contentWidthScale)))
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Clear so the reader background picked in settings shows through.
        view.backgroundColor = .clear
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true

        pagesView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(pagesView)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        spinner.color = .brandText.withAlphaComponent(0.5)
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        errorLabel.text = String(localized: "Couldn't load page")
        errorLabel.font = .preferredFont(forTextStyle: .footnote)
        errorLabel.textColor = .brandText.withAlphaComponent(0.6)
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 2
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorLabel)

        retryButton.setTitle(String(localized: "Retry"), for: .normal)
        retryButton.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        retryButton.setTitleColor(.brandText, for: .normal)
        retryButton.accessibilityLabel = String(localized: "Retry")
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        view.addSubview(retryButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            pagesView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            pagesView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            pagesView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            pagesView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),

            pagesView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, multiplier: contentWidthScale),
            pagesView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            pagesView.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            retryButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            retryButton.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 16),
            retryButton.heightAnchor.constraint(equalToConstant: 44),

            errorLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            errorLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            errorLabel.bottomAnchor.constraint(equalTo: retryButton.topAnchor, constant: -8)
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)

        loadImage()
    }

    private func loadImage() {
        loadGeneration += 1
        let generation = loadGeneration
        retryButton.isHidden = true
        errorLabel.isHidden = true
        let viewport = viewportPixels()
        loadedViewport = viewport
        let requests = pages.map { $0.imageRequest(viewportPixels: viewport) }
        guard !requests.isEmpty, !requests.contains(where: { $0 == nil }) else {
            spinner.stopAnimating()
            showLoadFailure()
            return
        }
        pendingLoads = requests.count
        spinner.startAnimating()
        tasks = requests.compactMap { $0 }.enumerated().map { slot, request in
            AppDependencies.shared.imageLoader.pipeline.loadImage(with: request) { [weak self] result in
                guard let self, self.loadGeneration == generation else { return }
                self.pendingLoads -= 1
                if self.pendingLoads == 0 { self.spinner.stopAnimating() }
                switch result {
                case .success(let response):
                    self.pagesView.setImage(response.image, at: slot)
                    self.onImageSize?(self.pages[slot], response.image.size)
                case .failure:
                    // A dropped request used to leave a silent black page —
                    // show the placeholder and an explicit retry instead.
                    self.pagesView.setImage(nil, at: slot)
                    self.showLoadFailure()
                }
            }
        }
    }

    /// A larger window needs sharper images, and a zoomed page would keep an
    /// offset that belongs to the old size.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let viewport = viewportPixels()
        guard viewport != lastViewport else { return }
        lastViewport = viewport
        scrollView.zoomScale = 1
        if viewport.width > loadedViewport.width || viewport.height > loadedViewport.height {
            tasks.forEach { $0.cancel() }
            loadImage()
        }
    }
    private var lastViewport: CGSize = .zero

    private func showLoadFailure() {
        errorLabel.isHidden = false
        retryButton.isHidden = false
    }

    @objc private func retryTapped() {
        tasks.forEach { $0.cancel() }
        loadImage()
    }

    private func viewportPixels() -> CGSize {
        let screen = view.window?.windowScene?.screen ?? UIScreen.main
        let scale = screen.scale
        let bounds = view.bounds == .zero ? screen.bounds : view.bounds
        return CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            // `zoom(to:)` expects a rect in the zoomable view's coordinate
            // space — both the tap point and the size must be in pagesView
            // coordinates, otherwise the focus drifts away from the finger
            // when the page is narrower than the screen.
            let point = gesture.location(in: pagesView)
            let zoomRect = zoomRect(scale: 2.0, center: point, in: pagesView)
            scrollView.zoom(to: zoomRect, animated: true)
        }
    }

    private func zoomRect(scale: CGFloat, center: CGPoint, in zoomView: UIView) -> CGRect {
        let size = CGSize(
            width: zoomView.bounds.width / scale,
            height: zoomView.bounds.height / scale
        )
        return CGRect(
            origin: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2),
            size: size
        )
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { pagesView }

    deinit {
        tasks.forEach { $0.cancel() }
    }
}

/// Lays out one page, or two that meet at the spine like an open book.
final class FacingPagesView: UIView {
    private let imageViews: [UIImageView]
    private let rightToLeft: Bool

    init(count: Int, rightToLeft: Bool) {
        imageViews = (0..<count).map { _ in UIImageView() }
        self.rightToLeft = rightToLeft
        super.init(frame: .zero)
        imageViews.forEach {
            $0.contentMode = .scaleAspectFit
            addSubview($0)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ image: UIImage?, at slot: Int) {
        imageViews[slot].image = image
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard imageViews.count == 2 else {
            imageViews.first?.frame = bounds
            return
        }
        for (slot, imageView) in imageViews.enumerated() {
            let half = CGSize(width: bounds.width / 2, height: bounds.height)
            var size = half
            if let image = imageView.image?.size, image.width > 0, image.height > 0 {
                let fit = min(half.width / image.width, half.height / image.height)
                size = CGSize(width: image.width * fit, height: image.height * fit)
            }
            let onLeft = (slot == 0) != rightToLeft
            imageView.frame = CGRect(
                x: onLeft ? bounds.midX - size.width : bounds.midX,
                y: (bounds.height - size.height) / 2,
                width: size.width, height: size.height
            )
        }
    }
}
