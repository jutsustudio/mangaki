import SwiftUI
import Charts

/// Reading statistics screen. Lives under Settings rather than as a tab —
/// the user doesn't need it every session, but it's a nice payoff when
/// they go check. A few summary
/// tiles up top, then a daily activity chart.
struct ProfileView: View {
    @EnvironmentObject private var deps: AppDependencies
    @State private var stats: ReadingStats = .empty
    @State private var loaded = false
    @State private var loadError: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            ScrollView {
                VStack(spacing: DesignSpacing.lg) {
                    if let loadError {
                        // The banner carries its own horizontal padding —
                        // cancel the column's so the strip stays full-bleed
                        // like the Library one instead of gaining a double
                        // inset.
                        InlineErrorBanner(
                            title: String(localized: "Couldn't load reading stats"),
                            message: loadError,
                            onRetry: { Task { await loadStats() } }
                        )
                        .padding(.horizontal, -DesignSpacing.lg)
                    }
                    summaryTiles
                    activityCard
                    streakCard
                }
                .padding(.horizontal, DesignSpacing.lg)
                .padding(.vertical, DesignSpacing.lg)
                .readableWidth()
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(String(localized: "Profile"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !loaded else { return }
            await loadStats()
            loaded = true
        }
        .refreshable { await loadStats() }
    }

    private func loadStats() async {
        do {
            stats = try await deps.readingRepository.stats(daysBack: 30)
            loadError = nil
        } catch {
            // Zeros without context read as "all your stats are gone".
            loadError = error.localizedDescription
        }
    }

    // MARK: - Summary tiles

    @ViewBuilder private var summaryTiles: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 12),
            count: sizeClass == .regular ? 4 : 2
        )
        LazyVGrid(columns: columns, spacing: 12) {
            tile(
                label: String(localized: "Chapters read"),
                value: "\(stats.chaptersRead)",
                icon: "book.closed.fill",
                tint: DesignColors.accent
            )
            tile(
                label: String(localized: "Hours read"),
                value: String(format: "%.1f", Double(stats.totalSecondsRead) / 3600.0),
                icon: "clock.fill",
                tint: .orange
            )
            tile(
                label: String(localized: "Titles"),
                value: "\(stats.uniqueTitles)",
                icon: "books.vertical.fill",
                tint: .pink
            )
            tile(
                label: String(localized: "Day streak"),
                value: "\(stats.currentStreakDays)",
                icon: "flame.fill",
                tint: .red
            )
        }
    }

    private func tile(label: String, value: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.callout)
                    .foregroundStyle(tint)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(DesignColors.textTertiary)
            }
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(DesignColors.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignSpacing.md)
        .background(DesignColors.bgSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DesignRadius.md))
    }

    // MARK: - Activity chart

    @ViewBuilder private var activityCard: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.sm) {
            Text(String(localized: "Activity (last 30 days)"))
                .font(.headline)
                .foregroundStyle(DesignColors.textPrimary)

            let total = stats.dailyChapters.reduce(0) { $0 + $1.count }
            if total == 0 {
                Text(String(localized: "No reading yet — open a chapter and stats appear here."))
                    .font(.caption)
                    .foregroundStyle(DesignColors.textTertiary)
                    .padding(.vertical, DesignSpacing.md)
            } else {
                Chart(stats.dailyChapters, id: \.date) { entry in
                    BarMark(
                        x: .value("Day", entry.date, unit: .day),
                        y: .value("Chapters", entry.count)
                    )
                    .foregroundStyle(DesignColors.accent.gradient)
                    .cornerRadius(2)
                }
                .frame(height: 160)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 7)) { value in
                        AxisGridLine().foregroundStyle(DesignColors.borderSecondary)
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                            .foregroundStyle(DesignColors.textTertiary)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisGridLine().foregroundStyle(DesignColors.borderSecondary)
                        AxisValueLabel().foregroundStyle(DesignColors.textTertiary)
                    }
                }
            }
        }
        .padding(DesignSpacing.md)
        .background(DesignColors.bgSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DesignRadius.md))
    }

    // MARK: - Streak card

    @ViewBuilder private var streakCard: some View {
        let streak = stats.currentStreakDays
        HStack(spacing: DesignSpacing.md) {
            Image(systemName: "flame.fill")
                .font(.system(size: 36))
                .foregroundStyle(streak > 0 ? .orange : DesignColors.textTertiary)
            VStack(alignment: .leading, spacing: 4) {
                Text(streakLabel(for: streak))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignColors.textPrimary)
                Text(streakHint(for: streak))
                    .font(.caption)
                    .foregroundStyle(DesignColors.textSecondary)
            }
            Spacer()
        }
        .padding(DesignSpacing.md)
        .background(DesignColors.bgSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DesignRadius.md))
    }

    private func streakLabel(for days: Int) -> String {
        if days == 0 { return String(localized: "No active streak") }
        return String(localized: "\(days)-day streak")
    }

    private func streakHint(for days: Int) -> String {
        if days == 0 {
            return String(localized: "Read a chapter today to start.")
        }
        if days < 7 {
            return String(localized: "Keep going — one chapter a day.")
        }
        return String(localized: "Reading consistently. Nice.")
    }
}
