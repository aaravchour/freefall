import Foundation

/// The tools Freefall offers the model: Anthropic's computer-use toolset plus a
/// few custom tools for precise clicking, drawing on screen, and talking.
public enum ToolCatalog {
    public static let readUI = "read_ui"
    public static let pressElement = "press_element"
    public static let overlayDraw = "overlay_draw"
    public static let overlayClear = "overlay_clear"
    public static let openApp = "open_app"
    public static let showMessage = "show_message"
    public static let requestConfirmation = "request_confirmation"
    public static let taskDone = "task_done"

    public static let overlayColors = ["red", "orange", "yellow", "green", "blue", "purple", "white", "black"]
    public static let overlayKinds = ["text", "box", "arrow", "highlight"]

    public static func definitions() -> [JSONObject] {
        [
            ["type": "computer_toolset_20260801"],
            custom(readUI,
                   "List the interactive elements (buttons, fields, menus, links, tabs) in the frontmost window, each with an id and its frame in screenshot pixels. Cheaper and more precise than reading pixels; use it before clicking small or crowded controls.",
                   properties: [:]),
            custom(pressElement,
                   "Press an element from the most recent read_ui list by id. More reliable than clicking coordinates. Ids are only valid until the next read_ui call.",
                   properties: ["id": ["type": "integer", "description": "Element id from read_ui."]]),
            custom(overlayDraw,
                   "Draw on a transparent layer over the user's screen, in screenshot pixel coordinates. Use it to explain, label, sketch ideas or point at things. The layer is not visible in your screenshots; its contents are listed in each user message. For text, x/y is the top-left corner; for box and highlight, (x,y) to (x2,y2) are opposite corners; for arrow, it points from (x,y) to (x2,y2). Set unused fields to 0 or an empty string.",
                   properties: [
                       "items": [
                           "type": "array",
                           "items": [
                               "type": "object",
                               "properties": [
                                   "kind": ["type": "string", "enum": overlayKinds],
                                   "x": ["type": "number"], "y": ["type": "number"],
                                   "x2": ["type": "number"], "y2": ["type": "number"],
                                   "text": ["type": "string"],
                                   "color": ["type": "string", "enum": overlayColors],
                                   "size": ["type": "number", "description": "Font size or line width in screenshot pixels."],
                               ],
                               "required": ["kind", "x", "y", "x2", "y2", "text", "color", "size"],
                               "additionalProperties": false,
                           ],
                       ],
                   ]),
            custom(overlayClear, "Remove everything drawn with overlay_draw.", properties: [:]),
            custom(openApp,
                   "Open or switch to a Mac app by name, for example \"Safari\" or \"Photo Booth\". Faster than Spotlight.",
                   properties: ["name": ["type": "string"]]),
            custom(showMessage,
                   "Write a short message on the user's screen, in a card under Freefall's status bar. This is the only way to tell them something: answering a question, asking for something you need, or reporting a problem. Keep it short and don't narrate routine steps.",
                   properties: ["text": ["type": "string"]]),
            custom(requestConfirmation,
                   "Ask the user to approve an irreversible or outward-facing action (sending, posting, buying, paying, deleting, submitting) before doing it. Returns \"approved\" or \"denied\".",
                   properties: ["summary": ["type": "string", "description": "What you are about to do, e.g. \"send the email to Andrew\"."]]),
            custom(taskDone,
                   "Call this as the last tool call of a turn whose actions finish the task. Freefall runs the actions and then stops, without sending you another screenshot. Don't call it if you need to see the result to know the task worked.",
                   properties: [:]),
        ]
    }

    static func custom(_ name: String, _ description: String, properties: JSONObject) -> JSONObject {
        [
            "name": name,
            "description": description,
            "strict": true,
            "eager_input_streaming": true,
            "input_schema": [
                "type": "object",
                "properties": properties,
                "required": Array(properties.keys).sorted(),
                "additionalProperties": false,
            ],
        ]
    }
}
