import Foundation

/// The message history for one task.
///
/// The history is append-only: earlier messages, and the thinking blocks in
/// them, are never edited, because the model checks that the history it
/// reasoned over hasn't changed. The one exception is a trailing user message
/// that never got a reply (the user interrupted before the model answered); new
/// input is merged into it instead of starting a second user turn.
public struct Conversation {
    public private(set) var messages: [JSONObject] = []
    public private(set) var utterances: [String] = []
    public private(set) var lastActivity: Date

    public init(now: Date = Date()) {
        lastActivity = now
    }

    public var isEmpty: Bool { messages.isEmpty }

    public mutating func noteUtterance(_ text: String, now: Date = Date()) {
        utterances.append(text)
        lastActivity = now
    }

    public mutating func addAssistant(_ content: [JSONObject], now: Date = Date()) {
        messages.append(["role": "assistant", "content": content])
        lastActivity = now
    }

    public mutating func addUser(_ blocks: [JSONObject], now: Date = Date()) {
        lastActivity = now
        if let last = messages.last, last["role"] as? String == "user" {
            // Unanswered user turn: keep its tool results, drop its stale screenshot.
            let previous = (last["content"] as? [JSONObject] ?? []).filter { ($0["type"] as? String) != "image" }
            messages[messages.count - 1] = ["role": "user", "content": previous + blocks]
            return
        }
        var content = blocks
        if let last = messages.last, last["role"] as? String == "assistant" {
            content = Self.answerMissingToolUses(in: last, given: blocks) + blocks
        }
        messages.append(["role": "user", "content": content])
    }

    /// Every tool call needs a result in the next user message, or the API rejects
    /// the request. Fill in any that are missing (for example after an interruption).
    static func answerMissingToolUses(in assistant: JSONObject, given blocks: [JSONObject]) -> [JSONObject] {
        let answered = Set(blocks.compactMap { $0["type"] as? String == "tool_result" ? $0["tool_use_id"] as? String : nil })
        let calls = (assistant["content"] as? [JSONObject] ?? []).filter { $0["type"] as? String == "tool_use" }
        return calls.compactMap { call in
            guard let id = call["id"] as? String, !answered.contains(id) else { return nil }
            return ToolResults.result(for: call, content: "Not executed: the user interrupted before this ran.", isError: true)
        }
    }

    /// The state to return to if a speculative turn is abandoned.
    public struct Snapshot {
        fileprivate let messages: [JSONObject]
        fileprivate let utterances: [String]
    }

    public var snapshot: Snapshot { Snapshot(messages: messages, utterances: utterances) }

    /// Undo a turn that started on a guess of what the user said and was
    /// abandoned before the model answered. Only unanswered user input is
    /// dropped this way, so no earlier reply is ever edited.
    public mutating func restore(_ snapshot: Snapshot) {
        messages = snapshot.messages
        utterances = snapshot.utterances
    }

    /// Images anywhere in the history, including inside tool results.
    public var imageCount: Int {
        messages.reduce(0) { total, message in
            total + (message["content"] as? [JSONObject] ?? []).reduce(0) { sum, block in
                switch block["type"] as? String {
                case "image": return sum + 1
                case "tool_result":
                    let inner = block["content"] as? [JSONObject] ?? []
                    return sum + inner.filter { $0["type"] as? String == "image" }.count
                default: return sum
                }
            }
        }
    }

    /// Start fresh once the history carries many screenshots (cost and image
    /// limits) or the user has been away for a while.
    public func needsReset(now: Date = Date(), maxImages: Int = 14, idleLimit: TimeInterval = 180) -> Bool {
        guard !messages.isEmpty else { return false }
        return imageCount >= maxImages || now.timeIntervalSince(lastActivity) > idleLimit
    }

    /// Clears the history and returns the most recent things the user said, so
    /// the next conversation can be told what was going on.
    public mutating func reset(keepingLast count: Int = 5) -> [String] {
        let carried = Array(utterances.suffix(count))
        messages = []
        utterances = []
        return carried
    }
}
