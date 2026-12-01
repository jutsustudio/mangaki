import Foundation

extension KeyedDecodingContainer {
    /// Decodes an array element-by-element, dropping nodes that fail so one malformed
    /// node doesn't fail the whole page. A missing or `null` key decodes to `[]`.
    func decodeLossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> [T] {
        (try decodeIfPresent([FailableDecodable<T>].self, forKey: key) ?? []).compactMap(\.value)
    }
}
