import XCTest
@testable import FreefallCore

final class StreamingTests: XCTestCase {
    func testParserEmitsEachDataLineWithItsEventName() {
        var parser = SSEParser()
        XCTAssertNil(parser.feed("event: message_start"))
        XCTAssertEqual(parser.feed("data: {\"type\":\"message_start\"}"),
                       SSEEvent(event: "message_start", data: "{\"type\":\"message_start\"}"))
        XCTAssertNil(parser.feed(": keep-alive"))
        XCTAssertEqual(parser.feed("data:{}\r")?.data, "{}")
        XCTAssertEqual(parser.feed("data: x")?.event, "message")
    }

    private func run(_ events: [String], into acc: StreamAccumulator) throws -> [StreamAccumulator.Output] {
        try events.flatMap { try acc.handle($0) }
    }

    func testRebuildsTextThinkingAndToolUse() throws {
        let acc = StreamAccumulator()
        let outputs = try run([
            #"{"type":"message_start","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":10}}}"#,
            #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"On "}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"it."}}"#,
            #"{"type":"content_block_stop","index":1}"#,
            #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"left_click","toolset_name":"computer","input":{}}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"coordinate\":"}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"[512,742]}"}}"#,
            #"{"type":"content_block_stop","index":2}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":42}}"#,
            #"{"type":"message_stop"}"#,
        ], into: acc)

        XCTAssertEqual(acc.stopReason, "tool_use")
        XCTAssertEqual(acc.messageID, "msg_1")
        XCTAssertEqual(acc.usage["output_tokens"] as? Int, 42)
        XCTAssertEqual(acc.usage["input_tokens"] as? Int, 10)
        XCTAssertTrue(acc.stopped)

        let content = acc.content
        XCTAssertEqual(content.count, 3)
        XCTAssertEqual(content[0]["thinking"] as? String, "hm")
        XCTAssertEqual(content[0]["signature"] as? String, "sig")
        XCTAssertEqual(content[1]["text"] as? String, "On it.")
        XCTAssertEqual(content[2]["toolset_name"] as? String, "computer")
        XCTAssertEqual((content[2]["input"] as? JSONObject)?["coordinate"] as? [Int], [512, 742])

        let completed = outputs.compactMap { output -> (Int, Bool)? in
            if case let .blockCompleted(index, _, valid) = output { return (index, valid) }
            return nil
        }
        XCTAssertEqual(completed.map(\.0), [0, 1, 2])
        XCTAssertTrue(completed.allSatisfy(\.1))
    }

    func testToolUseWithNoInputDeltasGetsEmptyObject() throws {
        let acc = StreamAccumulator()
        _ = try run([
            #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"screenshot","toolset_name":"computer","input":{}}}"#,
            #"{"type":"content_block_stop","index":0}"#,
        ], into: acc)
        XCTAssertNotNil(acc.content[0]["input"] as? JSONObject)
    }

    func testInvalidToolInputIsFlagged() throws {
        let acc = StreamAccumulator()
        let outputs = try run([
            #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"t","name":"say","input":{}}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"text\": \"unterminated"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
        ], into: acc)
        guard case let .blockCompleted(_, _, valid) = outputs.last else { return XCTFail("no completion") }
        XCTAssertFalse(valid)
    }

    func testUnknownBlocksArePreservedUnchanged() throws {
        let acc = StreamAccumulator()
        _ = try run([
            #"{"type":"content_block_start","index":0,"content_block":{"type":"fallback","from":{"model":"a"},"to":{"model":"b"}}}"#,
            #"{"type":"content_block_stop","index":0}"#,
        ], into: acc)
        XCTAssertEqual(acc.content[0]["type"] as? String, "fallback")
        XCTAssertEqual((acc.content[0]["to"] as? JSONObject)?["model"] as? String, "b")
    }

    func testErrorEventThrows() {
        let acc = StreamAccumulator()
        XCTAssertThrowsError(try acc.handle(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
    }
}
