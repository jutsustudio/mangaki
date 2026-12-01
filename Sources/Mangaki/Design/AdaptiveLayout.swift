import SwiftUI
import UIKit

/// Layout rules shared by screens that stretch from an iPhone to a 13-inch
/// iPad. Everything follows the available width or size class, never the
/// device, so a resized iPad window behaves like the width it has.
enum AdaptiveLayout {
    /// Widest a column of text or form-like content may grow.
    static let readableWidth: CGFloat = 720

    /// Widest the webtoon strip may grow: artwork is drawn for phones, and
    /// past this a single panel no longer fits a landscape iPad screen.
    static let webtoonMaxWidth: CGFloat = 800

    /// Narrowest landscape viewport that shows two facing pages.
    static let spreadMinWidth: CGFloat = 800

    /// Narrowest title page that puts the info column beside the chapters.
    static let twoColumnMinWidth: CGFloat = 900
    static let infoColumnWidth: CGFloat = 380

    /// Cover grid for Library and Browse. Compact: ~117 pt cards, three
    /// columns on an iPhone. Regular: larger covers with more air.
    static func coverColumns(_ sizeClass: UserInterfaceSizeClass?) -> [GridItem] {
        sizeClass == .regular
            ? [GridItem(.adaptive(minimum: 156, maximum: 200), spacing: DesignSpacing.lg, alignment: .top)]
            : [GridItem(.adaptive(minimum: 108, maximum: 140), spacing: DesignSpacing.sm, alignment: .top)]
    }

    static func gridPadding(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .regular ? DesignSpacing.xl : DesignSpacing.md
    }

    /// Widest the webtoon strip may be in this viewport. A landscape iPhone
    /// (compact height) keeps the full width.
    static func webtoonWidth(in viewportWidth: CGFloat, traits: UITraitCollection) -> CGFloat {
        traits.verticalSizeClass == .compact ? viewportWidth : min(viewportWidth, webtoonMaxWidth)
    }

    /// Two facing pages: a landscape viewport that is wide and tall enough.
    static func showsSpreads(in size: CGSize, traits: UITraitCollection) -> Bool {
        size.width > size.height && size.width >= spreadMinWidth && traits.verticalSizeClass != .compact
    }
}

extension View {
    /// Caps the width of a text or form column and centres it.
    func readableWidth(_ maxWidth: CGFloat = AdaptiveLayout.readableWidth) -> some View {
        frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }

    /// The same cap for a `List` or `Form`. The scroll view keeps the full
    /// width, so it still scrolls from the sides.
    func readableListWidth() -> some View {
        modifier(ReadableListWidth())
    }
}

private struct ReadableListWidth: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        let margin = (width - AdaptiveLayout.readableWidth) / 2
        content
            .contentMargins(margin > DesignSpacing.xl ? .horizontal : [], margin, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
