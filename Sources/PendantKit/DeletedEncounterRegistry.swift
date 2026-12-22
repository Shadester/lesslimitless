import Foundation

/// Remembers which pendant encounters the user deleted, so a later sync cannot rebuild
/// them from pages the pendant sends again. A plain JSON list of encounter keys.
public struct DeletedEncounterRegistry: Sendable {
    private let fileURL: URL
    public private(set) var keys: Set<String>

    public init(fileURL: URL) {
        self.fileURL = fileURL
        keys = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: fileURL))).map(Set.init) ?? []
    }

    /// Picks up keys another Mac added to the shared file.
    public mutating func reload() {
        keys.formUnion((try? JSONDecoder().decode([String].self, from: Data(contentsOf: fileURL))) ?? [])
    }

    public mutating func insert(_ newKeys: [String]) throws {
        reload()
        let updated = keys.union(newKeys)
        guard updated != keys else { return }
        try JSONEncoder().encode(updated.sorted()).write(to: fileURL, options: .atomic)
        keys = updated
    }
}
