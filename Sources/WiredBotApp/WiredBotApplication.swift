import AppKit
import SwiftUI

@main
struct WiredBotApplication: App {
    @StateObject private var model: WiredBotAppViewModel
    @NSApplicationDelegateAdaptor(WiredBotAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    init() {
        let model = WiredBotAppViewModel()
        _model = StateObject(wrappedValue: model)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification,
            object: nil,
            queue: .main
        ) { _ in
            // Asked for a pane on the command line: come to the front, so that its window opens.
            if UserDefaults.standard.string(forKey: "pane") != nil {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            Task { @MainActor in
                if let folder = Snapshots.folder {
                    await Snapshots.write(model: model, to: folder)
                    exit(0)
                }
                await model.refreshAll()
            }
        }
    }

    var body: some Scene {
        // The window comes first: the first scene is the one opened at launch.
        WindowGroup("Wired Bot", id: "configuration") {
            WiredBotConfigurationView()
                .environmentObject(model)
                .frame(minWidth: 900, idealWidth: 980, minHeight: 620, idealHeight: 700)
                .task {
                    // Drawing the panes to pictures: nothing is polled, no provider is asked.
                    guard Snapshots.folder == nil else { return }
                    appDelegate.model = model
                    model.startPolling()
                    await model.refreshAll()
                }
                .onDisappear {
                    model.stopPolling()
                }
        }
        .defaultSize(width: 980, height: 700)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Wired Bot") {
                    NSApplication.shared.orderFrontStandardAboutPanel(nil)
                }
            }
            CommandGroup(after: .appInfo) {
                Button("Open Configuration") {
                    openWindow(id: "configuration")
                    NSApplication.shared.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Button("Wired Bot Help") { HelpBook.open() }
                    .keyboardShortcut("?", modifiers: .command)
                    .disabled(!HelpBook.isAvailable)
                Button("Licences") { Licences.open() }
                    .disabled(Licences.file == nil)
            }
        }

        MenuBarExtra("Wired Bot", systemImage: model.menuBarSymbolName) {
            WiredBotMenuView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// The Help Book the release build places in the bundle (`CFBundleHelpBookName` in Info.plist).
/// A build without it, such as `swift run`, has no book: the commands are then unavailable.
enum HelpBook {
    static var isAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleHelpBookName") != nil
    }

    @MainActor
    static func open() {
        // A menu bar application is not in front when its menu is used.
        NSApplication.shared.activate(ignoringOtherApps: true)
        NSApplication.shared.showHelp(nil)
    }
}

/// The licences of the software made by others, placed in the bundle by
/// Scripts/build-wired-bot-app.sh. A build without it has nothing to open.
enum Licences {
    static var file: URL? { Bundle.main.url(forResource: "THIRD_PARTY_LICENSES", withExtension: "txt") }

    static func open() {
        guard let file else { return }
        NSWorkspace.shared.open(file)
    }
}

@MainActor
final class WiredBotAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: WiredBotAppViewModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        return model.confirmDiscardUnsavedChanges(
            message: "You have unsaved changes. Save them before quitting?"
        ) ? .terminateNow : .terminateCancel
    }
}
