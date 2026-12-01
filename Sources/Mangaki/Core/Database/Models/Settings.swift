import Foundation

/// Keys for the SQLite-backed `settings` table (per-manga reader settings only).
enum SettingsKey {
    /// Value is `"mode|direction"`, persisted only for a non-`.auto` choice; otherwise the
    /// reader infers from `mangaType` and page aspect.
    static func readerOverride(mangaID: String) -> String {
        "reader.override.\(mangaID)"
    }

    /// Value is a string-encoded `Float` in 0.5…1.0 (e.g. `"0.75"`) capping page width on tablets.
    static func readerContentWidth(mangaID: String) -> String {
        "reader.contentWidth.\(mangaID)"
    }

    static func allKeys(mangaID: String) -> [String] {
        [readerOverride(mangaID: mangaID), readerContentWidth(mangaID: mangaID)]
    }
}
