import AppKit
import SwiftUI
import WiredBotCore

// MARK: - Window

struct WiredBotConfigurationView: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    /// `-pane <name>` on the command line opens the window on that pane.
    @State private var selectedPane: BotSettingsPane? =
        UserDefaults.standard.string(forKey: "pane").flatMap(BotSettingsPane.init(rawValue:)) ?? .overview
    @State private var showRevertConfirmation = false

    private var pane: BotSettingsPane { selectedPane ?? .overview }

    var body: some View {
        NavigationSplitView {
            // A plain sidebar list: the system gives it its material (glass on macOS 26).
            List(selection: $selectedPane) {
                ForEach(BotSettingsPane.Group.allCases) { group in
                    Section(group.title) {
                        ForEach(group.panes) { pane in
                            Label(pane.title, systemImage: pane.symbolName)
                                .badge(badge(for: pane))
                                .tag(pane)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) {
                SidebarIdentity()
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            PaneContainer(pane: pane, open: { selectedPane = $0 })
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if model.hasUnsavedChanges { unsavedBar }
                }
                .animation(.easeOut(duration: 0.18), value: model.hasUnsavedChanges)
        }
        .navigationTitle(pane.title)
        .navigationSubtitle(model.config.identity.nick)
        .toolbar { toolbar }
        .alert("Wired Bot", isPresented: $model.showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage)
        }
        .confirmationDialog("Revert to the saved configuration?", isPresented: $showRevertConfirmation) {
            Button("Revert", role: .destructive) {
                Task { await model.discardUnsavedChanges() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The changes you have not saved will be lost.")
        }
        .onChange(of: model.config) { _ in model.updateUnsavedChanges() }
        .onChange(of: model.serverPassword) { _ in model.updateUnsavedChanges() }
        .background(WindowCloseGuard(model: model))
    }

    /// The main actions, as plain toolbar buttons: the system draws them (on glass on macOS 26).
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                model.saveConfigFromUI()
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!model.hasUnsavedChanges)
            .help(model.hasUnsavedChanges
                  ? (model.isBotAlive ? "Save the changes and apply them to the running bot" : "Save the changes")
                  : "Nothing to save")
        }
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                Task { await model.restartBot() }
            } label: {
                Label("Restart", systemImage: "arrow.clockwise")
            }
            .disabled(model.installState != .running)
            .help("Restart the bot")

            Button {
                Task {
                    if model.installState == .running {
                        await model.stopBotFromUI()
                    } else {
                        await model.startBot()
                    }
                }
            } label: {
                Label(model.installState == .running ? "Stop" : "Start",
                      systemImage: model.installState == .running ? "stop.fill" : "play.fill")
            }
            .disabled(model.isRunningOutsideApp || model.isBusy)
            .help(model.isRunningOutsideApp
                  ? "This bot was started outside the application (process \(model.liveStatus?.pid ?? 0)): stop it where it was started."
                  : (model.installState == .running ? "Stop the bot" : "Start the bot"))
        }
    }

    private func badge(for pane: BotSettingsPane) -> Text? {
        switch pane {
        case .triggers:
            let enabled = model.config.triggers.filter(\.isEnabled).count
            return Text("\(enabled)")
        case .live:
            return model.isConnected ? Text("\(model.chats.filter(\.joined).count)") : nil
        default:
            return nil
        }
    }

    /// Changes are kept while moving between panes; this bar, floating over the pane, is where
    /// they are saved or dropped.
    private var unsavedBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "pencil.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Unsaved changes")
                    .font(.callout.weight(.medium))
                Text(model.isBotAlive ? "Saving applies them to the running bot at once." : "They apply the next time the bot starts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Revert") { showRevertConfirmation = true }
            Button("Save") { model.saveConfigFromUI() }
                .buttonStyle(.borderedProminent)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .botGlass(in: RoundedRectangle(cornerRadius: Metrics.barRadius, style: .continuous))
        .frame(maxWidth: 720)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .padding(.top, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A pane as the window shows it. The settings panes are grouped forms, which scroll by
/// themselves; the others use the whole window.
struct PaneContainer: View {
    let pane: BotSettingsPane
    let open: (BotSettingsPane) -> Void

    var body: some View {
        if pane.fillsWindow {
            // Sized by the window, never the other way round: left to itself, a pane that is not
            // in a scroll view makes the window as tall as it would like to be, and the window
            // content then slides under the toolbar.
            GeometryReader { proxy in
                paneView
                    .padding(Metrics.panePadding)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        } else {
            Form {
                paneView
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder
    private var paneView: some View {
        switch pane {
        case .overview: OverviewPane(open: open)
        case .live: LivePane()
        case .server: ServerPane()
        case .identity: IdentityPane()
        case .llm: LLMPane()
        case .behavior: BehaviorPane()
        case .memory: MemoryPane()
        case .boards: BoardsPane()
        case .triggers: TriggersPane()
        case .daemon: ServicePane()
        case .logs: LogsPane()
        }
    }
}

/// The bot, at the top of the sidebar: who it is and how it is doing, on every pane.
private struct SidebarIdentity: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    var body: some View {
        HStack(spacing: 10) {
            BotAvatar(image: model.identityIconImage, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.config.identity.nick.isEmpty ? "Wired Bot" : model.config.identity.nick)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    StatusDot(color: model.overallColor, pulses: model.liveStatus?.state == .connecting)
                    Text(model.overallShortTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

enum BotSettingsPane: String, CaseIterable, Identifiable {
    case overview, live
    case server, identity, llm, behavior, memory, boards, triggers
    case daemon, logs

    enum Group: String, CaseIterable, Identifiable {
        case bot, configuration, system
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bot: return "Bot"
            case .configuration: return "Configuration"
            case .system: return "System"
            }
        }
        var panes: [BotSettingsPane] {
            switch self {
            case .bot: return [.overview, .live]
            case .configuration: return [.server, .identity, .llm, .behavior, .memory, .boards, .triggers]
            case .system: return [.daemon, .logs]
            }
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .live: return "Live"
        case .server: return "Server"
        case .identity: return "Identity"
        case .llm: return "Model"
        case .behavior: return "Behavior"
        case .memory: return "Memory"
        case .boards: return "Boards"
        case .triggers: return "Triggers"
        case .daemon: return "Service"
        case .logs: return "Logs"
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .live: return "bubble.left.and.bubble.right"
        case .server: return "network"
        case .identity: return "person.text.rectangle"
        case .llm: return "brain.head.profile"
        case .behavior: return "switch.2"
        case .memory: return "memorychip"
        case .boards: return "questionmark.bubble"
        case .triggers: return "bolt"
        case .daemon: return "gearshape.2"
        case .logs: return "doc.text.magnifyingglass"
        }
    }

    /// Panes that manage their own scrolling and use the whole window; the others are forms.
    var fillsWindow: Bool { self == .live || self == .logs || self == .triggers }
}

// MARK: - State in a few words

extension WiredBotAppViewModel {
    var overallColor: Color {
        if let status = liveStatus {
            switch status.state {
            case .connected: return .green
            case .connecting: return .blue
            case .disconnected: return .orange
            case .refused: return .red
            }
        }
        return installState == .running ? .blue : .secondary
    }

    var overallShortTitle: String {
        if let status = liveStatus {
            switch status.state {
            case .connected: return "Online · \(status.serverName ?? status.server)"
            case .connecting: return "Connecting…"
            case .disconnected: return "Offline, retrying"
            case .refused: return "Server identity refused"
            }
        }
        switch installState {
        case .running: return "Starting…"
        case .installed, .stopped: return "Stopped"
        case .uninstalled: return "Not installed"
        }
    }
}

// MARK: - Shared pieces

struct StatusDot: View {
    let color: Color
    var pulses = false
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .opacity(pulses && dim ? 0.35 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}

struct BotAvatar: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor.opacity(0.55)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(size * 0.12)
            } else {
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Surfaces

enum Metrics {
    /// Corner radius of the content surfaces (feed, lists), close to the system's grouped forms.
    static let surfaceRadius: CGFloat = 12
    /// Corner radius of what floats over the content.
    static let barRadius: CGFloat = 18
    static let panePadding: CGFloat = 20
}

extension View {
    /// Liquid Glass where the system has it, a material elsewhere. For what floats over the
    /// content (the unsaved-changes bar, the composer), never for the content itself.
    @ViewBuilder
    func botGlass<S: InsettableShape>(in shape: S) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.botMaterial(in: shape)
        }
        #else
        self.botMaterial(in: shape)
        #endif
    }

    private func botMaterial<S: InsettableShape>(in shape: S) -> some View {
        self
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
    }

    /// The quiet fill of a block of content outside a form: the same family as the system's
    /// grouped sections, light or dark, with no colour of its own.
    func contentSurface() -> some View {
        self
            .background(.quaternary.opacity(0.45),
                        in: RoundedRectangle(cornerRadius: Metrics.surfaceRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Metrics.surfaceRadius, style: .continuous))
    }
}

/// What a pane is for, in a sentence, above its content. The title is in the toolbar.
struct Header: View {
    let subtitle: String

    init(title: String = "", subtitle: String) {
        self.subtitle = subtitle
    }

    var body: some View {
        Text(subtitle)
            .font(.callout)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A titled group of settings: a section of the system's grouped form. The first section of a
/// pane carries, above its title, the sentence that says what the pane is for.
struct SettingsSection<Content: View>: View {
    let title: String
    var symbolName: String?
    var intro: String?
    var footer: String?
    @ViewBuilder let content: Content

    init(_ title: String, symbolName: String? = nil, intro: String? = nil, footer: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbolName = symbolName
        self.intro = intro
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            VStack(alignment: .leading, spacing: 14) {
                if let intro {
                    Text(intro)
                        .font(.callout)
                        .fontWeight(.regular)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let symbolName {
                    Label(title, systemImage: symbolName)
                } else {
                    Text(title)
                }
            }
        } footer: {
            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A switch with a line of explanation under its title.
struct ExplainedToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, detail: String, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Hint(detail)
            }
        }
    }
}

struct TokenHelp: View {
    let tokens: [String]

    var body: some View {
        if !tokens.isEmpty {
            FlowLayout(spacing: 5) {
                ForEach(tokens, id: \.self) { token in
                    Text(token)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .textSelection(.enabled)
                }
            }
        }
    }
}

struct TriggerEventTypeOption: Identifiable {
    let id: String
    let title: String
    let detail: String
}

func triggerEventTitle(_ value: String) -> String {
    TriggerConfig.eventTypes.first { $0.id == value }?.title ?? value
}

// MARK: - Server

struct ServerPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    var body: some View {
        SettingsSection("Connection", symbolName: "network", intro: "Where the bot connects, and with which account.",
                        footer: "Without the Keychain, the password is read from the address, where it is written in clear.") {
            TextField("Address", text: $model.config.server.url, prompt: Text("wired://login@host:4871"))
            SecureField("Password", text: $model.serverPassword, prompt: Text("Password of the bot's account"))
                .disabled(!model.config.server.useKeychainPassword)
            Toggle("Keep the password in the Keychain", isOn: $model.config.server.useKeychainPassword)
        }
        SettingsSection("Chats", symbolName: "bubble.left.and.bubble.right",
                        footer: "Numbers of the public chats the bot enters each time it connects; 1 is the main chat. While the bot runs, the Live pane lists the chats by name and lets it join or leave them.") {
            ArrayField(title: "Joined at start", values: $model.config.server.channels)
        }
        SettingsSection("Reconnection", symbolName: "arrow.triangle.2.circlepath") {
            NumericField("Wait before retrying", value: $model.config.server.reconnectDelay, suffix: "seconds")
            IntField("Attempts", value: $model.config.server.maxReconnectAttempts, suffix: "0 = keep trying")
        }
    }
}

// MARK: - Identity

struct IdentityPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    var body: some View {
        SettingsSection("Profile", symbolName: "person.crop.circle", intro: "How the bot appears to the people on the server.",
                        footer: "Nick, status and icon change on the server as soon as you save, without reconnecting.") {
            LabeledContent("Icon") {
                HStack(spacing: 10) {
                    IdentityIconPreview(image: model.identityIconImage)
                    Button("Choose…") { model.chooseIdentityIcon() }
                    Button(role: .destructive) {
                        model.clearIdentityIcon()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(model.config.identity.icon == nil)
                    .help("Back to the default Wired icon")
                }
            }
            TextField("Nick", text: $model.config.identity.nick)
            TextField("Status", text: $model.config.identity.status, prompt: Text("Shown under the nick"))
        }
        SettingsSection("What the bot knows about itself", symbolName: "text.quote",
                        footer: "Placed before the system prompt. Leave it empty for the built-in introduction (name, server, model, what the bot can do).") {
            PromptEditor(text: Binding(
                get: { model.config.identity.identityPreamble ?? "" },
                set: { model.config.identity.identityPreamble = $0.isEmpty ? nil : $0 }
            ), height: 120)
            LabeledContent("Values") {
                TokenHelp(tokens: ["{nick}", "{model}", "{provider}", "{status}", "{server}"])
            }
        }
    }
}

/// A few lines of free text in a form row, on the row's own background.
struct PromptEditor: View {
    @Binding var text: String
    let height: CGFloat

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(height: height)
    }
}

// MARK: - Trigger editor

struct TriggerEditor: View {
    @Binding var trigger: TriggerConfig

    private var isMessageTrigger: Bool {
        !Set(trigger.eventTypes).isDisjoint(with: ["chat", "private", "all"])
    }

    var body: some View {
        SettingsSection("When", symbolName: "bolt") {
            TextField("Name", text: $trigger.name)
            TriggerEventTypesPicker(values: $trigger.eventTypes)
            VStack(alignment: .leading, spacing: 4) {
                TextField(text: $trigger.pattern, prompt: Text(".*")) {
                    Text("Pattern").font(.body)
                }
                .font(.system(.body, design: .monospaced))
                if let problem = patternProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else {
                    Hint(isMessageTrigger
                         ? "A regular expression matched against the message. ^!ping$ is the message “!ping” alone; .* is any message."
                         : "A regular expression matched against what the event is about (a nick, a file name, a subject…). .* fires every time.")
                }
            }
            Toggle("Enabled", isOn: $trigger.isEnabled)
            Toggle("Case sensitive", isOn: $trigger.caseSensitive)
            NumericField("Cooldown", value: $trigger.cooldownSeconds, suffix: "seconds before it can fire again")
        }

        SettingsSection("Then", symbolName: "text.bubble") {
            Picker("Action", selection: $trigger.useLLM) {
                Text("Say a fixed text").tag(false)
                Text("Ask the model").tag(true)
            }
            .pickerStyle(.segmented)

            if trigger.useLLM {
                TextField("Instruction", text: Binding(
                    get: { trigger.llmPromptPrefix ?? "" },
                    set: { trigger.llmPromptPrefix = $0.isEmpty ? nil : $0 }
                ), prompt: Text("Optional, placed before what triggered it"))
            } else {
                TextField("Text", text: Binding(
                    get: { trigger.response ?? "" },
                    set: { trigger.response = $0.isEmpty ? nil : $0 }
                ), prompt: Text("What the bot says"))
            }
            LabeledContent("Values") {
                TokenHelp(tokens: tokens)
            }
        }
    }

    private var patternProblem: String? {
        do {
            _ = try NSRegularExpression(pattern: trigger.pattern)
            return nil
        } catch {
            return "This is not a valid regular expression: the trigger will never fire."
        }
    }

    /// The values of the selected events, then those every template has.
    private var tokens: [String] {
        var seen: Set<String> = []
        let own = TriggerConfig.eventTypes
            .filter { trigger.eventTypes.contains($0.id) }
            .flatMap(\.variables)
        return (own + ["bot", "server", "model", "time", "date"])
            .filter { seen.insert($0).inserted }
            .map { "{\($0)}" }
    }
}

// MARK: - Service

struct ServicePane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    @State private var showUninstallConfirmation = false

    var body: some View {
        SettingsSection("Background service", symbolName: "gearshape.2", intro: "The bot runs in the background as a launchd agent of your account; this window can be closed.") {
            LabeledContent {
                Button("Install") { Task { await model.installBot() } }
                    .disabled(model.installState != .uninstalled || model.isBusy)
                Button("Uninstall…", role: .destructive) { showUninstallConfirmation = true }
                    .disabled(model.installState == .running || model.installState == .uninstalled || model.isBusy)
            } label: {
                HStack(spacing: 8) {
                    StatusDot(color: model.botStatusColor)
                    Text(model.botStatusTitle)
                }
            }
            Toggle("Start the bot when I log in", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.toggleLaunchAtLogin($0) }
            ))
        }
        .confirmationDialog("Uninstall the bot?", isPresented: $showUninstallConfirmation) {
            Button("Uninstall", role: .destructive) { Task { await model.uninstallBot() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its program, its configuration (the model's API key included), its logs, its launch agent and the server password kept in the Keychain are removed from this Mac.")
        }

        SettingsSection("Files", symbolName: "folder",
                        footer: "The configuration holds the model's API key: it is readable by your account only.") {
            PathRow(title: "Configuration", value: model.configURL.path)
            PathRow(title: "Program", value: model.binaryURL.path)
            PathRow(title: "Launch agent", value: model.launchAgentPlistURL.path)
            PathRow(title: "Folder", value: model.applicationSupportURL.path)
            PathRow(title: "PID file", value: model.config.daemon.pidFile)
            HStack {
                Button("Show in Finder") { model.revealRuntimeFolder() }
                Button("Open Configuration File") { model.openConfigFile() }
                Spacer()
            }
        }

        SettingsSection("Logging", symbolName: "doc.text",
                        footer: "Debug and Verbose write every message the bot reads, private ones included. Keep Info unless you are looking for a problem.") {
            Picker("Level", selection: $model.config.daemon.logLevel) {
                ForEach(["VERBOSE", "DEBUG", "INFO", "WARNING", "ERROR"], id: \.self) { Text($0.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            PathField(title: "Extra log file", path: Binding(
                get: { model.config.daemon.logFile ?? "" },
                set: { model.config.daemon.logFile = $0.isEmpty ? nil : $0 }
            )) { model.chooseLogFile() }
        }
    }
}

extension View {
    /// Keeps the end of a scroll view in sight as lines are added, while the reader is at the end.
    ///
    /// Done with the scroll view's own anchor: asking a `ScrollViewReader` to scroll can, on
    /// macOS, move the whole window content under its toolbar.
    ///
    /// - Parameter shortFromTop: content shorter than the view starts at the top, as a log reads,
    ///   instead of resting at the bottom (macOS 15).
    @ViewBuilder
    func staysAtBottom(_ enabled: Bool = true, shortFromTop: Bool = false) -> some View {
        if #available(macOS 15.0, *), shortFromTop {
            defaultScrollAnchor(enabled ? .bottom : nil, for: .initialOffset)
                .defaultScrollAnchor(enabled ? .bottom : nil, for: .sizeChanges)
                .defaultScrollAnchor(.top, for: .alignment)
        } else if #available(macOS 14.0, *) {
            defaultScrollAnchor(enabled ? .bottom : nil)
        } else {
            self
        }
    }
}
