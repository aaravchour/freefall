import CoreGraphics
import XCTest
@testable import FreefallCore

final class KeyMapTests: XCTestCase {
    func testNamedKeysAndCombos() {
        XCTAssertEqual(KeyMap.parse("Return"), KeyCombo(keyCode: 36))
        XCTAssertEqual(KeyMap.parse("super+c"), KeyCombo(keyCode: 8, modifiers: .command))
        XCTAssertEqual(KeyMap.parse("ctrl+shift+Tab"), KeyCombo(keyCode: 48, modifiers: [.control, .shift]))
        XCTAssertEqual(KeyMap.parse("alt+Left"), KeyCombo(keyCode: 123, modifiers: .option))
        XCTAssertEqual(KeyMap.parse("F5"), KeyCombo(keyCode: 96))
        XCTAssertEqual(KeyMap.parse("A"), KeyCombo(keyCode: 0, modifiers: .shift))
        XCTAssertEqual(KeyMap.parse("cmd++"), KeyCombo(keyCode: 24, modifiers: [.command, .shift]))
        XCTAssertNil(KeyMap.parse("hyper+q"))
        XCTAssertNil(KeyMap.parse("NotAKey"))
    }

    func testClickModifiers() {
        XCTAssertEqual(KeyMap.modifiers(nil), [])
        XCTAssertEqual(KeyMap.modifiers("shift"), .shift)
        XCTAssertEqual(KeyMap.modifiers("ctrl+super"), [.control, .command])
        XCTAssertNil(KeyMap.modifiers("banana"))
    }
}

final class GeometryTests: XCTestCase {
    func testFitKeepsAspectRatioWithinLimits() {
        let size = ScreenGeometry.fit(CGSize(width: 1512, height: 982))
        XCTAssertLessThanOrEqual(size.width * size.height, 1_150_000)
        XCTAssertEqual(size.width / size.height, 1512.0 / 982.0, accuracy: 0.01)
        XCTAssertEqual(ScreenGeometry.fit(CGSize(width: 800, height: 600)), CGSize(width: 800, height: 600))
    }

    func testRoundTripBetweenScreenshotAndScreen() {
        let g = ScreenGeometry(pointSize: CGSize(width: 1512, height: 982), shotSize: CGSize(width: 1331, height: 864))
        let screen = g.toScreen(CGPoint(x: 665, y: 432))
        let back = g.toShot(screen)
        XCTAssertEqual(back.x, 665, accuracy: 1)
        XCTAssertEqual(back.y, 432, accuracy: 1)
        // Out-of-range coordinates are clamped onto the display.
        let clamped = g.toScreen(CGPoint(x: 99999, y: -5))
        XCTAssertLessThan(clamped.x, 1512)
        XCTAssertEqual(clamped.y, 0)
    }
}

final class SafetyRulesTests: XCTestCase {
    func testRiskyLabels() {
        XCTAssertTrue(SafetyRules.isRisky(label: "Send"))
        XCTAssertTrue(SafetyRules.isRisky(label: "Place order"))
        XCTAssertTrue(SafetyRules.isRisky(label: "Move to Trash and Delete"))
        XCTAssertFalse(SafetyRules.isRisky(label: "New Game"))
        XCTAssertFalse(SafetyRules.isRisky(label: "Sender details"))
    }

    func testBlockedApps() {
        XCTAssertTrue(SafetyRules.isBlocked(bundleID: "com.apple.keychainaccess"))
        XCTAssertFalse(SafetyRules.isBlocked(bundleID: "com.apple.Safari"))
        XCTAssertTrue(SafetyRules.isBlocked(appName: "1Password"))
        XCTAssertFalse(SafetyRules.isBlocked(appName: "Photo Booth"))
    }

    func testConfirmationAnswers() {
        XCTAssertEqual(SafetyRules.confirmationAnswer("Yes, go ahead."), true)
        XCTAssertEqual(SafetyRules.confirmationAnswer("No, don't send it"), false)
        XCTAssertEqual(SafetyRules.confirmationAnswer("Okay"), true)
        XCTAssertNil(SafetyRules.confirmationAnswer("what's for lunch"))
    }

    func testStopCommands() {
        XCTAssertTrue(SafetyRules.isStopCommand("Stop!"))
        XCTAssertTrue(SafetyRules.isStopCommand("okay hold on"))
        XCTAssertFalse(SafetyRules.isStopCommand("go to the bus stop on the map and zoom in"))
    }
}

final class ConversationTests: XCTestCase {
    func testMergesIntoUnansweredUserTurnAndDropsStaleScreenshot() {
        var c = Conversation()
        c.addUser([ToolResults.text("open safari"), ToolResults.image(base64: "AAA")])
        c.addUser([ToolResults.text("actually open notes"), ToolResults.image(base64: "BBB")])
        XCTAssertEqual(c.messages.count, 1)
        let content = c.messages[0]["content"] as? [JSONObject] ?? []
        XCTAssertEqual(content.compactMap { $0["text"] as? String }, ["open safari", "actually open notes"])
        XCTAssertEqual(c.imageCount, 1)
    }

    func testFillsMissingToolResultsAfterInterruption() {
        var c = Conversation()
        c.addUser([ToolResults.text("hi")])
        c.addAssistant([
            ["type": "tool_use", "id": "a", "name": "left_click", "toolset_name": "computer", "input": [:]],
            ["type": "tool_use", "id": "b", "name": "say", "input": ["text": "x"]],
        ])
        let call: JSONObject = ["id": "a", "toolset_name": "computer"]
        c.addUser([ToolResults.result(for: call, content: "OK"), ToolResults.text("next")])
        let content = c.messages[2]["content"] as? [JSONObject] ?? []
        let ids = content.compactMap { $0["tool_use_id"] as? String }
        XCTAssertEqual(Set(ids), ["a", "b"])
        let filled = content.first { $0["tool_use_id"] as? String == "b" }
        XCTAssertEqual(filled?["is_error"] as? Bool, true)
        XCTAssertNil(filled?["toolset_name"])
    }

    func testResetCarriesRecentUtterances() {
        var c = Conversation(now: Date(timeIntervalSince1970: 0))
        for i in 0..<7 { c.noteUtterance("u\(i)", now: Date(timeIntervalSince1970: 0)) }
        c.addUser([ToolResults.text("x")], now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(c.needsReset(now: Date(timeIntervalSince1970: 1000)))
        XCTAssertFalse(c.needsReset(now: Date(timeIntervalSince1970: 10)))
        XCTAssertEqual(c.reset(), ["u2", "u3", "u4", "u5", "u6"])
        XCTAssertTrue(c.isEmpty)
    }

    func testCountsImagesInsideToolResults() {
        var c = Conversation()
        c.addUser([ToolResults.text("x"), ToolResults.image(base64: "A")])
        c.addAssistant([["type": "tool_use", "id": "s", "name": "screenshot", "toolset_name": "computer", "input": [:]]])
        let call: JSONObject = ["id": "s", "toolset_name": "computer"]
        c.addUser([ToolResults.result(for: call, content: [ToolResults.image(base64: "B")])])
        XCTAssertEqual(c.imageCount, 2)
    }
}

final class RequestBuilderTests: XCTestCase {
    func testBodyCarriesSpeedFallbacksEffortAndCaching() {
        var s = AgentSettings()
        s.model = "claude-opus-5-5"
        let body = RequestBuilder.body(settings: s, messages: [])
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["speed"] as? String, "fast")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        XCTAssertEqual((body["output_config"] as? JSONObject)?["effort"] as? String, "low")
        XCTAssertNotNil(body["cache_control"])
        XCTAssertEqual(RequestBuilder.headers(credential: .apiKey("k"), settings: s)["anthropic-beta"], RequestBuilder.fallbackBeta)

        s.fastMode = false
        s.useFallbacks = false
        let plain = RequestBuilder.body(settings: s, messages: [])
        XCTAssertNil(plain["speed"])
        XCTAssertNil(plain["fallbacks"])
        XCTAssertNil(RequestBuilder.headers(credential: .apiKey("k"), settings: s)["anthropic-beta"])
    }

    func testToolsetEntryAndStrictCustomTools() {
        let tools = ToolCatalog.definitions()
        XCTAssertEqual(tools.first?["type"] as? String, "computer_toolset_20260801")
        XCTAssertNil(tools.first?["name"])
        for tool in tools.dropFirst() {
            XCTAssertEqual(tool["strict"] as? Bool, true)
            let schema = tool["input_schema"] as? JSONObject
            XCTAssertEqual(schema?["additionalProperties"] as? Bool, false)
            let props = (schema?["properties"] as? JSONObject)?.keys.sorted() ?? []
            XCTAssertEqual(schema?["required"] as? [String], props)
        }
        // The whole body must serialize.
        XCTAssertNoThrow(try JSONCoding.data(RequestBuilder.body(settings: AgentSettings(), messages: [])))
    }

    func testToolResultsEchoToolsetName() {
        let computer: JSONObject = ["id": "1", "toolset_name": "computer"]
        let custom: JSONObject = ["id": "2", "name": "say"]
        XCTAssertEqual(ToolResults.result(for: computer, content: "OK")["toolset_name"] as? String, "computer")
        XCTAssertNil(ToolResults.result(for: custom, content: "OK")["toolset_name"])
        XCTAssertEqual(ToolResults.notExecuted(for: computer)["content"] as? String, ToolResults.notExecutedComputer)
        let withImage = ToolResults.appending(ToolResults.image(base64: "A"), to: ToolResults.result(for: computer, content: "OK"))
        XCTAssertEqual((withImage["content"] as? [JSONObject])?.count, 2)
    }

    func testCredentialHeaders() {
        let s = AgentSettings()
        let key = RequestBuilder.headers(credential: .apiKey("sk-test"), settings: s)
        XCTAssertEqual(key["x-api-key"], "sk-test")
        XCTAssertNil(key["authorization"])
        let token = RequestBuilder.headers(credential: .bearer("tok", source: "ant"), settings: s)
        XCTAssertEqual(token["authorization"], "Bearer tok")
        XCTAssertNil(token["x-api-key"])
    }

    func testSonnetTurnsThinkingOffAndSkipsFastMode() {
        var settings = AgentSettings()
        settings.model = "claude-sonnet-5-5"
        settings.fastMode = true
        let body = RequestBuilder.body(settings: settings, messages: [])
        XCTAssertEqual((body["thinking"] as? [String: String])?["type"], "between_tools")
        XCTAssertNil(body["speed"])

        var opusSettings = AgentSettings()
        opusSettings.model = "claude-opus-5-5"
        let opus = RequestBuilder.body(settings: opusSettings, messages: [])
        XCTAssertNil(opus["thinking"])
        XCTAssertEqual(opus["speed"] as? String, "fast")
    }

    func testHaikuIsDefaultWithThinkingOffAndNoFallbacks() {
        let settings = AgentSettings()
        XCTAssertEqual(settings.model, "claude-haiku-5-5")
        let body = RequestBuilder.body(settings: settings, messages: [])
        XCTAssertEqual((body["thinking"] as? [String: String])?["type"], "disabled")
        XCTAssertNil(body["speed"])
        XCTAssertNil(body["fallbacks"])
        XCTAssertNil(RequestBuilder.headers(credential: .apiKey("k"), settings: settings)["anthropic-beta"])
        XCTAssertEqual((body["tool_choice"] as? [String: String])?["type"], "any")
    }

    func testOnlyHaikuForcesToolUse() {
        var settings = AgentSettings()
        for model in ["claude-sonnet-5-5", "claude-opus-5-5"] {
            settings.model = model
            XCTAssertNil(RequestBuilder.body(settings: settings, messages: [])["tool_choice"], model)
        }
    }

    func testOldSavedSettingsFallBackToNewDefaults() throws {
        // Settings saved before `version` existed decode as invalid, so the app uses the new defaults.
        let old = #"{"model":"claude-opus-5-5","effort":"low","fastMode":true,"useFallbacks":true,"maxTokens":16000}"#
        XCTAssertThrowsError(try JSONDecoder().decode(AgentSettings.self, from: Data(old.utf8)))
    }
}
