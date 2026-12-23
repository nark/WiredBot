// WiredBot — main.swift
// CLI entry point using swift-argument-parser.
// Two subcommands: `run` (default) and `generate-config`.

import Foundation
import ArgumentParser
import WiredBotCore
import WiredSwift

// MARK: - Root command

struct WiredBotCommand: ParsableCommand {
    static var configuration = CommandConfiguration(
        commandName: "wiredbot",
        abstract: "AI-powered chatbot for the Wired 3 protocol",
        discussion: """
            Connects to a Wired server and responds to chat messages using a
            configurable LLM backend (Ollama, OpenAI-compatible, or Anthropic).
            """,
        subcommands: [RunCommand.self, GenerateConfigCommand.self],
        defaultSubcommand: RunCommand.self
    )
}

// MARK: - run

struct RunCommand: ParsableCommand {
    static var configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Start the chatbot daemon"
    )

    @Option(name: .shortAndLong, help: "Path to JSON configuration file")
    var config: String = "wiredbot.json"

    @Option(name: .shortAndLong, help: "Path to wired.xml protocol specification")
    var spec: String?

    @Flag(name: .shortAndLong,
          help: "Run in foreground (skip fork even if daemon.foreground = false)")
    var foreground: Bool = false

    @Flag(name: .long, help: "Enable DEBUG logging (overrides config log level)")
    var verbose: Bool = false

    @Option(name: .long,
            help: "Folder for what the bot writes (known servers, conversations, status). Default: beside the configuration file")
    var stateDir: String?

    /// The path the bot's own files are named after: the configuration file itself, or a file of the same name
    /// in the state folder when one is given (a packaged configuration lives in a folder the bot cannot write to).
    static func stateBase(config: String, stateDir: String?) -> String {
        guard let stateDir, !stateDir.isEmpty else { return config }
        return URL(fileURLWithPath: stateDir)
            .appendingPathComponent(URL(fileURLWithPath: config).lastPathComponent).path
    }

    /// The server address as it may be written to a log: the password, if the address carries one, is left out.
    static func withoutPassword(_ address: String) -> String {
        guard var parts = URLComponents(string: address) else {
            // Not a well-formed address: keep only what follows the credentials.
            return address.split(separator: "@").last.map { "wired://…@" + $0 } ?? "wired://…"
        }
        if parts.password != nil { parts.password = nil }
        return parts.string ?? "wired://…"
    }

    mutating func run() throws {
        let botConfig: BotConfig
        do {
            botConfig = try ConfigLoader.load(from: config)
        } catch {
            fputs("Error loading config '\(config)': \(error.localizedDescription)\n", stderr)
            throw ExitCode.failure
        }

        let daemon = DaemonController(config: botConfig.daemon)
        daemon.configureLogging(verbose: verbose)

        let runForeground = foreground || botConfig.daemon.foreground
        if !runForeground {
            daemon.daemonize()
        }

        daemon.writePIDFile()

        let specPath: String
        if let s = spec {
            specPath = s
        } else if let found = ConfigLoader.findSpecPath(hint: botConfig.server.specPath) {
            specPath = found
        } else {
            fputs("""
                Cannot find wired.xml.
                Specify its path with --spec <path> or set server.specPath in the config.\n
                """, stderr)
            daemon.removePIDFile()
            throw ExitCode.failure
        }

        // Server identities and the bot's other files are kept beside the configuration file, or in --state-dir.
        let stateBase = Self.stateBase(config: config, stateDir: stateDir)
        if let stateDir, !stateDir.isEmpty {
            try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        }
        let identityFile = URL(fileURLWithPath: stateBase).deletingPathExtension().path + ".known-servers.json"
        let bot = BotController(config: botConfig,
                                identityStore: KnownServerIdentities(fileURL: URL(fileURLWithPath: identityFile)),
                                conversationStoreURL: URL(fileURLWithPath:
                                    URL(fileURLWithPath: stateBase).deletingPathExtension().path + ".conversations.json"),
                                statusURL: BotStatus.fileURL(forConfigAt: URL(fileURLWithPath: stateBase)),
                                controlDirectory: BotControl.directory(forConfigAt: URL(fileURLWithPath: stateBase)),
                                activityURL: BotActivityLog.fileURL(forConfigAt: URL(fileURLWithPath: stateBase)),
                                boardStoreURL: URL(fileURLWithPath:
                                    URL(fileURLWithPath: stateBase).deletingPathExtension().path + ".boards.json"))
        let configPath = config
        let verboseEnabled = verbose

        SignalHandler.onTerminate = {
            BotLogger.info("Shutting down...")
            bot.stop()
            daemon.removePIDFile()
            Foundation.exit(0)
        }
        SignalHandler.onReload = {
            do {
                let reloadedConfig = try ConfigLoader.load(from: configPath)
                DaemonController(config: reloadedConfig.daemon).configureLogging(verbose: verboseEnabled)
                bot.reload(config: reloadedConfig)
            } catch {
                BotLogger.error("Config reload failed: \(error.localizedDescription)")
            }
        }
        SignalHandler.setup()

        BotLogger.info("WiredBot 1.0 starting")
        BotLogger.info("Config    : \(config)")
        BotLogger.info("Spec      : \(specPath)")
        BotLogger.info("Server    : \(Self.withoutPassword(botConfig.server.url))")
        BotLogger.info("Nick      : \(botConfig.identity.nick)")
        BotLogger.info("LLM       : \(botConfig.llm.provider) / \(botConfig.llm.model)")
        BotLogger.info("Channels  : \(botConfig.server.channels)")
        BotLogger.info("Boards    : \(botConfig.boardHelp.enabled ? "answers questions" : "off")")
        for problem in botConfig.boardHelp.problems(sharedAccounts: botConfig.memory.sharedAccounts) {
            BotLogger.warning("boardHelp: \(problem)")
        }

        do {
            try bot.start(specPath: specPath)
        } catch {
            BotLogger.fatal("Bot failed: \(error.localizedDescription)")
            daemon.removePIDFile()
            throw ExitCode.failure
        }
    }
}

// MARK: - generate-config

struct GenerateConfigCommand: ParsableCommand {
    static var configuration = CommandConfiguration(
        commandName: "generate-config",
        abstract: "Write a default wiredbot.json to disk"
    )

    @Option(name: .shortAndLong, help: "Output file path")
    var output: String = "wiredbot.json"

    mutating func run() throws {
        do {
            try ConfigLoader.generateDefault(at: output)
            print("Default config written to: \(output)")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            throw ExitCode.failure
        }
    }
}

// MARK: - Entry

WiredBotCommand.main()
