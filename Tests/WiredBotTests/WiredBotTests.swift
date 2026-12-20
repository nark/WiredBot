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

final class ConversationIsolationTests: XCTestCase {
    private func remembered(_ bot: BotController, _ key: String) -> Int {
        // The system prompt and the new turn are always there; the rest is what was remembered.
        bot.contextManager.context(for: key).buildMessages(systemPrompt: "s", userInput: "u").count - 2
    }

    func testConversationEndsWhenTheUserLeaves() {
        let bot = BotController(config: BotConfig())
        bot.setNick("Léa", forUser: 7, in: 1)
        bot.setNick("Léa", forUser: 7, in: 2)
        bot.contextManager.context(for: "channel-1-7").add(role: "user", content: "a")
        bot.contextManager.context(for: "channel-2-7").add(role: "user", content: "b")
        bot.contextManager.context(for: "private-7").add(role: "user", content: "c")
        bot.contextManager.context(for: "channel-1-8").add(role: "user", content: "d")

        // Leaving one channel ends that conversation only: the user is still around.
        bot.removeUser(7, from: 2)
        XCTAssertEqual(remembered(bot, "channel-2-7"), 0)
        XCTAssertEqual(remembered(bot, "channel-1-7"), 1)
        XCTAssertEqual(remembered(bot, "private-7"), 1)

        // Gone from everywhere: nothing is left for whoever gets number 7 next.
        bot.removeUser(7, from: 1)
        XCTAssertEqual(remembered(bot, "channel-1-7"), 0)
        XCTAssertEqual(remembered(bot, "private-7"), 0)
        XCTAssertEqual(remembered(bot, "channel-1-8"), 1)
    }
}
