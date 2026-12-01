import SwiftUI
import NukeUI

struct MangaDetailView: View {
    let mangaID: String
    @EnvironmentObject private var deps: AppDependencies
    @StateObject private var viewModel = MangaDetailViewModel()
    @State private var presentedReader: ReaderPresentation?
    @State private var isDescriptionExpanded = false
    @State private var showAltTitles = false
    @State private var paidAlertChapter: String?
    /// Chapter multi-select: `isSelecting` swaps the row taps from "open" to
    /// "toggle" and shows the bulk action bar in place of the tab bar.
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    /// Wide enough for the info column beside the chapters.
    @State private var isWide = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    struct ReaderPresentation: Identifiable {
        let chapter: ChapterRecord
        var id: String { chapter.id }
    }

    private var currentStatus: LibraryStatus? {
        viewModel.manga?.libraryStatus.flatMap(LibraryStatus.init(rawValue:))
    }

    private var altTitles: [String] {
        viewModel.manga?.titleAlt?
            .split(separator: " / ")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty } ?? []
    }

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            if viewModel.manga == nil && viewModel.isLoading {
                loadingState
            } else if viewModel.manga == nil, let err = viewModel.error {
                ErrorStateView(title: String(localized: "Couldn't load title"), message: err) {
                    Task { await viewModel.retry() }
                }
            } else if isWide {
                HStack(spacing: 0) {
                    ScrollView {
                        infoColumn.padding(.bottom, DesignSpacing.xl)
                    }
                    .frame(width: AdaptiveLayout.infoColumnWidth)
                    ScrollView {
                        chaptersList
                            .padding(.top, DesignSpacing.md)
                            .padding(.bottom, 100)
                            .readableWidth()
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignSpacing.lg) {
                        infoColumn
                        chaptersList
                    }
                    .padding(.bottom, 100)
                    .readableWidth()
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= AdaptiveLayout.twoColumnMinWidth } action: { isWide = $0 }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if isSelecting { selectionBar }
        }
        .animation(.easeInOut(duration: 0.2), value: isSelecting)
        .onChange(of: viewModel.chapters.map(\.id)) { _, ids in
            // A refresh can drop chapters; keep the selection to what exists.
            selection.formIntersection(ids)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await viewModel.toggleLibrary() }
                    } label: {
                        if viewModel.manga?.inLibrary == true {
                            Label(String(localized: "Remove from library"), systemImage: "minus.circle")
                        } else {
                            Label(String(localized: "Add to library"), systemImage: "plus.circle")
                        }
                    }
                    Divider()
                    if !viewModel.chapters.isEmpty {
                        Button {
                            Task { await viewModel.markAllChapters(read: true) }
                        } label: {
                            Label(String(localized: "Mark all as read"), systemImage: "checkmark.circle")
                        }
                        Button {
                            Task { await viewModel.markAllChapters(read: false) }
                        } label: {
                            Label(String(localized: "Mark all as unread"), systemImage: "circle")
                        }
                        Divider()
                    }
                    Button {
                        Task { await viewModel.retry() }
                    } label: {
                        Label(String(localized: "Refresh"), systemImage: "arrow.clockwise")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .fullScreenCover(item: $presentedReader) { presentation in
            ReaderContainer(
                mangaTitle: viewModel.manga?.title ?? "",
                chapter: presentation.chapter,
                mangaType: viewModel.manga?.type.flatMap(MangaType.init(rawValue:)),
                chaptersInBook: viewModel.chapters
            )
        }
        .errorAlert($viewModel.actionError)
        .sheet(isPresented: $showAltTitles) {
            AlternativeTitlesSheet(titles: altTitles)
        }
        .task(id: mangaID) {
            await viewModel.load(mangaID: mangaID, deps: deps)
        }
        .onDisappear { viewModel.stopPolling() }
    }

    // MARK: - Loading / error

    /// Skeleton placeholder that mirrors the real screen's layout — cover +
    /// title + metadata + description + a few chapter rows. Much less jarring
    /// than the content suddenly popping in (a details fetch can take
    /// 1-2s).
    @ViewBuilder private var loadingState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSpacing.lg) {
                HStack(alignment: .top, spacing: DesignSpacing.lg) {
                    SkeletonShape.rect(cornerRadius: DesignRadius.md)
                        .aspectRatio(7.0 / 10.0, contentMode: .fit)
                        .frame(width: 130)
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonShape.rect(cornerRadius: 4)
                            .frame(height: 20)
                            .frame(maxWidth: .infinity)
                        SkeletonShape.rect(cornerRadius: 4)
                            .frame(width: 160, height: 14)
                        Spacer().frame(height: 4)
                        HStack(spacing: 6) {
                            SkeletonShape.rect(cornerRadius: 10).frame(width: 50, height: 18)
                            SkeletonShape.rect(cornerRadius: 10).frame(width: 70, height: 18)
                            SkeletonShape.rect(cornerRadius: 10).frame(width: 40, height: 18)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, DesignSpacing.lg)
                .padding(.top, DesignSpacing.md)

                HStack(spacing: DesignSpacing.sm) {
                    SkeletonShape.rect(cornerRadius: DesignRadius.sm)
                        .frame(height: 44)
                        .frame(maxWidth: .infinity)
                    SkeletonShape.rect(cornerRadius: DesignRadius.sm)
                        .frame(width: 44, height: 44)
                }
                .padding(.horizontal, DesignSpacing.lg)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        SkeletonShape.rect(cornerRadius: 3)
                            .frame(height: 12)
                            .frame(maxWidth: .infinity)
                    }
                    SkeletonShape.rect(cornerRadius: 3)
                        .frame(width: 200, height: 12)
                }
                .padding(.horizontal, DesignSpacing.lg)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(0..<6, id: \.self) { _ in
                        HStack(spacing: DesignSpacing.md) {
                            Circle()
                                .fill(DesignColors.bgTertiary)
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 4) {
                                SkeletonShape.rect(cornerRadius: 3)
                                    .frame(width: 160, height: 14)
                                SkeletonShape.rect(cornerRadius: 3)
                                    .frame(width: 100, height: 10)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.horizontal, DesignSpacing.lg)
                .padding(.top, DesignSpacing.sm)
            }
            .padding(.bottom, 100)
            .readableWidth()
        }
        .accessibilityLabel(String(localized: "Loading title"))
    }

    // MARK: - Header

    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.lg) {
            header
            actions
            about
        }
    }

    private var coverWidth: CGFloat {
        if isWide { return 200 }
        return sizeClass == .regular ? 160 : 130
    }

    @ViewBuilder private var header: some View {
        // The wide info column stacks the cover above the title.
        let layout = isWide
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DesignSpacing.lg))
            : AnyLayout(HStackLayout(alignment: .top, spacing: DesignSpacing.lg))
        layout {
            LazyImage(request: MangakiImage.thumbnailRequest(for: viewModel.manga?.coverURL)) { state in
                if let image = state.image { image.resizable().scaledToFill() }
                else { Rectangle().fill(DesignColors.bgTertiary) }
            }
            .aspectRatio(7.0 / 10.0, contentMode: .fit)
            .frame(width: coverWidth)
            .clipShape(RoundedRectangle(cornerRadius: DesignRadius.md))
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.md)
                    .strokeBorder(DesignColors.borderPrimary, lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(viewModel.manga?.title ?? "")
                        .font(.title3.bold())
                        .foregroundStyle(DesignColors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !altTitles.isEmpty {
                        Button { showAltTitles = true } label: {
                            Image(systemName: "character.book.closed")
                                .font(.caption)
                                .foregroundStyle(DesignColors.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let original = viewModel.manga?.titleOriginal, original != viewModel.manga?.title {
                    Text(original)
                        .font(.footnote)
                        .foregroundStyle(DesignColors.textSecondary)
                        .lineLimit(2)
                }
                if let creators = creatorsLine {
                    Label(creators, systemImage: "person")
                        .font(.footnote)
                        .foregroundStyle(DesignColors.textSecondary)
                        .lineLimit(1)
                }
                metadataRow
                factsRow
                if let chapter = viewModel.manga?.importedProgressChapter {
                    Label(String(localized: "Imported progress: ch. \(chapter)"), systemImage: "arrow.down.circle")
                        .font(.caption2)
                        .foregroundStyle(DesignColors.textTertiary)
                }
                if !isWide { Spacer(minLength: 0) }
            }
            if !isWide { Spacer() }
        }
        .padding(.horizontal, DesignSpacing.lg)
        .padding(.top, DesignSpacing.md)
    }

    @ViewBuilder private var metadataRow: some View {
        HStack(spacing: 10) {
            if let rating = viewModel.manga?.rating {
                Label(String(format: "%.1f", rating), systemImage: "star.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignColors.warning)
            }
            if !viewModel.chapters.isEmpty {
                Text("\(viewModel.chapters.count) ch.")
                    .font(.caption)
                    .foregroundStyle(DesignColors.textSecondary)
            }
            if let type = viewModel.manga?.type.flatMap(MangaType.init(rawValue:)) {
                TypeBadge(type: type)
            }
        }
    }

    // MARK: - Actions (read + status picker)

    @ViewBuilder private var actions: some View {
        HStack(spacing: DesignSpacing.sm) {
            Button {
                if let nextChapter = viewModel.nextChapterToRead {
                    presentedReader = .init(chapter: nextChapter)
                }
            } label: {
                Label(viewModel.nextChapterButtonTitle, systemImage: "book.fill")
            }
            .buttonStyle(BrandPrimaryButtonStyle())
            .disabled(viewModel.nextChapterToRead == nil)

            statusPicker
        }
        .padding(.horizontal, DesignSpacing.lg)
    }

    /// Single-tap menu to set reading status. Replaces the plain bookmark
    /// toggle — tap shows all 6 statuses.
    @ViewBuilder private var statusPicker: some View {
        Menu {
            ForEach(LibraryStatus.allCases) { status in
                Button {
                    Task { await viewModel.setLibraryStatus(status) }
                } label: {
                    if currentStatus == status {
                        Label(status.displayName, systemImage: "checkmark")
                    } else {
                        Label(status.displayName, systemImage: status.iconName)
                    }
                }
            }
            if currentStatus != nil {
                Divider()
                Button {
                    Task { await viewModel.setLibraryStatus(nil) }
                } label: {
                    Label(String(localized: "Clear status"), systemImage: "minus.circle")
                }
            }
            if viewModel.manga?.inLibrary != true {
                Divider()
                Button {
                    Task { await viewModel.toggleLibrary() }
                } label: {
                    Label(String(localized: "Add to library"), systemImage: "plus")
                }
            }
        } label: {
            statusPickerLabel
        }
    }

    @ViewBuilder private var statusPickerLabel: some View {
        if let status = currentStatus {
            HStack(spacing: 6) {
                Image(systemName: status.iconName)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, DesignSpacing.md)
            .frame(height: 44)
            .background(status.tintColor)
            .clipShape(RoundedRectangle(cornerRadius: DesignRadius.md))
        } else {
            Image(systemName: viewModel.manga?.inLibrary == true ? "bookmark.fill" : "bookmark")
                .frame(width: 44, height: 44)
                .foregroundStyle(viewModel.manga?.inLibrary == true ? DesignColors.accent : DesignColors.textPrimary)
                .background(DesignColors.bgElement)
                .clipShape(RoundedRectangle(cornerRadius: DesignRadius.md))
        }
    }

    // MARK: - Facts

    /// Author and artist in one line; the artist is dropped when it repeats
    /// the author (common for solo mangaka).
    private var creatorsLine: String? {
        let names = [viewModel.manga?.author, viewModel.manga?.artist]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let unique = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return unique.isEmpty ? nil : unique.joined(separator: " · ")
    }

    @ViewBuilder private var factsRow: some View {
        let status = viewModel.manga?.status.flatMap(MangaStatus.init(rawValue:))
        let age = viewModel.manga?.ageRating.flatMap(AgeRating.init(rawValue:))
        let parts = [status?.displayName, viewModel.manga?.year.map(String.init)].compactMap { $0 }
        if !parts.isEmpty || age != nil {
            HStack(spacing: 8) {
                if !parts.isEmpty {
                    Text(parts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(DesignColors.textSecondary)
                }
                if let age { AgeBadge(rating: age) }
            }
        }
    }

    // MARK: - About (tags + description + details, collapsed by default)

    /// Labelled details shown only when expanded — author/artist already sit
    /// in the header, so this holds what doesn't fit there.
    private var infoRows: [(label: String, value: String)] {
        guard let manga = viewModel.manga else { return [] }
        let rows: [(String, String?)] = [
            (String(localized: "Author"), manga.author),
            (String(localized: "Artist"), manga.artist),
            (String(localized: "Publisher"), manga.publisher),
            (String(localized: "Year"), manga.year.map(String.init)),
        ]
        return rows.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return (label, value)
        }
    }

    @ViewBuilder private var about: some View {
        let genres = viewModel.manga?.genresList ?? []
        let text = viewModel.manga?.description ?? ""
        if !genres.isEmpty || !text.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !genres.isEmpty { tags(genres) }
                if !text.isEmpty {
                    // Collapsed, paragraph breaks would spend the 3-line
                    // preview on blank lines — flow it as one paragraph.
                    Text(showsFullAbout ? text : text.replacingOccurrences(of: "\\s*\n+\\s*", with: " ", options: .regularExpression))
                        .font(.callout)
                        .foregroundStyle(DesignColors.textSecondary)
                        .lineLimit(showsFullAbout ? nil : 3)
                        .padding(.horizontal, DesignSpacing.lg)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleAbout() }
                }
                if showsFullAbout, !infoRows.isEmpty {
                    infoTable.padding(.horizontal, DesignSpacing.lg)
                }
                if !isWide {
                    Button(action: toggleAbout) {
                        HStack(spacing: 4) {
                            Text(isDescriptionExpanded ? String(localized: "Show less") : String(localized: "Show more"))
                            Image(systemName: isDescriptionExpanded ? "chevron.up" : "chevron.down")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignColors.accent)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, DesignSpacing.lg)
                }
            }
        }
    }

    /// The wide info column has the whole height to itself.
    private var showsFullAbout: Bool { isDescriptionExpanded || isWide }

    private func toggleAbout() {
        withAnimation(.easeInOut(duration: 0.2)) { isDescriptionExpanded.toggle() }
    }

    /// One scrollable row while collapsed, the full grid once
    /// expanded — a long tag list no longer pushes the chapters off screen.
    @ViewBuilder private func tags(_ genres: [String]) -> some View {
        if showsFullAbout {
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(genres, id: \.self, content: tagChip)
            }
            .padding(.horizontal, DesignSpacing.lg)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(genres, id: \.self, content: tagChip)
                }
            }
            .contentMargins(.horizontal, DesignSpacing.lg, for: .scrollContent)
        }
    }

    private func tagChip(_ name: String) -> some View {
        Text(name)
            .font(.caption)
            .foregroundStyle(DesignColors.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(DesignColors.bgTertiary, in: Capsule())
    }

    private var infoTable: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: DesignSpacing.md, verticalSpacing: 6) {
            ForEach(infoRows, id: \.label) { row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(DesignColors.textTertiary)
                    Text(row.value)
                        .foregroundStyle(DesignColors.textPrimary)
                        .textSelection(.enabled)
                }
            }
        }
        .font(.footnote)
    }

    // MARK: - Chapters list

    @ViewBuilder private var chaptersList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            chaptersHeader
                .padding(.horizontal, DesignSpacing.lg)
                .padding(.bottom, DesignSpacing.sm)

            ForEach(viewModel.chapters) { chapter in
                ChapterRow(record: chapter, onTap: {
                    if isSelecting {
                        toggleSelection(chapter)
                    } else if chapter.isPaid {
                        paidAlertChapter = chapter.displayTitle
                    } else {
                        presentedReader = .init(chapter: chapter)
                    }
                }, onDownload: {
                    Task { await viewModel.downloadChapter(chapter) }
                }, onRetry: {
                    Task { await viewModel.retryFailedDownload(chapter) }
                }, isSelected: isSelecting ? selection.contains(chapter.id) : nil)
                .contextMenu {
                    if !isSelecting {
                        Button {
                            startSelecting(with: [chapter.id])
                        } label: {
                            Label(String(localized: "Select"), systemImage: "checkmark.circle")
                        }
                        Divider()
                    }
                    Button {
                        Task { await viewModel.setRead(chapter, read: !chapter.read) }
                    } label: {
                        if chapter.read {
                            Label(String(localized: "Mark as unread"), systemImage: "circle")
                        } else {
                            Label(String(localized: "Mark as read"), systemImage: "checkmark.circle")
                        }
                    }
                    Button {
                        Task { await viewModel.markReadUpTo(chapter) }
                    } label: {
                        Label(String(localized: "Mark this and earlier as read"), systemImage: "checkmark.circle.fill")
                    }
                }
            }
        }
        .alert(String(localized: "Paid chapter"), isPresented: Binding(
            get: { paidAlertChapter != nil },
            set: { if !$0 { paidAlertChapter = nil } }
        ), presenting: paidAlertChapter) { _ in
            Button(String(localized: "OK")) { paidAlertChapter = nil }
        } message: { title in
            Text(String(localized: "\(title) is locked behind the source's paywall. Wait for the early-access timer to expire or buy access on the source's site."))
        }
    }

    // MARK: - Chapter selection

    @ViewBuilder private var chaptersHeader: some View {
        HStack(spacing: DesignSpacing.sm) {
            Text(String(localized: "Chapters"))
                .font(.headline)
                .foregroundStyle(DesignColors.textPrimary)
            if !viewModel.chapters.isEmpty {
                Text("\(viewModel.chapters.count)")
                    .font(.caption)
                    .foregroundStyle(DesignColors.textTertiary)
            }
            Spacer()
            if isSelecting {
                selectMenu
                Button(String(localized: "Done")) { stopSelecting() }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignColors.accent)
            } else if !viewModel.chapters.isEmpty {
                Button {
                    startSelecting(with: [])
                } label: {
                    Label(String(localized: "Select"), systemImage: "checkmark.circle")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(DesignColors.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Quick picks — selecting 300 chapters one tap at a time is not a plan.
    private var selectMenu: some View {
        Menu {
            Button(String(localized: "All chapters"), systemImage: "checklist") {
                selection = Set(viewModel.chapters.filter { !$0.isPaid }.map(\.id))
            }
            Button(String(localized: "Unread chapters"), systemImage: "circle") {
                selection = Set(viewModel.chapters.filter { !$0.read && !$0.isPaid }.map(\.id))
            }
            Button(String(localized: "Not downloaded"), systemImage: "arrow.down.circle") {
                selection = Set(viewModel.chapters
                    .filter { !$0.isPaid && $0.downloadStatus != .completed }
                    .map(\.id))
            }
            if !selection.isEmpty {
                Divider()
                Button(String(localized: "Clear selection"), systemImage: "xmark.circle") {
                    selection = []
                }
            }
        } label: {
            Image(systemName: "checklist")
                .font(.callout.weight(.medium))
                .foregroundStyle(DesignColors.textSecondary)
                .frame(width: 32, height: 28)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(String(localized: "Select chapters"))
    }

    private var selectionBar: some View {
        let count = selection.count
        let downloadable = viewModel.chapters.filter {
            selection.contains($0.id) && !$0.isPaid
                && [.none, .failed, .paused].contains($0.downloadStatus)
        }.count
        let allRead = count > 0 && viewModel.chapters.allSatisfy { !selection.contains($0.id) || $0.read }
        return VStack(spacing: DesignSpacing.sm) {
            Text(count == 0
                 ? String(localized: "Tap chapters to select them")
                 : String(localized: "\(count) selected"))
                .font(.caption)
                .foregroundStyle(DesignColors.textTertiary)
            HStack(spacing: DesignSpacing.sm) {
                Button {
                    let ids = selection
                    Task { await viewModel.setRead(chapterIDs: ids, read: !allRead) }
                    stopSelecting()
                } label: {
                    Image(systemName: allRead ? "circle" : "checkmark.circle")
                        .frame(width: 44, height: 44)
                        .foregroundStyle(DesignColors.textPrimary)
                        .background(DesignColors.bgElement, in: RoundedRectangle(cornerRadius: DesignRadius.md))
                }
                .buttonStyle(.plain)
                .disabled(count == 0)
                .opacity(count == 0 ? 0.35 : 1)
                .accessibilityLabel(allRead ? String(localized: "Mark as unread") : String(localized: "Mark as read"))

                Button {
                    let ids = selection
                    Task { await viewModel.downloadChapters(ids: ids) }
                    stopSelecting()
                } label: {
                    Label(downloadable == 0
                          ? String(localized: "Download")
                          : String(localized: "Download \(downloadable)"),
                          systemImage: "arrow.down.circle")
                }
                .buttonStyle(BrandPrimaryButtonStyle())
                .disabled(downloadable == 0)
            }
        }
        .padding(.horizontal, DesignSpacing.lg)
        .padding(.top, DesignSpacing.md)
        .padding(.bottom, DesignSpacing.sm)
        .readableWidth()
        .background(.bar)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func toggleSelection(_ chapter: ChapterRecord) {
        if selection.contains(chapter.id) {
            selection.remove(chapter.id)
        } else {
            selection.insert(chapter.id)
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func startSelecting(with ids: Set<String>) {
        selection = ids
        isSelecting = true
    }

    private func stopSelecting() {
        isSelecting = false
        selection = []
    }
}
