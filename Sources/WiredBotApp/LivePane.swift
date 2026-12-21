import AppKit
import SwiftUI
import WiredBotCore

/// The chats as the bot sees them, with the means to act in its place: speak, act, write to
/// somebody in private, join or leave a chat.
struct LivePane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    @State private var selectedChat: UInt32?
    @State private var draft = ""
    @State private var asAction = false
    @State private var privateTarget: BotStatus.User?
    @FocusState private var composerFocused: Bool

    private var chat: BotStatus.Chat? {
        model.chats.first { $0.id == selectedChat } ?? model.chats.first { $0.joined } ?? model.chats.first
    }

    private var entries: [BotActivity] {
        guard let chat else { return model.activity }
        return model.activity.filter { $0.chat == nil || $0.chat == chat.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Header(title: "Live", subtitle: "What the bot sees and says, as it happens. What you type here is sent under its name.")
            if !model.isBotAlive {
                Placeholder(symbolName: "moon.zzz", title: "The bot is not running",
                            message: "Start it to follow its chats and speak in its place.")
            } else if !model.isConnected {
                Placeholder(symbolName: "wifi.exclamationmark", title: model.overallShortTitle,
                            message: "The chats appear as soon as the bot is connected.")
            } else {
                chatBar
                HStack(alignment: .top, spacing: 12) {
                    feed
                    userList
                        .frame(width: 190)
                }
                composer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Chat bar

    private var chatBar: some View {
        HStack(spacing: 10) {
            Picker("", selection: Binding(get: { chat?.id }, set: { selectedChat = $0 })) {
                ForEach(model.chats) { chat in
                    Label(chat.name, systemImage: chat.joined ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                        .tag(Optional(chat.id))
                }
            }
            .labelsHidden()
            .frame(maxWidth: 260)

            if let chat {
                if let topic = chat.topic, !topic.isEmpty {
                    Label(topic, systemImage: "text.quote")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(topic)
                }
                Spacer()
                Button {
                    model.toggleJoinAtStart(chat.id)
                } label: {
                    Image(systemName: model.joinsAtStart(chat.id) ? "pin.fill" : "pin")
                }
                .help(model.joinsAtStart(chat.id) ? "Joined each time the bot connects. Click to stop." : "Join this chat each time the bot connects")
                Button {
                    model.send(BotCommand(chat.joined ? .leave : .join, chat: chat.id))
                } label: {
                    Label(chat.joined ? "Leave Chat" : "Join Chat",
                          systemImage: chat.joined ? "rectangle.portrait.and.arrow.right" : "arrow.right.to.line")
                }
            }
        }
    }

    // MARK: Feed

    private var feed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if entries.isEmpty {
                        Text("Nothing yet. Messages appear here as they arrive.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 30)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(entries) { entry in
                        ActivityRow(entry: entry, botNick: model.config.identity.nick)
                            .id(entry.id)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            .onChange(of: entries.last?.id) { last in
                guard let last else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onAppear {
                if let last = entries.last?.id { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    // MARK: Users

    private var userList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(chat?.joined == true ? "\(chat?.users.count ?? 0) present" : "Not in this chat")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(chat?.users ?? []) { user in
                        let isBot = user.nick == model.config.identity.nick
                        HStack(spacing: 6) {
                            Circle()
                                .fill(isBot ? Color.accentColor : Color.green)
                                .frame(width: 6, height: 6)
                            Text(user.nick)
                                .lineLimit(1)
                                .fontWeight(isBot ? .semibold : .regular)
                            Spacer(minLength: 0)
                            if privateTarget?.id == user.id {
                                Image(systemName: "envelope.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .background(privateTarget?.id == user.id ? Color.accentColor.opacity(0.12) : Color.clear)
                        .onTapGesture {
                            guard !isBot else { return }
                            privateTarget = privateTarget?.id == user.id ? nil : user
                            composerFocused = true
                        }
                        .contextMenu {
                            if !isBot {
                                Button("Write to \(user.nick) in Private") {
                                    privateTarget = user
                                    composerFocused = true
                                }
                                Button("Mention \(user.nick)") {
                                    draft = draft.isEmpty ? "\(user.nick): " : draft + " \(user.nick)"
                                    composerFocused = true
                                }
                            }
                        }
                        .help(isBot ? "The bot" : "Click to write to \(user.nick) in private")
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    // MARK: Composer

    private var canSend: Bool {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return privateTarget != nil || chat?.joined == true
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let target = privateTarget {
                    HStack(spacing: 4) {
                        Image(systemName: "envelope.fill")
                        Text("Private to \(target.nick)")
                        Button {
                            privateTarget = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .help("Back to the chat")
                    }
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                } else {
                    Picker("", selection: $asAction) {
                        Text("Say").tag(false)
                        Text("Action").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Action sends the text as “\(model.config.identity.nick) does something”.")
                }

                TextField(placeholder, text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($composerFocused)
                    .onSubmit(sendDraft)
                    .disabled(privateTarget == nil && chat?.joined != true)

                Button(action: sendDraft) {
                    Image(systemName: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Send as \(model.config.identity.nick)")
            }
            Text("Sent as written, under the bot's name: people cannot tell it from the bot. Private messages are never shown here, yours included.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var placeholder: String {
        if let target = privateTarget { return "Message to \(target.nick), as \(model.config.identity.nick)" }
        guard let chat, chat.joined else { return "Join the chat to speak in it" }
        return asAction ? "\(model.config.identity.nick) …" : "Speak in \(chat.name) as \(model.config.identity.nick)"
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let target = privateTarget {
            model.send(BotCommand(.privateMessage, user: target.id, text: text))
        } else if let chat, chat.joined {
            model.send(BotCommand(asAction ? .me : .say, chat: chat.id, text: text))
        } else {
            return
        }
        draft = ""
    }
}

private struct ActivityRow: View {
    let entry: BotActivity
    let botNick: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.date, format: .dateTime.hour().minute())
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 40, alignment: .leading)
            content
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var content: some View {
        let nick = entry.nick ?? ""
        switch entry.kind {
        case .say:
            (Text(nick).fontWeight(.semibold) + Text("  ") + Text(entry.text ?? ""))
        case .action:
            Text("• \(nick) \(entry.text ?? "")").italic()
        case .botSay:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                (Text(nick).fontWeight(.semibold).foregroundColor(.accentColor) + Text("  ") + Text(entry.text ?? ""))
                if entry.byOperator == true { OperatorTag() }
            }
        case .botAction:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("• \(nick) \(entry.text ?? "")").italic().foregroundColor(.accentColor)
                if entry.byOperator == true { OperatorTag() }
            }
        case .join:
            Label("\(nick) joined", systemImage: "arrow.right.circle").foregroundStyle(.secondary).font(.callout)
        case .leave:
            Label(entry.text.map { "\(nick) \($0)" } ?? "\(nick) left", systemImage: "arrow.left.circle")
                .foregroundStyle(.secondary).font(.callout)
        case .topic:
            Label("\(nick) changed the topic: \(entry.text ?? "")", systemImage: "text.quote")
                .foregroundStyle(.secondary).font(.callout)
        case .privateIn:
            Label("\(nick) wrote to the bot in private", systemImage: "envelope")
                .foregroundStyle(.secondary).font(.callout)
        case .privateOut:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label("Private message sent to \(nick)", systemImage: "envelope.arrow.triangle.branch")
                    .foregroundStyle(.secondary).font(.callout)
                if entry.byOperator == true { OperatorTag() }
            }
        case .system:
            Label(entry.text ?? "", systemImage: "info.circle").foregroundStyle(.secondary).font(.callout)
        case .error:
            Label(entry.text ?? "", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
        }
    }
}

private struct OperatorTag: View {
    var body: some View {
        Text("you")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
            .help("Typed here by you, sent under the bot's name")
    }
}

struct Placeholder: View {
    let symbolName: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbolName)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.title3.weight(.medium))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
