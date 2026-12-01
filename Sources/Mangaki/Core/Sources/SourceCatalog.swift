import Foundation

/// Builds the "which sources does this device have" list that both the
/// Sources screen and the onboarding picker render.
///
/// The catalog is the union of the caller's descriptors (Local) and the
/// user's personal servers. Duplicate ids collapse onto the later, more
/// specific entry, so a source can't appear twice.
///
/// Deliberately database-free: seeding rows and applying the user's order are
/// caller policy. The Sources screen does both; onboarding must not write at all.
struct SourceCatalog {
    @MainActor
    static func load(
        personalServers: PersonalServerStore,
        registry: SourceRegistry,
        builtIns: [SourceDescriptor]
    ) async -> [SourceRecord] {
        var byID: [String: SourceRecord] = [:]

        for d in builtIns {
            byID[d.id] = SourceRecord(
                id: d.id, name: d.name, baseURL: d.baseURL,
                enabled: registry.isEnabled(d.id), iconURL: d.iconURL,
                description: d.description, language: d.language, nsfw: d.nsfw,
                config: nil, lastSyncAt: nil
            )
        }

        for config in await personalServers.all() {
            byID[config.sourceID] = SourceRecord(
                id: config.sourceID, name: config.name,
                baseURL: config.baseURL.absoluteString,
                enabled: registry.isEnabled(config.sourceID), iconURL: nil,
                // Address and user.
                description: ([config.kind.displayName, config.baseURL.hostWithPort] + [config.username].compactMap { $0 })
                    .joined(separator: " · "),
                language: "any", nsfw: false, config: nil, lastSyncAt: nil
            )
        }

        return Array(byID.values)
    }

    /// Local stays pinned first. Everything else follows the persisted
    /// `display_order`; rows that aren't in the map yet (a freshly added
    /// server, before its row is seeded) fall through to the alphabetical
    /// tail so they still show up.
    static func sortByDisplayOrder(_ rows: [SourceRecord], order: [String: Int]) -> [SourceRecord] {
        rows.sorted { a, b in
            if a.id == SourceID.localRawValue { return true }
            if b.id == SourceID.localRawValue { return false }
            let oa = order[a.id] ?? Int.max
            let ob = order[b.id] ?? Int.max
            if oa != ob { return oa < ob }
            return a.name.localizedCompare(b.name) == .orderedAscending
        }
    }

    static func descriptor(for row: SourceRecord) -> SourceDescriptor {
        SourceDescriptor(
            id: row.id, name: row.name, baseURL: row.baseURL,
            iconURL: row.iconURL, description: row.description,
            language: row.language, nsfw: row.nsfw,
            enabledByDefault: row.id == SourceID.localRawValue
        )
    }
}
