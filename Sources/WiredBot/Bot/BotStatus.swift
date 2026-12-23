// WiredBot — BotStatus.swift
// What a running bot says about itself, in a small file beside its configuration.

import Foundation

/// The state a running bot publishes, so that the application (or an administrator) can tell
/// whether it is connected, whoever started it.
public struct BotStatus: Codable, Equatable {
    public enum State: String, Codable {
        case connecting, connected, disconnected, refused
    }

    public var pid: Int32
    public var state: State
    /// `host:port` of the server.
    public var server: String
    public var nick: String
    /// When the bot entered this state.
    public var since: Date

    // What follows is filled while the bot runs; a file written by an older bot has none of it.

    /// The name the server gives itself.
    public var serverName: String?
    /// When the bot process started.
    public var started: Date?
    public var provider: String?
    public var model: String?
    /// The public chats of the server, with who is in those the bot has joined.
    public var chats: [Chat]?
    public var counters: Counters?
    /// The boards the bot's account can read.
    public var boards: [BoardAccess]?
    public var boardHelp: BoardHelp?

    /// How the answers on the boards are doing.
    public struct BoardHelp: Codable, Equatable {
        public var enabled: Bool
        public var paused: Bool
        public var waiting: Int
        public var answersToday: Int
        public var callsToday: Int
        /// What keeps the bot from answering, in words.
        public var problems: [String]

        public init(enabled: Bool, paused: Bool, waiting: Int, answersToday: Int, callsToday: Int, problems: [String]) {
            self.enabled = enabled
            self.paused = paused
            self.waiting = waiting
            self.answersToday = answersToday
            self.callsToday = callsToday
            self.problems = problems
        }
    }

    public struct Chat: Codable, Equatable, Identifiable {
        public var id: UInt32
        public var name: String
        public var joined: Bool
        public var topic: String?
        public var users: [User]

        public init(id: UInt32, name: String, joined: Bool, topic: String? = nil, users: [User] = []) {
            self.id = id
            self.name = name
            self.joined = joined
            self.topic = topic
            self.users = users
        }
    }

    public struct User: Codable, Equatable, Identifiable {
        public var id: UInt32
        public var nick: String

        public init(id: UInt32, nick: String) {
            self.id = id
            self.nick = nick
        }
    }

    public struct Counters: Codable, Equatable {
        public var messagesSeen = 0
        public var repliesSent = 0
        public var triggersFired = 0
        public var llmCalls = 0
        public var llmErrors = 0
        /// How long the model took to answer, last time.
        public var lastLLMSeconds: Double?
        public var lastError: String?
        public var lastErrorDate: Date?

        public init() {}
    }

    public init(pid: Int32, state: State, server: String, nick: String, since: Date) {
        self.pid = pid
        self.state = state
        self.server = server
        self.nick = nick
        self.since = since
    }

    /// The status file that goes with a configuration file.
    public static func fileURL(forConfigAt configURL: URL) -> URL {
        URL(fileURLWithPath: configURL.deletingPathExtension().path + ".status.json")
    }

    /// The status in `url`, or nil when there is none or when the bot that wrote it is gone.
    public static func read(from url: URL) -> BotStatus? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let status = try? decoder.decode(BotStatus.self, from: data) else { return nil }
        // Signal 0 only asks whether the process exists; EPERM means it does, under another user.
        guard status.pid > 0, kill(status.pid, 0) == 0 || errno == EPERM else { return nil }
        return status
    }

    public func write(to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
        // It names who is in the chats: for the owner only.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
