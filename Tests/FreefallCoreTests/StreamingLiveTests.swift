import XCTest
@testable import FreefallCore

final class StreamingLiveTests: XCTestCase {
    func testPartialStringGrowsAsJSONArrives() {
        XCTAssertNil(PartialJSON.string("text", in: #"{"te"#))
        XCTAssertNil(PartialJSON.string("text", in: #"{"text": "#))
        XCTAssertEqual(PartialJSON.string("text", in: #"{"text": ""#), "")
        XCTAssertEqual(PartialJSON.string("text", in: #"{"text": "The first com"#), "The first com")
        XCTAssertEqual(PartialJSON.string("text", in: #"{"text": "done"}"#), "done")
    }

    func testPartialStringDecodesEscapesAndWaitsForIncompleteOnes() {
        XCTAssertEqual(PartialJSON.string("text", in: #"{"text":"say \"hi\"\nnow"#), "say \"hi\"\nnow")
        XCTAssertEqual(PartialJSON.string("text", in: #"{"text":"a\/b é"#), "a/b é")
        XCTAssertEqual(PartialJSON.string("text", in: #"{"text":"cut \"#), "cut ")
        XCTAssertEqual(PartialJSON.string("text", in: #"{"text":"cut \u00"#), "cut ")
    }

    func testAccumulatorReportsToolInputAsItStreams() throws {
        let accumulator = StreamAccumulator()
        try accumulator.handle(#"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"show_message","input":{}}}"#)
        let first = try accumulator.handle(#"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"text\": \"Hel"}}"#)
        let second = try accumulator.handle(#"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"lo\"}"}}"#)
        guard case let .toolInputDelta(_, name, json1) = first.first, case let .toolInputDelta(_, _, json2) = second.first else {
            return XCTFail("expected tool input deltas")
        }
        XCTAssertEqual(name, "show_message")
        XCTAssertEqual(PartialJSON.string("text", in: json1), "Hel")
        XCTAssertEqual(PartialJSON.string("text", in: json2), "Hello")
    }

    func testRestoreDropsAnAbandonedGuess() {
        var conversation = Conversation()
        conversation.addUser([ToolResults.text("open notes")])
        conversation.addAssistant([["type": "tool_use", "id": "a", "name": "task_done", "input": [:] as JSONObject]])
        let before = conversation.snapshot
        conversation.noteUtterance("scro")
        conversation.addUser([ToolResults.text("The user says: scro")])
        conversation.restore(before)
        XCTAssertEqual(conversation.messages.count, 2)
        XCTAssertEqual(conversation.utterances, [])
        conversation.addUser([ToolResults.text("The user says: scroll")])
        let last = conversation.messages.last?["content"] as? [JSONObject] ?? []
        XCTAssertFalse(last.contains { ($0["text"] as? String)?.contains("scro\u{201D}") == true || ($0["text"] as? String) == "The user says: scro" })
    }
}
