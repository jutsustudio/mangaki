import Foundation
import GRDB

/// Authoritative record of whether the user has opted into a given source.
struct SourceRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "source"

    var id: String
    var name: String
    var baseURL: String?
    var enabled: Bool
    var iconURL: String?
    var description: String?
    var language: String?
    var nsfw: Bool
    var config: String?
    var lastSyncAt: Date?
    /// Lower values surface first across the app (Sources, Browse search, picker chips).
    var displayOrder: Int = 0

    enum CodingKeys: String, CodingKey {
        case id, name
        case baseURL = "base_url"
        case enabled
        case iconURL = "icon_url"
        case description, language, nsfw, config
        case lastSyncAt = "last_sync_at"
        case displayOrder = "display_order"
    }
}

actor SourcesRepository {
    private let database: DatabaseManager

    init(database: DatabaseManager) { self.database = database }

    func all() async throws -> [SourceRecord] {
        try await database.read { db in
            try SourceRecord
                .order(Column("display_order"), Column("name"))
                .fetchAll(db)
        }
    }

    func enabledIDs() async throws -> Set<String> {
        try await database.read { db in
            let records = try SourceRecord.filter(Column("enabled") == true).fetchAll(db)
            return Set(records.map(\.id))
        }
    }

    func orderMap() async throws -> [String: Int] {
        try await database.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, display_order FROM source")
            var map: [String: Int] = [:]
            for row in rows { map[row["id"]] = row["display_order"] }
            return map
        }
    }

    func setEnabled(_ sourceID: String, enabled: Bool) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE source SET enabled = ? WHERE id = ?",
                arguments: [enabled, sourceID]
            )
        }
    }

    /// `manga.source_id` is `ON DELETE CASCADE`, so this also removes the server's cached
    /// catalogue, chapters, downloads and progress; a re-added server gets a fresh id, so
    /// those rows would be unreachable anyway. Call `DownloadCoordinator.removeAll(sourceID:)`
    /// first so the chapter files go too.
    func delete(id: String) async throws {
        try await database.write { db in
            try db.execute(sql: "DELETE FROM source WHERE id = ?", arguments: [id])
        }
    }

    /// `orderedIDs[i]` gets `display_order = i`. IDs not in the array are left untouched,
    /// so passing a visible subset never stomps other rows.
    func setOrder(_ orderedIDs: [String]) async throws {
        try await database.write { db in
            for (idx, id) in orderedIDs.enumerated() {
                try db.execute(
                    sql: "UPDATE source SET display_order = ? WHERE id = ?",
                    arguments: [idx, id]
                )
            }
        }
    }

    /// Keeps the user-controlled `enabled` column intact on re-runs.
    func upsertDescriptor(_ descriptor: SourceDescriptor) async throws {
        try await database.write { db in
            try Self.upsert(descriptor, in: db)
        }
    }

    /// One transaction: per-source writes cost a disk sync each at launch.
    /// Bootstrap registers the bundled catalog plus runtime sources (personal servers)
    /// so the `manga.source_id` foreign key always resolves.
    func upsertDescriptors(_ descriptors: [SourceDescriptor]) async throws {
        guard !descriptors.isEmpty else { return }
        try await database.write { db in
            for descriptor in descriptors {
                try Self.upsert(descriptor, in: db)
            }
        }
    }

    private static func upsert(_ descriptor: SourceDescriptor, in db: Database) throws {
        if let existing = try SourceRecord.fetchOne(db, key: descriptor.id) {
            var record = existing
            record.name = descriptor.name
            record.baseURL = descriptor.baseURL
            record.iconURL = descriptor.iconURL
            record.description = descriptor.description
            record.language = descriptor.language
            record.nsfw = descriptor.nsfw
            try record.update(db)
        } else {
            let record = SourceRecord(
                id: descriptor.id,
                name: descriptor.name,
                baseURL: descriptor.baseURL,
                enabled: descriptor.enabledByDefault,
                iconURL: descriptor.iconURL,
                description: descriptor.description,
                language: descriptor.language,
                nsfw: descriptor.nsfw,
                config: nil,
                lastSyncAt: nil
            )
            try record.insert(db)
        }
    }
}

/// Static metadata for a source carried in the app binary; seeds the `source`
/// table so the Sources screen renders offline.
struct SourceDescriptor: Sendable {
    let id: String
    let name: String
    let baseURL: String?
    let iconURL: String?
    let description: String?
    let language: String?
    let nsfw: Bool
    let enabledByDefault: Bool
}
