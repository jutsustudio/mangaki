import Foundation
import GRDB

actor SettingsService {
    private let database: DatabaseManager
    init(database: DatabaseManager) { self.database = database }

    func string(_ key: String) async throws -> String? {
        try await database.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key])
        }
    }

    func setString(_ key: String, _ value: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "INSERT INTO settings (key, value, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
                arguments: [key, value, Date()]
            )
        }
    }
}
