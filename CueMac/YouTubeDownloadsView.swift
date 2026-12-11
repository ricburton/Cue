import AppKit
import SwiftUI

struct YouTubeDownloadsView: View {
    @EnvironmentObject private var downloads: YouTubeDownloads
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    @State private var link = ""
    @FocusState private var linkFocused: Bool

    var body: some View {
        let topLevelJobs = downloads.topLevelJobs
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Download from Link").font(.title2.weight(.semibold))
                    Text("Save YouTube videos, SoundCloud tracks or whole playlists on this Mac, then back them up to Cue.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { downloads.isPresented = false }
                    .keyboardShortcut(.cancelAction)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Paste a YouTube or SoundCloud video, track or playlist URL", text: $link)
                        .textFieldStyle(.roundedBorder)
                        .focused($linkFocused)
                        .accessibilityIdentifier("downloads.url")
                        .onSubmit { submit() }
                    Button("Paste") {
                        if let text = NSPasteboard.general.string(forType: .string) { link = text }
                        linkFocused = true
                    }
                }
                HStack {
                    Text("Video and audio, without re-encoding.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(submitLabel, action: submit)
                        .buttonStyle(.borderedProminent)
                        .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || downloads.isSubmitting || !downloads.isConnected)
                        .accessibilityIdentifier("downloads.download")
                }
            }

            if let error = downloads.actionError {
                HStack(alignment: .firstTextBaseline) {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red).font(.callout).textSelection(.enabled)
                    Spacer(minLength: 12)
                    Button("Dismiss") { downloads.actionError = nil }
                        .buttonStyle(.link)
                }
            }
            if let issue = downloads.connectionIssue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(downloads.isReconnecting ? "Reconnecting…" : "Reconnect") {
                        Task { await downloads.reconnect() }
                    }
                    .disabled(downloads.isReconnecting)
                }
            } else if !downloads.isConnected {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Connecting to the download helper…").font(.callout)
                }
            } else if !downloads.backupConfigured {
                Label("Server backup needs setup. Downloads will stay on this Mac until backup is available.", systemImage: "icloud.slash")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Divider()
            if downloads.jobs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 36, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Your downloads will appear here").font(.headline)
                    Text("You can close this window. Downloads and backups keep going.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(topLevelJobs) { job in
                            DownloadQueueGroup(job: job, play: play)
                            if job.id != topLevelJobs.last?.id { Divider() }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            HStack {
                Label("Saved on this Mac", systemImage: "folder")
                Spacer()
                Button("YouTube Folder") { NSWorkspace.shared.activateFileViewerSelecting([MacLibrary.youTubeFolder]) }
                    .buttonStyle(.link)
                Button("SoundCloud Folder") { NSWorkspace.shared.activateFileViewerSelecting([MacLibrary.soundCloudFolder]) }
                    .buttonStyle(.link)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(minWidth: 660, idealWidth: 720, maxWidth: 760,
               minHeight: 520, idealHeight: 620, maxHeight: 800)
        .onAppear { linkFocused = true }
        .task { await downloads.refresh() }
    }

    private var submitLabel: String {
        if downloads.isSubmitting { return "Adding…" }
        let isPlaylist = DownloadQueuePresentation.looksLikePlaylist(link)
        if downloads.isConnected && !downloads.backupConfigured {
            return isPlaylist ? "Download Playlist" : "Download"
        }
        return isPlaylist ? "Download Playlist & Back Up" : "Download & Back Up"
    }

    private func submit() {
        guard !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, downloads.isConnected else { return }
        let submittedLink = link
        Task {
            if await downloads.submit(submittedLink) {
                if link == submittedLink { link = "" }
                linkFocused = true
            }
        }
    }

    private func play(_ job: YouTubeDownloadJob) {
        guard let url = job.fileURL else { return }
        Task {
            await library.refreshLinkDownloads()
            guard let mix = library.mix(withID: "file:" + url.path) else {
                downloads.actionError = "This download is no longer available on this Mac."
                return
            }
            downloads.isPresented = false
            await player.open(mix, library: library)
        }
    }
}

private struct DownloadQueueGroup: View {
    @EnvironmentObject private var downloads: YouTubeDownloads
    let job: YouTubeDownloadJob
    let play: (YouTubeDownloadJob) -> Void
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            YouTubeDownloadRow(job: job) { play(job) }
            if job.isPlaylist, job.playlistTotal > 0 {
                let children = downloads.children(of: job)
                DisclosureGroup(isExpanded: $isExpanded) {
                    VStack(alignment: .leading, spacing: 14) {
                        if children.isEmpty {
                            Text("No available items in this playlist.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(children.enumerated()), id: \.offset) { index, child in
                                YouTubeDownloadRow(job: child, isChild: true) { play(child) }
                                if index < children.count - 1 { Divider() }
                            }
                        }
                    }
                    .padding(.top, 12)
                    .padding(.leading, 6)
                } label: {
                    Text((job.unavailableCount ?? 0) > 0 ? "Available items (\(children.count))" : "Playlist items (\(children.count))")
                        .font(.callout.weight(.medium))
                }
                .padding(.leading, 42)
                .accessibilityIdentifier("downloads.playlist.\(job.id)")
            }
        }
    }
}

private struct YouTubeDownloadRow: View {
    @EnvironmentObject private var downloads: YouTubeDownloads
    let job: YouTubeDownloadJob
    var isChild = false
    let play: () -> Void

    private var symbol: String {
        if job.phase == "complete" { return "checkmark.icloud" }
        if job.phase == "savedLocally" { return "checkmark.circle" }
        if job.isPlaylist { return "list.bullet.rectangle" }
        return job.isAudio ? "waveform" : "play.rectangle"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(isChild ? .body : .title2)
                    .foregroundStyle(job.phase == "complete" ? Color.green : Color.secondary)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.title).font(isChild ? .callout.weight(.semibold) : .headline).lineLimit(2)
                    if !isChild {
                        Text(job.isPlaylist ? "\(job.providerName) playlist" : job.providerName)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(job.status).font(.callout).foregroundStyle(.secondary)
                    if let summary = job.playlistSummary {
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if job.isPlaylist, let fraction = job.playlistProgress(backupConfigured: downloads.backupConfigured) {
                ProgressView(value: fraction)
                    .accessibilityLabel(downloads.backupConfigured ? "Playlist backup progress" : "Playlist download progress")
                    .accessibilityValue(job.playlistSummary ?? "")
            } else if job.phase == "downloading", let fraction = job.progress, fraction.isFinite {
                ProgressView(value: min(1, max(0, fraction)))
                    .accessibilityLabel("Download progress")
            }
            if let error = job.error, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack(spacing: 12) {
                if let url = job.fileURL {
                    Button("Play", action: play)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                if job.canRetry(backupConfigured: downloads.backupConfigured) {
                    Button(job.phase == "savedLocally" ? "Back Up to Cue" : job.isPlaylist ? "Retry Playlist" : job.fileURL == nil ? "Retry Download" : "Retry Backup") {
                        Task { await downloads.retry(job) }
                    }
                }
                if job.isActive {
                    Button(job.isPlaylist ? "Cancel Playlist" : "Cancel") { Task { await downloads.cancel(job) } }
                }
            }
            .controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }
}
