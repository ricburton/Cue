import SwiftUI

extension Mix {
    var savedPosition: Double {
        let seconds = UserDefaults.standard.double(forKey: "CueLibraryPosition." + id)
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    var fileSize: String { ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file) }
}

struct DownloadButton: View {
    let mix: Mix
    let saved: Bool
    let pending: Bool
    @State private var removing = false

    var body: some View {
        if saved {
            Button { removing = true } label: {
                Image(systemName: "checkmark.circle.fill").frame(width: 44, height: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Available offline")
                .accessibilityHint("Remove download of " + mix.title)
                .confirmationDialog("Remove this download?", isPresented: $removing, titleVisibility: .visible) {
                    Button("Remove download", role: .destructive) { LibraryDownloads.shared.removeDownload(mix) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("\(mix.title) will stay in your library. Removing the local file frees about \(mix.fileSize).") }
        } else if pending {
            TransferButton(mix: mix)
        } else {
            Button { LibraryDownloads.shared.download(mix) } label: {
                Image(systemName: "arrow.down.circle").frame(width: 44, height: 44)
            }.buttonStyle(.borderless).accessibilityLabel("Download " + mix.title)
        }
    }
}

private struct TransferButton: View {
    let mix: Mix
    @ObservedObject private var transfers = LibraryDownloads.shared.progress
    var body: some View {
        let progress = transfers.fractions[mix.id] ?? 0
        Button { LibraryDownloads.shared.cancel(mix) } label: {
            ZStack {
                Circle().stroke(.tertiary, lineWidth: 2)
                Circle().trim(from: 0, to: progress).stroke(.tint, lineWidth: 2).rotationEffect(.degrees(-90))
                Image(systemName: progress >= 1 ? "checkmark" : "stop.fill").font(.caption2)
            }.frame(width: 23, height: 23).frame(width: 44, height: 44)
        }.disabled(progress >= 1).buttonStyle(.borderless)
            .accessibilityLabel((progress >= 1 ? "Verifying " : "Cancel download of ") + mix.title)
            .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
    }
}

struct DownloadCenter: View {
    @ObservedObject private var model = LibraryDownloads.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmAll = false
    @State private var confirmCancel = false

    var body: some View {
        let downloaded = model.items.filter { model.saved.contains($0.id) }
        let pending = model.items.filter { model.pending.contains($0.id) }
        let failed = model.items.filter { model.failed.contains($0.id) }
        let remaining = model.items.filter { !model.saved.contains($0.id) && !model.pending.contains($0.id) }
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(size(of: downloaded)).font(.largeTitle.bold().monospacedDigit())
                        ProgressView(value: Double(downloaded.count), total: Double(max(1, model.items.count)))
                        Text("\(downloaded.count) of \(model.items.count) available offline")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical, 6)
                    Button("Download all", systemImage: "arrow.down.to.line") { confirmAll = true }
                        .disabled(!model.ready || remaining.isEmpty)
                    if !pending.isEmpty {
                        Button("Cancel queued downloads", role: .destructive) { confirmCancel = true }
                    }
                    if let message = model.message { Text(message).foregroundStyle(.secondary) }
                }
                if !failed.isEmpty {
                    Section("Needs attention") {
                        Button("Retry failed downloads") { model.enqueue(failed) }
                        rows(failed)
                    }
                }
                if !pending.isEmpty { Section("In progress · \(pending.count)") { rows(pending) } }
                if !downloaded.isEmpty {
                    Section("Downloaded · largest first") { rows(downloaded.sorted { $0.byteSize > $1.byteSize }) }
                }
            }
            .navigationTitle("Downloads")
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog("Download \(remaining.count) mixes?", isPresented: $confirmAll, titleVisibility: .visible) {
                Button("Download all") { model.downloadAll() }
            } message: { Text("About \(size(of: remaining)) will be transferred to this device.") }
            .confirmationDialog("Cancel queued downloads?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("Cancel downloads", role: .destructive) { model.cancelQueuedDownloads() }
            } message: { Text("Completed downloads will stay on your device.") }
        }
    }

    private func size(of items: [Mix]) -> String {
        ByteCountFormatter.string(fromByteCount: items.reduce(Int64(0)) { $0 + $1.byteSize }, countStyle: .file)
    }

    private func rows(_ items: [Mix]) -> some View {
        ForEach(items) { mix in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(mix.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(mix.fileSize).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                DownloadButton(mix: mix, saved: model.saved.contains(mix.id), pending: model.pending.contains(mix.id))
            }
        }
    }
}
