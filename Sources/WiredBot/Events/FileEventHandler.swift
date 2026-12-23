// WiredBot — FileEventHandler.swift
// Handles file upload events.

import Foundation
import WiredSwift

public final class FileEventHandler {

    /// `wired.event.transfer.completed_file_upload` and `…completed_directory_upload`.
    private static let uploadEvents: Set<UInt32> = [55, 56]

    /// An entry of the server's event stream. Only finished uploads, and who writes on
    /// the boards when accounts are to be ignored there, are used; the rest
    /// (logins, addresses, administration) is ignored and never logged.
    public func handleEvent(message: P7Message, bot: BotController) {
        if let code = message.enumeration(forField: "wired.event.event"), let event = WiredServerEvent(rawValue: code),
           event == .boardAddedThread || event == .boardAddedPost,
           let parameters = message.stringList(forField: "wired.event.parameters"), parameters.count >= 2 {
            bot.boardHelp.written(isReply: event == .boardAddedPost, account: message.string(forField: "wired.user.login") ?? "",
                                  nick: message.string(forField: "wired.user.nick") ?? "", subject: parameters[0], board: parameters[1])
            return
        }
        guard
            let event = message.enumeration(forField: "wired.event.event"),
            Self.uploadEvents.contains(event),
            let path = message.stringList(forField: "wired.event.parameters")?.first
        else { return }

        let nick     = message.string(forField: "wired.user.nick") ?? "someone"
        guard !bot.shouldIgnore(nick: nick) else { return }
        let filename = (path as NSString).lastPathComponent

        BotLogger.info("File upload: \(filename) by \(nick)")

        let vars = ["nick": nick, "filename": filename, "path": path]
        if let match = bot.triggerEngine.matchEvent(eventType: "file_uploaded",
                                                    input: "\(filename) \(path)",
                                                    nick: nick,
                                                    variables: vars,
                                                    cooldownScope: path) {
            bot.fireEventTrigger(match)
        }
    }
}
