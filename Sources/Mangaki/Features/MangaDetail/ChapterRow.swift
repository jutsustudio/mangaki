import SwiftUI

/// One row in the chapter list. Reads the chapter's read/paid state plus
/// its download status and surfaces a tappable indicator on the trailing
/// edge for download / retry / queued / completed states. Lives in its
/// own file so SwiftUI diffing of the chapters list stays cheap — each
/// row is a small body update when status changes.
struct ChapterRow: View {
    let record: ChapterRecord
    let onTap: () -> Void
    let onDownload: () -> Void
    let onRetry: () -> Void
    /// `nil` outside selection mode. In selection mode a tap toggles the
    /// row (the caller's `onTap`) and the download controls go inert.
    var isSelected: Bool? = nil
    /// Re-render titles when the "Number chapters" setting flips.
    @AppStorage(AppSettings.chapterNumbers) private var numberChapters = true

    var body: some View {
        HStack(spacing: DesignSpacing.md) {
            // The tap target is its own button so the trailing retry/download
            // controls are siblings, not buttons nested inside a button.
            Button(action: onTap) {
                HStack(spacing: DesignSpacing.md) {
                    if let isSelected {
                        selectionMark(isSelected)
                    } else {
                        statusDot
                    }
                    titleAndMeta
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(isSelected == nil
                ? String(localized: "Opens the chapter")
                : String(localized: "Toggles selection"))

            downloadIndicator
                .allowsHitTesting(isSelected == nil)
        }
        .padding(.horizontal, DesignSpacing.lg)
        .padding(.vertical, DesignSpacing.md)
        .opacity(record.isPaid ? 0.75 : 1.0)
        .background(isSelected == true ? DesignColors.accent.opacity(0.1) : .clear)
        // Bottom hairline lives inside the row so SwiftUI diffing has one
        // node per chapter instead of alternating Row/Divider — much
        // cheaper to update when a download status changes.
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DesignColors.borderSecondary)
                .frame(height: 0.5)
        }
    }

    private var accessibilityValue: String {
        let read = record.read ? String(localized: "Read") : String(localized: "Unread")
        guard let isSelected else { return read }
        return isSelected ? String(localized: "Selected") + ", " + read : read
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(selected ? DesignColors.accent : DesignColors.textTertiary)
            .frame(width: 22)
            .contentTransition(.symbolEffect(.replace))
    }

    private var statusDot: some View {
        let color: Color = record.read || record.isPaid
            ? DesignColors.textTertiary
            : DesignColors.accent
        return Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }

    private var titleAndMeta: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if record.isPaid {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(DesignColors.warning)
                }
                Text(ChapterLabel.text(title: record.title, number: record.number, numbered: numberChapters))
                    .font(.callout.weight(record.read ? .regular : .semibold))
                    .foregroundStyle(record.isPaid ? DesignColors.textSecondary : DesignColors.textPrimary)
            }
            HStack(spacing: 6) {
                Text(record.publishedAt, style: .date)
                    .font(.caption2)
                    .foregroundStyle(DesignColors.textTertiary)
                if let count = record.pageCount {
                    Text("· \(count) pp.")
                        .font(.caption2)
                        .foregroundStyle(DesignColors.textTertiary)
                }
                if record.isPaid {
                    Text("· paid")
                        .font(.caption2)
                        .foregroundStyle(DesignColors.warning)
                }
            }
        }
    }

    @ViewBuilder private var downloadIndicator: some View {
        if record.isPaid {
            // No download path — server won't serve pages until access unlocks.
            EmptyView()
        } else {
            downloadIndicatorBody
        }
    }

    @ViewBuilder private var downloadIndicatorBody: some View {
        switch record.downloadStatus {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(DesignColors.success)
        case .downloading:
            ProgressView().tint(DesignColors.accent)
        case .queued:
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.caption)
                    .foregroundStyle(DesignColors.textTertiary)
                Text("queued")
                    .font(.caption2)
                    .foregroundStyle(DesignColors.textTertiary)
            }
        case .failed:
            Button(action: onRetry) {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.arrow.circlepath")
                    Text("Retry").font(.caption2)
                }
                .foregroundStyle(DesignColors.error)
            }
            .buttonStyle(.plain)
        default:
            Button(action: onDownload) {
                Image(systemName: "arrow.down.circle")
                    .foregroundStyle(DesignColors.textSecondary)
            }.buttonStyle(.plain)
        }
    }
}
