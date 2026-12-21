// WiredBot — UserEventHandler.swift
// Handles wired.chat.user_* messages.

import Foundation
import WiredSwift

public final class UserEventHandler {

    public func handleUserList(message: P7Message, bot: BotController) {
        guard
            let chatID = message.uint32(forField: "wired.chat.id"),
            let userID = message.uint32(forField: "wired.user.id"),
            let nick   = message.string(forField: "wired.user.nick")
        else { return }
        bot.setNick(nick, forUser: userID, in: chatID)
    }

    public func handleUserJoin(message: P7Message, bot: BotController, connection: Connection) {
        guard
            let chatID = message.uint32(forField: "wired.chat.id"),
            let userID = message.uint32(forField: "wired.user.id"),
            let nick   = message.string(forField: "wired.user.nick")
        else { return }

        bot.setNick(nick, forUser: userID, in: chatID)

        // Don't greet ourselves
        guard nick != bot.config.identity.nick else { return }
        BotLogger.info("User '\(nick)' joined channel \(chatID)")
        bot.record(BotActivity(.join, chat: chatID, nick: nick))

        let vars = ["nick": nick, "chatID": "\(chatID)", "userID": "\(userID)"]
        if let match = bot.triggerEngine.matchEvent(eventType: "user_join",
                                                    input: nick,
                                                    nick: nick,
                                                    chatID: chatID,
                                                    variables: vars) {
            bot.fireEventTrigger(match)
        }
    }

    public func handleUserLeave(message: P7Message, bot: BotController, connection: Connection) {
        guard
            let chatID = message.uint32(forField: "wired.chat.id"),
            let userID = message.uint32(forField: "wired.user.id")
        else { return }

        let nick = bot.nick(ofUser: userID, in: chatID) ?? "User\(userID)"
        BotLogger.info("User '\(nick)' left channel \(chatID)")
        bot.removeUser(userID, from: chatID)
        bot.record(BotActivity(.leave, chat: chatID, nick: nick))

        guard nick != bot.config.identity.nick else { return }
        let vars = ["nick": nick, "chatID": "\(chatID)", "userID": "\(userID)"]
        if let match = bot.triggerEngine.matchEvent(eventType: "user_leave",
                                                    input: nick,
                                                    nick: nick,
                                                    chatID: chatID,
                                                    variables: vars) {
            bot.fireEventTrigger(match)
        }
    }

    /// Somebody was put out of a chat (`user_kicked`), banned (`user_banned`) or disconnected
    /// from the server (`user_disconnected`).
    /// Templates can use {nick} (who was put out), {by} (who did it, known for a kick only) and {reason}.
    public func handleUserRemoved(message: P7Message, bot: BotController, eventType: String) {
        guard
            let chatID = message.uint32(forField: "wired.chat.id"),
            let userID = message.uint32(forField: "wired.user.disconnected_id")
        else { return }
        let nick = bot.nick(ofUser: userID, in: chatID) ?? "User\(userID)"
        let by = message.uint32(forField: "wired.user.id").flatMap { bot.nick(ofUser: $0, in: chatID) } ?? ""
        let reason = message.string(forField: "wired.user.disconnect_message") ?? ""
        let verb = eventType == "user_kicked" ? "was kicked" : eventType == "user_banned" ? "was banned" : "was disconnected"
        BotLogger.info("User '\(nick)' \(verb) (channel \(chatID))")

        if userID == bot.ownUserID {
            bot.record(BotActivity(.system, chat: chatID, text: "The bot \(verb)\(reason.isEmpty ? "" : ": \(reason)")"))
            if eventType == "user_kicked" { bot.noteLeft(chat: chatID) }
            return
        }
        bot.removeUser(userID, from: chatID)
        bot.record(BotActivity(.leave, chat: chatID, nick: nick,
                               text: verb + (by.isEmpty ? "" : " by \(by)") + (reason.isEmpty ? "" : ": \(reason)")))
        let vars = ["nick": nick, "by": by, "reason": reason, "chatID": "\(chatID)", "userID": "\(userID)"]
        if let match = bot.triggerEngine.matchEvent(eventType: eventType, input: "\(nick) \(reason)", nick: nick,
                                                    chatID: chatID, variables: vars) {
            bot.fireEventTrigger(match)
        }
    }

    /// The server has finished listing who is in a chat: the bot is in (`bot_joined`).
    public func handleUserListDone(message: P7Message, bot: BotController) {
        guard let chatID = message.uint32(forField: "wired.chat.id") else { return }
        let vars = ["nick": bot.config.identity.nick, "chat": bot.name(ofChat: chatID), "chatID": "\(chatID)"]
        if let match = bot.triggerEngine.matchEvent(eventType: "bot_joined", input: bot.name(ofChat: chatID),
                                                    nick: bot.config.identity.nick, chatID: chatID,
                                                    variables: vars, cooldownScope: "\(chatID)") {
            bot.fireEventTrigger(match)
        }
    }

    public func handleUserStatus(message: P7Message, bot: BotController) {
        guard
            let chatID = message.uint32(forField: "wired.chat.id"),
            let userID = message.uint32(forField: "wired.user.id")
        else { return }
        let oldNick = bot.nick(ofUser: userID, in: chatID) ?? "User\(userID)"
        let nick = message.string(forField: "wired.user.nick") ?? oldNick
        let status = message.string(forField: "wired.user.status") ?? ""
        bot.setNick(nick, forUser: userID, in: chatID)

        guard nick != bot.config.identity.nick else { return }

        let vars = [
            "nick": nick,
            "oldNick": oldNick,
            "status": status,
            "chatID": "\(chatID)",
            "userID": "\(userID)"
        ]

        if oldNick != nick,
           let match = bot.triggerEngine.matchEvent(eventType: "user_nick_changed",
                                                    input: "\(oldNick) \(nick)",
                                                    nick: nick,
                                                    chatID: chatID,
                                                    variables: vars) {
            bot.fireEventTrigger(match)
        }

        if let match = bot.triggerEngine.matchEvent(eventType: "user_status_changed",
                                                    input: status.isEmpty ? nick : "\(nick) \(status)",
                                                    nick: nick,
                                                    chatID: chatID,
                                                    variables: vars) {
            bot.fireEventTrigger(match)
        }
    }
}
