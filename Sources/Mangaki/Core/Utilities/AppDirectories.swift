import Foundation

/// Application Support subfolders. Everything lives under `Mangaki/`.
enum AppDirectories {
    static let root = "Mangaki"
    static let database = root
    static let downloads = "\(root)/manga"
    static let localImports = "\(root)/local"
    static let config = root

    /// `Application Support/<relativePath>`. With `create`, the folder is made
    /// on first use and, if requested, excluded from iCloud backup.
    static func url(
        _ relativePath: String,
        create: Bool = true,
        excludeFromBackup: Bool = false
    ) throws -> URL {
        let fm = FileManager.default
        let appSupport = try fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: create
        )
        var dir = appSupport.appendingPathComponent(relativePath, isDirectory: true)
        if create, !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if excludeFromBackup {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try dir.setResourceValues(values)
            }
        }
        return dir
    }
}
