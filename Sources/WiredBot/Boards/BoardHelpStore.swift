// WiredBot — BoardHelpStore.swift
// What the board help must not forget when the bot restarts: a small file, private and bounded.

import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A question waiting for its answer.
struct BoardHelpItem: Codable, Equatable {
    /// `t:<thread>` for the first post of a thread, `p:<post>` for a reply that calls the bot.
    let id: String
    let thread: String
    var board: String
    var subject: String
    /// Who wrote what is answered.
    let nick: String
    /// Who started the thread, when known.
    var threadNick: String?
    let isMention: Bool
    let postDate: Date
    var threadDate: Date?
    /// Under what names this person's answers are counted.
    var persons: [String]
    var due: Date
    /// Calls made to the model for it.
    var attempts = 0
    /// Failed readings of the thread.
    var reads = 0
    /// Kept from the moment it is about to be sent, until the server has said it has it.
    var answer: String?
    var sent = false
    var resends = 0
    /// The bot's posts in the thread when the answer was sent.
    var ownPostsBefore = 0
}

struct BoardHelpState: Codable, Equatable {
    struct Use: Codable, Equatable {
        let date: Date
        let persons: [String]
    }

    var server = ""
    var paused = false
    /// Since when the bot looks after each board: what was posted before is not its business.
    var since: [String: Date] = [:]
    /// Questions dealt with, answered or not, oldest first.
    var handled: [String] = []
    var pending: [BoardHelpItem] = []
    /// Answers and model calls of the last 24 hours.
    var answers: [Use] = []
    var calls: [Use] = []
    var alerts: [Use] = []

    static let maxHandled = 1_000
    static let maxPending = 20
    static let day: TimeInterval = 86_400

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        since = try c.decodeIfPresent([String: Date].self, forKey: .since) ?? [:]
        handled = Array((try c.decodeIfPresent([String].self, forKey: .handled) ?? []).suffix(Self.maxHandled))
        pending = Array((try c.decodeIfPresent([BoardHelpItem].self, forKey: .pending) ?? []).prefix(Self.maxPending))
        answers = try c.decodeIfPresent([Use].self, forKey: .answers) ?? []
        calls = try c.decodeIfPresent([Use].self, forKey: .calls) ?? []
        alerts = try c.decodeIfPresent([Use].self, forKey: .alerts) ?? []
    }

    mutating func markHandled(_ id: String) {
        guard !handled.contains(id) else { return }
        handled.append(id)
        if handled.count > Self.maxHandled { handled.removeFirst(handled.count - Self.maxHandled) }
    }

    /// Forgets the uses older than a day. A use dated in the future (the clock was set back) is
    /// kept as of now: it must neither last forever nor free a place at once.
    mutating func expire(now: Date) {
        func current(_ uses: [Use]) -> [Use] {
            uses.filter { now.timeIntervalSince($0.date) < Self.day }
                .map { $0.date > now ? Use(date: now, persons: $0.persons) : $0 }
        }
        answers = current(answers)
        calls = current(calls)
        alerts = current(alerts)
    }

    static func count(_ uses: [Use], within seconds: TimeInterval, now: Date) -> Int {
        uses.filter { now.timeIntervalSince($0.date) < seconds }.count
    }

    /// The uses of a person: of whichever of their names has the most.
    static func count(_ uses: [Use], of persons: [String]) -> Int {
        persons.map { person in uses.filter { $0.persons.contains(person) }.count }.max() ?? 0
    }
}

final class BoardHelpStore {
    private let url: URL?

    init(url: URL?) { self.url = url }

    /// Nil when there is a file that cannot be read: the caller must not take that for "nothing done yet".
    func load() -> BoardHelpState? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return BoardHelpState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url), data.count < 4_000_000 else { return nil }
        return try? decoder.decode(BoardHelpState.self, from: data)
    }

    /// Written at once: an answer must be on record before it leaves. False when it could not be.
    @discardableResult
    func save(_ state: BoardHelpState) -> Bool {
        guard let url else { return true }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        // Private from the start: written under another name, for its owner only, then moved.
        let pending = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".tmp")
        guard let data = try? encoder.encode(state) else { return false }
        try? FileManager.default.removeItem(at: pending)
        guard FileManager.default.createFile(atPath: pending.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(pending.path, url.path) == 0 else {
            BotLogger.error("Could not write \(url.path): the answers on the boards wait until it can be written")
            return false
        }
        return true
    }
}
