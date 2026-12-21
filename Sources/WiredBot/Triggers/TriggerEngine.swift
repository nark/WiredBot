// WiredBot — TriggerEngine.swift
// Regex-based trigger matching with per-user cooldowns.

import Foundation

// MARK: - Match results

public struct TriggerMatch {
    public let trigger: TriggerConfig
    public let input: String
    public let nick: String
    public let chatID: UInt32
    public let isPrivate: Bool
}

/// Result returned when a board trigger fires (thread_added or thread_changed).
public struct BoardTriggerMatch {
    public let trigger: TriggerConfig
    public let subject: String   // thread subject
    public let text: String   // body of the new post (empty for thread_added)
    public let nick: String   // author
    public let board: String   // board path
}

/// Result returned when a non-chat event trigger fires.
public struct EventTriggerMatch {
    public let trigger: TriggerConfig
    public let eventType: String
    public let input: String
    public let nick: String
    public let chatID: UInt32?
    public let variables: [String: String]
}

// MARK: - Engine

public final class TriggerEngine {
    private var triggers: [TriggerConfig]

    /// Values every template can use besides those of its event ({bot}, {server}, {time}…).
    /// Given the variables of the event, so that a chat number in them can be used.
    public var builtins: (([String: String]) -> [String: String])?

    // Per-trigger-per-user cooldown: "triggerName|nick" -> last fired date
    private var cooldowns: [String: Date] = [:]
    private let lock = NSLock()

    public init(triggers: [TriggerConfig]) {
        self.triggers = triggers
    }

    public func reload(triggers: [TriggerConfig]) {
        lock.lock()
        self.triggers = triggers
        lock.unlock()
    }

    /// Whether some enabled trigger listens to `eventType`.
    public func hasEnabledTrigger(forEventType eventType: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return triggers.contains { $0.isEnabled && ($0.eventTypes.contains(eventType) || $0.eventTypes.contains("all")) }
    }

    /// Returns the first matching trigger for the given input, or nil.
    public func match(input: String, nick: String, chatID: UInt32, isPrivate: Bool) -> TriggerMatch? {
        lock.lock()
        let currentTriggers = triggers
        lock.unlock()

        for trigger in currentTriggers {
            guard trigger.isEnabled else { continue }
            // 1. Event type filter
            let types = trigger.eventTypes
            if !types.contains("all") {
                if isPrivate  && !types.contains("private") { continue }
                if !isPrivate && !types.contains("chat") { continue }
            }

            // 2. Cooldown check
            if trigger.cooldownSeconds > 0 {
                let key = "\(trigger.name)|\(nick)"
                lock.lock()
                let last = cooldowns[key]
                lock.unlock()
                if let last = last, Date().timeIntervalSince(last) < trigger.cooldownSeconds {
                    continue
                }
            }

            // 3. Regex match
            let options: NSRegularExpression.Options = trigger.caseSensitive ? [] : .caseInsensitive
            guard let regex = try? NSRegularExpression(pattern: trigger.pattern, options: options) else {
                continue
            }
            let range = NSRange(input.startIndex..., in: input)
            guard regex.firstMatch(in: input, range: range) != nil else { continue }

            // 4. Record cooldown
            if trigger.cooldownSeconds > 0 {
                let key = "\(trigger.name)|\(nick)"
                lock.lock()
                cooldowns[key] = Date()
                lock.unlock()
            }

            return TriggerMatch(trigger: trigger, input: input, nick: nick,
                                chatID: chatID, isPrivate: isPrivate)
        }
        return nil
    }

    /// Returns the first trigger whose `eventTypes` contains `eventType` (or `"all"`)
    /// and whose pattern matches `subject + " " + text`.
    ///
    /// - Parameters:
    ///   - eventType: `"thread_added"` or `"thread_changed"`
    ///
    /// Available template variables in `response`: {nick}, {subject}, {board}, {text}
    public func matchBoardEvent(eventType: String, subject: String, text: String,
                                nick: String, board: String) -> BoardTriggerMatch? {
        let combined = text.isEmpty ? subject : "\(subject) \(text)"
        lock.lock()
        let currentTriggers = triggers
        lock.unlock()

        for trigger in currentTriggers {
            guard trigger.isEnabled else { continue }
            let types = trigger.eventTypes
            guard types.contains(eventType) || types.contains("all") else { continue }

            // Cooldown — keyed globally per trigger (board events have no per-user key)
            if trigger.cooldownSeconds > 0 {
                let key = "\(trigger.name)|board"
                lock.lock()
                let last = cooldowns[key]
                lock.unlock()
                if let last, Date().timeIntervalSince(last) < trigger.cooldownSeconds { continue }
            }

            let options: NSRegularExpression.Options = trigger.caseSensitive ? [] : .caseInsensitive
            guard let regex = try? NSRegularExpression(pattern: trigger.pattern, options: options)
            else { continue }
            let range = NSRange(combined.startIndex..., in: combined)
            guard regex.firstMatch(in: combined, range: range) != nil else { continue }

            if trigger.cooldownSeconds > 0 {
                let key = "\(trigger.name)|board"
                lock.lock()
                cooldowns[key] = Date()
                lock.unlock()
            }

            return BoardTriggerMatch(trigger: trigger, subject: subject,
                                    text: text, nick: nick, board: board)
        }
        return nil
    }

    /// Returns the first trigger matching a typed event.
    ///
    /// `input` is the text matched by the regular expression, while `variables`
    /// are used by callers to render static responses or LLM prompt prefixes.
    public func matchEvent(eventType: String,
                           input: String,
                           nick: String,
                           chatID: UInt32? = nil,
                           variables: [String: String],
                           cooldownScope: String? = nil) -> EventTriggerMatch? {
        lock.lock()
        let currentTriggers = triggers
        lock.unlock()

        for trigger in currentTriggers {
            guard trigger.isEnabled else { continue }
            let types = trigger.eventTypes
            guard types.contains(eventType) || types.contains("all") else { continue }

            let scope = cooldownScope ?? nick
            if trigger.cooldownSeconds > 0 {
                let key = "\(trigger.name)|\(eventType)|\(scope)"
                lock.lock()
                let last = cooldowns[key]
                lock.unlock()
                if let last, Date().timeIntervalSince(last) < trigger.cooldownSeconds { continue }
            }

            let options: NSRegularExpression.Options = trigger.caseSensitive ? [] : .caseInsensitive
            guard let regex = try? NSRegularExpression(pattern: trigger.pattern, options: options)
            else { continue }
            let range = NSRange(input.startIndex..., in: input)
            guard regex.firstMatch(in: input, range: range) != nil else { continue }

            if trigger.cooldownSeconds > 0 {
                let key = "\(trigger.name)|\(eventType)|\(scope)"
                lock.lock()
                cooldowns[key] = Date()
                lock.unlock()
            }

            return EventTriggerMatch(trigger: trigger,
                                     eventType: eventType,
                                     input: input,
                                     nick: nick,
                                     chatID: chatID,
                                     variables: variables)
        }
        return nil
    }

    /// Replaces {key} placeholders in `template` with `variables`.
    public func format(_ template: String, with variables: [String: String]) -> String {
        var result = template
        // The values of the event win over the built-in ones.
        let all = (builtins?(variables) ?? [:]).merging(variables) { _, own in own }
        for (key, value) in all {
            result = result.replacingOccurrences(of: "{\(key)}", with: value)
        }
        return result
    }
}
