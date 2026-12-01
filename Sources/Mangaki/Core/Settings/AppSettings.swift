import Foundation

/// Global UI-toggle settings in `UserDefaults`, read by views via
/// `@AppStorage(AppSettings.<key>)`. Per-manga state (reader mode overrides) lives in
/// the SQLite `settings` table via `SettingsService`.
enum AppSettings {
    /// Key strings are persisted in users' defaults: never rename them.
    static let language          = "app.language"
    static let nsfw              = "library.show_nsfw"
    static let readingKeepScreen = "reading.keepScreenOn"
    static let downloadsWifiOnly = "downloads.wifiOnly"
    static let downloadsCapBytes = "downloads.capBytes"

    /// In-app dim overlay, 0…1 where 1 = no dim; darkens below the system minimum brightness.
    static let readerBrightness  = "reader.brightness"
    /// `NovelFontSize.rawValue`, global across all novels.
    static let readerNovelFont   = "reader.novelFont"
    /// `ReaderTapZones`; a centre tap always toggles the reader chrome.
    static let readerTapZones    = "reader.tapZones"
    /// `ReaderBackground`.
    static let readerBackground  = "reader.background"
    /// Vertical gap between pages in webtoon mode, in points.
    static let readerWebtoonGap  = "reader.webtoonGap"
    /// Small "3 / 20" badge at the bottom while the chrome is hidden.
    static let readerPageNumber  = "reader.showPageNumber"
    /// Prefixes titles lacking their number with "Ch. 12 · " (`ChapterLabel`).
    static let chapterNumbers    = "chapters.numberTitles"

    /// Registered so non-View `UserDefaults` reads see the same defaults as `@AppStorage`.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            readingKeepScreen: true,
            downloadsWifiOnly: true,
            downloadsCapBytes: 5 * 1024 * 1024 * 1024,
            readerBrightness: 1.0,
            readerNovelFont: NovelFontSize.medium.rawValue,
            readerTapZones: ReaderTapZones.edges.rawValue,
            readerBackground: ReaderBackground.black.rawValue,
            readerWebtoonGap: 0.0,
            readerPageNumber: false,
            chapterNumbers: true,
        ])
    }

    /// Locale of the user's in-app language pick, or the system one.
    ///
    /// The in-app language switch goes through the SwiftUI environment, which only reaches
    /// `Text`; `String(localized:)` in model code follows the process language. Those call
    /// sites pass `localizationBundle` (translation table) and `effectiveLocale`
    /// (interpolation formatting). Stored values are locale identifiers (`"en"`, `"ru"`,
    /// `"system"`), so no mapping is needed.
    static var effectiveLocale: Locale {
        guard let raw = selectedLanguageCode else { return .current }
        return Locale(identifier: raw)
    }

    static var localizationBundle: Bundle {
        guard let raw = selectedLanguageCode,
              let path = Bundle.main.path(forResource: raw, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }

    private static var selectedLanguageCode: String? {
        guard let raw = UserDefaults.standard.string(forKey: language),
              !raw.isEmpty, raw != AppLanguage.system.rawValue else { return nil }
        return raw
    }
}

/// Font-size steps for the novel reader, applied as CSS in `NovelChapterHTML`.
enum NovelFontSize: String, CaseIterable, Identifiable {
    case small, medium, large, xlarge

    var id: String { rawValue }

    var displayLabel: String {
        let locale = AppSettings.effectiveLocale
        switch self {
        case .small:  return String(localized: "Small", bundle: AppSettings.localizationBundle, locale: locale)
        case .medium: return String(localized: "Medium", bundle: AppSettings.localizationBundle, locale: locale)
        case .large:  return String(localized: "Large", bundle: AppSettings.localizationBundle, locale: locale)
        case .xlarge: return String(localized: "Extra large", bundle: AppSettings.localizationBundle, locale: locale)
        }
    }

    var cssBasePx: Int {
        switch self {
        case .small:  return 16
        case .medium: return 19
        case .large:  return 22
        case .xlarge: return 26
        }
    }
}

/// Edge-tap behaviour in the paged reader. Webtoon mode ignores it: there
/// only a centre tap does anything, so stray taps while scrolling never jump.
enum ReaderTapZones: String, CaseIterable, Identifiable {
    case off, edges, inverted

    var id: String { rawValue }

    static var current: ReaderTapZones {
        UserDefaults.standard.string(forKey: AppSettings.readerTapZones).flatMap(Self.init) ?? .edges
    }
}

enum ReaderBackground: String, CaseIterable, Identifiable {
    case black, gray, white

    var id: String { rawValue }

    static var current: ReaderBackground {
        UserDefaults.standard.string(forKey: AppSettings.readerBackground).flatMap(Self.init) ?? .black
    }
}
