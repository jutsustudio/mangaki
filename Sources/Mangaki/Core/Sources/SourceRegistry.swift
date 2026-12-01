import Foundation
import Combine

/// In-memory registry of source instances + opt-in state.
///
/// All known sources are registered at bootstrap (so library titles imported
/// from a now-disabled source can still be opened from the cache). Whether a
/// source appears in Browse / Library-Import / Settings flows is gated by
/// `enabledIDs` — controlled by the user via the Sources screen.
@MainActor
final class SourceRegistry: ObservableObject {
    /// Ordered list — registration order is preserved so Browse picks the
    /// same default source on every launch. Dict-
    /// backed lookup is built lazily on top.
    ///
    /// `@Published` so `applyDisplayOrder` invalidates observers without a
    /// manual `objectWillChange.send()` that new code could forget.
    @Published private var ordered: [MangaSource] = []
    private var byID: [String: MangaSource] = [:]
    @Published private(set) var enabledIDs: Set<String> = []

    func register(_ source: MangaSource) {
        guard byID[source.id] == nil else { return }
        ordered.append(source)
        byID[source.id] = source
    }

    /// Apply the persisted enabled set (loaded from the `source` table).
    func applyEnabled(_ ids: Set<String>) {
        enabledIDs = ids
    }

    /// Resort the registry to match the user-controlled display order
    /// persisted in the `source` table. IDs missing from the map go to
    /// the tail in registration order. Drives the order of Browse search
    /// sections and any source-picker UI.
    func applyDisplayOrder(_ orderMap: [String: Int]) {
        let unknownOrder = Int.max
        // Tie-break on the current index: `sort` is not stable in Swift, and
        // without it the relative order of the "unknown" sources changed on
        // every launch.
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

    /// Drop a source instance entirely. Used when a personal server is
    /// deleted: the instance, its enabled flag and its slot in the display
    /// order all have to disappear, otherwise Browse keeps offering a server
    /// that no longer exists.
    func unregister(id: String) {
        guard byID.removeValue(forKey: id) != nil else { return }
        ordered.removeAll { $0.id == id }
        enabledIDs.remove(id)
        objectWillChange.send()
    }

    /// Lookup by id — returns the instance regardless of enabled state so
    /// already-imported library titles keep working when their source is
    /// toggled off. Callers that need "browseable now" semantics should also
    /// check `isEnabled(_:)`.
    func source(id: String) -> MangaSource? {
        byID[id]
    }

    func isEnabled(_ sourceID: String) -> Bool {
        enabledIDs.contains(sourceID)
    }

    /// All sources (regardless of enabled state). Used for diagnostics /
    /// detail-screen routing.
    func allSources() -> [MangaSource] {
        ordered
    }

    /// Sources the user has opted into, in stable registration order. This
    /// is what Browse and any source-picker UI should iterate.
    func enabledSources() -> [MangaSource] {
        ordered.filter { enabledIDs.contains($0.id) }
    }

    /// Resolve the source that owns a composite ID (`"{sourceID}:{remoteID}"`).
    ///
    /// Source IDs can themselves contain `:` — a personal Komga server uses
    /// `"komga:<uuid>"` — so the split has to pick the longest registered
    /// source-ID prefix rather than the text before the first colon. The old
    /// first-colon split made every Komga title unresolvable.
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

    /// First source that can import files from device storage. Local is the
    /// only one today, but factoring through a protocol avoids `as? LocalSource`
    /// downcasts in feature code.
    func fileImporter() -> LocalImporting? {
        ordered.compactMap { $0 as? LocalImporting }.first
    }
}

extension MangaSummary {
    static func compositeID(sourceID: String, remoteID: String) -> String {
        "\(sourceID):\(remoteID)"
    }

    /// Split a composite ID without access to the registry.
    ///
    /// Longest built-in source-ID prefix wins, then the first colon
    /// (`"<source>:<remoteID>"`). Personal-server IDs are
    /// `"<kind>:<uuid>"`; that shape is recognised structurally (the middle
    /// segment is a UUID) because the UUID only exists at runtime.
    static func decompose(_ id: String) -> (sourceID: String, remoteID: String)? {
        decompose(id, knownSourceIDs: builtinSourceIDs)
    }

    /// Cached: `decompose` runs once per chapter while mapping a chapter list.
    private static let builtinSourceIDs: [String] = SourceID.allCases.map(\.rawValue)

    /// Split a composite ID against a known set of source IDs (the registry,
    /// or a single source's own id). Picks the longest matching prefix, so
    /// `"komga:<uuid>:<series>"` with `["komga:<uuid>"]` yields the series
    /// UUID as `remoteID` instead of the mangled `"<uuid>:<series>"`.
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
