import XCTest
@testable import RouteSimCore

final class PairingByCodeTests: XCTestCase {
    // MARK: Progress

    func testHappyPath() {
        var p = PairingProgress()
        XCTAssertFalse(p.isRunning)
        p.start()
        XCTAssertEqual(p.phase, .preparing)
        p.apply(.visible)
        XCTAssertEqual(p.phase, .waiting)
        p.apply(.connected)
        p.apply(.code("012345"))
        XCTAssertEqual(p.code, "012345")
        XCTAssertTrue(p.isRunning)
        p.apply(.paired(deviceName: "iPhone"))
        XCTAssertEqual(p.phase, .paired(deviceName: "iPhone"))
        XCTAssertFalse(p.isRunning)
        XCTAssertNil(p.code)
    }

    func testWrongCodeKeepsWaitingAndHidesOldCode() {
        var p = PairingProgress()
        p.start()
        p.apply(.connected)
        p.apply(.code("111111"))
        p.apply(.wrongCode)
        XCTAssertEqual(p.phase, .waiting)
        XCTAssertNil(p.code)
        XCTAssertNotNil(p.note)
        p.apply(.connected)
        p.apply(.code("222222"))
        XCTAssertEqual(p.code, "222222")
        p.apply(.attemptFailed("eof"))
        XCTAssertEqual(p.phase, .waiting)
        p.apply(.code("222222"))
        XCTAssertNil(p.note)
    }

    func testForeignDeviceDoesNotDisturbTheCode() {
        var p = PairingProgress()
        p.start()
        p.apply(.code("111111"))
        p.apply(.foreignDevice("192.168.1.7"))
        XCTAssertEqual(p.code, "111111")
        XCTAssertTrue(p.note?.contains("192.168.1.7") == true)
    }

    func testBonjourEventsNeverResetARunningAttempt() {
        var p = PairingProgress()
        p.start()
        p.apply(.networkDenied)
        XCTAssertNotNil(p.note)
        p.apply(.code("111111"))
        p.apply(.visible)
        p.apply(.networkDenied)
        XCTAssertEqual(p.phase, .code("111111"))
        XCTAssertNil(p.note)
    }

    func testLateEventsAfterCancelAreIgnored() {
        var p = PairingProgress()
        p.start()
        p.reset()
        p.apply(.code("111111"))
        p.apply(.paired(deviceName: "x"))
        XCTAssertEqual(p.phase, .idle)
    }

    func testGroupedCode() {
        XCTAssertEqual(PairingProgress.grouped("012345"), "012 345")
        XCTAssertEqual(PairingProgress.grouped("12"), "12")
    }

    func testTXTRecord() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["name": "RouteSim", "ver": "26"], format: .xml, options: 0)
        XCTAssertEqual(PairingProgress.txtRecord(fromPlist: plist), ["name": Data("RouteSim".utf8), "ver": Data("26".utf8)])
        XCTAssertNil(PairingProgress.txtRecord(fromPlist: Data("x".utf8)))
    }

    // MARK: Vault

    private func makeVault() throws -> PairingVault {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return PairingVault(directory: dir)
    }

    private func remoteFile(identifier: String, key: UInt8) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "public_key": Data(repeating: key, count: 32),
            "private_key": Data(repeating: key, count: 32),
            "identifier": identifier,
        ], format: .xml, options: 0)
    }

    func testFirstPairingHasNoBackup() throws {
        let v = try makeVault()
        try v.replace(with: Data("a".utf8))
        XCTAssertFalse(v.hasBackup)
        try v.swap()
        XCTAssertEqual(try Data(contentsOf: v.current), Data("a".utf8))
    }

    func testReplaceKeepsOldFileAndSwapGoesBackAndForth() throws {
        let v = try makeVault()
        let old = try remoteFile(identifier: "stik", key: 1)
        let new = try remoteFile(identifier: PairingVault.ownIdentifier, key: 2)
        try v.replace(with: old)
        try v.replace(with: new)
        XCTAssertEqual(try Data(contentsOf: v.current), new)
        XCTAssertEqual(try Data(contentsOf: v.backup), old)
        try v.swap()
        XCTAssertEqual(try Data(contentsOf: v.current), old)
        XCTAssertEqual(try Data(contentsOf: v.backup), new)
        try v.swap()
        XCTAssertEqual(try Data(contentsOf: v.current), new)
    }

    func testPairingTwiceKeepsTheImportedFile() throws {
        let v = try makeVault()
        let imported = try remoteFile(identifier: "stik", key: 1)
        try v.replace(with: imported)
        try v.replace(with: try remoteFile(identifier: PairingVault.ownIdentifier, key: 2))
        let second = try remoteFile(identifier: PairingVault.ownIdentifier, key: 3)
        try v.replace(with: second)
        XCTAssertEqual(try Data(contentsOf: v.current), second)
        XCTAssertEqual(try Data(contentsOf: v.backup), imported)
    }

    func testSwapRestoresAfterCurrentWasDeleted() throws {
        let v = try makeVault()
        try v.replace(with: Data("a".utf8))
        try v.replace(with: Data("b".utf8))
        try FileManager.default.removeItem(at: v.current)
        try v.swap()
        XCTAssertEqual(try Data(contentsOf: v.current), Data("a".utf8))
        XCTAssertFalse(v.hasBackup)
    }

    func testRecognizesOwnFiles() throws {
        XCTAssertTrue(PairingVault.isOwn(try remoteFile(identifier: PairingVault.ownIdentifier.uppercased(), key: 1)))
        XCTAssertFalse(PairingVault.isOwn(try remoteFile(identifier: "stik", key: 1)))
        XCTAssertFalse(PairingVault.isOwn(Data("x".utf8)))
    }
}
