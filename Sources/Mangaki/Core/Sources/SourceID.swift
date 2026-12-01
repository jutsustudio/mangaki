import SwiftUI

/// Canonical IDs for every source the app ships with. Used as the registry
/// key in the DB and as the prefix of composite manga/chapter IDs.
///
/// Most call-sites still take/return `String` (because personal
/// servers are stringly-typed at the DB layer), so this enum exists
/// alongside — it's the source of truth for **known** source IDs, and for
/// per-source UI branding.
enum SourceID: String, CaseIterable, Sendable {
    case local

    static let localRawValue: String = SourceID.local.rawValue
}

/// Per-source UI branding — display label, SF Symbol, accent tint. Centralised
/// so adding a new source means one entry, not three parallel `switch sourceID`
/// blocks.
struct SourceBranding {
    let label: String
    let iconName: String
    let tint: Color

    /// Resolve for a stringly-typed source ID. Unknown IDs get a generic
    /// placeholder so the app keeps working with sources added at
    /// runtime.
    ///
    /// Composite source IDs are matched by their prefix too: a personal Komga
    /// server is `"komga:<uuid>"`, and without this the badge used to show the
    /// raw UUID.
    static func resolve(_ sourceID: String) -> SourceBranding {
        if let known = SourceID(rawValue: sourceID) { return branding(for: known) }
        if let prefix = sourceID.split(separator: ":").first.map(String.init) {
            if let known = SourceID(rawValue: prefix) { return branding(for: known) }
            if let kind = PersonalServerKind(rawValue: prefix) {
                return SourceBranding(
                    label: kind.displayName,
                    iconName: "server.rack",
                    tint: DesignColors.accent
                )
            }
            return placeholder(prefix)
        }
        return placeholder(sourceID)
    }

    private static func placeholder(_ label: String) -> SourceBranding {
        SourceBranding(label: label.capitalized, iconName: "questionmark.circle", tint: .gray)
    }

    private static func branding(for known: SourceID) -> SourceBranding {
        // Brand names are proper nouns, but "Local" is a real translation and
        // every label must resolve in the language the user picked in-app —
        // `String(localized:)` alone would use the process language.
        let locale = AppSettings.effectiveLocale
        let bundle = AppSettings.localizationBundle
        switch known {
        case .local:
            return SourceBranding(label: String(localized: "Local", bundle: bundle, locale: locale), iconName: "folder.fill", tint: DesignColors.success)
        }
    }
}
