// WiredBot — BotController+Boards.swift
// The board help (see BoardHelpService) on the bot's connection.

import Foundation
import WiredSwift

extension BotController {
    static func boardHelpSettings(for config: BotConfig) -> BoardHelpService.Settings {
        var settings = BoardHelpService.Settings(help: config.boardHelp, nick: config.identity.nick, knowledge: "")
        settings.ignoredNicks = config.behavior.ignoredNicks
        settings.sharedAccounts = config.memory.sharedAccounts
        settings.secrets = [config.llm.apiKey, URLComponents(string: config.server.url)?.password].compactMap { $0 }
        // A provider may send its request twice (see AnthropicProvider).
        settings.modelTimeout = max(60, config.llm.timeoutSeconds * 2 + 30)
        return settings
    }

    /// The settings of the board help, with what the model is told about the bot now.
    func currentBoardHelpSettings() -> BoardHelpService.Settings {
        var settings = Self.boardHelpSettings(for: config)
        settings.knowledge = identityPrompt()
        return settings
    }

    func makeBoardHelp(storeURL: URL?) -> BoardHelpService {
        let service = BoardHelpService(settings: Self.boardHelpSettings(for: config), transport: self, storeURL: storeURL) { [weak self] messages, maxTokens, completion in
            guard let self, let llm = self.llmProvider else { return completion(.failure(LLMError.invalidResponse("no model is configured"))) }
            var config = self.config.llm
            config.maxTokens = max(config.maxTokens, maxTokens)
            let call = config
            Task {
                let start = Date()
                let result: Result<String, Error>
                do { result = .success(try await llm.complete(messages: messages, config: call)) } catch { result = .failure(error) }
                self.count {
                    $0.llmCalls += 1
                    switch result {
                    case .success: $0.lastLLMSeconds = Date().timeIntervalSince(start)
                    case .failure(let error):
                        $0.llmErrors += 1
                        $0.lastError = error.localizedDescription
                        $0.lastErrorDate = Date()
                    }
                }
                DispatchQueue.main.async { completion(result) }
            }
        }
        service.onChange = { [weak self] in self?.markStatusDirty() }
        service.onEvent = { [weak self] text, isProblem in
            self?.record(BotActivity(isProblem ? .error : .system, text: "Boards: " + text))
        }
        return service
    }

    // MARK: - Orders from the chat

    /// Carries out an order about the boards. True when `text` is one: whoever wrote it, it goes no further.
    ///
    /// The nick proves nothing, and neither does what was learnt earlier about a connection number,
    /// which the server gives again to the next comer: the account is asked for each time.
    func handleBoardCommand(_ text: String, userID: UInt32, reply: @escaping (String) -> Void) -> Bool {
        guard let command = boardHelp.command(in: text) else { return false }
        askAccount(ofUser: userID) { [weak self] account in
            guard let self else { return }
            guard self.boardHelp.mayCommand(account: account) else {
                BotLogger.warning("[boards] Order refused: user \(userID) is not logged in with an account that may give it")
                return
            }
            BotLogger.info("[boards] Order from the account \(account ?? ""): \(command)")
            reply(self.boardHelp.perform(command))
        }
        return true
    }

    private func askAccount(ofUser userID: UInt32, completion: @escaping (String?) -> Void) {
        var account: String?
        request("wired.user.get_info", ["wired.user.id": userID], until: ["wired.user.info"], each: { message in
            if message.uint32(forField: "wired.user.id") == userID { account = message.string(forField: "wired.user.login") }
        }, completion: { _ in
            if account == nil {
                BotLogger.warning("[boards] The server did not say which account user \(userID) has. The bot's account needs the \"get user info\" privilege.")
            }
            completion(account)
        })
    }

    // MARK: - Requests

    /// Sends a request; `each` is given every message of the answer, up to the one named in `last`.
    func request(_ name: String, _ fields: [String: Any], until last: Set<String> = ["wired.okay"], each: @escaping (P7Message) -> Void = { _ in },
                 completion: @escaping (Result<Void, BoardRequestError>) -> Void) {
        guard let connection, let spec, connection.isConnected() else { return completion(.failure(.lost)) }
        let message = P7Message(withName: name, spec: spec)
        for (field, value) in fields { message.addParameter(field: field, value: value) }
        // A write that fails may have left in part: the same as an answer that never came.
        _ = connection.send(message: message)
        guard let transaction = message.uint32(forField: "wired.transaction") else { return completion(.failure(.lost)) }
        let answer = AwaitedReply(last: last, each: each, completion: completion)
        awaitedReplies[transaction] = answer
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.awaitedReplies[transaction] === answer else { return }
            self.awaitedReplies[transaction] = nil
            answer.completion(.failure(.lost))
        }
    }

    /// Called on the main queue for every message received.
    func receiveReply(_ message: P7Message) {
        guard !awaitedReplies.isEmpty, let transaction = message.uint32(forField: "wired.transaction"),
              let answer = awaitedReplies[transaction], let name = message.name else { return }
        answer.each(message)
        guard answer.last.contains(name) else { return }
        awaitedReplies[transaction] = nil
        answer.completion(.success(()))
    }

    /// The same for a refusal. False when nobody awaits it here.
    func receiveRefusal(_ message: P7Message) -> Bool {
        guard let transaction = message.uint32(forField: "wired.transaction"),
              let answer = awaitedReplies.removeValue(forKey: transaction) else { return false }
        answer.completion(.failure(.refused(spec?.error(forMessage: message)?.name ?? "wired.error.internal_error")))
        return true
    }

    /// The connection is gone, and with it the answers still awaited.
    func loseReplies() {
        let lost = awaitedReplies
        awaitedReplies = [:]
        for answer in lost.values { answer.completion(.failure(.lost)) }
    }
}

/// What to do with the answer to one request, which may come as several messages.
final class AwaitedReply {
    let last: Set<String>
    let each: (P7Message) -> Void
    let completion: (Result<Void, BoardRequestError>) -> Void

    init(last: Set<String>, each: @escaping (P7Message) -> Void, completion: @escaping (Result<Void, BoardRequestError>) -> Void) {
        self.last = last
        self.each = each
        self.completion = completion
    }
}

// MARK: - BoardHelpTransport

extension BotController: BoardHelpTransport {
    var ownAccount: String { connection?.url?.login ?? "" }

    var serverAddress: String {
        let url = Url(withString: config.server.url)
        return "\(url.hostname):\(url.port)"
    }

    func hasPrivilege(_ name: String) -> Bool { connection?.hasPrivilege(key: name) ?? false }

    func listBoards(completion: @escaping (Result<[BoardAccess], BoardRequestError>) -> Void) {
        var boards: [BoardAccess] = []
        request("wired.board.get_boards", [:], until: ["wired.board.board_list.done"], each: { message in
            if let board = Self.boardAccess(from: message) { boards.append(board) }
        }, completion: { completion($0.map { boards }) })
    }

    static func boardAccess(from message: P7Message) -> BoardAccess? {
        guard let name = message.string(forField: "wired.board.board") else { return nil }
        return BoardAccess(name: name, readable: message.bool(forField: "wired.board.readable") ?? false,
                           writable: message.bool(forField: "wired.board.writable") ?? false)
    }

    func listThreads(of board: String, completion: @escaping (Result<[BoardThreadSummary], BoardRequestError>) -> Void) {
        var threads: [BoardThreadSummary] = []
        request("wired.board.get_threads", ["wired.board.board": board], until: ["wired.board.thread_list.done"], each: { message in
            if let thread = Self.threadSummary(from: message) { threads.append(thread) }
        }, completion: { completion($0.map { threads }) })
    }

    /// From an entry of the list of a board, or from the announcement of a new thread.
    static func threadSummary(from message: P7Message) -> BoardThreadSummary? {
        guard let id = message.uuid(forField: "wired.board.thread")?.lowercased(),
              let board = message.string(forField: "wired.board.board") else { return nil }
        return BoardThreadSummary(id: id, board: board, subject: message.string(forField: "wired.board.subject") ?? "",
                                  nick: message.string(forField: "wired.user.nick") ?? "",
                                  isOwn: message.bool(forField: "wired.board.own_thread") ?? false,
                                  date: message.date(forField: "wired.board.post_date") ?? Date())
    }

    /// From an entry of a thread, or from the announcement of a reply. A post longer than what the
    /// model may be given is not kept whole.
    static func boardPost(from message: P7Message, limit: Int) -> BoardPost? {
        guard let id = message.uuid(forField: "wired.board.post")?.lowercased() else { return nil }
        return BoardPost(id: id, nick: message.string(forField: "wired.user.nick") ?? "",
                         isOwn: message.bool(forField: "wired.board.own_post") ?? false,
                         date: message.date(forField: "wired.board.post_date") ?? Date(),
                         text: boardText(of: message, limit: limit))
    }

    private static func boardText(of message: P7Message, limit: Int) -> String {
        describe(text: String((message.string(forField: "wired.board.text") ?? "").prefix(limit + 1)),
                 attachments: attachments(in: message), visible: [])
    }

    func readThread(_ id: String, completion: @escaping (Result<BoardThreadContent, BoardRequestError>) -> Void) {
        var text = ""
        var posts: [BoardPost] = []
        let limit = config.boardHelp.normalized().maxQuestionLength
        request("wired.board.get_thread", ["wired.board.thread": id], until: ["wired.board.post_list.done"], each: { message in
            if message.name == "wired.board.thread" { text = Self.boardText(of: message, limit: limit) }
            if let post = Self.boardPost(from: message, limit: limit) { posts.append(post) }
        }, completion: { completion($0.map { BoardThreadContent(id: id, text: text, posts: posts) }) })
    }

    func post(_ text: String, in thread: String, subject: String, completion: @escaping (Result<Void, BoardRequestError>) -> Void) {
        request("wired.board.add_post", ["wired.board.thread": thread, "wired.board.subject": subject, "wired.board.text": text],
                completion: completion)
    }

    /// A private message when the account is seen in one of the bot's chats, otherwise a message
    /// the server keeps, encrypted, until that account connects.
    func alert(account: String, text: String, completion: @escaping (Result<Void, BoardRequestError>) -> Void) {
        guard let userID = connectedUser(withAccount: account) else { return leaveMessage(for: account, text: text, completion: completion) }
        askAccount(ofUser: userID) { [weak self] current in
            guard let self else { return }
            guard current == account else { return self.leaveMessage(for: account, text: text, completion: completion) }
            self.request("wired.message.send_message", ["wired.user.id": userID, "wired.message.message": text]) { result in
                guard case .failure(.refused) = result else { return completion(result) }
                self.leaveMessage(for: account, text: text, completion: completion)
            }
        }
    }

    private func leaveMessage(for account: String, text: String, completion: @escaping (Result<Void, BoardRequestError>) -> Void) {
        var devices: [(key: Data, kemKey: Data?)] = []
        request("wired.user.get_public_key", ["wired.message.offline.recipient_login": account], until: ["wired.user.public_key"], each: { message in
            let keys = (message.stringList(forField: "wired.user.public_keys") ?? []).map { Data(base64Encoded: $0) }
            let kemKeys = (message.stringList(forField: "wired.user.kem_public_keys") ?? []).map { Data(base64Encoded: $0) }
            for (index, key) in keys.enumerated() {
                guard let key else { continue }
                let kemKey = index < kemKeys.count ? kemKeys[index] : nil
                devices.append((key, kemKey.flatMap { $0.isEmpty ? nil : $0 }))
            }
        }, completion: { [weak self] result in
            guard let self, case .success = result else { return completion(result) }
            let copies = devices.compactMap { device in
                (try? OfflineMessageCrypto.encrypt(text, for: device.key, kemKey: device.kemKey)).map { (device.key.base64EncodedString(), $0) }
            }
            guard !copies.isEmpty, self.connection?.socket?.peerKnows(messageNamed: "wired.message.send_offline_copies") == true else {
                return completion(.failure(.refused("this account has never connected with a client that receives them")))
            }
            self.request("wired.message.send_offline_copies", [
                "wired.message.offline.recipient_login": account,
                "wired.message.offline.recipient_keys": copies.map(\.0),
                "wired.message.offline.bodies": copies.map(\.1)
            ], completion: completion)
        })
    }
}
