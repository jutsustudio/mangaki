import Foundation

extension String {
    /// `nil` when the string is empty — useful for DTO decoders where API
    /// often emits `""` instead of omitting the key.
    var nonEmpty: String? { isEmpty ? nil : self }
}
