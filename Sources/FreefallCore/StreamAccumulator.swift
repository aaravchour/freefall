import Foundation

/// Rebuilds the assistant message from Messages API stream events, and reports
/// each content block the moment it is complete so tool calls can run while the
/// rest of the reply is still streaming.
public final class StreamAccumulator {
    public enum Output {
        /// A content block finished. For `tool_use` blocks, `inputValid` is false
        /// when the streamed input JSON could not be parsed.
        case blockCompleted(index: Int, block: JSONObject, inputValid: Bool)
        case textDelta(index: Int, text: String)
        /// More of a tool call's input arrived. `partialJSON` is everything so
        /// far, which is usually not yet valid JSON.
        case toolInputDelta(index: Int, name: String, partialJSON: String)
        case messageStopped
    }

    public struct StreamError: Error, CustomStringConvertible {
        public let type: String
        public let message: String
        public var description: String { "\(type): \(message)" }
    }

    public private(set) var stopReason: String?
    public private(set) var messageID: String?
    public private(set) var model: String?
    public private(set) var usage: JSONObject = [:]
    public private(set) var stopped = false

    private var blocks: [Int: JSONObject] = [:]
    private var partialJSON: [Int: String] = [:]

    public init() {}

    /// The assistant content in index order, ready to append to the conversation unchanged.
    public var content: [JSONObject] {
        blocks.keys.sorted().compactMap { blocks[$0] }
    }

    @discardableResult
    public func handle(_ data: String) throws -> [Output] {
        guard let event = JSONCoding.object(data), let type = event["type"] as? String else { return [] }
        switch type {
        case "message_start":
            if let message = event["message"] as? JSONObject {
                messageID = message["id"] as? String
                model = message["model"] as? String
                mergeUsage(message["usage"] as? JSONObject)
            }
            return []

        case "content_block_start":
            guard let index = event["index"] as? Int, let block = event["content_block"] as? JSONObject else { return [] }
            blocks[index] = block
            if (block["type"] as? String) == "tool_use" {
                partialJSON[index] = ""
            }
            return []

        case "content_block_delta":
            guard let index = event["index"] as? Int, let delta = event["delta"] as? JSONObject,
                  var block = blocks[index] else { return [] }
            var outputs: [Output] = []
            switch delta["type"] as? String {
            case "text_delta":
                let text = delta["text"] as? String ?? ""
                block["text"] = (block["text"] as? String ?? "") + text
                outputs.append(.textDelta(index: index, text: text))
            case "thinking_delta":
                block["thinking"] = (block["thinking"] as? String ?? "") + (delta["thinking"] as? String ?? "")
            case "signature_delta":
                block["signature"] = delta["signature"] as? String ?? ""
            case "input_json_delta":
                partialJSON[index, default: ""] += delta["partial_json"] as? String ?? ""
                outputs.append(.toolInputDelta(index: index, name: block["name"] as? String ?? "",
                                               partialJSON: partialJSON[index] ?? ""))
            default:
                break // citations and future delta types: nothing to rebuild
            }
            blocks[index] = block
            return outputs

        case "content_block_stop":
            guard let index = event["index"] as? Int, var block = blocks[index] else { return [] }
            var valid = true
            if let json = partialJSON.removeValue(forKey: index) {
                let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    block["input"] = block["input"] ?? JSONObject()
                } else if let input = JSONCoding.object(trimmed) {
                    block["input"] = input
                } else {
                    valid = false
                    block["input"] = JSONObject()
                }
                blocks[index] = block
            }
            return [.blockCompleted(index: index, block: block, inputValid: valid)]

        case "message_delta":
            if let delta = event["delta"] as? JSONObject, let reason = delta["stop_reason"] as? String {
                stopReason = reason
            }
            mergeUsage(event["usage"] as? JSONObject)
            return []

        case "message_stop":
            stopped = true
            return [.messageStopped]

        case "error":
            let error = event["error"] as? JSONObject ?? [:]
            throw StreamError(type: error["type"] as? String ?? "error",
                              message: error["message"] as? String ?? "Unknown streaming error")

        default:
            return [] // ping and future event types
        }
    }

    private func mergeUsage(_ value: JSONObject?) {
        guard let value else { return }
        for (key, item) in value { usage[key] = item }
    }
}
