//
//  RecentlyPlayedShelf.swift
//  Cue
//
//  "Recently played": a horizontal shelf of the catalog mixes you're partway through, newest
//  first across your devices, each with how much is left. Tapping resumes where you stopped.
//

import SwiftUI

struct RecentlyPlayedShelf: View {
    @ObservedObject private var moments = BookmarkManager.shared
    @ObservedObject private var catalog = MediaCatalogStore.shared
    let onPlay: (CatalogMediaItem) -> Void

    private var entries: [(item: CatalogMediaItem, position: TimeInterval)] {
        let byLibraryID = Dictionary(catalog.items.map { ($0.libraryID, $0) }, uniquingKeysWith: { first, _ in first })
        return moments.recentCatalogProgress().compactMap { entry in
            guard let item = byLibraryID[entry.identifier], item.duration > 0,
                  entry.position < item.duration - 10 else { return nil }
            return (item, entry.position)
        }
    }

    var body: some View {
        let entries = self.entries
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recently Played").font(.title3.weight(.bold))
                    .padding(.horizontal, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(entries, id: \.item.id) { entry in
                            Button { onPlay(entry.item) } label: { card(entry.item, position: entry.position) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(entry.item.title), \(minutesLeft(entry.item, entry.position))")
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .scrollClipDisabled()
            }
        }
    }

    private func card(_ item: CatalogMediaItem, position: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CatalogArtworkView(item: item, refresh: 0)
                .frame(width: 140, height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .bottom) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.black.opacity(0.35))
                            Capsule().fill(.pink).frame(width: proxy.size.width * min(position / item.duration, 1))
                        }
                    }
                    .frame(height: 4)
                    .padding(8)
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: item.kind == .audio ? "waveform" : "play.rectangle.fill")
                        .font(.caption2.weight(.bold))
                        .padding(6)
                        .background(.ultraThinMaterial, in: Circle())
                        .padding(6)
                }
            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                .frame(width: 140, alignment: .leading)
            Text(minutesLeft(item, position)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func minutesLeft(_ item: CatalogMediaItem, _ position: TimeInterval) -> String {
        let minutes = Int((item.duration - position) / 60)
        return minutes >= 60 ? (minutes % 60 == 0 ? "\(minutes / 60) h left" : "\(minutes / 60) h \(minutes % 60) min left") : "\(minutes) min left"
    }
}

/// "Rediscover": mixes nobody has played on any device for three weeks (or ever), the ones
/// you saved moments in first. The pick changes daily but stays put within a day.
struct RediscoverShelf: View {
    @ObservedObject private var moments = BookmarkManager.shared
    @ObservedObject private var catalog = MediaCatalogStore.shared
    @ObservedObject private var log = ListeningLog.shared
    let onPlay: (CatalogMediaItem) -> Void

    private var entries: [(item: CatalogMediaItem, note: String)] {
        let now = Date()
        let cutoff = now.addingTimeInterval(-21 * 86_400)
        let today = ListeningLog.dayKey(now)
        func seed(_ text: String) -> UInt64 {
            (today + text).utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        }
        let candidates = catalog.items.compactMap { item -> (item: CatalogMediaItem, note: String, hearts: Int, order: UInt64)? in
            let played = [moments.playbackProgressDate(videoIdentifier: item.libraryID), log.lastListened(mix: item.libraryID)]
                .compactMap { $0 }.max()
            if let played, played > cutoff { return nil }
            let hearts = moments.momentCount(for: item.libraryID)
            let note: String
            if hearts > 0 { note = "♥ \(hearts) moment\(hearts == 1 ? "" : "s")" }
            else if let played { note = "Last played \(played.formatted(.dateTime.month(.abbreviated).day()))" }
            else { note = "Not played yet" }
            return (item, note, hearts, seed(item.id))
        }
        return candidates
            .sorted { ($0.hearts > 0) != ($1.hearts > 0) ? $0.hearts > 0 : $0.order < $1.order }
            .prefix(10)
            .map { ($0.item, $0.note) }
    }

    var body: some View {
        let entries = catalog.items.count >= 6 ? self.entries : []
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Rediscover").font(.title3.weight(.bold))
                    .padding(.horizontal, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(entries, id: \.item.id) { entry in
                            Button { onPlay(entry.item) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CatalogArtworkView(item: entry.item, refresh: 0)
                                        .frame(width: 120, height: 120)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    Text(entry.item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                        .frame(width: 120, alignment: .leading)
                                    Text(entry.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        .frame(width: 120, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(entry.item.title), \(entry.note)")
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .scrollClipDisabled()
            }
        }
    }
}
