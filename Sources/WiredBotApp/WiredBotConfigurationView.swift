import AppKit
import SwiftUI
import WiredBotCore

struct IdentityIconPreview: View {
    let image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(5)
            } else {
                Image(systemName: "person.crop.square")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 44, height: 44)
    }
}

struct LLMPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    private let providers = ["ollama", "openai", "anthropic"]

    /// The provider as the bot understands it: `claude` is Anthropic, `groq` an OpenAI-compatible
    /// service. A name the bot does not know stays as written.
    private var provider: String { model.canonicalProvider }

    private var modelPrompt: String {
        switch provider {
        case "ollama": return "As listed by “ollama list”"
        case "anthropic": return "For example claude-haiku-5-5"
        default: return "As named by the service"
        }
    }

    private var providerFooter: String? {
        let written = model.config.llm.provider
        if LLMProviderFactory.canonicalName(of: written) == nil {
            return "“\(written)” is not a provider the bot knows: choose one above."
        }
        if written.lowercased() != provider {
            return "The configuration file says “\(written)”, which the bot treats as \(WiredBotAppViewModel.providerName(provider))."
        }
        return nil
    }

    var body: some View {
        SettingsSection("Provider", symbolName: "brain.head.profile", intro: "The language model that writes the bot's answers.", footer: providerFooter) {
            // Only a choice made here swaps the fields: a configuration loaded from disk keeps its own.
            Picker("Service", selection: Binding(
                get: { provider },
                set: { new in
                    let old = model.config.llm.provider
                    model.config.llm.provider = new
                    model.llmProviderChanged(from: old, to: new)
                }
            )) {
                ForEach(providers, id: \.self) { Text(WiredBotAppViewModel.providerName($0)).tag($0) }
            }
            .pickerStyle(.segmented)

            // Anthropic has one fixed address; the two others are reached where you say.
            if provider != "anthropic" {
                TextField("Address", text: $model.config.llm.endpoint,
                          prompt: Text(provider == "ollama" ? "http://localhost:11434" : "Base URL, without /v1"))
            }
            TextField("Model", text: $model.config.llm.model, prompt: Text(modelPrompt))
            SecureField("API key", text: Binding(
                get: { model.config.llm.apiKey ?? "" },
                set: { model.config.llm.apiKey = $0.isEmpty ? nil : $0 }
            ), prompt: Text(provider == "ollama" ? "Optional" : "Required"))
            .onChange(of: model.config.llm.endpoint) { _ in model.llmSettingsEdited() }
            .onChange(of: model.config.llm.model) { _ in model.llmSettingsEdited() }
            .onChange(of: model.config.llm.apiKey) { _ in model.llmSettingsEdited() }

            LabeledContent {
                Button("Check Provider") {
                    Task { await model.checkProvider() }
                }
            } label: {
                Label(model.providerStatus.title, systemImage: model.providerStatus.isAvailable ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(model.providerStatus.color)
            }
        }

        SettingsSection("Generation", symbolName: "slider.horizontal.3") {
            NumericField("Temperature", value: $model.config.llm.temperature, suffix: "0.0 - 1.0")
            IntField("Max tokens", value: $model.config.llm.maxTokens)
            IntField("Context messages", value: $model.config.llm.contextMessages)
            NumericField("Timeout", value: $model.config.llm.timeoutSeconds, suffix: "seconds")
            NumericField("Context max age", value: $model.config.llm.contextMaxAgeSeconds, suffix: "seconds, 0 = no expiry")
            Toggle("Summarize old context", isOn: $model.config.llm.enableSummarization)
        }

        SettingsSection("Attachments", symbolName: "paperclip") {
            ExplainedToggle("The model can read attached files",
                            detail: "The text of PDF and text files sent in chat or in private is given to the model (two a message at most, the first 12,000 characters of each). It leaves for the model's provider, which may keep it under its own terms; the bot itself does not. Tell your users.",
                            isOn: $model.config.llm.documents)
            ExplainedToggle("The model can see images",
                            detail: "Images sent in chat or in private are shown to the model (two a message at most, those the server gives a preview of). Leave it off for a model that cannot see: it would refuse the whole request.",
                            isOn: $model.config.llm.vision)
        }

        SettingsSection("System prompt", symbolName: "text.alignleft") {
            PromptEditor(text: $model.config.llm.systemPrompt, height: 180)
        }
    }
}

struct BehaviorPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    var body: some View {
        SettingsSection("Replies", symbolName: "arrowshape.turn.up.left", intro: "Rules that decide when the bot speaks.") {
            Toggle("Respond to mentions", isOn: $model.config.behavior.respondToMentions)
            Toggle("Respond to all public messages", isOn: $model.config.behavior.respondToAll)
            Toggle("Respond to private messages", isOn: $model.config.behavior.respondToPrivateMessages)
            Toggle("Continue active conversations", isOn: $model.config.behavior.respondToConversation)
            Toggle("Respond after bot posts", isOn: $model.config.behavior.respondAfterBotPost)
            Toggle("Reply in the user's language", isOn: $model.config.behavior.respondInUserLanguage)
            Toggle("Allow Markdown in replies (bold, italic, code)", isOn: $model.config.behavior.allowMarkdown)
            Toggle("Ignore own messages", isOn: $model.config.behavior.ignoreOwnMessages)
        }

        SettingsSection("Limits and filters", symbolName: "line.3.horizontal.decrease.circle") {
            NumericField("Rate limit", value: $model.config.behavior.rateLimitSeconds, suffix: "seconds")
            IntField("Max message length", value: $model.config.behavior.maxResponseLength)
            IntField("Max messages per reply", value: $model.config.behavior.maxResponseParts)
            NumericField("Thread timeout", value: $model.config.behavior.threadTimeoutSeconds, suffix: "seconds")
            StringArrayField(title: "Mention keywords", values: $model.config.behavior.mentionKeywords)
            StringArrayField(title: "Ignored nicks", values: $model.config.behavior.ignoredNicks)
        }

        SettingsSection("Spontaneous replies", symbolName: "sparkles") {
            Toggle("Allow spontaneous interjections", isOn: $model.config.behavior.spontaneousReply)
            IntField("Check interval", value: $model.config.behavior.spontaneousCheckInterval, suffix: "messages")
            NumericField("Cooldown", value: $model.config.behavior.spontaneousCooldownSeconds, suffix: "seconds")
        }
    }
}

struct MemoryPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel

    private var conversationsPath: String {
        model.configURL.deletingPathExtension().path + ".conversations.json"
    }

    var body: some View {
        SettingsSection("Conversations", symbolName: "person.2", intro: "Whose conversation the bot remembers, and for how long.") {
            ExplainedToggle("Keep one conversation per account",
                            detail: "Somebody who reconnects finds their conversation again. The bot's account needs the “get user info” privilege on the server; without it, a conversation ends when the user leaves.",
                            isOn: $model.config.memory.byAccount)
            VStack(alignment: .leading, spacing: 4) {
                StringArrayField(title: "Shared accounts", values: $model.config.memory.sharedAccounts)
                Hint("Accounts several people use at once, such as guest. Their conversations always end when the user leaves.")
            }
        }

        SettingsSection("Storage on disk", symbolName: "internaldrive",
                        footer: "The file holds what people told the bot, private messages included. Only conversations kept per account are written. Tell your users the bot remembers, and how to make it forget.") {
            Toggle("Keep conversations when the bot restarts", isOn: $model.config.memory.persist)
                .disabled(!model.config.memory.byAccount)
            NumericField("Keep for", value: $model.config.memory.retentionDays, suffix: "days")
                .disabled(!model.config.memory.persist || !model.config.memory.byAccount)
            PathRow(title: "File", value: conversationsPath)
        }

        SettingsSection("Forgetting", symbolName: "eraser",
                        footer: "Sent alone, in chat or in private, the command deletes the sender's conversations with the bot. Leave it empty to disable it.") {
            TextField("Command", text: $model.config.memory.forgetCommand, prompt: Text("!forget"))
            TextField("Answer", text: $model.config.memory.forgetReply)
        }
    }
}

struct TriggersPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    @AppStorage("wiredbot.triggers.sortColumn") private var persistedSortColumn = TriggerSortColumn.name.rawValue
    @AppStorage("wiredbot.triggers.sortOrder") private var persistedSortOrder = TriggerSortDirection.forward.rawValue
    @State private var searchText = ""
    @State private var selection: Int?
    @State private var editingIndex: Int?
    @State private var pendingDeleteIndex: Int?
    @State private var showDeleteConfirmation = false
    @State private var sortOrder = [KeyPathComparator(\TriggerListRow.name)]

    private var rows: [TriggerListRow] {
        let filteredRows: [TriggerListRow] = model.config.triggers.indices.compactMap { index in
            let trigger = model.config.triggers[index]
            guard matchesSearch(trigger) else { return nil }
            return TriggerListRow(index: index, trigger: trigger)
        }
        return filteredRows.sorted(using: sortOrder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Header(subtitle: "\(rows.count) visible of \(model.config.triggers.count) configured trigger(s). Triggers are tried in the order of the configuration file; double-click one to edit it.")

            HStack(spacing: 8) {
                Button {
                    let newIndex = model.config.triggers.count
                    model.config.triggers.append(TriggerConfig(name: "new-trigger", pattern: "^!command"))
                    selection = newIndex
                    editingIndex = newIndex
                } label: {
                    Label("Add", systemImage: "plus")
                }
                Button {
                    if let selection {
                        editingIndex = selection
                    }
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .disabled(selection == nil || !model.config.triggers.indices.contains(selection!))
                Button(role: .destructive) {
                    if let selection, model.config.triggers.indices.contains(selection) {
                        pendingDeleteIndex = selection
                        showDeleteConfirmation = true
                    }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(selection == nil || !model.config.triggers.indices.contains(selection!))
                let missing = TriggerConfig.missingDefaults(in: model.config.triggers)
                if !missing.isEmpty {
                    Menu {
                        Button("Add All (\(missing.count))") { model.config.triggers.append(contentsOf: missing) }
                        Divider()
                        ForEach(missing, id: \.name) { trigger in
                            Button("\(trigger.name) — \(trigger.eventTypes.map(triggerEventTitle).joined(separator: ", "))") {
                                model.config.triggers.append(trigger)
                            }
                        }
                    } label: {
                        Label("Add Defaults", systemImage: "wand.and.stars")
                    }
                    .fixedSize()
                    .help("Default triggers this configuration does not have yet. Those that speak unasked are added switched off.")
                }
                Spacer()
                TextField("Search triggers", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
            }

            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { row in
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { model.config.triggers.indices.contains(row.index) && model.config.triggers[row.index].isEnabled },
                            set: { if model.config.triggers.indices.contains(row.index) { model.config.triggers[row.index].isEnabled = $0 } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        Text(row.name)
                            .lineLimit(1)
                            .foregroundStyle(row.trigger.isEnabled ? .primary : .secondary)
                    }
                }
                TableColumn("Types", value: \.typesTitle) { row in
                    Text(row.typesTitle)
                        .lineLimit(1)
                }
                TableColumn("Pattern", value: \.pattern) { row in
                    Text(row.pattern)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1)
                }
                TableColumn("Action", value: \.actionTitle) { row in
                    Text(row.actionTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: Int.self) { indexes in
                if let index = indexes.first, model.config.triggers.indices.contains(index) {
                    Button("Edit") {
                        editingIndex = index
                    }
                    Button("Delete", role: .destructive) {
                        pendingDeleteIndex = index
                        showDeleteConfirmation = true
                    }
                }
            } primaryAction: { indexes in
                if let index = indexes.first, model.config.triggers.indices.contains(index) {
                    editingIndex = index
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.surfaceRadius, style: .continuous))
            .frame(maxHeight: .infinity)
            .onChange(of: searchText) { _ in
                if let selection, !rows.contains(where: { $0.id == selection }) {
                    self.selection = rows.first?.id
                }
            }
            .onChange(of: sortOrder) { newValue in
                persistSortOrder(newValue)
            }
            .onSubmit {
                editingIndex = selection ?? rows.first?.id
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            sortOrder = persistedSortComparators
        }
        .sheet(item: editingBinding) { item in
            TriggerEditorSheet(index: item.index)
                .environmentObject(model)
        }
        .confirmationDialog("Delete Trigger",
                            isPresented: $showDeleteConfirmation,
                            presenting: pendingDeleteIndex) { index in
            Button("Delete", role: .destructive) {
                deleteTrigger(at: index)
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteIndex = nil
            }
        } message: { index in
            Text("Delete “\(triggerName(at: index))”? This cannot be undone.")
        }
    }

    private var editingBinding: Binding<TriggerEditorItem?> {
        Binding(
            get: {
                guard let editingIndex,
                      model.config.triggers.indices.contains(editingIndex) else { return nil }
                return TriggerEditorItem(index: editingIndex)
            },
            set: { newValue in
                editingIndex = newValue?.index
            }
        )
    }

    private func matchesSearch(_ trigger: TriggerConfig) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let haystack = [
            trigger.name,
            trigger.pattern,
            trigger.eventTypes.joined(separator: " "),
            trigger.response ?? "",
            trigger.llmPromptPrefix ?? ""
        ].joined(separator: " ").lowercased()
        return haystack.contains(query.lowercased())
    }

    private func deleteTrigger(at index: Int) {
        guard model.config.triggers.indices.contains(index) else { return }
        model.config.triggers.remove(at: index)
        selection = nil
        pendingDeleteIndex = nil
    }

    private func triggerName(at index: Int) -> String {
        guard model.config.triggers.indices.contains(index) else { return "this trigger" }
        let name = model.config.triggers[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Untitled trigger" : name
    }

    private var persistedSortComparators: [KeyPathComparator<TriggerListRow>] {
        let column = TriggerSortColumn(rawValue: persistedSortColumn) ?? .name
        let direction = TriggerSortDirection(rawValue: persistedSortOrder) ?? .forward
        return [column.comparator(order: direction.sortOrder)]
    }

    private func persistSortOrder(_ comparators: [KeyPathComparator<TriggerListRow>]) {
        guard let comparator = comparators.first else { return }
        let column = TriggerSortColumn(comparator: comparator) ?? .name
        persistedSortColumn = column.rawValue
        persistedSortOrder = TriggerSortDirection(comparator.order).rawValue
    }
}

enum TriggerSortColumn: String {
    case name
    case types
    case pattern
    case action

    init?(comparator: KeyPathComparator<TriggerListRow>) {
        switch comparator.keyPath {
        case \TriggerListRow.name:
            self = .name
        case \TriggerListRow.typesTitle:
            self = .types
        case \TriggerListRow.pattern:
            self = .pattern
        case \TriggerListRow.actionTitle:
            self = .action
        default:
            return nil
        }
    }

    func comparator(order: SortOrder) -> KeyPathComparator<TriggerListRow> {
        switch self {
        case .name:
            return KeyPathComparator(\TriggerListRow.name, order: order)
        case .types:
            return KeyPathComparator(\TriggerListRow.typesTitle, order: order)
        case .pattern:
            return KeyPathComparator(\TriggerListRow.pattern, order: order)
        case .action:
            return KeyPathComparator(\TriggerListRow.actionTitle, order: order)
        }
    }
}

enum TriggerSortDirection: String {
    case forward
    case reverse

    init(_ sortOrder: SortOrder) {
        self = sortOrder == .reverse ? .reverse : .forward
    }

    var sortOrder: SortOrder {
        switch self {
        case .forward: return .forward
        case .reverse: return .reverse
        }
    }
}

struct TriggerListRow: Identifiable {
    let index: Int
    let trigger: TriggerConfig
    var id: Int { index }
    var name: String {
        trigger.name.isEmpty ? "Untitled trigger" : trigger.name
    }
    var typesTitle: String {
        trigger.eventTypes.map(triggerEventTitle).joined(separator: ", ")
    }
    var pattern: String {
        trigger.pattern
    }
    var actionTitle: String {
        trigger.useLLM ? "LLM" : (trigger.response == nil ? "None" : "Static")
    }
}

struct TriggerEditorItem: Identifiable {
    let index: Int
    var id: Int { index }
}

struct TriggerEditorSheet: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    @Environment(\.dismiss) private var dismiss
    let index: Int

    var body: some View {
        VStack(spacing: 0) {
            // The trigger may have just been deleted, while the sheet is still closing.
            if model.config.triggers.indices.contains(index) {
                Form {
                    TriggerEditor(trigger: $model.config.triggers[index])
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            } else {
                Spacer()
            }
            HStack {
                Button(role: .destructive) {
                    dismiss()
                    if model.config.triggers.indices.contains(index) {
                        model.config.triggers.remove(at: index)
                    }
                } label: {
                    Label("Delete Trigger", systemImage: "trash")
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 640, height: 620)
    }
}

struct TriggerEventTypesPicker: View {
    @Binding var values: [String]

    private let options: [TriggerEventTypeOption] = TriggerConfig.eventTypes.map {
        TriggerEventTypeOption(id: $0.id, title: $0.title, detail: $0.detail)
    }

    var body: some View {
        LabeledContent("Event types") {
            Menu {
                ForEach(options) { option in
                    Button {
                        toggle(option.id)
                    } label: {
                        if values.contains(option.id) {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }

                if hasUnknownValues {
                    Divider()
                    ForEach(unknownValues, id: \.self) { value in
                        Button {
                            toggle(value)
                        } label: {
                            Label(value, systemImage: "questionmark.circle")
                        }
                    }
                }
            } label: {
                Text(summary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .fixedSize()
        }
    }

    private var summary: String {
        if values.isEmpty {
            return "No event selected"
        }
        return values.map(title(for:)).joined(separator: ", ")
    }

    private var knownIDs: Set<String> {
        Set(options.map(\.id))
    }

    private var unknownValues: [String] {
        values.filter { !knownIDs.contains($0) }
    }

    private var hasUnknownValues: Bool {
        !unknownValues.isEmpty
    }

    private func title(for value: String) -> String {
        options.first(where: { $0.id == value })?.title ?? value
    }

    private func toggle(_ id: String) {
        if id == "all" {
            values = values.contains("all") ? [] : ["all"]
            return
        }

        if values.contains(id) {
            values.removeAll { $0 == id }
        } else {
            values.removeAll { $0 == "all" }
            values.append(id)
        }

        if values.isEmpty {
            values = ["chat"]
        }
    }
}

/// Small items laid out in lines, going to the next line when one is full.
struct FlowLayout<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        Flow(spacing: spacing) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Flow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = arrange(subviews, width: bounds.width)
        for (subview, origin) in zip(subviews, placed.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + lineHeight), origins)
    }
}

enum FormLayout {
    static let numberFieldWidth: CGFloat = 90
}

/// A number in a form row: the field on the right, with its unit after it.
struct NumericField: View {
    let title: String
    @Binding var value: Double
    let suffix: String

    init(_ title: String, value: Binding<Double>, suffix: String = "") {
        self.title = title
        self._value = value
        self.suffix = suffix
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: $value, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: FormLayout.numberFieldWidth)
                if !suffix.isEmpty {
                    Text(suffix)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct IntField: View {
    let title: String
    @Binding var value: Int
    let suffix: String

    init(_ title: String, value: Binding<Int>, suffix: String = "") {
        self.title = title
        self._value = value
        self.suffix = suffix
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: $value, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: FormLayout.numberFieldWidth)
                if !suffix.isEmpty {
                    Text(suffix)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ArrayField: View {
    let title: String
    @Binding var values: [UInt32]

    var body: some View {
        TextField(title, text: Binding(
            get: { values.map(String.init).joined(separator: ", ") },
            set: { text in
                values = text
                    .split(separator: ",")
                    .compactMap { UInt32($0.trimmingCharacters(in: .whitespaces)) }
            }
        ), prompt: Text("1, 2"))
    }
}

struct StringArrayField: View {
    let title: String
    @Binding var values: [String]

    var body: some View {
        TextField(title, text: Binding(
            get: { values.joined(separator: ", ") },
            set: { text in
                values = text
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        ), prompt: Text("Separated by commas"))
    }
}

/// A path the operator can type, reveal in the Finder, or pick in a panel.
struct PathField: View {
    let title: String
    @Binding var path: String
    let choose: () -> Void

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: $path, prompt: Text("None"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                if !path.isEmpty {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show in Finder")
                }
                Button("Choose…", action: choose)
            }
        }
    }
}

struct PathRow: View {
    let title: String
    let value: String

    var body: some View {
        LabeledContent(title) {
            Text(value)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(value)
        }
    }
}
