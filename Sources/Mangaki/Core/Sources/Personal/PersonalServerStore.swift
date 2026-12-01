import Foundation
import Security
import os

/// Persists personal manga servers: config in `personal-servers.json` under
/// Application Support, passwords in Keychain.
actor PersonalServerStore {
    private static let log = Logger.mangaki("servers")
    private let fileManager = FileManager.default

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted]
        return e
    }()
    private let decoder = JSONDecoder()

    private var configFileURL: URL {
        get throws {
            try AppDirectories.url(AppDirectories.config)
                .appendingPathComponent("personal-servers.json")
        }
    }

    /// A missing file is an empty list; an unreadable one is logged and also reads as
    /// empty, but `save`/`remove` go through `load()` and refuse to overwrite it, so a
    /// decode bug can't wipe the user's servers.
    func all() async -> [PersonalServerConfig] {
        do {
            return try load()
        } catch {
            Self.log.error("personal-servers.json unreadable: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func save(_ config: PersonalServerConfig, password: String?) async throws {
        var current = try load()
        if let idx = current.firstIndex(where: { $0.id == config.id }) {
            current[idx] = config
        } else {
            current.append(config)
        }
        // Keychain first: a config without its password is a server that fails auth,
        // while a stray Keychain item is harmless. `nil` keeps the stored password
        // (e.g. on rename); an empty string clears it.
        if let password {
            if password.isEmpty {
                PasswordKeychain.remove(config.id)
            } else {
                try PasswordKeychain.set(password, for: config.id)
            }
        }
        try write(current)
    }

    func remove(_ id: String) async throws {
        var current = try load()
        current.removeAll { $0.id == id }
        try write(current)
        PasswordKeychain.remove(id)
    }

    /// Synchronous so `KomgaSource` can build auth headers per request without an actor hop.
    nonisolated func password(for id: String) -> String? {
        PasswordKeychain.get(id)
    }

    private func load() throws -> [PersonalServerConfig] {
        let url = try configFileURL
        guard fileManager.fileExists(atPath: url.path) else { return [] }
        return try decoder.decode([PersonalServerConfig].self, from: Data(contentsOf: url))
    }

    private func write(_ configs: [PersonalServerConfig]) throws {
        let url = try configFileURL
        let data = try encoder.encode(configs)
        try data.write(to: url, options: .atomic)
    }
}

/// Generic-password items for personal servers, one per server id.
private enum PasswordKeychain {
    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: "app.mangaki.ios.personal-server",
         kSecAttrAccount: account]
    }

    static func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Update in place, add only when missing: remove-then-add loses the password if the
    /// add fails. `AfterFirstUnlock` (not `ThisDeviceOnly`) lets the item travel with an
    /// encrypted backup, so a restored device keeps its passwords.
    static func set(_ password: String, for account: String) throws {
        let attributes: [CFString: Any] = [
            kSecValueData: Data(password.utf8),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock
        ]
        var status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query(account).merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func remove(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
