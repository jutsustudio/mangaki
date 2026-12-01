import SwiftUI

/// User-selectable in-app language. `system` defers to iOS; explicit options override
/// the SwiftUI environment locale, so no restart is needed. The list comes from the
/// bundle's localizations, so adding a language to the String Catalog and `project.yml`
/// is enough.
struct AppLanguage: Identifiable, Hashable {
    /// `"system"` or a localization code such as `"pt-BR"`.
    let rawValue: String

    static let system = AppLanguage(rawValue: "system")

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static var allCases: [AppLanguage] {
        // `localizations` merges CFBundleLocalizations with .lproj folders and can repeat codes.
        let codes = Set(Bundle.main.localizations)
            .filter { $0 != "Base" && Bundle.main.path(forResource: $0, ofType: "lproj") != nil }
            .sorted { nativeName($0).localizedCaseInsensitiveCompare(nativeName($1)) == .orderedAscending }
        return [.system] + codes.map(AppLanguage.init(rawValue:))
    }

    var id: String { rawValue }

    var displayName: String {
        self == .system ? String(localized: "System") : Self.nativeName(rawValue)
    }

    /// Locale for the SwiftUI environment; `nil` inherits the system locale.
    var locale: Locale? {
        self == .system ? nil : Locale(identifier: rawValue)
    }

    /// The language's own name ("Deutsch", "日本語"), findable whatever the current UI language.
    private static func nativeName(_ code: String) -> String {
        let name = Locale(identifier: code).localizedString(forIdentifier: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension View {
    @ViewBuilder
    func applyAppLanguage(_ raw: String) -> some View {
        if let locale = AppLanguage(rawValue: raw).locale {
            self.environment(\.locale, locale)
        } else {
            self
        }
    }
}

/// The SwiftUI environment locale only reaches `Text`; `String(localized:)`, UIKit and
/// system UI (alert buttons, share sheet) use the process language, which iOS reads from
/// `AppleLanguages` at launch. Writing the pick there makes everything follow from the next launch.
enum LanguageOverride {
    static func persist(_ raw: String) {
        if raw == AppLanguage.system.rawValue {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([raw], forKey: "AppleLanguages")
        }
    }
}
