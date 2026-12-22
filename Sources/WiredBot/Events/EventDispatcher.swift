// WiredBot — EventDispatcher.swift
// Implements ConnectionDelegate and routes incoming P7Messages to the
// appropriate specialised handler in BotController.

import Foundation
import WiredSwift

public final class EventDispatcher: NSObject, ConnectionDelegate {
    private weak var bot: BotController?

    public init(bot: BotController) {
        self.bot = bot
    }

    // MARK: - ConnectionDelegate

    public func connectionDidConnect(connection: Connection) {
        BotLogger.info("Connected to \(connection.URI)")
    }

    public func connectionDidFailToConnect(connection: Connection, error: Error) {
        BotLogger.error("Failed to connect: \(error.localizedDescription)")
        bot?.handleDisconnect(of: connection, error: error)
    }

    public func connectionDisconnected(connection: Connection, error: Error?) {
        if let e = error { BotLogger.warning("Disconnected: \(e.localizedDescription)") } else { BotLogger.info("Disconnected") }
        bot?.handleDisconnect(of: connection, error: error)
    }

    public func connectionDidLogin(connection: Connection, message: P7Message) {
        bot?.handleLogin(connection: connection)
    }

    public func connectionDidReceivePriviledges(connection: Connection, message: P7Message) {
        BotLogger.debug("Privileges received")
    }

    public func connectionDidSendMessage(connection: Connection, message: P7Message) {
        // no-op
    }

    public func connectionDidReceiveMessage(connection: Connection, message: P7Message) {
        guard let bot = bot else { return }
        // The first message of the answer is enough to know that the request was accepted.
        bot.handleAnswer(to: message.uint32(forField: "wired.transaction"), refusal: nil)
        route(message: message, connection: connection, bot: bot)
    }

    public func connectionDidReceiveError(connection: Connection, message: P7Message) {
        let reason = message.string(forField: "wired.error.string") ?? message.description
        // A request that explains its own refusal needs no second line.
        if bot?.handleAnswer(to: message.uint32(forField: "wired.transaction"), refusal: reason) == true { return }
        BotLogger.warning("Server error: \(reason)")
    }

    // MARK: - Routing

    private func route(message: P7Message, connection: Connection, bot: BotController) {
        switch message.name {

        // Chat
        case "wired.chat.say":
            bot.chatHandler.handleSay(message: message, bot: bot)
        case "wired.chat.me":
            bot.chatHandler.handleMe(message: message, bot: bot)
        case "wired.chat.topic":
            bot.chatHandler.handleTopic(message: message, bot: bot)

        case "wired.message.message":
            bot.chatHandler.handlePrivate(message: message, bot: bot)

        case "wired.attachment.preview":
            if let id = message.uuid(forField: "wired.attachment.id") {
                bot.receivePreview(of: id, data: message.data(forField: "wired.attachment.data"))
            }

        case "wired.attachment.data":
            if let id = message.uuid(forField: "wired.attachment.id") {
                bot.receiveDocumentData(of: id,
                                        offset: message.uint64(forField: "wired.attachment.offset") ?? 0,
                                        data: message.data(forField: "wired.attachment.data"),
                                        complete: message.bool(forField: "wired.attachment.complete") ?? true)
            }

        case "wired.message.broadcast":
            let body = message.string(forField: "wired.message.broadcast") ?? ""
            let nick = message.string(forField: "wired.user.nick") ?? "someone"
            let userID = message.uint32(forField: "wired.user.id") ?? 0
            let vars = ["nick": nick, "input": body, "body": body, "userID": "\(userID)"]
            if let match = bot.triggerEngine.matchEvent(eventType: "broadcast",
                                                        input: body,
                                                        nick: nick,
                                                        variables: vars,
                                                        cooldownScope: "\(userID)") {
                bot.fireEventTrigger(match)
            }

        // Users
        case "wired.chat.user_list":
            bot.userHandler.handleUserList(message: message, bot: bot)
        case "wired.chat.user_join":
            bot.userHandler.handleUserJoin(message: message, bot: bot, connection: connection)
        case "wired.chat.user_leave":
            bot.userHandler.handleUserLeave(message: message, bot: bot, connection: connection)
        case "wired.chat.user_list.done":
            bot.userHandler.handleUserListDone(message: message, bot: bot)
        case "wired.chat.user_kick":
            bot.userHandler.handleUserRemoved(message: message, bot: bot, eventType: "user_kicked")
        case "wired.chat.user_ban":
            bot.userHandler.handleUserRemoved(message: message, bot: bot, eventType: "user_banned")
        case "wired.chat.user_disconnect":
            bot.userHandler.handleUserRemoved(message: message, bot: bot, eventType: "user_disconnected")
        case "wired.chat.chat_list", "wired.chat.public_chat_created":
            if let chatID = message.uint32(forField: "wired.chat.id"),
               let name = message.string(forField: "wired.chat.name") {
                bot.setChatName(name, for: chatID)
            }
        case "wired.user.info":
            if let userID = message.uint32(forField: "wired.user.id"),
               let login = message.string(forField: "wired.user.login") {
                bot.setAccount(login, forUser: userID)
            }
        case "wired.chat.user_status", "wired.chat.user_icon":
            bot.userHandler.handleUserStatus(message: message, bot: bot)

        // Boards
        case "wired.board.thread_added":
            bot.boardHandler.handleNewThread(message: message, bot: bot)
        case "wired.board.thread_changed":
            // Only treat as a new post when the message carries an appended reply
            // (identified by the presence of the wired.board.post field).
            if message.string(forField: "wired.board.post") != nil {
                bot.boardHandler.handleNewPost(message: message, bot: bot)
            }
        case "wired.board.reaction_added":
            bot.boardHandler.handleReactionAdded(message: message, bot: bot)

        // Files: the server reports a finished upload in its event stream.
        case "wired.event.event":
            bot.fileHandler.handleEvent(message: message, bot: bot)

        default:
            break
        }
    }
}
