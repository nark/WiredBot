import AppKit
import SwiftUI

/// `-snapshots <folder>` on the command line: draws each pane into a picture, off screen, then
/// quits. Used to check the interface without bringing the application to the front.
@MainActor
enum Snapshots {
    static var folder: URL? {
        UserDefaults.standard.string(forKey: "snapshots").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func write(model: WiredBotAppViewModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await model.refreshAll()
        model.refreshLive()
        model.refreshLogs()
        // The whole window, as it opens (on the pane `-pane` names).
        do {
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
                try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("window.png"))
            }
            window.contentView = nil
        }
        for pane in BotSettingsPane.allCases {
            let size = NSSize(width: 820, height: pane.fillsWindow ? 640 : 1100)
            let view = NSHostingView(rootView: SnapshotPane(pane: pane).environmentObject(model))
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
        Group {
            switch pane {
            case .overview: OverviewPane(open: { _ in })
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
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
