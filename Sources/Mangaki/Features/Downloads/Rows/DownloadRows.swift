import SwiftUI
import NukeUI

/// Compact cover used in every Downloads row. Extracted to keep row views tiny.
struct MiniCover: View {
    let url: String?

    var body: some View {
        LazyImage(request: MangakiImage.thumbnailRequest(for: url)) { state in
            if let image = state.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(DesignColors.bgTertiary)
            }
        }
        .frame(width: 36, height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

struct ActiveDownloadRow: View {
    let row: DownloadsViewModel.Row
    let onCancel: () -> Void
    let onPause: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DesignSpacing.md) {
                MiniCover(url: row.mangaCoverURL)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.mangaTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignColors.textPrimary)
                        .lineLimit(1)
                    Text(row.chapterTitle)
                        .font(.caption)
                        .foregroundStyle(DesignColors.textSecondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if row.status == .queued {
                            Image(systemName: "clock").font(.caption2)
                                .foregroundStyle(DesignColors.textTertiary)
                            Text("queued").font(.caption2)
                                .foregroundStyle(DesignColors.textTertiary)
                        } else if let total = row.totalPages, total > 0 {
                            Text("\(row.completedPages) / \(total)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(DesignColors.textTertiary)
                            Spacer(minLength: 0)
                            Text("\(Int(row.progress * 100))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(DesignColors.accent)
                        } else {
                            Text("fetching pages…")
                                .font(.caption2)
                                .foregroundStyle(DesignColors.textTertiary)
                        }
                    }
                }
                Spacer()
                Menu {
                    if row.status == .downloading {
                        Button { onPause() } label: { Label("Pause", systemImage: "pause.fill") }
                    }
                    Button(role: .destructive) { onCancel() } label: { Label("Cancel", systemImage: "xmark") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(DesignColors.textSecondary)
                        .padding(8)
                        .contentShape(Rectangle())
                }
            }
            ProgressView(value: row.progress).tint(DesignColors.accent)
        }
        .padding(.vertical, 6)
    }
}

struct PausedDownloadRow: View {
    let row: DownloadsViewModel.Row
    let onResume: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: DesignSpacing.md) {
            MiniCover(url: row.mangaCoverURL)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.mangaTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignColors.textPrimary).lineLimit(1)
                Text(row.chapterTitle)
                    .font(.caption).foregroundStyle(DesignColors.textSecondary).lineLimit(1)
                if let total = row.totalPages {
                    Text("\(row.completedPages) / \(total) · paused")
                        .font(.caption2).foregroundStyle(DesignColors.warning)
                }
            }
            Spacer()
            Button(action: onResume) {
                Image(systemName: "play.circle.fill").font(.title2)
                    .foregroundStyle(DesignColors.accent)
            }.buttonStyle(.plain)
            Button(action: onCancel) {
                Image(systemName: "xmark.circle.fill").font(.title2)
                    .foregroundStyle(DesignColors.textTertiary)
            }.buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }
}

/// Landing row for the Downloads page — one per manga. Shows aggregate
/// status across active/paused/failed/completed and an in-flight progress
/// bar when there's work to do. Tapping pushes the per-manga drill-in.
struct MangaDownloadsGroupRow: View {
    let group: DownloadsViewModel.MangaGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DesignSpacing.md) {
                MiniCover(url: group.mangaCoverURL)
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.mangaTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignColors.textPrimary)
                        .lineLimit(2)
                    statusLine
                }
                Spacer(minLength: 4)
            }
            if let progress = group.activeProgress {
                ProgressView(value: progress).tint(DesignColors.accent)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var statusLine: some View {
        HStack(spacing: 6) {
            if !group.completed.isEmpty {
                StatusChip(
                    icon: "checkmark.circle.fill",
                    text: "\(group.completed.count)",
                    color: DesignColors.success
                )
            }
            if !group.active.isEmpty {
                StatusChip(
                    icon: "arrow.down.circle.fill",
                    text: "\(group.active.count)",
                    color: DesignColors.accent
                )
            }
            if !group.paused.isEmpty {
                StatusChip(
                    icon: "pause.circle.fill",
                    text: "\(group.paused.count)",
                    color: DesignColors.warning
                )
            }
            if !group.failed.isEmpty {
                StatusChip(
                    icon: "exclamationmark.circle.fill",
                    text: "\(group.failed.count)",
                    color: DesignColors.error
                )
            }
        }
    }
}

private struct StatusChip: View {
    let icon: String
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.caption2)
            Text(text).font(.caption2.monospacedDigit().weight(.semibold))
        }
        .foregroundStyle(color)
    }
}

struct CompletedDownloadRow: View {
    let row: DownloadsViewModel.Row
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: DesignSpacing.md) {
            MiniCover(url: row.mangaCoverURL)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.mangaTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignColors.textPrimary).lineLimit(1)
                Text(row.chapterTitle)
                    .font(.caption).foregroundStyle(DesignColors.textSecondary).lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").font(.caption2)
                        .foregroundStyle(DesignColors.success)
                    if let total = row.totalPages, total > 0 {
                        Text("\(total) pp.").font(.caption2)
                            .foregroundStyle(DesignColors.textTertiary)
                    }
                    if let date = row.completedAt {
                        Text("·").font(.caption2).foregroundStyle(DesignColors.textTertiary)
                        Text(date, style: .date).font(.caption2)
                            .foregroundStyle(DesignColors.textTertiary)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}

struct FailedDownloadRow: View {
    let row: DownloadsViewModel.Row
    let onRetry: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: DesignSpacing.md) {
            MiniCover(url: row.mangaCoverURL)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.mangaTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignColors.textPrimary).lineLimit(1)
                Text(row.chapterTitle)
                    .font(.caption).foregroundStyle(DesignColors.textSecondary).lineLimit(1)
                if let err = row.errorMessage, !err.isEmpty {
                    Text(err).font(.caption2).foregroundStyle(DesignColors.error).lineLimit(2)
                } else {
                    Text("Download failed").font(.caption2).foregroundStyle(DesignColors.error)
                }
            }
            Spacer()
            Button(action: onRetry) {
                Image(systemName: "arrow.clockwise.circle.fill").font(.title2)
                    .foregroundStyle(DesignColors.accent)
            }.buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}
