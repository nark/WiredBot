// WiredBot — BotController.swift
// Core coordinator: manages the Wired connection, event handlers, LLM calls,
// rate limiting, reconnection, and user tracking.
// Designed to be observable from SwiftUI (all state mutations on main queue).

import Foundation
import WiredSwift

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
    private var connection: Connection?
    private var spec: P7Spec?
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
    private let accountLock = NSLock()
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
    private let applicationInfo = WiredApplicationInfo.current().overriding(name: "WiredBot")

    private let identityStore: ServerIdentityStore?

    // MARK: - Init

    /// - Parameter identityStore: where server identities are remembered; without it any
    ///   server identity is accepted.
    /// - Parameter conversationStoreURL: where conversations are written when
    ///   `memory.persist` is on; without it they are never written.
    public init(config: BotConfig, identityStore: ServerIdentityStore? = nil, conversationStoreURL: URL? = nil,
                statusURL: URL? = nil) {
        self.config         = config
        self.statusURL      = statusURL
        self.identityStore  = identityStore
        self.conversationStoreURL = conversationStoreURL
        self.triggerEngine  = TriggerEngine(triggers: config.triggers)
        self.contextManager = Self.makeContextManager(config: config, storeURL: conversationStoreURL)
        self.llmProvider    = LLMProviderFactory.create(from: config.llm)
        super.init()
        self.eventDispatcher = EventDispatcher(bot: self)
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
        guard config.memory.byAccount, let connection, let spec, connection.isConnected() else { return }
        accountLock.lock()
        let wanted = accountBySession[userID] == nil && !accountRequested.contains(userID)
        if wanted { accountRequested.insert(userID) }
        accountLock.unlock()
        guard wanted else { return }
        let message = P7Message(withName: "wired.user.get_info", spec: spec)
        message.addParameter(field: "wired.user.id", value: userID)
        _ = connection.send(message: message)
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
        if let statusURL { try? FileManager.default.removeItem(at: statusURL) }
    }

    /// Writes the state of the bot beside its configuration, when a status file was asked for.
    private func publish(_ state: BotStatus.State) {
        guard let statusURL else { return }
        statusLock.lock()
        defer { statusLock.unlock() }
        let url = config.server.url
        let parsed = Url(withString: url)
        let server = "\(parsed.hostname):\(parsed.port)"
        BotStatus(pid: getpid(), state: state, server: server, nick: config.identity.nick, since: Date())
            .write(to: statusURL)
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
        let store = identityStore
        let server = "\(url.hostname):\(url.port)"
        conn.serverTrustHandler = { [unowned self] fingerprint, _, _ in
            guard let store else {
                BotLogger.warning("Server identity not checked: no identity file configured")
                return true
            }
            switch store.decide(fingerprint: fingerprint, host: url.hostname, port: url.port) {
            case .known:
                return true
            case .recorded:
                BotLogger.info("Recorded the identity of \(server): \(fingerprint)")
                return true
            case .withoutIdentity:
                BotLogger.warning("\(server) does not prove its identity (older server)")
                return true
            case .refused:
                BotLogger.error("The identity of \(server) has changed\(fingerprint.isEmpty ? " (it shows none)" : ""). "
                    + "Not connecting. If the change is expected, remove \(server) from \(store.fileURL.path)")
                self.identityRefused = true
                return false
            }
        }

        conn.postQuantumTrustHandler = { [unowned self] fingerprint in
            guard let store else { return true }
            switch store.decidePostQuantum(fingerprint: fingerprint, host: url.hostname, port: url.port) {
            case .known, .withoutIdentity:
                return true
            case .recorded:
                BotLogger.info("Recorded the post-quantum identity of \(server): \(fingerprint ?? "")")
                return true
            case .refused:
                BotLogger.error("The post-quantum identity of \(server) has changed\(fingerprint == nil ? " (it shows none)" : ""). "
                    + "Not connecting. If the change is expected, remove \(server)#pq from \(store.fileURL.path)")
                self.identityRefused = true
                return false
            }
        }

        BotLogger.info("Connecting to \(url.urlString())…")
        publish(.connecting)
        try conn.connect(withUrl: url)
        BotLogger.info("Key exchange with \(server): \(conn.usesPostQuantumKeyExchange ? "hybrid (P-521 + ML-KEM-768)" : "classical (P-521)")")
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
        publish(.connected)
        reconnectAttempts = 0
        // User numbers belong to a server session: after a reconnection the same number may be
        // somebody else, who must not inherit a conversation.
        // Conversations kept per account are not concerned.
        contextManager.clearSessionContexts()
        channelUsers.removeAll()
        accountLock.lock()
        accountBySession.removeAll()
        accountRequested.removeAll()
        accountLock.unlock()
        for chatID in config.server.channels {
            BotLogger.info("Joining channel \(chatID)…")
            _ = connection.joinChat(chatID: chatID)
        }
        // Subscribe to board broadcasts so the server sends wired.board.post_added
        // and wired.board.thread_added to this connection.
        if let spec = self.spec {
            let sub = P7Message(withName: "wired.board.subscribe_boards", spec: spec)
            _ = connection.send(message: sub)
            BotLogger.info("Subscribed to board broadcasts")

            // File uploads are only known through the server's event stream, which the
            // account must be allowed to read ("view events" privilege).
            if triggerEngine.hasEnabledTrigger(forEventType: "file_uploaded") {
                _ = connection.send(message: P7Message(withName: "wired.event.subscribe", spec: spec))
                BotLogger.info("Asked for server events, to announce uploads (the account needs the \"view events\" privilege)")
            }
        }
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

        let maxLen   = config.behavior.maxResponseLength
        let truncated = text.count > maxLen
        let body     = Self.fit(text, limit: maxLen)
        if truncated {
            BotLogger.debug("[\(chatID)] Response truncated: \(text.count) → \(body.count) chars (maxResponseLength=\(maxLen))")
        }

        let msg = P7Message(withName: "wired.chat.send_say", spec: spec)
        msg.addParameter(field: "wired.chat.id", value: chatID)
        msg.addParameter(field: "wired.chat.say", value: body)
        _ = connection.send(message: msg)
        lastResponseDate = Date()
        lastBotPostByChannel[chatID] = Date()
        BotLogger.debug("[\(chatID)] Sent: \(body.prefix(80))\(body.count > 80 ? "…" : "")")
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
        let maxLen = config.behavior.maxResponseLength
        let body   = Self.fit(text, limit: maxLen)

        let msg = P7Message(withName: "wired.message.send_message", spec: spec)
        msg.addParameter(field: "wired.user.id", value: userID)
        msg.addParameter(field: "wired.message.message", value: body)
        _ = connection.send(message: msg)
        lastResponseDate = Date()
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
                            chatID: UInt32, isPrivate: Bool, prependNick: Bool = true) {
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
            }
        }
    }

    private func buildSystemPrompt() -> String {
        let id  = config.identity
        let llm = config.llm
        let beh = config.behavior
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
        // Chat context uses "nick: message" format so the LLM knows who is speaking.
        // Explicitly forbid it from echoing that format back in responses.
        parts.append("IMPORTANT: Never start your responses with a nick prefix like \"Name:\" or \"Name: \". Reply directly without any name prefix.")
        // The model cannot guess the limit of the chat: without it a long answer was cut mid-sentence.
        if beh.maxResponseLength > 0 {
            parts.append("IMPORTANT: Your reply is posted as one chat message of at most \(beh.maxResponseLength) characters; "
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

    /// Builds the recent channel log as a system-level awareness snippet.
    /// Excludes the triggering message itself to avoid duplication.
    private func buildChannelAwareness(chatID: UInt32, excludingText: String) -> String? {
        var parts: [String] = []

        // Recent chat messages
        if let buf = channelMessageBuffer[chatID], buf.count > 1 {
            let log = buf.dropLast()
                .suffix(10)
                .map { "[\($0.nick)] \($0.text)" }
                .joined(separator: "\n")
            parts.append("Recent channel activity (context only — do not repeat or summarise this):\n\(log)")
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

        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    // MARK: - User tracking

    public func setNick(_ nick: String, forUser userID: UInt32, in chatID: UInt32) {
        if channelUsers[chatID] == nil { channelUsers[chatID] = [:] }
        channelUsers[chatID]?[userID] = nick
        requestAccount(ofUser: userID)
    }

    public func removeUser(_ userID: UInt32, from chatID: UInt32) {
        channelUsers[chatID]?.removeValue(forKey: userID)
        // The conversation ends with the presence: the server gives the number to the next comer.
        // (A conversation kept per account has no number in its key and is left alone.)
        contextManager.clearContext(for: "channel-\(chatID)-\(userID)")
        if nick(ofUser: userID) == nil {
            contextManager.clearContext(for: "private-\(userID)")
            accountLock.lock()
            accountBySession.removeValue(forKey: userID)
            accountRequested.remove(userID)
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
        guard cfg.spontaneousReply else { return }

        // Accumulate in rolling buffer
        var buf = channelMessageBuffer[chatID] ?? []
        buf.append((nick: nick, text: text))
        if buf.count > maxPassiveBufferSize { buf.removeFirst() }
        channelMessageBuffer[chatID] = buf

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
