import SwiftUI

/// The Mangaki logo: brush-stroke "M" plus the vermilion hanko seal.
/// Both assets share one viewBox, so they stack pixel-aligned.
///
/// With `animated`, the stroke is revealed left to right like a brush pass,
/// then the seal is stamped on with a spring and a haptic tap. Reduce Motion
/// shows the final state at once.
struct BrandMark: View {
    var animated = false
    var strokeColor: Color = DesignColors.brandPaper

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reveal: CGFloat = 0
    @State private var sealStamped = false

    /// Seal centre inside the shared viewBox (166 202 690 610).
    private static let sealAnchor = UnitPoint(x: 0.883, y: 0.867)

    var body: some View {
        ZStack {
            Image("BrandStroke")
                .resizable()
                .scaledToFit()
                .foregroundStyle(strokeColor)
                .mask(alignment: .leading) {
                    GeometryReader { proxy in
                        Rectangle().frame(width: proxy.size.width * reveal)
                    }
                }
            Image("BrandSeal")
                .resizable()
                .scaledToFit()
                .scaleEffect(sealStamped ? 1 : 1.9, anchor: Self.sealAnchor)
                .rotationEffect(.degrees(sealStamped ? 0 : -14), anchor: Self.sealAnchor)
                .opacity(sealStamped ? 1 : 0)
        }
        .aspectRatio(690.0 / 610.0, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Mangaki")
        .accessibilityAddTraits(.isImage)
        .onAppear(perform: play)
    }

    private func play() {
        guard animated, !reduceMotion else {
            reveal = 1
            sealStamped = true
            return
        }
        withAnimation(.easeOut(duration: 0.7)) { reveal = 1 }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.55).delay(0.62)) { sealStamped = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
    }
}

#Preview {
    BrandMark(animated: true)
        .frame(width: 200)
        .padding()
        .background(DesignColors.bgPrimary)
}
