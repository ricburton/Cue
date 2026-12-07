/// Display sorting and thumbnail updates must not reorder stored Photos references.
nonisolated enum VideoLibraryPersistence {
    static func identifiers(existing: [String], imported: [String], unresolved: Set<String>) -> [String] {
        let desired = Set(imported).union(unresolved)
        let retained = existing.filter { desired.contains($0) }
        let added = desired.subtracting(existing).sorted()
        return retained + added
    }
}
