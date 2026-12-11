import SwiftUI
import Combine

struct MixPlaylist: Codable, Identifiable {
    let id: UUID
    var name: String
    var mixIDs: [String]
}

@MainActor
final class LibraryCollection: ObservableObject {
    static let shared = LibraryCollection()
    private let defaults = UserDefaults.standard
    @Published private(set) var favorites: Set<String>
    @Published private(set) var playlists: [MixPlaylist] = []
    @Published private(set) var recent: [String]

    private init() {
        favorites = Set(defaults.stringArray(forKey: "CueFavorites") ?? [])
        recent = defaults.stringArray(forKey: "CueRecentMixes") ?? []
        if recent.isEmpty, let prior = defaults.string(forKey: "CueLastLibraryMix") { recent = [prior] }
        let data = defaults.data(forKey: "CuePlaylists") ?? Data()
        playlists = (try? JSONDecoder().decode([MixPlaylist].self, from: data)) ?? []
    }

    func record(_ mix: Mix) {
        guard recent.first != mix.id else { return }
        recent = [mix.id] + recent.filter { $0 != mix.id }.prefix(39)
        defaults.set(recent, forKey: "CueRecentMixes")
    }

    func toggleFavorite(_ mix: Mix) {
        if !favorites.insert(mix.id).inserted { favorites.remove(mix.id) }
        defaults.set(Array(favorites), forKey: "CueFavorites")
    }

    func create(name: String, including mix: Mix? = nil) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        playlists.append(MixPlaylist(id: UUID(), name: name, mixIDs: mix.map { [$0.id] } ?? []))
        save()
    }

    func set(_ mix: Mix, in playlist: MixPlaylist, included: Bool) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        if included {
            if !playlists[i].mixIDs.contains(mix.id) { playlists[i].mixIDs.append(mix.id) }
        } else {
            playlists[i].mixIDs.removeAll { $0 == mix.id }
        }
        save()
    }

    func move(_ indices: IndexSet, to destination: Int, in playlist: MixPlaylist, visible: [Mix]) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        var ids = visible.map(\.id)
        let available = Set(ids)
        ids.move(fromOffsets: indices, toOffset: destination)
        playlists[i].mixIDs = ids + playlists[i].mixIDs.filter { !available.contains($0) }
        save()
    }

    func delete(_ playlist: MixPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(playlists) { defaults.set(data, forKey: "CuePlaylists") }
    }
}

struct PlaylistManager: View {
    let adding: Mix?
    var play: ((Mix, [Mix]) -> Void)?
    @ObservedObject private var collection = LibraryCollection.shared
    @State private var creating = false
    @State private var name = ""
    @State private var removing: MixPlaylist?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button("New playlist", systemImage: "plus.circle") { creating = true }
                ForEach(collection.playlists) { playlist in
                    if let adding {
                        let included = playlist.mixIDs.contains(adding.id)
                        Button {
                            collection.set(adding, in: playlist, included: !included)
                        } label: {
                            HStack {
                                Text(playlist.name)
                                Spacer()
                                if included { Image(systemName: "checkmark").accessibilityLabel("Included") }
                            }
                        }
                    } else {
                        NavigationLink {
                            PlaylistDetail(id: playlist.id, play: play)
                        } label: {
                            Label(playlist.name, systemImage: "music.note.list")
                            Spacer()
                            Text(playlist.mixIDs.count, format: .number).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { removing = playlist }
                        }
                    }
                }
            }
            .navigationTitle(adding == nil ? "Playlists" : "Add to playlist")
            .toolbar { Button("Done") { dismiss() } }
            .alert("New playlist", isPresented: $creating) {
                TextField("Playlist name", text: $name)
                Button("Create") {
                    collection.create(name: name, including: adding)
                    name = ""
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) { name = "" }
            }
            .alert("Delete playlist?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { playlist in
                Button("Delete", role: .destructive) { collection.delete(playlist) }
                Button("Cancel", role: .cancel) {}
            } message: { playlist in Text("Your mixes and downloads will stay in Music.") }
        }
    }
}

private struct PlaylistDetail: View {
    let id: UUID
    let play: ((Mix, [Mix]) -> Void)?
    @ObservedObject private var collection = LibraryCollection.shared
    @ObservedObject private var model = LibraryDownloads.shared

    var body: some View {
        if let playlist = collection.playlists.first(where: { $0.id == id }) {
            let index = Dictionary(model.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let mixes = playlist.mixIDs.compactMap { index[$0] }
            List {
                if mixes.isEmpty {
                    ContentUnavailableView("No mixes here", systemImage: "music.note.list",
                        description: Text("Open a mix and tap Add to playlist."))
                } else {
                    Button("Download playlist", systemImage: "arrow.down.circle") { model.enqueue(mixes) }
                        .disabled(!model.ready || mixes.allSatisfy { model.saved.contains($0.id) || model.pending.contains($0.id) })
                    ForEach(mixes) { mix in
                        Button { play?(mix, mixes) } label: {
                            HStack {
                                MixCover(mix: mix).frame(width: 46, height: 46)
                                Text(mix.title).lineLimit(2)
                            }
                        }.buttonStyle(.plain).accessibilityLabel(mix.title).accessibilityIdentifier("playlist.track." + mix.id)
                    }
                    .onMove { collection.move($0, to: $1, in: playlist, visible: mixes) }
                    .onDelete { offsets in
                        for i in offsets { collection.set(mixes[i], in: playlist, included: false) }
                    }
                }
            }.navigationTitle(playlist.name).toolbar { EditButton() }
        }
    }
}
