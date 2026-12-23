import AppKit
import SwiftUI

/// `-snapshots <folder>` on the command line: draws each pane into a picture, off screen, then
/// quits. Used to check the interface without bringing the application to the front.
/// `-appearance light` or `-appearance dark` chooses the appearance drawn; without it, the system's.
///
/// What a real window adds is not in these pictures: the glass of the sidebar and of the toolbar,
/// and anything that floats over the content, come out flat.
@MainActor
enum Snapshots {
    static var folder: URL? {
        UserDefaults.standard.string(forKey: "snapshots").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func write(model: WiredBotAppViewModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        switch UserDefaults.standard.string(forKey: "appearance") {
        case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        default: break
        }
        // As at launch, less what leaves this Mac or changes it: the model's provider is not
        // asked, and the installed program is not replaced.
        model.loadConfig(readingKeychainPassword: false)
        await model.refreshState()
        model.refreshLive()
        model.refreshLogs()
        // The whole window, as it opens (on the pane `-pane` names), then with a change not saved.
        for name in ["window", "window-unsaved"] {
            if name == "window-unsaved" {
                model.config.identity.status += " "
                model.updateUnsavedChanges()
            }
            defer {
                if name == "window-unsaved" {
                    model.config.identity.status.removeLast()
                    model.updateUnsavedChanges()
                }
            }
            let view = NSHostingView(rootView: WiredBotConfigurationView().environmentObject(model))
            view.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.contentView = view
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            view.layoutSubtreeIfNeeded()
            print("window: smallest size \(Int(view.fittingSize.width)) x \(Int(view.fittingSize.height)), frame \(Int(view.frame.width)) x \(Int(view.frame.height))")
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
            }
            window.contentView = nil
        }
        // The sheet that edits a trigger.
        if !model.config.triggers.isEmpty {
            let view = NSHostingView(rootView: TriggerEditorSheet(index: 0)
                .background(Color(nsColor: .windowBackgroundColor))
                .environmentObject(model))
            view.frame = NSRect(x: 0, y: 0, width: 640, height: 620)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            try? await Task.sleep(nanoseconds: 700_000_000)
            view.layoutSubtreeIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("trigger-editor.png"))
            }
            window.contentView = nil
        }
        for pane in BotSettingsPane.allCases {
            let size = NSSize(width: 820, height: pane.fillsWindow ? 640 : (pane == .boards ? 3400 : 1100))
            let view = NSHostingView(rootView: SnapshotPane(pane: pane)
                .frame(width: size.width, height: size.height)
                .environmentObject(model))
            view.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            // Lazy stacks and scroll views fill in over a few passes of the run loop.
            try? await Task.sleep(nanoseconds: 700_000_000)
            view.layoutSubtreeIfNeeded()
            print("\(pane.rawValue): smallest size \(Int(view.fittingSize.width)) x \(Int(view.fittingSize.height))")
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try? data.write(to: folder.appendingPathComponent("\(pane.rawValue).png"))
            }
            window.contentView = nil
        }
    }
}

private struct SnapshotPane: View {
    let pane: BotSettingsPane

    var body: some View {
        PaneContainer(pane: pane, open: { _ in })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}
