import Foundation

/// Application Support subfolders. Everything lives under `Mangaki/`.
enum AppDirectories {
    static let root = "Mangaki"
    static let database = root
    static let downloads = "\(root)/manga"
    static let localImports = "\(root)/local"
    static let config = root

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

    // MARK: - Paths stored in the database

    /// The container path changes across reinstalls, restores and device migrations, so
    /// the database stores paths relative to Application Support and resolves them here.
    private static let applicationSupport: URL =
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    /// Relative for anything under Application Support, absolute otherwise.
    static func storedPath(for url: URL) -> String {
        let base = applicationSupport.path + "/"
        let path = url.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }

    /// Inverse of `storedPath(for:)`. Absolute paths pointing into a (stale) Application
    /// Support are re-anchored on the current one; anything else is used as is.
    static func resolve(storedPath: String) -> URL {
        guard storedPath.hasPrefix("/") else {
            return applicationSupport.appendingPathComponent(storedPath)
        }
        let marker = "/Library/Application Support/"
        if let range = storedPath.range(of: marker) {
            return applicationSupport.appendingPathComponent(String(storedPath[range.upperBound...]))
        }
        return URL(fileURLWithPath: storedPath)
    }

    /// Re-anchors a stored `file://` URL (Local cover URLs persist as absolute strings).
    static func rebase(_ url: URL) -> URL {
        url.isFileURL ? resolve(storedPath: url.path) : url
    }
}
