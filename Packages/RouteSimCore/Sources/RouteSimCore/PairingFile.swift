import Foundation

/// Brings pairing files from different tools (StikDebug, SideStore, jitterbugpair,
/// iTunes/lockdown records) into the exact shape the idevice library parses:
/// certificates and keys as <data>, IDs as <string>, XML property list.
public enum PairingFileNormalizer {
    public struct Problem: Error, CustomStringConvertible {
        public let description: String
    }

    static let dataKeys = ["DeviceCertificate", "HostPrivateKey", "HostCertificate",
                           "RootPrivateKey", "RootCertificate", "EscrowBag"]
    static let stringKeys = ["SystemBUID", "HostID", "WiFiMACAddress", "UDID"]
    public static let requiredKeys = ["DeviceCertificate", "HostPrivateKey", "HostCertificate",
                                      "RootPrivateKey", "RootCertificate", "SystemBUID", "HostID"]

    public enum Kind: Equatable {
        /// Classic lockdown pairing record (iloader, jitterbugpair, SideStore).
        case lockdown
        /// RemotePairing file from StikDebug's on-device pairing.
        case remote
    }

    static let remoteKeys = ["public_key", "private_key", "identifier"]

    public static func kind(of input: Data) -> Kind? {
        guard let parsed = try? PropertyListSerialization.propertyList(from: input, options: [], format: nil) else {
            return nil
        }
        if findRemote(parsed) != nil { return .remote }
        if findRecord(parsed) != nil { return .lockdown }
        return nil
    }

    public static func normalize(_ input: Data) throws -> Data {
        let parsed: Any
        do {
            parsed = try PropertyListSerialization.propertyList(from: input, options: [], format: nil)
        } catch {
            throw Problem(description: "Das ist keine Pairing-Datei (keine Property List).")
        }
        if let remote = findRemote(parsed) {
            return try normalizeRemote(remote)
        }
        guard var dict = findRecord(parsed) else {
            throw Problem(description: "Das ist keine Pairing-Datei (weder HostID noch identifier gefunden).")
        }

        for key in dataKeys {
            guard let value = dict[key] else { continue }
            if value is Data { continue }
            if let s = value as? String, let d = s.data(using: .utf8), !d.isEmpty {
                dict[key] = d
            } else {
                dict.removeValue(forKey: key)
            }
        }
        for key in stringKeys {
            guard let value = dict[key] else { continue }
            if value is String { continue }
            if let d = value as? Data, let s = String(data: d, encoding: .utf8) {
                dict[key] = s.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                dict.removeValue(forKey: key)
            }
        }

        let missing = requiredKeys.filter { dict[$0] == nil }
        if !missing.isEmpty {
            throw Problem(description: "Pairing-Datei unvollständig, es fehlt: \(missing.joined(separator: ", ")). "
                + "Erstelle sie neu (StikDebug: Pairing-Datei exportieren bzw. jitterbugpair am PC) und importiere die .plist / .mobiledevicepairing-Datei.")
        }

        // Keep only what idevice knows; unknown keys are harmless, but values of
        // unexpected types inside them are not worth the risk.
        let known = Set(dataKeys + stringKeys)
        let cleaned = dict.filter { known.contains($0.key) }
        return try PropertyListSerialization.data(fromPropertyList: cleaned, format: .xml, options: 0)
    }

    /// StikDebug: public_key and private_key are raw 32-byte Ed25519 keys.
    static func normalizeRemote(_ input: [String: Any]) throws -> Data {
        var dict = input
        for (key, size) in [("public_key", 32), ("private_key", 32), ("alt_irk", 16)] {
            guard let s = dict[key] as? String else { continue }
            // Some tools write keys as hex or base64 text; hex is also valid base64,
            // so pick whichever decoding has the key's real length.
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            let options = [Data(hex: t), Data(base64Encoded: t)].compactMap { $0 }
            if let d = options.first(where: { $0.count == size }) ?? options.first { dict[key] = d }
        }
        if let id = dict["identifier"] as? Data, let s = String(data: id, encoding: .utf8) {
            dict["identifier"] = s
        }
        var missing: [String] = []
        for key in ["public_key", "private_key"] where (dict[key] as? Data)?.count != 32 { missing.append(key) }
        if (dict["identifier"] as? String)?.isEmpty ?? true { missing.append("identifier") }
        if !missing.isEmpty {
            throw Problem(description: "StikDebug-Pairing-Datei ungültig: \(missing.joined(separator: ", ")). "
                + "Erstelle sie in StikDebug neu (Einstellungen → Pair a Device).")
        }
        let cleaned = dict.filter { ["public_key", "private_key", "identifier", "alt_irk"].contains($0.key) }
            .filter { $0.key != "alt_irk" || $0.value is Data }
        return try PropertyListSerialization.data(fromPropertyList: cleaned, format: .xml, options: 0)
    }

    static func findRemote(_ value: Any) -> [String: Any]? {
        guard let dict = value as? [String: Any] else { return nil }
        func isRemote(_ d: [String: Any]) -> Bool { d["public_key"] != nil && d["private_key"] != nil }
        if isRemote(dict) { return dict }
        for inner in dict.values {
            if let d = inner as? [String: Any], isRemote(d) { return d }
        }
        return nil
    }

    /// The record itself, or a record nested one level deep (some exporters wrap it).
    static func findRecord(_ value: Any) -> [String: Any]? {
        guard let dict = value as? [String: Any] else { return nil }
        if dict["HostID"] != nil { return dict }
        for inner in dict.values {
            if let d = inner as? [String: Any], d["HostID"] != nil { return d }
            if let data = inner as? Data,
               let p = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
               let d = p as? [String: Any], d["HostID"] != nil { return d }
        }
        return nil
    }
}

extension Data {
    /// Parses an even-length hex string ("0a1b..."), or returns nil.
    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0, !chars.isEmpty else { return nil }
        var out = Data(capacity: chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        var i = 0
        while i < chars.count {
            guard let h = nibble(chars[i]), let l = nibble(chars[i + 1]) else { return nil }
            out.append(h << 4 | l)
            i += 2
        }
        self = out
    }
}
