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
        var systemContent: String?
        var turns: [[String: Any]] = []

        for msg in messages {
            if msg.role == "system" {
                systemContent = msg.content
            } else {
                turns.append(["role": msg.role, "content": msg.content])
            }
        }

        var body: [String: Any] = [
            "model": config.model,
            "max_tokens": config.maxTokens,
            "messages": turns
        ]
        if let system = systemContent { body["system"] = system }

        let first = try await send(body, with: req)
        if let text = first.text { return text }

        // Recent models think before they answer, and the thinking counts against max_tokens: a
        // small limit can be used up before any text is written. One more try with room for it.
        if first.stopReason == "max_tokens" {
            body["max_tokens"] = config.maxTokens + Self.thinkingAllowance
            let second = try await send(body, with: req)
            if let text = second.text { return text }
            throw LLMError.invalidResponse("The model used all its tokens without answering (max_tokens)")
        }
        if first.stopReason == "refusal" {
            throw LLMError.invalidResponse("The model declined to answer")
        }
        throw LLMError.invalidResponse("No text in the Anthropic response (stop_reason: \(first.stopReason ?? "none"))")
    }

    private static let thinkingAllowance = 4096

    /// Sends one request; the text is every text block of the answer, in order. A thinking block
    /// may come first, so the first block is not always the answer.
    private func send(_ body: [String: Any], with request: URLRequest) async throws -> (text: String?, stopReason: String?) {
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

    static func parse(_ data: Data) throws -> (text: String?, stopReason: String?) {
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
        return (text.isEmpty ? nil : text, json["stop_reason"] as? String)
    }
}
