import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

final class ClaudeAccountStoreTests: XCTestCase {
    var dir: URL!
    var store: ClaudeAccountStore!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("fleet-\(UUID())")
        store = ClaudeAccountStore(directoryURL: dir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        store = nil
        dir = nil
        super.tearDown()
    }

    func testAddPersistsRegistryTokenAndActivePointer() throws {
        try store.add(name: "mgobahamas", token: "sk-ant-oat01-AAA")
        XCTAssertEqual(store.accounts().map(\.name), ["mgobahamas"])
        XCTAssertEqual(store.activeAccountName(), "mgobahamas")
        XCTAssertEqual(store.token(for: "mgobahamas"), "sk-ant-oat01-AAA")
        let perms = try FileManager.default.attributesOfItem(
            atPath: dir.appendingPathComponent("mgobahamas.token").path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
    }

    func testAddRejectsDuplicateAndBadNames() throws {
        try store.add(name: "a1", token: "t")
        XCTAssertThrowsError(try store.add(name: "a1", token: "t2"))
        XCTAssertThrowsError(try store.add(name: "Bad Name!", token: "t"))
    }

    func testRemoveDeletesTokenAndReassignsActive() throws {
        try store.add(name: "a", token: "t1"); try store.add(name: "b", token: "t2")
        try store.remove(name: "a")
        XCTAssertNil(store.token(for: "a"))
        XCTAssertEqual(store.activeAccountName(), "b")
    }

    func testDryScopingAndExpiry() throws {
        try store.add(name: "a", token: "t")
        let until = Date().addingTimeInterval(3600)
        store.markDry(name: "a", scope: .session, until: until)
        let acct = store.accounts()[0]
        XCTAssertTrue(acct.isDry(for: .session, now: Date()))
        XCTAssertFalse(acct.isDry(for: .week, now: Date()))
        XCTAssertFalse(acct.isDry(for: .session, now: until.addingTimeInterval(1)))
    }

    func testRoundTripSurvivesReload() throws {
        try store.add(name: "a", token: "t")
        store.markDry(name: "a", scope: .model("opus"), until: Date().addingTimeInterval(60))
        let store2 = ClaudeAccountStore(directoryURL: dir)
        XCTAssertEqual(store2.accounts(), store.accounts())
    }
}
