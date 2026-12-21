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
            VStack(spacing: 0) {
                SidebarIdentity()
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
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
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if model.hasUnsavedChanges { unsavedBar }
                }
                .animation(.easeOut(duration: 0.18), value: model.hasUnsavedChanges)
        }
        .navigationTitle(pane.title)
        .navigationSubtitle(model.config.identity.nick)
        .toolbar {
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

    @ViewBuilder
    private var detail: some View {
        if pane.fillsWindow {
            // Sized by the window, never the other way round: left to itself, a pane that is not
            // in a scroll view makes the window as tall as it would like to be, and the window
            // content then slides under the toolbar.
            GeometryReader { proxy in
                paneView
                    .padding(20)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        } else {
            ScrollView {
                paneView
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(24)
            }
        }
    }

    @ViewBuilder
    private var paneView: some View {
        switch pane {
        case .overview: OverviewPane(open: { selectedPane = $0 })
        case .live: LivePane()
        case .server: ServerPane()
        case .identity: IdentityPane()
        case .llm: LLMPane()
        case .behavior: BehaviorPane()
        case .memory: MemoryPane()
        case .triggers: TriggersPane()
        case .daemon: ServicePane()
        case .logs: LogsPane()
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

    /// Changes are kept while moving between panes; this bar is where they are saved or dropped.
    private var unsavedBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "pencil.circle.fill")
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
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// The bot, at the top of the sidebar: who it is and how it is doing, on every pane.
private struct SidebarIdentity: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    var body: some View {
        HStack(spacing: 10) {
            BotAvatar(image: model.identityIconImage, size: 36)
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
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

enum BotSettingsPane: String, CaseIterable, Identifiable {
    case overview, live
    case server, identity, llm, behavior, memory, triggers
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
            case .configuration: return [.server, .identity, .llm, .behavior, .memory, .triggers]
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
        case .triggers: return "bolt"
        case .daemon: return "gearshape.2"
        case .logs: return "doc.text.magnifyingglass"
        }
    }

    /// Panes that manage their own scrolling and use the whole window.
    var fillsWindow: Bool { self == .live || self == .logs }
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

struct Header: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.title2.weight(.semibold))
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 2)
    }
}

/// A titled card. Every group of settings and every block of the overview is one.
struct SettingsSection<Content: View>: View {
    let title: String
    var symbolName: String?
    @ViewBuilder let content: Content

    init(_ title: String, symbolName: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbolName = symbolName
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let symbolName {
                    Image(systemName: symbolName)
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.headline)
            }
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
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
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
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
        VStack(alignment: .leading, spacing: 16) {
            Header(title: "Server", subtitle: "Where the bot connects, and with which account.")
            SettingsSection("Connection", symbolName: "network") {
                FieldRow("Address") {
                    TextField("wired://login@host:4871", text: $model.config.server.url)
                        .textFieldStyle(.roundedBorder)
                }
                FieldRow("Password") {
                    VStack(alignment: .leading, spacing: 6) {
                        SecureField("Password of the bot's account", text: $model.serverPassword)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!model.config.server.useKeychainPassword)
                        Toggle("Keep the password in the Keychain", isOn: $model.config.server.useKeychainPassword)
                        Hint("Off, the password is read from the address above, where it is written in clear.")
                    }
                }
            }
            SettingsSection("Chats", symbolName: "bubble.left.and.bubble.right") {
                ArrayField(title: "Joined at start", values: $model.config.server.channels)
                Hint("Numbers of the public chats the bot enters each time it connects; 1 is the main chat. While the bot runs, the Live pane lists the chats by name and lets it join or leave them.")
            }
            SettingsSection("Reconnection", symbolName: "arrow.triangle.2.circlepath") {
                NumericField("Wait before retrying", value: $model.config.server.reconnectDelay, suffix: "seconds")
                IntField("Attempts", value: $model.config.server.maxReconnectAttempts, suffix: "0 = keep trying")
            }
        }
    }
}

// MARK: - Identity

struct IdentityPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Header(title: "Identity", subtitle: "How the bot appears to the people on the server.")
            SettingsSection("Profile", symbolName: "person.crop.circle") {
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 8) {
                        IdentityIconPreview(image: model.identityIconImage)
                        HStack(spacing: 6) {
                            Button("Choose…") { model.chooseIdentityIcon() }
                            Button(role: .destructive) {
                                model.clearIdentityIcon()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(model.config.identity.icon == nil)
                            .help("Back to the default Wired icon")
                        }
                        .controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        FieldRow("Nick") {
                            TextField("Nick", text: $model.config.identity.nick)
                                .textFieldStyle(.roundedBorder)
                        }
                        FieldRow("Status") {
                            TextField("Shown under the nick", text: $model.config.identity.status)
                                .textFieldStyle(.roundedBorder)
                        }
                        Hint("Nick, status and icon change on the server as soon as you save, without reconnecting.")
                    }
                }
            }
            SettingsSection("What the bot knows about itself", symbolName: "text.quote") {
                TextEditor(text: Binding(
                    get: { model.config.identity.identityPreamble ?? "" },
                    set: { model.config.identity.identityPreamble = $0.isEmpty ? nil : $0 }
                ))
                .font(.body)
                .frame(height: 120)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                Hint("Placed before the system prompt. Leave it empty for the built-in introduction (name, server, model, what the bot can do).")
                TokenHelp(tokens: ["{nick}", "{model}", "{provider}", "{status}", "{server}"])
            }
        }
    }
}

// MARK: - Trigger editor

struct TriggerEditor: View {
    @Binding var trigger: TriggerConfig
    let delete: () -> Void

    private var isMessageTrigger: Bool {
        !Set(trigger.eventTypes).isDisjoint(with: ["chat", "private", "all"])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSection("When", symbolName: "bolt") {
                FieldRow("Name") {
                    TextField("Name", text: $trigger.name)
                        .textFieldStyle(.roundedBorder)
                }
                TriggerEventTypesPicker(values: $trigger.eventTypes)
                FieldRow("Pattern") {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(".*", text: $trigger.pattern)
                            .textFieldStyle(.roundedBorder)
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
                }
                FieldRow("Options") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Enabled", isOn: $trigger.isEnabled)
                        Toggle("Case sensitive", isOn: $trigger.caseSensitive)
                    }
                }
                NumericField("Cooldown", value: $trigger.cooldownSeconds, suffix: "seconds before it can fire again")
            }

            SettingsSection("Then", symbolName: "text.bubble") {
                Picker("", selection: $trigger.useLLM) {
                    Text("Say a fixed text").tag(false)
                    Text("Ask the model").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if trigger.useLLM {
                    FieldRow("Instruction") {
                        TextField("Optional, placed before what triggered it", text: Binding(
                            get: { trigger.llmPromptPrefix ?? "" },
                            set: { trigger.llmPromptPrefix = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                } else {
                    FieldRow("Text") {
                        TextField("What the bot says", text: Binding(
                            get: { trigger.response ?? "" },
                            set: { trigger.response = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }
                FieldRow("Values") {
                    TokenHelp(tokens: tokens)
                }
            }

            HStack {
                Button(role: .destructive, action: delete) {
                    Label("Delete Trigger", systemImage: "trash")
                }
                Spacer()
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Header(title: "Service", subtitle: "The bot runs in the background as a launchd agent of your account; this window can be closed.")
            SettingsSection("Background service", symbolName: "gearshape.2") {
                HStack(spacing: 10) {
                    StatusDot(color: model.botStatusColor)
                    Text(model.botStatusTitle)
                    Spacer()
                    Button("Install") { Task { await model.installBot() } }
                        .disabled(model.installState != .uninstalled || model.isBusy)
                    Button("Uninstall", role: .destructive) { Task { await model.uninstallBot() } }
                        .disabled(model.installState == .running || model.installState == .uninstalled || model.isBusy)
                }
                Toggle("Start the bot when I log in", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.toggleLaunchAtLogin($0) }
                ))
            }

            SettingsSection("Files", symbolName: "folder") {
                PathRow(title: "Configuration", value: model.configURL.path)
                PathRow(title: "Program", value: model.binaryURL.path)
                PathRow(title: "Launch agent", value: model.launchAgentPlistURL.path)
                PathRow(title: "Folder", value: model.applicationSupportURL.path)
                HStack {
                    Button("Show in Finder") { model.revealRuntimeFolder() }
                    Button("Open Configuration File") { model.openConfigFile() }
                }
                Hint("The configuration holds the model's API key: it is readable by your account only.")
            }

            SettingsSection("Logging", symbolName: "doc.text") {
                FieldRow("Level") {
                    Picker("", selection: $model.config.daemon.logLevel) {
                        ForEach(["VERBOSE", "DEBUG", "INFO", "WARNING", "ERROR"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Hint("Debug and Verbose write every message the bot reads, private ones included. Keep Info unless you are looking for a problem.")
                PathField(title: "Extra log file", path: Binding(
                    get: { model.config.daemon.logFile ?? "" },
                    set: { model.config.daemon.logFile = $0.isEmpty ? nil : $0 }
                )) {}
                PathField(title: "PID file", path: $model.config.daemon.pidFile) {}
            }
        }
    }
}

extension View {
    /// Keeps the end of a scroll view in sight as lines are added, while the reader is at the end.
    ///
    /// Done with the scroll view's own anchor: asking a `ScrollViewReader` to scroll can, on
    /// macOS, move the whole window content under its toolbar.
    @ViewBuilder
    func staysAtBottom(_ enabled: Bool = true) -> some View {
        if #available(macOS 14.0, *) {
            defaultScrollAnchor(enabled ? .bottom : nil)
        } else {
            self
        }
    }
}
