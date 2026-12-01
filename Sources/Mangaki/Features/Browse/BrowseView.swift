import SwiftUI
import Nuke
import NukeUI

struct BrowseView: View {
    @EnvironmentObject private var deps: AppDependencies
    @StateObject private var viewModel = BrowseViewModel()
    @State private var query = ""
    @State private var showFilters = false

    private var visibleItems: [MangaSummary] {
        viewModel.items.filter { $0.ageRating != .explicit && !$0.nsfw }
    }

    @Environment(\.horizontalSizeClass) private var sizeClass
    private var columns: [GridItem] { AdaptiveLayout.coverColumns(sizeClass) }
    private var gridPadding: CGFloat { AdaptiveLayout.gridPadding(sizeClass) }

    /// Whether the user has opted into at least one browseable source.
    /// Local-files alone isn't enough — it has no Browse listing.
    private var hasBrowseableSource: Bool {
        !browseableSources.isEmpty
    }

    /// Enabled sources that support Browse — excludes local file source.
    private var browseableSources: [MangaSource] {
        deps.sourceRegistry.enabledSources().filter { $0.id != SourceID.localRawValue }
    }

    @State private var selectedSourceID: String = ""
    @State private var showSources = false

    private func triggerLoad() {
        guard hasBrowseableSource, !selectedSourceID.isEmpty else { return }
        Task { await viewModel.initialLoad(deps: deps, sourceID: selectedSourceID) }
    }

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            if !hasBrowseableSource {
                noSourcesEmptyState.transition(.opacity)
            } else if viewModel.isGlobalSearching {
                globalSearchContent.transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    if browseableSources.count > 1 {
                        sourcePicker
                            .padding(.horizontal, gridPadding)
                            .padding(.vertical, 8)
                    }
                    browseContent
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.isGlobalSearching)
        .animation(.easeInOut(duration: 0.2), value: hasBrowseableSource)
        .navigationTitle(String(localized: "Browse"))
        .toolbar {
            // Sort and filters only drive the single-source catalog list.
            // Showing them over aggregated search results is a lie — the
            // picker would do nothing visible while firing a hidden refetch.
            if hasBrowseableSource && !viewModel.isGlobalSearching {
                toolbarContent
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(String(localized: "Search manga")))
        .onChange(of: query) { _, new in
            Task { await viewModel.search(query: new, deps: deps) }
        }
        .navigationDestination(for: String.self) { mangaID in
            MangaDetailView(mangaID: mangaID)
        }
        .navigationDestination(isPresented: $showSources) {
            SourcesView()
        }
        .sheet(isPresented: $showFilters) {
            FilterSheet(
                filter: $viewModel.filter,
                taxonomy: viewModel.taxonomy,
                onApply: { newFilter in
                    Task { await viewModel.applyFilter(newFilter) }
                },
                onReset: {
                    Task { await viewModel.resetFilter() }
                }
            )
        }
        .onAppear {
            // Seed the picker selection if missing/stale, then kick off the
            // load. Doing both here (rather than via `.task(id:)`) avoids the
            // race where mutating selectedSourceID inside the task cancels
            // the in-flight fetch and we see "no results" because nothing
            // ever finishes loading.
            if selectedSourceID.isEmpty || !browseableSources.contains(where: { $0.id == selectedSourceID }) {
                selectedSourceID = browseableSources.first?.id ?? ""
            }
            triggerLoad()
        }
        .onChange(of: selectedSourceID) { _, _ in triggerLoad() }
        .onChange(of: hasBrowseableSource) { _, newValue in
            if newValue, !browseableSources.contains(where: { $0.id == selectedSourceID }) {
                selectedSourceID = browseableSources.first?.id ?? ""
            }
        }
        .errorAlert($viewModel.error)
    }

    /// Aggregated search view — one section per enabled source, results
    /// rendered with a source badge so the user knows which catalog each
    /// title came from.
    @ViewBuilder private var globalSearchContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
                ForEach(viewModel.globalResults) { group in
                    globalSearchGroup(group)
                }
            }
            .padding(.horizontal, gridPadding)
            .padding(.top, 8)
            .padding(.bottom, DesignSpacing.xl)
        }
    }

    @ViewBuilder private func globalSearchGroup(_ group: BrowseViewModel.SourceResultGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SourceBadge(sourceID: group.sourceID)
                Text(group.sourceName)
                    .font(.headline)
                    .foregroundStyle(DesignColors.textPrimary)
                Spacer()
                if group.isLoading {
                    ProgressView().tint(DesignColors.accent)
                } else if let err = group.error {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(DesignColors.error)
                        .lineLimit(1)
                } else {
                    Text("\(group.items.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(DesignColors.textTertiary)
                }
            }
            if group.items.isEmpty, !group.isLoading, group.error == nil {
                Text(String(localized: "No matches"))
                    .font(.caption)
                    .foregroundStyle(DesignColors.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(group.items.filter { $0.ageRating != .explicit && !$0.nsfw }) { item in
                        NavigationLink(value: item.id) {
                            MangaSummaryCard(summary: item)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.lift)
                    }
                }
            }
        }
    }

    @ViewBuilder private var sourcePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(browseableSources, id: \.id) { source in
                    SelectableChip(
                        label: source.displayName,
                        isSelected: selectedSourceID == source.id
                    ) {
                        selectedSourceID = source.id
                    }
                }
            }
        }
    }

    @ViewBuilder private var noSourcesEmptyState: some View {
        EmptyStateView(
            icon: "books.vertical",
            title: String(localized: "No sources enabled"),
            message: String(localized: "Enable a manga source to populate Browse and Updates."),
            actionTitle: String(localized: "Open Sources"),
            actionIcon: "books.vertical.fill"
        ) {
            showSources = true
        }
    }

    @ViewBuilder private var browseContent: some View {
        ScrollView {
            if viewModel.items.isEmpty && !viewModel.isLoading {
                ContentUnavailableView(
                    String(localized: "No results"),
                    systemImage: "magnifyingglass",
                    description: Text(String(localized: "Try a different query"))
                )
                .foregroundStyle(DesignColors.textSecondary)
                .padding(.top, 80)
            } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                        ForEach(visibleItems) { item in
                            NavigationLink(value: item.id) {
                                MangaSummaryCard(summary: item)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.lift)
                        }
                    }
                    .padding(.horizontal, gridPadding)
                    .padding(.top, 8)
                    .padding(.bottom, DesignSpacing.xl)

                    // Bottom sentinel — single trigger that fires when the grid
                    // scrolls near the end. Replaces per-item .task spawning.
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            Task { await viewModel.loadMoreIfNeeded() }
                        }

                if viewModel.isLoading {
                    ProgressView()
                        .tint(DesignColors.accent)
                        .padding(.vertical, DesignSpacing.lg)
                } else if !viewModel.hasMore && !viewModel.items.isEmpty {
                    Text(String(localized: "End of list"))
                        .font(.caption)
                        .foregroundStyle(DesignColors.textTertiary)
                        .padding(.vertical, DesignSpacing.lg)
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Sort", selection: Binding(
                    get: { viewModel.filter.sort },
                    set: { newValue in Task { await viewModel.setSort(newValue) } }
                )) {
                    ForEach(MangaSort.allCases) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .foregroundStyle(DesignColors.textPrimary)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showFilters = true } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "line.3.horizontal.decrease.circle\(viewModel.filter.activeCount > 0 ? ".fill" : "")")
                        .foregroundStyle(viewModel.filter.activeCount > 0 ? DesignColors.accent : DesignColors.textPrimary)
                    if viewModel.filter.activeCount > 0 {
                        Text("\(viewModel.filter.activeCount)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(2)
                            .background(Circle().fill(DesignColors.accent))
                            .offset(x: 4, y: -4)
                    }
                }
            }
        }
    }
}

struct MangaSummaryCard: View {
    let summary: MangaSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MangaCoverThumbnail(request: summary.coverURL.map { MangakiImage.thumbnailRequest(for: $0) }) {
                VStack {
                    HStack {
                        Spacer()
                        if let age = summary.ageRating, age.isAdult {
                            AgeBadge(rating: age)
                        }
                    }
                    Spacer()
                    HStack {
                        if let type = summary.type {
                            TypeBadge(type: type)
                        }
                        Spacer()
                        if let rating = summary.rating {
                            RatingBadge(score: rating)
                        }
                    }
                }
            }

            MangaGridCaption(title: summary.title, chaptersCount: summary.chaptersCount)
        }
    }
}

