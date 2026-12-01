import SwiftUI
import UIKit

/// Bridges SwiftUI navigation to UIKit ReaderViewController.
struct ReaderContainer: View {
    let mangaTitle: String
    let chapter: ChapterRecord
    let mangaType: MangaType?
    /// All chapters for this manga, sorted desc by number — passed so the
    /// reader can prefetch the next chapter's pages when nearing the end.
    let chaptersInBook: [ChapterRecord]
    @EnvironmentObject private var deps: AppDependencies
    @Environment(\.dismiss) private var dismiss

    init(mangaTitle: String, chapter: ChapterRecord, mangaType: MangaType?, chaptersInBook: [ChapterRecord] = []) {
        self.mangaTitle = mangaTitle
        self.chapter = chapter
        self.mangaType = mangaType
        self.chaptersInBook = chaptersInBook
    }

    var body: some View {
        ReaderRepresentable(
            mangaTitle: mangaTitle,
            chapter: chapter,
            mangaType: mangaType,
            chaptersInBook: chaptersInBook,
            deps: deps,
            onDismiss: { dismiss() }
        )
        .ignoresSafeArea()
        .statusBarHidden()
    }
}

private struct ReaderRepresentable: UIViewControllerRepresentable {
    let mangaTitle: String
    let chapter: ChapterRecord
    let mangaType: MangaType?
    let chaptersInBook: [ChapterRecord]
    let deps: AppDependencies
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        // The source can be gone (server disabled or removed, unknown
        // composite ID). Returning a bare VC used to strand the user on a
        // black full-screen cover with no way out.
        guard let source = deps.sourceRegistry.source(forCompositeID: chapter.mangaID) else {
            return ReaderUnavailableViewController(onClose: onDismiss)
        }
        let viewModel = ReaderViewModel(
            mangaID: chapter.mangaID,
            chapterID: chapter.id,
            mangaTitle: mangaTitle,
            chapterTitle: chapter.displayTitle,
            mangaType: mangaType,
            chaptersInBook: chaptersInBook,
            source: source,
            readingRepo: deps.readingRepository,
            pageRepo: deps.pageRepository,
            settingsService: deps.settingsService
        )
        let reader = ReaderViewController(viewModel: viewModel)
        reader.modalPresentationStyle = .fullScreen
        return reader
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

/// Fallback shown when the chapter's source is no longer registered.
/// Full-screen dismissal gestures are disabled on the cover, so this has to
/// carry its own Close button.
private final class ReaderUnavailableViewController: UIViewController {
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let label = UILabel()
        label.text = String(localized: "This chapter's source is unavailable. Enable it in Settings → Sources.")
        label.textColor = .brandText
        label.font = .preferredFont(forTextStyle: .body)
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        let close = UIButton(type: .system)
        close.setTitle(String(localized: "Close"), for: .normal)
        close.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        close.tintColor = .brandAccent
        close.translatesAutoresizingMaskIntoConstraints = false
        close.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [label, close])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])
    }

    @objc private func handleClose() {
        onClose()
    }
}
