import Foundation

public struct AgentSettings: Codable, Equatable, Sendable {
    public var model: String = "claude-opus-5-5"
    /// Thinking can't be turned off on Claude Opus 5.5; effort is the latency control.
    public var effort: String = "low"
    /// Fast mode: higher output speed at premium pricing.
    public var fastMode: Bool = true
    /// Server-side fallback when the model declines a request.
    public var useFallbacks: Bool = true
    public var maxTokens: Int = 16000

    public init() {}

    public static let efforts = ["low", "medium", "high"]
}

public enum RequestBuilder {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    public static func body(settings: AgentSettings,
                            messages: [JSONObject],
                            system: String = SystemPrompt.text,
                            tools: [JSONObject] = ToolCatalog.definitions()) -> JSONObject {
        var body: JSONObject = [
            "model": settings.model,
            "max_tokens": settings.maxTokens,
            "stream": true,
            // The system prompt and tools never change, so they stay cached.
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "tools": tools,
            "messages": messages,
            "output_config": ["effort": settings.effort],
            // Also cache the growing conversation, up to its last block.
            "cache_control": ["type": "ephemeral"],
        ]
        if settings.fastMode { body["speed"] = "fast" }
        if settings.useFallbacks { body["fallbacks"] = "default" }
        return body
    }

    public static func headers(credential: Credential, settings: AgentSettings) -> [String: String] {
        var headers = [
            "content-type": "application/json",
            "anthropic-version": apiVersion,
            "accept": "text/event-stream",
        ]
        switch credential {
        case let .apiKey(key):
            headers["x-api-key"] = key
        case let .bearer(token, _):
            // Tokens from `ant auth login` go in Authorization, not x-api-key.
            headers["authorization"] = "Bearer \(token)"
        }
        if settings.useFallbacks { headers["anthropic-beta"] = fallbackBeta }
        return headers
    }
}

/// How Freefall authenticates to the Claude API.
public enum Credential: Equatable, Sendable {
    /// A Console API key, from the environment or the Keychain.
    case apiKey(String)
    /// A short-lived OAuth access token from `ant auth login`, and where it came from.
    case bearer(String, source: String)

    public var label: String {
        switch self {
        case .apiKey: "API key"
        case let .bearer(_, source): source
        }
    }
}
