// WiredBot — BoardHelpTransport.swift
// What the board help needs from the server, apart from how it is obtained.

import Foundation

public struct BoardAccess: Codable, Equatable {
    public var name: String
    public var readable: Bool
    public var writable: Bool

    public init(name: String, readable: Bool, writable: Bool) {
        self.name = name
        self.readable = readable
        self.writable = writable
    }
}

/// A thread as the list of a board, or the announcement of a new thread, gives it.
struct BoardThreadSummary: Equatable {
    let id: String
    let board: String
    let subject: String
    let nick: String
    /// Written with the bot's own account.
    let isOwn: Bool
    let date: Date
}

struct BoardPost: Equatable {
    let id: String
    let nick: String
    let isOwn: Bool
    let date: Date
    let text: String
}

/// A thread with its text and its replies, oldest first.
struct BoardThreadContent: Equatable {
    let id: String
    let text: String
    let posts: [BoardPost]
}

enum BoardRequestError: Error, Equatable {
    /// The server said no; the name of its error (`wired.error.permission_denied`…).
    case refused(String)
    /// No answer came: the request may have been carried out or not.
    case lost
}

/// Who is connected under a nick, as far as the bot was told. Never a proof: a nick is free to take.
struct PresentPerson: Equatable {
    let userID: UInt32
    let account: String?
    let isBot: Bool
}

/// Everything is called, and calls back, on the main queue.
protocol BoardHelpTransport: AnyObject {
    /// The account the bot is logged in with, and the server it is on.
    var ownAccount: String { get }
    var serverAddress: String { get }
    func hasPrivilege(_ name: String) -> Bool
    func listBoards(completion: @escaping (Result<[BoardAccess], BoardRequestError>) -> Void)
    func listThreads(of board: String, completion: @escaping (Result<[BoardThreadSummary], BoardRequestError>) -> Void)
    func readThread(_ id: String, completion: @escaping (Result<BoardThreadContent, BoardRequestError>) -> Void)
    func post(_ text: String, in thread: String, subject: String, completion: @escaping (Result<Void, BoardRequestError>) -> Void)
    func people(named nick: String) -> [PresentPerson]
    /// Tells an account something, now or when it next connects.
    func alert(account: String, text: String, completion: @escaping (Result<Void, BoardRequestError>) -> Void)
}
