import SwiftUI

/// Pill-shaped toggle used by the Library status strip and the Browse source
/// picker. Haptic + selection animation live here so the two pickers can't
/// drift apart.
///
/// `Chip` in `FilterSheet` is deliberately separate: it is tri-state
/// (off / include / exclude), not a plain selection.
struct SelectableChip: View {
    var label: String
    var iconName: String? = nil
    var count: Int? = nil
    var isSelected: Bool
    var tint: Color = DesignColors.accent
    var action: () -> Void

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { action() }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            HStack(spacing: 6) {
                if let iconName {
                    Image(systemName: iconName).font(.caption2)
                }
                Text(label)
                    .font(.caption.weight(.semibold))
                if let count {
                    Text("\(count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(isSelected ? .white.opacity(0.85) : DesignColors.textTertiary)
                        .contentTransition(.numericText())
                }
            }
            .foregroundStyle(isSelected ? .white : DesignColors.textPrimary)
            .padding(.horizontal, DesignSpacing.md)
            .padding(.vertical, 7)
            .background(isSelected ? tint : DesignColors.bgTertiary)
            .clipShape(Capsule())
            .scaleEffect(isSelected ? 1.0 : 0.96)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isSelected)
        }
        .buttonStyle(.plain)
    }
}
