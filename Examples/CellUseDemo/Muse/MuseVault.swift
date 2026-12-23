import Foundation
import Security

/// Keeps the Muse link in this iPhone's Keychain. It never syncs or leaves the device.
enum MuseVault {
    private static func query(_ suffix: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Skydive") + suffix,
         kSecAttrAccount as String: account]
    }
    private static var link: [String: Any] { query(".muse", "link") }

    static func load() -> MusePairingRecord? {
        var item: CFTypeRef?
        let search = link.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(MusePairingRecord.self, from: data)
    }

    static func save(_ record: MusePairingRecord) -> Bool {
        guard let data = try? JSONEncoder().encode(record) else { return false }
        let values: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        // Update in place, so a failure never loses the working link.
        let status = SecItemUpdate(link as CFDictionary, values as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(link.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func clear() { SecItemDelete(link as CFDictionary) }

    /// Skydive no longer talks to OpenAI, so its saved ChatGPT sign-in is removed.
    static func removeChatGPTSignIn() { SecItemDelete(query(".chatgpt", "session") as CFDictionary) }

    /// `Scripts/link-muse.sh` copies the link here over the cable. Move it into the Keychain and delete the file.
    static func importStagedLink() -> MusePairingRecord? {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let file = folder.appendingPathComponent("muse-pairing.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let record = try? JSONDecoder().decode(MusePairingRecord.self, from: data), accept(record) else { return nil }
        return record
    }

    /// Keeps a new link, if it is complete and leads to Muse.
    static func accept(_ record: MusePairingRecord) -> Bool {
        !record.node_id.isEmpty && !record.access_token.isEmpty && !record.refresh_token.isEmpty
            && MuseServerHosts.apiAllowed(record.api_url_v2) && MuseServerHosts.noiseAllowed(record.noise_host) && save(record)
    }
}
