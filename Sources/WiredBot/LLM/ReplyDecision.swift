// WiredBot — ReplyDecision.swift
// The model says whether it speaks, not only what it says.

import Foundation

/// What the model decided for one message. Silence is an outcome of its own, never a text: a
/// reply that cannot be read for certain is silence too, so that nothing is posted by mistake.
///
/// Nothing here belongs to the boards: the chat can use it the same way.
public enum ReplyDecision: Equatable {
    public enum Confidence: String { case high, medium, low }

    /// Post `text`.
    case answer(text: String, confidence: Confidence, language: String?, needsPerson: Bool)
    /// Post `text`, which asks for what is missing.
    case askForDetails(text: String, language: String?, needsPerson: Bool)
    /// Say nothing. `reason` is for the log.
    case silent(reason: String, needsPerson: Bool)
    /// The reply was not in the expected form: say nothing.
    case malformed(String)

    /// What the model is told about the form of its reply. Goes at the end of the instructions.
    public static let formatRule = """
        FORM OF YOUR REPLY: one JSON object and nothing else, no text before or after it:
        {"decision": "answer" | "ask" | "silent", "confidence": "high" | "medium" | "low", \
        "language": "<two-letter code of the language of the question>", "needs_person": true | false, \
        "reason": "<a few words, never shown to anybody>", "text": "<what is posted; empty when silent>"}
        "answer": you answer the question. "ask": you ask for the one or two things you need before \
        you can answer. "silent": nothing is posted. When you hesitate, choose "silent".
        """

    /// Reads a reply. Only a single, complete JSON object is accepted, alone or in a code block.
    public static func parse(_ reply: String) -> ReplyDecision {
        var body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```"), body.hasSuffix("```"), body.count > 6, let firstLine = body.firstIndex(of: "\n") {
            let tag = body[body.index(body.startIndex, offsetBy: 3)..<firstLine].trimmingCharacters(in: .whitespaces).lowercased()
            guard tag.isEmpty || tag == "json" else { return .malformed("code block of another kind") }
            body = String(body[firstLine...].dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard body.hasPrefix("{"), body.hasSuffix("}"),
              let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else {
            return .malformed("not a JSON object")
        }
        guard let decision = object["decision"] as? String else { return .malformed("no decision") }
        let text = (object["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = String((object["reason"] as? String ?? "").prefix(200))
        let language = object["language"] as? String
        let needsPerson = object["needs_person"] as? Bool ?? false
        switch decision {
        case "silent":
            return .silent(reason: reason, needsPerson: needsPerson)
        case "answer":
            guard let confidence = (object["confidence"] as? String).flatMap(Confidence.init(rawValue:)) else {
                return .malformed("no confidence")
            }
            guard !text.isEmpty else { return .malformed("an answer without text") }
            return .answer(text: text, confidence: confidence, language: language, needsPerson: needsPerson)
        case "ask":
            guard !text.isEmpty else { return .malformed("a question without text") }
            return .askForDetails(text: text, language: language, needsPerson: needsPerson)
        default:
            return .malformed("unknown decision")
        }
    }
}
