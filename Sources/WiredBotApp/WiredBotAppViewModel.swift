import AppKit
import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import WiredBotCore

enum BotInstallState: String {
    case uninstalled
    case installed
    case running
    case stopped

    var title: String {
        switch self {
        case .uninstalled: return "Uninstalled"
        case .installed: return "Installed"
        case .running: return "Running"
        case .stopped: return "Stopped"
        }
    }

    var color: Color {
        switch self {
        case .running: return .green
        case .installed: return .blue
        case .stopped: return .orange
        case .uninstalled: return .secondary
        }
    }
}

enum ProviderStatus: Equatable {
    case unknown
    case checking
    case available(String)
    case unavailable(String)

    var title: String {
        switch self {
        case .unknown: return "Not checked"
        case .checking: return "Checking..."
        case .available(let detail): return detail
        case .unavailable(let detail): return detail
        }
    }

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    var color: Color {
        switch self {
        case .available: return .green
        case .checking: return .blue
        case .unavailable: return .red
        case .unknown: return .secondary
        }
    }
}

@MainActor
final class WiredBotAppViewModel: ObservableObject {
    @Published var config = BotConfig()
    @Published var installState: BotInstallState = .uninstalled
    @Published var providerStatus: ProviderStatus = .unknown
    /// What the running bot says about itself, whoever started it; nil when none runs on this configuration.
    @Published var liveStatus: BotStatus?
    @Published var serverPassword = ""
    @Published var isBusy = false
    @Published var statusMessage = ""
    @Published var logsText = ""
    @Published var showError = false
    @Published var errorMessage = ""
    @Published private(set) var hasUnsavedChanges = false
    /// What the running bot lately saw and did, oldest first.
    @Published var activity: [BotActivity] = []
    private var liveTimer: Timer?
    private var activityStamp: Date?

    /// A bot runs on this configuration, whoever started it.
    var isBotAlive: Bool { liveStatus != nil }
    var isConnected: Bool { liveStatus?.state == .connected }
    var chats: [BotStatus.Chat] { liveStatus?.chats ?? [] }

    /// Reads what the running bot publishes. Cheap (two small files), so done often.
    func refreshLive() {
        let status = BotStatus.read(from: BotStatus.fileURL(forConfigAt: configURL))
        if status != liveStatus { liveStatus = status }
        guard status != nil else {
            if !activity.isEmpty { activity = [] }
            activityStamp = nil
            return
        }
        let url = BotActivityLog.fileURL(forConfigAt: configURL)
        let stamp = (try? fileManager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard stamp != activityStamp else { return }
        activityStamp = stamp
        activity = BotActivityLog.read(from: url)
    }

    /// Leaves an order for the running bot.
    func send(_ command: BotCommand) {
        do {
            try BotControl.send(command, forConfigAt: configURL)
        } catch {
            publish(error)
        }
    }

    /// Whether the bot joins this chat every time it connects (a setting, saved with the rest).
    func joinsAtStart(_ chatID: UInt32) -> Bool { config.server.channels.contains(chatID) }

    func toggleJoinAtStart(_ chatID: UInt32) {
        if let index = config.server.channels.firstIndex(of: chatID) {
            config.server.channels.remove(at: index)
        } else {
            config.server.channels.append(chatID)
            config.server.channels.sort()
        }
    }

    @AppStorage("wiredbot.launchAtLogin") var launchAtLogin = true

    private let fileManager = FileManager.default
    private let launchAgentLabel = "fr.read-write.wiredbot"
    private var pollTimer: Timer?
    private var savedConfig = BotConfig()
    private var savedServerPassword = ""

    var applicationSupportURL: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WiredBot", isDirectory: true)
    }

    var binURL: URL { applicationSupportURL.appendingPathComponent("bin", isDirectory: true) }
    var etcURL: URL { applicationSupportURL.appendingPathComponent("etc", isDirectory: true) }
    var logURL: URL { applicationSupportURL.appendingPathComponent("Logs", isDirectory: true) }
    var binaryURL: URL { binURL.appendingPathComponent("wiredbot") }
    var configURL: URL { etcURL.appendingPathComponent("wiredbot.json") }
    var bundledSpecURL: URL { applicationSupportURL.appendingPathComponent("wired.xml") }
    var stdoutURL: URL { logURL.appendingPathComponent("wiredbot.out.log") }
    var stderrURL: URL { logURL.appendingPathComponent("wiredbot.err.log") }

    var launchAgentPlistURL: URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")
    }

    var launchctlDomain: String { "gui/\(getuid())" }
    var launchctlService: String { "\(launchctlDomain)/\(launchAgentLabel)" }

    var menuBarSymbolName: String {
        if isRunningOutsideApp { return "bolt.circle.fill" }
        switch installState {
        case .running: return "bolt.circle.fill"
        case .installed, .stopped: return "bolt.circle"
        case .uninstalled: return "bolt.slash.circle"
        }
    }

    var launchdPID: Int32? {
        let result = runProcess("/bin/launchctl", ["print", launchctlService])
        guard result.status == 0 else { return nil }

        for line in result.output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("pid =") {
                let value = trimmed.replacingOccurrences(of: "pid =", with: "")
                    .trimmingCharacters(in: .whitespaces)
                return Int32(value)
            }
        }

        return nil
    }

    var isLaunchAgentLoaded: Bool {
        runProcess("/bin/launchctl", ["print", launchctlService]).status == 0
    }

    var isInstalled: Bool {
        fileManager.isExecutableFile(atPath: binaryURL.path)
            && fileManager.fileExists(atPath: configURL.path)
            && fileManager.fileExists(atPath: launchAgentPlistURL.path)
    }

    var providerTitle: String {
        Self.providerName(config.llm.provider)
    }

    /// The provider of the configuration under the name the bot knows it by: a configuration
    /// written by hand may say `claude` or `groq`, which the bot accepts.
    var canonicalProvider: String {
        LLMProviderFactory.canonicalName(of: config.llm.provider) ?? config.llm.provider.lowercased()
    }

    static func providerName(_ provider: String) -> String {
        switch LLMProviderFactory.canonicalName(of: provider) {
        case "ollama": return "Ollama"
        case "openai": return "OpenAI-compatible"
        case "anthropic": return "Anthropic"
        default: return provider
        }
    }

    /// Endpoint, model and key typed for each provider, so that switching back and forth loses nothing.
    private var llmDrafts: [String: (endpoint: String, model: String, apiKey: String?)] = [:]

    /// The endpoint and model of one provider mean nothing to another: leaving them in place showed
    /// the Ollama address and its "model found" under OpenAI or Anthropic.
    func llmProviderChanged(from old: String, to new: String) {
        guard LLMProviderFactory.canonicalName(of: old) != new else { return }
        llmDrafts[old] = (config.llm.endpoint, config.llm.model, config.llm.apiKey)
        if let draft = llmDrafts[new] {
            config.llm.endpoint = draft.endpoint
            config.llm.model = draft.model
            config.llm.apiKey = draft.apiKey
        } else {
            switch new {
            case "ollama":
                config.llm.endpoint = "http://localhost:11434"
                config.llm.model = "llama3"
            case "anthropic":
                config.llm.endpoint = "https://api.anthropic.com"
                config.llm.model = "claude-haiku-5-5"
            default:
                config.llm.endpoint = "https://api.openai.com"
                config.llm.model = ""
            }
            config.llm.apiKey = nil
        }
        providerStatus = .unknown
    }

    /// A check says nothing about settings edited since.
    func llmSettingsEdited() {
        if providerStatus != .unknown && providerStatus != .checking { providerStatus = .unknown }
    }

    var serverKeychainService: String {
        ServerPasswordKeychain.service(for: config.server)
    }

    var serverKeychainAccount: String {
        ServerPasswordKeychain.account(for: config.server)
    }

    var modelTitle: String {
        config.llm.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "-" : config.llm.model
    }

    var identityIconImage: NSImage? {
        guard
            let icon = config.identity.icon,
            let data = Data(base64Encoded: icon)
        else {
            return nil
        }

        return NSImage(data: data)
    }

    func startPolling() {
        guard pollTimer == nil else { return }
        liveTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshLive() }
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshState()
                self?.refreshLogs()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        liveTimer?.invalidate()
        liveTimer = nil
    }

    func refreshAll() async {
        loadConfig()
        synchronizeBundledBinaryForInstalledBot()
        await refreshState()
        refreshLogs()
        await checkProvider()
    }

    func refreshMenu() async {
        if !hasUnsavedChanges {
            loadConfig(readingKeychainPassword: false)
        }
        synchronizeBundledBinaryForInstalledBot()
        await refreshState()
        refreshLogs()
    }

    /// A bot runs on this configuration without having been started by the launch agent of this
    /// application: from a terminal, a script or another service.
    var isRunningOutsideApp: Bool { liveStatus != nil && installState != .running }

    var botStatusTitle: String {
        isRunningOutsideApp ? "Running (started outside this app)" : installState.title
    }

    var botStatusColor: Color {
        isRunningOutsideApp ? .green : installState.color
    }

    var connectionTitle: String {
        guard let status = liveStatus else {
            return installState == .running ? "No status yet" : "Not running"
        }
        switch status.state {
        case .connected: return "Connected to \(status.server) as \(status.nick)"
        case .connecting: return "Connecting to \(status.server)…"
        case .disconnected: return "Disconnected from \(status.server), retrying"
        case .refused: return "Identity of \(status.server) refused"
        }
    }

    var connectionColor: Color {
        switch liveStatus?.state {
        case .connected: return .green
        case .connecting: return .blue
        case .disconnected: return .orange
        case .refused: return .red
        case nil: return .secondary
        }
    }

    func refreshState() async {
        let status = BotStatus.read(from: BotStatus.fileURL(forConfigAt: configURL))
        if status != liveStatus { liveStatus = status }
        if !isInstalled {
            installState = .uninstalled
        } else if launchdPID != nil {
            installState = .running
        } else if isLaunchAgentLoaded {
            installState = .installed
        } else {
            installState = .stopped
        }
    }

    func installBot() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        do {
            try bootstrapRuntime()
            try installBinary()
            try installSpecIfNeeded()
            if !fileManager.fileExists(atPath: configURL.path) {
                config.daemon.foreground = true
                config.daemon.pidFile = applicationSupportURL.appendingPathComponent("wiredbot.pid").path
                config.daemon.logFile = stdoutURL.path
                try saveConfig()
            }
            try writeLaunchAgentPlist()
            if launchAtLogin {
                try bootstrapLaunchAgent()
            }
            statusMessage = "Wired Bot installed"
            await refreshState()
        } catch {
            publish(error)
        }
    }

    func uninstallBot() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        do {
            try? stopBot()
            if fileManager.fileExists(atPath: launchAgentPlistURL.path) {
                try fileManager.removeItem(at: launchAgentPlistURL)
            }
            // The password saved for this server goes with the configuration that named it.
            if savedConfig.server.useKeychainPassword {
                try? ServerPasswordKeychain.deletePassword(
                    service: ServerPasswordKeychain.service(for: savedConfig.server),
                    account: ServerPasswordKeychain.account(for: savedConfig.server)
                )
            }
            if fileManager.fileExists(atPath: applicationSupportURL.path) {
                try fileManager.removeItem(at: applicationSupportURL)
            }
            // Back to a blank configuration that counts as saved: left as "unsaved changes", the
            // next Save wrote the configuration and the launch agent again, undoing the uninstall.
            config = BotConfig()
            serverPassword = ""
            configureRuntimeDefaults()
            rememberSavedConfiguration()
            llmDrafts = [:]
            statusMessage = "Wired Bot uninstalled"
            await refreshState()
        } catch {
            publish(error)
        }
    }

    func startBot() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        do {
            if !isInstalled {
                try bootstrapRuntime()
                try installBinary()
                try installSpecIfNeeded()
                try saveConfig()
                try writeLaunchAgentPlist()
            } else {
                try saveConfig()
                try writeLaunchAgentPlist()
            }
            try bootstrapLaunchAgent()
            statusMessage = "Wired Bot started"
            await refreshState()
        } catch {
            publish(error)
        }
    }

    func stopBot() throws {
        _ = runProcess("/bin/launchctl", ["bootout", launchctlService])
        _ = runProcess("/bin/launchctl", ["bootout", launchctlDomain, launchAgentPlistURL.path])
        statusMessage = "Wired Bot stopped"
    }

    func stopBotFromUI() async {
        do {
            try stopBot()
            await refreshState()
        } catch {
            publish(error)
        }
    }

    func restartBot() async {
        try? stopBot()
        try? await Task.sleep(nanoseconds: 500_000_000)
        await startBot()
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = enabled
        guard isInstalled else { return }

        do {
            // Either way the agent file says it, for the next login.
            try writeLaunchAgentPlist()
            if enabled {
                try bootstrapLaunchAgent()
            } else if installState != .running {
                _ = runProcess("/bin/launchctl", ["bootout", launchctlService])
            }
        } catch {
            publish(error)
        }
    }

    func loadConfig(readingKeychainPassword: Bool = true) {
        guard fileManager.fileExists(atPath: configURL.path) else {
            config = BotConfig()
            configureRuntimeDefaults()
            rememberSavedConfiguration()
            return
        }

        do {
            config = try ConfigLoader.load(from: configURL.path)
            configureRuntimeDefaults()
            loadServerPassword(readingKeychainPassword: readingKeychainPassword)
            rememberSavedConfiguration()
        } catch {
            publish(error)
        }
    }

    func saveConfigFromUI() {
        do {
            try saveConfig()
            try refreshLaunchAgentPlistIfInstalled()
            rememberSavedConfiguration()
            reloadRunningBotIfNeeded()
        } catch {
            publish(error)
        }
    }

    func updateUnsavedChanges() {
        hasUnsavedChanges = config != savedConfig || serverPassword != savedServerPassword
    }

    @discardableResult
    func saveForPendingAction() -> Bool {
        do {
            try saveConfig()
            try refreshLaunchAgentPlistIfInstalled()
            rememberSavedConfiguration()
            reloadRunningBotIfNeeded()
            return true
        } catch {
            publish(error)
            return false
        }
    }

    func discardUnsavedChanges() async {
        loadConfig()
        await refreshState()
        refreshLogs()
        await checkProvider()
        statusMessage = "Unsaved changes discarded"
    }

    func confirmDiscardUnsavedChanges(message: String) -> Bool {
        guard hasUnsavedChanges else { return true }

        let alert = NSAlert()
        alert.messageText = "Unsaved Changes"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return saveForPendingAction()
        case .alertSecondButtonReturn:
            loadConfig()
            return true
        default:
            return false
        }
    }

    func chooseSpecPath() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK {
            config.server.specPath = panel.url?.path
            saveConfigFromUI()
        }
    }

    /// Picks the extra log file, new or existing.
    func chooseLogFile() {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "The bot also writes its log to this file."
        if let current = config.daemon.logFile, !current.isEmpty {
            let url = URL(fileURLWithPath: current)
            panel.directoryURL = url.deletingLastPathComponent()
            panel.nameFieldStringValue = url.lastPathComponent
        } else {
            panel.directoryURL = logURL
            panel.nameFieldStringValue = "wiredbot.log"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        config.daemon.logFile = url.path
    }

    func chooseIdentityIcon() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .gif, .bmp, .heic, .image]
        panel.prompt = "Choose"

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try normalizedPNGData(from: url)
            config.identity.icon = data.base64EncodedString()
            saveConfigFromUI()
        } catch {
            publish(error)
        }
    }

    func clearIdentityIcon() {
        config.identity.icon = nil
        saveConfigFromUI()
    }

    func revealRuntimeFolder() {
        NSWorkspace.shared.open(applicationSupportURL)
    }

    func openConfigFile() {
        NSWorkspace.shared.open(configURL)
    }

    func refreshLogs() {
        let paths = [stderrURL.path, stdoutURL.path, config.daemon.logFile ?? ""].filter { !$0.isEmpty }
        var collected: [String] = []
        for path in paths where fileManager.fileExists(atPath: path) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let text = String(data: Data(data.suffix(30_000)), encoding: .utf8),
               !text.isEmpty {
                collected.append("== \(path) ==\n\(text)")
            }
        }
        logsText = collected.joined(separator: "\n\n")
    }

    func checkProvider() async {
        providerStatus = .checking
        let llm = config.llm

        do {
            switch canonicalProvider {
            case "ollama":
                try await checkOllama(llm)
            case "openai":
                try await checkOpenAICompatible(llm)
            case "anthropic":
                try await checkAnthropic(llm)
            default:
                providerStatus = .unavailable("Unknown provider “\(llm.provider)”")
            }
        } catch {
            providerStatus = .unavailable(error.localizedDescription)
        }
    }

    /// Asks Anthropic about the configured model: it proves the key and the model name, and costs
    /// nothing (no message is sent to the model).
    private func checkAnthropic(_ llm: LLMConfig) async throws {
        guard let key = llm.apiKey, !key.isEmpty else {
            providerStatus = .unavailable("Missing API key")
            return
        }
        let model = llm.model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? llm.model
        guard !model.isEmpty, let url = URL(string: "https://api.anthropic.com/v1/models/\(model)") else {
            providerStatus = .unavailable("Missing model name")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let (_, response) = try await BotHTTP.session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: providerStatus = .available("Connected, model found")
        case 401, 403: providerStatus = .unavailable("API key refused")
        case 404: providerStatus = .unavailable("Model not found: \(llm.model)")
        case let status: providerStatus = .unavailable("HTTP \(status)")
        }
    }

    private func checkOllama(_ llm: LLMConfig) async throws {
        let base = llm.endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/tags") else {
            providerStatus = .unavailable("Invalid endpoint")
            return
        }

        let (data, response) = try await BotHTTP.session.data(for: URLRequest(url: url, timeoutInterval: 5))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            providerStatus = .unavailable("Ollama did not answer")
            return
        }

        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let models = (json?["models"] as? [[String: Any]]) ?? []
        let names = models.compactMap { $0["name"] as? String }
        if names.contains(where: { $0 == llm.model || $0.hasPrefix("\(llm.model):") }) {
            providerStatus = .available("Connected, model found")
        } else {
            providerStatus = .available("Connected, model not listed")
        }
    }

    private func checkOpenAICompatible(_ llm: LLMConfig) async throws {
        let base = llm.endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/v1/models") else {
            providerStatus = .unavailable("Invalid endpoint")
            return
        }

        var request = URLRequest(url: url, timeoutInterval: 5)
        if let key = llm.apiKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let (_, response) = try await BotHTTP.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) {
            providerStatus = .available("Connected")
        } else {
            providerStatus = .unavailable("HTTP \(status)")
        }
    }

    private func bootstrapRuntime() throws {
        try fileManager.createDirectory(at: binURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: etcURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: logURL, withIntermediateDirectories: true)
    }

    private func normalizedPNGData(from url: URL) throws -> Data {
        guard let image = NSImage(contentsOf: url) else {
            throw WiredBotAppError.invalidImage
        }

        let targetSize = NSSize(width: 128, height: 128)
        let resized = NSImage(size: targetSize)
        resized.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: NSRect(origin: .zero, size: targetSize),
            from: NSRect(origin: .zero, size: image.size),
            operation: .copy,
            fraction: 1.0
        )
        resized.unlockFocus()

        guard
            let tiff = resized.tiffRepresentation,
            let bitmap = NSBitmapImageRep(data: tiff),
            let png = bitmap.representation(using: .png, properties: [:])
        else {
            throw WiredBotAppError.invalidImage
        }

        return png
    }

    private func installBinary() throws {
        guard let source = resolveSourceBinary() else {
            throw WiredBotAppError.missingBundledBinary
        }

        let expectedSHA256 = try normalizedSHA256ForFile(at: source)
        try installBinaryWithStagingRollback(from: source, expectedSHA256: expectedSHA256)
    }

    private func synchronizeBundledBinaryForInstalledBot() {
        guard isInstalled else { return }

        let wasRunning = launchdPID != nil
        do {
            // The protocol definition goes with the program: one without the other leaves an
            // updated bot speaking the protocol of the version first installed.
            let specWasUpdated = try synchronizeInstalledSpecIfNeeded()
            let binaryWasUpdated = try synchronizeInstalledBinaryIfNeeded()
            let wasUpdated = specWasUpdated || binaryWasUpdated
            if wasUpdated {
                statusMessage = wasRunning
                    ? "Wired Bot binary updated; restart required"
                    : "Wired Bot binary updated"
                if wasRunning {
                    promptRestartAfterBinaryUpdate()
                }
            }
        } catch {
            publish(error)
        }
    }

    @discardableResult
    private func synchronizeInstalledBinaryIfNeeded() throws -> Bool {
        guard let source = resolveSourceBinary() else {
            throw WiredBotAppError.missingBundledBinary
        }

        let expectedSHA256 = try normalizedSHA256ForFile(at: source)
        let installedSHA256 = try normalizedSHA256ForFile(at: binaryURL)
        guard installedSHA256 != expectedSHA256 else { return false }

        try installBinaryWithStagingRollback(from: source, expectedSHA256: expectedSHA256)
        return true
    }

    private func installBinaryWithStagingRollback(from sourceURL: URL, expectedSHA256: String) throws {
        try bootstrapRuntime()

        let updatesURL = binURL.appendingPathComponent(".updates", isDirectory: true)
        let token = UUID().uuidString.lowercased()
        let stagingURL = updatesURL.appendingPathComponent("wiredbot.staged.\(token)")
        let backupURL = updatesURL.appendingPathComponent("wiredbot.backup.\(token)")

        try fileManager.createDirectory(at: updatesURL, withIntermediateDirectories: true)

        if fileManager.fileExists(atPath: stagingURL.path) {
            try fileManager.removeItem(at: stagingURL)
        }
        try fileManager.copyItem(at: sourceURL, to: stagingURL)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagingURL.path)

        let stagedSHA256 = try normalizedSHA256ForFile(at: stagingURL)
        guard stagedSHA256 == expectedSHA256 else {
            try? fileManager.removeItem(at: stagingURL)
            throw WiredBotAppError.binaryIntegrityCheckFailed("staged hash mismatch")
        }

        let destinationExists = fileManager.fileExists(atPath: binaryURL.path)

        do {
            if destinationExists {
                if fileManager.fileExists(atPath: backupURL.path) {
                    try fileManager.removeItem(at: backupURL)
                }
                try fileManager.moveItem(at: binaryURL, to: backupURL)
            }

            try fileManager.moveItem(at: stagingURL, to: binaryURL)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)

            let installedSHA256 = try normalizedSHA256ForFile(at: binaryURL)
            guard installedSHA256 == expectedSHA256 else {
                throw WiredBotAppError.binaryIntegrityCheckFailed("installed hash mismatch")
            }

            if fileManager.fileExists(atPath: backupURL.path) {
                try? fileManager.removeItem(at: backupURL)
            }
        } catch {
            if fileManager.fileExists(atPath: binaryURL.path) {
                try? fileManager.removeItem(at: binaryURL)
            }

            if fileManager.fileExists(atPath: backupURL.path) {
                do {
                    try fileManager.moveItem(at: backupURL, to: binaryURL)
                } catch {
                    throw WiredBotAppError.binaryRollbackFailed(error.localizedDescription)
                }
            }

            try? fileManager.removeItem(at: stagingURL)
            throw error
        }
    }

    private func installSpecIfNeeded() throws {
        _ = try synchronizeInstalledSpecIfNeeded()
    }

    /// Puts the protocol definition of this version in place, unless it is there already. Nobody
    /// edits it: a bot with a definition of its own names it in its configuration.
    private func synchronizeInstalledSpecIfNeeded() throws -> Bool {
        let checkout = URL(fileURLWithPath: fileManager.currentDirectoryPath)
            .appendingPathComponent(".build/checkouts/WiredSwift/Sources/WiredSwift/Resources/wired.xml")
        let source = Bundle.main.url(forResource: "wired", withExtension: "xml")
            ?? (fileManager.fileExists(atPath: checkout.path) ? checkout : nil)
        guard let source else { return false }

        let current = try Data(contentsOf: source)
        guard (try? Data(contentsOf: bundledSpecURL)) != current else { return false }
        try current.write(to: bundledSpecURL, options: .atomic)
        return true
    }

    private func resolveSourceBinary() -> URL? {
        let bundleCandidates = [
            Bundle.main.url(forResource: "wiredbot", withExtension: nil),
            Bundle.main.url(forResource: "WiredBot", withExtension: nil)
        ].compactMap { $0 }

        let devCandidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/release/WiredBot"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/WiredBot")
        ]

        return (bundleCandidates + devCandidates).first {
            fileManager.isExecutableFile(atPath: $0.path)
        }
    }

    private func configureRuntimeDefaults() {
        config.daemon.foreground = true
        config.daemon.pidFile = applicationSupportURL.appendingPathComponent("wiredbot.pid").path
        if config.daemon.logFile == nil {
            config.daemon.logFile = stdoutURL.path
        }
        if config.server.specPath == nil, fileManager.fileExists(atPath: bundledSpecURL.path) {
            config.server.specPath = bundledSpecURL.path
        }
    }

    private func saveConfig() throws {
        try bootstrapRuntime()
        configureRuntimeDefaults()
        try persistServerPasswordIfNeeded()
        try ConfigLoader.save(config, to: configURL.path)
    }

    private func rememberSavedConfiguration() {
        savedConfig = config
        savedServerPassword = serverPassword
        hasUnsavedChanges = false
    }

    private func reloadRunningBotIfNeeded() {
        // A bot started outside the application is reloaded too: its status file gives its process.
        let pid = launchdPID ?? BotStatus.read(from: BotStatus.fileURL(forConfigAt: configURL))?.pid
        guard installState == .running || pid != nil else {
            statusMessage = "Configuration saved"
            return
        }

        guard let pid else {
            statusMessage = "Configuration saved; reload will apply on next start"
            return
        }

        if kill(pid, SIGHUP) == 0 {
            statusMessage = "Configuration saved and bot reloaded"
        } else {
            statusMessage = "Configuration saved; reload signal failed"
        }
    }

    private func promptRestartAfterBinaryUpdate() {
        NSApplication.shared.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Bot Updated"
        alert.informativeText = "A new version of the bot binary has been installed. The running bot is still using the previous version. Would you like to restart it now?"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Restart Now")
        alert.addButton(withTitle: "Later")

        if alert.runModal() == .alertFirstButtonReturn {
            Task { await restartBot() }
        }
    }

    private func loadServerPassword(readingKeychainPassword: Bool) {
        if let password = URLComponents(string: config.server.url)?.password, !password.isEmpty {
            serverPassword = password
            return
        }

        guard config.server.useKeychainPassword else {
            serverPassword = ""
            return
        }

        guard readingKeychainPassword else {
            return
        }

        do {
            serverPassword = try ServerPasswordKeychain.readPassword(
                service: serverKeychainService,
                account: serverKeychainAccount
            ) ?? ""
        } catch {
            publish(error)
        }
    }

    private func persistServerPasswordIfNeeded() throws {
        guard config.server.useKeychainPassword else { return }

        if !serverPassword.isEmpty {
            try ServerPasswordKeychain.savePassword(
                serverPassword,
                service: serverKeychainService,
                account: serverKeychainAccount
            )
        }
        config.server.url = ServerPasswordKeychain.sanitizedURL(config.server.url)
    }

    /// Saving the configuration keeps an existing launch agent up to date (the path of the
    /// protocol file is in it) but never creates one: that is what installing and starting do.
    /// Created on a mere Save, it stayed in ~/Library/LaunchAgents of a bot never installed, or
    /// came back after an uninstall.
    private func refreshLaunchAgentPlistIfInstalled() throws {
        guard fileManager.fileExists(atPath: launchAgentPlistURL.path) else { return }
        try writeLaunchAgentPlist()
    }

    private func writeLaunchAgentPlist() throws {
        try bootstrapRuntime()

        let arguments = [
            binaryURL.path,
            "run",
            "--config", configURL.path,
            "--spec", config.server.specPath ?? bundledSpecURL.path,
            "--foreground"
        ]

        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": arguments,
            "WorkingDirectory": applicationSupportURL.path,
            // launchd loads every agent of the folder at login; this is what makes it start the bot
            // then, or not. Starting from the application does not depend on it (see below).
            "RunAtLoad": launchAtLogin,
            "KeepAlive": false,
            "StandardOutPath": stdoutURL.path,
            "StandardErrorPath": stderrURL.path
        ]

        let launchAgentsDirectory = launchAgentPlistURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: launchAgentsDirectory, withIntermediateDirectories: true)

        guard (plist as NSDictionary).write(to: launchAgentPlistURL, atomically: true) else {
            throw WiredBotAppError.launchAgentWriteFailed
        }
    }

    private func bootstrapLaunchAgent() throws {
        _ = runProcess("/bin/launchctl", ["bootout", launchctlService])
        _ = runProcess("/bin/launchctl", ["bootout", launchctlDomain, launchAgentPlistURL.path])

        let result = runProcess("/bin/launchctl", ["bootstrap", launchctlDomain, launchAgentPlistURL.path])
        if result.status != 0 {
            throw WiredBotAppError.launchctlFailed(result.errorOutput.isEmpty ? result.output : result.errorOutput)
        }
        // An agent that does not run at load has to be started by hand.
        if !launchAtLogin {
            let started = runProcess("/bin/launchctl", ["kickstart", launchctlService])
            if started.status != 0 {
                throw WiredBotAppError.launchctlFailed(started.errorOutput.isEmpty ? started.output : started.errorOutput)
            }
        }
    }

    private func runProcess(_ launchPath: String, _ arguments: [String]) -> ProcessResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: launchPath)
        task.arguments = arguments

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        task.standardOutput = outputPipe
        task.standardError = errorPipe

        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return ProcessResult(status: 1, output: "", errorOutput: error.localizedDescription)
        }

        let output = String(data: outputPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errorOutput = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return ProcessResult(status: task.terminationStatus, output: output, errorOutput: errorOutput)
    }

    private func normalizedSHA256ForFile(at url: URL) throws -> String {
        let result = runProcess("/usr/bin/shasum", ["-a", "256", url.path])
        guard result.status == 0 else {
            let message = result.errorOutput.isEmpty ? result.output : result.errorOutput
            throw WiredBotAppError.binaryHashFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        guard let hashToken = result.output.split(separator: " ", omittingEmptySubsequences: true).first else {
            throw WiredBotAppError.binaryHashFailed("missing SHA-256 output")
        }

        let normalized = String(hashToken).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidSHA256Hex(normalized) else {
            throw WiredBotAppError.binaryHashFailed("invalid SHA-256 output")
        }

        return normalized
    }

    private func isValidSHA256Hex(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { character in
            character.isNumber || ("a"..."f").contains(character)
        }
    }

    private func publish(_ error: Error) {
        errorMessage = error.localizedDescription
        showError = true
        statusMessage = error.localizedDescription
    }
}

private struct ProcessResult {
    let status: Int32
    let output: String
    let errorOutput: String
}

private enum WiredBotAppError: LocalizedError {
    case missingBundledBinary
    case invalidImage
    case binaryHashFailed(String)
    case binaryIntegrityCheckFailed(String)
    case binaryRollbackFailed(String)
    case launchAgentWriteFailed
    case launchctlFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingBundledBinary:
            return "Could not find the WiredBot command-line binary to install."
        case .invalidImage:
            return "Could not read this image."
        case .binaryHashFailed(let message):
            return "Could not verify the WiredBot binary: \(message)"
        case .binaryIntegrityCheckFailed(let message):
            return "The WiredBot binary update failed integrity verification: \(message)"
        case .binaryRollbackFailed(let message):
            return "The WiredBot binary update failed and rollback could not be completed: \(message)"
        case .launchAgentWriteFailed:
            return "Could not write the LaunchAgent plist."
        case .launchctlFailed(let message):
            return "launchctl failed: \(message)"
        }
    }
}
