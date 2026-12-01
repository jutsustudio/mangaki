import UIKit

final class ReaderToolbar: UIView {
    enum Position { case top, bottom }

    var titleText: String = "" {
        didSet { if position == .top { titleLabel.text = titleText } }
    }
    var subtitleText: String = "" {
        didSet { if position == .top { subtitleLabel.text = subtitleText } }
    }
    var sliderValue: Float = 0 {
        didSet { if position == .bottom { slider.setValue(sliderValue, animated: false) } }
    }
    var pageCountText: String = "" {
        didSet { if position == .bottom { pageCountLabel.text = pageCountText } }
    }

    var onClose: (() -> Void)?
    var onSettings: (() -> Void)?
    var onSliderValue: ((Float) -> Void)?
    var onPreviousChapter: (() -> Void)?
    var onNextChapter: (() -> Void)?
    var onChapterList: (() -> Void)?

    var canGoPreviousChapter: Bool = false {
        didSet { if position == .top { previousChapterButton.isEnabled = canGoPreviousChapter; previousChapterButton.alpha = canGoPreviousChapter ? 1 : 0.3 } }
    }
    var canGoNextChapter: Bool = false {
        didSet { if position == .top { nextChapterButton.isEnabled = canGoNextChapter; nextChapterButton.alpha = canGoNextChapter ? 1 : 0.3 } }
    }

    private let position: Position
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let slider = UISlider()
    private let pageCountLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    let settingsButton = UIButton(type: .system)
    private let previousChapterButton = UIButton(type: .system)
    private let nextChapterButton = UIButton(type: .system)
    let chapterListButton = UIButton(type: .system)

    init(position: Position) {
        self.position = position
        super.init(frame: .zero)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        switch position {
        case .top: setupTop()
        case .bottom: setupBottom()
        }
    }

    private func setupTop() {
        let safe = UIView()
        safe.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(safe)

        closeButton.setImage(UIImage(systemName: "chevron.backward.circle.fill"), for: .normal)
        closeButton.tintColor = .brandText
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        previousChapterButton.setImage(UIImage(systemName: "backward.circle.fill"), for: .normal)
        previousChapterButton.tintColor = .brandText
        previousChapterButton.addTarget(self, action: #selector(handlePreviousChapter), for: .touchUpInside)
        previousChapterButton.alpha = 0.3
        previousChapterButton.isEnabled = false

        nextChapterButton.setImage(UIImage(systemName: "forward.circle.fill"), for: .normal)
        nextChapterButton.tintColor = .brandText
        nextChapterButton.addTarget(self, action: #selector(handleNextChapter), for: .touchUpInside)
        nextChapterButton.alpha = 0.3
        nextChapterButton.isEnabled = false

        chapterListButton.setImage(UIImage(systemName: "list.bullet.circle.fill"), for: .normal)
        chapterListButton.tintColor = .brandText
        chapterListButton.accessibilityLabel = String(localized: "Chapters")
        chapterListButton.addTarget(self, action: #selector(handleChapterList), for: .touchUpInside)

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .brandText

        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.textColor = .brandText.withAlphaComponent(0.7)

        [closeButton, titleLabel, subtitleLabel, chapterListButton, previousChapterButton, nextChapterButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            safe.addSubview($0)
        }

        [closeButton, chapterListButton, previousChapterButton, nextChapterButton].forEach {
            $0.isPointerInteractionEnabled = true
        }

        // A resized iPad window draws its own controls over the top-leading
        // corner; the corner-adapted guide keeps the close button beside them.
        let horizontal: UILayoutGuide
        if #available(iOS 26.0, *) {
            horizontal = layoutGuide(for: .safeArea(cornerAdaptation: .horizontal))
        } else {
            horizontal = safeAreaLayoutGuide
        }

        NSLayoutConstraint.activate([
            safe.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            safe.leadingAnchor.constraint(equalTo: horizontal.leadingAnchor),
            safe.trailingAnchor.constraint(equalTo: horizontal.trailingAnchor),
            safe.heightAnchor.constraint(equalToConstant: 64),
            safe.bottomAnchor.constraint(equalTo: bottomAnchor),

            closeButton.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            closeButton.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 32),
            closeButton.heightAnchor.constraint(equalToConstant: 32),

            nextChapterButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            nextChapterButton.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            nextChapterButton.widthAnchor.constraint(equalToConstant: 32),
            nextChapterButton.heightAnchor.constraint(equalToConstant: 32),

            previousChapterButton.trailingAnchor.constraint(equalTo: nextChapterButton.leadingAnchor, constant: -12),
            previousChapterButton.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            previousChapterButton.widthAnchor.constraint(equalToConstant: 32),
            previousChapterButton.heightAnchor.constraint(equalToConstant: 32),

            chapterListButton.trailingAnchor.constraint(equalTo: previousChapterButton.leadingAnchor, constant: -12),
            chapterListButton.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            chapterListButton.widthAnchor.constraint(equalToConstant: 32),
            chapterListButton.heightAnchor.constraint(equalToConstant: 32),

            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: chapterListButton.leadingAnchor, constant: -8),
            titleLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -8)
        ])
    }

    private func setupBottom() {
        let safe = UIView()
        safe.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(safe)

        slider.tintColor = .brandAccent
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.addTarget(self, action: #selector(handleSlider(_:)), for: .valueChanged)

        pageCountLabel.font = .preferredFont(forTextStyle: .caption1)
        pageCountLabel.textColor = .brandText
        pageCountLabel.textAlignment = .center
        pageCountLabel.numberOfLines = 1
        pageCountLabel.setContentHuggingPriority(.required, for: .horizontal)

        settingsButton.setImage(UIImage(systemName: "slider.horizontal.3"), for: .normal)
        settingsButton.tintColor = .brandText
        settingsButton.isPointerInteractionEnabled = true
        settingsButton.addTarget(self, action: #selector(handleSettings), for: .touchUpInside)

        [slider, pageCountLabel, settingsButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            safe.addSubview($0)
        }

        NSLayoutConstraint.activate([
            safe.topAnchor.constraint(equalTo: topAnchor),
            safe.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            safe.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            safe.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            safe.heightAnchor.constraint(equalToConstant: 80),

            slider.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            slider.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            slider.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),

            pageCountLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            pageCountLabel.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 8),

            settingsButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            settingsButton.centerYAnchor.constraint(equalTo: pageCountLabel.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 32),
            settingsButton.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    @objc private func handleClose() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onClose?()
    }

    @objc private func handleSettings() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onSettings?()
    }

    @objc private func handleSlider(_ sender: UISlider) {
        onSliderValue?(sender.value)
    }

    @objc private func handlePreviousChapter() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onPreviousChapter?()
    }

    @objc private func handleChapterList() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onChapterList?()
    }

    @objc private func handleNextChapter() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onNextChapter?()
    }
}
