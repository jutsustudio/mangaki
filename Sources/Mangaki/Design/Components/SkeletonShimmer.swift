import SwiftUI

/// Shimmering loading placeholder; one moving gradient overlay keeps it cheap.
struct SkeletonShape<S: Shape>: View {
    let shape: S
    @State private var phase: CGFloat = -1

    var body: some View {
        shape
            .fill(DesignColors.bgTertiary)
            .overlay {
                shape
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: .white.opacity(0.0), location: 0),
                                .init(color: .white.opacity(0.06), location: 0.5),
                                .init(color: .white.opacity(0.0), location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .mask(shape)
                    .scaleEffect(x: 0.5, anchor: .leading)
                    .offset(x: phase * 600)
            }
            .clipShape(shape)
            .onAppear(perform: startAnimating)
            .onDisappear {
                // Drop the repeating animation so the next appearance restarts from -1.
                phase = -1
            }
    }

    private func startAnimating() {
        phase = -1
        withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
            phase = 1
        }
    }
}

extension SkeletonShape where S == RoundedRectangle {
    static func rect(cornerRadius: CGFloat = 4) -> SkeletonShape<RoundedRectangle> {
        SkeletonShape<RoundedRectangle>(shape: RoundedRectangle(cornerRadius: cornerRadius))
    }
}
