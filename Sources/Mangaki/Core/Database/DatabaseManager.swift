import Foundation
import GRDB

actor DatabaseManager {
    /// `nil` until `open()` succeeds. Everything reading/writing goes through
    /// `read`/`write`, which throw `.notOpened` instead of trapping — a stray
    /// background call (BGTask, preview, retried bootstrap) must not turn a
    /// closed store into an `Unexpectedly found nil` crash.
    private var pool: DatabasePool?

    /// Open the store. `path` exists so tests can run against a throwaway file
    /// instead of the one real library — without it every database-level test
    /// would have to mutate the real `manga.sqlite`, which is why there were
    /// none.
    ///
    /// Idempotent: a second `bootstrap()` (extra scene, re-created `RootView`)
    /// reuses the open pool. Two pools on one file would not serialise their
    /// writers and every concurrent write would surface as `SQLITE_BUSY`.
    func open(path: String? = nil) async throws {
        guard pool == nil else { return }
        let fileURL = try path.map(URL.init(fileURLWithPath:)) ?? Self.databaseFileURL()

        var config = Configuration()
        config.foreignKeysEnabled = true
        // WAL is a persistent property of the database file, so it belongs in
        // the pool configuration: running `PRAGMA journal_mode = WAL` per
        // connection needs an exclusive lock and can fail with BUSY when
        // readers are already connected.
        config.journalMode = .wal
        // Wait for the writer instead of failing instantly. Callers wrap their
        // writes in `try?`, so an immediate BUSY silently dropped progress.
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
