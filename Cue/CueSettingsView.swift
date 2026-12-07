//
//  CueSettingsView.swift
//  Cue
//
//  Library → gear: playback, storage and backup in one place.
//

import SwiftUI

enum CuePreferences {
    /// When a mix ends, start the next one (queue first, then list order). On by default.
    static let autoplayKey = "autoplayNextMix"
    static var autoplayNext: Bool { UserDefaults.standard.object(forKey: autoplayKey) as? Bool ?? true }
}

struct CueSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CuePreferences.autoplayKey) private var autoplayNext = true
    @AppStorage(SoundCheck.enabledKey) private var soundCheck = true
    @ObservedObject private var transfers = CatalogMediaTransfer.shared
    @ObservedObject private var sync = MomentsSyncClient.shared
    @State private var confirmRemoveAll = false
    @State private var showBackup = false
    @State private var removing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Play Next Mix Automatically", isOn: $autoplayNext)
                    Toggle("Sound Check", isOn: $soundCheck)
                        .onChange(of: soundCheck) { _, _ in NotificationCenter.default.post(name: .cueSoundCheckChanged, object: nil) }
                } header: { Text("Playback") } footer: {
                    Text("When a mix ends, Cue plays anything you queued, then the next mix in the list. Sound Check turns loud mixes down so every set plays at a similar level; it measures saved mixes once and never boosts quiet ones.")
                }

                Section {
                    LabeledContent("Saved mixes", value: "\(transfers.savedItems.count)")
                    LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: transfers.downloadedBytes, countStyle: .file))
                    Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                        .disabled(transfers.downloadedBytes == 0 || removing)
                } header: { Text("Storage") } footer: {
                    Text("Mixes save automatically when played. Removing them frees space; they stream again next time. Originals already in your Photos library are never removed.")
                }

                Section("Backup") {
                    Button { showBackup = true } label: {
                        Label(sync.statusText, systemImage: sync.statusSymbol)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Remove all saved mixes?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
                Button("Remove \(ByteCountFormatter.string(fromByteCount: transfers.downloadedBytes, countStyle: .file))", role: .destructive) {
                    removeAll()
                }
            } message: {
                Text("A mix that's playing right now is kept.")
            }
            .sheet(isPresented: $showBackup) { MomentsSyncSettingsView() }
        }
    }

    private func removeAll() {
        removing = true
        let items = transfers.savedItems.filter { transfers.isDownloaded($0) }
        Task {
            // One at a time; a mix being played is refused and kept.
            for item in items { _ = await transfers.removeSaved(item) }
            removing = false
        }
    }
}
