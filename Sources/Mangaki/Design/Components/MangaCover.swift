import SwiftUI
import Nuke
import NukeUI

/// Reusable cover thumbnail + corner-decoration container. Both
/// `MangaCard` (library) and `MangaSummaryCard` (browse) were duplicating
/// the same `Color.clear → aspectRatio → LazyImage → clipShape → stroke`
/// stack — extracted here so a future cover-tweak (corner radius, stroke,
/// placeholder) is one edit instead of three.
struct MangaCoverThumbnail<Decoration: View>: View {
    let request: ImageRequest?
    @ViewBuilder let decoration: () -> Decoration

    init(request: ImageRequest?, @ViewBuilder decoration: @escaping () -> Decoration) {
        self.request = request
        self.decoration = decoration
    }

    var body: some View {
        ZStack {
            // Color.clear is the sizing backbone — it has flexible intrinsic
            // size and accepts whatever the grid cell offers. The LazyImage
            // fills the fixed-size box; anything outside gets clipped.
            Color.clear
                .aspectRatio(7.0 / 10.0, contentMode: .fit)
                .overlay {
                    LazyImage(request: request) { state in
                        if let image = state.image {
                            image.resizable().scaledToFill()
                        } else {
                            Rectangle().fill(DesignColors.bgTertiary)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(DesignColors.borderPrimary, lineWidth: 0.5)
                )

            decoration()
                .padding(4)
        }
    }
}
