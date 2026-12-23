// WiredBot — BoardEventHandler.swift
// Handles wired.board.* events.

import Foundation
import WiredSwift

public final class BoardEventHandler {

    public func handleNewThread(message: P7Message, bot: BotController) {
        guard let subject = message.string(forField: "wired.board.subject") else { return }

        let nick  = message.string(forField: "wired.user.nick")  ?? "someone"
        let board = message.string(forField: "wired.board.board") ?? "Board"

        BotLogger.info("New thread '\(subject)' by \(nick) in \(board)")
        if let thread = BotController.threadSummary(from: message) { bot.boardHelp.threadAdded(thread) }

        let matches = bot.triggerEngine.matchBoardEvents(
            eventType: "thread_added", subject: subject, text: "", nick: nick, board: board)
        guard !matches.isEmpty else {
            BotLogger.debug("[board] thread_added: no matching trigger for '\(subject)'")
            return
        }

        // Store in board context so the bot can discuss the thread in follow-up chat
        bot.recordBoardActivity(nick: nick, subject: subject, text: "")

        // An announcement and a word from the model can both follow the same thread.
        for match in matches where match.trigger.useLLM {
            let vars: [String: String] = ["nick": nick, "subject": subject, "board": board]
            let rawPrefix = match.trigger.llmPromptPrefix ?? ""
            let prefix    = rawPrefix.isEmpty ? "" : bot.triggerEngine.format(rawPrefix, with: vars)
            let input     = prefix.isEmpty ? subject : "\(prefix)\n\(subject)"
            let chatID    = bot.config.server.channels.first ?? 1
            BotLogger.debug("[board] Dispatching LLM for new thread '\(subject)' by \(nick)")
            bot.dispatchLLM(input: input, nick: nick, userID: 0,
                            chatID: chatID, isPrivate: false, prependNick: false)
        }
        for match in matches where !match.trigger.useLLM {
            fire(match: match, nick: nick, subject: subject, board: board, text: "", bot: bot)
        }
    }

    public func handleNewPost(message: P7Message, bot: BotController) {
        let nick    = message.string(forField: "wired.user.nick")    ?? "someone"
        let subject = message.string(forField: "wired.board.subject") ?? ""
        let board   = message.string(forField: "wired.board.board")  ?? ""
        let text    = message.string(forField: "wired.board.text")   ?? ""
        let userID  = message.uint32(forField: "wired.user.id")      ?? 0

        BotLogger.info("New reply by \(nick) in '\(subject)' [\(board)]")
        if let thread = message.uuid(forField: "wired.board.thread")?.lowercased(),
           let post = BotController.boardPost(from: message, limit: bot.config.boardHelp.normalized().maxQuestionLength) {
            // The bot does not announce, summarize or discuss what it just wrote itself.
            if bot.config.boardHelp.enabled, post.isOwn { return }
            bot.boardHelp.postAdded(post, thread: thread, board: board, subject: subject)
        }

        let matches = bot.triggerEngine.matchBoardEvents(
            eventType: "thread_changed", subject: subject, text: text, nick: nick, board: board)
        guard !matches.isEmpty else {
            BotLogger.debug("[board] thread_changed: no matching trigger for '\(subject)'")
            return
        }

        // Store in board context so the bot can discuss the reply in follow-up chat
        bot.recordBoardActivity(nick: nick, subject: subject, text: text)

        // The announcement goes out at once; the summary follows when the model has answered.
        for match in matches where match.trigger.useLLM {
            let vars: [String: String] = ["nick": nick, "subject": subject, "board": board, "text": text]
            let rawPrefix = match.trigger.llmPromptPrefix ?? ""
            let prefix    = rawPrefix.isEmpty ? "" : bot.triggerEngine.format(rawPrefix, with: vars)
            let input     = prefix.isEmpty ? text : "\(prefix)\n\(text)"
            let chatID    = bot.config.server.channels.first ?? 1
            BotLogger.debug("[board] Dispatching LLM for reply by \(nick) in '\(subject)'")
            bot.dispatchLLM(input: input, nick: nick, userID: userID,
                            chatID: chatID, isPrivate: false, prependNick: false)
        }
        for match in matches where !match.trigger.useLLM {
            fire(match: match, nick: nick, subject: subject, board: board, text: text, bot: bot)
        }
    }

    public func handleReactionAdded(message: P7Message, bot: BotController) {
        let nick = message.string(forField: "wired.board.reaction.nick")
            ?? message.string(forField: "wired.user.nick")
            ?? "someone"
        let emoji = message.string(forField: "wired.board.reaction.emoji") ?? ""
        let count = message.uint32(forField: "wired.board.reaction.count") ?? 0
        let subject = message.string(forField: "wired.board.subject") ?? ""
        let board = message.string(forField: "wired.board.board") ?? ""
        let thread = message.uuid(forField: "wired.board.thread") ?? ""
        let post = message.uuid(forField: "wired.board.post") ?? ""

        BotLogger.info("Board reaction added: \(emoji) by \(nick)")

        let vars = [
            "nick": nick,
            "emoji": emoji,
            "count": "\(count)",
            "subject": subject,
            "board": board,
            "thread": thread,
            "post": post
        ]
        if let match = bot.triggerEngine.matchEvent(eventType: "board_reaction_added",
                                                    input: "\(emoji) \(subject) \(board)",
                                                    nick: nick,
                                                    variables: vars,
                                                    cooldownScope: "\(thread)|\(post)|\(emoji)") {
            bot.fireEventTrigger(match)
        }
    }

    // MARK: - Private

    private func fire(match: BoardTriggerMatch, nick: String, subject: String,
                      board: String, text: String, bot: BotController) {
        guard let template = match.trigger.response else { return }
        let vars: [String: String] = [
            "nick": nick, "subject": subject, "board": board, "text": text
        ]
        let announcement = bot.triggerEngine.format(template, with: vars)
        for chatID in bot.config.server.channels {
            bot.sendChat(announcement, to: chatID)
        }
    }
}
