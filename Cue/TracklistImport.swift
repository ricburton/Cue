//
//  TracklistImport.swift
//  Cue
//
//  "Paste Tracklist": turns a tracklist copied from a YouTube description, SoundCloud or a
//  tracklist site ("00:00 Artist – Title" per line) into named moments, so a mix gets its
//  tracks in the ♪ label, the tracklist menu, AirPods skipping and Share Tracklist, on every
//  device (moments and names sync). Shared by the iPhone and Mac apps.
//

import Foundation

nonisolated enum TracklistImport {
    struct Entry: Equatable, Sendable {
        let time: TimeInterval
        let name: String
    }

    /// Lines with a timestamp ("1:02:03", "62:03", "[05:10]", "(5:10)") anywhere, a name
    /// around it, optional numbering ("01." / "1)" / "#1") and separators ("-", "–", "|").
    /// Lines without a time or name are skipped; entries are sorted and de-duplicated by
    /// second, and anything past `duration` (when known) is dropped.
    static func parse(_ text: String, duration: TimeInterval? = nil) -> [Entry] {
        let pattern = try! NSRegularExpression(pattern: #"[\[\(]?\b(?:(\d{1,2}):)?(\d{1,3}):(\d{2})\b[\]\)]?"#)
        var entries: [Entry] = []
        var inputOrder: [TimeInterval] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = pattern.firstMatch(in: line, range: range),
                  let minutesRange = Range(match.range(at: 2), in: line),
                  let secondsRange = Range(match.range(at: 3), in: line),
                  let whole = Range(match.range, in: line),
                  let minutes = Int(line[minutesRange]), let seconds = Int(line[secondsRange]), seconds < 60 else { continue }
            // "doors 12:00 AM", "10:30 pm": a clock time, not a position in the mix.
            let after = line[whole.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            if after.hasPrefix("am") || after.hasPrefix("pm") || after.hasPrefix("a.m") || after.hasPrefix("p.m") { continue }
            let hours = Range(match.range(at: 1), in: line).flatMap { Int(line[$0]) } ?? 0
            if hours > 0, minutes >= 60 { continue }
            let time = TimeInterval(hours * 3_600 + minutes * 60 + seconds)
            if let duration, duration > 0, time > duration { continue }
            var name = line
            name.removeSubrange(whole)
            name = clean(name)
            // "01:02:03 - 01:05:00 Track": drop the range's end time too.
            if let second = pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
               second.range.location == 0, let end = Range(second.range, in: name) {
                name.removeSubrange(end)
                name = clean(name)
            }
            guard !name.isEmpty else { continue }
            inputOrder.append(time)
            entries.append(Entry(time: time, name: name))
        }
        // Short times that go backwards in the list are track lengths ("Artist - Title 3:45"),
        // not positions in the mix: nothing to import.
        if inputOrder.count >= 3, inputOrder.allSatisfy({ $0 < 900 }),
           zip(inputOrder, inputOrder.dropFirst()).contains(where: { $0 > $1 }) { return [] }
        var seen = Set<Int>()
        return entries.sorted { $0.time < $1.time }.filter { seen.insert(Int($0.time)).inserted }
    }

    /// Strips numbering, separators and brackets left around the timestamp.
    private static func clean(_ text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespaces)
        name = name.replacingOccurrences(of: #"^(?:#?\d{1,3}[\.\)]|#\d{1,3})\s+"#, with: "", options: .regularExpression)
        let edges = CharacterSet(charactersIn: "-–—−‒―|:•·*>@~▶►▸").union(.whitespaces)
        name = name.trimmingCharacters(in: edges)
        // Numbering that came after the time ("00:00 01. Artist – Title").
        name = name.replacingOccurrences(of: #"^(?:#?\d{1,3}[\.\)])\s+"#, with: "", options: .regularExpression)
        return name.trimmingCharacters(in: edges)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
    }

    /// Saves the entries as named moments on a mix, in one save and one sync. Existing
    /// names are never replaced. Returns how many moments were added or named.
    @MainActor @discardableResult
    static func apply(_ entries: [Entry], to identifier: String, in manager: BookmarkManager? = nil) -> Int {
        (manager ?? .shared).addNamedMoments(videoIdentifier: identifier, entries.map { ($0.time, $0.name) })
    }
}

#if os(iOS)
import SwiftUI

/// Paste a tracklist; Cue shows what it found and adds the tracks as named moments.
struct TracklistImportSheet: View {
    let identifier: String
    let title: String
    let duration: TimeInterval
    var initialText = ""
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        let entries = TracklistImport.parse(text, duration: duration > 0 ? duration : nil)
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 140)
                        .font(.callout.monospaced())
                } header: {
                    Text("Paste a tracklist")
                } footer: {
                    Text("One track per line with its time, as in YouTube descriptions or tracklist sites: “1:02:03 Artist – Title”. Each track becomes a named moment on your devices; names you've already given are kept.")
                }
                if !entries.isEmpty {
                    Section("\(entries.count) \(entries.count == 1 ? "track" : "tracks") found") {
                        ForEach(entries, id: \.time) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(MiniPlayerView.clock(entry.time)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                Text(entry.name).lineLimit(2)
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if text.isEmpty { text = initialText } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add \(entries.count)") {
                        TracklistImport.apply(entries, to: identifier)
                        dismiss()
                    }
                    .disabled(entries.isEmpty)
                }
            }
        }
    }
}
#endif
