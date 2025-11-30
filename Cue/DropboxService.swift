//
//  DropboxService.swift
//  Cue
//
//  Dropbox integration for browsing and importing audio files
//

import Foundation
import Combine
import AuthenticationServices

struct DropboxFile: Identifiable, Codable {
    let id: String
    let name: String
    let path: String
    let isFolder: Bool
    let size: Int64?
    let modified: Date?

    var formattedSize: String {
        guard let size = size else { return "" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    // Check if this is an audio file
    var isAudioFile: Bool {
        let audioExtensions = ["mp3", "m4a", "wav", "aiff", "flac", "ogg", "aac"]
        let ext = (name as NSString).pathExtension.lowercased()
        return audioExtensions.contains(ext)
    }
}

@MainActor
class DropboxService: NSObject, ObservableObject {
    static let shared = DropboxService()

    @Published var isAuthenticated = false
    @Published var isLoading = false
    @Published var currentPath = ""
    @Published var files: [DropboxFile] = []
    @Published var error: String?

    private var accessToken: String? {
        didSet {
            isAuthenticated = accessToken != nil
            if let token = accessToken {
                UserDefaults.standard.set(token, forKey: "dropboxAccessToken")
            } else {
                UserDefaults.standard.removeObject(forKey: "dropboxAccessToken")
            }
        }
    }

    private var refreshToken: String? {
        didSet {
            if let token = refreshToken {
                UserDefaults.standard.set(token, forKey: "dropboxRefreshToken")
            }
        }
    }

    // Get these from Secrets.plist
    private var appKey: String? {
        SecretsManager.shared.value(forKey: "DropboxAppKey")
    }

    private var appSecret: String? {
        SecretsManager.shared.value(forKey: "DropboxAppSecret")
    }

    var redirectURI: String {
        guard let appKey = appKey else { return "" }
        return "db-\(appKey)://oauth"
    }

    var callbackURLScheme: String {
        guard let appKey = appKey else { return "" }
        return "db-\(appKey)"
    }

    private override init() {
        super.init()
        // Restore token from storage
        accessToken = UserDefaults.standard.string(forKey: "dropboxAccessToken")
        refreshToken = UserDefaults.standard.string(forKey: "dropboxRefreshToken")
    }

    // MARK: - OAuth

    var authURL: URL? {
        guard let appKey = appKey else {
            print("Dropbox: No App Key configured")
            return nil
        }

        var components = URLComponents(string: "https://www.dropbox.com/oauth2/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: appKey),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "token_access_type", value: "offline")
        ]
        return components.url
    }

    func handleCallback(url: URL) async {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            error = "Invalid callback URL"
            return
        }

        await exchangeCodeForToken(code: code)
    }

    private func exchangeCodeForToken(code: String) async {
        guard let appKey = appKey, let appSecret = appSecret else {
            error = "Dropbox credentials not configured"
            return
        }

        isLoading = true
        defer { isLoading = false }

        let url = URL(string: "https://api.dropboxapi.com/oauth2/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "code=\(code)",
            "grant_type=authorization_code",
            "client_id=\(appKey)",
            "client_secret=\(appSecret)",
            "redirect_uri=\(redirectURI)"
        ].joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let response = try JSONDecoder().decode(DropboxTokenResponse.self, from: data)
            accessToken = response.access_token
            refreshToken = response.refresh_token
            print("Dropbox: Successfully authenticated")

            // Load root folder
            await listFolder(path: "")
        } catch {
            self.error = "Failed to authenticate: \(error.localizedDescription)"
            print("Dropbox: Token exchange failed: \(error)")
        }
    }

    func disconnect() {
        accessToken = nil
        refreshToken = nil
        files = []
        currentPath = ""
        isAuthenticated = false
    }

    // MARK: - File Operations

    func listFolder(path: String) async {
        guard let token = accessToken else {
            error = "Not authenticated"
            return
        }

        isLoading = true
        defer { isLoading = false }

        let url = URL(string: "https://api.dropboxapi.com/2/files/list_folder")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "path": path.isEmpty ? "" : path,
            "recursive": false,
            "include_media_info": false,
            "include_deleted": false
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 401 {
                // Token expired, try to refresh
                await refreshAccessToken()
                await listFolder(path: path)
                return
            }

            let result = try JSONDecoder().decode(DropboxListFolderResponse.self, from: data)

            files = result.entries.compactMap { entry -> DropboxFile? in
                let isFolder = entry[".tag"] as? String == "folder"
                return DropboxFile(
                    id: entry["id"] as? String ?? UUID().uuidString,
                    name: entry["name"] as? String ?? "Unknown",
                    path: entry["path_lower"] as? String ?? "",
                    isFolder: isFolder,
                    size: entry["size"] as? Int64,
                    modified: nil
                )
            }.sorted { file1, file2 in
                // Folders first, then by name
                if file1.isFolder != file2.isFolder {
                    return file1.isFolder
                }
                return file1.name.localizedCaseInsensitiveCompare(file2.name) == .orderedAscending
            }

            currentPath = path
            print("Dropbox: Listed \(files.count) items in \(path.isEmpty ? "root" : path)")

        } catch {
            self.error = "Failed to list folder: \(error.localizedDescription)"
            print("Dropbox: List folder failed: \(error)")
        }
    }

    private func refreshAccessToken() async {
        guard let appKey = appKey, let appSecret = appSecret, let refresh = refreshToken else {
            return
        }

        let url = URL(string: "https://api.dropboxapi.com/oauth2/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "grant_type=refresh_token",
            "refresh_token=\(refresh)",
            "client_id=\(appKey)",
            "client_secret=\(appSecret)"
        ].joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let response = try JSONDecoder().decode(DropboxTokenResponse.self, from: data)
            accessToken = response.access_token
            if let newRefresh = response.refresh_token {
                refreshToken = newRefresh
            }
            print("Dropbox: Token refreshed")
        } catch {
            print("Dropbox: Token refresh failed: \(error)")
            disconnect()
        }
    }

    func downloadFile(path: String) async -> URL? {
        guard let token = accessToken else {
            error = "Not authenticated"
            return nil
        }

        isLoading = true
        defer { isLoading = false }

        let url = URL(string: "https://content.dropboxapi.com/2/files/download")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let apiArg = ["path": path]
        if let jsonData = try? JSONSerialization.data(withJSONObject: apiArg),
           let jsonString = String(data: jsonData, encoding: .utf8) {
            request.setValue(jsonString, forHTTPHeaderField: "Dropbox-API-Arg")
        }

        do {
            let (data, _) = try await URLSession.shared.data(for: request)

            // Save to temporary file
            let fileName = (path as NSString).lastPathComponent
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try data.write(to: tempURL)

            print("Dropbox: Downloaded \(fileName) to \(tempURL)")
            return tempURL

        } catch {
            self.error = "Failed to download: \(error.localizedDescription)"
            print("Dropbox: Download failed: \(error)")
            return nil
        }
    }

    func getTemporaryLink(path: String) async -> URL? {
        guard let token = accessToken else {
            error = "Not authenticated"
            return nil
        }

        let url = URL(string: "https://api.dropboxapi.com/2/files/get_temporary_link")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body = ["path": path]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let link = json["link"] as? String,
               let linkURL = URL(string: link) {
                return linkURL
            }
        } catch {
            print("Dropbox: Get temporary link failed: \(error)")
        }
        return nil
    }

    // Navigate up one level
    func navigateUp() async {
        if currentPath.isEmpty { return }
        let parentPath = (currentPath as NSString).deletingLastPathComponent
        await listFolder(path: parentPath == "/" ? "" : parentPath)
    }
}

// MARK: - Response Models

private struct DropboxTokenResponse: Codable {
    let access_token: String
    let refresh_token: String?
    let token_type: String
    let expires_in: Int?
}

private struct DropboxListFolderResponse: Decodable {
    let entries: [[String: Any]]
    let cursor: String?
    let has_more: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let dict = try container.decode([String: AnyCodable].self)

        if let entriesArray = dict["entries"]?.value as? [[String: Any]] {
            entries = entriesArray
        } else {
            entries = []
        }
        cursor = dict["cursor"]?.value as? String
        has_more = dict["has_more"]?.value as? Bool ?? false
    }
}

// Helper for decoding arbitrary JSON
private struct AnyCodable: Codable {
    let value: Any

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            value = array.map { $0.value }
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            value = dict.mapValues { $0.value }
        } else {
            value = NSNull()
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode("unsupported")
    }
}
