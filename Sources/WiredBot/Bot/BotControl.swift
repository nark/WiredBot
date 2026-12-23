// WiredBot — BotControl.swift
// Orders given to a running bot by its operator, and what the bot shows in return.
//
// Everything goes through small files beside the configuration, readable and writable by the
// owner only: no port is opened, and it works the same on macOS and Linux.
//   <config>.control/         one JSON file per order, taken and deleted by the bot
//   <config>.activity.jsonl   what the bot lately saw and did, one JSON object per line

import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// An order for a running bot.
public struct BotCommand: Codable, Equatable {
    public enum Action: String, Codable {
        /// Say `text` in `chat`, as the bot.
        case say
        /// Send `text` as an action ("/me") in `chat`.
        case me
        /// Send `text` to `user` as a private message.
        case privateMessage = "private"
        case join, leave
        /// Drop the connection and connect again.
        case reconnect
        /// Stop answering on the boards, or start again.
        case pauseBoards, resumeBoards
    }

    public var action: Action
    public var chat: UInt32?
    public var user: UInt32?
    public var text: String?

    public init(_ action: Action, chat: UInt32? = nil, user: UInt32? = nil, text: String? = nil) {
        self.action = action
        self.chat = chat
        self.user = user
        self.text = text
    }
}

public enum BotControl {
    /// Orders older than this are thrown away unread: an order is meant for now.
    static let maximumAge: TimeInterval = 30

    public static func directory(forConfigAt configURL: URL) -> URL {
        URL(fileURLWithPath: configURL.deletingPathExtension().path + ".control", isDirectory: true)
    }

    /// Leaves an order for the bot that runs on the configuration at `configURL`.
    public static func send(_ command: BotCommand, forConfigAt configURL: URL) throws {
        let directory = directory(forConfigAt: configURL)
        try prepare(directory)
        let name = String(format: "%020.0f-%@", Date().timeIntervalSince1970 * 1_000_000, UUID().uuidString)
        let data = try JSONEncoder().encode(command)
        // Written under another name first: the bot never reads half an order.
        let pending = directory.appendingPathComponent("." + name + ".tmp")
        let final = directory.appendingPathComponent(name + ".json")
        guard FileManager.default.createFile(atPath: pending.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.moveItem(at: pending, to: final)
    }

    /// Creates the directory for its owner only, and takes that right back from anybody else.
    static func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    /// Takes the waiting orders, oldest first, and deletes their files. An order left by another
    /// user, too old, or unreadable is deleted without being carried out.
    public static func drain(_ directory: URL) -> [BotCommand] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var commands: [BotCommand] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            defer { try? FileManager.default.removeItem(at: url) }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let modified = attributes[.modificationDate] as? Date,
                  Date().timeIntervalSince(modified) < maximumAge,
                  let data = try? Data(contentsOf: url),
                  let command = try? JSONDecoder().decode(BotCommand.self, from: data) else { continue }
            commands.append(command)
        }
        return commands
    }

    /// Empties the directory: orders left while no bot ran are not carried out by the next one.
    public static func discardAll(in directory: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
    }
}

// MARK: - Activity

/// One thing the bot saw or did.
public struct BotActivity: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable {
        /// Somebody spoke, or acted ("/me"), in a chat.
        case say, action
        /// The bot spoke: by itself, or `byOperator`.
        case botSay, botAction
        case join, leave, topic
        /// A private message came in or went out. Its text is never recorded.
        case privateIn, privateOut
        case system, error
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var chat: UInt32?
    public var nick: String?
    public var text: String?
    public var byOperator: Bool?

    public init(_ kind: Kind, chat: UInt32? = nil, nick: String? = nil, text: String? = nil, byOperator: Bool? = nil) {
        self.id = UUID()
        self.date = Date()
        self.kind = kind
        self.chat = chat
        self.nick = nick
        self.text = text
        self.byOperator = byOperator
    }
}

/// The recent activity of a bot, in a file its operator's application reads.
public final class BotActivityLog {
    public static func fileURL(forConfigAt configURL: URL) -> URL {
        URL(fileURLWithPath: configURL.deletingPathExtension().path + ".activity.jsonl")
    }

    static let keptLines = 300
    static let trimAbove = 600

    private let url: URL
    private let lock = NSLock()
    private var lines = 0
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    public init(url: URL) {
        self.url = url
        reset()
    }

    /// Starts an empty file, for its owner only.
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
        _ = FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        lines = 0
    }

    public func remove() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
    }

    public func record(_ activity: BotActivity) {
        guard var data = try? encoder.encode(activity) else { return }
        data.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        lines += 1
        if lines > Self.trimAbove { trim() }
    }

    private func trim() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let kept = text.split(separator: "\n").suffix(Self.keptLines)
        let data = Data((kept.joined(separator: "\n") + "\n").utf8)
        if (try? data.write(to: url, options: .atomic)) != nil {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            lines = kept.count
        }
    }

    /// The activity in `url`, oldest first.
    public static func read(from url: URL) -> [BotActivity] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? decoder.decode(BotActivity.self, from: Data($0.utf8)) }
    }
}
