//
//  SecretsManager.swift
//  Cue
//
//  Loads API keys and secrets from Secrets.plist (not committed to git)
//

import Foundation
import Security

class SecretsManager {
    static let shared = SecretsManager()

    private var secrets: [String: Any] = [:]

    private init() {
        loadSecrets()
    }

    private func loadSecrets() {
        guard let path = Bundle.main.path(forResource: "Secrets", ofType: "plist"),
              let dict = NSDictionary(contentsOfFile: path) as? [String: Any] else {
            print("Warning: Secrets.plist not found. API keys will not be available.")
            return
        }
        secrets = dict
        print("Loaded secrets from Secrets.plist")
    }

    var youTubeOAuthClientID: String? {
        secrets["YouTubeOAuthClientID"] as? String
    }

    var youTubeAPIKey: String? {
        secrets["YouTubeAPIKey"] as? String
    }

    // Generic value accessor for any key
    func value(forKey key: String) -> String? {
        secrets[key] as? String
    }
}

enum CloudCredential {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Explore.Cue.cloudFiles",
         kSecAttrAccount as String: account]
    }

    static func load(_ account: String) -> String? {
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &value)
        if status == errSecSuccess, let data = value as? Data {
            return String(data: data, encoding: .utf8)
        }
        guard status == errSecItemNotFound, let legacy = UserDefaults.standard.string(forKey: account) else { return nil }
        store(legacy, as: account)
        return legacy
    }

    static func store(_ token: String?, as account: String) {
        let lookup = query(account)
        guard let token else {
            SecItemDelete(lookup as CFDictionary)
            UserDefaults.standard.removeObject(forKey: account)
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(lookup.merging(attributes) { _, updated in updated } as CFDictionary, nil)
        }
        if status == errSecSuccess { UserDefaults.standard.removeObject(forKey: account) }
    }
}
