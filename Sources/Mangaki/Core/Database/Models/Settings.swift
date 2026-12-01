import Foundation

/// Keys for the SQLite-backed `settings` table. Currently only the
/// per-manga reader override lives here — UI-toggle settings moved to
/// `AppSettings` (UserDefaults) for `@AppStorage` observation.
enum SettingsKey {
    /// Per-manga reader override key. Stored as `"mode|direction"`.
    /// Only persisted when the user picks a non-`.auto` value — otherwise
    /// the reader keeps inferring from `mangaType` and page aspect.
    static func readerOverride(mangaID: String) -> String {
        "reader.override.\(mangaID)"
    }

    /// Per-manga content-width scale (0.5…1.0). Caps how wide the page
    /// renders on a tablet so manhwa doesn't blow out to the full screen
    /// edge. Stored as a string-encoded `Float` (e.g. `"0.75"`).
    static func readerContentWidth(mangaID: String) -> String {
        "reader.contentWidth.\(mangaID)"
    }

    /// Every per-manga key, for the "remove from library" cleanup.
    static func allKeys(mangaID: String) -> [String] {
        [readerOverride(mangaID: mangaID), readerContentWidth(mangaID: mangaID)]
    }
}
