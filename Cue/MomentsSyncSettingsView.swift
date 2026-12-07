import SwiftUI

struct MomentsSyncSettingsView: View {
    @ObservedObject private var sync = MomentsSyncClient.shared
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var recoveryKey = ""
    @State private var connectionError: String?
    @State private var showConnection = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(sync.statusText, systemImage: sync.statusSymbol)
                        .accessibilityIdentifier("moments.backup.status")
                    LabeledContent("On this device", value: "\(sync.savedCount)")
                    if sync.hasPendingChanges {
                        Text("Changes waiting to back up. Checking for moments saved on the server.")
                            .foregroundStyle(.secondary)
                    }
                    if let date = sync.lastConfirmed ?? sync.lastBackup, let count = sync.backedUpCount {
                        LabeledContent("Last synced") { Text(date, style: .relative) }
                        LabeledContent("Moments in that backup", value: "\(count)")
                    }
                    if sync.isConnected, sync.progressUnsupported || sync.lastProgressSync != nil {
                        LabeledContent("Resume positions") {
                            if sync.progressUnsupported { Text("Not supported by this server") }
                            else if let date = sync.lastProgressSync { Text(date, style: .relative) }
                        }
                    }
                    if let message = sync.message { Text(message).foregroundStyle(.secondary) }
                    if sync.isConnected {
                        Button(sync.isSyncing ? "Backing up…" : "Sync now") { sync.syncNow() }
                            .disabled(sync.isSyncing)
                            .accessibilityIdentifier("moments.backup.retry")
                    }
                } header: { Text("Saved moments") } footer: {
                    Text("Saving and removing moments works offline. Changes sync when Cue is open and connected. Server backups retain earlier versions for recovery.")
                }
                if !sync.isConnected || showConnection {
                    Section {
                        TextField("Server address", text: $server)
                            #if os(iOS)
                            .keyboardType(.URL).textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("moments.backup.server")
                        SecureField("Recovery key", text: $recoveryKey)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .accessibilityIdentifier("moments.backup.key")
                        Button("Connect and sync") {
                            do {
                                try sync.connect(endpoint: server, token: recoveryKey)
                                recoveryKey = ""
                                connectionError = nil
                                showConnection = false
                            } catch { connectionError = error.localizedDescription }
                        }
                        .disabled(server.isEmpty || recoveryKey.isEmpty)
                        .accessibilityIdentifier("moments.backup.connect")
                        if let connectionError { Text(connectionError).foregroundStyle(.red) }
                    } header: { Text("Connect backup") } footer: {
                        Text("Use the same server and private recovery key to restore your moments on another device. Keep the key somewhere safe. It is stored in this device’s Keychain.")
                    }
                } else {
                    Section {
                        LabeledContent("Server", value: URL(string: sync.endpoint)?.host ?? sync.endpoint)
                        Button("Change connection") { showConnection = true }
                    }
                }
            }
            .navigationTitle("Moments backup")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { server = sync.endpoint; sync.start() }
        }
    }
}
