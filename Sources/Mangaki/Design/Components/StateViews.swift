import SwiftUI

// Shared "nothing here / something broke" states. Library, Browse, Downloads,
// MangaDetail and RootView each hand-rolled the same icon → title → message →
// (Retry) stack with drifting sizes (48/56/64) and paddings (32/40). One
// component keeps them identical; callers only pass copy and an action.
//
// `ContentUnavailableView` stays the system default where it is already used
// (Browse "No results", Updates tabs) — this is for the richer, branded states.

/// Full-screen (or full-section) empty state with an optional call-to-action.
struct EmptyStateView: View {
    var icon: String
    var title: String
    var message: String
    var iconSize: CGFloat = 56
    /// Shows the logo instead of the SF Symbol — for first-run states.
    var showsBrandMark = false
    var actionTitle: String? = nil
    var actionIcon: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: DesignSpacing.md) {
            if showsBrandMark {
                BrandMark(strokeColor: DesignColors.textTertiary)
                    .frame(width: iconSize * 1.6)
                    .padding(.bottom, DesignSpacing.xs)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: icon)
                    .font(.system(size: iconSize))
                    .foregroundStyle(DesignColors.textTertiary)
            }
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(DesignColors.textPrimary)
            Text(message)
                .font(.callout)
                .foregroundStyle(DesignColors.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            if let actionTitle, let action {
                Button(action: action) {
                    actionLabel(actionTitle, icon: actionIcon)
                }
                .buttonStyle(BrandPrimaryButtonStyle(fullWidth: false))
                .padding(.top, DesignSpacing.xs)
            }
        }
    }

    @ViewBuilder
    private func actionLabel(_ title: String, icon: String?) -> some View {
        if let icon {
            Label(title, systemImage: icon)
        } else {
            Text(title)
        }
    }
}

/// Full-screen (or full-section) failure state. Used where the content could
/// not be loaded and there is nothing cached to show instead — an error is not
/// evidence that the user's data is gone.
struct ErrorStateView: View {
    var title: String
    var message: String
    var onRetry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: DesignSpacing.md) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 48))
                .foregroundStyle(DesignColors.warning)
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(DesignColors.textPrimary)
            Text(message)
                .font(.callout)
                .foregroundStyle(DesignColors.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            if let onRetry {
                Button(action: onRetry) {
                    Label(String(localized: "Retry"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(BrandPrimaryButtonStyle(fullWidth: false))
                .padding(.top, DesignSpacing.xs)
            }
        }
    }
}

/// Non-destructive failure: the cached content is still on screen, so warn
/// above it instead of replacing it.
struct InlineErrorBanner: View {
    var title: String? = nil
    var message: String
    var onRetry: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: DesignSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DesignColors.warning)
            VStack(alignment: .leading, spacing: 4) {
                if let title {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(DesignColors.textPrimary)
                }
                Text(message)
                    .font(.caption)
                    .foregroundStyle(DesignColors.textSecondary)
            }
            Spacer(minLength: 4)
            if let onRetry {
                Button(String(localized: "Retry"), action: onRetry)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignColors.accent)
            }
        }
        .padding(.horizontal, DesignSpacing.lg)
        .padding(.vertical, DesignSpacing.sm)
        .background(DesignColors.bgSecondary)
    }
}
