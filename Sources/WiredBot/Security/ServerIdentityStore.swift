import Foundation

/// Remembers the identity of each server the bot connects to (trust on first use).
///
/// The first connection to a server records its identity. Afterwards a server that shows another
/// identity, or none, is refused: the bot would otherwise hand its password to whoever answers
/// at the server address. After a legitimate change (server reinstalled), remove the server's
/// line from the file to accept the new identity.
public final class ServerIdentityStore {
    public let fileURL: URL
    private let lock = NSLock()
    private var known: [String: String]

    public init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            self.known = decoded
        } else {
            self.known = [:]
        }
    }

    public enum Decision: Equatable {
        case known, recorded, withoutIdentity, refused
    }

    public func decide(fingerprint: String, host: String, port: Int) -> Decision {
        let key = "\(host):\(port)"
        lock.lock()
        defer { lock.unlock() }

        guard let stored = known[key] else {
            // A server without identity cannot be remembered: there is nothing to compare later.
            guard !fingerprint.isEmpty else { return .withoutIdentity }
            known[key] = fingerprint
            save()
            return .recorded
        }
        return stored == fingerprint ? .known : .refused
    }

    /// The post-quantum identity of a server, kept beside its classical one.
    ///
    /// A server that never showed one may keep coming without (older server). Once one has been
    /// seen, the same one is expected every time: its absence is refused like a change, otherwise
    /// whoever answers at the server address could simply leave it out.
    public func decidePostQuantum(fingerprint: String?, host: String, port: Int) -> Decision {
        let key = "\(host):\(port)#pq"
        let shown = fingerprint ?? ""
        lock.lock()
        defer { lock.unlock() }

        guard let stored = known[key] else {
            guard !shown.isEmpty else { return .withoutIdentity }
            known[key] = shown
            save()
            return .recorded
        }
        return stored == shown ? .known : .refused
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(known) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
