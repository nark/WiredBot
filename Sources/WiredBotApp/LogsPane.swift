import AppKit
import SwiftUI

/// The bot's log, readable: one line per event, coloured by level, filtered and searchable.
struct LogsPane: View {
    @EnvironmentObject private var model: WiredBotAppViewModel
    @State private var minimum: LogLine.Level = .info
    @State private var search = ""
    @State private var follows = true
    @State private var showsTraffic = false

    private var lines: [LogLine] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return LogLine.parse(model.logsText).filter { line in
            line.level.rawValue >= minimum.rawValue
                && (showsTraffic || !line.isTraffic)
                && (query.isEmpty || line.text.lowercased().contains(query))
        }
    }

    var body: some View {
        let shown = lines
        VStack(alignment: .leading, spacing: 12) {
            Header(title: "Logs", subtitle: "The end of the bot's log files. Set how much is written in Service.")
            HStack(spacing: 10) {
                Picker("", selection: $minimum) {
                    Text("Everything").tag(LogLine.Level.debug)
                    Text("Info").tag(LogLine.Level.info)
                    Text("Warnings").tag(LogLine.Level.warning)
                    Text("Errors").tag(LogLine.Level.error)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                Toggle("Protocol traffic", isOn: $showsTraffic)
                    .help("Show each message read from and written to the server")
                Spacer()
                Toggle("Follow", isOn: $follows)
                    .toggleStyle(.button)
                    .help("Keep the newest line in view")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([model.stdoutURL, model.stderrURL])
                } label: {
                    Image(systemName: "folder")
                }
                .help("Show the log files in Finder")
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if shown.isEmpty {
                            Text(model.logsText.isEmpty ? "No log yet." : "No line matches.")
                                .foregroundStyle(.secondary)
                                .padding(.top, 30)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(shown) { line in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(line.time)
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 64, alignment: .leading)
                                Text(line.level.label)
                                    .foregroundStyle(line.level.color)
                                    .frame(width: 44, alignment: .leading)
                                Text(line.text)
                                    .foregroundStyle(line.level == .debug ? .secondary : .primary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .font(.system(.callout, design: .monospaced))
                            .id(line.id)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                .onChange(of: shown.last?.id) { last in
                    if follows, let last { proxy.scrollTo(last, anchor: .bottom) }
                }
                .onAppear {
                    if let last = shown.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct LogLine: Identifiable, Equatable {
    enum Level: Int {
        case debug, info, warning, error

        var label: String {
            switch self {
            case .debug: return "debug"
            case .info: return "info"
            case .warning: return "warn"
            case .error: return "error"
            }
        }

        var color: Color {
            switch self {
            case .debug: return .secondary
            case .info: return .blue
            case .warning: return .orange
            case .error: return .red
            }
        }
    }

    let id: Int
    let time: String
    let level: Level
    let text: String

    var isTraffic: Bool { text.hasPrefix("READ [") || text.hasPrefix("WRITE [") }

    static let maximum = 1500

    /// Lines look like `21-12-2026 09:39:15 DEBUG -> [Wired3]<tab> text`. A line of another shape
    /// (a continuation, a file heading) is kept with the level of the line before it.
    static func parse(_ text: String) -> [LogLine] {
        var result: [LogLine] = []
        var last = Level.info
        // The same line is often written to two files (standard output and the log file).
        var seen: Set<String> = []
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: true).suffix(maximum).enumerated() {
            let line = String(raw)
            if line.hasPrefix("== ") { continue }
            if line.contains(" -> "), !seen.insert(line).inserted { continue }
            guard let arrow = line.range(of: " -> ") else {
                result.append(LogLine(id: index, time: "", level: last, text: line))
                continue
            }
            let head = line[..<arrow.lowerBound].split(separator: " ")
            var body = String(line[arrow.upperBound...])
            if let tab = body.firstIndex(of: "\t") { body = String(body[body.index(after: tab)...]) }
            let name = head.last.map { $0.uppercased() } ?? ""
            let level: Level = name.hasPrefix("ERR") || name.hasPrefix("FATAL") ? .error
                : name.hasPrefix("WARN") ? .warning
                : name.hasPrefix("INFO") || name.hasPrefix("NOTICE") ? .info : .debug
            last = level
            let time = head.count >= 2 ? String(head[head.count - 2]) : ""
            result.append(LogLine(id: index, time: time, level: level, text: body.trimmingCharacters(in: .whitespaces)))
        }
        return result
    }
}
