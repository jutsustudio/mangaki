import Foundation
import Combine

/// In-memory registry of source instances + opt-in state.
///
/// All sources are registered at bootstrap so titles imported from a now-disabled
/// source still open; `enabledIDs` (set on the Sources screen) gates Browse,
/// Library-Import and Settings flows.
@MainActor
final class SourceRegistry: ObservableObject {
    /// Registration order is preserved so Browse picks the same default source on
    /// every launch. `@Published` so `applyDisplayOrder` invalidates observers.
    @Published private var ordered: [MangaSource] = []
    private var byID: [String: MangaSource] = [:]
    @Published private(set) var enabledIDs: Set<String> = []

    func register(_ source: MangaSource) {
        guard byID[source.id] == nil else { return }
        ordered.append(source)
        byID[source.id] = source
    }

    func applyEnabled(_ ids: Set<String>) {
        enabledIDs = ids
    }

    /// Resorts to the display order persisted in the `source` table; IDs missing
    /// from the map go to the tail in registration order.
    func applyDisplayOrder(_ orderMap: [String: Int]) {
        let unknownOrder = Int.max
        // Tie-break on the current index: Swift's `sort` is not stable.
        ordered = ordered.enumerated()
            .sorted { lhs, rhs in
                let lo = orderMap[lhs.element.id] ?? unknownOrder
                let ro = orderMap[rhs.element.id] ?? unknownOrder
                return lo == ro ? lhs.offset < rhs.offset : lo < ro
            }
            .map(\.element)
    }

    func setEnabled(_ sourceID: String, enabled: Bool) {
        if enabled { enabledIDs.insert(sourceID) }
        else        { enabledIDs.remove(sourceID) }
    }

    /// Drops the instance and its enabled flag when a personal server is deleted,
    /// so Browse stops offering it.
    func unregister(id: String) {
        guard byID.removeValue(forKey: id) != nil else { return }
        ordered.removeAll { $0.id == id }
        enabledIDs.remove(id)
        objectWillChange.send()
    }

    /// Returns the instance regardless of enabled state so imported titles keep
    /// working when their source is toggled off; check `isEnabled(_:)` for "browseable now".
    func source(id: String) -> MangaSource? {
        byID[id]
    }

    func isEnabled(_ sourceID: String) -> Bool {
        enabledIDs.contains(sourceID)
    }

    /// All sources regardless of enabled state.
    func allSources() -> [MangaSource] {
        ordered
    }

    /// Enabled sources in registration order; what Browse and source pickers iterate.
    func enabledSources() -> [MangaSource] {
        ordered.filter { enabledIDs.contains($0.id) }
    }

    /// Resolves the owner of a composite ID (`"{sourceID}:{remoteID}"`). Source IDs can
    /// contain `:` (`"komga:<uuid>"`), so this takes the longest registered prefix,
    /// not the text before the first colon.
    func source(forCompositeID id: String) -> MangaSource? {
        if let exact = byID[id] { return exact }
        var bestKey: String?
        for key in byID.keys where !key.isEmpty && id.hasPrefix(key + ":") {
            if bestKey == nil || key.count > bestKey!.count {
                bestKey = key
            }
        }
        return bestKey.flatMap { byID[$0] }
    }

    func fileImporter() -> LocalImporting? {
        ordered.compactMap { $0 as? LocalImporting }.first
    }
}

extension MangaSummary {
    static func compositeID(sourceID: String, remoteID: String) -> String {
        "\(sourceID):\(remoteID)"
    }

    /// Splits a composite ID without the registry: longest built-in source-ID prefix,
    /// then personal-server shape, then the first colon. Personal-server IDs
    /// (`"<kind>:<uuid>"`) are recognised structurally because the UUID exists only at runtime.
    static func decompose(_ id: String) -> (sourceID: String, remoteID: String)? {
        decompose(id, knownSourceIDs: builtinSourceIDs)
    }

    /// Cached: `decompose` runs once per chapter while mapping a chapter list.
    private static let builtinSourceIDs: [String] = SourceID.allCases.map(\.rawValue)

    /// Splits against known source IDs, longest prefix wins:
    /// `"komga:<uuid>:<series>"` with `["komga:<uuid>"]` yields `<series>` as `remoteID`.
    static func decompose(
        _ id: String,
        knownSourceIDs: some Sequence<String>
    ) -> (sourceID: String, remoteID: String)? {
        if let match = longestPrefixMatch(id, in: knownSourceIDs) { return match }
        if let personal = personalServerComposite(id) { return personal }
        guard let colon = id.firstIndex(of: ":") else { return nil }
        let sourceID = String(id[..<colon])
        let remoteID = String(id[id.index(after: colon)...])
        guard !sourceID.isEmpty, !remoteID.isEmpty else { return nil }
        return (sourceID, remoteID)
    }

    private static func longestPrefixMatch(
        _ id: String,
        in knownSourceIDs: some Sequence<String>
    ) -> (sourceID: String, remoteID: String)? {
        var best: String?
        for candidate in knownSourceIDs where !candidate.isEmpty {
            guard id.hasPrefix(candidate + ":") else { continue }
            if best == nil || candidate.count > best!.count {
                best = candidate
            }
        }
        guard let best else { return nil }
        let remoteID = String(id.dropFirst(best.count + 1))
        guard !remoteID.isEmpty else { return nil }
        return (best, remoteID)
    }

    /// `"komga:<uuid>:<remoteID>"` → `("komga:<uuid>", "<remoteID>")`.
    private static func personalServerComposite(
        _ id: String
    ) -> (sourceID: String, remoteID: String)? {
        let parts = id.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3,
              PersonalServerKind(rawValue: String(parts[0])) != nil,
              UUID(uuidString: String(parts[1])) != nil,
              !parts[2].isEmpty
        else { return nil }
        return ("\(parts[0]):\(parts[1])", String(parts[2]))
    }
}
