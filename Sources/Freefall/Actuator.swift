import AppKit
import CoreGraphics
import FreefallCore

/// Synthesizes mouse and keyboard input with CGEvent. Requires Accessibility permission.
@MainActor
final class Actuator {
    private let source = CGEventSource(stateID: .hidSystemState)

    enum Button { case left, right, middle }

    static func flags(_ modifiers: KeyModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    var cursorLocation: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    func move(to point: CGPoint) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    }

    func click(at point: CGPoint?, button: Button = .left, count: Int = 1, modifiers: KeyModifiers = []) async {
        let position = point ?? cursorLocation
        if point != nil {
            move(to: position)
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        let (down, up, cgButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        let flags = Self.flags(modifiers)
        for clickState in 1...max(1, count) {
            for type in [down, up] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: cgButton)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
                event?.flags = flags
                post(event)
            }
        }
    }

    func mouseDown() {
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: cursorLocation, mouseButton: .left))
    }

    func mouseUp() {
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: cursorLocation, mouseButton: .left))
    }

    func drag(from start: CGPoint, to end: CGPoint, modifiers: KeyModifiers = []) async {
        let flags = Self.flags(modifiers)
        move(to: start)
        let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)
        down?.flags = flags
        post(down)
        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)
            drag?.flags = flags
            post(drag)
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)
        up?.flags = flags
        post(up)
    }

    func scroll(at point: CGPoint?, direction: String, amount: Int, modifiers: KeyModifiers = []) throws {
        if let point { move(to: point) }
        let lines = Int32(max(1, amount) * 3)
        let (vertical, horizontal): (Int32, Int32) = switch direction {
        case "up": (lines, 0)
        case "down": (-lines, 0)
        case "left": (0, lines)
        case "right": (0, -lines)
        default: throw ActionError("Unknown scroll direction \"\(direction)\".")
        }
        let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                            wheel1: vertical, wheel2: horizontal, wheel3: 0)
        event?.flags = Self.flags(modifiers)
        post(event)
    }

    func type(_ text: String) async {
        var chunk = ""
        func flush() {
            guard !chunk.isEmpty else { return }
            let units = Array(chunk.utf16)
            for keyDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(event)
            }
            chunk = ""
        }
        for character in text {
            switch character {
            case "\n", "\r":
                flush(); press(KeyCombo(keyCode: 36))
            case "\t":
                flush(); press(KeyCombo(keyCode: 48))
            default:
                chunk.append(character)
                if chunk.utf16.count >= 8 { flush() }
            }
            if chunk.isEmpty { try? await Task.sleep(nanoseconds: 3_000_000) }
        }
        flush()
    }

    func press(_ combo: KeyCombo, times: Int = 1) {
        for _ in 0..<max(1, times) {
            for keyDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: keyDown)
                event?.flags = Self.flags(combo.modifiers)
                post(event)
            }
        }
    }

    func hold(_ combo: KeyCombo, seconds: Double) async {
        let down = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: true)
        down?.flags = Self.flags(combo.modifiers)
        post(down)
        try? await Task.sleep(nanoseconds: UInt64(max(0, min(seconds, 300)) * 1_000_000_000))
        let up = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: false)
        post(up)
    }

    private func post(_ event: CGEvent?) {
        event?.post(tap: .cghidEventTap)
    }
}
