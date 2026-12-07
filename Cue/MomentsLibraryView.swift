//
//  MomentsLibraryView.swift
//  Cue
//
//  Every saved moment across the catalog, grouped by mix with the most recent first. Tapping
//  a moment plays its mix from that point; swiping deletes it. Moments on Photos or imported
//  files stay in their own players (they have no shared identity to open from here).
//

import SwiftUI

struct MomentsLibraryView: View {
    @ObservedObject private var moments = BookmarkManager.shared
    @ObservedObject private var catalog = MediaCatalogStore.shared
    /// Opens `item` in the full player at `time`.
    let onPlay: (CatalogMediaItem, TimeInterval) -> Void
    @State private var naming: VideoBookmark?
    @State private var search = ""
    @State private var draftName = ""

    private struct Group: Identifiable {
        let item: CatalogMediaItem
        let moments: [VideoBookmark]
        var id: String { item.id }
        var latest: Date { moments.map(\.createdAt).max() ?? .distantPast }
    }

    private var groups: [Group] {
        let byLibraryID = Dictionary(catalog.items.map { ($0.libraryID, $0) }, uniquingKeysWith: { first, _ in first })
        var grouped: [String: [VideoBookmark]] = [:]
        for moment in moments.bookmarks {
            let key = MomentsMediaIdentity.canonicalIdentifier(moment.videoIdentifier)
            if byLibraryID[key] != nil { grouped[key, default: []].append(moment) }
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return grouped.compactMap { key, _ -> Group? in
            guard let item = byLibraryID[key] else { return nil }
            var list = moments.bookmarks(for: key)
            // Search matches the mix (all its moments) or individual moment names.
            if !query.isEmpty, !(item.title + " " + (item.artist ?? "")).localizedCaseInsensitiveContains(query) {
                list = list.filter { moments.name(for: $0)?.localizedCaseInsensitiveContains(query) == true }
            }
            return Group(item: item, moments: list)
        }
        .filter { !$0.moments.isEmpty }
        .sorted { $0.latest > $1.latest }
    }

    var body: some View {
        let groups = self.groups
        List {
            if groups.isEmpty && !search.isEmpty {
                ContentUnavailableView.search(text: search)
                    .listRowBackground(Color.clear)
            } else if groups.isEmpty {
                ContentUnavailableView("No moments yet", systemImage: "heart",
                                       description: Text("Tap the heart while a mix plays to save the best parts. They show up here on every device."))
                    .listRowBackground(Color.clear)
            }
            ForEach(groups) { group in
                Section {
                    MomentsStrip(duration: group.item.duration, moments: group.moments) { time in
                        onPlay(group.item, time)
                    }
                    let clipSource = CatalogMediaTransfer.shared.localURL(for: group.item)
                    ForEach(group.moments) { moment in
                        Button { onPlay(group.item, moment.timestamp) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "heart.fill").foregroundStyle(.pink).font(.footnote)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(MiniPlayerView.clock(moment.timestamp))
                                        .font(.body.monospacedDigit().weight(.semibold))
                                    if let name = moments.name(for: moment) {
                                        Text(name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(moment.createdAt.formatted(.relative(presentation: .named)))
                                    .font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "play.fill").font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play \(group.item.title) from \(MiniPlayerView.clock(moment.timestamp))")
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { moments.removeBookmark(moment) }
                        }
                        .swipeActions(edge: .leading) {
                            Button("Name", systemImage: "pencil") { startNaming(moment) }.tint(.indigo)
                        }
                        .contextMenu {
                            Button("Play from Here", systemImage: "play.fill") { onPlay(group.item, moment.timestamp) }
                            Button(moments.name(for: moment) == nil ? "Name…" : "Rename…", systemImage: "pencil") { startNaming(moment) }
                            ShareLink(item: shareText(moment, in: group.item)) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            if let file = clipSource {
                                // 30 s of the mix around the heart, exported when a target is picked.
                                let label = moments.name(for: moment) ?? group.item.title
                                ShareLink(item: MomentClip(source: file, timestamp: moment.timestamp, title: group.item.title, label: label),
                                          preview: SharePreview("\(label) · \(MiniPlayerView.clock(moment.timestamp))")) {
                                    Label("Share 30-Second Clip", systemImage: "waveform")
                                }
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) { moments.removeBookmark(moment) }
                        }
                    }
                } header: {
                    HStack(spacing: 10) {
                        CatalogArtworkView(item: group.item, refresh: 0)
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            Text("\(group.moments.count) \(group.moments.count == 1 ? "moment" : "moments")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .textCase(nil)
                }
            }
        }
        .navigationTitle("Moments")
        .searchable(text: $search, prompt: "Mixes or moment names")
        .alert("Name This Moment", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("e.g. the sunrise drop", text: $draftName)
            Button("Save") { if let naming { moments.setName(draftName, for: naming) }; naming = nil }
            if let naming, moments.name(for: naming) != nil {
                Button("Remove Name", role: .destructive) { moments.setName("", for: naming); self.naming = nil }
            }
            Button("Cancel", role: .cancel) { naming = nil }
        } message: {
            Text("Names sync to your other devices.")
        }
    }

    private func shareText(_ moment: VideoBookmark, in item: CatalogMediaItem) -> String {
        let name = moments.name(for: moment).map { " — \($0)" } ?? ""
        let artist = item.artist.map { "\($0): " } ?? ""
        return "♥ \(MiniPlayerView.clock(moment.timestamp))\(name) — \(artist)\(item.title)"
    }

    private func startNaming(_ moment: VideoBookmark) {
        draftName = moments.name(for: moment) ?? ""
        naming = moment
    }
}

/// Where the moments sit in the set: a track with a heart per moment (tap one to play it).
private struct MomentsStrip: View {
    let duration: TimeInterval
    let moments: [VideoBookmark]
    let onPlay: (TimeInterval) -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(height: 4)
                ForEach(moments) { moment in
                    Button { onPlay(moment.timestamp) } label: {
                        Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.pink)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .position(x: max(11, min(proxy.size.width - 11, proxy.size.width * (duration > 0 ? moment.timestamp / duration : 0))),
                              y: proxy.size.height / 2)
                    .accessibilityLabel("Moment at \(MiniPlayerView.clock(moment.timestamp))")
                }
            }
        }
        .frame(height: 26)
    }
}
