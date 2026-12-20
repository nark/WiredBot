import XCTest
@testable import WiredBotCore

final class ServerIdentityStoreTests: XCTestCase {
    private var fileURL: URL!

    override func setUp() {
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wiredbot-identity-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    func testFirstIdentityIsRecordedAndAnotherRefused() {
        let store = ServerIdentityStore(fileURL: fileURL)
        XCTAssertEqual(store.decide(fingerprint: "", host: "example.org", port: 4871), .withoutIdentity)
        XCTAssertEqual(store.decide(fingerprint: "aa11", host: "example.org", port: 4871), .recorded)
        XCTAssertEqual(store.decide(fingerprint: "aa11", host: "example.org", port: 4871), .known)
        XCTAssertEqual(store.decide(fingerprint: "bb22", host: "example.org", port: 4871), .refused)
        XCTAssertEqual(store.decide(fingerprint: "", host: "example.org", port: 4871), .refused)
        // Another port is another server.
        XCTAssertEqual(store.decide(fingerprint: "bb22", host: "example.org", port: 4872), .recorded)
        // What was recorded survives a restart.
        XCTAssertEqual(ServerIdentityStore(fileURL: fileURL).decide(fingerprint: "aa11", host: "example.org", port: 4871), .known)
    }

    func testPostQuantumIdentityIsExpectedOnceSeen() {
        let store = ServerIdentityStore(fileURL: fileURL)
        // A server that never showed one may keep coming without.
        XCTAssertEqual(store.decidePostQuantum(fingerprint: nil, host: "example.org", port: 4871), .withoutIdentity)
        XCTAssertEqual(store.decidePostQuantum(fingerprint: nil, host: "example.org", port: 4871), .withoutIdentity)
        XCTAssertEqual(store.decidePostQuantum(fingerprint: "pq11", host: "example.org", port: 4871), .recorded)
        XCTAssertEqual(store.decidePostQuantum(fingerprint: "pq11", host: "example.org", port: 4871), .known)
        // Once seen, neither its absence nor another one is accepted.
        XCTAssertEqual(store.decidePostQuantum(fingerprint: nil, host: "example.org", port: 4871), .refused)
        XCTAssertEqual(store.decidePostQuantum(fingerprint: "pq22", host: "example.org", port: 4871), .refused)

        // The classical identity of the same server is a separate entry.
        XCTAssertEqual(store.decide(fingerprint: "aa11", host: "example.org", port: 4871), .recorded)
        let reloaded = ServerIdentityStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.decidePostQuantum(fingerprint: "pq11", host: "example.org", port: 4871), .known)
        XCTAssertEqual(reloaded.decide(fingerprint: "aa11", host: "example.org", port: 4871), .known)
    }
}
