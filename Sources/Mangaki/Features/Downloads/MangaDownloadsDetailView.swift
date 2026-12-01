import SwiftUI

/// Per-manga drill-in for the Downloads page. Shows every chapter of one
/// title broken out by status, reusing the same row views as the old flat
/// page. Pulls live data from the shared `DownloadsViewModel`.
struct MangaDownloadsDetailView: View {
    @ObservedObject var viewModel: DownloadsViewModel
    let mangaID: String
    @Environment(\.dismiss) private var dismiss
    @State private var showDeleteAllCompletedAlert = false
    @State private var showCancelAllAlert = false

    private var group: DownloadsViewModel.MangaGroup? {
        viewModel.group(mangaID: mangaID)
    }

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            if let group {
                List {
                    if !group.active.isEmpty {
                        Section {
                            ForEach(group.active) { row in
                                ActiveDownloadRow(row: row) {
                                    Task { await viewModel.cancel(row) }
                                } onPause: {
                                    Task { await viewModel.pauseItem(row) }
                                }
                            }
                        } header: { header(String(localized: "Active"), count: group.active.count) }
                        .listRowBackground(DesignColors.bgSecondary)
                    }

                    if !group.paused.isEmpty {
                        Section {
                            ForEach(group.paused) { row in
                                PausedDownloadRow(row: row) {
                                    Task { await viewModel.resumeItem(row) }
                                } onCancel: {
                                    Task { await viewModel.cancel(row) }
                                }
                            }
                        } header: { header(String(localized: "Paused"), count: group.paused.count) }
                        .listRowBackground(DesignColors.bgSecondary)
                    }

                    if !group.failed.isEmpty {
                        Section {
                            ForEach(group.failed) { row in
                                FailedDownloadRow(row: row) {
                                    Task { await viewModel.retryFailed(row) }
                                } onDelete: {
                                    Task { await viewModel.cancel(row) }
                                }
                            }
                        } header: { header(String(localized: "Failed"), count: group.failed.count) }
                        .listRowBackground(DesignColors.bgSecondary)
                    }

                    if !group.completed.isEmpty {
                        Section {
                            ForEach(group.completed) { row in
                                CompletedDownloadRow(row: row) {
                                    Task { await viewModel.deleteCompleted(row) }
                                }
                            }
                        } header: {
                            header(String(localized: "Downloaded"), count: group.completed.count)
                        }
                        .listRowBackground(DesignColors.bgSecondary)
                    }
                }
                .scrollContentBackground(.hidden)
                .readableListWidth()
                .listStyle(.insetGrouped)
            } else {
                // Group disappeared — last chapter was deleted. Pop back.
                Color.clear.onAppear { dismiss() }
            }
        }
        .navigationTitle(group?.mangaTitle ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // Polling is self-terminating (it stops when nothing is in flight).
        // Re-arm here so opening a title shows live progress instead of the
        // snapshot captured when the queue last went idle.
        .onAppear { viewModel.kickPolling() }
        .toolbar {
            if let group {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if !group.completed.isEmpty {
                            Button("Delete all downloaded", role: .destructive) {
                                showDeleteAllCompletedAlert = true
                            }
                        }
                        if group.hasActive || group.hasPaused {
                            Button("Cancel all in flight", role: .destructive) {
                                showCancelAllAlert = true
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert("Delete all downloaded?", isPresented: $showDeleteAllCompletedAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { await viewModel.deleteAllCompleted(mangaID: mangaID) }
            }
        } message: {
            Text("All \(group?.completed.count ?? 0) downloaded chapter files for this title will be removed.")
        }
        .alert("Cancel all in flight?", isPresented: $showCancelAllAlert) {
            Button("Keep", role: .cancel) {}
            Button("Cancel downloads", role: .destructive) {
                Task { await viewModel.cancelAllInFlight(mangaID: mangaID) }
            }
        } message: {
            Text("Active and paused chapter downloads for this title will be cancelled.")
        }
    }

    @ViewBuilder private func header(_ title: String, count: Int) -> some View {
        Text("\(title) · \(count)")
            .textCase(.uppercase)
            .font(.caption.weight(.semibold))
            .foregroundStyle(DesignColors.textTertiary)
    }
}
