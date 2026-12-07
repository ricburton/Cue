//
//  CatalogLocalVideos+Mac.swift
//  CueMac
//
//  macOS stand-in for the iOS `CatalogLocalVideos` (Photos + Documents scan) that
//  `CatalogMediaTransfer` consults. It reports catalog items (audio and video) that
//  already exist byte-for-byte on this Mac, so the transfer never downloads them.
//  Candidates are the Mac library's own local files, registered by `MacServerLibrary`.
//

import Combine
import Foundation
import OSLog

@MainActor
final class CatalogLocalVideos: ObservableObject {
    static let shared = CatalogLocalVideos()

    /// Bumped whenever the set of verified local copies changes (`CatalogMediaTransfer` listens).
    @Published private(set) var revision = 0

    struct Candidate: Hashable {
        let url: URL
        /// The `MacMix.id` this file is listed under.
        let mixID: String
    }

    private struct Match: Codable {
        let item: CatalogMediaItem
        let copy: CatalogVerifiedLocalCopy
        let mixID: String
    }

    private struct Original: Decodable {
        let sha256: String
        let byteSize: Int64
        let originalSHA256: String
        let originalByteSize: Int64
    }

    private var matches: [String: Match]
    private var candidates: [Candidate] = []
    private var tasks: [String: Task<URL?, Never>] = [:]
    private let receiptURL: URL
    private let verifier: CatalogLocalCopyVerifier
    private let originals: [Original]

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ExistingMedia", isDirectory: true)
        receiptURL = directory.appendingPathComponent("matches.json")
        verifier = CatalogLocalCopyVerifier(cacheURL: directory.appendingPathComponent("fingerprints.json"))
        matches = (try? JSONDecoder().decode([String: Match].self, from: Data(contentsOf: receiptURL))) ?? [:]
        originals = Bundle.main.url(forResource: "CatalogOriginalFingerprints", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([Original].self, from: $0) } ?? []
        if originals.isEmpty { serverLog.error("CatalogOriginalFingerprints.json is missing from the bundle") }
        matches = matches.filter { $0.value.copy.isAvailable }
    }

    private func key(_ item: CatalogMediaItem) -> String { "\(item.sha256):\(item.byteSize)" }

    // MARK: - API used by CatalogMediaTransfer

    func localURL(for item: CatalogMediaItem) -> URL? {
        guard let match = matches[key(item)], match.copy.isAvailable else { return nil }
        return match.copy.url
    }

    var availableItems: [CatalogMediaItem] {
        matches.values.filter { $0.copy.isAvailable }.map(\.item)
    }

    /// Verifies against the registered library files. Never downloads or copies anything.
    @discardableResult func check(_ item: CatalogMediaItem) async -> URL? {
        await verify(item, candidates: candidates)
    }

    // MARK: - Mac library integration

    /// The library mix a verified copy is listed under.
    func localMixID(for item: CatalogMediaItem) -> String? {
        guard let match = matches[key(item)], match.copy.isAvailable else { return nil }
        return match.mixID
    }

    /// The published file itself, plus the original master it was made from.
    func fingerprints(for item: CatalogMediaItem) -> Set<CatalogFileFingerprint> {
        var expected: Set<CatalogFileFingerprint> = [.init(sha256: item.sha256, byteSize: item.byteSize)]
        for source in originals where source.sha256 == item.sha256 && source.byteSize == item.byteSize {
            expected.insert(.init(sha256: source.originalSHA256, byteSize: source.originalByteSize))
        }
        return expected
    }

    func sizes(for item: CatalogMediaItem) -> Set<Int64> { Set(fingerprints(for: item).map(\.byteSize)) }

    /// Replaces the library's local files and drops copies that moved, changed or left the library.
    func register(_ candidates: [Candidate], libraryMixIDs: Set<String>) {
        self.candidates = candidates
        let available = matches.filter { $0.value.copy.isAvailable && libraryMixIDs.contains($0.value.mixID) }
        guard available.count != matches.count else { return }
        matches = available
        persist()
        revision += 1
    }

    /// SHA-256 checks only files whose size equals the item's (or its original's) and whose
    /// bytes are on this Mac: hashing an iCloud placeholder would download all of it.
    func verify(_ item: CatalogMediaItem, candidates supplied: [Candidate]) async -> URL? {
        if let url = localURL(for: item) { return url }
        let identity = key(item)
        if let task = tasks[identity] { return await task.value }

        let expected = fingerprints(for: item)
        let sizes = Set(expected.map(\.byteSize))
        let eligible = supplied.filter { candidate in
            guard let stamp = CatalogLocalFileStamp.read(candidate.url), sizes.contains(stamp.size) else { return false }
            return !MacLibrary.isDataless(candidate.url)
        }
        guard !eligible.isEmpty else { return nil }

        let task = Task<URL?, Never> { [verifier] in
            let started = Date()
            do {
                // The verifier is an actor: hashing runs off the main thread, and results are
                // cached by inode/size/mtime/ctime so unchanged files are never hashed twice.
                guard let copy = try await verifier.match(candidates: eligible.map(\.url), fingerprints: expected) else {
                    serverLog.info("No byte-identical copy of \(item.title, privacy: .public) among \(eligible.count) same-size files")
                    return nil
                }
                let mixID = eligible.first { $0.url.standardizedFileURL.resolvingSymlinksInPath() == copy.url }?.mixID
                    ?? "file:" + copy.url.path
                matches[identity] = Match(item: item, copy: copy, mixID: mixID)
                persist()
                revision += 1
                let which = copy.fingerprint.sha256 == item.sha256 ? "published file" : "original master"
                serverLog.info("Verified \(item.title, privacy: .public) = \(copy.url.lastPathComponent, privacy: .public) (SHA-256 of \(which, privacy: .public), \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public)s)")
                return copy.url
            } catch {
                serverLog.error("Verifying \(item.title, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        tasks[identity] = task
        let url = await task.value
        tasks.removeValue(forKey: identity)
        return url
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: receiptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(matches).write(to: receiptURL, options: .atomic)
    }
}
