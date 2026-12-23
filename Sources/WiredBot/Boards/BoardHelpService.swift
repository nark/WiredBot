// WiredBot — BoardHelpService.swift
// Answers people who ask for help on the boards, without becoming a nuisance.
//
// One question goes through: waiting (people first) → reading the thread → asking the model →
// reading the thread again → posting. One question at a time, all on the main queue; `tick()`,
// called regularly, is what makes time pass.

import Foundation

final class BoardHelpService {
    /// What the service needs of the bot's configuration.
    struct Settings {
        var help: BoardHelpConfig
        var nick: String
        /// Everything the bot knows: the owner's introduction and prompt, as given to the model.
        var knowledge: String
        /// `behavior.ignoredNicks` and `memory.sharedAccounts`.
        var ignoredNicks: [String] = []
        var sharedAccounts: [String] = ["guest"]
        /// Never to be posted: API key, password.
        var secrets: [String] = []
        /// How long the model may take before its answer is given up.
        var modelTimeout: TimeInterval = 120
    }

    typealias AskModel = (_ messages: [LLMMessage], _ maxTokens: Int, _ completion: @escaping (Result<String, Error>) -> Void) -> Void

    private(set) var settings: Settings
    private(set) var state = BoardHelpState()
    /// The boards the bot can read, once the server has given them.
    private(set) var boards: [BoardAccess] = []
    /// What keeps the bot from answering, in words, for the operator.
    private(set) var problems: [String] = []

    private weak var transport: BoardHelpTransport?
    private let store: BoardHelpStore
    private let ask: AskModel
    private let now: () -> Date
    /// Called when something the operator is shown changed.
    var onChange: () -> Void = {}
    /// A line for the operator's live view: what was done, and whether it is a problem.
    var onEvent: (_ text: String, _ isProblem: Bool) -> Void = { _, _ in }

    private var connected = false
    /// The question being dealt with; it stays in `state.pending` until it is over.
    private var activeID: String?
    /// Raised to make every answer still on its way worthless (pause, disconnection, reload).
    private var generation = 0
    private var modelDeadline: Date?
    /// The file of the state exists but cannot be read, or cannot be written: nothing is posted.
    private var storeFailed = false
    /// Threads seen lately, so that a mention needs no list of the whole board.
    private var known: [String: BoardThreadSummary] = [:]
    private var knownOrder: [String] = []
    private static let maxKnown = 200
    static let maxReads = 5
    static let retryDelay: TimeInterval = 30

    private var help: BoardHelpConfig { settings.help }
    private var ownAccountIsShared: Bool {
        guard let account = transport?.ownAccount else { return true }
        return account.isEmpty || account == "guest" || settings.sharedAccounts.contains(account)
    }

    init(settings: Settings, transport: BoardHelpTransport, storeURL: URL?, now: @escaping () -> Date = Date.init,
         ask: @escaping AskModel) {
        self.settings = settings
        self.settings.help = settings.help.normalized()
        self.transport = transport
        self.store = BoardHelpStore(url: storeURL)
        self.now = now
        self.ask = ask
        if let loaded = store.load() {
            state = loaded
        } else {
            storeFailed = true
        }
    }

    // MARK: - Life

    /// The configuration changed.
    func apply(_ new: Settings) {
        let old = settings.help
        settings = new
        settings.help = new.help.normalized()
        guard settings.help != old else { return }
        abandonWork()
        if connected { start(catchingUp: false) }
        onChange()
    }

    /// The bot is logged in and knows its privileges.
    func connect() {
        connected = true
        abandonWork()
        boards = []
        // Listed even when the feature is off: the operator chooses among them.
        start(catchingUp: true)
    }

    func disconnect() {
        connected = false
        abandonWork()
        onChange()
    }

    /// What was on its way is given up; the question itself stays, to be taken again.
    private func abandonWork() {
        generation += 1
        activeID = nil
        modelDeadline = nil
    }

    private func start(catchingUp: Bool) {
        guard let transport else { return }
        problems = []
        if state.server != transport.serverAddress {
            // Another server: nothing of what was noted there means anything here. What was
            // spent is kept, and so is the pause.
            state.server = transport.serverAddress
            state.since = [:]
            state.handled = []
            state.pending = []
        }
        guard help.enabled else {
            // Turned on again later, it starts from that moment.
            if !state.since.isEmpty || !state.pending.isEmpty {
                state.since = [:]
                state.pending = []
                save()
            }
            listBoards(then: {})
            return
        }
        if storeFailed {
            problem("The record of what was already answered cannot be read: nothing is answered on the boards. "
                + "Repair or remove the file ending in .boards.json, then restart the bot.")
        }
        if ownAccountIsShared {
            problem("The bot is logged in with an account several people use: it could not tell its posts from theirs. "
                + "Nothing is answered on the boards: give the bot an account of its own.")
        }
        if !transport.hasPrivilege("wired.account.board.read_boards") {
            problem("The bot's account cannot read the boards: it needs the \"read boards\" privilege.")
        }
        if !transport.hasPrivilege("wired.account.board.add_posts") {
            problem("The bot's account cannot answer on the boards: it needs the \"add posts\" privilege.")
        }
        if !help.ignoredAccounts.isEmpty, !transport.hasPrivilege("wired.account.events.view_events") {
            problem("Accounts to ignore are set, but the bot cannot know which account wrote a thread: only the \"view events\" "
                + "privilege tells it. Ignore by subject or by board instead.")
        }
        let date = now()
        state.expire(now: date)
        state.since = state.since.filter { help.boards.contains($0.key) }
        for board in help.boards where state.since[board] == nil { state.since[board] = date }
        save()
        listBoards { [weak self] in
            guard let self else { return }
            self.checkBoards()
            if catchingUp, self.help.catchUp { self.catchUp() }
        }
    }

    private func problem(_ text: String) {
        guard !problems.contains(text) else { return }
        problems.append(text)
        BotLogger.warning("[boards] \(text)")
        onEvent(text, true)
        onChange()
    }

    /// Something that went wrong once, as opposed to what stands in the way of every answer.
    private func trouble(_ text: String) {
        BotLogger.warning("[boards] \(text)")
        onEvent(text, true)
        onChange()
    }

    private func info(_ text: String) {
        BotLogger.info("[boards] \(text)")
        onEvent(text, false)
        onChange()
    }

    @discardableResult
    private func save() -> Bool {
        guard !storeFailed else { return false }
        return store.save(state)
    }

    // MARK: - Boards

    private func listBoards(then: @escaping () -> Void) {
        guard let transport, transport.hasPrivilege("wired.account.board.read_boards") else { return onChange() }
        let current = generation
        transport.listBoards { [weak self] result in
            guard let self, self.generation == current else { return }
            switch result {
            case .success(let boards):
                self.boards = Array(boards.prefix(1_000))
                self.onChange()
                then()
            case .failure(let error):
                self.boards = []
                if self.help.enabled { self.problem("The boards could not be listed (\(Self.words(for: error))).") }
            }
        }
    }

    private func checkBoards() {
        for name in help.boards {
            guard let board = access(to: name), board.readable else {
                problem("The board \"\(name)\" does not exist, or the bot's account cannot read it.")
                continue
            }
            if !board.writable {
                problem("The bot's account cannot write on the board \"\(name)\": give it, or its group, the right to write there.")
            }
        }
        if problems.isEmpty { info("Looking after \(help.boards.isEmpty ? "mentions" : help.boards.joined(separator: ", "))") }
    }

    private func access(to board: String) -> BoardAccess? { boards.first { $0.name == board } }
    /// No call to the model is made for an answer that could not be posted.
    private func canPost(on board: String) -> Bool {
        transport?.hasPrivilege("wired.account.board.add_posts") == true && access(to: board).map { $0.readable && $0.writable } ?? false
    }

    /// The board was added, or the bot's rights on it changed.
    func boardChanged(_ access: BoardAccess) {
        boards.removeAll { $0.name == access.name }
        if access.readable, boards.count < 1_000 {
            boards.append(access)
            boards.sort { $0.name < $1.name }
        }
        onChange()
    }

    func boardDeleted(_ name: String) {
        boards.removeAll { $0.name == name || $0.name.hasPrefix(name + "/") }
        onChange()
    }

    func boardRenamed(_ old: String, to new: String) {
        func renamed(_ name: String) -> String {
            name == old ? new : (name.hasPrefix(old + "/") ? new + name.dropFirst(old.count) : name)
        }
        for index in boards.indices { boards[index].name = renamed(boards[index].name) }
        for index in state.pending.indices { state.pending[index].board = renamed(state.pending[index].board) }
        for name in help.boards where renamed(name) != name && help.enabled {
            problem("The board \"\(name)\" is now called \"\(renamed(name))\": change it in the settings, the bot no longer answers there.")
        }
        onChange()
    }

    private func answersMentions(on board: String) -> Bool {
        guard help.answerMentions, !help.ignoredBoards.contains(board) else { return false }
        if help.boards.contains(board) { return true }
        switch help.mentionScope {
        case .helpBoards: return false
        case .list: return help.mentionBoards.contains(board)
        case .all: return true
        }
    }

    // MARK: - What happens on the boards

    func threadAdded(_ thread: BoardThreadSummary) {
        guard help.enabled, !storeFailed, !thread.isOwn else { return }
        remember(thread)
        guard !state.paused, looksAfter(thread.board) || answersMentions(on: thread.board) else { return }
        guard answersMentions(on: thread.board), !isCalled(in: thread.subject) else {
            return consider(thread, isCalled: isCalled(in: thread.subject), due: now().addingTimeInterval(help.waitSeconds))
        }
        // The announcement comes without the text, which may call the bot too.
        guard admitted(nick: thread.nick, subject: thread.subject, id: "t:" + thread.id) != nil else { return }
        let current = generation
        transport?.readThread(thread.id) { [weak self] result in
            guard let self else { return }
            var called = false
            if self.generation == current, case .success(let content) = result { called = self.isCalled(in: content.text) }
            self.consider(thread, isCalled: called, due: self.now().addingTimeInterval(self.help.waitSeconds))
        }
    }

    /// - Parameter due: when it is dealt with if nobody called the bot.
    private func consider(_ thread: BoardThreadSummary, isCalled: Bool, due: Date) {
        guard help.enabled, !state.paused, !thread.isOwn else { return }
        let called = isCalled && answersMentions(on: thread.board)
        guard called || looksAfter(thread.board) else { return }
        let id = "t:" + thread.id
        guard let persons = admitted(nick: thread.nick, subject: thread.subject, id: id) else { return }
        enqueue(BoardHelpItem(id: id, thread: thread.id, board: thread.board, subject: thread.subject, nick: thread.nick,
                              threadNick: thread.nick, isMention: called, postDate: thread.date, threadDate: thread.date,
                              persons: persons, due: called ? now().addingTimeInterval(help.mentionWaitSeconds) : due))
    }

    /// The first post or the subject of a thread was edited.
    func threadEdited(_ thread: String, subject: String) {
        if let old = known[thread] {
            known[thread] = BoardThreadSummary(id: old.id, board: old.board, subject: subject, nick: old.nick, isOwn: old.isOwn, date: old.date)
        }
        for index in state.pending.indices where state.pending[index].thread == thread { state.pending[index].subject = subject }
    }

    func postAdded(_ post: BoardPost, thread: String, board: String, subject: String) {
        guard help.enabled, !storeFailed, !state.paused, !post.isOwn else { return }
        guard answersMentions(on: board), isCalled(in: post.text) else { return }
        guard let persons = admitted(nick: post.nick, subject: subject, id: "p:" + post.id) else { return }
        enqueue(BoardHelpItem(id: "p:" + post.id, thread: thread, board: board, subject: subject, nick: post.nick,
                              threadNick: known[thread]?.nick, isMention: true, postDate: post.date, threadDate: known[thread]?.date,
                              persons: persons, due: now().addingTimeInterval(help.mentionWaitSeconds)))
    }

    func threadMoved(_ thread: String, to board: String) {
        if let old = known[thread] {
            known[thread] = BoardThreadSummary(id: old.id, board: board, subject: old.subject, nick: old.nick, isOwn: old.isOwn, date: old.date)
        }
        for index in state.pending.indices where state.pending[index].thread == thread { state.pending[index].board = board }
    }

    func threadDeleted(_ thread: String) {
        known[thread] = nil
        knownOrder.removeAll { $0 == thread }
        // The one being dealt with finds out by itself, when it reads the thread again.
        for item in state.pending where item.thread == thread && item.id != activeID { finish(item, "the thread was deleted") }
    }

    /// Whether the bot answers by itself on `board`.
    private func looksAfter(_ board: String) -> Bool { help.boards.contains(board) && !help.ignoredBoards.contains(board) }

    // MARK: - Ignored accounts

    /// Something an ignored account just wrote, kept a moment: the server tells it apart from the
    /// post itself, and only by its nick, its subject and its board.
    private struct Unwanted { let isReply: Bool; let nick: String; let subject: String; let board: String; let date: Date }
    private var unwanted: [Unwanted] = []

    /// The server's events say which account wrote a thread or a reply: the only sure way to know.
    func written(isReply: Bool, account: String, nick: String, subject: String, board: String) {
        guard help.enabled, help.ignoredAccounts.contains(account) else { return }
        let post = Unwanted(isReply: isReply, nick: nick, subject: subject, board: board, date: now())
        if let item = state.pending.last(where: { matches(post, $0) && !$0.sent }) {
            return finish(item, "left alone, its author's account is ignored")
        }
        // The post itself may still be on its way to the list.
        unwanted = unwanted.suffix(49) + [post]
    }

    private func matches(_ post: Unwanted, _ item: BoardHelpItem) -> Bool {
        post.isReply == item.id.hasPrefix("p:") && post.nick == item.nick && post.subject == item.subject && post.board == item.board
    }

    private func isUnwanted(_ item: BoardHelpItem) -> Bool {
        unwanted.removeAll { now().timeIntervalSince($0.date) > 30 }
        guard let index = unwanted.firstIndex(where: { matches($0, item) }) else { return false }
        unwanted.remove(at: index)
        return true
    }

    private func remember(_ thread: BoardThreadSummary) {
        if known[thread.id] == nil { knownOrder.append(thread.id) }
        known[thread.id] = thread
        while knownOrder.count > Self.maxKnown { known[knownOrder.removeFirst()] = nil }
    }

    /// Whether the bot's name is in `text` as a word of its own, quoted lines and code left out.
    func isCalled(in text: String) -> Bool {
        Self.isCalled(settings.nick, in: text)
    }

    static func isCalled(_ nick: String, in text: String) -> Bool {
        let name = nick.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        var inCode = false
        let own = text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inCode.toggle(); return false }
            return !inCode && !trimmed.hasPrefix(">")
        }.joined(separator: "\n")
        let pattern = #"(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}_])"#
        return own.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Who is answered

    /// The names under which this author is counted, or nil when the post is left alone.
    private func admitted(nick: String, subject: String, id: String) -> [String]? {
        guard !state.handled.contains(id), !state.pending.contains(where: { $0.id == id }) else { return nil }
        let folded = Self.folded(nick)
        // Somebody under the bot's own nick: another bot, or somebody playing.
        guard folded != Self.folded(settings.nick) else { return leave(id, "its author has the bot's nick") }
        guard !(help.ignoredNicks + settings.ignoredNicks).contains(where: { Self.folded($0) == folded }) else {
            return leave(id, "its author is ignored")
        }
        guard !help.ignores(subject: subject) else {
            return leave(id, "its subject is ignored")
        }
        let present = transport?.people(named: nick) ?? []
        // Somebody else may use the same nick: a person is never taken for a bot of that name.
        guard !(help.ignoreOtherBots && !present.isEmpty && present.allSatisfy(\.isBot)) else { return leave(id, "its author is a bot") }
        let accounts = present.compactMap(\.account)
        // Counted under the nick and under the account when it is known: changing the first is
        // not enough. An account several people share says nothing about who writes.
        return ["nick:" + folded] + accounts.filter { $0 != "guest" && !settings.sharedAccounts.contains($0) }.map { "account:" + $0 }
    }

    private func leave(_ id: String, _ why: String) -> [String]? {
        state.markHandled(id)
        save()
        BotLogger.info("[boards] Left alone: \(why)")
        return nil
    }

    private static func folded(_ nick: String) -> String {
        String(nick.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).prefix(64))
    }

    private func enqueue(_ item: BoardHelpItem) {
        guard !isUnwanted(item) else { return refuse(item, "its author's account is ignored") }
        // One question at a time for each thread: the latest call replaces what was waiting.
        for other in state.pending where other.thread == item.thread && other.id != activeID && other.answer == nil {
            state.pending.removeAll { $0.id == other.id }
            state.markHandled(other.id)
        }
        let mine = state.pending.filter { !Set($0.persons).isDisjoint(with: item.persons) }.count
        guard mine < max(1, help.maxAnswersPerPersonPerDay) else { return refuse(item, "this person already has \(mine) question(s) waiting") }
        guard state.pending.count < BoardHelpState.maxPending else { return refuse(item, "too many questions are waiting") }
        if let limit = reachedLimit(for: item) { return refuse(item, limit) }
        state.pending.append(item)
        save()
        info("\(item.isMention ? "Called" : "New thread") on \"\(item.board)\" by \(item.nick): waiting \(Int(max(0, item.due.timeIntervalSince(now()))))s for people to answer")
    }

    private func refuse(_ item: BoardHelpItem, _ why: String) {
        state.markHandled(item.id)
        save()
        BotLogger.info("[boards] \"\(item.subject.prefix(80))\" left alone: \(why)")
        onChange()
    }

    // MARK: - Limits

    /// The limit that forbids an answer now, in words.
    private func reachedLimit(for item: BoardHelpItem) -> String? {
        let date = now()
        state.expire(now: date)
        if BoardHelpState.count(state.answers, within: 3_600, now: date) >= help.maxAnswersPerHour { return "limit of answers per hour reached" }
        if state.answers.count >= help.maxAnswersPerDay { return "limit of answers per day reached" }
        if BoardHelpState.count(state.answers, of: item.persons) >= help.maxAnswersPerPersonPerDay { return "limit of answers for this person reached" }
        // An answer already written costs no other call.
        guard item.answer == nil else { return nil }
        if BoardHelpState.count(state.calls, within: 3_600, now: date) >= help.maxModelCallsPerHour { return "limit of model calls per hour reached" }
        if state.calls.count >= help.maxModelCallsPerDay { return "limit of model calls per day reached" }
        if BoardHelpState.count(state.calls, of: item.persons) >= help.maxModelCallsPerPersonPerDay { return "limit of model calls for this person reached" }
        return nil
    }

    // MARK: - What was posted while the bot was away

    private func catchUp() {
        guard help.catchUpLimit > 0, !state.paused, !storeFailed, !ownAccountIsShared else { return }
        let watched = help.boards.filter { looksAfter($0) && canPost(on: $0) }
        guard let transport, !watched.isEmpty else { return }
        let current = generation
        var found: [BoardThreadSummary] = []
        var left = watched.count
        for board in watched {
            transport.listThreads(of: board) { [weak self] result in
                guard let self, self.generation == current else { return }
                left -= 1
                if case .success(let threads) = result {
                    let oldest = max(self.state.since[board] ?? self.now(), self.now().addingTimeInterval(-self.help.maxThreadAgeHours * 3_600))
                    found += threads.filter { $0.date > oldest && !$0.isOwn }
                }
                if left == 0 { self.takeMissed(found) }
            }
        }
    }

    private func takeMissed(_ threads: [BoardThreadSummary]) {
        let new = threads.filter { thread in
            !state.handled.contains("t:" + thread.id) && !state.pending.contains { $0.id == "t:" + thread.id }
        }.sorted { $0.date < $1.date }
        for thread in new.dropLast(help.catchUpLimit) { state.markHandled("t:" + thread.id) }
        if new.count > help.catchUpLimit { info("\(new.count - help.catchUpLimit) older thread(s) posted while away are left alone") }
        for thread in new.suffix(help.catchUpLimit) {
            remember(thread)
            // People have had since then to answer.
            let due = max(thread.date.addingTimeInterval(help.waitSeconds), now().addingTimeInterval(min(10, help.waitSeconds)))
            consider(thread, isCalled: isCalled(in: thread.subject), due: due)
        }
        save()
    }

    // MARK: - Passing of time

    func tick() {
        let date = now()
        if let deadline = modelDeadline, date >= deadline, let item = active {
            BotLogger.warning("[boards] The model has not answered in time")
            abandonWork()
            retryModel(item, error: nil)
            return
        }
        guard help.enabled, connected, !state.paused, !storeFailed, activeID == nil, !boards.isEmpty, !ownAccountIsShared,
              let next = state.pending.filter({ $0.due <= date }).min(by: { $0.due < $1.due }) else { return }
        if let last = state.answers.last?.date, !next.sent, last <= date {
            let free = last.addingTimeInterval(help.minSecondsBetweenAnswers)
            if free > date { return }
        }
        begin(next)
    }

    private var active: BoardHelpItem? { activeID.flatMap { id in state.pending.first { $0.id == id } } }

    private func update(_ item: BoardHelpItem) {
        guard let index = state.pending.firstIndex(where: { $0.id == item.id }) else { return }
        state.pending[index] = item
    }

    private func finish(_ item: BoardHelpItem, _ outcome: String, isProblem: Bool = false) {
        state.pending.removeAll { $0.id == item.id }
        state.markHandled(item.id)
        if activeID == item.id { abandonWork() }
        save()
        let text = "\"\(item.subject.prefix(80))\" on \"\(item.board)\": \(outcome)"
        if isProblem { trouble(text) } else { info(text) }
    }

    /// Tried again later; what was counted stays counted.
    private func postpone(_ item: BoardHelpItem, by delay: TimeInterval) {
        var item = item
        item.due = now().addingTimeInterval(delay)
        update(item)
        if activeID == item.id { abandonWork() }
        save()
        onChange()
    }

    // MARK: - One question

    private func begin(_ item: BoardHelpItem) {
        activeID = item.id
        if let limit = item.sent ? nil : reachedLimit(for: item) { return finish(item, "not answered, \(limit)") }
        let age = now().timeIntervalSince(item.threadDate ?? item.postDate)
        let oldest = item.isMention ? help.maxMentionThreadAgeDays * 86_400 : help.maxThreadAgeHours * 3_600
        guard age <= oldest || item.sent else { return finish(item, "not answered, the thread is too old") }
        guard item.threadDate != nil else { return findThread(of: item) }
        read(item) { [weak self] item, thread in
            guard let self else { return }
            if item.sent { return self.settle(item, thread: thread) }
            if let answer = item.answer { return self.post(answer, for: item, thread: thread) }
            self.consult(item, thread: thread)
        }
    }

    /// Learns who started an older thread, and when: only the list of its board says so.
    private func findThread(of item: BoardHelpItem) {
        let current = generation
        transport?.listThreads(of: item.board) { [weak self] result in
            guard let self, self.generation == current else { return }
            switch result {
            case .success(let threads):
                guard let thread = threads.first(where: { $0.id == item.thread }) else {
                    return self.finish(item, "not answered, the thread is gone")
                }
                self.remember(thread)
                var item = item
                item.threadDate = thread.date
                item.threadNick = thread.nick
                self.update(item)
                self.begin(item)
            case .failure(let error):
                self.readingFailed(item, error)
            }
        }
    }

    private func readingFailed(_ item: BoardHelpItem, _ error: BoardRequestError) {
        guard error == .lost else {
            return finish(item, "not answered, the thread cannot be read (\(Self.words(for: error)))")
        }
        var item = item
        item.reads += 1
        guard item.reads < Self.maxReads else { return finish(item, "not answered, the thread could not be read") }
        postpone(item, by: Self.retryDelay)
    }

    /// Reads the thread and goes on only if it is still for the bot to answer.
    private func read(_ item: BoardHelpItem, then: @escaping (BoardHelpItem, BoardThreadContent) -> Void) {
        let current = generation
        transport?.readThread(item.thread) { [weak self] result in
            guard let self, self.generation == current else { return }
            // The board may have changed meanwhile.
            guard let item = self.active else { return self.abandonWork() }
            switch result {
            case .failure(let error):
                self.readingFailed(item, error)
            case .success(let thread):
                if !item.sent, let why = self.objection(to: item, in: thread) { return self.finish(item, "not answered, \(why)") }
                then(item, thread)
            }
        }
    }

    /// Why the bot has nothing (more) to say in this thread, in words.
    private func objection(to item: BoardHelpItem, in thread: BoardThreadContent) -> String? {
        guard canPost(on: item.board) else { return "the bot cannot write on this board" }
        let own = thread.posts.filter(\.isOwn).count
        guard own < help.maxAnswersPerThread else { return "the bot has already said enough in this thread" }
        if item.id.hasPrefix("p:") {
            guard answersMentions(on: item.board) else { return "mentions are not answered on this board" }
            guard let index = thread.posts.firstIndex(where: { "p:" + $0.id == item.id }) else { return "the post is gone" }
            guard isCalled(in: thread.posts[index].text) else { return "the post no longer calls the bot" }
            let after = thread.posts[(index + 1)...]
            if after.contains(where: \.isOwn) { return "the bot has already answered" }
            if after.contains(where: { $0.nick != item.nick }) { return "somebody has answered" }
            return nil
        }
        guard own == 0 else { return "the bot has already answered" }
        if thread.posts.contains(where: { $0.nick != item.nick }) { return "somebody has answered" }
        let called = isCalled(in: item.subject + "\n" + thread.text) && answersMentions(on: item.board)
        guard called || looksAfter(item.board) else { return "nobody called the bot" }
        return nil
    }

    /// What the author wrote: an answer to an earlier version is not posted.
    private static func question(of item: BoardHelpItem, in thread: BoardThreadContent) -> [String] {
        if item.id.hasPrefix("p:"), let index = thread.posts.firstIndex(where: { "p:" + $0.id == item.id }) {
            return [item.subject] + thread.posts[index...].map(\.text)
        }
        return [item.subject, thread.text] + thread.posts.map(\.text)
    }

    private func consult(_ item: BoardHelpItem, thread: BoardThreadContent) {
        let question = Self.question(of: item, in: thread)
        guard question.dropFirst().contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                || !item.subject.isEmpty else { return finish(item, "not answered, it is empty") }
        guard item.attempts < help.maxAttempts else { return finish(item, "not answered, too many attempts") }
        if let limit = reachedLimit(for: item) { return finish(item, "not answered, \(limit)") }
        let before = item
        var item = item
        item.attempts += 1
        update(item)
        let date = now()
        // Counted before it is made: a call that fails, or that a restart cuts short, was made.
        state.calls.append(.init(date: date, persons: item.persons))
        guard save() else {
            state.calls.removeLast()
            return postpone(before, by: 300)
        }

        let isMention = item.id.hasPrefix("p:") || isCalled(in: item.subject + "\n" + thread.text)
        let rules = BoardHelpPrompt.rules(config: help, nick: settings.nick, isMention: isMention)
        let extra = help.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let knowledge = [settings.knowledge, extra].filter { !$0.isEmpty }.joined(separator: "\n")
        let messages = [
            LLMMessage(role: "system", content: knowledge),
            LLMMessage(role: "system", content: rules),
            LLMMessage(role: "user", content: BoardHelpPrompt.question(thread: thread, item: item, botNick: settings.nick,
                                                                      limit: help.maxQuestionLength))
        ]
        let current = generation
        modelDeadline = date.addingTimeInterval(settings.modelTimeout)
        info("\"\(item.subject.prefix(80))\" on \"\(item.board)\": asking the model")
        ask(messages, help.maxAnswerLength / 2 + 400) { [weak self] result in
            guard let self, self.generation == current else { return }
            self.modelDeadline = nil
            switch result {
            case .failure(let error):
                self.retryModel(item, error: error)
            case .success(let reply):
                self.weigh(ReplyDecision.parse(reply), item: item, question: question, knowledge: knowledge, rules: rules)
            }
        }
    }

    private func retryModel(_ item: BoardHelpItem, error: Error?) {
        // A refusal (wrong key, unknown model) will not be better in a minute.
        if case .httpError(let code, _)? = error as? LLMError, (400..<500).contains(code), code != 408, code != 429 {
            return finish(item, "not answered, the model refused the request (HTTP \(code))", isProblem: true)
        }
        guard item.attempts < help.maxAttempts else { return finish(item, "not answered, the model did not answer", isProblem: true) }
        postpone(item, by: 60 * Double(item.attempts))
    }

    private func weigh(_ decision: ReplyDecision, item: BoardHelpItem, question: [String], knowledge: String, rules: String) {
        let text: String, language: String?, needsPerson: Bool, asks: Bool
        switch decision {
        case .malformed(let why):
            return finish(item, "nothing posted, the model's reply was not usable (\(why))")
        case .silent(let reason, let needsPerson):
            if needsPerson { alert(about: item, outcome: "I did not answer.") }
            return finish(item, "nothing to say\(reason.isEmpty ? "" : " (\(reason.replacingOccurrences(of: "\n", with: " ")))")")
        case .answer(let answer, let confidence, let code, let person):
            let enough = confidence == .high || (confidence == .medium && help.minimumConfidence == .medium)
            guard enough else {
                if person { alert(about: item, outcome: "I did not answer.") }
                return finish(item, "nothing posted, the model was not sure")
            }
            (text, language, needsPerson, asks) = (answer, code, person, false)
        case .askForDetails(let answer, let code, let person):
            guard help.askForDetails else {
                if person { alert(about: item, outcome: "I did not answer.") }
                return finish(item, "nothing posted, details are missing")
            }
            (text, language, needsPerson, asks) = (answer, code, person, true)
        }

        let cleaned = BoardAnswerCheck.cleaned(text)
        guard !cleaned.isEmpty else { return finish(item, "nothing posted, the answer was empty") }
        let closing = help.closing(language: language, bot: settings.nick)
        let body = BotController.fit(cleaned, limit: max(50, help.maxAnswerLength - closing.count - 6))
        if let why = BoardAnswerCheck.objection(to: body, knowledge: knowledge, rules: rules, secrets: settings.secrets) {
            return finish(item, "nothing posted: \(why)")
        }
        let answer = body + "\n\n" + closing

        // The model took its time: is the question still there, and still without an answer?
        read(item) { [weak self] item, thread in
            guard let self else { return }
            guard Self.question(of: item, in: thread) == question else {
                BotLogger.info("[boards] The question changed while the model was answering")
                return self.consult(item, thread: thread)
            }
            var item = item
            item.answer = answer
            self.update(item)
            self.post(answer, for: item, thread: thread)
            if needsPerson { self.alert(about: item, outcome: asks ? "I asked for details." : "I answered.") }
        }
    }

    private func post(_ answer: String, for item: BoardHelpItem, thread: BoardThreadContent) {
        // On record before it leaves: whatever happens next, it is not sent twice blindly.
        let before = item
        var item = item
        if !before.sent { state.answers.append(.init(date: now(), persons: item.persons)) }
        item.sent = true
        item.ownPostsBefore = thread.posts.filter(\.isOwn).count
        update(item)
        guard save() else {
            if !before.sent { state.answers.removeLast() }
            return postpone(before, by: 300)
        }
        let current = generation
        transport?.post(answer, in: item.thread, subject: item.subject) { [weak self] result in
            guard let self, self.generation == current else { return }
            switch result {
            case .success:
                self.finish(item, "answered")
            case .failure(.refused(let name)):
                self.finish(item, "the server refused the answer (\(Self.words(for: .refused(name)))). The bot's account needs the "
                    + "\"add posts\" privilege and the right to write on this board", isProblem: true)
            case .failure(.lost):
                self.postpone(item, by: Self.retryDelay)
            }
        }
    }

    /// An answer was sent and nobody said whether it arrived: the thread does.
    private func settle(_ item: BoardHelpItem, thread: BoardThreadContent) {
        guard thread.posts.filter(\.isOwn).count <= item.ownPostsBefore else { return finish(item, "answered") }
        guard item.resends < 1, let answer = item.answer else { return finish(item, "the answer could not be posted", isProblem: true) }
        if let why = objection(to: item, in: thread) { return finish(item, "not answered, \(why)") }
        var item = item
        item.resends += 1
        update(item)
        post(answer, for: item, thread: thread)
    }

    static func words(for error: BoardRequestError) -> String {
        switch error {
        case .lost: return "no answer from the server"
        case .refused(let name): return name.replacingOccurrences(of: "wired.error.", with: "").replacingOccurrences(of: "_", with: " ")
        }
    }

    // MARK: - Telling somebody

    private func alert(about item: BoardHelpItem, outcome: String) {
        let account = help.alertAccount
        guard !account.isEmpty, account != "guest", !settings.sharedAccounts.contains(account) else { return }
        state.expire(now: now())
        guard state.alerts.count < help.maxAlertsPerDay, !state.alerts.contains(where: { $0.persons.contains(item.thread) }) else { return }
        state.alerts.append(.init(date: now(), persons: [item.thread]))
        save()
        // Written here, not by the model; the subject and the nick are a stranger's words, on one line.
        func line(_ text: String, _ limit: Int) -> String {
            String(BoardAnswerCheck.cleaned(text).replacingOccurrences(of: "\n", with: " ").prefix(limit))
        }
        let text = "Somebody may need you on the board \"\(line(item.board, 100))\": \"\(line(item.subject, 120))\", by \(line(item.nick, 40)). \(outcome)"
        transport?.alert(account: account, text: text) { [weak self] result in
            switch result {
            case .success: self?.info("\(account) was told about \"\(item.subject.prefix(80))\"")
            case .failure(let error):
                self?.trouble("\(account) could not be told (\(Self.words(for: error))): the bot's account needs the \"send offline messages\" "
                    + "privilege, and \(account) must have connected once with a client that receives them.")
            }
        }
    }

    // MARK: - Pause

    enum Command: Equatable { case pause, resume, status }

    /// The order in `text`, when it is one: the command alone asks for the state.
    func command(in text: String) -> Command? {
        guard !help.controlCommand.isEmpty, !help.controlAccounts.isEmpty else { return nil }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let name = help.controlCommand.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.starts(with: name) else { return nil }
        switch Array(words.dropFirst(name.count)) {
        case [], ["status"]: return .status
        case ["pause"], ["stop"]: return .pause
        case ["resume"], ["start"]: return .resume
        default: return nil
        }
    }

    /// Whether `account`, as the server just gave it for whoever wrote, may give orders.
    func mayCommand(account: String?) -> Bool {
        guard let account, !account.isEmpty, account != "guest", !settings.sharedAccounts.contains(account) else { return false }
        return help.controlAccounts.contains(account)
    }

    /// Carries out an order already checked, and says what the state now is.
    func perform(_ command: Command) -> String {
        switch command {
        case .pause: pause()
        case .resume: resume()
        case .status: break
        }
        return summary
    }

    /// Stops at once: what waits is dropped, and an answer the model is writing is thrown away.
    func pause() {
        guard !state.paused else { return }
        state.paused = true
        abandonWork()
        for item in state.pending { state.markHandled(item.id) }
        state.pending = []
        save()
        info("Paused")
    }

    /// Starts again from now: what was posted meanwhile is left to people.
    func resume() {
        guard state.paused else { return }
        state.paused = false
        for board in state.since.keys { state.since[board] = now() }
        save()
        info("Resumed")
    }

    var summary: String {
        state.expire(now: now())
        guard help.enabled else { return "Boards: off." }
        let head = state.paused ? "Boards: paused." : (problems.isEmpty ? "Boards: on." : "Boards: on, with a problem (see the log).")
        return head + " Today: \(state.answers.count)/\(help.maxAnswersPerDay) answers, \(state.calls.count)/\(help.maxModelCallsPerDay) "
            + "model calls. Waiting: \(state.pending.count)."
    }

    var status: BotStatus.BoardHelp {
        let date = now()
        func today(_ uses: [BoardHelpState.Use]) -> Int { BoardHelpState.count(uses, within: BoardHelpState.day, now: date) }
        return BotStatus.BoardHelp(enabled: help.enabled, paused: state.paused, waiting: state.pending.count,
                                   answersToday: today(state.answers), callsToday: today(state.calls), problems: problems)
    }
}
