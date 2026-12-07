//
//  ListeningStatsView.swift
//  Cue
//
//  "Your Listening": time listened this week, a 7-day chart and the mixes you played most.
//

import Charts
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ListeningStatsView: View {
    @ObservedObject private var log = ListeningLog.shared
    @ObservedObject private var moments = BookmarkManager.shared
    @AppStorage("listeningStatsRange") private var range = 7

    var body: some View {
        let days = log.dailyTotals(last: range)
        let total = days.reduce(0) { $0 + $1.seconds }
        let top = log.topMixes(last: range)
        let streak = Self.streak(log.dailyTotals(last: 120))
        let busiest = days.max { $0.seconds < $1.seconds }
        List {
            Section {
                Picker("Range", selection: $range) {
                    Text("Week").tag(7)
                    Text("Month").tag(30)
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    Text(range == 7 ? "This week" : "Last 30 days").font(.subheadline).foregroundStyle(.secondary)
                    Text(ListeningLog.format(total)).font(.system(size: 40, weight: .bold, design: .rounded))
                    Text("\(top.count) \(top.count == 1 ? "mix" : "mixes") · \(moments.bookmarks.count) moments saved")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)

                Chart(days, id: \.day) { entry in
                    BarMark(x: .value("Day", entry.day, unit: .day),
                            y: .value("Minutes", entry.seconds / 60))
                        .foregroundStyle(Color.pink.gradient)
                        .cornerRadius(range == 7 ? 4 : 2)
                }
                .chartXAxis {
                    if range == 7 {
                        AxisMarks(values: .stride(by: .day)) { _ in
                            AxisValueLabel(format: .dateTime.weekday(.narrow))
                        }
                    } else {
                        AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()
                        AxisValueLabel { if let minutes = value.as(Double.self) { Text(Self.axisLabel(minutes)) } }
                    }
                }
                .frame(height: 160)
                .accessibilityLabel(range == 7 ? "Minutes listened each day this week" : "Minutes listened each day, last 30 days")

                if streak > 1 || (busiest?.seconds ?? 0) >= 60 {
                    HStack(spacing: 24) {
                        if streak > 1 {
                            VStack(alignment: .leading, spacing: 2) {
                                Label("\(streak) days", systemImage: "flame.fill").font(.headline).foregroundStyle(.orange)
                                Text("Listening streak").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let busiest, busiest.seconds >= 60 {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ListeningLog.format(busiest.seconds)).font(.headline)
                                Text("Busiest day · \(busiest.day.formatted(range == 7 ? .dateTime.weekday(.wide).day() : .dateTime.weekday(.abbreviated).day().month(.abbreviated)))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if !top.isEmpty {
                Section(range == 7 ? "Most played this week" : "Most played this month") {
                    ForEach(Array(top.prefix(10).enumerated()), id: \.element.key) { index, mix in
                        HStack(spacing: 12) {
                            Text("\(index + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22)
                            Text(mix.title).lineLimit(2)
                            Spacer()
                            Text(ListeningLog.format(mix.seconds)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Section {
                    Text("Play a mix and your listening shows up here.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Your Listening")
        #if DEBUG && os(iOS)
        .task {
            // CUE_RECAP_RENDER=1: writes the recap card to Documents/recap.png (visual checks).
            guard ProcessInfo.processInfo.environment["CUE_RECAP_RENDER"] != nil,
                  let data = try? await RecapImage(card: ListeningRecapCard(title: "My week on Cue", total: total, streak: max(streak, 3),
                                                                             top: Array(top.prefix(5)), days: days.map(\.seconds))).exported(as: .png),
                  let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            try? data.write(to: documents.appendingPathComponent("recap.png"))
        }
        #endif
        .toolbar {
            if total >= 60 {
                ToolbarItem {
                    // A recap card to share (the week or month shown), like a small "Wrapped".
                    let card = ListeningRecapCard(title: range == 7 ? "My week on Cue" : "My month on Cue",
                                                  total: total, streak: streak, top: Array(top.prefix(5)), days: days.map(\.seconds))
                    ShareLink(item: RecapImage(card: card),
                              preview: SharePreview(card.title, image: Image(systemName: "chart.bar.fill"))) {
                        Label("Share Recap", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }

    /// Consecutive days with at least 5 minutes, ending today (or yesterday, so a streak isn't
    /// shown as broken before today's listening).
    static func streak(_ days: [(day: Date, seconds: Double)]) -> Int {
        var remaining = days
        if let today = remaining.last, today.seconds < 300 { remaining.removeLast() }
        var count = 0
        for entry in remaining.reversed() {
            guard entry.seconds >= 300 else { break }
            count += 1
        }
        return count
    }

    /// "90m" reads worse than "1.5h"; small values keep a decimal so labels don't repeat.
    static func axisLabel(_ minutes: Double) -> String {
        if minutes >= 60 { return minutes.truncatingRemainder(dividingBy: 60) == 0 ? "\(Int(minutes / 60))h" : String(format: "%.1fh", minutes / 60) }
        if minutes < 10, minutes.rounded() != minutes { return String(format: "%.1fm", minutes) }
        return "\(Int(minutes))m"
    }
}

/// Compact entry point for the Library: this week's time listened.
struct ListeningSummaryRow: View {
    @ObservedObject private var log = ListeningLog.shared

    var body: some View {
        let week = log.dailyTotals(last: 7).reduce(0) { $0 + $1.seconds }
        HStack {
            Label("Your Listening", systemImage: "chart.bar.fill")
            Spacer()
            Text(week >= 60 ? "\(ListeningLog.format(week)) this week" : "").foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

/// The shareable recap: time listened, streak and top mixes on a gradient card.
struct ListeningRecapCard: View {
    let title: String
    let total: Double
    let streak: Int
    let top: [(key: String, title: String, seconds: Double)]
    /// Seconds per day, oldest first (the shape of the week or month).
    var days: [Double] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title.uppercased()).font(.system(size: 15, weight: .heavy)).tracking(2).opacity(0.8)
            Text(ListeningLog.format(total)).font(.system(size: 64, weight: .black, design: .rounded))
                .minimumScaleFactor(0.5).lineLimit(1)
            if streak > 1 {
                Label("\(streak)-day streak", systemImage: "flame.fill").font(.system(size: 20, weight: .bold))
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(top.enumerated()), id: \.element.key) { index, mix in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)").font(.system(size: 18, weight: .heavy, design: .rounded)).opacity(0.6).frame(width: 22)
                        Text(mix.title).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                        Spacer(minLength: 8)
                        Text(ListeningLog.format(mix.seconds)).font(.system(size: 15, weight: .medium).monospacedDigit()).opacity(0.75)
                    }
                }
            }
            Spacer(minLength: 0)
            if let peak = days.max(), peak > 0 {
                HStack(alignment: .bottom, spacing: days.count > 10 ? 3 : 8) {
                    ForEach(Array(days.enumerated()), id: \.offset) { _, seconds in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(.white.opacity(seconds > 0 ? 0.85 : 0.2))
                            .frame(height: max(4, 120 * seconds / peak))
                    }
                }
                .frame(height: 120, alignment: .bottom)
            }
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                Text("Cue").font(.system(size: 16, weight: .heavy))
            }
            .opacity(0.7)
        }
        .foregroundStyle(.white)
        .padding(36)
        .frame(width: 540, height: 720, alignment: .topLeading)
        .background(LinearGradient(colors: [Color(red: 0.93, green: 0.18, blue: 0.47), Color(red: 0.29, green: 0.12, blue: 0.55),
                                            Color(red: 0.05, green: 0.05, blue: 0.14)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }

}

/// The recap as a PNG, rendered only when a share target is picked (not on every redraw).
struct RecapImage: Transferable {
    let card: ListeningRecapCard

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { recap in
            try await MainActor.run {
                let renderer = ImageRenderer(content: recap.card)
                renderer.scale = 2
                guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                return data as Data
            }
        }
    }
}
