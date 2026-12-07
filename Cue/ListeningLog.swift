//
//  ListeningLog.swift
//  Cue
//
//  Time actually listened, per day and per mix, for "Your Listening". Every player reports
//  (mix, position, playing) as it ticks; only small forward steps while playing count, so
//  seeks, scrubbing and paused ticks never inflate the totals. Kept on this device (120 days).
//

import Combine
import Foundation
import OSLog
import Security

private let listeningLog = Logger(subsystem: "Cue", category: "Listening")

/// One device's log as synced through `/v1/listening/sync`.
nonisolated struct ListeningDeviceLog: Codable, Equatable, Sendable {
    var updatedAt: Double
    var days: [String: [String: Double]]
    var titles: [String: String]
}

nonisolated struct ListeningPayload: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var devices: [String: ListeningDeviceLog]
}

@MainActor
final class ListeningLog: ObservableObject {
    static let shared = ListeningLog()

    /// "yyyy-MM-dd" → mix key → seconds.
    /// Not @Published: players report every 0.25–1 s. Views refresh when `save()` publishes.
    private(set) var days: [String: [String: Double]] = [:]
    /// Mix key → display title (the latest seen).
    private(set) var titles: [String: String] = [:]
    private var lastPosition: [String: Double] = [:]
    private var unsaved = 0.0
    private let defaults: UserDefaults
    private static let daysKey = "listeningLogDays", titlesKey = "listeningLogTitles"
    private static let deviceKey = "listeningDeviceID", remoteKey = "listeningRemoteDevices", updatedKey = "listeningUpdatedAt"
    /// This device's ID in the synced log (other devices' logs are kept alongside).
    let deviceID: String
    /// Other devices' logs (from sync), by device ID.
    private(set) var remoteDevices: [String: ListeningDeviceLog] = [:]
    private var updatedAt: Double
    private static let keptDays = 120

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.daysKey),
           let decoded = try? JSONDecoder().decode([String: [String: Double]].self, from: data) { days = decoded }
        titles = defaults.dictionary(forKey: Self.titlesKey) as? [String: String] ?? [:]
        let identity = Self.persistentDeviceID(defaults: defaults)
        deviceID = identity.id
        updatedAt = defaults.double(forKey: Self.updatedKey)
        if let data = defaults.data(forKey: Self.remoteKey),
           let decoded = try? JSONDecoder().decode([String: ListeningDeviceLog].self, from: data) { remoteDevices = decoded }
        if let previous = identity.restoredFrom, !days.isEmpty {
            // A restored backup: this history belongs to the device it was backed up from (which
            // may still be in use). Keep it as that device's so totals don't count it twice;
            // only listening from now on is this device's.
            if remoteDevices[previous] == nil {
                remoteDevices[previous] = ListeningDeviceLog(updatedAt: updatedAt, days: days, titles: titles)
                if let data = try? JSONEncoder().encode(remoteDevices) { defaults.set(data, forKey: Self.remoteKey) }
            }
            days = [:]
            titles = [:]
            updatedAt = 0
            defaults.removeObject(forKey: Self.daysKey)
            defaults.removeObject(forKey: Self.titlesKey)
            defaults.removeObject(forKey: Self.updatedKey)
        }
    }

    /// The device ID lives in the Keychain (this device only), so restoring a backup onto a
    /// new phone doesn't give two phones the same ID. UserDefaults keeps a copy plus a marker:
    /// a marker without a Keychain item means a restored backup, so this device starts a new
    /// ID (`restoredFrom` is the backed-up device's). A Keychain that can't be read right now
    /// (before first unlock, a denied prompt) keeps the stored ID rather than inventing one.
    private static func persistentDeviceID(defaults: UserDefaults) -> (id: String, restoredFrom: String?) {
        let markerKey = "listeningDeviceIDInKeychain"
        let stored = defaults.string(forKey: deviceKey).flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
        guard defaults === UserDefaults.standard else {
            // Test instances: plain defaults.
            if let stored { return (stored, nil) }
            let id = UUID().uuidString
            defaults.set(id, forKey: deviceKey)
            return (id, nil)
        }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "Cue").listening-device",
                                    kSecAttrAccount as String: "device"]
        func read() -> (OSStatus, String?) {
            var result: CFTypeRef?
            var lookup = query
            lookup[kSecReturnData as String] = true
            let status = SecItemCopyMatching(lookup as CFDictionary, &result)
            let id = (result as? Data).flatMap { String(data: $0, encoding: .utf8) }.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
            return (status, id)
        }
        let (status, keychainID) = read()
        if status == errSecSuccess, let keychainID {
            if stored != keychainID { defaults.set(keychainID, forKey: deviceKey) }
            return (keychainID, nil)
        }
        guard status == errSecItemNotFound else {
            listeningLog.error("Listening device ID: Keychain unavailable (\(status, privacy: .public)); using the stored ID")
            if let stored { return (stored, nil) }
            let id = UUID().uuidString
            defaults.set(id, forKey: deviceKey)
            return (id, nil)
        }
        let restored = defaults.bool(forKey: markerKey) && stored != nil
        let id = restored ? UUID().uuidString : (stored ?? UUID().uuidString)
        var item = query
        item[kSecValueData as String] = Data(id.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        switch SecItemAdd(item as CFDictionary, nil) {
        case errSecSuccess:
            defaults.set(true, forKey: markerKey)
        case errSecDuplicateItem:
            if case (errSecSuccess, let existing?) = read() {
                defaults.set(existing, forKey: deviceKey)
                return (existing, nil)
            }
        default:
            break
        }
        defaults.set(id, forKey: deviceKey)
        if restored { listeningLog.info("Listening device ID: restored backup, new ID") }
        return (id, restored ? stored : nil)
    }

    // MARK: - Sync

    /// This device's log for `/v1/listening/sync` (saving first so it's current). Nothing of
    /// this device's is sent until it has listened, and values are kept inside what servers accept.
    func syncPayload() -> ListeningPayload {
        if unsaved > 0 { save() }
        guard !days.isEmpty else { return ListeningPayload(devices: [:]) }
        let fits = { (text: String) in !text.isEmpty && text.utf8.count <= 1_024 }
        var cleanDays: [String: [String: Double]] = [:]
        for (day, mixes) in days {
            let clean = mixes.filter { fits($0.key) }.mapValues { min(max($0.rounded(), 0), 86_400) }
            if !clean.isEmpty { cleanDays[day] = clean }
        }
        var cleanTitles: [String: String] = [:]
        for (key, title) in titles where fits(key) {
            var text = title
            while text.utf8.count > 1_024 { text.removeLast() }
            cleanTitles[key] = text
        }
        return ListeningPayload(devices: [deviceID: ListeningDeviceLog(updatedAt: updatedAt, days: cleanDays, titles: cleanTitles)])
    }

    /// Other devices' logs belong to one backup account; a different one starts clean.
    func useAccount(_ scope: String) {
        let key = "listeningAccountScope"
        guard defaults.string(forKey: key) != scope else { return }
        defaults.set(scope, forKey: key)
        clearRemote()
    }

    func clearRemote() {
        guard !remoteDevices.isEmpty else { return }
        remoteDevices = [:]
        defaults.removeObject(forKey: Self.remoteKey)
        lastDayIndex = nil
        objectWillChange.send()
    }

    /// Keeps the other devices' logs from the server's merged map. The server's copy of this
    /// device's own log is merged back in (largest value per day and mix): after a reinstall
    /// the Keychain ID survives but the local log is empty, and it must not replace the history.
    func applyRemote(_ payload: ListeningPayload) {
        var changed = false
        if let own = payload.devices.first(where: { $0.key.uppercased() == deviceID.uppercased() })?.value {
            for (day, mixes) in own.days {
                for (key, seconds) in mixes where seconds > (days[day]?[key] ?? 0) {
                    days[day, default: [:]][key] = seconds
                    changed = true
                }
            }
            for (key, title) in own.titles where titles[key] == nil { titles[key] = title; changed = true }
            if own.updatedAt > updatedAt { updatedAt = own.updatedAt; defaults.set(updatedAt, forKey: Self.updatedKey) }
            if changed { persist() }
        }
        let others = payload.devices.filter { $0.key.uppercased() != deviceID.uppercased() }
        if others != remoteDevices {
            remoteDevices = others
            if let data = try? JSONEncoder().encode(others) { defaults.set(data, forKey: Self.remoteKey) }
            changed = true
        }
        guard changed else { return }
        lastDayIndex = nil
        objectWillChange.send()
    }

    /// Every device's days, for totals.
    private var allDays: [[String: [String: Double]]] { [days] + remoteDevices.values.map(\.days) }

    /// Gregorian in the local time zone: a Buddhist- or Japanese-calendar phone must write the
    /// same day keys as a Gregorian Mac.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Called by players on each time tick.
    func observe(mix identifier: String, title: String, position: Double, playing: Bool, now: Date = Date()) {
        let key = MomentsMediaIdentity.canonicalIdentifier(identifier)
        defer { lastPosition[key] = position }
        guard playing, let last = lastPosition[key] else { return }
        let step = position - last
        // Normal playback between ticks (≤ 3 s); anything else is a seek, a jump or a stall.
        guard step > 0, step <= 3 else { return }
        let day = Self.dayKey(now)
        days[day, default: [:]][key] = min((days[day]?[key] ?? 0) + step, 86_400)
        if titles[key] != title { titles[key] = title }
        unsaved += step
        if unsaved >= 30 { save() }
    }

    /// Saves recorded listening. Publishes (views refresh) only when something changed.
    func save() {
        let recorded = unsaved > 0
        if recorded {
            // Never goes backwards (a clock set back would make the server ignore this device).
            updatedAt = max(Date().timeIntervalSince1970, updatedAt + 0.001)
            defaults.set(updatedAt, forKey: Self.updatedKey)
        }
        unsaved = 0
        let cutoff = Self.dayKey(Self.calendar.date(byAdding: .day, value: -Self.keptDays, to: Date()) ?? Date())
        let pruned = days.keys.contains { $0 < cutoff }
        guard recorded || pruned else { return }
        objectWillChange.send()
        days = days.filter { $0.key >= cutoff }
        persist()
        lastDayIndex = nil
    }

    private func persist() {
        let kept = Set(days.values.flatMap(\.keys))
        titles = titles.filter { kept.contains($0.key) }
        if let data = try? JSONEncoder().encode(days) { defaults.set(data, forKey: Self.daysKey) }
        defaults.set(titles, forKey: Self.titlesKey)
    }

    // MARK: - Summaries

    /// Seconds per day for the last `count` days, oldest first.
    func dailyTotals(last count: Int = 7, now: Date = Date()) -> [(day: Date, seconds: Double)] {
        (0..<count).reversed().compactMap { offset in
            guard let date = Self.calendar.date(byAdding: .day, value: -offset, to: Self.calendar.startOfDay(for: now)) else { return nil }
            let key = Self.dayKey(date)
            return (date, allDays.reduce(0) { $0 + ($1[key]?.values.reduce(0, +) ?? 0) })
        }
    }

    /// Mixes by time listened over the last `count` days.
    func topMixes(last count: Int = 7, now: Date = Date()) -> [(key: String, title: String, seconds: Double)] {
        var totals: [String: Double] = [:]
        for (day, _) in dailyTotals(last: count, now: now) {
            for log in allDays {
                for (key, seconds) in log[Self.dayKey(day)] ?? [:] { totals[key, default: 0] += seconds }
            }
        }
        let remoteTitles = remoteDevices.values.reduce(into: [String: String]()) { $0.merge($1.titles) { first, _ in first } }
        return totals.map { ($0.key, titles[$0.key] ?? remoteTitles[$0.key] ?? "Mix", $0.value) }.sorted { $0.seconds > $1.seconds }
    }

    /// The last day any device listened to this mix (within the kept 120 days).
    func lastListened(mix identifier: String) -> Date? {
        guard let day = lastDay[MomentsMediaIdentity.canonicalIdentifier(identifier)] else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Self.calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Mix key → latest day (any device) with at least a minute of listening. Rebuilt lazily
    /// after saves and syncs, so shelves can ask per mix cheaply.
    private var lastDayIndex: [String: String]?
    private var lastDay: [String: String] {
        if let lastDayIndex { return lastDayIndex }
        var index: [String: String] = [:]
        for log in allDays {
            for (day, mixes) in log {
                for (key, seconds) in mixes where seconds >= 60 && day > (index[key] ?? "") { index[key] = day }
            }
        }
        lastDayIndex = index
        return index
    }

    static func format(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
