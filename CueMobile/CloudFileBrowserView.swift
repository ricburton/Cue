//
//  CloudFileBrowserView.swift
//  Cue
//
//  Browse and import audio files from Dropbox or Google Drive
//

import SwiftUI
import AuthenticationServices

enum CloudProvider {
    case dropbox
    case googleDrive
}

struct CloudFileBrowserView: View {
    let provider: CloudProvider
    let onImport: (URL, AudioSourceType) async -> Void
    let onDismiss: () -> Void

    @StateObject private var dropboxService = DropboxService.shared
    @StateObject private var googleDriveService = GoogleDriveService.shared
    @State private var showAuthSheet = false
    @State private var showFiles = false
    private var hasProviderSignIn: Bool {
        switch provider {
        case .dropbox: return dropboxService.authURL != nil
        case .googleDrive: return googleDriveService.authURL != nil
        }
    }
    @State private var isImporting = false
    @State private var importingFileName = ""
    @State private var showLargeFilesOnly = false

    // Minimum size for "likely long" audio files (100MB)
    private let minimumSizeForLongAudio: Int64 = 100 * 1024 * 1024

    private var isAuthenticated: Bool {
        switch provider {
        case .dropbox: return dropboxService.isAuthenticated
        case .googleDrive: return googleDriveService.isAuthenticated
        }
    }

    private var isLoading: Bool {
        switch provider {
        case .dropbox: return dropboxService.isLoading
        case .googleDrive: return googleDriveService.isLoading
        }
    }

    private var error: String? {
        switch provider {
        case .dropbox: return dropboxService.error
        case .googleDrive: return googleDriveService.error
        }
    }

    private var providerName: String {
        switch provider {
        case .dropbox: return "Dropbox"
        case .googleDrive: return "Google Drive"
        }
    }

    private var providerIcon: String {
        switch provider {
        case .dropbox: return "shippingbox.fill"
        case .googleDrive: return "externaldrive.fill"
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !isAuthenticated {
                    connectView
                } else {
                    fileListView
                }
            }
            .navigationTitle(providerName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        onDismiss()
                    }
                }

                if isAuthenticated {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button(role: .destructive) {
                                disconnect()
                            } label: {
                                Label("Disconnect", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .sheet(isPresented: $showFiles) {
                LocalAudioBrowserView(onImport: { urls in
                    showFiles = false
                    isImporting = true
                    Task {
                        for url in urls {
                            importingFileName = url.lastPathComponent
                            await onImport(url, provider == .dropbox ? .dropbox : .googleDrive)
                        }
                        isImporting = false
                        onDismiss()
                    }
                }, onDismiss: { showFiles = false })
            }
            .sheet(isPresented: $showAuthSheet) {
                CloudAuthView(provider: provider) { success in
                    showAuthSheet = false
                    if success {
                        Task {
                            await loadFiles()
                        }
                    }
                }
            }
            .overlay {
                if isImporting {
                    importingOverlay
                }
            }
        }
    }

    // MARK: - Connect View

    private var connectView: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: providerIcon)
                .font(.system(size: 60))
                .foregroundColor(.blue)

            Text("Import from \(providerName)").font(.title2.bold())
            if hasProviderSignIn {
                Button("Connect \(providerName)") { showAuthSheet = true }.buttonStyle(.borderedProminent)
            } else {
                Text("In Files, choose Browse and select \(providerName) under Locations. Enable the provider in Files if it’s missing.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button("Browse Files", systemImage: "folder") { showFiles = true }.buttonStyle(.bordered)

            Spacer()
        }
        .padding()
    }

    // MARK: - File List View

    private var fileListView: some View {
        VStack(spacing: 0) {
            // Breadcrumb / Path
            pathHeader

            // Filter toggle for audio files
            filterHeader

            if isLoading && !isImporting {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                fileList
            }
        }
    }

    private var filterHeader: some View {
        HStack {
            Toggle("Large files only (100MB+)", isOn: $showLargeFilesOnly)
                .font(.caption)

            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var filteredDropboxFiles: [DropboxFile] {
        let files = dropboxService.files
        if showLargeFilesOnly {
            return files.filter { file in
                file.isFolder || (file.isAudioFile && (file.size ?? 0) >= minimumSizeForLongAudio)
            }
        }
        return files
    }

    private var filteredGoogleDriveFiles: [GoogleDriveFile] {
        let files = googleDriveService.files
        if showLargeFilesOnly {
            return files.filter { file in
                file.isFolder || (file.isAudioFile && (file.size ?? 0) >= minimumSizeForLongAudio)
            }
        }
        return files
    }

    private var pathHeader: some View {
        HStack {
            if provider == .dropbox && !dropboxService.currentPath.isEmpty {
                Button {
                    Task { await dropboxService.navigateUp() }
                } label: {
                    Image(systemName: "chevron.left")
                    Text("Back")
                }
            } else if provider == .googleDrive && !googleDriveService.folderStack.isEmpty {
                Button {
                    Task { await googleDriveService.navigateUp() }
                } label: {
                    Image(systemName: "chevron.left")
                    Text("Back")
                }
            }

            Spacer()

            Text(currentFolderName)
                .font(.subheadline)
                .foregroundColor(.secondary)

            Spacer()

            // Placeholder for symmetry
            if shouldShowBackButton {
                Image(systemName: "chevron.left")
                    .opacity(0)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground))
    }

    private var shouldShowBackButton: Bool {
        switch provider {
        case .dropbox: return !dropboxService.currentPath.isEmpty
        case .googleDrive: return !googleDriveService.folderStack.isEmpty
        }
    }

    private var currentFolderName: String {
        switch provider {
        case .dropbox:
            if dropboxService.currentPath.isEmpty {
                return "Dropbox"
            }
            return (dropboxService.currentPath as NSString).lastPathComponent
        case .googleDrive:
            return googleDriveService.currentFolderName
        }
    }

    private var fileList: some View {
        List {
            switch provider {
            case .dropbox:
                ForEach(filteredDropboxFiles) { file in
                    dropboxFileRow(file)
                }
            case .googleDrive:
                ForEach(filteredGoogleDriveFiles) { file in
                    googleDriveFileRow(file)
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await loadFiles()
        }
    }

    private func dropboxFileRow(_ file: DropboxFile) -> some View {
        Button {
            Task {
                if file.isFolder {
                    await dropboxService.listFolder(path: file.path)
                } else if file.isAudioFile {
                    await importDropboxFile(file)
                }
            }
        } label: {
            HStack {
                Image(systemName: file.isFolder ? "folder.fill" : "music.note")
                    .foregroundColor(file.isFolder ? .blue : .purple)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if !file.isFolder, file.size != nil {
                        Text(file.formattedSize)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if file.isFolder {
                    Image(systemName: "chevron.right")
                        .foregroundColor(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!file.isFolder && !file.isAudioFile)
        .opacity(!file.isFolder && !file.isAudioFile ? 0.5 : 1)
    }

    private func googleDriveFileRow(_ file: GoogleDriveFile) -> some View {
        Button {
            Task {
                if file.isFolder {
                    await googleDriveService.navigateToFolder(file: file)
                } else if file.isAudioFile {
                    await importGoogleDriveFile(file)
                }
            }
        } label: {
            HStack {
                Image(systemName: file.isFolder ? "folder.fill" : "music.note")
                    .foregroundColor(file.isFolder ? .blue : .purple)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if !file.isFolder, file.size != nil {
                        Text(file.formattedSize)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if file.isFolder {
                    Image(systemName: "chevron.right")
                        .foregroundColor(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Import Overlay

    private var importingOverlay: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                ProgressView()
                    .scaleEffect(1.5)

                Text("Importing...")
                    .font(.headline)
                    .foregroundColor(.white)

                Text(importingFileName)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.7))
                    .lineLimit(1)
            }
            .padding(24)
            .background(.ultraThinMaterial)
            .cornerRadius(16)
        }
    }

    // MARK: - Actions

    private func loadFiles() async {
        switch provider {
        case .dropbox:
            await dropboxService.listFolder(path: dropboxService.currentPath)
        case .googleDrive:
            await googleDriveService.listFiles(folderId: googleDriveService.currentFolderId)
        }
    }

    private func disconnect() {
        switch provider {
        case .dropbox:
            dropboxService.disconnect()
        case .googleDrive:
            googleDriveService.disconnect()
        }
    }

    private func importDropboxFile(_ file: DropboxFile) async {
        isImporting = true
        importingFileName = file.name

        if let tempURL = await dropboxService.downloadFile(path: file.path) {
            await onImport(tempURL, .dropbox)
        }

        isImporting = false
        importingFileName = ""
        onDismiss()
    }

    private func importGoogleDriveFile(_ file: GoogleDriveFile) async {
        isImporting = true
        importingFileName = file.name

        if let tempURL = await googleDriveService.downloadFile(file: file) {
            await onImport(tempURL, .googleDrive)
        }

        isImporting = false
        importingFileName = ""
        onDismiss()
    }
}

// MARK: - Cloud Auth View

struct CloudAuthView: View {
    let provider: CloudProvider
    let onComplete: (Bool) -> Void

    @StateObject private var dropboxService = DropboxService.shared
    @StateObject private var googleDriveService = GoogleDriveService.shared
    @State private var webAuthSession: ASWebAuthenticationSession?
    @State private var anchor: ASWebAuthPresentationContextProvider?

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                ProgressView()
                    .scaleEffect(1.5)

                Text("Connecting to \(provider == .dropbox ? "Dropbox" : "Google Drive")...")
                    .font(.headline)

                Spacer()
            }
            .navigationTitle("Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        onComplete(false)
                    }
                }
            }
            .onAppear {
                startAuth()
            }
        }
    }

    private func startAuth() {
        let authURL: URL?
        let callbackScheme: String

        switch provider {
        case .dropbox:
            authURL = dropboxService.authURL
            callbackScheme = dropboxService.callbackURLScheme
        case .googleDrive:
            authURL = googleDriveService.authURL
            callbackScheme = googleDriveService.callbackURLScheme
        }

        guard let url = authURL else {
            print("CloudAuth: No auth URL available")
            onComplete(false)
            return
        }

        let session = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: callbackScheme
        ) { callbackURL, error in
            if let error = error {
                print("CloudAuth: Error - \(error)")
                onComplete(false)
                return
            }

            guard let callbackURL = callbackURL else {
                onComplete(false)
                return
            }

            Task {
                switch provider {
                case .dropbox:
                    await dropboxService.handleCallback(url: callbackURL)
                    onComplete(dropboxService.isAuthenticated)
                case .googleDrive:
                    await googleDriveService.handleCallback(url: callbackURL)
                    onComplete(googleDriveService.isAuthenticated)
                }
            }
        }

        session.prefersEphemeralWebBrowserSession = false
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
            onComplete(false)
            return
        }
        let presenter = ASWebAuthPresentationContextProvider(window: window)
        anchor = presenter
        session.presentationContextProvider = presenter
        webAuthSession = session
        if !session.start() { onComplete(false) }
    }
}

// MARK: - Presentation Context Provider

private final class ASWebAuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    let window: UIWindow
    init(window: UIWindow) { self.window = window }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}
