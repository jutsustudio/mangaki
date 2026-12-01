import SwiftUI

/// Static credits screen — listing every open-source library bundled in
/// the app along with its license. Required by most OSS licenses' notice
/// clauses and by App Store reviewers in some categories.
struct AcknowledgementsView: View {
    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            List {
                ForEach(libraries) { lib in
                    Section {
                        VStack(alignment: .leading, spacing: DesignSpacing.sm) {
                            Text(lib.summary)
                                .font(.callout)
                                .foregroundStyle(DesignColors.textSecondary)
                            Link(destination: lib.homepage) {
                                HStack(spacing: 4) {
                                    Image(systemName: "link").font(.caption)
                                    Text(lib.homepage.host ?? lib.homepage.absoluteString)
                                        .font(.footnote)
                                }
                                .foregroundStyle(DesignColors.accent)
                            }
                            Text(lib.licenseShort)
                                .font(.footnote.monospaced())
                                .foregroundStyle(DesignColors.textTertiary)
                                .padding(.top, 4)
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("\(lib.name) · \(lib.licenseName)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignColors.textPrimary)
                    }
                    .listRowBackground(DesignColors.bgSecondary)
                }
            }
            .scrollContentBackground(.hidden)
            .readableListWidth()
            .listStyle(.insetGrouped)
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct Library: Identifiable {
        let name: String
        let summary: LocalizedStringKey
        let homepage: URL
        let licenseName: String
        let licenseShort: String
        var id: String { name }
    }

    private let mitNotice =
"""
Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files, to deal in the Software without restriction, subject to the conditions of the MIT License. The software is provided "AS IS", without warranty of any kind.
"""

    private var libraries: [Library] {
        Self.catalog.compactMap { entry in
            guard let url = URL(string: entry.homepage) else { return nil }
            return Library(
                name: entry.name,
                summary: entry.summary,
                homepage: url,
                licenseName: entry.licenseName,
                licenseShort: mitNotice
            )
        }
    }

    /// Text catalog kept separate so a typo in one URL drops that row instead
    /// of crashing the app on a force unwrap.
    private static let catalog: [(name: String, summary: LocalizedStringKey, homepage: String, licenseName: String)] = [
        (
            "GRDB.swift",
            "SQLite toolkit used for the local library, downloads queue, and reader cache.",
            "https://github.com/groue/GRDB.swift",
            "MIT"
        ),
        (
            "Nuke",
            "Image loading, caching, and prefetching pipeline for manga covers and pages.",
            "https://github.com/kean/Nuke",
            "MIT"
        ),
        (
            "ZIPFoundation",
            "ZIP archive reader used to import local CBZ comic files.",
            "https://github.com/weichsel/ZIPFoundation",
            "MIT"
        ),
    ]
}
