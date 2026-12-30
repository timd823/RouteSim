import XCTest
@testable import RouteSimCore

final class PairingFileTests: XCTestCase {
    func record(certsAsStrings: Bool) -> [String: Any] {
        let pem = "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n"
        func v(_ s: String) -> Any { certsAsStrings ? s : Data(s.utf8) }
        return ["DeviceCertificate": v(pem), "HostCertificate": v(pem), "HostPrivateKey": v(pem),
                "RootCertificate": v(pem), "RootPrivateKey": v(pem), "SystemBUID": "BUID",
                "HostID": "HOST", "WiFiMACAddress": "aa:bb", "UDID": "00008", "Extra": 5]
    }

    func parse(_ d: Data) throws -> [String: Any] {
        try PropertyListSerialization.propertyList(from: d, options: [], format: nil) as! [String: Any]
    }

    func testStringsBecomeData() throws {
        let input = try PropertyListSerialization.data(fromPropertyList: record(certsAsStrings: true), format: .xml, options: 0)
        let out = try parse(PairingFileNormalizer.normalize(input))
        XCTAssertTrue(out["HostCertificate"] is Data)
        XCTAssertTrue(out["RootPrivateKey"] is Data)
        XCTAssertEqual(out["HostID"] as? String, "HOST")
        XCTAssertNil(out["Extra"])
    }

    func testBinaryAndNested() throws {
        let input = try PropertyListSerialization.data(fromPropertyList: ["pairingFile": record(certsAsStrings: false)], format: .binary, options: 0)
        let out = try parse(PairingFileNormalizer.normalize(input))
        XCTAssertEqual(out["SystemBUID"] as? String, "BUID")
    }

    func testMissingFieldsNamed() throws {
        var r = record(certsAsStrings: false)
        r.removeValue(forKey: "RootPrivateKey"); r.removeValue(forKey: "SystemBUID")
        let input = try PropertyListSerialization.data(fromPropertyList: r, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingFileNormalizer.normalize(input)) { e in
            let s = String(describing: e)
            XCTAssertTrue(s.contains("RootPrivateKey") && s.contains("SystemBUID"), s)
        }
    }

    func testGarbage() {
        XCTAssertThrowsError(try PairingFileNormalizer.normalize(Data("hello".utf8)))
    }

    func remote() -> [String: Any] {
        ["public_key": Data(repeating: 1, count: 32), "private_key": Data(repeating: 2, count: 32),
         "identifier": "8F1C-ID", "alt_irk": Data(repeating: 3, count: 16)]
    }

    func testRemotePassesThrough() throws {
        let input = try PropertyListSerialization.data(fromPropertyList: remote(), format: .binary, options: 0)
        XCTAssertEqual(PairingFileNormalizer.kind(of: input), .remote)
        let out = try parse(PairingFileNormalizer.normalize(input))
        XCTAssertEqual((out["public_key"] as? Data)?.count, 32)
        XCTAssertEqual(out["identifier"] as? String, "8F1C-ID")
        XCTAssertNil(out["HostID"])
    }

    func testRemoteKeysAsText() throws {
        var r = remote()
        r["public_key"] = Data(repeating: 1, count: 32).base64EncodedString()
        r["private_key"] = String(repeating: "02", count: 32)
        let input = try PropertyListSerialization.data(fromPropertyList: r, format: .xml, options: 0)
        let out = try parse(PairingFileNormalizer.normalize(input))
        XCTAssertEqual(out["public_key"] as? Data, Data(repeating: 1, count: 32))
        XCTAssertEqual(out["private_key"] as? Data, Data(repeating: 2, count: 32))
    }

    func testRemoteBrokenKeyNamed() throws {
        var r = remote()
        r["private_key"] = Data(repeating: 2, count: 5)
        let input = try PropertyListSerialization.data(fromPropertyList: r, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingFileNormalizer.normalize(input)) { e in
            XCTAssertTrue(String(describing: e).contains("private_key"))
        }
    }

    func testLockdownKind() throws {
        let input = try PropertyListSerialization.data(fromPropertyList: record(certsAsStrings: false), format: .xml, options: 0)
        XCTAssertEqual(PairingFileNormalizer.kind(of: input), .lockdown)
        XCTAssertNil(PairingFileNormalizer.kind(of: Data("x".utf8)))
    }
}
