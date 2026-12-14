import AppKit
import ApplicationServices
import FreefallCore

/// Reads the frontmost window's accessibility tree into a compact list the model
/// can use to click precisely, and hit-tests points for the safety gate.
@MainActor
final class UITreeReader {
    private(set) var elements: [Int: AXUIElement] = [:]

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXMenuBarItem", "AXLink", "AXComboBox",
        "AXSlider", "AXIncrementor", "AXDisclosureTriangle", "AXTab", "AXCell", "AXSegmentedControl",
        "AXColorWell", "AXSwitch", "AXToggle",
    ]

    func read(geometry: ScreenGeometry) -> String {
        elements = [:]
        guard let app = NSWorkspace.shared.frontmostApplication else { return "No app is in front." }
        if SafetyRules.isBlocked(bundleID: app.bundleIdentifier) {
            return "The frontmost app (\(app.localizedName ?? "unknown")) is protected; Freefall doesn't read it."
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        let window: AXUIElement? = Self.attribute(root, kAXFocusedWindowAttribute)
            ?? (Self.attribute(root, kAXWindowsAttribute) as [AXUIElement]?)?.first
        guard let window else { return "\(app.localizedName ?? "The app") has no window open." }

        var lines = ["App: \(app.localizedName ?? "?")  Window: \(Self.label(window))"]
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        var nextID = 1
        let screenBounds = CGRect(origin: geometry.origin, size: geometry.pointSize)
        while !queue.isEmpty, visited < 600, nextID <= 200 {
            let (element, depth) = queue.removeFirst()
            visited += 1
            let role: String = Self.attribute(element, kAXRoleAttribute) ?? ""
            if Self.interactiveRoles.contains(role) || (role == "AXStaticText" && depth <= 12),
               let frame = Self.frame(element), frame.width > 1, frame.height > 1, screenBounds.intersects(frame) {
                let label = Self.label(element)
                if role != "AXStaticText" || !label.isEmpty {
                    let r = geometry.toShot(frame)
                    let enabled: Bool = Self.attribute(element, kAXEnabledAttribute) ?? true
                    let text = label.isEmpty ? "" : " \"\(label.prefix(80))\""
                    lines.append("[\(nextID)] \(role.dropFirst(2))\(text) at (\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width))x\(Int(r.height)))\(enabled ? "" : " disabled")")
                    elements[nextID] = element
                    nextID += 1
                }
            }
            if depth < 30, let children: [AXUIElement] = Self.attribute(element, kAXChildrenAttribute) {
                queue.append(contentsOf: children.map { ($0, depth + 1) })
            }
        }
        if nextID == 1 { lines.append("(No interactive elements exposed. Use the screenshot instead.)") }
        return lines.joined(separator: "\n")
    }

    func element(_ id: Int) -> AXUIElement? { elements[id] }

    static func press(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    struct Hit {
        let label: String
        let bundleID: String?
    }

    /// What's under a screen point (global points, top-left origin).
    static func hitTest(_ point: CGPoint) -> Hit? {
        let system = AXUIElementCreateSystemWide()
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success,
              let element = found else { return nil }
        return Hit(label: labelWithAncestors(element), bundleID: bundleID(of: element))
    }

    static func describe(_ element: AXUIElement) -> Hit {
        Hit(label: labelWithAncestors(element), bundleID: bundleID(of: element))
    }

    private static func bundleID(of element: AXUIElement) -> String? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    /// The element's label, or its parent's (clicks often land on a button's inner text).
    private static func labelWithAncestors(_ element: AXUIElement) -> String {
        var current: AXUIElement? = element
        for _ in 0..<3 {
            guard let el = current else { break }
            let text = label(el)
            if !text.isEmpty { return text }
            current = attribute(el, kAXParentAttribute)
        }
        return ""
    }

    static func label(_ element: AXUIElement) -> String {
        for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute] {
            if let value: String = attribute(element, name) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed.replacingOccurrences(of: "\n", with: " ") }
            }
        }
        return ""
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let positionValue: AXValue = attribute(element, kAXPositionAttribute),
              let sizeValue: AXValue = attribute(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &origin), AXValueGetValue(sizeValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXValue.self {
            return CFGetTypeID(value) == AXValueGetTypeID() ? (value as! T) : nil
        }
        if T.self == AXUIElement.self {
            return CFGetTypeID(value) == AXUIElementGetTypeID() ? (value as! T) : nil
        }
        return value as? T
    }
}
