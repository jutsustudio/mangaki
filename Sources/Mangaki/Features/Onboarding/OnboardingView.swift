import SwiftUI

/// One-time intro shown before the first launch lands on Library.
///
/// 1. Welcome: animated logo and the app language.
/// 2. Highlights: what the app does, in four lines.
/// 3. Content: import files or connect a Komga server, then enable
///    sources. App Store builds ship with only the
///    Local source, so this step is what makes the app non-empty.
///
/// Copy uses `Text("…")` keys, not `String(localized:)`: only the key form
/// follows the in-app language picked on the first page.
struct OnboardingView: View {
    @EnvironmentObject private var deps: AppDependencies
    @AppStorage(OnboardingFlag.key) private var didFinishOnboarding: Bool = false
    @AppStorage(AppSettings.language) private var appLanguage: String = AppLanguage.system.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: Step = .welcome
    @State private var movingForward = true
    @State private var sources: [SourceRecord] = []
    @State private var loading = true
    @State private var importedCount = 0
    @State private var showImporter = false
    @State private var showAddServer = false
    @State private var errorMessage: String?

    private enum Step: Int, CaseIterable { case welcome, highlights, content }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                topBar
                ZStack {
                    switch step {
                    case .welcome: welcomePage
                    case .highlights: highlightsPage
                    case .content: contentPage
                    }
                }
                .frame(maxHeight: .infinity)
                .transition(pageTransition)
                .id(step)
                bottomBar
            }
            .readableWidth()
        }
        .preferredColorScheme(.dark)
        .task { await loadSources() }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: LocalFileImport.contentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    let outcome = await LocalFileImport.run(urls, deps: deps)
                    importedCount += outcome.imported
                    errorMessage = outcome.lastError
                    if outcome.imported > 0 {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $showAddServer, onDismiss: reload) { AddPersonalServerSheet() }
        .errorAlert($errorMessage)
    }

    // MARK: - Chrome

    private var background: some View {
        ZStack {
            DesignColors.bgPrimary
            RadialGradient(
                colors: [DesignColors.brandSeal.opacity(0.16), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button {
                go(to: Step(rawValue: step.rawValue - 1) ?? .welcome)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignColors.textSecondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Back")
            .opacity(step == .welcome ? 0 : 1)
            .disabled(step == .welcome)

            Spacer()
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { item in
                    Capsule()
                        .fill(item.rawValue <= step.rawValue ? DesignColors.brandPaper : DesignColors.textDisabled)
                        .frame(width: item == step ? 22 : 8, height: 8)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: step)
            .accessibilityElement()
            .accessibilityLabel(Text("Step \(step.rawValue + 1) of \(Step.allCases.count)"))
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, DesignSpacing.sm)
    }

    private var bottomBar: some View {
        VStack(spacing: DesignSpacing.sm) {
            Button(action: primaryAction) {
                Text(primaryTitle)
                    .font(.headline)
                    .foregroundStyle(DesignColors.brandInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignSpacing.lg)
                    .background(DesignColors.brandPaper, in: RoundedRectangle(cornerRadius: DesignRadius.lg))
            }
            .buttonStyle(PressableStyle())

            if step == .content && !hasContent {
                Text("You can do this later in More → Sources.")
                    .font(.footnote)
                    .foregroundStyle(DesignColors.textTertiary)
            }
        }
        .padding(.horizontal, DesignSpacing.xl)
        .padding(.top, DesignSpacing.md)
        .padding(.bottom, DesignSpacing.lg)
    }

    private var primaryTitle: LocalizedStringKey {
        switch step {
        case .welcome: return "Get started"
        case .highlights: return "Continue"
        case .content: return hasContent ? "Start reading" : "Set up later"
        }
    }

    private func primaryAction() {
        switch step {
        case .welcome: go(to: .highlights)
        case .highlights: go(to: .content)
        case .content:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            didFinishOnboarding = true
        }
    }

    private func go(to target: Step) {
        guard target != step else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        movingForward = target.rawValue > step.rawValue
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.88)) {
            step = target
        }
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: movingForward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    // MARK: - 1. Welcome

    private var welcomePage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: DesignSpacing.xl)
            BrandMark(animated: true)
                .frame(width: 168)
                .padding(.bottom, DesignSpacing.xl + DesignSpacing.sm)
            Text(verbatim: "Mangaki")
                .font(.system(size: 44, weight: .heavy))
                .tracking(-0.5)
                .foregroundStyle(DesignColors.textPrimary)
            Text("Manga, manhwa and manhua in one calm, ad-free reader.")
                .font(.title3)
                .foregroundStyle(DesignColors.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DesignSpacing.xl + DesignSpacing.lg)
                .padding(.top, DesignSpacing.sm)
            Spacer(minLength: DesignSpacing.xl)

            // A menu, not a segmented control: a dozen languages do not fit one row.
            HStack {
                Label("Language", systemImage: "globe")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignColors.textTertiary)
                Spacer()
                Picker("Language", selection: $appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang.rawValue)
                    }
                }
                .pickerStyle(.menu)
            }
            .padding(.horizontal, DesignSpacing.xl)
        }
    }

    // MARK: - 2. Highlights

    private var highlightsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSpacing.xl) {
                pageHeader(
                    title: "Made for reading",
                    subtitle: "Everything a reader needs, nothing it doesn't."
                )
                VStack(alignment: .leading, spacing: DesignSpacing.xl) {
                    ForEach(Array(Highlight.all.enumerated()), id: \.offset) { index, item in
                        HighlightRow(item: item, index: index)
                    }
                }
            }
            .padding(.horizontal, DesignSpacing.xl)
            .padding(.top, DesignSpacing.lg)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - 3. Content

    private var contentPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSpacing.xl) {
                pageHeader(
                    title: "Bring your manga",
                    subtitle: "Add a place to read from. Mangaki doesn't host anything itself."
                )

                VStack(spacing: DesignSpacing.sm) {
                    OptionCard(
                        icon: "doc.badge.plus",
                        title: "Import files",
                        detail: "CBZ, EPUB or PDF from Files",
                        badge: importedCount > 0 ? importedCount : nil
                    ) { showImporter = true }
                    OptionCard(
                        icon: "server.rack",
                        title: "Connect a server",
                        detail: "Your own Komga library",
                        badge: nil
                    ) { showAddServer = true }
                }

                sourcesSection
            }
            .padding(.horizontal, DesignSpacing.xl)
            .padding(.top, DesignSpacing.lg)
            .padding(.bottom, DesignSpacing.lg)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var sourcesSection: some View {
        let remote = sources.filter { $0.id != SourceID.localRawValue }
        if loading {
            ProgressView()
                .tint(DesignColors.brandPaper)
                .frame(maxWidth: .infinity)
        } else if !remote.isEmpty {
            VStack(alignment: .leading, spacing: DesignSpacing.sm) {
                Text("Sources")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignColors.textTertiary)
                    .textCase(.uppercase)
                ForEach(remote) { source in
                    sourceRow(source)
                }
            }
        }
    }

    private func sourceRow(_ source: SourceRecord) -> some View {
        let isEnabled = deps.sourceRegistry.isEnabled(source.id)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await toggle(source, enabled: !isEnabled) }
        } label: {
            HStack(spacing: DesignSpacing.md) {
                SourceBadge(sourceID: source.id)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(source.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(DesignColors.textPrimary)
                        SourceLanguageBadge(language: source.language)
                    }
                    if let desc = source.description {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(DesignColors.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer()
                Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isEnabled ? DesignColors.brandSeal : DesignColors.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(DesignSpacing.md)
            .background(DesignColors.bgSecondary, in: RoundedRectangle(cornerRadius: DesignRadius.md))
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.md)
                    .strokeBorder(isEnabled ? DesignColors.brandSeal.opacity(0.7) : DesignColors.borderPrimary,
                                  lineWidth: isEnabled ? 1.5 : 0.5)
            )
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(isEnabled ? .isSelected : [])
    }

    private func pageHeader(title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: DesignSpacing.sm) {
            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(DesignColors.textPrimary)
            Text(subtitle)
                .font(.body)
                .foregroundStyle(DesignColors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Data

    private var hasContent: Bool {
        importedCount > 0 || deps.sourceRegistry.enabledIDs.contains { $0 != SourceID.localRawValue }
    }

    private func reload() {
        Task { await loadSources() }
    }

    /// Same union `SourcesView` uses: the binary's built-ins + personal
    /// servers. Nothing is written here; rows are seeded at bootstrap and on
    /// toggle.
    private func loadSources() async {
        loading = true
        let records = await SourceCatalog.load(
            personalServers: deps.personalServerStore,
            registry: deps.sourceRegistry,
            builtIns: BuiltInSources.all
        )
        sources = SourceCatalog.sortByDisplayOrder(records, order: [:])
        loading = false
    }

    private func toggle(_ source: SourceRecord, enabled: Bool) async {
        do {
            // Persist first: the in-memory registry is optimistic-only state.
            try await deps.sourcesRepository.upsertDescriptor(SourceCatalog.descriptor(for: source))
            try await deps.sourcesRepository.setEnabled(source.id, enabled: enabled)
            deps.sourceRegistry.setEnabled(source.id, enabled: enabled)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

enum OnboardingFlag {
    static let key = "onboarding.completed.v1"
}

// MARK: - Pieces

private struct Highlight {
    let icon: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    static let all: [Highlight] = [
        Highlight(icon: "books.vertical.fill",
                  title: "One library",
                  detail: "Follow series from every source, keep your place and catch new chapters in Updates."),
        Highlight(icon: "arrow.down.circle.fill",
                  title: "Read offline",
                  detail: "Download chapters and read on a plane, in the metro, anywhere."),
        Highlight(icon: "book.pages.fill",
                  title: "A reader that gets manga",
                  detail: "Right-to-left pages or endless webtoon scroll, picked per series."),
        Highlight(icon: "hand.raised.fill",
                  title: "No ads, no tracking",
                  detail: "No account, no analytics. What you read stays on your device."),
    ]
}

private struct HighlightRow: View {
    let item: Highlight
    let index: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    var body: some View {
        HStack(alignment: .top, spacing: DesignSpacing.lg) {
            Image(systemName: item.icon)
                .font(.title2)
                .foregroundStyle(DesignColors.brandSeal)
                .frame(width: 52, height: 52)
                .background(DesignColors.brandSeal.opacity(0.12), in: RoundedRectangle(cornerRadius: DesignRadius.md))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(DesignColors.textPrimary)
                Text(item.detail)
                    .font(.subheadline)
                    .foregroundStyle(DesignColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .opacity(visible ? 1 : 0)
        .offset(y: visible ? 0 : 14)
        .onAppear {
            guard !reduceMotion else { visible = true; return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85).delay(0.12 + Double(index) * 0.08)) {
                visible = true
            }
        }
    }
}

private struct OptionCard: View {
    let icon: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let badge: Int?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: DesignSpacing.md) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(DesignColors.brandPaper)
                    .frame(width: 44, height: 44)
                    .background(DesignColors.bgElement, in: RoundedRectangle(cornerRadius: DesignRadius.sm + 2))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(DesignColors.textPrimary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(DesignColors.textSecondary)
                }
                Spacer()
                if let badge {
                    Label("\(badge) added", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignColors.success)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DesignColors.textTertiary)
                }
            }
            .padding(DesignSpacing.md)
            .background(DesignColors.bgSecondary, in: RoundedRectangle(cornerRadius: DesignRadius.lg))
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.lg)
                    .strokeBorder(DesignColors.borderPrimary, lineWidth: 0.5)
            )
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: badge)
        }
        .buttonStyle(PressableStyle())
    }
}
