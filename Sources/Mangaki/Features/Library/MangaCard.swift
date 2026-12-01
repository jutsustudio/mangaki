import SwiftUI

struct MangaCard: View {
    let record: MangaRecord
    var downloadedCount: Int = 0
    var unreadCount: Int = 0

    private var type: MangaType? { record.type.flatMap(MangaType.init(rawValue:)) }
    private var age: AgeRating?  { record.ageRating.flatMap(AgeRating.init(rawValue:)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MangaCoverThumbnail(request: MangakiImage.thumbnailRequest(for: record.coverURL)) {
                VStack {
                    HStack(alignment: .top) {
                        SourceBadge(sourceID: record.sourceID)
                        if unreadCount > 0 {
                            UnreadCountBadge(count: unreadCount)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            if let age, age.isAdult {
                                AgeBadge(rating: age)
                            }
                            if let rating = record.rating {
                                RatingBadge(score: rating)
                            }
                        }
                    }
                    Spacer()
                    HStack {
                        if let type {
                            TypeBadge(type: type)
                        }
                        if downloadedCount > 0 {
                            DownloadedCountBadge(count: downloadedCount)
                        }
                        Spacer()
                        if let chapter = record.importedProgressChapter {
                            ChapterProgressBadge(chapter: chapter)
                        }
                    }
                }
            }

            MangaGridCaption(title: record.title, chaptersCount: nil)
        }
    }
}

/// Shared two-line caption under a cover in the Library and Browse grids.
/// Text styles (not fixed point sizes) so it honours Dynamic Type.
struct MangaGridCaption: View {
    let title: String
    let chaptersCount: Int?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isRegular: Bool { sizeClass == .regular }

    var body: some View {
        Text(title)
            .font((isRegular ? Font.subheadline : .caption).weight(.medium))
            .foregroundStyle(DesignColors.textPrimary)
            .lineLimit(2, reservesSpace: true)
            .multilineTextAlignment(.leading)
            .lineSpacing(1)
            .frame(maxWidth: .infinity, alignment: .leading)

        if let count = chaptersCount, count > 0 {
            Text("\(count) ch.")
                .font(isRegular ? .caption : .caption2)
                .foregroundStyle(DesignColors.textTertiary)
        }
    }
}

/// Tiny pill on a library card showing how many chapters are downloaded
/// (and therefore readable offline). Hidden when count is zero.
struct DownloadedCountBadge: View {
    let count: Int
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 9, weight: .bold))
            Text("\(count)")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
        }
        .foregroundStyle(DesignColors.brandPaper)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(DesignColors.brandInk.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// Accent pill next to the source badge: chapters the reader hasn't opened.
struct UnreadCountBadge: View {
    let count: Int
    var body: some View {
        Text(count > 999 ? "999+" : "\(count)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(DesignColors.accent, in: Capsule())
            .accessibilityLabel(String(localized: "\(count) unread"))
    }
}

extension LibraryStatus {
    /// Single tint per status — used for badges and filter chips.
    var tintColor: Color {
        switch self {
        case .reading:   return DesignColors.accent
        case .planning:  return Color(hex: 0x8C8378)
        case .completed: return DesignColors.success
        case .onHold:    return DesignColors.warning
        case .dropped:   return Color(hex: 0x6E655C)
        case .rereading: return Color(hex: 0xC2794A)
        }
    }
}
