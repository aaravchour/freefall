import Foundation

public struct AgentSettings: Codable, Equatable, Sendable {
    /// Claude Haiku 5.5 by default: the fastest model, with thinking off.
    public var model: String = "claude-haiku-5-5"
    /// How much the model thinks and writes. On Claude Opus 5.5, whose thinking
    /// can't be turned off, this is the main latency control.
    public var effort: String = "low"
    /// Fast mode: higher output speed at premium pricing.
    public var fastMode: Bool = true
    /// Server-side fallback when the model declines a request.
    public var useFallbacks: Bool = true
    public var maxTokens: Int = 16000
    /// Bumped when defaults change, so settings saved by an older build (which
    /// lack this field) are replaced with the new defaults.
    public var version: Int = 2

    public init() {}

    public static let efforts = ["low", "medium", "high"]

    /// Models offered in the menu: (id, menu title).
    public static let models: [(id: String, title: String)] = [
        ("claude-haiku-5-5", "Haiku 5.5: fastest, thinking off"),
        ("claude-sonnet-5-5", "Sonnet 5.5: balanced, thinking off"),
        ("claude-opus-5-5", "Opus 5.5: smartest, slower"),
    ]

    /// The `thinking` setting to send, or nil to leave the model's default.
    /// Haiku 5.5 can turn thinking off entirely (at effort high or below);
    /// Sonnet 5.5 turns it off with `between_tools`; Opus 5.5 always thinks.
    public var thinking: JSONObject? {
        switch model {
        case "claude-haiku-5-5": ["type": "disabled"]
        case "claude-sonnet-5-5": ["type": "between_tools"]
        default: nil
        }
    }

    /// Fast mode is offered on Claude Opus 5.5 only.
    public var fastModeAvailable: Bool { model == "claude-opus-5-5" }

    /// Claude Haiku 5.5 has no server-side refusal fallback and rejects `fallbacks`.
    public var fallbacksAvailable: Bool { model != "claude-haiku-5-5" }

    /// Claude Haiku 5.5 accepts `tool_choice: any`, which makes every reply
    /// tool calls only: no text to generate, and no text-only replies that
    /// need another request. Sonnet 5.5 and Opus 5.5 reject forced tool use.
    public var forcesToolUse: Bool { model == "claude-haiku-5-5" }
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
        if let thinking = settings.thinking { body["thinking"] = thinking }
        if settings.forcesToolUse { body["tool_choice"] = ["type": "any"] }
        if settings.fastMode && settings.fastModeAvailable { body["speed"] = "fast" }
        if settings.useFallbacks && settings.fallbacksAvailable { body["fallbacks"] = "default" }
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
        if settings.useFallbacks && settings.fallbacksAvailable { headers["anthropic-beta"] = fallbackBeta }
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
