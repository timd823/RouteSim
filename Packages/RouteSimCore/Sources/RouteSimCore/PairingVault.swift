import Foundation

/// The pairing file in use plus one backup, so that pairing again can be undone.
public struct PairingVault {
    public let current: URL
    public let backup: URL

    /// Host name RouteSim pairs under. idevice derives the file's identifier from it, so a
    /// file made by "Mit diesem iPhone koppeln" can be told from one exported by another app.
    public static let hostName = "RouteSim"
    /// UUIDv3(DNS, "RouteSim")
    static let ownIdentifier = "73a32803-47f7-378b-9cac-486565a0e5b7"

    public init(directory: URL) {
        current = directory.appendingPathComponent("pairingFile.plist")
        backup = directory.appendingPathComponent("pairingFile.backup.plist")
    }

    public var hasBackup: Bool { FileManager.default.fileExists(atPath: backup.path) }

    /// True for files created by RouteSim's own pairing.
    public static func isOwn(_ data: Data) -> Bool {
        guard let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let id = PairingFileNormalizer.findRemote(parsed)?["identifier"] as? String else { return false }
        return id.lowercased() == ownIdentifier
    }

    /// Makes `data` the current file and keeps the previous one as backup.
    ///
    /// A backed-up imported file is not overwritten by one of RouteSim's own: iOS drops the
    /// old pairing when RouteSim pairs again, so that copy would be worthless.
    public func replace(with data: Data, options: Data.WritingOptions = [.atomic]) throws {
        if let old = try? Data(contentsOf: current), old != data, !(hasBackup && Self.isOwn(old)) {
            try old.write(to: backup, options: options)
        }
        try data.write(to: current, options: options)
    }

    /// Exchanges current file and backup. Does nothing without a backup.
    public func swap(options: Data.WritingOptions = [.atomic]) throws {
        guard hasBackup else { return }
        let restored = try Data(contentsOf: backup)
        let old = try? Data(contentsOf: current)
        try restored.write(to: current, options: options)
        if let old {
            try old.write(to: backup, options: options)
        } else {
            try FileManager.default.removeItem(at: backup)
        }
    }
}
