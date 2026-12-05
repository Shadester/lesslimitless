import Foundation

/// When each stored page was recorded, kept beside the vault so that finding which encounter a page
/// belongs to does not mean reading and decoding every raw page again. Pages never change once stored,
/// so an entry is valid for as long as the page's hash is the same.
enum PendantPageIndex {
    private struct Entry: Codable {
        let hash: String
        let timestamp: UInt64?
    }

    private struct Document: Codable {
        var version = 1
        var entries: [String: Entry]
    }

    /// Timestamps for the given records. Pages missing from the index are read and parsed once (in
    /// parallel) and then remembered; entries for pages no longer in the ledger are dropped.
    static func timestamps(for records: [PendantPageRecord], ledger: PendantPageLedger, parser: FlashPageParser) -> [PendantPageIdentity: UInt64] {
        let fileURL = ledger.rootDirectory.appendingPathComponent("page-index.json")
        var document = (try? JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))) ?? Document(entries: [:])
        var keys: [PendantPageIdentity: String] = [:]
        for record in records { keys[record.identity] = record.identity.stableKey }

        let missing = records.filter { document.entries[keys[$0.identity]!]?.hash != $0.rawPageHash }
        var changed = !missing.isEmpty
        if !missing.isEmpty {
            var parsed = [Entry?](repeating: nil, count: missing.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: missing.count) { index in
                let record = missing[index]
                let timestamp = (try? ledger.rawPageURL(for: record.identity))
                    .flatMap { try? Data(contentsOf: $0) }
                    .flatMap { try? parser.decode($0) }
                    .flatMap(\.timestamp)
                lock.lock(); parsed[index] = Entry(hash: record.rawPageHash, timestamp: timestamp); lock.unlock()
            }
            for (record, entry) in zip(missing, parsed) { document.entries[keys[record.identity]!] = entry }
        }
        let live = Set(keys.values)
        if document.entries.keys.contains(where: { !live.contains($0) }) {
            document.entries = document.entries.filter { live.contains($0.key) }
            changed = true
        }
        if changed, let data = try? JSONEncoder().encode(document) { try? data.write(to: fileURL, options: .atomic) }

        var result: [PendantPageIdentity: UInt64] = [:]
        for record in records {
            if let timestamp = document.entries[keys[record.identity]!]?.timestamp { result[record.identity] = timestamp }
        }
        return result
    }
}
