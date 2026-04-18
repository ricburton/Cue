//
//  AppStoreConnectAuthView.swift
//  Cue
//
//  Credential entry for the App Store Connect API.
//  Mirrors `asc auth login --name --key-id --issuer-id --private-key`
//  from App-Store-Connect-CLI, but accepts the .p8 contents pasted inline
//  since iOS cannot point at an arbitrary filesystem path.
//

import SwiftUI
import UniformTypeIdentifiers

struct AppStoreConnectAuthView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = AppStoreConnectService.shared

    @State private var name: String = ""
    @State private var keyID: String = ""
    @State private var issuerID: String = ""
    @State private var privateKeyPEM: String = ""

    @State private var showingFilePicker = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Create an API key at appstoreconnect.apple.com → Users and Access → Integrations → App Store Connect API.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Credentials") {
                    TextField("Profile name (e.g. MyApp)", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Key ID", text: $keyID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    TextField("Issuer ID (UUID)", text: $issuerID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("Private Key (.p8)") {
                    Button {
                        showingFilePicker = true
                    } label: {
                        Label("Import .p8 file", systemImage: "doc.badge.plus")
                    }

                    TextEditor(text: $privateKeyPEM)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 160)
                        .overlay(alignment: .topLeading) {
                            if privateKeyPEM.isEmpty {
                                Text("-----BEGIN PRIVATE KEY-----\n…\n-----END PRIVATE KEY-----")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 4)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("App Store Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sign In", action: submit)
                        .disabled(!canSubmit)
                }
            }
            .fileImporter(
                isPresented: $showingFilePicker,
                allowedContentTypes: [.data, .item, UTType(filenameExtension: "p8") ?? .data],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
        }
    }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !keyID.trimmingCharacters(in: .whitespaces).isEmpty &&
        !issuerID.trimmingCharacters(in: .whitespaces).isEmpty &&
        !privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        let ok = service.saveCredentials(
            name: name,
            keyID: keyID,
            issuerID: issuerID,
            privateKeyPEM: privateKeyPEM
        )
        if ok {
            dismiss()
        } else {
            errorText = service.lastError ?? "Failed to validate credentials."
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let needsAccess = url.startAccessingSecurityScopedResource()
            defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    errorText = "Could not decode .p8 file as UTF-8."
                    return
                }
                privateKeyPEM = text
                if name.isEmpty {
                    name = url.deletingPathExtension().lastPathComponent
                }
                errorText = nil
            } catch {
                errorText = "Failed to read file: \(error.localizedDescription)"
            }
        case .failure(let error):
            errorText = error.localizedDescription
        }
    }
}

#Preview {
    AppStoreConnectAuthView()
}
