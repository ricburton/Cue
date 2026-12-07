import Foundation

@main
struct CatalogChecks {
    static func main() throws {
        let base: [String: Any] = ["id":"mix-one", "kind":"video", "title":"Mix", "duration":3660,
            "byteSize":4_610_000_000, "sha256":String(repeating:"a",count:64), "url":"https://media.example.com/media/a.mp4",
            "mimeType":"video/mp4", "fileExtension":"mp4", "version":"1"]
        func item(_ change: [String: Any] = [:]) throws -> CatalogMediaItem {
            try JSONDecoder().decode(CatalogMediaItem.self, from: JSONSerialization.data(withJSONObject: base.merging(change,uniquingKeysWith: { _, new in new })))
        }
        func rejected(_ change: [String: Any]) throws {
            do { try item(change).validate(); fatalError("accepted invalid: \(change)") }
            catch is CatalogValidationError {}
        }
        let valid = try item()
        try valid.validate()
        assert(valid.libraryID == "catalog:mix-one")
        try rejected(["id":"../../private"])
        try rejected(["byteSize":0])
        try rejected(["duration":-1])
        try rejected(["url":"http://example.com/a.mp4"])
        try rejected(["url":"https://user:password@example.com/a.mp4"])
        try rejected(["sha256":"wrong"])
        try rejected(["fileExtension":"../mp4"])
        try rejected(["mimeType":"text/html"])
        try rejected(["title":" "])
        try rejected(["version":""])
        do { try MediaCatalog(schemaVersion:1,version:"1",items:[valid,valid]).validate(); fatalError("duplicate ID accepted") }
        catch is CatalogValidationError {}
        do { try MediaCatalog(schemaVersion:2,version:"1",items:[valid]).validate(); fatalError("schema accepted") }
        catch is CatalogValidationError {}
        let local = try item(["url":"http://127.0.0.1:8765/video.mp4"])
        try local.validate(allowLocalhost:true)
        do { try local.validate(); fatalError("production HTTP accepted") } catch is CatalogValidationError {}
        let roundTrip = try JSONDecoder().decode(CatalogMediaItem.self, from: JSONEncoder().encode(valid))
        assert(roundTrip == valid)
        let updated = try item(["sha256":String(repeating:"b",count:64), "version":"2"])
        let oldCatalog = MediaCatalog(schemaVersion:1,version:"1",items:[valid])
        let pending = CatalogLibrarySnapshot(catalog:oldCatalog,pendingUpdates:[updated])
        let relaunched = try CatalogLibrarySnapshot.decode(JSONEncoder().encode(pending),allowLocalhost:false)
        let waiting = relaunched.adoptingCompletedUpdates { _ in false }
        assert(waiting.catalog.items == [valid] && waiting.pendingUpdates == [updated])
        let completed = relaunched.adoptingCompletedUpdates { $0.sha256 == updated.sha256 }
        assert(completed.catalog.items == [updated] && completed.pendingUpdates.isEmpty)
        let legacy = try CatalogLibrarySnapshot.decode(JSONEncoder().encode(oldCatalog),allowLocalhost:false)
        assert(legacy.catalog.items == [valid] && legacy.pendingUpdates.isEmpty)
        do {
            let malformed = CatalogLibrarySnapshot(catalog:oldCatalog,pendingUpdates:[updated,updated])
            _ = try CatalogLibrarySnapshot.decode(JSONEncoder().encode(malformed),allowLocalhost:false)
            fatalError("duplicate pending update accepted")
        } catch is CatalogValidationError {}
        // v1 finishes after a refresh already made v2 current: v1 must remain
        // reachable through Saved, while v2 remains an explicit pending update.
        let newCatalog = MediaCatalog(schemaVersion: 1, version: "2", items: [updated])
        let late = CatalogLibrarySnapshot(catalog: newCatalog).reconcilingSavedItems([valid])
        assert(late.catalog.items == [valid] && late.pendingUpdates == [updated])
        assert(late.catalog.items[0].libraryID == updated.libraryID)
        let lateRelaunched = try CatalogLibrarySnapshot.decode(JSONEncoder().encode(late), allowLocalhost: false)
        let latestSaved = lateRelaunched.reconcilingSavedItems([valid, updated])
        assert(latestSaved.catalog.items == [updated] && latestSaved.pendingUpdates.isEmpty)
        // Old completion must never roll back a verified current version.
        let staysLatest = latestSaved.reconcilingSavedItems([updated, valid])
        assert(staysLatest.catalog.items == [updated] && staysLatest.pendingUpdates.isEmpty)
        let removed = try item(["id": "removed-mix", "sha256": String(repeating: "c", count: 64)])
        let retained = latestSaved.reconcilingSavedItems([valid, updated, removed])
        assert(retained.catalog.items == [updated, removed] && retained.pendingUpdates.isEmpty)
        let newest = try item(["sha256": String(repeating: "d", count: 64), "version": "3"])
        let existingPending = CatalogLibrarySnapshot(catalog: newCatalog, pendingUpdates: [newest])
            .reconcilingSavedItems([valid])
        assert(existingPending.catalog.items == [valid] && existingPending.pendingUpdates == [newest])
        let wrongSize = try item(["byteSize": valid.byteSize + 1])
        assert(!wrongSize.hasSameContent(as: valid))
        let sizeMismatch = CatalogLibrarySnapshot(catalog: MediaCatalog(schemaVersion: 1, version: "bad-size", items: [wrongSize]))
            .reconcilingSavedItems([valid])
        assert(sizeMismatch.catalog.items == [valid] && sizeMismatch.pendingUpdates == [wrongSize])
        let sizePending = sizeMismatch.reconcilingSavedItems([valid])
        assert(sizePending.catalog.items == [valid] && sizePending.pendingUpdates == [wrongSize])
        let malformedUpdate = try item(["sha256": updated.sha256, "version": "2", "byteSize": updated.byteSize + 1])
        let pendingSizeMismatch = CatalogLibrarySnapshot(catalog: oldCatalog, pendingUpdates: [malformedUpdate])
            .reconcilingSavedItems([valid, updated])
        assert(pendingSizeMismatch.catalog.items == [valid] && pendingSizeMismatch.pendingUpdates == [malformedUpdate])
        let seedURL = URL(fileURLWithPath: "Cue/Resources/InitialMediaCatalog.json")
        let seed = try CatalogLibrarySnapshot.decode(Data(contentsOf: seedURL), allowLocalhost: false)
        assert(seed.catalog.items.count == 22)
        assert(seed.catalog.items.filter { $0.kind == .video }.count == 10)
        assert(seed.catalog.items.filter { $0.kind == .audio }.count == 12)
        assert(seed.catalog.version == "8270766f3820d290a9fe4ca209de5b89510a6c9f60d43fbc4b2cb1f3f7af7734")
        print("PASS: catalog validation, late completion/relaunch/current-version retention, stable identity, and exact approved 22-item launch metadata.")
    }
}
