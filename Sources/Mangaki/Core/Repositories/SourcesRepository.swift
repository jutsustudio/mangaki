import Foundation
import GRDB

/// Source-table descriptor surfaced to UI. Mirrors what the Sources screen shows
/// in listings (icon, language, age-rating). Authoritative source of truth for
/// whether the user has opted into a given source.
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
    /// User-controlled position in the source list. Lower values surface
    /// first across the app (Sources, Browse search, picker chips).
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

    /// Returns `[id → display_order]` for every known source. Used at
    /// bootstrap so `SourceRegistry` can sort its in-memory list to
    /// match the user's preference.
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

    /// Drop a source row after its server was removed.
    ///
    /// `manga.source_id` is declared `ON DELETE CASCADE`, so a plain DELETE
    /// would take the whole cached catalogue with it — and through the
    /// chapter / page / download_item / progress chains, every downloaded
    /// chapter and reading bookmark too. A source that still owns manga is
    /// therefore only disabled: the library survives re-adding the same
    /// server, and the row disappears on the next removal after the
    /// cached titles were evicted.
    func delete(id: String) async throws {
        try await database.write { db in
            let ownsManga = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM manga WHERE source_id = ?)",
                arguments: [id]
            ) ?? false
            if ownsManga {
                try db.execute(
                    sql: "UPDATE source SET enabled = 0 WHERE id = ?",
                    arguments: [id]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM source WHERE id = ?",
                    arguments: [id]
                )
            }
        }
    }

    /// Persist the user's chosen ordering. `orderedIDs[i]` gets
    /// `display_order = i`. IDs not in the array are left untouched so
    /// passing the visible subset (e.g. "all currently installed") never
    /// stomps unknown rows.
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

    /// Upsert a built-in source descriptor — keeps the user-controlled `enabled`
    /// column intact on re-runs. Used at bootstrap to register what the app
    /// binary actually carries; later this will be replaced by a remote manifest.
    func upsertDescriptor(_ descriptor: SourceDescriptor) async throws {
        try await database.write { db in
            try Self.upsert(descriptor, in: db)
        }
    }

    /// Seed several descriptors in one transaction. Bootstrap registers the
    /// bundled catalog plus every runtime source (personal
    /// servers) so the `manga.source_id` foreign key always resolves;
    /// one write per source meant a dozen synchronisations on launch.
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

/// Static metadata for a source carried in the app binary. Used to seed the
/// `source` table at bootstrap so the Sources screen can render even when the
/// app is offline.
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
