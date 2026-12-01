import SwiftUI

/// IDs of the sources the app ships with: the registry key in the DB and the prefix
/// of composite manga/chapter IDs. Call-sites mostly stay `String` because personal
/// servers are stringly-typed at the DB layer.
enum SourceID: String, CaseIterable, Sendable {
    case local

    static let localRawValue: String = SourceID.local.rawValue
}

/// Per-source UI branding: display label, SF Symbol, accent tint.
struct SourceBranding {
    let label: String
    let iconName: String
    let tint: Color

    /// Unknown IDs get a generic placeholder. Composite IDs match by prefix: a personal
    /// Komga server is `"komga:<uuid>"`, and the badge must not show the raw UUID.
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
        // Resolve in the in-app language; `String(localized:)` alone uses the process language.
        let locale = AppSettings.effectiveLocale
        let bundle = AppSettings.localizationBundle
        switch known {
        case .local:
            return SourceBranding(label: String(localized: "Local", bundle: bundle, locale: locale), iconName: "folder.fill", tint: DesignColors.success)
        }
    }
}
