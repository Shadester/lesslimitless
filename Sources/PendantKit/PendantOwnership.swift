import Foundation

/// Where the library lives. The app, the CLI and the pendant vault all resolve it here, so a
/// library moved into iCloud Drive is found by every one of them.
public enum LibraryLocation {
    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LessLimitless", isDirectory: true)
    }

    /// A one-line file in the default folder. Per Mac on purpose: each Mac says where the shared folder is.
    private static var pointerURL: URL { defaultRoot.appendingPathComponent("library-path.txt", isDirectory: false) }

    /// `LESSLIMITLESS_LIBRARY` first (screenshots, tests), then the chosen folder, then the default.
    public static var rootURL: URL {
        if let path = ProcessInfo.processInfo.environment["LESSLIMITLESS_LIBRARY"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        if let text = try? String(contentsOf: pointerURL, encoding: .utf8) {
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        }
        return defaultRoot
    }

    /// Decoded pendant audio is a cache that any Mac rebuilds from the vault, so it stays out of a
    /// library folder that a sync service copies. A library chosen with `LESSLIMITLESS_LIBRARY`
    /// (demos, tests) keeps everything inside itself.
    public static func pendantAudioURL(libraryRoot: URL) -> URL {
        if ProcessInfo.processInfo.environment["LESSLIMITLESS_LIBRARY"] != nil {
            return libraryRoot.appendingPathComponent("PendantAudio", isDirectory: true)
        }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LessLimitless/PendantAudio", isDirectory: true)
    }

    /// Takes effect the next time the app starts. `nil` goes back to the default folder.
    public static func choose(_ folder: URL?) throws {
        try FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        if let folder {
            try Data(folder.standardizedFileURL.path.utf8).write(to: pointerURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: pointerURL)
        }
    }
}

/// Which Mac syncs the pendant, and the pendant's own ID. Stored as `pendant.json` in the library
/// so every Mac sharing it agrees. The pendant keeps one Bluetooth pairing, so one Mac at a time
/// is the owner; the others read the library.
public struct PendantOwnership: Codable, Equatable, Sendable {
    /// Replaces CoreBluetooth's peripheral UUID, which differs on every Mac, in the identity of
    /// every stored page. Without it a second Mac would import the same pages as new recordings.
    public var pendantID: String
    public var ownerMachineID: String
    public var ownerName: String
    public var ownerSeenAt: Date

    private static func fileURL(_ root: URL) -> URL { root.appendingPathComponent("pendant.json", isDirectory: false) }

    public static func load(root: URL) -> PendantOwnership? {
        guard let data = try? Data(contentsOf: fileURL(root)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(PendantOwnership.self, from: data)
    }

    /// Makes this Mac the owner. The pendant ID is kept if there is one. Otherwise it is the
    /// ID of the vault this Mac already has (so existing pages and recordings stay valid), or,
    /// for a new vault, `peripheralID`.
    @discardableResult
    public static func claim(root: URL, machineID: String, name: String, peripheralID: String, now: Date = Date()) throws -> PendantOwnership {
        let id = load(root: root)?.pendantID ?? existingVaultDeviceID(root: root, preferring: peripheralID) ?? peripheralID
        let value = PendantOwnership(pendantID: id, ownerMachineID: machineID, ownerName: name, ownerSeenAt: now)
        try value.save(root: root)
        return value
    }

    /// True when `pendant.json` names another Mac as the owner. No file, or this Mac as owner, is false.
    public static func ownedElsewhere(libraryRoot: URL) -> Bool {
        guard let value = load(root: libraryRoot) else { return false }
        return value.ownerMachineID != ThisMac.machineID
    }

    public func save(root: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(self).write(to: Self.fileURL(root), options: .atomic)
    }

    /// The device folder a vault already holds pages under, if any (`RawPageVault/raw-pages/<deviceID>/…`).
    static func existingVaultDeviceID(root: URL, preferring peripheralID: String) -> String? {
        let pages = root.appendingPathComponent("RawPageVault/raw-pages", isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(at: pages, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        let directories = found.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        if directories.contains(where: { $0.lastPathComponent == peripheralID }) { return peripheralID }
        return directories.max {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }?.lastPathComponent
    }
}

public enum ThisMac {
    /// Made once per Mac and kept in this Mac's preferences, never in the shared library.
    public static var machineID: String {
        let key = "LessLimitless.machineID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    public static var name: String { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }
}
