import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var deps: AppDependencies
    @StateObject private var viewModel = LibraryViewModel()
    @State private var showImporter = false
    @State private var showDownloads = false

    @Environment(\.horizontalSizeClass) private var sizeClass
    private var columns: [GridItem] { AdaptiveLayout.coverColumns(sizeClass) }
    private var gridPadding: CGFloat { AdaptiveLayout.gridPadding(sizeClass) }

    /// Items without adult titles: the App Store build never shows them. The
    /// view-model still owns the full list (so status counts include hidden titles).
    private var visibleItems: [MangaRecord] {
        viewModel.items.filter { !isAdult($0) }
    }

    private func isAdult(_ record: MangaRecord) -> Bool {
        record.nsfw || record.ageRating == AgeRating.explicit.rawValue
    }

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()

            if viewModel.allItems.isEmpty {
                if let message = viewModel.loadError {
                    ErrorStateView(
                        title: String(localized: "Couldn't load library"),
                        message: message
                    ) {
                        Task { await viewModel.refresh() }
                    }
                } else {
                    EmptyStateView(
                        icon: "books.vertical",
                        title: String(localized: "Library is empty"),
                        message: String(localized: "Import CBZ/EPUB or add titles from the catalog"),
                        iconSize: 64,
                        showsBrandMark: true,
                        actionTitle: String(localized: "Import files"),
                        actionIcon: "arrow.down.doc"
                    ) {
                        showImporter = true
                    }
                }
            } else {
                VStack(spacing: 0) {
                    if let message = viewModel.loadError {
                        InlineErrorBanner(message: message) {
                            Task { await viewModel.refresh() }
                        }
                    }
                    LibraryStatusFilterStrip(
                        selection: $viewModel.filters.status,
                        counts: viewModel.statusCounts
                    )
                    .padding(.vertical, DesignSpacing.sm)

                    if viewModel.filters.menuFilterCount > 0 {
                        activeFiltersBar
                    }

                    if visibleItems.isEmpty {
                        Spacer()
                        Text(String(localized: "This list is empty"))
                            .font(.callout)
                            .foregroundStyle(DesignColors.textSecondary)
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                                ForEach(visibleItems) { item in
                                    NavigationLink(value: item.id) {
                                        MangaCard(
                                            record: item,
                                            downloadedCount: viewModel.downloadedCounts[item.id] ?? 0,
                                            unreadCount: viewModel.chapterStats[item.id]?.unread ?? 0
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .hoverEffect(.lift)
                                }
                            }
                            .padding(.horizontal, gridPadding)
                            .padding(.top, 8)
                            .padding(.bottom, DesignSpacing.xl)
                        }
                        .refreshable { await viewModel.refresh() }
                    }
                }
            }
        }
        .navigationTitle(String(localized: "Library"))
        .searchable(
            text: $viewModel.searchQuery,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text(String(localized: "Search library"))
        )
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showDownloads = true } label: {
                    Image(systemName: "arrow.down.circle")
                        .overlay(alignment: .topTrailing) {
                            if viewModel.activeDownloads > 0 {
                                Text("\(min(viewModel.activeDownloads, 99))")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .frame(minWidth: 16, minHeight: 16)
                                    .background(Capsule().fill(DesignColors.accent))
                                    .offset(x: 9, y: -7)
                            }
                        }
                }
                .accessibilityLabel(String(localized: "Downloads"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                filterMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showImporter = true } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .navigationDestination(for: String.self) { mangaID in
            MangaDetailView(mangaID: mangaID)
        }
        .navigationDestination(isPresented: $showDownloads) {
            DownloadsView()
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: LocalFileImport.contentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await viewModel.importFiles(urls) }
            case .failure(let error):
                viewModel.importError = error.localizedDescription
            }
        }
        .task { await viewModel.start(deps: deps) }
        .task(id: viewModel.activeDownloads > 0) {
            // While the queue is busy, keep the Downloads badge honest without
            // re-reading the whole library: one COUNT(*) every few seconds.
            guard viewModel.activeDownloads > 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await viewModel.refreshActiveDownloads()
            }
        }
        // `importError` used to be published and never rendered — a broken CBZ
        // looked like a no-op tap. Surface every import failure.
        .errorAlert($viewModel.importError, title: String(localized: "Import failed"))
    }
}

private extension LibraryView {
    var filterMenu: some View {
        Menu {
            Section(String(localized: "Sort")) {
                Picker(String(localized: "Sort"), selection: $viewModel.sort) {
                    ForEach(LibrarySort.allCases) { option in
                        Label(option.label, systemImage: option.iconName).tag(option)
                    }
                }
                .pickerStyle(.inline)
                Toggle(isOn: $viewModel.sortReversed) {
                    Label(String(localized: "Reverse order"), systemImage: "arrow.up.arrow.down")
                }
            }

            Section(String(localized: "Filter")) {
                Picker(selection: $viewModel.filters.progress) {
                    ForEach(LibraryProgressFilter.allCases) { option in
                        Label(option.label, systemImage: option.iconName).tag(option)
                    }
                } label: {
                    Label(String(localized: "Progress"), systemImage: "book")
                }
                .pickerStyle(.menu)

                if viewModel.sourceOptions.count > 1 || viewModel.filters.sourceID != nil {
                    Picker(selection: $viewModel.filters.sourceID) {
                        Text(String(localized: "All sources")).tag(String?.none)
                        ForEach(viewModel.sourceOptions, id: \.id) { option in
                            Text(option.name).tag(Optional(option.id))
                        }
                    } label: {
                        Label(String(localized: "Source"), systemImage: "server.rack")
                    }
                    .pickerStyle(.menu)
                }

                if !viewModel.publicationOptions.isEmpty || viewModel.filters.publication != nil {
                    Picker(selection: $viewModel.filters.publication) {
                        Text(String(localized: "Any status")).tag(MangaStatus?.none)
                        ForEach(viewModel.publicationOptions, id: \.self) { status in
                            Text(status.displayName).tag(Optional(status))
                        }
                    } label: {
                        Label(String(localized: "Publication"), systemImage: "calendar")
                    }
                    .pickerStyle(.menu)
                }

                Toggle(isOn: $viewModel.filters.downloadedOnly) {
                    Label(String(localized: "Downloaded only"), systemImage: "arrow.down.circle")
                }
            }

            if viewModel.filters.menuFilterCount > 0 {
                Button(role: .destructive) {
                    viewModel.filters.resetMenuFilters()
                } label: {
                    Label(String(localized: "Reset filters"), systemImage: "xmark.circle")
                }
            }
        } label: {
            Image(systemName: viewModel.filters.menuFilterCount > 0
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel(String(localized: "Sort and filter"))
    }

    /// One line under the shelf chips while menu filters are on: how much of
    /// the library they hide, and a way out without opening the menu.
    var activeFiltersBar: some View {
        HStack(spacing: DesignSpacing.sm) {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(DesignColors.accent)
            Text(String(localized: "\(visibleItems.count) of \(viewModel.allItems.count) titles"))
                .foregroundStyle(DesignColors.textSecondary)
            Spacer()
            Button(String(localized: "Reset")) {
                withAnimation { viewModel.filters.resetMenuFilters() }
            }
            .foregroundStyle(DesignColors.accent)
        }
        .font(.footnote)
        .padding(.horizontal, DesignSpacing.lg)
        .padding(.bottom, DesignSpacing.sm)
    }
}

struct LibraryStatusFilterStrip: View {
    @Binding var selection: LibraryStatus?
    let counts: [LibraryStatus?: Int]

    private var totalCount: Int { counts.values.reduce(0, +) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignSpacing.sm) {
                SelectableChip(
                    label: String(localized: "All"),
                    count: totalCount,
                    isSelected: selection == nil
                ) {
                    selection = nil
                }
                ForEach(LibraryStatus.allCases) { status in
                    let count = counts[status] ?? 0
                    if count > 0 {
                        SelectableChip(
                            label: status.displayName,
                            iconName: status.iconName,
                            count: count,
                            isSelected: selection == status,
                            tint: status.tintColor
                        ) {
                            selection = (selection == status) ? nil : status
                        }
                    }
                }
            }
            .padding(.horizontal, DesignSpacing.lg)
        }
    }
}
