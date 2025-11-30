//
//  GoogleDriveService.swift
//  Cue
//
//  Google Drive integration for browsing and importing audio files
//

import Foundation
import Combine
import AuthenticationServices

struct GoogleDriveFolderRef: Equatable {
    let id: String
    let name: String
}

struct GoogleDriveFile: Identifiable, Codable {
    let id: String
    let name: String
    let mimeType: String
    let size: Int64?
    let modifiedTime: Date?
    let parents: [String]?

    var isFolder: Bool {
        mimeType == "application/vnd.google-apps.folder"
    }

    var formattedSize: String {
        guard let size = size else { return "" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    var isAudioFile: Bool {
        let audioMimeTypes = [
            "audio/mpeg",
            "audio/mp4",
            "audio/x-m4a",
            "audio/wav",
            "audio/x-wav",
            "audio/aiff",
            "audio/x-aiff",
            "audio/flac",
            "audio/ogg",
            "audio/aac"
        ]
        return audioMimeTypes.contains(mimeType) || mimeType.hasPrefix("audio/")
    }
}

@MainActor
class GoogleDriveService: NSObject, ObservableObject {
    static let shared = GoogleDriveService()

    @Published var isAuthenticated = false
    @Published var isLoading = false
    @Published var currentFolderId = "root"
    @Published var currentFolderName = "My Drive"
    @Published var files: [GoogleDriveFile] = []
    @Published var folderStack: [GoogleDriveFolderRef] = []
    @Published var error: String?

    private var accessToken: String? {
        didSet {
            isAuthenticated = accessToken != nil
            if let token = accessToken {
                UserDefaults.standard.set(token, forKey: "googleDriveAccessToken")
            } else {
                UserDefaults.standard.removeObject(forKey: "googleDriveAccessToken")
            }
        }
    }

    private var refreshToken: String? {
        didSet {
            if let token = refreshToken {
                UserDefaults.standard.set(token, forKey: "googleDriveRefreshToken")
            }
        }
    }

    // Get these from Secrets.plist
    private var clientId: String? {
        SecretsManager.shared.value(forKey: "GoogleDriveClientID")
    }

    // For iOS apps, we use the reversed client ID as redirect URI
    var redirectURI: String {
        guard let clientId = clientId else { return "" }
        // iOS apps use reversed client ID format
        let parts = clientId.components(separatedBy: ".")
        if parts.count >= 4 {
            return parts.reversed().joined(separator: ".") + ":/"
        }
        return "com.googleusercontent.apps.\(clientId.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")):/"
    }

    var callbackURLScheme: String {
        guard let clientId = clientId else { return "" }
        let parts = clientId.components(separatedBy: ".")
        if parts.count >= 4 {
            return parts.reversed().joined(separator: ".")
        }
        return "com.googleusercontent.apps.\(clientId.replacingOccurrences(of: ".apps.googleusercontent.com", with: ""))"
    }

    private override init() {
        super.init()
        accessToken = UserDefaults.standard.string(forKey: "googleDriveAccessToken")
        refreshToken = UserDefaults.standard.string(forKey: "googleDriveRefreshToken")
    }

    // MARK: - OAuth

    var authURL: URL? {
        guard let clientId = clientId else {
            print("GoogleDrive: No Client ID configured")
            return nil
        }

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.readonly"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        return components.url
    }

    func handleCallback(url: URL) async {
        // Parse the code from the URL
        // Format: com.googleusercontent.apps.XXXXX:/?code=XXXX
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            error = "Invalid callback URL"
            return
        }

        await exchangeCodeForToken(code: code)
    }

    private func exchangeCodeForToken(code: String) async {
        guard let clientId = clientId else {
            error = "Google Drive credentials not configured"
            return
        }

        isLoading = true
        defer { isLoading = false }

        let url = URL(string: "https://oauth2.googleapis.com/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        // For iOS apps without client secret
        let body = [
            "code=\(code)",
            "client_id=\(clientId)",
            "redirect_uri=\(redirectURI)",
            "grant_type=authorization_code"
        ].joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)

            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let error = json["error"] as? String {
                    self.error = json["error_description"] as? String ?? error
                    print("GoogleDrive: Token error: \(self.error ?? "")")
                    return
                }

                accessToken = json["access_token"] as? String
                refreshToken = json["refresh_token"] as? String
                print("GoogleDrive: Successfully authenticated")

                // Load root folder
                await listFiles(folderId: "root")
            }
        } catch {
            self.error = "Failed to authenticate: \(error.localizedDescription)"
            print("GoogleDrive: Token exchange failed: \(error)")
        }
    }

    func disconnect() {
        accessToken = nil
        refreshToken = nil
        files = []
        currentFolderId = "root"
        currentFolderName = "My Drive"
        folderStack = []
        isAuthenticated = false
    }

    // MARK: - File Operations

    func listFiles(folderId: String) async {
        guard let token = accessToken else {
            error = "Not authenticated"
            return
        }

        isLoading = true
        defer { isLoading = false }

        // Query for files in the folder, only audio and folders
        let query = "'\(folderId)' in parents and trashed = false"
        let fields = "files(id,name,mimeType,size,modifiedTime,parents)"

        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: fields),
            URLQueryItem(name: "orderBy", value: "folder,name"),
            URLQueryItem(name: "pageSize", value: "100")
        ]

        guard let url = components.url else { return }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 401 {
                await refreshAccessToken()
                await listFiles(folderId: folderId)
                return
            }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let result = try decoder.decode(GoogleDriveListResponse.self, from: data)

            files = result.files.filter { $0.isFolder || $0.isAudioFile }
            currentFolderId = folderId

            print("GoogleDrive: Listed \(files.count) items in \(folderId)")

        } catch {
            self.error = "Failed to list files: \(error.localizedDescription)"
            print("GoogleDrive: List files failed: \(error)")
        }
    }

    private func refreshAccessToken() async {
        guard let clientId = clientId, let refresh = refreshToken else {
            return
        }

        let url = URL(string: "https://oauth2.googleapis.com/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "client_id=\(clientId)",
            "refresh_token=\(refresh)",
            "grant_type=refresh_token"
        ].joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let token = json["access_token"] as? String {
                accessToken = token
                print("GoogleDrive: Token refreshed")
            }
        } catch {
            print("GoogleDrive: Token refresh failed: \(error)")
            disconnect()
        }
    }

    func navigateToFolder(file: GoogleDriveFile) async {
        guard file.isFolder else { return }
        folderStack.append(GoogleDriveFolderRef(id: currentFolderId, name: currentFolderName))
        currentFolderName = file.name
        await listFiles(folderId: file.id)
    }

    func navigateUp() async {
        guard let parent = folderStack.popLast() else {
            // Already at root
            return
        }
        currentFolderName = parent.name
        await listFiles(folderId: parent.id)
    }

    func navigateToRoot() async {
        folderStack = []
        currentFolderName = "My Drive"
        await listFiles(folderId: "root")
    }

    func downloadFile(file: GoogleDriveFile) async -> URL? {
        guard let token = accessToken else {
            error = "Not authenticated"
            return nil
        }

        isLoading = true
        defer { isLoading = false }

        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, _) = try await URLSession.shared.data(for: request)

            // Save to temporary file
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(file.name)
            try data.write(to: tempURL)

            print("GoogleDrive: Downloaded \(file.name) to \(tempURL)")
            return tempURL

        } catch {
            self.error = "Failed to download: \(error.localizedDescription)"
            print("GoogleDrive: Download failed: \(error)")
            return nil
        }
    }

    func getStreamURL(file: GoogleDriveFile) -> URL? {
        guard let token = accessToken else { return nil }
        // This URL can be used with AVPlayer for streaming
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(file.id)")!
        components.queryItems = [
            URLQueryItem(name: "alt", value: "media"),
            URLQueryItem(name: "access_token", value: token)
        ]
        return components.url
    }
}

// MARK: - Response Models

private struct GoogleDriveListResponse: Codable {
    let files: [GoogleDriveFile]
    let nextPageToken: String?
}
