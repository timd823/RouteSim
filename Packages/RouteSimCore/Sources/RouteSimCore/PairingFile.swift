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

    public static func normalize(_ input: Data) throws -> Data {
        let parsed: Any
        do {
            parsed = try PropertyListSerialization.propertyList(from: input, options: [], format: nil)
        } catch {
            throw Problem(description: "Das ist keine Pairing-Datei (keine Property List).")
        }
        guard var dict = findRecord(parsed) else {
            throw Problem(description: "Das ist keine Pairing-Datei (HostID nicht gefunden).")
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
