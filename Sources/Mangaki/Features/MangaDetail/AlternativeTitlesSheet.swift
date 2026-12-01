import SwiftUI

/// Sheet listing alternative titles for the current manga. Replaces the
/// previous `confirmationDialog`-based UI — confirmationDialog only renders
/// `Button`s in its actions slot, so passing `Text` rows produced an empty
/// dialog with just the title visible.
struct AlternativeTitlesSheet: View {
    let titles: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                DesignColors.bgPrimary.ignoresSafeArea()
                List {
                    ForEach(titles, id: \.self) { title in
                        Text(title)
                            .font(.callout)
                            .foregroundStyle(DesignColors.textPrimary)
                            .textSelection(.enabled)
                            .listRowBackground(DesignColors.bgSecondary)
                    }
                }
                .scrollContentBackground(.hidden)
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Alternative titles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}
