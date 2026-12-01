import Foundation

/// Single source of truth for global UI-toggle settings, backed by
/// `UserDefaults`. Per-manga / per-key state (reader mode overrides) still
/// lives in the SQLite `settings` table via `SettingsService` — it's not
/// suitable for a fixed key set.
///
/// SwiftUI views read via `@AppStorage(AppSettings.<key>)` so changes
/// propagate without a manual VM wire-up.
enum AppSettings {
    /// Per-key string identifiers. Keep flat — every settings change is
    /// one line in this file. Existing keys are preserved verbatim so we
    /// don't migrate user preferences across versions.
    static let language          = "app.language"
    static let nsfw              = "library.show_nsfw"
    static let readingKeepScreen = "reading.keepScreenOn"
    static let downloadsWifiOnly = "downloads.wifiOnly"
    static let downloadsCapBytes = "downloads.capBytes"

    /// In-app reading dim overlay (0…1, where 1 = no dim). Stored as Double.
    /// Lets the user darken the reader below the system min brightness
    /// without changing system-wide brightness.
    static let readerBrightness  = "reader.brightness"
    /// Discrete font-size step for the light-novel reader (S/M/L/XL),
    /// stored as `NovelFontSize.rawValue`. Global across all novels.
    static let readerNovelFont   = "reader.novelFont"
    /// What a tap on the left/right edge of a page does (`ReaderTapZones`).
    /// A tap in the centre always toggles the reader chrome.
    static let readerTapZones    = "reader.tapZones"
    /// Colour behind and between pages (`ReaderBackground`).
    static let readerBackground  = "reader.background"
    /// Vertical gap between pages in webtoon mode, in points.
    static let readerWebtoonGap  = "reader.webtoonGap"
    /// Small "3 / 20" badge at the bottom while the chrome is hidden.
    static let readerPageNumber  = "reader.showPageNumber"
    /// Prefix chapter titles that don't mention their number with
    /// "Ch. 12 · " (`ChapterLabel`). Global across sources.
    static let chapterNumbers    = "chapters.numberTitles"

    /// Defaults consumed by `@AppStorage(_, store:)` and direct UserDefaults
    /// reads (from non-View code paths).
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

    /// Locale matching the user's in-app language pick, or `nil` for "follow
    /// the system".
    ///
    /// The app switches language through the SwiftUI environment, which only
    /// reaches `Text`/`LocalizedStringKey`. Model code that builds strings with
    /// `String(localized:)` resolves against the process language and would
    /// stay on the system language, mixing Russian status names into an
    /// English UI. Those call sites pass `localizationBundle` (picks the
    /// translation table) and `effectiveLocale` (formats interpolations).
    /// The stored raw values are locale identifiers themselves (`"en"`,
    /// `"ru"`, `"system"`), so no mapping table is needed here.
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

/// Discrete font-size steps for the novel reader. Translates to a CSS
/// `font-size` in `NovelChapterHTML` and a label in the settings sheet.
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

    /// CSS base font-size in px applied to `body` in the novel shell.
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
