// WiredBot — BoardHelpConfig.swift
// Settings of the answers the bot posts on the boards.

import Foundation

/// The bot answers people who ask for help on the boards. Off by default: turned on, it publishes
/// answers by itself, and each question costs one or more calls to the model.
///
/// Every limit is a hard one, kept by the program whatever the model says. A limit of 0 means
/// "none at all", never "without limit".
public struct BoardHelpConfig: Codable, Equatable {
    /// Where a mention of the bot's name is answered, besides the boards of `boards`.
    public enum MentionScope: String, Codable, CaseIterable {
        /// Only on the boards of `boards`.
        case helpBoards
        /// Also on the boards of `mentionBoards`.
        case list
        /// On every board the bot can read and write.
        case all
    }

    public enum Confidence: String, Codable, CaseIterable {
        case high, medium
    }

    public var enabled = false

    // MARK: Where
    /// Boards (full paths) where the bot answers new threads on its own.
    public var boards: [String] = []
    /// Answer a post that calls the bot by its name.
    public var answerMentions = true
    public var mentionScope: MentionScope = .helpBoards
    public var mentionBoards: [String] = []

    // MARK: When
    /// How long people have to answer before the bot does.
    public var waitSeconds: Double = 300
    /// The same for a post that calls the bot.
    public var mentionWaitSeconds: Double = 20
    /// Posts of the bot in one thread, mentions included.
    public var maxAnswersPerThread = 3
    /// A thread older than this gets no answer unless somebody calls the bot there.
    public var maxThreadAgeHours: Double = 24
    /// A thread older than this gets no answer even when somebody calls the bot there.
    public var maxMentionThreadAgeDays: Double = 30
    /// Look, on connecting, for the threads posted while the bot was away.
    public var catchUp = true
    /// How many of them at most, the most recent ones.
    public var catchUpLimit = 3

    // MARK: What
    /// Added to the bot's introduction and system prompt for the boards only.
    public var instructions = ""
    /// The least the model must say of its own confidence for its answer to be posted.
    public var minimumConfidence: Confidence = .high
    /// The bot may ask for what is missing (version, system, exact message).
    public var askForDetails = true
    public var allowMarkdown = true
    /// Ends every answer, so that nobody takes the bot for a person. {bot} is its nick.
    public var closingLine = BoardHelpConfig.defaultClosingLine
    /// The same in other languages, by two-letter code: used when the question is in that language.
    public var closingLines: [String: String] = BoardHelpConfig.defaultClosingLines
    /// Longest post, closing line included (characters).
    public var maxAnswerLength = 1_200
    /// What the model is given of a thread at most (characters).
    public var maxQuestionLength = 6_000

    // MARK: How much
    public var maxAnswersPerHour = 4
    public var maxAnswersPerDay = 15
    public var maxAnswersPerPersonPerDay = 3
    public var minSecondsBetweenAnswers: Double = 60
    public var maxModelCallsPerHour = 10
    public var maxModelCallsPerDay = 40
    public var maxModelCallsPerPersonPerDay = 6
    /// Calls to the model for one question: more than one only after a failure, or when the
    /// question changed while the model was answering.
    public var maxAttempts = 2

    // MARK: Who and what to leave alone
    /// Nicks. A nick is free to take: everybody who uses it is ignored, whatever their account.
    public var ignoredNicks: [String] = []
    /// Accounts (logins), whatever the nick they post under. The server only tells the bot which
    /// account wrote a post through its events: without the "view events" privilege this has no
    /// effect, and neither has it on what was posted while the bot was away.
    public var ignoredAccounts: [String] = []
    /// Threads with one of these texts in their subject. With a `*`, the whole subject must match:
    /// `[Release] *`.
    public var ignoredSubjects: [String] = []
    /// Boards where the bot never writes, not even when called.
    public var ignoredBoards: [String] = []
    /// Leave alone whoever is connected with a WiredBot.
    public var ignoreOtherBots = true

    // MARK: Who is in charge
    /// Accounts that may pause and resume the answers from the chat.
    public var controlAccounts: [String] = []
    public var controlCommand = "!boards"
    /// Account told when somebody may need a person. Empty: nobody.
    public var alertAccount = ""
    public var maxAlertsPerDay = 5

    public static let defaultClosingLine = "— {bot}, the bot around here. If I got it wrong, just say so."
    public static let defaultClosingLines = [
        "fr": "— {bot}, le bot du coin. Si je me suis trompé, dites-le.",
        "de": "— {bot}, der Bot hier. Wenn ich falsch liege, sagt es ruhig."
    ]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        func read<T: Decodable>(_ key: CodingKeys, into value: inout T) throws {
            if let found = try c.decodeIfPresent(T.self, forKey: key) { value = found }
        }
        try read(.enabled, into: &enabled)
        try read(.boards, into: &boards)
        try read(.answerMentions, into: &answerMentions)
        try read(.mentionScope, into: &mentionScope)
        try read(.mentionBoards, into: &mentionBoards)
        try read(.waitSeconds, into: &waitSeconds)
        try read(.mentionWaitSeconds, into: &mentionWaitSeconds)
        try read(.maxAnswersPerThread, into: &maxAnswersPerThread)
        try read(.maxThreadAgeHours, into: &maxThreadAgeHours)
        try read(.maxMentionThreadAgeDays, into: &maxMentionThreadAgeDays)
        try read(.catchUp, into: &catchUp)
        try read(.catchUpLimit, into: &catchUpLimit)
        try read(.instructions, into: &instructions)
        try read(.minimumConfidence, into: &minimumConfidence)
        try read(.askForDetails, into: &askForDetails)
        try read(.allowMarkdown, into: &allowMarkdown)
        try read(.closingLine, into: &closingLine)
        try read(.closingLines, into: &closingLines)
        try read(.maxAnswerLength, into: &maxAnswerLength)
        try read(.maxQuestionLength, into: &maxQuestionLength)
        try read(.maxAnswersPerHour, into: &maxAnswersPerHour)
        try read(.maxAnswersPerDay, into: &maxAnswersPerDay)
        try read(.maxAnswersPerPersonPerDay, into: &maxAnswersPerPersonPerDay)
        try read(.minSecondsBetweenAnswers, into: &minSecondsBetweenAnswers)
        try read(.maxModelCallsPerHour, into: &maxModelCallsPerHour)
        try read(.maxModelCallsPerDay, into: &maxModelCallsPerDay)
        try read(.maxModelCallsPerPersonPerDay, into: &maxModelCallsPerPersonPerDay)
        try read(.maxAttempts, into: &maxAttempts)
        try read(.ignoredNicks, into: &ignoredNicks)
        try read(.ignoredBoards, into: &ignoredBoards)
        try read(.ignoredAccounts, into: &ignoredAccounts)
        try read(.ignoredSubjects, into: &ignoredSubjects)
        try read(.ignoreOtherBots, into: &ignoreOtherBots)
        try read(.controlAccounts, into: &controlAccounts)
        try read(.controlCommand, into: &controlCommand)
        try read(.alertAccount, into: &alertAccount)
        try read(.maxAlertsPerDay, into: &maxAlertsPerDay)
    }

    // MARK: - Validation

    /// What each number may be. A value outside is brought back to the nearest end when the bot runs.
    static let integerRanges: [(name: String, path: WritableKeyPath<BoardHelpConfig, Int>, range: ClosedRange<Int>)] = [
        ("maxAnswersPerThread", \.maxAnswersPerThread, 1...20),
        ("catchUpLimit", \.catchUpLimit, 0...20),
        ("maxAnswerLength", \.maxAnswerLength, 200...10_000),
        ("maxQuestionLength", \.maxQuestionLength, 500...50_000),
        ("maxAnswersPerHour", \.maxAnswersPerHour, 0...100),
        ("maxAnswersPerDay", \.maxAnswersPerDay, 0...500),
        ("maxAnswersPerPersonPerDay", \.maxAnswersPerPersonPerDay, 0...100),
        ("maxModelCallsPerHour", \.maxModelCallsPerHour, 0...200),
        ("maxModelCallsPerDay", \.maxModelCallsPerDay, 0...1_000),
        ("maxModelCallsPerPersonPerDay", \.maxModelCallsPerPersonPerDay, 0...200),
        ("maxAttempts", \.maxAttempts, 1...5),
        ("maxAlertsPerDay", \.maxAlertsPerDay, 0...50)
    ]
    static let numberRanges: [(name: String, path: WritableKeyPath<BoardHelpConfig, Double>, range: ClosedRange<Double>)] = [
        ("waitSeconds", \.waitSeconds, 0...86_400),
        ("mentionWaitSeconds", \.mentionWaitSeconds, 0...86_400),
        ("maxThreadAgeHours", \.maxThreadAgeHours, 0.1...720),
        ("maxMentionThreadAgeDays", \.maxMentionThreadAgeDays, 0.1...3_650),
        ("minSecondsBetweenAnswers", \.minSecondsBetweenAnswers, 0...86_400)
    ]

    /// The settings as the bot applies them: numbers within their limits, lists without blanks.
    public func normalized() -> BoardHelpConfig {
        var result = self
        for item in Self.integerRanges {
            result[keyPath: item.path] = min(max(self[keyPath: item.path], item.range.lowerBound), item.range.upperBound)
        }
        for item in Self.numberRanges {
            let value = self[keyPath: item.path]
            result[keyPath: item.path] = value.isFinite ? min(max(value, item.range.lowerBound), item.range.upperBound) : item.range.upperBound
        }
        func clean(_ list: [String]) -> [String] {
            var seen: Set<String> = []
            return list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        result.boards = clean(boards)
        result.mentionBoards = clean(mentionBoards)
        result.ignoredNicks = clean(ignoredNicks)
        result.ignoredBoards = clean(ignoredBoards)
        result.ignoredAccounts = clean(ignoredAccounts)
        result.ignoredSubjects = clean(ignoredSubjects)
        result.controlAccounts = clean(controlAccounts)
        result.controlCommand = controlCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        result.alertAccount = alertAccount.trimmingCharacters(in: .whitespacesAndNewlines)
        // Whatever the settings say, an answer is signed.
        if closingLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.closingLine = Self.defaultClosingLine }
        result.closingLines = closingLines.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return result
    }

    /// What is wrong or probably not wanted, in words, for the application and the log.
    /// - Parameter sharedAccounts: accounts several people use (`memory.sharedAccounts`).
    public func problems(sharedAccounts: [String]) -> [String] {
        var found: [String] = []
        for item in Self.integerRanges where !item.range.contains(self[keyPath: item.path]) {
            found.append("\(item.name) must be between \(item.range.lowerBound) and \(item.range.upperBound).")
        }
        for item in Self.numberRanges where !item.range.contains(self[keyPath: item.path]) {
            found.append("\(item.name) must be between \(item.range.lowerBound.formattedShort) and \(item.range.upperBound.formattedShort).")
        }
        let clean = normalized()
        if enabled, clean.boards.isEmpty, !(answerMentions && mentionScope != .helpBoards) {
            found.append("No board is chosen: the bot will not answer anywhere.")
        }
        if enabled, answerMentions, mentionScope == .list, clean.mentionBoards.isEmpty {
            found.append("Mentions are answered on chosen boards, but none is chosen.")
        }
        for board in clean.boards where clean.ignoredBoards.contains(board) {
            found.append("The board “\(board)” is both chosen and ignored: it is ignored.")
        }
        if closingLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            found.append("The closing line is empty: the built-in one is used, so that nobody takes the bot for a person.")
        }
        for (language, line) in closingLines.merging(["": closingLine], uniquingKeysWith: { a, _ in a }) where line.count > 200 {
            found.append("The closing line\(language.isEmpty ? "" : " (\(language))") is too long: 200 characters at most.")
        }
        let shared = Set(sharedAccounts + ["guest"])
        for account in clean.controlAccounts where shared.contains(account) {
            found.append("“\(account)” is an account several people use: it cannot pause or resume the answers.")
        }
        if shared.contains(clean.alertAccount) {
            found.append("“\(clean.alertAccount)” is an account several people use: it cannot be told anything.")
        }
        if !clean.controlAccounts.isEmpty, clean.controlCommand.isEmpty {
            found.append("The command that pauses the answers is empty.")
        }
        if maxModelCallsPerDay < maxAnswersPerDay {
            found.append("maxModelCallsPerDay is below maxAnswersPerDay: every answer takes at least one call.")
        }
        return found
    }

    func ignores(subject: String) -> Bool {
        ignoredSubjects.contains { pattern in
            guard pattern.contains("*") else {
                return subject.range(of: pattern, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            let expression = "^" + pattern.components(separatedBy: "*").map(NSRegularExpression.escapedPattern(for:)).joined(separator: ".*") + "$"
            return subject.range(of: expression, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    /// The closing line for an answer in `language` (a code such as "fr" or "fr-CA").
    func closing(language: String?, bot: String) -> String {
        let code = language.map { String($0.lowercased().prefix(2)) }
        let line = code.flatMap { closingLines[$0] } ?? closingLine
        return String(line.replacingOccurrences(of: "{bot}", with: bot).trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }
}

private extension Double {
    var formattedShort: String { self == rounded() ? String(Int(self)) : String(self) }
}
