import SwiftUI
import WiredBotCore

/// The answers the bot posts by itself on the boards.
struct BoardsPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    private var live: BotStatus.BoardHelp? { model.liveStatus?.boardHelp }
    private var problems: [String] {
        model.config.boardHelp.problems(sharedAccounts: model.config.memory.sharedAccounts)
    }

    var body: some View {
        main
        if model.config.boardHelp.enabled || !model.config.boardHelp.boards.isEmpty {
            where_
            timing
            answers
            instructions
            limits
            ignored
            control
        }
    }

    // MARK: On or off

    private var main: some View {
        SettingsSection("Questions on the boards", symbolName: "questionmark.bubble",
                        intro: "The bot answers people who ask for help on the boards you choose, when nobody else has.",
                        footer: "Turned on, the bot publishes answers by itself, that everybody can read and that nobody checks first. Each question costs at least one call to the model, even when the bot decides to say nothing, and the text of the thread leaves for the model's provider. The bot answers from its introduction and its system prompt: put there what it should know, with the addresses it may give.") {
            Toggle("Answer questions on the boards", isOn: $model.config.boardHelp.enabled)
            if model.config.boardHelp.enabled, let live, live.enabled, model.isBotAlive {
                LabeledContent {
                    Button(live.paused ? "Resume" : "Pause") {
                        model.send(BotCommand(live.paused ? .resumeBoards : .pauseBoards))
                    }
                } label: {
                    HStack(spacing: 8) {
                        StatusDot(color: live.paused ? .orange : (live.problems.isEmpty ? .green : .red))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(live.paused ? "Paused" : "Looking after the boards")
                            Hint("Last 24 hours: \(live.answersToday) answers, \(live.callsToday) calls to the model. Waiting: \(live.waiting).")
                        }
                    }
                }
            }
            ForEach(problems, id: \.self) { ProblemRow(text: $0) }
            if model.config.boardHelp.enabled {
                ForEach((live?.problems ?? []).filter { !problems.contains($0) }, id: \.self) { ProblemRow(text: $0) }
            }
        }
    }

    // MARK: Where

    private var where_: some View {
        SettingsSection("Where", symbolName: "list.bullet.rectangle",
                        footer: "The bot's account needs the “read boards” and “add posts” privileges, and the right to write on each of these boards. On a board that is not chosen, the bot says nothing.") {
            BoardPicker(title: "Boards", hint: "On these, the bot answers new threads that are questions.",
                        selection: $model.config.boardHelp.boards)
            ExplainedToggle("Answer when called by name",
                            detail: "A post with the bot's nick in it is answered, also after a first answer. Choose a nick that people do not write for another reason.",
                            isOn: $model.config.boardHelp.answerMentions)
            Picker("Called by name", selection: $model.config.boardHelp.mentionScope) {
                Text("On the boards above only").tag(BoardHelpConfig.MentionScope.helpBoards)
                Text("Also on chosen boards").tag(BoardHelpConfig.MentionScope.list)
                Text("On every board it can write on").tag(BoardHelpConfig.MentionScope.all)
            }
            .disabled(!model.config.boardHelp.answerMentions)
            if model.config.boardHelp.answerMentions, model.config.boardHelp.mentionScope == .list {
                BoardPicker(title: "Other boards", hint: "On these, only a post that calls the bot is answered.",
                            selection: $model.config.boardHelp.mentionBoards)
            }
        }
    }

    // MARK: When

    private var timing: some View {
        SettingsSection("People first", symbolName: "clock",
                        footer: "If anybody but the author has answered meanwhile, the bot stays silent.") {
            Explained("The time people have to answer before the bot does.") {
                NumericField("Wait", value: $model.config.boardHelp.waitSeconds, suffix: "seconds")
            }
            Explained("The same, for a post that calls the bot.") {
                NumericField("Wait when called", value: $model.config.boardHelp.mentionWaitSeconds, suffix: "seconds")
            }
            Explained("The bot answers a thread once, then only when called, up to this many posts.") {
                IntField("Posts in one thread", value: $model.config.boardHelp.maxAnswersPerThread, suffix: "at most")
            }
            Explained("An older thread is left alone, unless the bot is called there.") {
                NumericField("Threads newer than", value: $model.config.boardHelp.maxThreadAgeHours, suffix: "hours")
            }
            Explained("An older thread is left alone even when the bot is called there.") {
                NumericField("When called, newer than", value: $model.config.boardHelp.maxMentionThreadAgeDays, suffix: "days")
            }
            ExplainedToggle("Catch up after an absence",
                            detail: "On connecting, the bot looks at the threads posted while it was away. Those that were there before you chose the board are never answered.",
                            isOn: $model.config.boardHelp.catchUp)
            IntField("Threads to catch up", value: $model.config.boardHelp.catchUpLimit, suffix: "the most recent")
                .disabled(!model.config.boardHelp.catchUp)
        }
    }

    // MARK: What

    private var answers: some View {
        SettingsSection("Answers", symbolName: "text.bubble",
                        footer: "In doubt the bot says nothing. It never gives an address that is not written in what it knows, and every answer ends with the closing line.") {
            Picker("Answer when the model is", selection: $model.config.boardHelp.minimumConfidence) {
                Text("Sure of itself").tag(BoardHelpConfig.Confidence.high)
                Text("Fairly sure").tag(BoardHelpConfig.Confidence.medium)
            }
            ExplainedToggle("Ask for what is missing",
                            detail: "For a bug, the bot may ask for the version, the system or the exact message.",
                            isOn: $model.config.boardHelp.askForDetails)
            ExplainedToggle("Light Markdown", detail: "Bold, code and short lists, as Wired Client shows them.",
                            isOn: $model.config.boardHelp.allowMarkdown)
            Explained("Closing line included.") {
                IntField("Longest answer", value: $model.config.boardHelp.maxAnswerLength, suffix: "characters")
            }
            Explained("What the model is given of a thread. A longer one is cut.") {
                IntField("Longest question", value: $model.config.boardHelp.maxQuestionLength, suffix: "characters")
            }
            Explained("Says that a bot wrote the answer. {bot} is its nick.") {
                TextField("Closing line", text: $model.config.boardHelp.closingLine)
            }
            ForEach(languages, id: \.self) { code in
                TextField("Closing line, \(Self.languageName(code))", text: Binding(
                    get: { model.config.boardHelp.closingLines[code] ?? "" },
                    set: { model.config.boardHelp.closingLines[code] = $0 }
                ), prompt: Text("The same as above"))
            }
        }
    }

    private var instructions: some View {
        SettingsSection("Instructions for the boards only", symbolName: "text.quote",
                        footer: "Added to the bot's introduction and system prompt when it answers on a board. Optional.") {
            PromptEditor(text: $model.config.boardHelp.instructions, height: 80)
        }
    }

    private var languages: [String] {
        Set(model.config.boardHelp.closingLines.keys).union(BoardHelpConfig.defaultClosingLines.keys).sorted()
    }

    private static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    // MARK: How much

    private var limits: some View {
        SettingsSection("Limits", symbolName: "gauge.with.dots.needle.33percent",
                        footer: "Kept whatever happens, also after a restart. 0 means none at all. A question the bot decides not to answer counts as a call to the model, not as an answer.") {
            IntField("Answers an hour", value: $model.config.boardHelp.maxAnswersPerHour)
            IntField("Answers a day", value: $model.config.boardHelp.maxAnswersPerDay)
            IntField("Answers a day to one person", value: $model.config.boardHelp.maxAnswersPerPersonPerDay)
            NumericField("Between two answers", value: $model.config.boardHelp.minSecondsBetweenAnswers, suffix: "seconds at least")
            IntField("Calls to the model an hour", value: $model.config.boardHelp.maxModelCallsPerHour)
            IntField("Calls to the model a day", value: $model.config.boardHelp.maxModelCallsPerDay)
            IntField("Calls a day for one person", value: $model.config.boardHelp.maxModelCallsPerPersonPerDay)
            Explained("More than one only when the model fails, or when the question changes meanwhile.") {
                IntField("Calls for one question", value: $model.config.boardHelp.maxAttempts, suffix: "at most")
            }
        }
    }

    // MARK: Who and what is left alone

    private var ignored: some View {
        SettingsSection("Left alone", symbolName: "hand.raised",
                        footer: "For announcements posted under your own nick, ignore their board or the form of their subject, not the nick: the bot would ignore you too.") {
            BoardPicker(title: "Ignored boards", hint: "The bot never writes there, not even when called.",
                        selection: $model.config.boardHelp.ignoredBoards)
            Explained("One a line. A thread with this text in its subject is ignored; with a *, the whole subject must match: Wired * is out") {
                LinesField(title: "Ignored subjects", values: $model.config.boardHelp.ignoredSubjects)
            }
            Explained("The name shown with a post. Anybody can take any nick: everybody who uses it is ignored, whatever their account.") {
                StringArrayField(title: "Ignored nicks", values: $model.config.boardHelp.ignoredNicks)
            }
            Explained("The login somebody connects with, whatever nick they post under. The server tells the bot who wrote a thread only through its events: without the “view events” privilege, this does nothing.") {
                StringArrayField(title: "Ignored accounts", values: $model.config.boardHelp.ignoredAccounts)
            }
            ExplainedToggle("Ignore other bots", detail: "People connected with a WiredBot. Add the others by nick.",
                            isOn: $model.config.boardHelp.ignoreOtherBots)
        }
    }

    // MARK: Who is in charge

    private var control: some View {
        SettingsSection("In charge", symbolName: "person.badge.key",
                        footer: "These are accounts (logins), checked with the server each time: a nick proves nothing. For this the bot's account needs the “get user info” privilege. An account several people use, such as guest, is never accepted.") {
            Explained("They may pause, resume and see the state from the chat or in private.") {
                StringArrayField(title: "Accounts", values: $model.config.boardHelp.controlAccounts)
            }
            Explained("Followed by pause, resume or status.") {
                TextField("Command", text: $model.config.boardHelp.controlCommand, prompt: Text("!boards"))
            }
            Explained("Gets a private message when somebody may need a person: a bug, or a question the bot cannot settle. When this account is not connected, the server keeps the message, if the bot's account has the “send offline messages” privilege. Empty: nobody is told.") {
                TextField("Account to tell", text: $model.config.boardHelp.alertAccount, prompt: Text("Nobody"))
            }
            IntField("Messages a day", value: $model.config.boardHelp.maxAlertsPerDay, suffix: "at most")
                .disabled(model.config.boardHelp.alertAccount.isEmpty)
        }
    }
}

/// A row with a sentence under it.
private struct Explained<Content: View>: View {
    let text: String
    let content: Content

    init(_ text: String, @ViewBuilder content: () -> Content) {
        self.text = text
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            content
            Hint(text)
        }
    }
}

private struct ProblemRow: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The boards of the server to tick, as the running bot sees them, and those already chosen.
private struct BoardPicker: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    let title: String
    let hint: String
    @Binding var selection: [String]

    private var known: [BoardAccess] { model.liveStatus?.boards ?? [] }
    private var names: [String] { Set(known.map(\.name)).union(selection).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            Hint(hint)
            if known.isEmpty {
                Hint(model.isConnected
                     ? "The bot sees no board: its account needs the “read boards” privilege."
                     : "Start the bot to choose among the boards of the server.")
            }
            ForEach(names, id: \.self) { name in
                Toggle(isOn: Binding(get: { selection.contains(name) }, set: { chosen in
                    if chosen { selection = (selection + [name]).sorted() } else { selection.removeAll { $0 == name } }
                })) {
                    HStack(spacing: 6) {
                        Text(name)
                        if let note = note(for: name) {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(for name: String) -> String? {
        guard !known.isEmpty else { return nil }
        guard let board = known.first(where: { $0.name == name }) else { return "not on the server, or not readable by the bot" }
        return board.writable ? nil : "the bot cannot write there"
    }
}

/// A list typed one entry a line. The text is kept as typed: read back from the list, it would
/// lose the line being started.
private struct LinesField: View {
    let title: String
    @Binding var values: [String]
    @State private var text = ""

    private static func entries(_ text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            PromptEditor(text: $text, height: 54)
        }
        .onAppear { text = values.joined(separator: "\n") }
        .onChange(of: text) { newValue in
            if Self.entries(newValue) != values { values = Self.entries(newValue) }
        }
        .onChange(of: values) { newValue in
            if Self.entries(text) != newValue { text = newValue.joined(separator: "\n") }
        }
    }
}
