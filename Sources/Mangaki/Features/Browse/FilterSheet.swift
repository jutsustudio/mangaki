import SwiftUI

struct FilterSheet: View {
    @Binding var filter: MangaFilter
    let taxonomy: FilterTaxonomy
    let onApply: (MangaFilter) -> Void
    let onReset: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: MangaFilter = .default

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSpacing.xl) {
                    TriStateSection(title: String(localized: "Type"),       options: typeOptions,   value: $draft.type)
                    TriStateSection(title: String(localized: "Status"),     options: statusOptions, value: $draft.status)
                    TriStateSection(title: String(localized: "Age rating"), options: ratingOptions, value: $draft.rating)
                    TriStateSection(title: String(localized: "Format"),     options: formatOptions, value: $draft.format)
                    ForEach(labelGroups, id: \.title) { group in
                        TriStateSection(title: group.title, options: group.options, value: $draft.labels)
                    }
                }
                .padding(.horizontal, DesignSpacing.lg)
                .padding(.vertical, DesignSpacing.lg)
            }
            .background(DesignColors.bgPrimary)
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") { draft = .default }
                        .tint(DesignColors.error)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply") {
                        onApply(draft)
                        dismiss()
                    }
                    .tint(DesignColors.accent)
                    .fontWeight(.semibold)
                }
            }
            .onAppear { draft = filter }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Static enum options

    private var typeOptions: [Option] { [
        .init(slug: "MANGA",     name: String(localized: "Manga")),
        .init(slug: "MANHWA",    name: String(localized: "Manhwa")),
        .init(slug: "MANHUA",    name: String(localized: "Manhua")),
        .init(slug: "COMICS",    name: String(localized: "Comic")),
        .init(slug: "OEL_MANGA", name: "OEL"),
        .init(slug: "RU_MANGA",  name: String(localized: "RU-Manga")),
    ] }

    private var statusOptions: [Option] { [
        .init(slug: "ANNOUNCE",  name: String(localized: "Announced")),
        .init(slug: "ONGOING",   name: String(localized: "Ongoing")),
        .init(slug: "FINISHED",  name: String(localized: "Finished")),
        .init(slug: "HIATUS",    name: String(localized: "Hiatus")),
        .init(slug: "CANCELLED", name: String(localized: "Cancelled")),
    ] }

    private var ratingOptions: [Option] { [
        .init(slug: "GENERAL",      name: "0+"),
        .init(slug: "SENSITIVE",    name: "12+"),
        .init(slug: "QUESTIONABLE", name: "16+"),
    ] }

    private var formatOptions: [Option] { [
        .init(slug: "DIGEST",    name: String(localized: "Digest")),
        .init(slug: "DOUJINSHI", name: String(localized: "Doujinshi")),
        .init(slug: "IN_COLOR",  name: String(localized: "In color")),
        .init(slug: "SINGLE",    name: String(localized: "Single")),
        .init(slug: "WEB",       name: String(localized: "Web")),
        .init(slug: "WEBTOON",   name: String(localized: "Webtoon")),
        .init(slug: "YONKOMA",   name: String(localized: "Yonkoma")),
        .init(slug: "SHORT",     name: String(localized: "Short")),
    ] }

    private var labelGroups: [(title: String, options: [Option])] {
        let groupNames: [(id: String, title: String)] = [
            ("TEFCRUw6NQ", String(localized: "Themes")),
            ("TEFCRUw6NA", String(localized: "Setting")),
            ("TEFCRUw6Ng", String(localized: "Elements")),
            ("TEFCRUw6Mw", String(localized: "Traits")),
            ("TEFCRUw6Nw", String(localized: "Demographic")),
        ]
        var grouped: [String: [Option]] = [:]
        for label in taxonomy.labels {
            grouped[label.rootID, default: []].append(.init(slug: label.slug, name: label.name))
        }
        return groupNames.compactMap { entry in
            guard let opts = grouped[entry.id], !opts.isEmpty else { return nil }
            return (title: entry.title, options: opts.sorted { $0.name.lowercased() < $1.name.lowercased() })
        }
    }
}

struct Option: Identifiable, Hashable {
    let slug: String
    let name: String
    var id: String { slug }
}

// MARK: - Tri-state filter section

struct TriStateSection: View {
    let title: String
    let options: [Option]
    @Binding var value: TriStateSet

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(DesignColors.textPrimary)
                Spacer()
                let total = value.include.count + value.exclude.count
                if total > 0 {
                    Text("\(total)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(DesignColors.accent))
                }
            }

            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(options) { opt in
                    Chip(
                        label: opt.name,
                        state: value.state(of: opt.slug)
                    ) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            value.cycle(opt.slug)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Chip

struct Chip: View {
    let label: String
    let state: TriStateSet.State
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if state != .off {
                    Image(systemName: state == .included ? "checkmark" : "xmark")
                        .font(.caption2.weight(.bold))
                        .transition(.opacity.combined(with: .scale))
                }
                Text(label)
                    .font(.subheadline.weight(state == .off ? .regular : .semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(backgroundColor)
            .foregroundStyle(foregroundColor)
            .overlay(
                Capsule().strokeBorder(borderColor, lineWidth: state == .off ? 1 : 0)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(stateDescription)
        .accessibilityHint(String(localized: "Double-tap to cycle off, included and excluded"))
    }

    private var stateDescription: String {
        switch state {
        case .off:      return String(localized: "Not filtered")
        case .included: return String(localized: "Included")
        case .excluded: return String(localized: "Excluded")
        }
    }

    private var backgroundColor: Color {
        switch state {
        case .off:      return DesignColors.bgTertiary
        case .included: return DesignColors.accent
        case .excluded: return DesignColors.error
        }
    }

    private var foregroundColor: Color {
        switch state {
        case .off:                  return DesignColors.textPrimary
        case .included, .excluded:  return .white
        }
    }

    private var borderColor: Color {
        DesignColors.borderPrimary
    }
}

// MARK: - FlowLayout (iOS 16+)

/// Custom flow layout that wraps subviews to next line when out of width.
/// Each subview takes its natural intrinsic size.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = arrange(subviews: subviews, maxWidth: maxWidth)
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: min(width, maxWidth), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let size = subviews[item.index].sizeThatFits(.unspecified)
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem { let index: Int; let width: CGFloat }
    private struct Row { let items: [RowItem]; let width: CGFloat; let height: CGFloat }

    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var currentItems: [RowItem] = []
        var currentWidth: CGFloat = 0
        var currentHeight: CGFloat = 0

        for (index, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(.unspecified)
            let needed = currentItems.isEmpty ? size.width : currentWidth + spacing + size.width

            if !currentItems.isEmpty, needed > maxWidth {
                rows.append(Row(items: currentItems, width: currentWidth, height: currentHeight))
                currentItems = []
                currentWidth = 0
                currentHeight = 0
            }

            let itemSpacing = currentItems.isEmpty ? 0 : spacing
            currentItems.append(RowItem(index: index, width: size.width))
            currentWidth += itemSpacing + size.width
            currentHeight = max(currentHeight, size.height)
        }
        if !currentItems.isEmpty {
            rows.append(Row(items: currentItems, width: currentWidth, height: currentHeight))
        }
        return rows
    }
}
