import Foundation

extension KeyedDecodingContainer {
    /// Decodes an array element-by-element, keeping the nodes that decode and
    /// dropping the ones that don't. A single malformed node in a 20-item
    /// search page should drop that card, not fail the whole page (which used
    /// to surface as "Network error" in the UI).
    ///
    /// A missing or `null` key decodes to `[]` — the same lenient behaviour
    /// every source DTO needs.
    func decodeLossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> [T] {
        (try decodeIfPresent([FailableDecodable<T>].self, forKey: key) ?? []).compactMap(\.value)
    }
}
