import Foundation

/// The sources this device has, rendered by both the Sources screen and the
/// onboarding picker: the caller's descriptors plus the user's personal servers.
/// Duplicate ids collapse onto the later, more specific entry.
///
/// Database-free on purpose: seeding rows and applying the user's order are caller
/// policy, and onboarding must not write at all.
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
                description: ([config.kind.displayName, config.baseURL.hostWithPort] + [config.username].compactMap { $0 })
                    .joined(separator: " · "),
                language: "any", nsfw: false, config: nil, lastSyncAt: nil
            )
        }

        return Array(byID.values)
    }

    /// Local stays pinned first, the rest follow the persisted `display_order`. Rows
    /// missing from the map (a new server not yet seeded) go to the alphabetical tail.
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
