// WiredBot — BotController.swift
// Core coordinator: manages the Wired connection, event handlers, LLM calls,
// rate limiting, reconnection, and user tracking.
// Designed to be observable from SwiftUI (all state mutations on main queue).

import Foundation
import WiredSwift
#if canImport(PDFKit)
import PDFKit
#endif

// MARK: - Errors

public enum BotError: Error, LocalizedError {
    case specLoadFailed(String)
    case connectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .specLoadFailed(let p):  return "Cannot load protocol spec from: \(p)"
        case .connectionFailed(let e): return "Connection failed: \(e)"
        }
    }
}

// MARK: - BotController

public final class BotController: NSObject {

    // MARK: Public config / services (read from SwiftUI wrapper if needed)
    public private(set) var config: BotConfig
    public let triggerEngine: TriggerEngine
    public private(set) var contextManager: ConversationContextManager
    public private(set) var llmProvider: LLMProvider?

    // MARK: Event handlers
    public let chatHandler: ChatEventHandler  = ChatEventHandler()
    public let userHandler: UserEventHandler  = UserEventHandler()
    public let fileHandler: FileEventHandler  = FileEventHandler()
    public let boardHandler: BoardEventHandler = BoardEventHandler()

    // MARK: Private state
    private(set) var connection: Connection?
    private(set) var spec: P7Spec?
    private var eventDispatcher: EventDispatcher!
    private var isRunning: Bool = false
    private var reconnectAttempts: Int = 0
    /// True from the moment a reconnection is scheduled until it is attempted. One failure is
    /// reported twice (by the connection and by the failed attempt): without this, each report
    /// scheduled its own attempt and the bot ended up logged in several times.
    private var reconnectPending = false
    private let conversationStoreURL: URL?
    private let statusURL: URL?
    private let statusLock = NSLock()
    /// Account of each connected user, by connection number.
    private var accountBySession: [UInt32: String] = [:]
    private var accountRequested: Set<UInt32> = []
    /// Set when the server refused to tell whose account a user has: not asked again in this session.
    private var accountsRefused = false
    private let accountLock = NSLock()
    /// What to do with the answer to a request, by transaction.
    private var awaitedAnswers: [UInt32: (String?) -> Void] = [:]
    private let answersLock = NSLock()
    /// The same for answers made of several messages (see `request`). Main queue only.
    var awaitedReplies: [UInt32: AwaitedReply] = [:]
    /// Answers on the boards; made on first use, since it needs the bot itself.
    private(set) lazy var boardHelp: BoardHelpService = makeBoardHelp(storeURL: boardStoreURL)
    private let boardStoreURL: URL?
    /// Connected users whose application is a WiredBot.
    private var botSessions: Set<UInt32> = []
    private var subscribedToEvents = false
    private var subscribedToBoards = false
    /// Set when a server was refused because its identity changed.
    private var identityRefused = false
    private let reconnectLock = NSLock()

    // Rate limiting
    private var lastResponseDate: Date = .distantPast

    // userID -> nick, per channel
    private var channelUsers: [UInt32: [UInt32: String]] = [:]

    // Spontaneous interjection — passive channel log
    private var channelMessageBuffer: [UInt32: [(nick: String, text: String)]] = [:]
    private var channelMessageCount: [UInt32: Int]  = [:]
    private var lastSpontaneousDate: [UInt32: Date] = [:]
    private let maxPassiveBufferSize = 20

    // Board thread context — injected into chat LLM calls so users can
    // discuss recently announced threads without an explicit mention.
    private struct BoardEntry {
        let nick: String; let subject: String; let text: String; let date: Date
    }
    private var boardContextByChannel: [UInt32: [BoardEntry]] = [:]

    // Tracks the last time the bot itself posted in each channel.
    // Used by respondAfterBotPost to keep the conversation open.
    private var lastBotPostByChannel: [UInt32: Date] = [:]
    private var lastOperatorPostByChannel: [UInt32: Date] = [:]
    private let applicationInfo = WiredApplicationInfo.current().overriding(name: "WiredBot")

    private let identityStore: KnownServerIdentities?

    // Live state shown to the operator, and orders taken from them.
    private let controlDirectory: URL?
    private let activity: BotActivityLog?
    private let liveLock = NSLock()
    private var currentState: BotStatus.State = .connecting
    private var stateSince = Date()
    private let started = Date()
    private var statusDirty = false
    private var counters = BotStatus.Counters()
    private var joinedChats: Set<UInt32> = []
    private var chatNames: [UInt32: String] = [:]
    private var chatTopics: [UInt32: String] = [:]
    private var controlTimer: DispatchSourceTimer?

    // MARK: - Init

    /// - Parameter identityStore: where server identities are remembered; without it any
    ///   server identity is accepted.
    /// - Parameter conversationStoreURL: where conversations are written when
    ///   `memory.persist` is on; without it they are never written.
    /// - Parameter controlDirectory: where the operator leaves orders (see `BotControl`); without
    ///   it the bot takes none.
    /// - Parameter activityURL: where the bot writes what it lately saw and did.
    /// - Parameter boardStoreURL: where the bot notes what it did on the boards; without it, it
    ///   forgets it when it stops.
    public init(config: BotConfig, identityStore: KnownServerIdentities? = nil, conversationStoreURL: URL? = nil,
                statusURL: URL? = nil, controlDirectory: URL? = nil, activityURL: URL? = nil,
                boardStoreURL: URL? = nil) {
        self.config         = config
        self.statusURL      = statusURL
        self.controlDirectory = controlDirectory
        self.activity       = activityURL.map { BotActivityLog(url: $0) }
        self.identityStore  = identityStore
        self.conversationStoreURL = conversationStoreURL
        self.boardStoreURL  = boardStoreURL
        self.triggerEngine  = TriggerEngine(triggers: config.triggers)
        self.contextManager = Self.makeContextManager(config: config, storeURL: conversationStoreURL)
        self.llmProvider    = LLMProviderFactory.create(from: config.llm)
        super.init()
        self.eventDispatcher = EventDispatcher(bot: self)
        self.triggerEngine.builtins = { [weak self] variables in self?.builtinVariables(for: variables) ?? [:] }
    }

    // MARK: - Attachments

    /// A file sent with a chat or private message, as the server describes it.
    public struct Attachment: Decodable, Equatable {
        public let id: String
        public let name: String
        public let mediaType: String
        public let size: UInt64
        public let inlinePreview: Bool

        enum CodingKeys: String, CodingKey {
            case id, name, size
            case mediaType = "media_type"
            case inlinePreview = "inline_preview"
        }

        public var isImage: Bool { mediaType.lowercased().hasPrefix("image/") }
        public var isPDF: Bool { mediaType.lowercased() == "application/pdf" || name.lowercased().hasSuffix(".pdf") }
        /// A file whose text can be read as it is.
        public var isPlainText: Bool {
            let type = mediaType.lowercased()
            if type.hasPrefix("text/") || ["application/json", "application/xml", "application/x-sh"].contains(type) { return true }
            let known = ["txt", "md", "markdown", "log", "csv", "json", "xml", "yml", "yaml", "ini", "conf", "swift", "py", "js", "ts",
                         "c", "h", "cpp", "m", "java", "rb", "go", "rs", "sh", "html", "css", "sql", "plist"]
            return known.contains((name as NSString).pathExtension.lowercased())
        }
        /// A file the model can be given the text of.
        public var isDocument: Bool {
            #if canImport(PDFKit)
            return !isImage && (isPDF || isPlainText)
            #else
            return !isImage && !isPDF && isPlainText
            #endif
        }
    }

    /// The text of a file, given to the model with one message only.
    public struct DocumentText: Equatable {
        public let name: String
        public let text: String
    }
    static let maxDocumentsPerMessage = 2
    static let maxDocumentBytes: UInt64 = 8 * 1_024 * 1_024
    static let maxDocumentCharacters = 12_000

    /// The readable text of a file's bytes, shortened when long; nil when there is none.
    static func text(of data: Data, attachment: Attachment) -> String? {
        var text: String?
        if attachment.isPDF {
            #if canImport(PDFKit)
            text = PDFDocument(data: data)?.string
            #endif
        } else {
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        }
        guard let whole = text?.trimmingCharacters(in: .whitespacesAndNewlines), !whole.isEmpty else { return nil }
        guard whole.count > maxDocumentCharacters else { return whole }
        return String(whole.prefix(maxDocumentCharacters)) + "\n[… the file goes on: only its first \(maxDocumentCharacters) characters are shown]"
    }

    public static func attachments(in message: P7Message) -> [Attachment] {
        (message.stringList(forField: "wired.attachment.descriptors") ?? [])
            .compactMap { try? JSONDecoder().decode(Attachment.self, from: Data($0.utf8)) }
    }

    /// What the model reads for a message: its text, then one line per attached file. Without
    /// this a message that is only a picture reached the model empty.
    static func describe(text: String, attachments: [Attachment], visible: Set<String>, read: Set<String> = []) -> String {
        guard !attachments.isEmpty else { return text }
        let lines = attachments.map { attachment -> String in
            if attachment.isImage {
                return visible.contains(attachment.id)
                    ? "[image attached: \(attachment.name)]"
                    : "[image attached: \(attachment.name) — you cannot see it, only its name]"
            }
            if read.contains(attachment.id) {
                return "[file attached: \(attachment.name) — its text was given to you with this message only]"
            }
            return "[file attached: \(attachment.name) (\(attachment.mediaType)) — you cannot open it]"
        }
        return ([text] + lines).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var previewWaiters: [String: (Data?) -> Void] = [:]
    private let previewLock = NSLock()
    static let maxImagesPerMessage = 2

    /// The images of `attachments` the model can be shown: when `llm.vision` is on, those the
    /// server gives a preview of (at most two a message). Calls back on the main queue.
    public func loadImages(of attachments: [Attachment], completion: @escaping ([String: LLMImage]) -> Void) {
        let wanted = config.llm.vision
            ? Array(attachments.filter { $0.isImage && $0.inlinePreview }.prefix(Self.maxImagesPerMessage))
            : []
        guard !wanted.isEmpty, let connection, let spec, connection.isConnected() else {
            completion([:])
            return
        }
        var loaded: [String: LLMImage] = [:]
        let group = DispatchGroup()
        for attachment in wanted {
            group.enter()
            var answered = false
            let finish: (Data?) -> Void = { data in
                // Called on the main queue, by the answer or by the timeout, whichever is first.
                guard !answered else { return }
                answered = true
                if let data, let image = LLMImage(data: data) { loaded[attachment.id] = image }
                group.leave()
            }
            previewLock.lock()
            previewWaiters[attachment.id.lowercased()] = finish
            previewLock.unlock()
            let request = P7Message(withName: "wired.attachment.get_preview", spec: spec)
            request.addParameter(field: "wired.attachment.id", value: attachment.id)
            _ = connection.send(message: request)
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                self?.receivePreview(of: attachment.id, data: nil)
            }
        }
        group.notify(queue: .main) { completion(loaded) }
    }

    private struct DocumentDownload {
        var data = Data()
        let finish: (Data?) -> Void
    }
    private var documentDownloads: [String: DocumentDownload] = [:]

    /// The text of the files of `attachments` the model can read: when `llm.documents` is on,
    /// PDF and text files of a reasonable size (at most two a message). Calls back on the main queue.
    public func loadDocuments(of attachments: [Attachment], completion: @escaping ([String: DocumentText]) -> Void) {
        let wanted = config.llm.documents
            ? Array(attachments.filter { $0.isDocument && $0.size <= Self.maxDocumentBytes }.prefix(Self.maxDocumentsPerMessage))
            : []
        guard !wanted.isEmpty, let connection, connection.isConnected() else {
            completion([:])
            return
        }
        var loaded: [String: DocumentText] = [:]
        let group = DispatchGroup()
        for attachment in wanted {
            group.enter()
            var answered = false
            let key = attachment.id.lowercased()
            let finish: (Data?) -> Void = { data in
                // Called on the main queue, by the last piece or by the timeout, whichever is first.
                guard !answered else { return }
                answered = true
                if let data, let text = Self.text(of: data, attachment: attachment) {
                    loaded[attachment.id] = DocumentText(name: attachment.name, text: text)
                } else {
                    BotLogger.debug("[attachment] \(attachment.name): no text could be read")
                }
                group.leave()
            }
            previewLock.lock()
            documentDownloads[key] = DocumentDownload(finish: finish)
            previewLock.unlock()
            requestDocumentData(of: attachment.id, offset: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self else { return }
                self.previewLock.lock()
                let pending = self.documentDownloads.removeValue(forKey: key)
                self.previewLock.unlock()
                pending?.finish(nil)
            }
        }
        group.notify(queue: .main) { completion(loaded) }
    }

    private func requestDocumentData(of attachmentID: String, offset: UInt64) {
        guard let connection, let spec else { return }
        let request = P7Message(withName: "wired.attachment.get_data", spec: spec)
        request.addParameter(field: "wired.attachment.id", value: attachmentID)
        request.addParameter(field: "wired.attachment.offset", value: offset)
        _ = connection.send(message: request)
    }

    /// One piece of a file asked for by `loadDocuments`; the next one is asked for until the last.
    public func receiveDocumentData(of attachmentID: String, offset: UInt64, data: Data?, complete: Bool) {
        let key = attachmentID.lowercased()
        previewLock.lock()
        guard var download = documentDownloads[key] else { previewLock.unlock(); return }
        // A piece that is missing, out of order, or beyond the size accepted ends the reading.
        guard let data, !data.isEmpty || complete, offset == UInt64(download.data.count),
              UInt64(download.data.count + data.count) <= Self.maxDocumentBytes else {
            documentDownloads[key] = nil
            previewLock.unlock()
            DispatchQueue.main.async { download.finish(nil) }
            return
        }
        download.data.append(data)
        if complete {
            documentDownloads[key] = nil
            previewLock.unlock()
            let whole = download.data
            DispatchQueue.main.async { download.finish(whole) }
        } else {
            documentDownloads[key] = download
            previewLock.unlock()
            requestDocumentData(of: attachmentID, offset: UInt64(download.data.count))
        }
    }

    /// The images and the file texts of `attachments` the model may be given.
    public func loadAttachments(of attachments: [Attachment],
                                completion: @escaping ([String: LLMImage], [String: DocumentText]) -> Void) {
        loadImages(of: attachments) { [weak self] images in
            guard let self else { return }
            self.loadDocuments(of: attachments) { documents in completion(images, documents) }
        }
    }

    /// The server's answer to a preview request (or nil when none came in time).
    public func receivePreview(of attachmentID: String, data: Data?) {
        previewLock.lock()
        let waiter = previewWaiters.removeValue(forKey: attachmentID.lowercased())
        previewLock.unlock()
        guard let waiter else { return }
        if Thread.isMainThread { waiter(data) } else { DispatchQueue.main.async { waiter(data) } }
    }

    // MARK: - Live state and orders

    /// What every trigger template can use: {bot}, {server}, {model}, {time}, {date}, and for an
    /// event that happens in a chat {users} (how many are there) and {userList} (their nicks).
    func builtinVariables(for variables: [String: String]) -> [String: String] {
        let time = DateFormatter()
        time.dateStyle = .none
        time.timeStyle = .short
        let day = DateFormatter()
        day.dateStyle = .long
        day.timeStyle = .none
        let now = Date()
        var values = [
            "bot": config.identity.nick,
            "server": connection?.serverInfo?.serverName ?? "",
            "model": config.llm.model,
            "time": time.string(from: now),
            "date": day.string(from: now)
        ]
        if let chatID = variables["chatID"].flatMap({ UInt32($0) }), let users = channelUsers[chatID] {
            values["users"] = "\(users.count)"
            values["userList"] = users.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                .joined(separator: ", ")
        }
        return values
    }

    /// Records something for the operator's live view.
    public func record(_ entry: BotActivity) {
        activity?.record(entry)
    }

    /// Changes the counters shown to the operator.
    public func count(_ change: (inout BotStatus.Counters) -> Void) {
        liveLock.lock()
        change(&counters)
        statusDirty = true
        liveLock.unlock()
    }

    func markStatusDirty() {
        liveLock.lock()
        statusDirty = true
        liveLock.unlock()
    }

    public func setChatName(_ name: String, for chatID: UInt32) {
        chatNames[chatID] = name
        markStatusDirty()
    }

    public func setTopic(_ topic: String, for chatID: UInt32) {
        chatTopics[chatID] = topic
        markStatusDirty()
    }

    /// The topic of a chat, once the server has sent it (nil before).
    public func topic(ofChat chatID: UInt32) -> String? { chatTopics[chatID] }

    public func name(ofChat chatID: UInt32) -> String {
        chatNames[chatID] ?? (chatID == 1 ? "Public Chat" : "Chat \(chatID)")
    }

    /// The bot's own number on the server, once logged in.
    public var ownUserID: UInt32? { connection?.userID }

    /// The bot is no longer in `chatID` (it left, or was put out).
    public func noteLeft(chat chatID: UInt32) {
        joinedChats.remove(chatID)
        channelUsers[chatID] = nil
        markStatusDirty()
    }

    /// Every half second, on the main queue: carries out the operator's orders and writes the
    /// status when something changed.
    private func startControlTimer() {
        if let controlDirectory {
            try? BotControl.prepare(controlDirectory)
            BotControl.discardAll(in: controlDirectory)
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if let controlDirectory = self.controlDirectory {
                for command in BotControl.drain(controlDirectory) { self.perform(command) }
            }
            self.boardHelp.tick()
            self.liveLock.lock()
            let dirty = self.statusDirty
            self.statusDirty = false
            self.liveLock.unlock()
            if dirty { self.writeStatus() }
        }
        timer.resume()
        controlTimer = timer
    }

    /// Carries out one order of the operator. What the operator makes the bot say is sent as
    /// written: neither cut to the reply length nor delayed by the rate limit.
    public func perform(_ command: BotCommand) {
        let text = command.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if command.action == .reconnect {
            BotLogger.info("Operator: reconnect")
            record(BotActivity(.system, text: "Reconnecting, as asked by the operator"))
            connection?.disconnect()
            return
        }
        // Obeyed connected or not: a pause must never wait.
        if command.action == .pauseBoards || command.action == .resumeBoards {
            BotLogger.info("Operator: \(command.action == .pauseBoards ? "pause" : "resume") the answers on the boards")
            _ = boardHelp.perform(command.action == .pauseBoards ? .pause : .resume)
            markStatusDirty()
            return
        }
        guard let connection, let spec, connection.isConnected() else {
            BotLogger.warning("Operator order '\(command.action.rawValue)' dropped: not connected")
            record(BotActivity(.error, text: "Not connected: the order was not carried out"))
            return
        }
        switch command.action {
        case .say, .me:
            guard let chatID = command.chat, !text.isEmpty else { return }
            guard joinedChats.contains(chatID) else {
                record(BotActivity(.error, chat: chatID, text: "The bot is not in \(name(ofChat: chatID)): nothing was sent"))
                return
            }
            let isAction = command.action == .me
            let message = P7Message(withName: isAction ? "wired.chat.send_me" : "wired.chat.send_say", spec: spec)
            message.addParameter(field: "wired.chat.id", value: chatID)
            message.addParameter(field: isAction ? "wired.chat.me" : "wired.chat.say", value: text)
            _ = connection.send(message: message)
            lastBotPostByChannel[chatID] = Date()
            lastOperatorPostByChannel[chatID] = Date()
            rememberOwn(isAction ? "* \(text)" : text, chatID: chatID)
            BotLogger.info("Operator: \(isAction ? "action" : "message") sent to chat \(chatID)")
            record(BotActivity(isAction ? .botAction : .botSay, chat: chatID, nick: config.identity.nick,
                               text: text, byOperator: true))
        case .privateMessage:
            guard let userID = command.user, !text.isEmpty else { return }
            let message = P7Message(withName: "wired.message.send_message", spec: spec)
            message.addParameter(field: "wired.user.id", value: userID)
            message.addParameter(field: "wired.message.message", value: text)
            _ = connection.send(message: message)
            BotLogger.info("Operator: private message sent to user \(userID)")
            record(BotActivity(.privateOut, nick: nick(ofUser: userID) ?? "User\(userID)", byOperator: true))
        case .join:
            guard let chatID = command.chat, !joinedChats.contains(chatID) else { return }
            BotLogger.info("Operator: joining chat \(chatID)")
            _ = connection.joinChat(chatID: chatID)
            joinedChats.insert(chatID)
            record(BotActivity(.system, chat: chatID, text: "Joined \(name(ofChat: chatID))"))
        case .leave:
            guard let chatID = command.chat, joinedChats.contains(chatID) else { return }
            BotLogger.info("Operator: leaving chat \(chatID)")
            let message = P7Message(withName: "wired.chat.leave_chat", spec: spec)
            message.addParameter(field: "wired.chat.id", value: chatID)
            _ = connection.send(message: message)
            noteLeft(chat: chatID)
            record(BotActivity(.system, chat: chatID, text: "Left \(name(ofChat: chatID))"))
        case .reconnect, .pauseBoards, .resumeBoards:
            break
        }
        markStatusDirty()
    }

    private static func makeContextManager(config: BotConfig, storeURL: URL?) -> ConversationContextManager {
        ConversationContextManager(maxMessages: config.llm.contextMessages,
                                   storeURL: config.memory.persist ? storeURL : nil,
                                   retention: config.memory.retentionDays * 86_400)
    }

    // MARK: - Conversation ownership

    /// Records the account of a connected user, learnt from `wired.user.info`.
    public func setAccount(_ login: String, forUser userID: UInt32) {
        accountLock.lock(); defer { accountLock.unlock() }
        accountBySession[userID] = login
    }

    /// Records whether a connected user is another WiredBot, learnt from `wired.user.info`.
    func setApplication(_ name: String?, forUser userID: UInt32) {
        accountLock.lock(); defer { accountLock.unlock() }
        if name == applicationInfo.name { botSessions.insert(userID) } else { botSessions.remove(userID) }
    }

    /// Who is in the bot's chats under `nick`, capitals aside.
    func people(named nick: String) -> [PresentPerson] {
        let ids = Set(channelUsers.values.flatMap { $0.filter { $0.value.compare(nick, options: .caseInsensitive) == .orderedSame }.keys })
        accountLock.lock(); defer { accountLock.unlock() }
        return ids.sorted().map { PresentPerson(userID: $0, account: accountBySession[$0], isBot: botSessions.contains($0)) }
    }

    func connectedUser(withAccount account: String) -> UInt32? {
        let present = Set(channelUsers.values.flatMap(\.keys))
        accountLock.lock(); defer { accountLock.unlock() }
        return accountBySession.first { $0.value == account && present.contains($0.key) }?.key
    }

    /// Who a conversation belongs to: the account when it is known and personal, otherwise
    /// the connection. A connection number is given again by the server to the next comer, so
    /// conversations tied to it are dropped when the user leaves.
    public func conversationOwner(ofUser userID: UInt32) -> String {
        guard config.memory.byAccount else { return "\(userID)" }
        accountLock.lock(); defer { accountLock.unlock() }
        guard let login = accountBySession[userID], !login.isEmpty,
              !config.memory.sharedAccounts.contains(login) else { return "\(userID)" }
        return ConversationContextManager.accountMarker + login
    }

    public func contextKey(userID: UInt32, chatID: UInt32, isPrivate: Bool) -> String {
        let owner = conversationOwner(ofUser: userID)
        return isPrivate ? "private-\(owner)" : "channel-\(chatID)-\(owner)"
    }

    /// Asks the server which account a user is logged in with.
    private func requestAccount(ofUser userID: UInt32) {
        guard config.memory.byAccount || config.boardHelp.enabled, let connection, let spec, connection.isConnected() else { return }
        accountLock.lock()
        let wanted = !accountsRefused && accountBySession[userID] == nil && !accountRequested.contains(userID)
        if wanted { accountRequested.insert(userID) }
        accountLock.unlock()
        guard wanted else { return }
        let message = P7Message(withName: "wired.user.get_info", spec: spec)
        message.addParameter(field: "wired.user.id", value: userID)
        send(message, on: connection) { [weak self] refusal in
            guard let self, let refusal else { return }
            self.accountLock.lock()
            let first = !self.accountsRefused
            self.accountsRefused = true
            self.accountLock.unlock()
            guard first else { return }
            BotLogger.warning("The server does not tell the bot which account people use (\(refusal)): conversations end when "
                + "people leave. The bot's account needs the \"get user info\" privilege.")
        }
    }

    // MARK: - Answers awaited

    /// Sends a request and calls `completion` with the server's answer: nil when it accepted,
    /// otherwise the reason of the refusal. Called on the main queue, like every message.
    private func send(_ message: P7Message, on connection: Connection, completion: @escaping (String?) -> Void) {
        guard connection.send(message: message), let transaction = message.uint32(forField: "wired.transaction") else { return }
        expectAnswer(to: transaction, completion: completion)
    }

    func expectAnswer(to transaction: UInt32, completion: @escaping (String?) -> Void) {
        answersLock.lock()
        awaitedAnswers[transaction] = completion
        answersLock.unlock()
    }

    /// Tells whoever sent the request that its answer came. Returns false when nobody awaits it.
    @discardableResult
    func handleAnswer(to transaction: UInt32?, refusal: String?) -> Bool {
        guard let transaction else { return false }
        answersLock.lock()
        let completion = awaitedAnswers.removeValue(forKey: transaction)
        answersLock.unlock()
        completion?(refusal)
        return completion != nil
    }

    /// Deletes every conversation the user has with the bot, in memory and on disk.
    public func forgetConversations(ofUser userID: UInt32) {
        var chats = Set(config.server.channels)
        chats.formUnion(channelUsers.keys)
        for chatID in chats {
            contextManager.clearContext(for: contextKey(userID: userID, chatID: chatID, isPrivate: false))
        }
        contextManager.clearContext(for: contextKey(userID: userID, chatID: 0, isPrivate: true))
        contextManager.save()
        BotLogger.info("Forgot the conversations of \(conversationOwner(ofUser: userID))")
    }

    /// True when `text` is the command by which a user has the bot forget them.
    public func isForgetCommand(_ text: String) -> Bool {
        let command = config.memory.forgetCommand.trimmingCharacters(in: .whitespaces).lowercased()
        return !command.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == command
    }

    // MARK: - Lifecycle

    /// Start the bot. Blocks on RunLoop.main until `stop()` is called.
    public func start(specPath: String) throws {
        guard let loadedSpec = P7Spec(withUrl: URL(fileURLWithPath: specPath)) else {
            throw BotError.specLoadFailed(specPath)
        }
        self.spec = loadedSpec
        self.isRunning = true
        startControlTimer()

        do {
            try connectToServer()
        } catch {
            // A server that is down when the bot starts is retried like a lost connection.
            // A refused identity is not: at launch, somebody is there to read the error.
            guard !identityRefused else { throw error }
            BotLogger.error("Could not connect: \(error.localizedDescription)")
            handleDisconnect(error: error)
            guard isRunning else { throw error }
        }
        RunLoop.main.run()
    }

    public func stop() {
        isRunning = false
        connection?.disconnect()
        controlTimer?.cancel()
        controlTimer = nil
        activity?.remove()
        if let statusURL { try? FileManager.default.removeItem(at: statusURL) }
    }

    /// Writes the state of the bot beside its configuration, when a status file was asked for.
    private func publish(_ state: BotStatus.State) {
        liveLock.lock()
        currentState = state
        stateSince = Date()
        liveLock.unlock()
        // The users of a chat are only touched on the main queue.
        if Thread.isMainThread { writeStatus() } else { DispatchQueue.main.async { [weak self] in self?.writeStatus() } }
    }

    private func writeStatus() {
        guard let statusURL, isRunning else { return }
        statusLock.lock()
        defer { statusLock.unlock() }
        let parsed = Url(withString: config.server.url)
        liveLock.lock()
        var status = BotStatus(pid: getpid(), state: currentState, server: "\(parsed.hostname):\(parsed.port)",
                               nick: config.identity.nick, since: stateSince)
        status.counters = counters
        liveLock.unlock()
        status.started = started
        status.provider = config.llm.provider
        status.model = config.llm.model
        status.boardHelp = boardHelp.status
        if status.state == .connected {
            status.serverName = connection?.serverInfo?.serverName
            let ids = Set(chatNames.keys).union(joinedChats).union(config.server.channels)
            status.chats = ids.sorted().map { id in
                let users = (channelUsers[id] ?? [:])
                    .map { BotStatus.User(id: $0.key, nick: $0.value) }
                    .sorted { $0.nick.localizedCaseInsensitiveCompare($1.nick) == .orderedAscending }
                return BotStatus.Chat(id: id, name: name(ofChat: id), joined: joinedChats.contains(id),
                                      topic: chatTopics[id], users: joinedChats.contains(id) ? users : [])
            }
            status.boards = boardHelp.boards
        }
        status.write(to: statusURL)
    }

    public func reload(config newConfig: BotConfig) {
        let oldConfig = config
        config = newConfig
        triggerEngine.reload(triggers: newConfig.triggers)
        llmProvider = LLMProviderFactory.create(from: newConfig.llm)

        if oldConfig.llm.contextMessages != newConfig.llm.contextMessages
            || oldConfig.memory.persist != newConfig.memory.persist
            || oldConfig.memory.retentionDays != newConfig.memory.retentionDays {
            contextManager.flush()
            contextManager = Self.makeContextManager(config: newConfig, storeURL: conversationStoreURL)
            BotLogger.info("Conversation contexts reset after a change of contextMessages or memory settings")
        }

        applyLiveIdentityIfNeeded(old: oldConfig.identity, new: newConfig.identity)
        joinNewChannels(old: oldConfig.server.channels, new: newConfig.server.channels)

        boardHelp.apply(currentBoardHelpSettings())
        subscribeToEventsIfNeeded()

        if oldConfig.server.url != newConfig.server.url || oldConfig.server.specPath != newConfig.server.specPath {
            BotLogger.warning("Server URL/spec changes are saved but require reconnect to take effect")
        }

        BotLogger.info("Configuration reloaded")
    }

    // MARK: - Connection management

    private func connectToServer() throws {
        guard let spec = spec else { return }

        // The connection being replaced must not report anything any more.
        connection?.removeDelegate(eventDispatcher)

        let conn = Connection(withSpec: spec)
        conn.addDelegate(eventDispatcher)
        conn.clientInfoDelegate = self
        conn.nick   = config.identity.nick
        conn.status = config.identity.status
        if let icon = config.identity.icon { conn.icon = icon }

        self.connection = conn

        let url = Url(withString: resolvedServerURL())

        // A bot has nobody to ask: it remembers the identity seen first and refuses any other.
        if let store = identityStore {
            let server = "\(url.hostname):\(url.port)"
            let trust = store.handlers(host: url.hostname, port: url.port) { [unowned self] event in
                note(event, server: server, file: store.fileURL.path)
            }
            conn.serverTrustHandler = trust.identity
            conn.postQuantumTrustHandler = trust.postQuantum
        } else {
            BotLogger.warning("Server identity not checked: no identity file configured")
        }

        BotLogger.info("Connecting to \(url.urlString())…")
        publish(.connecting)
        try conn.connect(withUrl: url)
        BotLogger.info("Key exchange with \(url.hostname):\(url.port): \(conn.usesPostQuantumKeyExchange ? "hybrid (P-521 + ML-KEM-768)" : "classical (P-521)")")
    }

    private func note(_ event: KnownServerIdentities.Event, server: String, file: String) {
        func name(_ kind: KnownServerIdentities.Kind) -> String { kind == .postQuantum ? "post-quantum identity" : "identity" }
        switch event {
        case .recorded(let kind, let fingerprint), .updated(let kind, let fingerprint):
            BotLogger.info("Recorded the \(name(kind)) of \(server): \(fingerprint)")
        case .withoutIdentity:
            BotLogger.warning("\(server) does not prove its identity (older server)")
        case .refused(let kind, let shown, _):
            BotLogger.error("The \(name(kind)) of \(server) has changed\(shown.isEmpty ? " (it shows none)" : ""). "
                + "Not connecting. If the change is expected, remove the lines of \(server) from \(file)")
            identityRefused = true
        case .unreadable:
            BotLogger.error("Cannot read \(file): the identity of \(server) cannot be checked. "
                + "Not connecting. Repair or remove the file, then restart the bot.")
            identityRefused = true
        case .notSaved(let reason):
            BotLogger.error("Cannot save the identity of \(server) in \(file): \(reason). "
                + "It is accepted for now, and will not be recognised after a restart.")
        }
    }

    private func applyLiveIdentityIfNeeded(old: IdentityConfig, new: IdentityConfig) {
        guard let connection, let spec, connection.isConnected() else { return }

        if old.nick != new.nick {
            connection.nick = new.nick
            let message = P7Message(withName: "wired.user.set_nick", spec: spec)
            message.addParameter(field: "wired.user.nick", value: new.nick)
            _ = connection.send(message: message)
            BotLogger.info("Updated live bot nick")
        }

        if old.status != new.status {
            connection.status = new.status
            let message = P7Message(withName: "wired.user.set_status", spec: spec)
            message.addParameter(field: "wired.user.status", value: new.status)
            _ = connection.send(message: message)
            BotLogger.info("Updated live bot status")
        }

        if old.icon != new.icon {
            connection.icon = new.icon ?? Wired.defaultUserIcon
            let message = P7Message(withName: "wired.user.set_icon", spec: spec)
            message.addParameter(
                field: "wired.user.icon",
                value: Data(base64Encoded: connection.icon, options: .ignoreUnknownCharacters)
            )
            _ = connection.send(message: message)
            BotLogger.info("Updated live bot icon")
        }
    }

    private func joinNewChannels(old: [UInt32], new: [UInt32]) {
        guard let connection, connection.isConnected() else { return }

        let oldSet = Set(old)
        for chatID in new where !oldSet.contains(chatID) {
            BotLogger.info("Joining newly configured channel \(chatID)...")
            _ = connection.joinChat(chatID: chatID)
        }
    }

    private func resolvedServerURL() -> String {
        guard config.server.useKeychainPassword else {
            return config.server.url
        }

        let service = ServerPasswordKeychain.service(for: config.server)
        let account = ServerPasswordKeychain.account(for: config.server)
        do {
            if let password = try ServerPasswordKeychain.readPassword(service: service, account: account),
               !password.isEmpty {
                return ServerPasswordKeychain.urlByInjecting(password: password, into: config.server.url)
            }
            BotLogger.warning("No Keychain password found for \(service) / \(account); connecting without a password")
        } catch {
            BotLogger.error("Cannot read Keychain password for \(service) / \(account): \(error.localizedDescription)")
        }

        return config.server.url
    }

    public func handleLogin(connection: Connection) {
        BotLogger.info("Logged in as '\(config.identity.nick)' (userID: \(connection.userID ?? 0))")
        reconnectAttempts = 0
        joinedChats = Set(config.server.channels)
        chatTopics.removeAll()
        record(BotActivity(.system, text: "Connected to \(connection.serverInfo?.serverName ?? connection.URI) as \(config.identity.nick)"))
        publish(.connected)
        loseReplies()
        // User numbers belong to a server session: after a reconnection the same number may be
        // somebody else, who must not inherit a conversation.
        // Conversations kept per account are not concerned.
        contextManager.clearSessionContexts()
        channelUsers.removeAll()
        accountLock.lock()
        accountBySession.removeAll()
        accountRequested.removeAll()
        botSessions.removeAll()
        accountsRefused = false
        accountLock.unlock()
        // Transactions are counted again from the start on a new connection.
        answersLock.lock()
        awaitedAnswers.removeAll()
        answersLock.unlock()
        for chatID in config.server.channels {
            BotLogger.info("Joining channel \(chatID)…")
            _ = connection.joinChat(chatID: chatID)
        }
        // Subscribe to board broadcasts so the server sends wired.board.post_added
        // and wired.board.thread_added to this connection.
        if let spec = self.spec {
            // The names of the public chats, for the operator.
            _ = connection.send(message: P7Message(withName: "wired.chat.get_chats", spec: spec))
            subscribedToBoards = false
            subscribeToBoardsIfNeeded()
            subscribedToEvents = false
            subscribeToEventsIfNeeded()
        }
    }

    /// Asked at login, and again if it was refused, once the account is given the privilege.
    private func subscribeToBoardsIfNeeded() {
        guard !subscribedToBoards, let connection, let spec, connection.isConnected() else { return }
        subscribedToBoards = true
        send(P7Message(withName: "wired.board.subscribe_boards", spec: spec), on: connection) { [weak self] refusal in
            if let refusal {
                self?.subscribedToBoards = false
                BotLogger.warning("Not subscribed to the boards (\(refusal)): new threads and replies will not be seen. "
                    + "The bot's account needs the \"read boards\" privilege.")
            } else {
                BotLogger.info("Subscribed to the boards")
            }
        }
    }

    /// File uploads, and the account that wrote on a board, are only known through the server's
    /// event stream, which the account must be allowed to read ("view events").
    private func subscribeToEventsIfNeeded() {
        let wanted = triggerEngine.hasEnabledTrigger(forEventType: "file_uploaded")
            || (config.boardHelp.enabled && !config.boardHelp.ignoredAccounts.isEmpty)
        guard wanted, !subscribedToEvents, let connection, let spec, connection.isConnected() else { return }
        subscribedToEvents = true
        send(P7Message(withName: "wired.event.subscribe", spec: spec), on: connection) { [weak self] refusal in
            if let refusal {
                self?.subscribedToEvents = false
                BotLogger.warning("Not subscribed to server events (\(refusal)): uploads will not be announced, nor accounts ignored on "
                    + "the boards. The bot's account needs the \"view events\" privilege.")
            } else {
                BotLogger.info("Subscribed to server events")
            }
        }
    }

    /// The bot knows what its account may do: at login, and when an administrator changes it.
    func handlePrivileges() {
        boardHelp.apply(currentBoardHelpSettings())
        boardHelp.connect()
    }

    /// The server ends a subscription along with the privilege it needs.
    func subscribeAgain(hasBoards: Bool, hasEvents: Bool) {
        if hasBoards { subscribeToBoardsIfNeeded() } else { subscribedToBoards = false }
        if hasEvents { subscribeToEventsIfNeeded() } else { subscribedToEvents = false }
    }

    /// - Parameter connection: the connection that reports the loss; a report from a connection
    ///   the bot has already replaced is ignored.
    public func handleDisconnect(of connection: Connection? = nil, error: Error?) {
        guard isRunning else { return }
        reconnectLock.lock()
        let stale = connection != nil && connection !== self.connection
        let ignored = stale || reconnectPending
        if !ignored { reconnectPending = true }
        reconnectLock.unlock()
        guard !ignored else { return }
        record(BotActivity(.system, text: "Disconnected\(error.map { ": \($0.localizedDescription)" } ?? "")"))
        DispatchQueue.main.async { [weak self] in
            self?.joinedChats.removeAll()
            self?.channelUsers.removeAll()
            self?.boardHelp.disconnect()
            self?.loseReplies()
        }
        publish(identityRefused ? .refused : .disconnected)

        let maxAttempts = config.server.maxReconnectAttempts
        if maxAttempts > 0, reconnectAttempts >= maxAttempts {
            BotLogger.error("Max reconnect attempts reached. Stopping.")
            stop()
            return
        }
        reconnectAttempts += 1
        let delay = config.server.reconnectDelay
        BotLogger.info("Reconnecting in \(Int(delay))s (attempt \(reconnectAttempts))…")
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isRunning else { return }
            self.reconnectLock.lock()
            self.reconnectPending = false
            self.reconnectLock.unlock()
            do {
                try self.connectToServer()
            } catch {
                BotLogger.error("Reconnect failed: \(error.localizedDescription)")
                self.publish(self.identityRefused ? .refused : .disconnected)
                self.handleDisconnect(error: error)
            }
        }
    }

    // MARK: - Sending messages

    /// Send a chat message with rate limiting and length truncation.
    public func sendChat(_ text: String, to chatID: UInt32) {
        guard let connection, connection.isConnected() else { return }

        let elapsed = Date().timeIntervalSince(lastResponseDate)
        let limit   = config.behavior.rateLimitSeconds

        if elapsed < limit {
            let wait = limit - elapsed
            BotLogger.debug("[\(chatID)] Rate-limited: waiting \(String(format: "%.1f", wait))s before sending")
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                self?.sendChatNow(text, to: chatID)
            }
        } else {
            sendChatNow(text, to: chatID)
        }
    }

    private func sendChatNow(_ text: String, to chatID: UInt32) {
        guard let connection, let spec, connection.isConnected() else {
            BotLogger.warning("[\(chatID)] sendChatNow: not connected — message dropped")
            return
        }

        let maxLen = config.behavior.maxResponseLength
        let parts  = Self.split(text, limit: maxLen, maxParts: config.behavior.maxResponseParts)
        if parts.count > 1 || text.count > maxLen {
            BotLogger.debug("[\(chatID)] Response of \(text.count) chars posted as \(parts.count) message(s) of at most \(maxLen)")
        }

        for body in parts {
            let msg = P7Message(withName: "wired.chat.send_say", spec: spec)
            msg.addParameter(field: "wired.chat.id", value: chatID)
            msg.addParameter(field: "wired.chat.say", value: body)
            _ = connection.send(message: msg)
            rememberOwn(body, chatID: chatID)
            record(BotActivity(.botSay, chat: chatID, nick: config.identity.nick, text: body))
            BotLogger.debug("[\(chatID)] Sent: \(body.prefix(80))\(body.count > 80 ? "…" : "")")
        }
        lastResponseDate = Date()
        lastBotPostByChannel[chatID] = Date()
        count { $0.repliesSent += 1 }
    }

    /// What the model is told about formatting. The chat shows bold, italic, strikethrough,
    /// inline code and code blocks, and nothing else.
    static func formattingRule(allowMarkdown: Bool) -> String {
        allowMarkdown
            ? "FORMATTING: You may use light Markdown where it helps: **bold**, *italic*, `inline code`, and fenced "
                + "code blocks (three backticks, each on its own line) for any code, on several lines. "
                + "No headings, no tables, no bullet lists, no Markdown links: write addresses in full."
            : "FORMATTING: Reply in plain text only: no Markdown, no lists, no headings."
    }

    /// A reply that fits the limit: when it is too long it ends at the last whole sentence that
    /// fits, or else at the last whole word followed by an ellipsis, never in the middle of a word.
    /// `text` as the messages to post: one when it fits, else up to `maxParts`, cut between
    /// paragraphs, lines or sentences when possible. A code block cut in two is closed and
    /// opened again. What is left after the last part is shortened as before.
    static func split(_ text: String, limit: Int, maxParts: Int) -> [String] {
        guard limit > 0, text.count > limit else { return [text] }
        var parts: [String] = []
        var rest = text
        // Room is kept for the fences added around a code block cut in two.
        let room = max(20, limit - 8)
        while parts.count < max(1, maxParts) - 1, rest.count > limit {
            let head = String(rest.prefix(room))
            var cut = head.endIndex
            for separator in ["\n\n", "\n", ". ", "! ", "? ", " "] {
                if let range = head.range(of: separator, options: .backwards),
                   head.distance(from: head.startIndex, to: range.upperBound) >= room / 2 {
                    cut = range.upperBound
                    break
                }
            }
            var part = String(head[..<cut])
            var next = String(rest[cut...])
            if part.components(separatedBy: "```").count % 2 == 0 {
                part = part.trimmingCharacters(in: .newlines) + "\n```"
                next = "```\n" + next
            }
            parts.append(part.trimmingCharacters(in: .whitespacesAndNewlines))
            rest = next.trimmingCharacters(in: .newlines)
        }
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(fit(rest, limit: limit)) }
        return parts
    }

    static func fit(_ text: String, limit: Int) -> String {
        guard limit > 0, text.count > limit else { return text }
        let cut = cutToFit(text, limit: limit)
        // A cut inside a code block would leave the rest of the chat line shown as code.
        return cut.components(separatedBy: "```").count % 2 == 0 ? cut + "\n```" : cut
    }

    private static func cutToFit(_ text: String, limit: Int) -> String {
        let head = String(text.prefix(limit))
        if let end = head.lastIndex(where: { ".!?".contains($0) }),
           head.distance(from: head.startIndex, to: end) >= limit / 2 {
            return String(head[...end])
        }
        let room = String(text.prefix(limit - 1))
        if let space = room.lastIndex(where: { $0 == " " || $0 == "\n" }),
           room.distance(from: room.startIndex, to: space) >= limit / 2 {
            return room[..<space].trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return room + "…"
    }

    /// Send a private message to a user, with the same rate limiting and truncation as chat.
    public func sendPrivate(_ text: String, to userID: UInt32) {
        guard let connection, connection.isConnected() else { return }

        let wait = config.behavior.rateLimitSeconds - Date().timeIntervalSince(lastResponseDate)
        if wait > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                self?.sendPrivateNow(text, to: userID)
            }
        } else {
            sendPrivateNow(text, to: userID)
        }
    }

    private func sendPrivateNow(_ text: String, to userID: UInt32) {
        guard let connection, let spec, connection.isConnected() else {
            BotLogger.warning("[private-\(userID)] not connected — message dropped")
            return
        }
        let parts = Self.split(text, limit: config.behavior.maxResponseLength, maxParts: config.behavior.maxResponseParts)
        let body  = parts.first ?? ""

        for part in parts {
            let msg = P7Message(withName: "wired.message.send_message", spec: spec)
            msg.addParameter(field: "wired.user.id", value: userID)
            msg.addParameter(field: "wired.message.message", value: part)
            _ = connection.send(message: msg)
        }
        lastResponseDate = Date()
        count { $0.repliesSent += 1 }
        record(BotActivity(.privateOut, nick: nick(ofUser: userID) ?? "User\(userID)"))
        BotLogger.debug("[private-\(userID)] Sent: \(body.prefix(80))\(body.count > 80 ? "…" : "")")
    }

    /// The nick of a user in any channel the bot has joined.
    public func nick(ofUser userID: UInt32) -> String? {
        for (_, users) in channelUsers {
            if let nick = users[userID] { return nick }
        }
        return nil
    }

    public func fireEventTrigger(_ match: EventTriggerMatch, defaultChatID: UInt32? = nil) {
        count { $0.triggersFired += 1 }
        let chatID = match.chatID ?? defaultChatID ?? config.server.channels.first ?? 1

        if match.trigger.useLLM {
            let rawPrefix = match.trigger.llmPromptPrefix ?? ""
            let prefix = rawPrefix.isEmpty ? "" : triggerEngine.format(rawPrefix, with: match.variables)
            let input = prefix.isEmpty ? match.input : "\(prefix)\n\(match.input)"
            BotLogger.debug("[\(chatID)] Event trigger '\(match.trigger.name)' matched \(match.eventType) → LLM dispatch")
            dispatchLLM(input: input, nick: match.nick, userID: 0,
                        chatID: chatID, isPrivate: false, prependNick: false)
            return
        }

        guard let template = match.trigger.response else {
            BotLogger.debug("[\(chatID)] Event trigger '\(match.trigger.name)' matched \(match.eventType) but has no action")
            return
        }

        let message = triggerEngine.format(template, with: match.variables)
        if let targetChatID = match.chatID {
            sendChat(message, to: targetChatID)
        } else {
            for channelID in config.server.channels {
                sendChat(message, to: channelID)
            }
        }
    }

    // MARK: - LLM dispatch

    /// Sends `input` to the LLM asynchronously and posts the reply to `chatID`.
    ///
    /// Context key scheme (stable, survives nick changes):
    ///   - Public channel: `"channel-<chatID>-<userID>"`
    ///   - Private DM:     `"private-<userID>"`
    public func dispatchLLM(input: String, nick: String, userID: UInt32,
                            chatID: UInt32, isPrivate: Bool, prependNick: Bool = true,
                            images: [LLMImage] = [], documents: [DocumentText] = []) {
        guard let llm = llmProvider else {
            BotLogger.warning("No LLM provider configured; ignoring message")
            return
        }

        let ctxKey   = contextKey(userID: userID, chatID: chatID, isPrivate: isPrivate)
        let ctx      = contextManager.context(for: ctxKey)
        let userTurn = prependNick ? "\(nick): \(input)" : input
        let llmCfg   = config.llm
        let behCfg   = config.behavior

        BotLogger.debug("[\(ctxKey)] dispatchLLM → nick='\(nick)' userID=\(userID) isPrivate=\(isPrivate)")
        BotLogger.debug("[\(ctxKey)] Input: \(input.prefix(120))\(input.count > 120 ? "…" : "")")

        Task {
            do {
                // ── Step 1: Summarise oldest messages if the context window is full ──
                if llmCfg.enableSummarization,
                   let toSummarize = ctx.messagesForSummarization() {
                    BotLogger.debug("[\(ctxKey)] Summarisation: calling LLM to compress \(toSummarize.count) old messages…")
                    let excerpt = toSummarize
                        .map { "\($0.role): \($0.content)" }
                        .joined(separator: "\n")
                    let summaryPrompt = [LLMMessage(
                        role: "user",
                        content: "Summarise this conversation excerpt in 2-3 sentences, " +
                                 "keeping key facts and decisions:\n\n\(excerpt)"
                    )]
                    let t0 = Date()
                    let summary = try await llm.complete(messages: summaryPrompt, config: llmCfg)
                    let elapsed = Date().timeIntervalSince(t0)
                    ctx.applySummary(summary, replacing: toSummarize.count)
                    BotLogger.debug("[\(ctxKey)] Summarisation done in \(String(format: "%.2f", elapsed))s — preview: \(summary.prefix(80))")
                } else if !llmCfg.enableSummarization {
                    BotLogger.debug("[\(ctxKey)] Summarisation disabled (enableSummarization=false)")
                }

                // ── Step 2: Thread-timeout marker ──
                let threadTimeout = behCfg.threadTimeoutSeconds
                if ctx.isNewThread(timeoutSeconds: threadTimeout) {
                    ctx.add(role: "system", content: "--- New conversation after a break ---")
                    BotLogger.debug("[\(ctxKey)] Thread gap > \(Int(threadTimeout))s — separator injected")
                } else if threadTimeout > 0 {
                    BotLogger.debug("[\(ctxKey)] Thread still active (timeout=\(Int(threadTimeout))s)")
                }
                ctx.updateLastInteraction()

                // ── Step 3: Build system prompt + channel awareness layer ──
                let system    = self.buildSystemPrompt()
                let awareness = isPrivate ? nil : self.buildChannelAwareness(chatID: chatID,
                                                                             excludingText: input)
                if let aw = awareness {
                    let lineCount = aw.components(separatedBy: "\n").count - 1 // subtract header
                    BotLogger.debug("[\(ctxKey)] Channel awareness: \(lineCount) recent message(s) injected")
                } else {
                    BotLogger.debug("[\(ctxKey)] Channel awareness: none (private=\(isPrivate) or empty buffer)")
                }

                // ── Step 4: Build message array with temporal filtering ──
                let messages = ctx.buildMessages(
                    systemPrompt: system,
                    channelAwareness: awareness,
                    userInput: userTurn,
                    userImages: images,
                    userDocuments: documents,
                    // A conversation kept on disk lives as long as the retention says.
                    maxAgeSeconds: self.contextManager.isPersistent && ctxKey.contains(ConversationContextManager.accountMarker)
                        ? self.config.memory.retentionDays * 86_400
                        : llmCfg.contextMaxAgeSeconds
                )

                // ── Step 5: Call LLM ──
                let provider = type(of: llm)
                BotLogger.debug("[\(ctxKey)] → LLM call (\(provider)) with \(messages.count) message(s)…")
                let t0    = Date()
                let reply = try await llm.complete(messages: messages, config: llmCfg)
                let elapsed = Date().timeIntervalSince(t0)
                self.count { $0.llmCalls += 1; $0.lastLLMSeconds = elapsed }

                BotLogger.debug(
                    "[\(ctxKey)] ← LLM replied in \(String(format: "%.2f", elapsed))s" +
                    " (\(reply.count) chars): \(reply.prefix(100))\(reply.count > 100 ? "…" : "")"
                )
                ctx.add(role: "user", content: userTurn)
                ctx.recordAssistantResponse(reply)
                self.contextManager.save()
                await MainActor.run {
                    if isPrivate {
                        self.sendPrivate(reply, to: userID)
                    } else {
                        self.sendChat(reply, to: chatID)
                    }
                }

            } catch {
                BotLogger.error("[\(ctxKey)] LLM error: \(error.localizedDescription)")
                self.count {
                    $0.llmCalls += 1
                    $0.llmErrors += 1
                    $0.lastError = error.localizedDescription
                    $0.lastErrorDate = Date()
                }
                self.record(BotActivity(.error, chat: isPrivate ? nil : chatID,
                                        text: "The model did not answer \(nick): \(error.localizedDescription)"))
            }
        }
    }

    /// Who the bot is and what it knows, in the owner's words: the part of the prompt that is the
    /// same wherever the bot speaks.
    func identityPrompt() -> String {
        let id  = config.identity
        let llm = config.llm
        let serverName = connection?.serverInfo?.serverName ?? ""

        // ── Identity preamble ──────────────────────────────────────────────────
        let preamble: String
        if let custom = id.identityPreamble, !custom.isEmpty {
            // User-defined preamble: substitute placeholders
            let vars: [String: String] = [
                "nick": id.nick, "model": llm.model, "provider": llm.provider,
                "status": id.status, "server": serverName
            ]
            preamble = vars.reduce(custom) { result, pair in
                result.replacingOccurrences(of: "{\(pair.key)}", with: pair.value)
            }
        } else {
            // Auto-generated preamble
            var lines: [String] = []
            lines.append("You are \(id.nick), an AI chatbot connected to a Wired chat server.")
            if !serverName.isEmpty { lines.append("Server: \(serverName)") }
            lines.append("Your nick: \(id.nick)")
            if !id.status.isEmpty { lines.append("Your status: \(id.status)") }
            lines.append("You are powered by \(llm.model) (\(llm.provider)).")
            lines.append("""
                Your capabilities:
                - Chat with users on public channels and in private messages
                - Monitor board threads and announce or summarise new posts
                - Respond to commands such as !ping, !help, !ask, !tldr
                - Maintain conversation context across multiple messages
                """)
            lines.append("""
                Self-awareness rules (always follow these):
                - You KNOW you are an AI bot. Never deny or be uncertain about your nature.
                - Always answer questions about yourself accurately (your name, purpose, model).
                - When asked how you feel, you may answer creatively but always acknowledge \
                you are an AI without human emotions.
                """)
            preamble = lines.joined(separator: "\n")
        }

        // ── User-defined system prompt (personality, tone, extra instructions) ──
        var parts = [preamble]
        if !llm.systemPrompt.isEmpty { parts.append(llm.systemPrompt) }
        return parts.joined(separator: "\n")
    }

    private func buildSystemPrompt() -> String {
        let beh = config.behavior
        var parts = [identityPrompt()]
        // Chat context uses "nick: message" format so the LLM knows who is speaking.
        // Explicitly forbid it from echoing that format back in responses.
        parts.append("IMPORTANT: Never start your responses with a nick prefix like \"Name:\" or \"Name: \". Reply directly without any name prefix.")
        // The model cannot guess the limit of the chat: without it a long answer was cut mid-sentence.
        if beh.maxResponseLength > 0 {
            let count = max(1, beh.maxResponseParts)
            parts.append(count > 1
                ? "IMPORTANT: Your reply is posted as chat messages of at most \(beh.maxResponseLength) characters each, "
                    + "\(count) at most (\(beh.maxResponseLength * count) characters in all); anything longer is cut off. "
                    + "Keep to one short message when that is enough, and give a complete answer within the limit."
                : "IMPORTANT: Your reply is posted as one chat message of at most \(beh.maxResponseLength) characters; "
                    + "anything longer is cut off. Give a complete answer within that length.")
        }
        parts.append(Self.formattingRule(allowMarkdown: beh.allowMarkdown))
        if beh.respondInUserLanguage {
            parts.append(
                "IMPORTANT: Always reply in the exact same language the user writes in. " +
                "Detect it from each message and never switch languages unless the user does."
            )
        }
        BotLogger.debug("[prompt] respondInUserLanguage=\(beh.respondInUserLanguage)")
        return parts.joined(separator: "\n")
    }

    /// Records a board thread or reply so the bot can discuss it in subsequent
    /// chat conversations. Call this for every board event that was announced.
    public func recordBoardActivity(nick: String, subject: String, text: String) {
        let entry = BoardEntry(nick: nick, subject: subject, text: text, date: Date())
        let maxAge = config.llm.contextMaxAgeSeconds > 0 ? config.llm.contextMaxAgeSeconds : 3600
        let cutoff = Date().addingTimeInterval(-maxAge)
        for chatID in config.server.channels {
            var entries = (boardContextByChannel[chatID] ?? [])
                .filter { $0.date > cutoff }
            entries.append(entry)
            boardContextByChannel[chatID] = entries
        }
    }

    /// What the model is told about the chat it answers in: where it is, who is there, and what
    /// was just said, its own lines included.
    private func buildChannelAwareness(chatID: UInt32, excludingText: String) -> String? {
        let me = config.identity.nick
        var parts: [String] = []

        var place = ["You are in the chat \"\(name(ofChat: chatID))\""]
        if let server = connection?.serverInfo?.serverName, !server.isEmpty { place[0] += " on the server \"\(server)\"" }
        place[0] += "."
        if let topic = topic(ofChat: chatID), !topic.isEmpty { place.append("Topic of the chat: \(topic)") }
        let others = (channelUsers[chatID] ?? [:]).values.filter { $0 != me }.sorted()
        place.append(others.isEmpty ? "Nobody else is present." : "Present with you: \(others.joined(separator: ", ")).")
        let now = DateFormatter()
        now.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        place.append("It is \(now.string(from: Date())).")
        parts.append(place.joined(separator: "\n"))

        // Recent chat messages, without the one being answered
        var lines = channelMessageBuffer[chatID] ?? []
        if let last = lines.lastIndex(where: { $0.nick != me && excludingText.hasSuffix($0.text) }) {
            lines.remove(at: last)
        }
        if !lines.isEmpty {
            let log = lines.suffix(12)
                .map { $0.nick == me ? "[\(me) = you] \($0.text)" : "[\($0.nick)] \($0.text)" }
                .joined(separator: "\n")
            parts.append("""
                What was just said in this chat, oldest first:
                \(log)
                The lines marked "= you" are yours: you said them, whether or not you remember writing them. \
                Stand by them and stay consistent with them; a message that follows one of them is most likely \
                an answer to it. Use this to follow the talk; do not repeat or summarise it.
                """)
            if let last = lines.last, last.nick == me {
                parts.append("""
                    Your last line in this chat was: "\(last.text)"
                    The message to answer comes right after it, so read it as a reply to that line, \
                    not to an older conversation with the same person.
                    """)
            }
            parts.append("Earlier turns of this conversation may be hours or days old. "
                + "What was just said in the chat comes first when the two differ.")
        }

        // Recent board threads — lets users ask follow-up questions about them
        let maxAge = config.llm.contextMaxAgeSeconds > 0 ? config.llm.contextMaxAgeSeconds : 3600
        let cutoff = Date().addingTimeInterval(-maxAge)
        if let entries = boardContextByChannel[chatID] {
            let recent = entries.filter { $0.date > cutoff }
            if !recent.isEmpty {
                let boardLog = recent.map { e -> String in
                    var line = "Thread by \(e.nick): \"\(e.subject)\""
                    if !e.text.isEmpty { line += "\nContent: \(e.text)" }
                    return line
                }.joined(separator: "\n---\n")
                parts.append("Recently announced board threads (user may ask follow-up questions about these):\n\(boardLog)")
            }
        }

        return parts.joined(separator: "\n\n")
    }

    // MARK: - User tracking

    public func setNick(_ nick: String, forUser userID: UInt32, in chatID: UInt32) {
        if channelUsers[chatID] == nil { channelUsers[chatID] = [:] }
        channelUsers[chatID]?[userID] = nick
        markStatusDirty()
        requestAccount(ofUser: userID)
    }

    public func removeUser(_ userID: UInt32, from chatID: UInt32) {
        channelUsers[chatID]?.removeValue(forKey: userID)
        markStatusDirty()
        // The conversation ends with the presence: the server gives the number to the next comer.
        // (A conversation kept per account has no number in its key and is left alone.)
        contextManager.clearContext(for: "channel-\(chatID)-\(userID)")
        if nick(ofUser: userID) == nil {
            contextManager.clearContext(for: "private-\(userID)")
            accountLock.lock()
            accountBySession.removeValue(forKey: userID)
            accountRequested.remove(userID)
            botSessions.remove(userID)
            accountLock.unlock()
        }
    }

    public func nick(ofUser userID: UInt32, in chatID: UInt32) -> String? {
        channelUsers[chatID]?[userID]
    }

    // MARK: - Spontaneous interjection

    /// Passively records every visible message in a channel.
    /// Every `spontaneousCheckInterval` messages (and once the cooldown has elapsed),
    /// asks the LLM whether it wants to interject naturally into the conversation.
    public func trackMessage(nick: String, text: String, chatID: UInt32) {
        let cfg = config.behavior

        // The chat is remembered whatever the settings: it is what lets the bot follow a talk.
        remember(nick: nick, text: text, chatID: chatID)
        guard cfg.spontaneousReply else { return }
        let buf = channelMessageBuffer[chatID] ?? []

        // Increment per-channel counter
        let count = (channelMessageCount[chatID] ?? 0) + 1
        channelMessageCount[chatID] = count
        BotLogger.debug("[\(chatID)] Passive buffer: \(buf.count)/\(maxPassiveBufferSize) msgs, counter=\(count)/\(cfg.spontaneousCheckInterval)")

        // Only check every N messages
        guard count % cfg.spontaneousCheckInterval == 0 else { return }

        // Respect per-channel cooldown
        let lastDate    = lastSpontaneousDate[chatID] ?? .distantPast
        let sinceLastS  = Date().timeIntervalSince(lastDate)
        let cooldown    = cfg.spontaneousCooldownSeconds
        guard sinceLastS >= cooldown else {
            BotLogger.debug("[\(chatID)] Spontaneous: cooldown active (\(String(format: "%.0f", sinceLastS))s / \(Int(cooldown))s)")
            return
        }

        BotLogger.debug("[\(chatID)] Spontaneous: check triggered (every \(cfg.spontaneousCheckInterval) msgs, cooldown OK)")
        checkSpontaneousInterjection(chatID: chatID, buffer: buf)
    }

    /// Sends the recent channel log to the LLM with a meta-prompt asking whether
    /// it should join the conversation. Expects "RESPOND: <msg>" or "SILENT".
    private func checkSpontaneousInterjection(chatID: UInt32,
                                              buffer: [(nick: String, text: String)]) {
        guard let llm = llmProvider else { return }

        let botNick = config.identity.nick
        let chatLog = buffer.map { "[\($0.nick)] \($0.text)" }.joined(separator: "\n")

        let metaPrompt = """
        You are \(botNick), observing a public chat. Read the recent messages below \
        and decide if you have something genuinely useful, interesting, or fun to contribute.

        Reply with exactly one of:
        - RESPOND: <your message>
        - SILENT

        Only interject if you can add real value. Stay quiet if the conversation \
        doesn't need you or if you have nothing meaningful to say.

        Recent chat:
        \(chatLog)
        """

        let messages = [LLMMessage(role: "user", content: metaPrompt)]

        Task {
            do {
                BotLogger.debug("[\(chatID)] Spontaneous: → LLM decision call (\(buffer.count) msgs in log)…")
                let t0    = Date()
                let reply = try await llm.complete(messages: messages, config: self.config.llm)
                let elapsed = Date().timeIntervalSince(t0)
                let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)

                BotLogger.debug("[\(chatID)] Spontaneous: ← LLM answered in \(String(format: "%.2f", elapsed))s — \(trimmed.prefix(60))")

                guard trimmed.uppercased().hasPrefix("RESPOND:") else {
                    BotLogger.debug("[\(chatID)] Spontaneous: SILENT — bot chose not to interject")
                    return
                }

                let text = String(trimmed.dropFirst("RESPOND:".count))
                    .trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else {
                    BotLogger.debug("[\(chatID)] Spontaneous: RESPOND prefix found but message was empty — ignored")
                    return
                }

                BotLogger.debug("[\(chatID)] Spontaneous: RESPOND — interjecting: \(text.prefix(80))")
                await MainActor.run {
                    self.lastSpontaneousDate[chatID] = Date()
                    self.sendChat(text, to: chatID)
                }
                // Record so future context is aware of what the bot said
                let ctx = self.contextManager.context(for: "channel-\(chatID)")
                ctx.recordAssistantResponse(text)
            } catch {
                BotLogger.error("[\(chatID)] Spontaneous LLM check error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Filtering helpers

    /// Returns true if the bot posted in `chatID` within `threadTimeoutSeconds`.
    /// Used to keep a channel conversation open after a bot-initiated message.
    private func remember(nick: String, text: String, chatID: UInt32) {
        var buf = channelMessageBuffer[chatID] ?? []
        buf.append((nick: nick, text: text))
        if buf.count > maxPassiveBufferSize { buf.removeFirst() }
        channelMessageBuffer[chatID] = buf
    }

    /// What the bot posted itself, replies, triggers and the operator's words alike: without it
    /// the bot could not answer "what did you just say?".
    func rememberOwn(_ text: String, chatID: UInt32) {
        remember(nick: config.identity.nick, text: text, chatID: chatID)
    }

    /// True for a while after the operator spoke under the bot's name: whoever answers is
    /// answering the bot, mention or not.
    public func hasOperatorRecentlyPosted(in chatID: UInt32) -> Bool {
        guard let last = lastOperatorPostByChannel[chatID] else { return false }
        let timeout = config.behavior.threadTimeoutSeconds
        return timeout > 0 && Date().timeIntervalSince(last) < timeout
    }

    public func hasBotRecentlyPosted(in chatID: UInt32) -> Bool {
        guard let last = lastBotPostByChannel[chatID] else { return false }
        let timeout = config.behavior.threadTimeoutSeconds
        return timeout > 0 && Date().timeIntervalSince(last) < timeout
    }

    public func hasActiveConversation(userID: UInt32, chatID: UInt32) -> Bool {
        let key = contextKey(userID: userID, chatID: chatID, isPrivate: false)
        return contextManager.hasActiveConversation(for: key,
                                                    timeoutSeconds: config.behavior.threadTimeoutSeconds)
    }

    public func isMentioned(in text: String) -> Bool {
        let lower   = text.lowercased()
        let botNick = config.identity.nick.lowercased()
        if lower.contains(botNick) { return true }
        return config.behavior.mentionKeywords.contains { lower.contains($0.lowercased()) }
    }

    public func shouldIgnore(nick: String) -> Bool {
        if nick == config.identity.nick, config.behavior.ignoreOwnMessages { return true }
        return config.behavior.ignoredNicks.contains(nick)
    }
}

// MARK: - ClientInfoDelegate

extension BotController: ClientInfoDelegate {
    public func clientInfoApplicationName(for connection: Connection) -> String? { applicationInfo.name }
    public func clientInfoApplicationVersion(for connection: Connection) -> String? { applicationInfo.version }
    public func clientInfoApplicationBuild(for connection: Connection) -> String? { applicationInfo.build }
}
