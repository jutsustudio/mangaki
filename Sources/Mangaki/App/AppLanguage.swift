import SwiftUI

/// User-selectable in-app language. `system` defers to iOS settings; the
/// explicit options override the SwiftUI environment locale so the change
/// takes effect without an app restart.
///
/// The list comes from the localizations compiled into the bundle, so adding
/// a language to the String Catalog and `project.yml` is enough to offer it.
struct AppLanguage: Identifiable, Hashable {
    /// `"system"` or a localization code such as `"pt-BR"`.
    let rawValue: String

    static let system = AppLanguage(rawValue: "system")

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static var allCases: [AppLanguage] {
        // `localizations` merges CFBundleLocalizations with the .lproj folders
        // and can repeat codes; offer only languages that ship a translation.
        let codes = Set(Bundle.main.localizations)
            .filter { $0 != "Base" && Bundle.main.path(forResource: $0, ofType: "lproj") != nil }
            .sorted { nativeName($0).localizedCaseInsensitiveCompare(nativeName($1)) == .orderedAscending }
        return [.system] + codes.map(AppLanguage.init(rawValue:))
    }

    var id: String { rawValue }

    var displayName: String {
        self == .system ? String(localized: "System") : Self.nativeName(rawValue)
    }

    /// Locale to inject into the SwiftUI environment. `nil` means "let SwiftUI
    /// inherit the system locale" (the default behavior).
    var locale: Locale? {
        self == .system ? nil : Locale(identifier: rawValue)
    }

    /// The language's own name ("Deutsch", "日本語"), so a user can find it
    /// whatever language the UI is in right now.
    private static func nativeName(_ code: String) -> String {
        let name = Locale(identifier: code).localizedString(forIdentifier: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

extension View {
    /// Apply a user-chosen language at the root of the view tree.
    @ViewBuilder
    func applyAppLanguage(_ raw: String) -> some View {
        if let locale = AppLanguage(rawValue: raw).locale {
            self.environment(\.locale, locale)
        } else {
            self
        }
    }
}

/// The SwiftUI environment locale only reaches `Text`. `String(localized:)`,
/// UIKit and system-drawn UI (alert buttons, share sheet) use the process
/// language, which iOS reads from `AppleLanguages` at launch. Writing the pick
/// there makes the whole app follow it from the next launch.
enum LanguageOverride {
    static func persist(_ raw: String) {
        if raw == AppLanguage.system.rawValue {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([raw], forKey: "AppleLanguages")
        }
    }
}
