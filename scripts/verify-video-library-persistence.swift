import Foundation

@main
struct VideoLibraryPersistenceChecks {
    static func main() {
        var checks = 0
        func expect(_ actual: [String], _ expected: [String], _ message: String) {
            checks += 1
            precondition(actual == expected, message)
        }
        let saved = ["f", "d", "a", "c", "i", "b", "h", "g", "j", "e"]
        // Every rotation and its reverse represents display/thumbnail load order.
        for offset in saved.indices {
            let rotated = Array(saved[offset...]) + Array(saved[..<offset])
            for displayed in [rotated, Array(rotated.reversed())] {
                expect(VideoLibraryPersistence.identifiers(existing: saved, imported: displayed, unresolved: []),
                       saved, "Unchanged references must preserve exact stored array order")
                expect(VideoLibraryPersistence.identifiers(existing: saved, imported: displayed + ["z", "k", "z"], unresolved: []),
                       saved + ["k", "z"], "Only genuinely new references append, once and deterministically")
            }
        }
        expect(VideoLibraryPersistence.identifiers(existing: saved, imported: ["a", "c"], unresolved: Set(saved).subtracting(["a", "c"])),
               saved, "Unavailable Photos references retain their original positions")
        expect(VideoLibraryPersistence.identifiers(existing: saved, imported: [], unresolved: Set(saved)),
               saved, "A wholly unavailable library must not be erased or reordered")
        expect(VideoLibraryPersistence.identifiers(existing: ["c", "a", "b"], imported: ["b", "c"], unresolved: []),
               ["c", "b"], "Explicit removal keeps the relative order of surviving references")
        expect(VideoLibraryPersistence.identifiers(existing: ["c", "a"], imported: ["b", "c"], unresolved: ["a", "d"]),
               ["c", "a", "b", "d"], "New and unresolved references coexist without reordering saved ones")
        expect(VideoLibraryPersistence.identifiers(existing: [], imported: ["b", "a", "b"], unresolved: []),
               ["a", "b"], "First save is deterministic and avoids new duplicates")
        expect(VideoLibraryPersistence.identifiers(existing: ["b", "a", "b"], imported: ["a", "b"], unresolved: []),
               ["b", "a", "b"], "An unchanged legacy array is preserved exactly")
        expect(VideoLibraryPersistence.identifiers(existing: [], imported: [], unresolved: []),
               [], "An empty library stays empty")
        let added = VideoLibraryPersistence.identifiers(existing: saved, imported: ["k"] + saved, unresolved: [])
        expect(VideoLibraryPersistence.identifiers(existing: added, imported: Array(added.reversed()), unresolved: []),
               added, "Subsequent thumbnail saves are idempotent after importing a new reference")
        print("PASS: \(checks) video persistence checks: exact order, unavailable references, deterministic append, removal, duplicates and idempotence")
    }
}
