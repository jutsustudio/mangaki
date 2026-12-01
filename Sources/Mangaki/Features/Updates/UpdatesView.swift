import SwiftUI
import NukeUI

struct UpdatesView: View {
    @EnvironmentObject private var deps: AppDependencies
    @StateObject private var viewModel = UpdatesViewModel()

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            VStack(spacing: 0) {
                modePicker
                content
            }
        }
        .navigationTitle("Updates")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await viewModel.refresh(userInitiated: true) }
                } label: {
                    if viewModel.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(viewModel.isRefreshing)
            }
        }
        .refreshable { await viewModel.refresh(userInitiated: true) }
        .task { await viewModel.start(deps: deps) }
        .errorAlert($viewModel.errorMessage)
        .navigationDestination(for: String.self) { mangaID in
            MangaDetailView(mangaID: mangaID)
        }
    }

    @ViewBuilder private var modePicker: some View {
        Picker("", selection: $viewModel.mode) {
            ForEach(UpdatesViewModel.Mode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }
        .pickerStyle(.segmented)
                .readableWidth()
        .padding(.horizontal, DesignSpacing.lg)
        .padding(.vertical, DesignSpacing.sm)
    }

    @ViewBuilder private var content: some View {
        if viewModel.isEmpty && !viewModel.isRefreshing {
            emptyState
        } else {
            switch viewModel.mode {
            case .updates: updatesList
            case .history: historyList
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        Spacer()
        switch viewModel.mode {
        case .updates:
            ContentUnavailableView(
                "No new chapters",
                systemImage: "arrow.clockwise.circle",
                description: Text("Pull to refresh and check your library for new chapters.")
            )
            .foregroundStyle(DesignColors.textSecondary)
        case .history:
            ContentUnavailableView(
                "No reading history yet",
                systemImage: "clock.arrow.circlepath",
                description: Text("Open any chapter — it'll show up here so you can pick up where you left off.")
            )
            .foregroundStyle(DesignColors.textSecondary)
        }
        Spacer()
    }

    @ViewBuilder private var updatesList: some View {
        List {
            if let summary = viewModel.lastSyncSummary {
                summaryRow(summary)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            ForEach(viewModel.sections) { section in
                Section {
                    ForEach(section.rows) { row in
                        NavigationLink(value: row.mangaID) {
                            UpdateRow(row: row)
                        }
                        .listRowBackground(DesignColors.bgSecondary)
                    }
                } header: {
                    Text(headerLabel(for: section.date))
                        .textCase(.uppercase)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignColors.textTertiary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .readableListWidth()
        .listStyle(.insetGrouped)
    }

    @ViewBuilder private var historyList: some View {
        List {
            ForEach(viewModel.historySections) { section in
                Section {
                    ForEach(section.rows) { row in
                        NavigationLink(value: row.mangaID) {
                            HistoryRowView(row: row)
                        }
                        .listRowBackground(DesignColors.bgSecondary)
                    }
                } header: {
                    Text(headerLabel(for: section.date))
                        .textCase(.uppercase)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignColors.textTertiary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .readableListWidth()
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func summaryRow(_ summary: UpdatesService.Summary) -> some View {
        HStack(spacing: 6) {
            Image(systemName: summary.newChapters > 0 ? "sparkles" : "checkmark.circle.fill")
                .foregroundStyle(summary.newChapters > 0 ? DesignColors.accent : DesignColors.success)
            if summary.newChapters > 0 {
                Text("\(summary.newChapters) new in \(summary.checked) titles")
                    .font(.footnote)
                    .foregroundStyle(DesignColors.textSecondary)
            } else {
                Text("Checked \(summary.checked) titles · up to date")
                    .font(.footnote)
                    .foregroundStyle(DesignColors.textSecondary)
            }
            if summary.failed > 0 {
                Text("· \(summary.failed) failed")
                    .font(.footnote)
                    .foregroundStyle(DesignColors.warning)
            } else if summary.skipped > 0 {
                Text("· \(summary.skipped) skipped")
                    .font(.footnote)
                    .foregroundStyle(DesignColors.textTertiary)
            }
            Spacer()
        }
    }

    private func headerLabel(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date)     { return String(localized: "Today", bundle: AppSettings.localizationBundle, locale: AppSettings.effectiveLocale) }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday", bundle: AppSettings.localizationBundle, locale: AppSettings.effectiveLocale) }
        // FormatStyle is a cheap value type — unlike a DateFormatter there is
        // no formatter object/locale cache to build on every row.
        return date.formatted(.dateTime.day().month(.abbreviated).year().locale(AppSettings.effectiveLocale))
    }
}

private struct UpdateRow: View {
    let row: LibraryUpdateRow

    var body: some View {
        HStack(spacing: DesignSpacing.md) {
            LazyImage(request: MangakiImage.thumbnailRequest(for: row.coverURL)) { state in
                if let image = state.image { image.resizable().scaledToFill() }
                else { Rectangle().fill(DesignColors.bgTertiary) }
            }
            .frame(width: 44, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: DesignRadius.sm))

            VStack(alignment: .leading, spacing: 2) {
                Text(row.mangaTitle)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignColors.textPrimary)
                    .lineLimit(1)
                Text(row.displayChapter)
                    .font(.caption)
                    .foregroundStyle(DesignColors.textSecondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(row.publishedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(DesignColors.textTertiary)
                    if row.downloadStatus == .completed {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(DesignColors.success)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }
}

/// One row in the History tab — same shape as `UpdateRow` but surfaces
/// the reader-position label instead of "published at".
private struct HistoryRowView: View {
    let row: HistoryRow

    var body: some View {
        HStack(spacing: DesignSpacing.md) {
            LazyImage(request: MangakiImage.thumbnailRequest(for: row.coverURL)) { state in
                if let image = state.image { image.resizable().scaledToFill() }
                else { Rectangle().fill(DesignColors.bgTertiary) }
            }
            .frame(width: 44, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: DesignRadius.sm))

            VStack(alignment: .leading, spacing: 2) {
                Text(row.mangaTitle)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignColors.textPrimary)
                    .lineLimit(1)
                Text(row.displayChapter)
                    .font(.caption)
                    .foregroundStyle(DesignColors.textSecondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(row.updatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(DesignColors.textTertiary)
                    if row.completed {
                        Label("finished", systemImage: "checkmark.circle.fill")
                            .labelStyle(.iconOnly)
                            .font(.caption2)
                            .foregroundStyle(DesignColors.success)
                    } else if row.isText {
                        Text("· \(row.pageIndex)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(DesignColors.textTertiary)
                    } else if row.pageIndex > 0 {
                        Text("· p. \(row.pageIndex + 1)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(DesignColors.textTertiary)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }
}
