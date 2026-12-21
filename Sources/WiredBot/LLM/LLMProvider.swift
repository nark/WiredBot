// WiredBot — LLMProvider.swift
// Protocol definition and factory for LLM backends.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Message model

/// An image shown to the model with a message.
public struct LLMImage: Equatable {
    public let mediaType: String
    public let data: Data

    public init(mediaType: String, data: Data) {
        self.mediaType = mediaType
        self.data = data
    }

    /// An image from its bytes; the type is read from them, since a preview may have been
    /// converted. Nil when the bytes are not an image a model takes (JPEG, PNG, GIF, WebP).
    public init?(data: Data) {
        let head = [UInt8](data.prefix(12))
        let type: String
        if head.starts(with: [0xFF, 0xD8, 0xFF]) {
            type = "image/jpeg"
        } else if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            type = "image/png"
        } else if head.starts(with: [0x47, 0x49, 0x46, 0x38]) {
            type = "image/gif"
        } else if head.count == 12, head.starts(with: [0x52, 0x49, 0x46, 0x46]), Array(head[8...]) == [0x57, 0x45, 0x42, 0x50] {
            type = "image/webp"
        } else {
            return nil
        }
        self.init(mediaType: type, data: data)
    }
}

public struct LLMMessage: Codable {
    public let role: String  // "system" | "user" | "assistant"
    public let content: String
    /// Wall-clock time when this message was added. Used for temporal expiry.
    public let timestamp: Date
    /// Images sent with this message. They go with the request only: never kept in a
    /// conversation, never written to disk.
    public var images: [LLMImage] = []

    enum CodingKeys: String, CodingKey {
        case role, content, timestamp
    }

    public init(role: String, content: String, timestamp: Date = Date(), images: [LLMImage] = []) {
        self.role      = role
        self.content   = content
        self.timestamp = timestamp
        self.images    = images
    }
}

// MARK: - Error

public enum LLMError: Error, LocalizedError {
    case invalidEndpoint(String)
    case networkError(Error)
    case httpError(Int, String)
    case invalidResponse(String)
    case missingApiKey

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let u):  return "Invalid endpoint: \(u)"
        case .networkError(let e):     return "Network error: \(e.localizedDescription)"
        case .httpError(let c, let b): return "HTTP \(c): \(b)"
        case .invalidResponse(let m):  return "Invalid response: \(m)"
        case .missingApiKey:           return "API key required but not set"
        }
    }
}

// MARK: - Protocol

public protocol LLMProvider {
    var name: String { get }
    func complete(messages: [LLMMessage], config: LLMConfig) async throws -> String
}

// MARK: - Factory

public enum LLMProviderFactory {
    /// The three providers, by the name the documentation gives them.
    public static let canonicalNames = ["ollama", "openai", "anthropic"]

    /// The provider a name written in a configuration stands for (`claude` is `anthropic`,
    /// `groq` is `openai`…), or nil for a name the bot does not know. Capitals are ignored.
    public static func canonicalName(of provider: String) -> String? {
        switch provider.trimmingCharacters(in: .whitespaces).lowercased() {
        case "ollama":
            return "ollama"
        case "openai", "openai-compatible", "lmstudio", "groq", "mistral":
            return "openai"
        case "anthropic", "claude":
            return "anthropic"
        default:
            return nil
        }
    }

    public static func create(from config: LLMConfig) -> LLMProvider? {
        switch canonicalName(of: config.provider) {
        case "ollama":
            return OllamaProvider()
        case "openai":
            return OpenAIProvider()
        case "anthropic":
            return AnthropicProvider()
        default:
            return nil
        }
    }
}

/// The session of every request the bot sends to a model.
///
/// Ephemeral: nothing is written to disk. The shared session kept a cache of the answers and
/// its cookies under the user's Library, which a bot has no reason to leave behind.
public enum BotHTTP {
    public static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()
}

