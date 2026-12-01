import Foundation

enum AppInfo {
    /// Marketing version (`CFBundleShortVersionString`), used in User-Agents.
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0"
}
