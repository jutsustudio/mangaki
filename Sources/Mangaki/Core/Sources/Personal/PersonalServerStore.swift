import Foundation
import Security

/// Persists the user's list of personal manga servers (Komga) and their credentials. Non-secret config goes to
/// `Application Support/Mangaki/personal-servers.json`; passwords go to
/// Keychain.
actor PersonalServerStore {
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

    func all() async -> [PersonalServerConfig] {
        guard let url = try? configFileURL,
              fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let configs = try? decoder.decode([PersonalServerConfig].self, from: data) else {
            return []
        }
        return configs
    }

    func save(_ config: PersonalServerConfig, password: String?) async throws {
        var current = await all()
        if let idx = current.firstIndex(where: { $0.id == config.id }) {
            current[idx] = config
        } else {
            current.append(config)
        }
        try await write(current)
        // `nil` means "leave the stored password alone" (e.g. renaming a
        // server); an explicit empty string clears it.
        if let password {
            if password.isEmpty {
                PasswordKeychain.remove(config.id)
            } else {
                try PasswordKeychain.set(password, for: config.id)
            }
        }
    }

    func remove(_ id: String) async throws {
        var current = await all()
        current.removeAll { $0.id == id }
        try await write(current)
        PasswordKeychain.remove(id)
    }

    /// Synchronous Keychain read — used by `KomgaSource` to build
    /// authorisation headers on each request without paying an actor hop.
    nonisolated func password(for id: String) -> String? {
        PasswordKeychain.get(id)
    }

    private func write(_ configs: [PersonalServerConfig]) async throws {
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

    static func set(_ password: String, for account: String) throws {
        remove(account)
        var q = query(account)
        q[kSecValueData] = Data(password.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func remove(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
