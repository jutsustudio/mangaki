import Foundation

/// A personal server handed to the app in one piece, so nobody types an address
/// and a password on a phone keyboard:
///
/// - `mangaki://add-server?url=http://192.168.0.5:25600&user=reader&password=…&name=…`,
///   opened from a QR code (tanaki prints one with `tanaki connect`) or a link;
/// - `http://reader:secret@192.168.0.5:25600`, pasted into the URL field.
struct ServerLink: Identifiable, Equatable {
    var url: URL
    var username: String?
    var password: String?
    var name: String?

    var id: String { url.absoluteString + (username ?? "") }

    /// Parses either form; nil for anything else.
    init?(_ url: URL) {
        if url.scheme?.lowercased() == "mangaki" {
            guard url.host == "add-server",
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let raw = items.first(where: { $0.name == "url" })?.value,
                  let server = URL(string: raw),
                  let parsed = ServerLink(server)
            else { return nil }
            let value = { (key: String) in items.first(where: { $0.name == key })?.value.flatMap { $0.isEmpty ? nil : $0 } }
            self = parsed
            username = value("user") ?? parsed.username
            password = value("password") ?? parsed.password
            name = value("name")
            return
        }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.host?.isEmpty == false
        else { return nil }
        username = parts.user.flatMap { $0.isEmpty ? nil : $0 }
        password = parts.password.flatMap { $0.isEmpty ? nil : $0 }
        parts.user = nil
        parts.password = nil
        guard let clean = parts.url else { return nil }
        self.url = clean
    }

    /// The pasted text, when it is a link that carries more than a plain address.
    init?(pasted text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let link = ServerLink(url),
              link.username != nil || link.password != nil || url.scheme?.lowercased() == "mangaki"
        else { return nil }
        self = link
    }

    /// A default name when the user leaves it empty: the host, so two servers stay apart.
    static func defaultName(for url: URL) -> String {
        url.host ?? "Komga"
    }
}
