import Foundation
import GRDB

actor DatabaseManager {
    /// `nil` until `open()` succeeds. `read`/`write` throw `.notOpened` instead of trapping,
    /// so a stray background call (BGTask, preview, retried bootstrap) cannot crash on a closed store.
    private var pool: DatabasePool?

    /// `path` lets tests run against a throwaway file.
    /// Idempotent: a second `bootstrap()` (extra scene, re-created `RootView`) reuses the
    /// open pool, since two pools on one file do not serialise writers and surface `SQLITE_BUSY`.
    func open(path: String? = nil) async throws {
        guard pool == nil else { return }
        let fileURL = try path.map(URL.init(fileURLWithPath:)) ?? Self.databaseFileURL()

        var config = Configuration()
        config.foreignKeysEnabled = true
        // WAL is persistent on the file, so it is set in the pool configuration: a per-connection
        // `PRAGMA journal_mode = WAL` needs an exclusive lock and can fail with BUSY.
        config.journalMode = .wal
        // Wait for the writer: callers wrap writes in `try?`, so an immediate BUSY would drop progress silently.
        config.busyMode = .timeout(5)
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }

        let pool = try DatabasePool(path: fileURL.path, configuration: config)
        try Migrator.shared.migrate(pool)
        self.pool = pool
    }

    static func databaseFileURL() throws -> URL {
        try AppDirectories.url(AppDirectories.database)
            .appendingPathComponent("manga.sqlite")
    }

    func read<T: Sendable>(_ block: @escaping @Sendable (Database) throws -> T) async throws -> T {
        guard let pool = self.pool else { throw DatabaseManagerError.notOpened }
        return try await pool.read(block)
    }

    func write<T: Sendable>(_ block: @escaping @Sendable (Database) throws -> T) async throws -> T {
        guard let pool = self.pool else { throw DatabaseManagerError.notOpened }
        return try await pool.write(block)
    }
}

enum DatabaseManagerError: LocalizedError {
    case notOpened

    var errorDescription: String? {
        switch self {
        case .notOpened:
            return String(localized: "The library database is not open yet.")
        }
    }
}
