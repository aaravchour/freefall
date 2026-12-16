import AppKit
import FreefallCore
import os

/// The orchestrator: listens, runs the model turn loop, executes actions as they
/// stream in, and handles interruptions and confirmations.
@MainActor
final class Agent {
    enum Phase: String {
        case off = "Off"
        case listening = "Listening"
        case thinking = "Thinking"
        case acting = "Acting"
        case confirming = "Waiting for your OK"
    }

    private let overlay = OverlayController()
    private let pill = StatusPill()
    private let speech = SpeechListener()
    private let reply = ReplyBubble()
    private let screen = ScreenCapturer()
    private let actuator = Actuator()
    private let uiTree = UITreeReader()
    private let client = AnthropicClient()
    let credentials = CredentialProvider()
    private let log = Logger(subsystem: "dev.freefall.app", category: "agent")
    private let detailLog = Logger(subsystem: "dev.freefall.app", category: "detail")

    static let detailedLoggingKey = "detailedLogging"
    /// Off by default: when on, what you say, what Freefall says and every
    /// action's input are written to the system log unredacted.
    var detailedLogging: Bool {
        get { UserDefaults.standard.bool(forKey: Self.detailedLoggingKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.detailedLoggingKey) }
    }

    var settings = SettingsStore.load() {
        didSet { SettingsStore.save(settings) }
    }

    private var conversation = Conversation()
    private var turnTask: Task<Void, Never>?
    private var executedThisTurn: [String] = []
    private var geometry: ScreenGeometry?
    private var pendingConfirmation: CheckedContinuation<Bool, Never>?
    private var lastApproval = Date.distantPast
    private var fastModePausedUntil = Date.distantPast
    private var fallbacksUnsupported = false
    private var modelText = ""
    /// Requests in a row where every action failed; stops runaway retry loops.
    private var failedSteps = 0
    /// Set when the model calls task_done; the turn ends without another request.
    private var taskDone = false
    private var stepCount = 0

    // Starting before the user finishes talking: once the live transcript has
    // been stable for a moment, the request goes out on that guess. Its actions
    // wait until the final transcript confirms it; if the user keeps talking or
    // says something else, the guess is cancelled and the history rolled back.
    private var speculativeText: String?
    private var speculationWaiters: [CheckedContinuation<Void, Never>] = []
    private var speculationTimer: DispatchWorkItem?
    private var speculationSnapshot: Conversation.Snapshot?
    private var pendingRestore: Conversation.Snapshot?
    private var abandonedTask: Task<Void, Never>?
    private var latestPartial = ""
    private static let speculationDelay: TimeInterval = 0.4

    private(set) var phase: Phase = .off {
        didSet { pill.setPhase(phase.rawValue); onChange?() }
    }
    private(set) var lastTiming = "No turns yet"
    var onChange: (() -> Void)?
    /// Called when a task can't start because permissions are missing.
    var onNeedsSetup: (() -> Void)?

    var isListening: Bool { speech.isRunning }
    var isBusy: Bool { turnTask != nil }

    private static let maxStepsPerRequest = 60

    // MARK: - Listening

    private var started = false

    /// Wires up speech and starts listening. Safe to call more than once.
    func start() {
        guard !started else { return }
        started = true
        speech.onPartial = { [weak self] text in self?.heardPartial(text) }
        speech.onFinal = { [weak self] text in self?.heardFinal(text) }
        setListening(true)
    }

    func toggleListening() {
        guard started else { return start() }
        setListening(!speech.isRunning)
    }

    func setListening(_ on: Bool) {
        if on {
            do {
                try speech.start()
                phase = isBusy ? phase : .listening
                pill.setDetail("⌃⌥Space to pause · ⌃⌥Esc to stop")
            } catch {
                phase = .off
                pill.setDetail("Mic unavailable: \(error.localizedDescription)")
            }
        } else {
            abandonSpeculation()
            speech.stop()
            phase = isBusy ? phase : .off
            pill.setDetail("⌃⌥Space to listen")
        }
    }

    private func heardPartial(_ text: String) {
        latestPartial = text
        pill.setDetail("“\(text)”")
        // Explicit stop words interrupt immediately, mid-sentence.
        if isBusy, pendingConfirmation == nil, SafetyRules.isStopCommand(text) {
            abandonSpeculation()
            stopTask(reason: "Stopped.")
            return
        }
        if let guess = speculativeText, Self.normalized(guess) != Self.normalized(text) {
            abandonSpeculation() // still talking: the guess is out of date
        }
        scheduleSpeculation(text)
    }

    private func scheduleSpeculation(_ text: String) {
        speculationTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.latestPartial == text, self.speculativeText == nil, !self.isBusy,
                  self.pendingConfirmation == nil, !SafetyRules.isStopCommand(text) else { return }
            self.startSpeculation(text)
        }
        speculationTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.speculationDelay, execute: work)
    }

    private func startSpeculation(_ text: String) {
        detail("Starting early on: \(text)")
        speculativeText = text
        speculationSnapshot = nil
        launch(utterance: text, note: nil, speculative: true)
    }

    /// The final transcript matched the guess: let its actions run.
    private func confirmSpeculation() {
        detail("Early start confirmed")
        speculativeText = nil
        let waiters = speculationWaiters
        speculationWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Cancels a guess that hasn't been confirmed. Nothing ran yet, so the
    /// history only needs its unanswered user turn removed.
    private func abandonSpeculation() {
        guard speculativeText != nil else { return }
        detail("Early start dropped")
        speculativeText = nil
        turnTask?.cancel()
        abandonedTask = turnTask
        turnTask = nil
        pendingRestore = speculationSnapshot ?? pendingRestore
        speculationSnapshot = nil
        let waiters = speculationWaiters
        speculationWaiters = []
        waiters.forEach { $0.resume() }
        phase = speech.isRunning ? .listening : .off
    }

    /// Holds a speculative turn's actions until the user has finished talking.
    private func awaitGoAhead() async {
        guard speculativeText != nil else { return }
        await withCheckedContinuation { speculationWaiters.append($0) }
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased()
            .filter { $0.isLetter || $0.isNumber || $0 == " " }
            .split(separator: " ").joined(separator: " ")
    }

    private func heardFinal(_ text: String) {
        detail("Heard: \(text)")
        speculationTimer?.cancel()
        latestPartial = ""
        if pendingConfirmation != nil {
            if let answer = SafetyRules.confirmationAnswer(text) { resolveConfirmation(answer, source: "spoken answer") }
            return
        }
        if SafetyRules.isStopCommand(text) {
            abandonSpeculation()
            if isBusy { stopTask(reason: "Stopped.") }
            return
        }
        if let guess = speculativeText {
            if Self.normalized(guess) == Self.normalized(text) {
                confirmSpeculation()
                return
            }
            abandonSpeculation()
        }
        submit(text)
    }

    // MARK: - Task control

    /// Kill switch: cancel the request, answer any pending confirmation with no,
    /// and stop talking.
    func stopTask(reason: String) {
        abandonSpeculation()
        turnTask?.cancel()
        turnTask = nil
        resolveConfirmation(false, source: "task stopped")
        reply.hide()
        overlay.showConfirmation(nil)
        phase = speech.isRunning ? .listening : .off
        pill.setDetail(reason)
    }

    func newConversation() {
        abandonSpeculation()
        stopTask(reason: "Starting fresh.")
        _ = conversation.reset()
        pendingRestore = nil
        overlay.clear()
    }

    /// A new utterance always wins: an in-flight turn is cancelled, and the
    /// model is told which actions already ran before the interruption.
    private func submit(_ utterance: String) {
        var note: String?
        if turnTask != nil {
            note = executedThisTurn.isEmpty
                ? "You were interrupted before taking any action in your last turn."
                : "You were interrupted. These actions had already run: \(executedThisTurn.joined(separator: "; "))."
        }
        launch(utterance: utterance, note: note, speculative: false)
    }

    /// Starts a turn once the previous one (or an abandoned guess) has wound
    /// down, rolling back an abandoned guess's history first.
    private func launch(utterance: String, note: String?, speculative: Bool) {
        let previous = turnTask ?? abandonedTask
        previous?.cancel()
        abandonedTask = nil
        turnTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            if let restore = self.pendingRestore {
                self.conversation.restore(restore)
                self.pendingRestore = nil
            }
            if speculative { self.speculationSnapshot = self.conversation.snapshot }
            await self.run(utterance: utterance, note: note)
        }
    }

    // MARK: - Turn loop

    private func run(utterance: String, note: String?) async {
        defer {
            if !Task.isCancelled {
                turnTask = nil
                phase = speech.isRunning ? .listening : .off
            }
        }
        guard await credentials.current() != nil else {
            await awaitGoAhead()
            guard !Task.isCancelled else { return }
            pill.setDetail("Sign in or add an API key from the menu bar icon.")
            say("I'm not signed in yet. Use the menu bar icon to sign in.")
            return
        }

        var carried: [String] = []
        if conversation.needsReset() { carried = conversation.reset() }
        // Without these, every screenshot or click fails and the model just keeps retrying.
        let granted = await Permissions.freshStatus()
        guard granted.screen, granted.accessibility else {
            await awaitGoAhead()
            guard !Task.isCancelled else { return }
            log.error("Task not started: Screen Recording or Accessibility is missing")
            pill.setDetail("Freefall needs Screen Recording and Accessibility. Opening setup…")
            say("I need a couple of permissions first. I've opened the setup window.")
            onNeedsSetup?()
            return
        }
        failedSteps = 0
        stepCount = 0
        reply.hide()
        log.notice("Task: \(utterance, privacy: .private)")
        conversation.noteUtterance(utterance)

        var text = "[\(Self.clock.string(from: Date()))] "
        if !carried.isEmpty {
            text += "(New conversation. Recently the user said: \(carried.map { "“\($0)”" }.joined(separator: ", ")).) "
        }
        if let note { text += "(\(note)) " }
        text += "On-screen overlay: \(overlay.describe()). The user says: “\(utterance)”"
        var blocks = [ToolResults.text(text)]
        if let shot = try? await captureScreen() {
            blocks.append(ToolResults.image(base64: shot.base64))
        }
        guard !Task.isCancelled else { return }
        conversation.addUser(blocks)

        for _ in 0..<Self.maxStepsPerRequest {
            guard !Task.isCancelled else { return }
            guard let outcome = await step() else { return }
            if !outcome { return }
        }
        say("I've taken a lot of steps on this. Tell me if you want me to keep going.")
    }

    /// One model request. Returns true to keep looping, false when the turn is
    /// done, nil when it was cancelled or failed.
    private func step() async -> Bool? {
        phase = .thinking
        if speculativeText == nil { pill.setDetail(stepCount == 0 ? "" : "step \(stepCount + 1)") }
        executedThisTurn = []
        taskDone = false
        stepCount += 1
        modelText = ""
        let started = Date()
        var firstBlockAt: Date?
        var results: [JSONObject] = []
        var batchFailed = false
        var lastComputerAction: String?
        var calledTools: [String] = []

        var settings = self.settings
        if Date() < fastModePausedUntil { settings.fastMode = false }
        if fallbacksUnsupported { settings.useFallbacks = false }

        let accumulator: StreamAccumulator
        do {
            accumulator = try await requestWithRetry(settings: settings) { block, valid in
                if firstBlockAt == nil { firstBlockAt = Date() }
                guard block["type"] as? String == "tool_use" else { return }
                await self.awaitGoAhead()
                if Task.isCancelled { return }
                if batchFailed {
                    results.append(ToolResults.notExecuted(for: block))
                    return
                }
                self.phase = .acting
                let result = await self.execute(block, inputValid: valid)
                results.append(result)
                if result["is_error"] as? Bool == true { batchFailed = true }
                let toolName = block["name"] as? String ?? ""
                calledTools.append(toolName)
                // Actions that change the screen get a fresh screenshot afterwards.
                if block["toolset_name"] != nil || Self.screenChangingTools.contains(toolName) {
                    lastComputerAction = toolName
                }
                self.phase = .thinking
            } onText: { text in
                self.modelText += text
            } onToolInput: { name, partial in
                // Write the message on screen as the model types it.
                guard name == ToolCatalog.showMessage, self.speculativeText == nil,
                      let text = PartialJSON.string("text", in: partial) else { return }
                self.reply.show(text, final: false)
            }
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            report(error)
            return nil
        }

        // The full reply arrived: record it and its results together, so the
        // history never ends on an unanswered tool call.
        if !results.isEmpty, !batchFailed, !taskDone, let last = lastComputerAction,
           !["screenshot", "zoom"].contains(last), let shot = try? await captureScreen() {
            results[results.count - 1] = ToolResults.appending(ToolResults.image(base64: shot.base64), to: results[results.count - 1])
        }
        if !modelText.isEmpty { detail("Model text: \(modelText)") }
        conversation.addAssistant(accumulator.content)
        if !results.isEmpty { conversation.addUser(results) }

        let errors = results.filter { $0["is_error"] as? Bool == true }
        failedSteps = !results.isEmpty && errors.count == results.count ? failedSteps + 1 : 0

        let total = Date().timeIntervalSince(started)
        let first = firstBlockAt.map { $0.timeIntervalSince(started) } ?? total
        let cached = accumulator.usage["cache_read_input_tokens"] as? Int ?? 0
        lastTiming = String(format: "Last request: first block %.2fs, total %.2fs, %d actions, %d cached tokens",
                            first, total, results.count, cached)
        log.notice("Step \(self.stepCount) tools=[\(calledTools.joined(separator: ","), privacy: .public)]: stop=\(accumulator.stopReason ?? "none", privacy: .public) \(self.lastTiming, privacy: .public)")
        onChange?()

        if failedSteps >= 3 {
            let reason = (errors.first?["content"] as? String) ?? "the same error"
            log.error("Stopping after 3 failed steps: \(reason, privacy: .public)")
            pill.setDetail("Stopped: actions keep failing (\(reason))")
            say("I keep running into errors, so I've stopped. \(reason)")
            return false
        }

        if taskDone && !batchFailed {
            log.notice("Task marked done by the model")
            return false
        }
        // A reply that only talks (or draws) is a report or a question for the
        // user: running another request would just come back with "done".
        if !calledTools.isEmpty, !batchFailed, calledTools.allSatisfy(Self.talkOnlyTools.contains) {
            return false
        }

        switch accumulator.stopReason {
        case "tool_use":
            return !results.isEmpty
        case "refusal":
            say("Sorry, I can't help with that one.")
            return false
        case "max_tokens":
            return !results.isEmpty
        default:
            return false
        }
    }

    private static let screenChangingTools: Set<String> = [ToolCatalog.openApp, ToolCatalog.pressElement]
    private static let talkOnlyTools: Set<String> = [ToolCatalog.showMessage, ToolCatalog.taskDone, ToolCatalog.overlayDraw, ToolCatalog.overlayClear]

    private static let retryableNetworkErrors: Set<URLError.Code> = [
        .networkConnectionLost, .timedOut, .cannotConnectToHost, .secureConnectionFailed,
    ]

    private func requestWithRetry(settings: AgentSettings,
                                  onBlock: (JSONObject, Bool) async -> Void,
                                  onText: (String) -> Void,
                                  onToolInput: (String, String) -> Void) async throws -> StreamAccumulator {
        var settings = settings
        var streamedAnything = false
        let onBlock: (JSONObject, Bool) async -> Void = { block, valid in
            streamedAnything = true
            await onBlock(block, valid)
        }
        for attempt in 0..<3 {
            // Ask each time: a browser sign-in's token is short-lived.
            guard let credential = await credentials.current() else {
                throw APIError(status: 401, type: "not_signed_in", message: "No API key or sign-in found.")
            }
            do {
                let body = RequestBuilder.body(settings: settings, messages: conversation.messages)
                let headers = RequestBuilder.headers(credential: credential, settings: settings)
                return try await client.stream(body: body, headers: headers, onBlock: onBlock, onText: onText, onToolInput: onToolInput)
            } catch let error as URLError where attempt < 2 && !streamedAnything && Self.retryableNetworkErrors.contains(error.code) {
                // Usually a pooled connection that went stale (for example after an
                // interrupted request). Nothing ran yet, so sending again is safe.
                log.notice("Retrying after network error: \(error.localizedDescription, privacy: .public)")
                try await Task.sleep(nanoseconds: 300_000_000)
                continue
            } catch let error as APIError where attempt < 2 {
                let message = error.message.lowercased()
                if error.status == 401, case .bearer = credential {
                    // The cached token may have just expired; ant refreshes it on the next ask.
                    credentials.invalidate()
                    continue
                }
                if settings.fastMode, error.status == 429 || message.contains("speed") || message.contains("fast") {
                    // Fast mode has its own rate limit; fall back to standard speed for a while.
                    settings.fastMode = false
                    fastModePausedUntil = Date().addingTimeInterval(300)
                    continue
                }
                if settings.useFallbacks, error.status == 400, message.contains("fallback") {
                    settings.useFallbacks = false
                    fallbacksUnsupported = true
                    continue
                }
                if error.status == 529 || error.status == 503 {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                throw error
            }
        }
        throw APIError(status: 0, type: "retry_exhausted", message: "The request kept failing.")
    }

    private func report(_ error: Error) {
        log.error("\(error.localizedDescription, privacy: .public)")
        if let api = error as? APIError, api.status == 401 {
            pill.setDetail("Not signed in, or the sign-in was rejected. Fix it from the menu bar icon.")
            say("I couldn't sign in to the Claude API.")
        } else {
            pill.setDetail("Error: \(error.localizedDescription)")
            say("Something went wrong talking to the model.")
        }
    }

    // MARK: - Screen

    private func captureScreen() async throws -> Screenshot {
        let shot = try await screen.capture()
        geometry = shot.geometry
        return shot
    }

    private func currentGeometry() async throws -> ScreenGeometry {
        if let geometry { return geometry }
        return try await captureScreen().geometry
    }

    private var frontmostIsBlocked: Bool {
        SafetyRules.isBlocked(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    // MARK: - Actions

    private func execute(_ call: JSONObject, inputValid: Bool) async -> JSONObject {
        let name = call["name"] as? String ?? ""
        guard inputValid else {
            return ToolResults.result(for: call, content: "The tool input wasn't valid JSON.", isError: true)
        }
        let input = call["input"] as? JSONObject ?? [:]
        detail("Action \(name) \(Self.json(input))")
        if name != ToolCatalog.showMessage { pill.setDetail(Self.activity(name, input)) }
        do {
            let content = try await perform(name, input, isComputer: call["toolset_name"] != nil)
            executedThisTurn.append(Self.describe(name, input))
            if let text = content as? String { detail("Action \(name) result: \(text)") }
            return ToolResults.result(for: call, content: content)
        } catch is CancellationError {
            // A new utterance interrupted this turn; not a failure.
            log.notice("Action \(name, privacy: .public) interrupted")
            return ToolResults.result(for: call, content: "Interrupted by the user.", isError: true)
        } catch {
            log.error("Action \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return ToolResults.result(for: call, content: error.localizedDescription, isError: true)
        }
    }

    private func perform(_ name: String, _ input: JSONObject, isComputer: Bool) async throws -> Any {
        if isComputer { return try await performComputer(name, input) }
        switch name {
        case ToolCatalog.readUI:
            return uiTree.read(geometry: try await currentGeometry())

        case ToolCatalog.pressElement:
            guard let id = (input["id"] as? NSNumber)?.intValue, let element = uiTree.element(id) else {
                throw ActionError("No element with that id. Call read_ui again.")
            }
            let hit = UITreeReader.describe(element)
            try await checkSafety(hit, action: "press “\(hit.label)”", risky: true)
            if let frame = UITreeReader.frame(element) { overlay.flash(at: CGPoint(x: frame.midX, y: frame.midY)) }
            guard UITreeReader.press(element) else { throw ActionError("That element couldn't be pressed.") }
            return "OK"

        case ToolCatalog.overlayDraw:
            let g = try await currentGeometry()
            let raw = input["items"] as? [JSONObject] ?? []
            overlay.draw(raw.compactMap { Self.overlayItem($0, geometry: g) })
            return "OK"

        case ToolCatalog.overlayClear:
            overlay.clear()
            return "OK"

        case ToolCatalog.openApp:
            let app = (input["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !app.isEmpty else { throw ActionError("No app name given.") }
            guard !SafetyRules.isBlocked(appName: app) else { throw ActionError("Freefall doesn't open password managers.") }
            try await Self.openApp(named: app)
            return "OK"

        case ToolCatalog.taskDone:
            taskDone = true
            return "OK"

        case ToolCatalog.showMessage:
            let text = input["text"] as? String ?? ""
            if !text.isEmpty { say(text) }
            return "OK"

        case ToolCatalog.requestConfirmation:
            let summary = input["summary"] as? String ?? "continue"
            return await confirm(summary) ? "approved" : "denied"

        default:
            throw ActionError("Unknown tool \(name).")
        }
    }

    private func performComputer(_ name: String, _ input: JSONObject) async throws -> Any {
        let g = try await currentGeometry()
        func point(_ key: String) -> CGPoint? {
            guard let values = input[key] as? [Any], values.count == 2,
                  let x = (values[0] as? NSNumber)?.doubleValue, let y = (values[1] as? NSNumber)?.doubleValue else { return nil }
            return g.toScreen(CGPoint(x: x, y: y))
        }
        func modifiers() throws -> KeyModifiers {
            guard let mods = KeyMap.modifiers(input["text"] as? String) else {
                throw ActionError("Unknown modifier keys \"\(input["text"] as? String ?? "")\".")
            }
            return mods
        }

        switch name {
        case "screenshot":
            if frontmostIsBlocked { return "The screen is hidden because a protected app (a password manager) is in front." }
            let shot = try await captureScreen()
            return [ToolResults.image(base64: shot.base64)]

        case "zoom":
            guard let region = input["region"] as? [NSNumber], region.count == 4 else {
                throw ActionError("zoom needs region [x0, y0, x1, y1].")
            }
            let rect = g.toScreen(CGRect(x: region[0].doubleValue, y: region[1].doubleValue,
                                         width: region[2].doubleValue - region[0].doubleValue,
                                         height: region[3].doubleValue - region[1].doubleValue).standardized)
            return [ToolResults.image(base64: try await screen.capture(region: rect))]

        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let target = point("coordinate")
            let mods = try modifiers()
            let at = target ?? actuator.cursorLocation
            try await checkPointer(at, action: name, risky: name == "left_click" || name == "double_click")
            overlay.flash(at: at)
            let button: Actuator.Button = name == "right_click" ? .right : name == "middle_click" ? .middle : .left
            let count = name == "double_click" ? 2 : name == "triple_click" ? 3 : 1
            await actuator.click(at: target, button: button, count: count, modifiers: mods)
            return "OK"

        case "left_click_drag":
            guard let start = point("start_coordinate"), let end = point("coordinate") else {
                throw ActionError("left_click_drag needs start_coordinate and coordinate.")
            }
            try await checkPointer(start, action: name, risky: false)
            await actuator.drag(from: start, to: end, modifiers: try modifiers())
            return "OK"

        case "mouse_move":
            guard let target = point("coordinate") else { throw ActionError("mouse_move needs coordinate.") }
            actuator.move(to: target)
            return "OK"

        case "left_mouse_down":
            try await checkPointer(actuator.cursorLocation, action: name, risky: false)
            actuator.mouseDown()
            return "OK"

        case "left_mouse_up":
            actuator.mouseUp()
            return "OK"

        case "cursor_position":
            let p = g.toShot(actuator.cursorLocation)
            return "X=\(Int(p.x)), Y=\(Int(p.y))"

        case "scroll":
            let target = point("coordinate")
            if let target { try await checkPointer(target, action: name, risky: false) }
            try actuator.scroll(at: target, direction: input["scroll_direction"] as? String ?? "down",
                                amount: (input["scroll_amount"] as? NSNumber)?.intValue ?? 3, modifiers: try modifiers())
            return "OK"

        case "type":
            if frontmostIsBlocked { throw ActionError("Freefall doesn't type into password managers.") }
            await actuator.type(input["text"] as? String ?? "")
            return "OK"

        case "key":
            let text = input["text"] as? String ?? ""
            guard let combo = KeyMap.parse(text) else { throw ActionError("Unknown key \"\(text)\".") }
            if frontmostIsBlocked { throw ActionError("Freefall doesn't operate password managers.") }
            actuator.press(combo, times: min(100, max(1, (input["repeat"] as? NSNumber)?.intValue ?? 1)))
            return "OK"

        case "hold_key":
            let text = input["text"] as? String ?? ""
            guard let combo = KeyMap.parse(text) else { throw ActionError("Unknown key \"\(text)\".") }
            await actuator.hold(combo, seconds: (input["duration"] as? NSNumber)?.doubleValue ?? 1)
            return "OK"

        case "wait":
            let seconds = min(300, max(0, (input["duration"] as? NSNumber)?.doubleValue ?? 1))
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return "OK"

        default:
            throw ActionError("Freefall doesn't support \(name).")
        }
    }

    // MARK: - Safety gate

    private func checkPointer(_ point: CGPoint, action: String, risky: Bool) async throws {
        guard let hit = UITreeReader.hitTest(point) else { return }
        if !hit.label.isEmpty, action.hasSuffix("click") {
            pill.setDetail("Clicking “\(hit.label.prefix(40))”")
        }
        try await checkSafety(hit, action: "click “\(hit.label)”", risky: risky)
    }

    private func checkSafety(_ hit: UITreeReader.Hit, action: String, risky: Bool) async throws {
        detail("Target: “\(hit.label)” in \(hit.bundleID ?? "unknown app")")
        if SafetyRules.isBlocked(bundleID: hit.bundleID) {
            throw ActionError("That's a protected app (a password manager or the Keychain); Freefall won't touch it.")
        }
        guard risky, SafetyRules.isRisky(label: hit.label) else { return }
        // The model may already have asked for this a moment ago.
        if Date().timeIntervalSince(lastApproval) < 20 { return }
        guard await confirm(action) else {
            throw ActionError("The user declined: \(action). Don't retry it unless they ask.")
        }
    }

    private func confirm(_ summary: String) async -> Bool {
        let previousPhase = phase
        phase = .confirming
        overlay.showConfirmation("OK to \(summary)?  Say yes or no")
        detail("Asking to confirm: \(summary)")
        let approved = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            pendingConfirmation = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.resolveConfirmation(false, source: "no answer in 30 s")
            }
        }
        overlay.showConfirmation(nil)
        if approved { lastApproval = Date() }
        phase = previousPhase
        return approved
    }

    private func resolveConfirmation(_ approved: Bool, source: String) {
        guard let continuation = pendingConfirmation else { return }
        pendingConfirmation = nil
        detail("Confirmation \(approved ? "approved" : "declined") (\(source))")
        continuation.resume(returning: approved)
    }

    // MARK: - Helpers

    /// Replies are written on screen, never spoken.
    private func say(_ text: String) {
        detail("Shown: \(text)")
        reply.show(text)
    }

    private func detail(_ message: @autoclosure () -> String) {
        guard detailedLogging else { return }
        let text = message()
        detailLog.notice("\(text, privacy: .public)")
    }

    private static func json(_ value: JSONObject) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "\(value)" }
        return text
    }

    private static func openApp(named name: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", name]
        try process.run()
        while process.isRunning { try await Task.sleep(nanoseconds: 20_000_000) }
        guard process.terminationStatus == 0 else { throw ActionError("Couldn't find an app called \(name).") }
        try await Task.sleep(nanoseconds: 300_000_000) // let it come to the front
    }

    private static func overlayItem(_ raw: JSONObject, geometry g: ScreenGeometry) -> OverlayItem? {
        guard let kind = OverlayItem.Kind(rawValue: raw["kind"] as? String ?? "") else { return nil }
        func number(_ key: String) -> Double { (raw[key] as? NSNumber)?.doubleValue ?? 0 }
        let shotA = CGPoint(x: number("x"), y: number("y"))
        let shotB = CGPoint(x: number("x2"), y: number("y2"))
        let text = raw["text"] as? String ?? ""
        let colorName = raw["color"] as? String ?? "red"
        let size = number("size") > 0 ? number("size") : (kind == .text ? 24 : 3)
        let summary = "\(kind.rawValue) \(colorName) at (\(Int(shotA.x)),\(Int(shotA.y)))"
            + (kind == .text ? "" : "-(\(Int(shotB.x)),\(Int(shotB.y)))")
            + (text.isEmpty ? "" : " “\(text.prefix(40))”")
        return OverlayItem(kind: kind, a: g.toScreen(shotA), b: g.toScreen(shotB), text: text,
                           color: OverlayController.color(named: colorName),
                           size: CGFloat(size / Double(g.scale)), summary: summary)
    }

    private static func describe(_ name: String, _ input: JSONObject) -> String {
        if let text = input["text"] as? String { return "\(name) “\(text.prefix(40))”" }
        if let coordinate = input["coordinate"] as? [NSNumber] {
            return "\(name) at \(coordinate.map { "\($0.intValue)" }.joined(separator: ","))"
        }
        return name
    }

    /// What the status pill shows while an action runs.
    private static func activity(_ name: String, _ input: JSONObject) -> String {
        let text = String((input["text"] as? String ?? "").prefix(40))
        switch name {
        case "left_click", "right_click", "middle_click", "double_click", "triple_click": return "Clicking"
        case "left_click_drag": return "Dragging"
        case "mouse_move": return "Moving the pointer"
        case "type": return "Typing “\(text)”"
        case "key": return "Pressing \(keyLabel(text))"
        case "hold_key": return "Holding \(keyLabel(text))"
        case "scroll": return "Scrolling \(input["scroll_direction"] as? String ?? "down")"
        case "wait": return "Waiting \((input["duration"] as? NSNumber)?.stringValue ?? "1") s"
        case "screenshot", "zoom": return "Looking at the screen"
        case ToolCatalog.openApp: return "Opening \(input["name"] as? String ?? "an app")"
        case ToolCatalog.readUI: return "Reading the window"
        case ToolCatalog.pressElement: return "Pressing a button"
        case ToolCatalog.overlayDraw: return "Drawing"
        case ToolCatalog.overlayClear: return "Clearing the drawing"
        case ToolCatalog.requestConfirmation: return "Asking first"
        case ToolCatalog.taskDone: return "Done"
        default: return name
        }
    }

    /// "super+shift+t" → "⌘⇧T".
    private static func keyLabel(_ combo: String) -> String {
        let symbols = ["super": "⌘", "cmd": "⌘", "command": "⌘", "meta": "⌘", "ctrl": "⌃", "control": "⌃",
                       "alt": "⌥", "option": "⌥", "shift": "⇧", "return": "↩", "enter": "↩", "tab": "⇥",
                       "escape": "⎋", "esc": "⎋", "backspace": "⌫", "delete": "⌦", "space": "Space",
                       "up": "↑", "down": "↓", "left": "←", "right": "→"]
        return combo.split(separator: " ").map { chord in
            chord.split(separator: "+").map { part in
                symbols[part.lowercased()] ?? (part.count == 1 ? part.uppercased() : part.capitalized)
            }.joined()
        }.joined(separator: " ")
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE d MMMM yyyy, h:mm:ss a"
        return formatter
    }()
}
