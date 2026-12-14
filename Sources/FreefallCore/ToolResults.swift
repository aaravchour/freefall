import Foundation

public enum ToolResults {
    public static let notExecutedComputer = "Not executed: an earlier computer action in this turn failed."
    public static let notExecutedOther = "Not executed: an earlier action in this turn failed."

    /// Builds a `tool_result` for a `tool_use` block. Calls from the computer
    /// toolset carry `toolset_name`, which the result must echo.
    public static func result(for call: JSONObject, content: Any, isError: Bool = false) -> JSONObject {
        var result: JSONObject = [
            "type": "tool_result",
            "tool_use_id": call["id"] as? String ?? "",
            "content": content,
        ]
        if let toolset = call["toolset_name"] as? String {
            result["toolset_name"] = toolset
        }
        if isError { result["is_error"] = true }
        return result
    }

    public static func notExecuted(for call: JSONObject) -> JSONObject {
        let message = call["toolset_name"] != nil ? notExecutedComputer : notExecutedOther
        return result(for: call, content: message, isError: true)
    }

    public static func text(_ text: String) -> JSONObject {
        ["type": "text", "text": text]
    }

    public static func image(base64: String, mediaType: String = "image/jpeg") -> JSONObject {
        ["type": "image", "source": ["type": "base64", "media_type": mediaType, "data": base64]]
    }

    /// Adds an image to the end of a result's content (used to attach a fresh
    /// screenshot to the last result of a batch, saving a round trip).
    public static func appending(_ block: JSONObject, to result: JSONObject) -> JSONObject {
        var copy = result
        var content: [JSONObject]
        if let blocks = result["content"] as? [JSONObject] {
            content = blocks
        } else if let text = result["content"] as? String {
            content = [self.text(text)]
        } else {
            content = []
        }
        content.append(block)
        copy["content"] = content
        return copy
    }
}
