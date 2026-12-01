import Foundation

/// Identifies the server software the URL points at. Currently only
/// Komga is implemented; other servers could share the same config
/// shape with a different REST shape internally.
enum PersonalServerKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case komga

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .komga: return "Komga"
        }
    }
}

/// A user-added personal manga server. Non-sensitive fields live on disk
/// in JSON; the password is stored in Keychain keyed by `id` so a backup
/// of the app's container doesn't leak credentials.
struct PersonalServerConfig: Codable, Identifiable, Sendable, Equatable {
    /// Stable UUID — also used as the suffix of the source ID so two
    /// servers of the same kind can coexist (`komga:<uuid>`).
    let id: String
    let kind: PersonalServerKind
    /// User-chosen display name shown in Sources / Browse picker.
    var name: String
    var baseURL: URL
    var username: String?

    var sourceID: String { "\(kind.rawValue):\(id)" }

    init(
        id: String = UUID().uuidString,
        kind: PersonalServerKind,
        name: String,
        baseURL: URL,
        username: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = baseURL
        self.username = username
    }
}
