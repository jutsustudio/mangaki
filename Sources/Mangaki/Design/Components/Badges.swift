import SwiftUI

/// Shared look for cover labels: small ink tags with paper lettering, like
/// the notes pasted on a printed volume. Square-ish corners echo the seal.
private struct CoverTag: ViewModifier {
    var fill: Color = DesignColors.brandInk.opacity(0.78)
    var stroke: Color = DesignColors.brandPaper.opacity(0.14)
    var foreground: Color = DesignColors.brandPaper

    func body(content: Content) -> some View {
        content
            .foregroundStyle(foreground)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(fill, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(stroke, lineWidth: 0.5))
    }
}

extension View {
    fileprivate func coverTag(fill: Color = DesignColors.brandInk.opacity(0.78),
                              stroke: Color = DesignColors.brandPaper.opacity(0.14),
                              foreground: Color = DesignColors.brandPaper) -> some View {
        modifier(CoverTag(fill: fill, stroke: stroke, foreground: foreground))
    }
}

/// Compact overlay badge used on manga covers.
///
/// Used in BrowseView, LibraryView and MangaDetailView. Keep styling unified
/// here so cover badges stay visually consistent across the app.
struct TypeBadge: View {
    let type: MangaType

    var body: some View {
        Text(label)
            .font(.system(size: 9, weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.4)
            .coverTag()
    }

    private var label: String {
        switch type {
        case .manga:   return String(localized: "Manga")
        case .manhwa:  return String(localized: "Manhwa")
        case .manhua:  return String(localized: "Manhua")
        case .comic:   return String(localized: "Comic")
        case .oel:     return "OEL"
        case .other:   return String(localized: "Other")
        }
    }
}

/// Age label. Explicit titles get the full vermilion "hanko" stamp; milder
/// ratings stay quiet so the seal keeps its meaning.
struct AgeBadge: View {
    let rating: AgeRating

    var body: some View {
        let text = Text(rating.label).font(.system(size: 9, weight: .heavy))
        switch rating {
        case .explicit:
            text.coverTag(fill: DesignColors.brandSeal, stroke: .clear, foreground: DesignColors.brandPaper)
        case .questionable:
            text.coverTag(stroke: DesignColors.brandSeal.opacity(0.9))
        case .general, .sensitive:
            text.coverTag()
        }
    }
}

/// Tiny corner logo marking where the title came from — a local file, a personal
/// server. Lets users tell at a glance which titles will work offline. Pure icon
/// (no label) to keep the corner compact.
struct SourceBadge: View {
    let sourceID: String

    var body: some View {
        let brand = SourceBranding.resolve(sourceID)
        Image(systemName: brand.iconName)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(brand.tint))
            .overlay(
                Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.4), radius: 2, x: 0, y: 1)
            .accessibilityLabel(brand.label)
    }
}

/// Chapter-progress tag for the cover overlay — shows last-read or
/// imported-from-tracker chapter number compactly.
struct ChapterProgressBadge: View {
    let chapter: String

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "book.fill").font(.system(size: 7))
            Text(chapter).font(.system(size: 9, weight: .semibold).monospacedDigit())
        }
        .coverTag(stroke: DesignColors.accent.opacity(0.7))
    }
}

struct RatingBadge: View {
    let score: Double

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "star.fill")
                .font(.system(size: 8))
                .foregroundStyle(DesignColors.warning)
            Text(String(format: "%.1f", score))
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
        }
        .coverTag()
    }
}
