import SwiftUI
import NukeUI

struct DownloadsView: View {
    @EnvironmentObject private var deps: AppDependencies
    @StateObject private var viewModel = DownloadsViewModel()
    @State private var showClearAlert: ClearTarget?

    enum ClearTarget: Identifiable {
        case completed, failed
        var id: String { String(describing: self) }
        var title: String {
            switch self {
            case .completed: return String(localized: "Delete all downloaded?")
            case .failed:    return String(localized: "Delete all failed?")
            }
        }
        var message: String {
            switch self {
            case .completed: return String(localized: "Downloaded chapter files will be removed from the device. This action cannot be undone.")
            case .failed:    return String(localized: "Failed download records will be removed. You can re-download manually.")
            }
        }
    }

    private var anyFailed: Bool { viewModel.groups.contains(where: \.hasFailed) }
    private var anyCompleted: Bool { viewModel.groups.contains { !$0.completed.isEmpty } }

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            if !viewModel.hasAnyItems {
                emptyState
            } else {
                List {
                    Section {
                        ForEach(viewModel.groups) { group in
                            NavigationLink {
                                MangaDownloadsDetailView(viewModel: viewModel, mangaID: group.mangaID)
                            } label: {
                                MangaDownloadsGroupRow(group: group)
                            }
                        }
                    } header: {
                        HStack {
                            sectionHeader(String(localized: "Titles"), count: viewModel.groups.count)
                            Spacer()
                            if anyFailed || anyCompleted {
                                Menu {
                                    if anyFailed {
                                        Button("Retry all failed") { Task { await viewModel.retryAllFailed() } }
                                        Button("Delete all failed", role: .destructive) { showClearAlert = .failed }
                                    }
                                    if anyCompleted {
                                        Button("Delete all downloaded", role: .destructive) { showClearAlert = .completed }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .foregroundStyle(DesignColors.textSecondary)
                                }
                            }
                        }
                    }
                    .listRowBackground(DesignColors.bgSecondary)

                    storageSection
                }
                .scrollContentBackground(.hidden)
                .readableListWidth()
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: Binding(
                        get: { viewModel.sort },
                        set: { viewModel.setSort($0) }
                    )) {
                        ForEach(DownloadsViewModel.SortOption.allCases) { opt in
                            Text(opt.label).tag(opt)
                        }
                    }
                    Divider()
                    Button {
                        Task { await viewModel.refresh() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .task { await viewModel.start(deps: deps) }
        .refreshable { await viewModel.refresh() }
        .alert(item: $showClearAlert) { target in
            Alert(
                title: Text(target.title),
                message: Text(target.message),
                primaryButton: .destructive(Text("Delete")) {
                    Task {
                        switch target {
                        case .completed: await viewModel.clearAllCompleted()
                        case .failed:    await viewModel.clearAllFailed()
                        }
                    }
                },
                secondaryButton: .cancel(Text("Cancel"))
            )
        }
    }

    @ViewBuilder private var emptyState: some View {
        EmptyStateView(
            icon: "arrow.down.circle",
            title: String(localized: "No downloads"),
            message: String(localized: "Download chapters from a title's page to read offline")
        )
    }

    @ViewBuilder private func sectionHeader(_ title: String, count: Int) -> some View {
        Text("\(title) · \(count)")
            .textCase(.uppercase)
            .font(.caption.weight(.semibold))
            .foregroundStyle(DesignColors.textTertiary)
    }

    @ViewBuilder private var storageSection: some View {
        Section {
            VStack(alignment: .leading, spacing: DesignSpacing.sm) {
                HStack {
                    Image(systemName: "internaldrive")
                        .foregroundStyle(DesignColors.textSecondary)
                    Text("Used")
                        .font(.subheadline)
                        .foregroundStyle(DesignColors.textPrimary)
                    Spacer()
                    Text("\(formatBytes(viewModel.storageUsedBytes)) / \(formatBytes(viewModel.storageCapBytes))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(DesignColors.textSecondary)
                }
                ProgressView(value: viewModel.storageRatio)
                    .tint(viewModel.storageRatio > 0.9 ? DesignColors.warning : DesignColors.accent)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Storage")
                .textCase(.uppercase)
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignColors.textTertiary)
        }
        .listRowBackground(DesignColors.bgSecondary)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1024 / 1024
        if mb < 1 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        if mb < 1024 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f GB", mb / 1024)
    }
}
