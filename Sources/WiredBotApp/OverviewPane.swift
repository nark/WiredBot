import AppKit
import SwiftUI
import WiredBotCore

/// The bot at a glance: is it up, what is it doing, and the few actions needed most often.
struct OverviewPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    let open: (BotSettingsPane) -> Void

    private var counters: BotStatus.Counters? { model.liveStatus?.counters }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            hero

            if let counters {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    if let started = model.liveStatus?.started {
                        StatTile(title: "Running for", symbolName: "clock") {
                            Text(started, style: .relative)
                        }
                    }
                    StatTile(title: "Messages read", symbolName: "text.bubble") { Text("\(counters.messagesSeen)") }
                    StatTile(title: "Replies sent", symbolName: "arrowshape.turn.up.left") { Text("\(counters.repliesSent)") }
                    StatTile(title: "Triggers fired", symbolName: "bolt") { Text("\(counters.triggersFired)") }
                    StatTile(title: "Model calls", symbolName: "brain.head.profile",
                             note: counters.llmErrors > 0 ? "\(counters.llmErrors) failed" : nil,
                             noteColor: .red) {
                        Text("\(counters.llmCalls)")
                    }
                    if let seconds = counters.lastLLMSeconds {
                        StatTile(title: "Last answer in", symbolName: "timer") {
                            Text(String(format: "%.1f s", seconds))
                        }
                    }
                }
            }

            if let error = counters?.lastError {
                SettingsSection("Last problem", symbolName: "exclamationmark.triangle") {
                    Text(error)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let date = counters?.lastErrorDate {
                        Text(date, format: .dateTime.hour().minute().second())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Open Logs") { open(.logs) }
                }
            }

            if model.isConnected {
                SettingsSection("Chats", symbolName: "bubble.left.and.bubble.right") {
                    if model.chats.isEmpty {
                        Hint("The server has not listed its chats yet.")
                    }
                    ForEach(model.chats) { chat in
                        ChatRow(chat: chat)
                        if chat.id != model.chats.last?.id { Divider() }
                    }
                    HStack {
                        Button("Open Live View") { open(.live) }
                        Spacer()
                        Button {
                            model.send(BotCommand(.reconnect))
                        } label: {
                            Label("Reconnect", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .help("Drop the connection and connect again")
                    }
                    .padding(.top, 2)
                }
            }

            SettingsSection("Model", symbolName: "brain.head.profile") {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.config.llm.model.isEmpty ? "No model chosen" : model.config.llm.model)
                            .font(.body.weight(.medium))
                        Text(model.providerTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(model.providerStatus.title,
                          systemImage: model.providerStatus.isAvailable ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(model.providerStatus.color)
                        .font(.callout)
                    Button("Check") { Task { await model.checkProvider() } }
                    Button("Settings") { open(.llm) }
                }
            }

            SettingsSection("Triggers", symbolName: "bolt") {
                let enabled = model.config.triggers.filter(\.isEnabled)
                HStack {
                    Text("\(enabled.count) of \(model.config.triggers.count) switched on")
                    Spacer()
                    Button("Edit Triggers") { open(.triggers) }
                }
                if !enabled.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(enabled, id: \.name) { trigger in
                            Text(trigger.name)
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        }
                    }
                }
            }
        }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 16) {
            BotAvatar(image: model.identityIconImage, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.config.identity.nick.isEmpty ? "Wired Bot" : model.config.identity.nick)
                    .font(.title.weight(.semibold))
                HStack(spacing: 6) {
                    StatusDot(color: model.overallColor, pulses: model.liveStatus?.state == .connecting)
                    Text(heroLine)
                        .foregroundStyle(.secondary)
                    if let since = model.liveStatus?.since, model.isConnected {
                        Text("·").foregroundStyle(.tertiary)
                        Text(since, style: .relative).foregroundStyle(.tertiary)
                    }
                }
                .font(.callout)
                if model.isRunningOutsideApp {
                    Label("Started outside this application (process \(model.liveStatus?.pid ?? 0)). You can drive it from here; start and stop it where it was started.",
                          systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                if model.installState == .uninstalled && !model.isBotAlive {
                    Button {
                        Task { await model.installBot() }
                    } label: {
                        Label("Install the Bot", systemImage: "arrow.down.circle.fill")
                            .frame(minWidth: 120)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy)
                } else if !model.isRunningOutsideApp {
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
                            .frame(minWidth: 90)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .tint(model.installState == .running ? .red : .accentColor)
                    .disabled(model.isBusy)
                }
                if model.isBusy { ProgressView().controlSize(.small) }
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [model.overallColor.opacity(0.16), Color(nsColor: .controlBackgroundColor)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var heroLine: String {
        guard let status = model.liveStatus else {
            switch model.installState {
            case .running: return "Starting…"
            case .installed, .stopped: return "Stopped"
            case .uninstalled: return "Not installed on this Mac yet"
            }
        }
        switch status.state {
        case .connected: return "Online on \(status.serverName ?? status.server)"
        case .connecting: return "Connecting to \(status.server)…"
        case .disconnected: return "Lost \(status.server), trying again"
        case .refused: return "The identity of \(status.server) has changed: not connecting"
        }
    }
}

/// One chat of the server: who is there, and whether the bot is.
struct ChatRow: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    let chat: BotStatus.Chat

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: chat.joined ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                .foregroundStyle(chat.joined ? Color.accentColor : Color.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.name)
                    .font(.body.weight(.medium))
                Text(chat.joined
                     ? "\(chat.users.count) present" + ((chat.topic ?? "").isEmpty ? "" : " · \(chat.topic ?? "")")
                     : "The bot is not in this chat")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                model.toggleJoinAtStart(chat.id)
            } label: {
                Image(systemName: model.joinsAtStart(chat.id) ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help(model.joinsAtStart(chat.id) ? "Joined each time the bot connects. Click to stop." : "Join this chat each time the bot connects")
            Button(chat.joined ? "Leave" : "Join") {
                model.send(BotCommand(chat.joined ? .leave : .join, chat: chat.id))
            }
            .frame(minWidth: 60)
        }
        .padding(.vertical, 2)
    }
}

struct StatTile<Value: View>: View {
    let title: String
    let symbolName: String
    var note: String?
    var noteColor: Color = .secondary
    @ViewBuilder let value: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbolName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            value
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(noteColor)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}
