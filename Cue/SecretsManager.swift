//
//  SecretsManager.swift
//  Cue
//
//  Loads API keys and secrets from Secrets.plist (not committed to git)
//

import Foundation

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
