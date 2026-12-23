// WiredBot — BotConfig.swift
// Codable configuration models for the Wired chatbot daemon.

import Foundation

// MARK: - Root

public struct BotConfig: Codable, Equatable {
    public var server: ServerConfig
    public var identity: IdentityConfig
    public var llm: LLMConfig
    public var behavior: BehaviorConfig
    public var memory: MemoryConfig
    public var boardHelp: BoardHelpConfig
    public var triggers: [TriggerConfig]
    public var daemon: DaemonConfig

    public init() {
        server   = ServerConfig()
        identity = IdentityConfig()
        llm      = LLMConfig()
        behavior = BehaviorConfig()
        memory   = MemoryConfig()
        boardHelp = BoardHelpConfig()
        triggers = TriggerConfig.defaults
        daemon   = DaemonConfig()
    }

    enum CodingKeys: String, CodingKey {
        case server, identity, llm, behavior, memory, boardHelp, triggers, daemon
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        server   = try c.decodeIfPresent(ServerConfig.self, forKey: .server)   ?? ServerConfig()
        identity = try c.decodeIfPresent(IdentityConfig.self, forKey: .identity) ?? IdentityConfig()
        llm      = try c.decodeIfPresent(LLMConfig.self, forKey: .llm)      ?? LLMConfig()
        behavior = try c.decodeIfPresent(BehaviorConfig.self, forKey: .behavior) ?? BehaviorConfig()
        memory   = try c.decodeIfPresent(MemoryConfig.self, forKey: .memory)   ?? MemoryConfig()
        boardHelp = try c.decodeIfPresent(BoardHelpConfig.self, forKey: .boardHelp) ?? BoardHelpConfig()
        daemon   = try c.decodeIfPresent(DaemonConfig.self, forKey: .daemon)   ?? DaemonConfig()

        var decodedTriggers = try c.decodeIfPresent([TriggerConfig].self, forKey: .triggers)
            ?? TriggerConfig.defaults
        if let legacyBehavior = try? c.decodeIfPresent(LegacyBehaviorTriggerConfig.self, forKey: .behavior) {
            legacyBehavior.apply(to: &decodedTriggers)
        }
        triggers = decodedTriggers
    }
}

// MARK: - Server

public struct ServerConfig: Codable, Equatable {
    /// Full Wired URL, e.g. "wired://bot:password@localhost:4871"
    public var url: String = "wired://guest@localhost:4871"
    /// macOS only: read the Wired server password from Keychain instead of the URL.
    public var useKeychainPassword: Bool = false
    /// Generic password service used for Keychain lookup.
    public var keychainService: String?
    /// Generic password account used for Keychain lookup. nil = derived from URL.
    public var keychainAccount: String?
    /// Chat channel IDs to join after login (1 = public chat)
    public var channels: [UInt32] = [1]
    /// Seconds to wait before reconnecting
    public var reconnectDelay: Double = 30.0
    /// 0 = unlimited reconnect attempts
    public var maxReconnectAttempts: Int = 0
    /// Path to wired.xml protocol spec (nil = auto-detect)
    public var specPath: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case url, useKeychainPassword, keychainService, keychainAccount
        case channels, reconnectDelay, maxReconnectAttempts, specPath
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(useKeychainPassword, forKey: .useKeychainPassword)
        try c.encode(keychainService, forKey: .keychainService)
        try c.encode(keychainAccount, forKey: .keychainAccount)
        try c.encode(channels, forKey: .channels)
        try c.encode(reconnectDelay, forKey: .reconnectDelay)
        try c.encode(maxReconnectAttempts, forKey: .maxReconnectAttempts)
        try c.encode(specPath, forKey: .specPath)   // null when nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url                 = try c.decodeIfPresent(String.self, forKey: .url)                 ?? "wired://guest@localhost:4871"
        useKeychainPassword = try c.decodeIfPresent(Bool.self, forKey: .useKeychainPassword)   ?? false
        keychainService     = try c.decodeIfPresent(String.self, forKey: .keychainService)
        keychainAccount     = try c.decodeIfPresent(String.self, forKey: .keychainAccount)
        channels            = try c.decodeIfPresent([UInt32].self, forKey: .channels)            ?? [1]
        reconnectDelay      = try c.decodeIfPresent(Double.self, forKey: .reconnectDelay)      ?? 30.0
        maxReconnectAttempts = try c.decodeIfPresent(Int.self, forKey: .maxReconnectAttempts) ?? 0
        specPath            = try c.decodeIfPresent(String.self, forKey: .specPath)
    }
}

// MARK: - Identity

public struct IdentityConfig: Codable, Equatable {
    public var nick: String  = "WiredBot"
    public var status: String  = "Powered by AI"
    /// Base64-encoded icon data (same format Wired uses). nil = default icon.
    public var icon: String?
    /// Custom identity preamble injected at the very start of every system prompt,
    /// before the user's `llm.systemPrompt`. Supports {nick}, {model}, {provider},
    /// {status}, {server} placeholders.
    /// nil = use the auto-generated preamble (name, server, capabilities,
    /// self-awareness rules).
    public var identityPreamble: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        // `idleTimeout`, which older files carry, never did anything: it is read past and no
        // longer written.
        case nick, status, icon, identityPreamble
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nick, forKey: .nick)
        try c.encode(status, forKey: .status)
        try c.encode(icon, forKey: .icon)             // null when nil
        try c.encode(identityPreamble, forKey: .identityPreamble) // null when nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nick             = try c.decodeIfPresent(String.self, forKey: .nick)             ?? "WiredBot"
        status           = try c.decodeIfPresent(String.self, forKey: .status)           ?? "Powered by AI"
        icon             = try c.decodeIfPresent(String.self, forKey: .icon)
        identityPreamble = try c.decodeIfPresent(String.self, forKey: .identityPreamble)
    }
}

// MARK: - LLM

public struct LLMConfig: Codable, Equatable {
    /// "ollama" | "openai" | "anthropic"
    public var provider: String  = "ollama"
    /// Base URL for the API (Ollama: http://localhost:11434, OpenAI: https://api.openai.com)
    public var endpoint: String  = "http://localhost:11434"
    /// API key (required for openai / anthropic, optional for Ollama)
    public var apiKey: String?
    /// Model name, e.g. "llama3", "gpt-4o", "claude-sonnet-4-6"
    public var model: String  = "llama3"
    /// Additional personality/tone instructions appended after the auto-generated
    /// identity preamble. The preamble already covers name, server, model and
    /// self-awareness rules — use this for tone, language style, or domain focus.
    public var systemPrompt: String  = "Be helpful, concise and friendly. Keep responses under 300 characters when possible."
    public var temperature: Double  = 0.7
    public var maxTokens: Int     = 512
    /// Number of previous messages to keep per conversation context
    public var contextMessages: Int   = 10
    /// HTTP request timeout in seconds
    public var timeoutSeconds: Double = 30.0
    /// Messages older than this (seconds) are excluded from context. 0 = no expiry.
    public var contextMaxAgeSeconds: Double = 7200.0
    /// When true, the oldest half of the context is summarised via LLM instead of
    /// being silently dropped. Requires an extra LLM call when the context is full.
    public var enableSummarization: Bool = false
    /// The model can look at images: those sent in chat or in private are shown to it.
    /// Off by default, since a model that cannot refuses the whole request.
    public var vision: Bool = false
    /// The model is given the text of PDF and text files sent in chat or in private.
    /// Off by default: the text leaves for the model's provider.
    public var documents: Bool = false

    public init() {}

    enum CodingKeys: String, CodingKey {
        case provider, endpoint, apiKey, model, systemPrompt, temperature, maxTokens
        case contextMessages, timeoutSeconds, contextMaxAgeSeconds, enableSummarization, vision, documents
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(endpoint, forKey: .endpoint)
        try c.encode(apiKey, forKey: .apiKey)    // null when nil
        try c.encode(model, forKey: .model)
        try c.encode(systemPrompt, forKey: .systemPrompt)
        try c.encode(temperature, forKey: .temperature)
        try c.encode(maxTokens, forKey: .maxTokens)
        try c.encode(contextMessages, forKey: .contextMessages)
        try c.encode(timeoutSeconds, forKey: .timeoutSeconds)
        try c.encode(contextMaxAgeSeconds, forKey: .contextMaxAgeSeconds)
        try c.encode(enableSummarization, forKey: .enableSummarization)
        try c.encode(vision, forKey: .vision)
        try c.encode(documents, forKey: .documents)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider             = try c.decodeIfPresent(String.self, forKey: .provider)             ?? "ollama"
        endpoint             = try c.decodeIfPresent(String.self, forKey: .endpoint)             ?? "http://localhost:11434"
        apiKey               = try c.decodeIfPresent(String.self, forKey: .apiKey)
        model                = try c.decodeIfPresent(String.self, forKey: .model)                ?? "llama3"
        systemPrompt         = try c.decodeIfPresent(String.self, forKey: .systemPrompt)         ?? "Be helpful, concise and friendly. Keep responses under 300 characters when possible."
        temperature          = try c.decodeIfPresent(Double.self, forKey: .temperature)          ?? 0.7
        maxTokens            = try c.decodeIfPresent(Int.self, forKey: .maxTokens)            ?? 512
        contextMessages      = try c.decodeIfPresent(Int.self, forKey: .contextMessages)      ?? 10
        timeoutSeconds       = try c.decodeIfPresent(Double.self, forKey: .timeoutSeconds)       ?? 30.0
        contextMaxAgeSeconds = try c.decodeIfPresent(Double.self, forKey: .contextMaxAgeSeconds) ?? 7200.0
        enableSummarization  = try c.decodeIfPresent(Bool.self, forKey: .enableSummarization)  ?? false
        vision               = try c.decodeIfPresent(Bool.self, forKey: .vision)               ?? false
        documents            = try c.decodeIfPresent(Bool.self, forKey: .documents)            ?? false
    }
}

// MARK: - Behavior

public struct BehaviorConfig: Codable, Equatable {
    /// Respond when the bot's nick (or mentionKeywords) appears in a message
    public var respondToMentions: Bool     = true
    /// Respond to every public message (ignores mention check)
    public var respondToAll: Bool     = false
    /// Respond to private messages
    public var respondToPrivateMessages: Bool     = true
    /// Continue responding to a user who already has an active conversation with
    /// the bot (within threadTimeoutSeconds), even without a new mention.
    public var respondToConversation: Bool     = false
    /// After the bot posts a message in a channel, respond to anyone in that
    /// channel (within threadTimeoutSeconds) without requiring an explicit mention.
    /// Useful for following up on board announcements naturally.
    public var respondAfterBotPost: Bool     = false

    public var greetOnJoin: Bool   = true
    public var greetMessage: String = "Welcome, {nick}!"
    public var farewellOnLeave: Bool   = false
    public var farewellMessage: String = "Goodbye, {nick}!"

    public var announceFileUploads: Bool   = false
    public var announceFileMessage: String = "{nick} uploaded: {filename}"

    /// Minimum seconds between bot responses (rate limiting)
    public var rateLimitSeconds: Double = 2.0
    /// The longest chat message the bot posts (in characters)
    public var maxResponseLength: Int    = 500
    /// A longer reply is posted as up to this many messages; beyond that it is cut.
    public var maxResponseParts: Int     = 3
    /// Ignore messages sent by the bot itself
    public var ignoreOwnMessages: Bool   = true
    /// Nicks that will never receive a bot response
    public var ignoredNicks: [String] = []
    /// Additional words/phrases treated as a mention of the bot
    public var mentionKeywords: [String] = []

    // MARK: Thread detection
    /// Seconds of silence after which the bot considers a new conversation has
    /// started and injects a separator marker into the context. 0 = disabled.
    public var threadTimeoutSeconds: Double = 300.0

    // MARK: Language
    /// When true, the bot detects the language of each user message and always
    /// replies in the same language. The instruction is injected into the system
    /// prompt so the LLM handles detection natively.
    public var respondInUserLanguage: Bool = true
    /// Lets the model format its replies with light Markdown (bold, italic, `code`, code blocks).
    /// Off by default: a client that does not render it shows the raw marks.
    public var allowMarkdown: Bool = false

    // MARK: Spontaneous interjection
    /// Allow the bot to join conversations without being explicitly mentioned.
    /// The LLM decides whether to respond by replying "RESPOND: <msg>" or "SILENT".
    public var spontaneousReply: Bool = false
    /// Check for an interjection opportunity every N messages per channel.
    public var spontaneousCheckInterval: Int = 5
    /// Minimum seconds between two spontaneous replies in the same channel.
    public var spontaneousCooldownSeconds: Double = 120.0

    public init() {}

    enum CodingKeys: String, CodingKey {
        case respondToMentions, respondToAll, respondToPrivateMessages
        case respondToConversation, respondAfterBotPost
        case greetOnJoin, greetMessage, farewellOnLeave, farewellMessage
        case announceFileUploads, announceFileMessage
        case rateLimitSeconds, maxResponseLength, maxResponseParts, ignoreOwnMessages
        case ignoredNicks, mentionKeywords, threadTimeoutSeconds
        case respondInUserLanguage, allowMarkdown, spontaneousReply, spontaneousCheckInterval
        case spontaneousCooldownSeconds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(respondToMentions, forKey: .respondToMentions)
        try c.encode(respondToAll, forKey: .respondToAll)
        try c.encode(respondToPrivateMessages, forKey: .respondToPrivateMessages)
        try c.encode(respondToConversation, forKey: .respondToConversation)
        try c.encode(respondAfterBotPost, forKey: .respondAfterBotPost)
        try c.encode(rateLimitSeconds, forKey: .rateLimitSeconds)
        try c.encode(maxResponseLength, forKey: .maxResponseLength)
        try c.encode(maxResponseParts, forKey: .maxResponseParts)
        try c.encode(ignoreOwnMessages, forKey: .ignoreOwnMessages)
        try c.encode(ignoredNicks, forKey: .ignoredNicks)
        try c.encode(mentionKeywords, forKey: .mentionKeywords)
        try c.encode(threadTimeoutSeconds, forKey: .threadTimeoutSeconds)
        try c.encode(respondInUserLanguage, forKey: .respondInUserLanguage)
        try c.encode(allowMarkdown, forKey: .allowMarkdown)
        try c.encode(spontaneousReply, forKey: .spontaneousReply)
        try c.encode(spontaneousCheckInterval, forKey: .spontaneousCheckInterval)
        try c.encode(spontaneousCooldownSeconds, forKey: .spontaneousCooldownSeconds)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        respondToMentions        = try c.decodeIfPresent(Bool.self, forKey: .respondToMentions)        ?? true
        respondToAll             = try c.decodeIfPresent(Bool.self, forKey: .respondToAll)             ?? false
        respondToPrivateMessages = try c.decodeIfPresent(Bool.self, forKey: .respondToPrivateMessages) ?? true
        respondToConversation    = try c.decodeIfPresent(Bool.self, forKey: .respondToConversation)    ?? false
        respondAfterBotPost      = try c.decodeIfPresent(Bool.self, forKey: .respondAfterBotPost)      ?? false
        greetOnJoin              = try c.decodeIfPresent(Bool.self, forKey: .greetOnJoin)              ?? true
        greetMessage             = try c.decodeIfPresent(String.self, forKey: .greetMessage)             ?? "Welcome, {nick}!"
        farewellOnLeave          = try c.decodeIfPresent(Bool.self, forKey: .farewellOnLeave)          ?? false
        farewellMessage          = try c.decodeIfPresent(String.self, forKey: .farewellMessage)          ?? "Goodbye, {nick}!"
        announceFileUploads      = try c.decodeIfPresent(Bool.self, forKey: .announceFileUploads)      ?? false
        announceFileMessage      = try c.decodeIfPresent(String.self, forKey: .announceFileMessage)      ?? "{nick} uploaded: {filename}"
        rateLimitSeconds         = try c.decodeIfPresent(Double.self, forKey: .rateLimitSeconds)         ?? 2.0
        maxResponseLength        = try c.decodeIfPresent(Int.self, forKey: .maxResponseLength)        ?? 500
        maxResponseParts         = try c.decodeIfPresent(Int.self, forKey: .maxResponseParts)         ?? 3
        ignoreOwnMessages        = try c.decodeIfPresent(Bool.self, forKey: .ignoreOwnMessages)        ?? true
        ignoredNicks             = try c.decodeIfPresent([String].self, forKey: .ignoredNicks)             ?? []
        mentionKeywords          = try c.decodeIfPresent([String].self, forKey: .mentionKeywords)          ?? []
        threadTimeoutSeconds     = try c.decodeIfPresent(Double.self, forKey: .threadTimeoutSeconds)     ?? 300.0
        respondInUserLanguage    = try c.decodeIfPresent(Bool.self, forKey: .respondInUserLanguage)    ?? true
        allowMarkdown            = try c.decodeIfPresent(Bool.self, forKey: .allowMarkdown)            ?? false
        spontaneousReply         = try c.decodeIfPresent(Bool.self, forKey: .spontaneousReply)         ?? false
        spontaneousCheckInterval = try c.decodeIfPresent(Int.self, forKey: .spontaneousCheckInterval) ?? 5
        spontaneousCooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .spontaneousCooldownSeconds) ?? 120.0
    }
}

// MARK: - Memory

/// Whose conversation a context belongs to, and whether it outlives the bot.
public struct MemoryConfig: Codable, Equatable {
    /// Keep one conversation per account rather than per connection, so that somebody who
    /// reconnects finds it again. The bot's account needs the "get user info" privilege;
    /// without it conversations stay tied to the connection and end with it.
    public var byAccount: Bool = true
    /// Accounts several people use at once: their conversations stay tied to the connection.
    public var sharedAccounts: [String] = ["guest"]
    /// Write the conversations kept per account to disk, so they survive a restart of the bot.
    /// Off by default: the file holds what people told the bot, private messages included.
    public var persist: Bool = false
    /// Messages older than this are deleted from the file. It replaces
    /// `llm.contextMaxAgeSeconds` for the conversations kept on disk.
    public var retentionDays: Double = 30
    /// What a user sends (alone, in chat or in private) to delete their conversations with the bot.
    public var forgetCommand: String = "!forget"
    public var forgetReply: String = "Done, I have forgotten our conversations."

    public init() {}

    enum CodingKeys: String, CodingKey {
        case byAccount, sharedAccounts, persist, retentionDays, forgetCommand, forgetReply
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        byAccount      = try c.decodeIfPresent(Bool.self, forKey: .byAccount)          ?? true
        sharedAccounts = try c.decodeIfPresent([String].self, forKey: .sharedAccounts) ?? ["guest"]
        persist        = try c.decodeIfPresent(Bool.self, forKey: .persist)            ?? false
        retentionDays  = try c.decodeIfPresent(Double.self, forKey: .retentionDays)    ?? 30
        forgetCommand  = try c.decodeIfPresent(String.self, forKey: .forgetCommand)    ?? "!forget"
        forgetReply    = try c.decodeIfPresent(String.self, forKey: .forgetReply)      ?? "Done, I have forgotten our conversations."
    }
}

// MARK: - Trigger

public struct TriggerConfig: Codable, Equatable {
    /// Unique name for this trigger (used in logs / cooldowns)
    public var name: String
    /// Regular expression matched against the full message text
    public var pattern: String
    /// Which event types activate this trigger: "chat", "private", "all"
    public var eventTypes: [String]   = ["chat", "private"]
    /// Disabled triggers remain in the configuration but never fire.
    public var isEnabled: Bool = true
    /// Static response template. Supports: {nick}, {input}, {chatID}
    public var response: String?
    /// When true the model is asked and `response` is ignored. For chat and private messages the
    /// model receives what the first group of `pattern` caught, or the whole message without one.
    public var useLLM: Bool       = false
    /// Optional prefix prepended to what the model receives
    public var llmPromptPrefix: String?
    public var caseSensitive: Bool       = false
    /// Per-user cooldown in seconds (0 = no cooldown)
    public var cooldownSeconds: Double     = 0

    // Default triggers bundled with a fresh config. Those that speak without being asked are
    // off: a new bot is quiet until its operator decides otherwise.
    public static var defaults: [TriggerConfig] = [
        // ── Commands ───────────────────────────────────────────────────────────
        TriggerConfig(name: "ping", pattern: "^!ping$", eventTypes: ["chat", "private"],
                      response: "Pong!", useLLM: false, cooldownSeconds: 0),
        TriggerConfig(name: "help", pattern: "^!help", eventTypes: ["chat", "private"],
                      response: "Commands: !ping, !help, !about, !time, !users, !ask <question>, !tldr <text> | Mention me for AI chat!",
                      useLLM: false, cooldownSeconds: 5),
        TriggerConfig(name: "about", pattern: "^!about$", eventTypes: ["chat", "private"],
                      response: "I am {bot}, a WiredBot on {server}, running {model}.", cooldownSeconds: 5),
        TriggerConfig(name: "time", pattern: "^!time$", eventTypes: ["chat", "private"],
                      response: "It is {time}, {date}.", cooldownSeconds: 5),
        TriggerConfig(name: "users", pattern: "^!users$", eventTypes: ["chat"],
                      response: "{users} here: {userList}", cooldownSeconds: 10),
        TriggerConfig(name: "ask", pattern: "^!ask (.+)", eventTypes: ["chat", "private"],
                      useLLM: true, cooldownSeconds: 2),
        TriggerConfig(name: "tldr", pattern: "^!tldr (.+)", eventTypes: ["chat"],
                      useLLM: true, llmPromptPrefix: "Summarize this in one sentence: ",
                      cooldownSeconds: 5),

        // ── People ─────────────────────────────────────────────────────────────
        TriggerConfig(name: "greet-on-join", pattern: ".*", eventTypes: ["user_join"],
                      response: "Welcome, {nick}!", cooldownSeconds: 0),
        TriggerConfig(name: "farewell-on-leave", pattern: ".*", eventTypes: ["user_leave"],
                      response: "Goodbye, {nick}!", isEnabled: false, cooldownSeconds: 0),
        TriggerConfig(name: "nick-changed", pattern: ".*", eventTypes: ["user_nick_changed"],
                      response: "{oldNick} is now known as {nick}.", isEnabled: false, cooldownSeconds: 30),
        TriggerConfig(name: "user-kicked", pattern: ".*", eventTypes: ["user_kicked"],
                      response: "{nick} was kicked by {by}. {reason}", isEnabled: false),
        TriggerConfig(name: "user-banned", pattern: ".*", eventTypes: ["user_banned"],
                      response: "{nick} was banned. {reason}", isEnabled: false),
        TriggerConfig(name: "user-disconnected", pattern: ".*", eventTypes: ["user_disconnected"],
                      response: "{nick} was disconnected. {reason}", isEnabled: false),

        // ── Chat ───────────────────────────────────────────────────────────────
        TriggerConfig(name: "hello-on-connect", pattern: ".*", eventTypes: ["bot_joined"],
                      response: "{bot} is online. Type !help to see what I can do.", isEnabled: false,
                      cooldownSeconds: 600),
        TriggerConfig(name: "topic-changed", pattern: ".*", eventTypes: ["topic_changed"],
                      response: "{nick} changed the topic: {topic}", isEnabled: false, cooldownSeconds: 10),
        TriggerConfig(name: "broadcast-relay", pattern: ".*", eventTypes: ["broadcast"],
                      response: "Broadcast from {nick}: {body}", isEnabled: false),

        // ── Files ──────────────────────────────────────────────────────────────
        TriggerConfig(name: "announce-file-upload", pattern: ".*", eventTypes: ["file_uploaded"],
                      response: "{nick} uploaded: {filename}", isEnabled: false, cooldownSeconds: 0),

        // ── Boards ─────────────────────────────────────────────────────────────
        // thread_added: {nick}, {subject}, {board}; thread_changed adds {text} (the reply).
        TriggerConfig(name: "board-thread-announce", pattern: ".*",
                      eventTypes: ["thread_added"],
                      response: "New thread by {nick}: \"{subject}\" [{board}]",
                      cooldownSeconds: 0),
        TriggerConfig(name: "board-reply-announce", pattern: ".*",
                      eventTypes: ["thread_changed"],
                      response: "New reply by {nick} in \"{subject}\" [{board}]",
                      cooldownSeconds: 0),
        TriggerConfig(name: "board-reply-summary", pattern: ".*",
                      eventTypes: ["thread_changed"],
                      isEnabled: false, useLLM: true,
                      llmPromptPrefix: "Summarise this board post by {nick} in one sentence: ",
                      cooldownSeconds: 30),
        TriggerConfig(name: "board-reaction", pattern: ".*", eventTypes: ["board_reaction_added"],
                      response: "{nick} reacted {emoji} to \"{subject}\"", isEnabled: false, cooldownSeconds: 30)
    ]

    /// The default triggers a list lacks, by name: what an older configuration can be offered.
    public static func missingDefaults(in triggers: [TriggerConfig]) -> [TriggerConfig] {
        let names = Set(triggers.map(\.name))
        return defaults.filter { !names.contains($0.name) }
    }

    /// Every event a trigger can listen to, with the values its template can use besides the
    /// built-in ones ({bot}, {server}, {model}, {time}, {date}).
    public static let eventTypes: [(id: String, title: String, detail: String, variables: [String])] = [
        ("chat", "Chat messages", "Somebody says something in a chat", ["nick", "input", "users", "userList"]),
        ("private", "Private messages", "Somebody writes to the bot in private", ["nick", "input"]),
        ("user_join", "User joined", "Somebody enters a chat", ["nick", "users", "userList"]),
        ("user_leave", "User left", "Somebody leaves a chat", ["nick", "users"]),
        ("user_nick_changed", "Nick changed", "Somebody changes nick", ["nick", "oldNick", "status"]),
        ("user_status_changed", "Status changed", "Somebody changes status", ["nick", "status"]),
        ("user_kicked", "User kicked", "Somebody is put out of a chat", ["nick", "by", "reason"]),
        ("user_banned", "User banned", "Somebody is banned", ["nick", "reason"]),
        ("user_disconnected", "User disconnected", "Somebody is disconnected by an administrator", ["nick", "reason"]),
        ("bot_joined", "Bot joined a chat", "The bot has entered a chat", ["chat", "users", "userList"]),
        ("topic_changed", "Topic changed", "The topic of a chat changes", ["nick", "topic"]),
        ("broadcast", "Broadcast", "An administrator broadcasts a message", ["nick", "body"]),
        ("file_uploaded", "File uploaded", "An upload finishes (needs the “view events” privilege)", ["nick", "filename", "path"]),
        ("thread_added", "Board thread", "A thread is created on a board", ["nick", "subject", "board"]),
        ("thread_changed", "Board reply", "A reply is added to a thread", ["nick", "subject", "board", "text"]),
        ("board_reaction_added", "Board reaction", "Somebody reacts to a post", ["nick", "emoji", "count", "subject", "board"]),
        ("all", "All events", "Any of the above", ["nick"])
    ]

    // Memberwise init for static defaults
    public init(name: String, pattern: String, eventTypes: [String] = ["chat", "private"],
                response: String? = nil, isEnabled: Bool = true,
                useLLM: Bool = false, llmPromptPrefix: String? = nil,
                caseSensitive: Bool = false, cooldownSeconds: Double = 0) {
        self.name            = name
        self.pattern         = pattern
        self.eventTypes      = eventTypes
        self.isEnabled       = isEnabled
        self.response        = response
        self.useLLM          = useLLM
        self.llmPromptPrefix = llmPromptPrefix
        self.caseSensitive   = caseSensitive
        self.cooldownSeconds = cooldownSeconds
    }

    enum CodingKeys: String, CodingKey {
        case name, pattern, eventTypes, isEnabled, response, useLLM, llmPromptPrefix, caseSensitive, cooldownSeconds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(pattern, forKey: .pattern)
        try c.encode(eventTypes, forKey: .eventTypes)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(response, forKey: .response)        // null when nil
        try c.encode(useLLM, forKey: .useLLM)
        try c.encode(llmPromptPrefix, forKey: .llmPromptPrefix) // null when nil
        try c.encode(caseSensitive, forKey: .caseSensitive)
        try c.encode(cooldownSeconds, forKey: .cooldownSeconds)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Required fields — fail fast if absent
        name    = try c.decode(String.self, forKey: .name)
        pattern = try c.decode(String.self, forKey: .pattern)
        // Optional / defaulted fields
        eventTypes      = try c.decodeIfPresent([String].self, forKey: .eventTypes)      ?? ["chat", "private"]
        isEnabled       = try c.decodeIfPresent(Bool.self, forKey: .isEnabled)       ?? true
        response        = try c.decodeIfPresent(String.self, forKey: .response)
        useLLM          = try c.decodeIfPresent(Bool.self, forKey: .useLLM)          ?? false
        llmPromptPrefix = try c.decodeIfPresent(String.self, forKey: .llmPromptPrefix)
        caseSensitive   = try c.decodeIfPresent(Bool.self, forKey: .caseSensitive)   ?? false
        cooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .cooldownSeconds) ?? 0
    }
}

private struct LegacyBehaviorTriggerConfig: Decodable {
    var greetOnJoin: Bool?
    var greetMessage: String?
    var farewellOnLeave: Bool?
    var farewellMessage: String?
    var announceFileUploads: Bool?
    var announceFileMessage: String?

    func apply(to triggers: inout [TriggerConfig]) {
        if greetOnJoin != nil || greetMessage != nil {
            upsert(
                &triggers,
                name: "greet-on-join",
                eventType: "user_join",
                response: greetMessage ?? "Welcome, {nick}!",
                isEnabled: greetOnJoin ?? true
            )
        }

        if farewellOnLeave != nil || farewellMessage != nil {
            upsert(
                &triggers,
                name: "farewell-on-leave",
                eventType: "user_leave",
                response: farewellMessage ?? "Goodbye, {nick}!",
                isEnabled: farewellOnLeave ?? false
            )
        }

        if announceFileUploads != nil || announceFileMessage != nil {
            upsert(
                &triggers,
                name: "announce-file-upload",
                eventType: "file_uploaded",
                response: announceFileMessage ?? "{nick} uploaded: {filename}",
                isEnabled: announceFileUploads ?? false
            )
        }
    }

    private func upsert(_ triggers: inout [TriggerConfig],
                        name: String,
                        eventType: String,
                        response: String,
                        isEnabled: Bool) {
        if let index = triggers.firstIndex(where: { $0.name == name }) {
            triggers[index].pattern = ".*"
            triggers[index].eventTypes = [eventType]
            triggers[index].response = response
            triggers[index].isEnabled = isEnabled
            return
        }

        let alreadyConfigured = triggers.contains { trigger in
            trigger.eventTypes.contains(eventType)
        }
        guard !alreadyConfigured else { return }
        triggers.append(
            TriggerConfig(name: name, pattern: ".*", eventTypes: [eventType],
                          response: response, isEnabled: isEnabled)
        )
    }
}

// MARK: - Daemon

public struct DaemonConfig: Codable, Equatable {
    /// Run in foreground (skip fork). Useful for debugging or Docker.
    public var foreground: Bool   = false
    public var pidFile: String = "/tmp/wiredbot.pid"
    /// nil = log to stdout only
    public var logFile: String?
    /// VERBOSE | DEBUG | INFO | WARNING | ERROR
    public var logLevel: String = "INFO"

    public init() {}

    enum CodingKeys: String, CodingKey {
        case foreground, pidFile, logFile, logLevel
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(foreground, forKey: .foreground)
        try c.encode(pidFile, forKey: .pidFile)
        try c.encode(logFile, forKey: .logFile)  // null when nil
        try c.encode(logLevel, forKey: .logLevel)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        foreground = try c.decodeIfPresent(Bool.self, forKey: .foreground) ?? false
        pidFile    = try c.decodeIfPresent(String.self, forKey: .pidFile)    ?? "/tmp/wiredbot.pid"
        logFile    = try c.decodeIfPresent(String.self, forKey: .logFile)
        logLevel   = try c.decodeIfPresent(String.self, forKey: .logLevel)   ?? "INFO"
    }
}
