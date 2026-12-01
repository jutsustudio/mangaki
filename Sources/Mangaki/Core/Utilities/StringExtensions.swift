import Foundation

extension String {
    /// APIs often emit `""` instead of omitting the key.
    var nonEmpty: String? { isEmpty ? nil : self }
}
