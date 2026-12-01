import Foundation

/// The server software the URL points at.
enum PersonalServerKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case komga

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .komga: return "Komga"
        }
    }
}

/// A user-added personal manga server. The password lives in Keychain keyed by `id`,
/// so a backup of the app container doesn't leak credentials.
struct PersonalServerConfig: Codable, Identifiable, Sendable, Equatable {
    /// Also the suffix of the source ID (`komga:<uuid>`), so two servers of one kind coexist.
    let id: String
    let kind: PersonalServerKind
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
