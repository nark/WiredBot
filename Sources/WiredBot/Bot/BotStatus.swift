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
    }
}
