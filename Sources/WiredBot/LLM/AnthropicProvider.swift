// WiredBot — AnthropicProvider.swift
// Anthropic Claude API provider.
// Docs: https://docs.anthropic.com/en/api/messages

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public class AnthropicProvider: LLMProvider {
    public let name = "Anthropic"

    private static let apiURL = URL(string: "https://api.anthropic.com/v1/messages")!
    private static let apiVersion = "2023-06-01"

    public func complete(messages: [LLMMessage], config: LLMConfig) async throws -> String {
        guard let apiKey = config.apiKey, !apiKey.isEmpty else {
            throw LLMError.missingApiKey
        }

        var req = URLRequest(url: Self.apiURL, timeoutInterval: config.timeoutSeconds)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")

        // Separate system message from conversation turns
        let (systemContent, turns) = Self.split(messages)

        var body: [String: Any] = [
            "model": config.model,
            "max_tokens": config.maxTokens + (thinksFirst ? Self.thinkingAllowance : 0),
            "messages": turns
        ]
        if let system = systemContent { body["system"] = system }

        let first = try await send(body, with: req)

        // Recent models think before they answer, and the thinking counts against max_tokens: a
        // small limit is used up before the text is written, or cuts it short. Once that is seen,
        // this request is sent again, and the following ones are sent, with room for the thinking.
        if first.stopReason == "max_tokens", first.thought, !thinksFirst {
            thinksFirst = true
            body["max_tokens"] = config.maxTokens + Self.thinkingAllowance
            let second = try await send(body, with: req)
            if let text = second.text { return text }
            throw LLMError.invalidResponse("The model used all its tokens without answering (max_tokens)")
        }
        if let text = first.text { return text }
        if first.stopReason == "refusal" {
            throw LLMError.invalidResponse("The model declined to answer")
        }
        throw LLMError.invalidResponse("No text in the Anthropic response (stop_reason: \(first.stopReason ?? "none"))")
    }

    private static let thinkingAllowance = 4096
    /// Set once the model has been seen to spend its tokens on thinking.
    private var thinksFirst = false

    /// Sends one request; the text is every text block of the answer, in order. A thinking block
    /// may come first, so the first block is not always the answer.
    private func send(_ body: [String: Any], with request: URLRequest) async throws -> (text: String?, stopReason: String?, thought: Bool) {
        var req = request
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse("Not an HTTP response")
        }
        guard http.statusCode == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.httpError(http.statusCode, body)
        }
        return try Self.parse(data)
    }

    /// The system prompt and the conversation turns of a request. The bot adds several system
    /// messages (its prompt, then notes such as the recent channel log): all of them are sent, in
    /// order. Keeping only the last one dropped the prompt itself, so the model knew neither its
    /// name nor its instructions. The API also wants turns that alternate, starting with the user.
    static func split(_ messages: [LLMMessage]) -> (system: String?, turns: [[String: Any]]) {
        var system: [String] = []
        var turns: [(role: String, content: String, images: [LLMImage])] = []
        for msg in messages {
            if msg.role == "system" {
                system.append(msg.content)
            } else if let last = turns.last, last.role == msg.role {
                turns[turns.count - 1].content += "\n" + msg.content
                turns[turns.count - 1].images += msg.images
            } else {
                turns.append((msg.role, msg.content, msg.images))
            }
        }
        while let first = turns.first, first.role != "user" { turns.removeFirst() }
        return (system.isEmpty ? nil : system.joined(separator: "\n\n"),
                turns.map { turn -> [String: Any] in
                    guard !turn.images.isEmpty else { return ["role": turn.role, "content": turn.content] }
                    var blocks: [[String: Any]] = turn.images.map {
                        ["type": "image",
                         "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.data.base64EncodedString()]]
                    }
                    blocks.append(["type": "text", "text": turn.content])
                    return ["role": turn.role, "content": blocks]
                })
    }

    static func parse(_ data: Data) throws -> (text: String?, stopReason: String?, thought: Bool) {
        guard
            let json    = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let content = json["content"] as? [[String: Any]]
        else {
            throw LLMError.invalidResponse("Unexpected Anthropic response shape")
        }
        let text = content
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let thought = content.contains { ($0["type"] as? String)?.contains("thinking") == true }
        return (text.isEmpty ? nil : text, json["stop_reason"] as? String, thought)
    }
}
