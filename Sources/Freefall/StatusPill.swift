import AppKit

/// The floating status indicator at the top of the screen: what Freefall is
/// doing, and what it last heard.
@MainActor
final class StatusPill {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var phase = "Off"
    private var detail = ""

    init() {
        let width: CGFloat = 520, height: CGFloat = 36
        let screen = NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let frame = NSRect(x: screen.midX - width / 2, y: screen.maxY - height - 8, width: width, height: height)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = height / 2
        background.layer?.masksToBounds = true

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .center
        label.frame = NSRect(x: 16, y: 9, width: width - 32, height: 18)
        background.addSubview(label)
        panel.contentView = background
        panel.orderFrontRegardless()
        refresh()
    }

    func setPhase(_ phase: String) {
        self.phase = phase
        refresh()
    }

    func setDetail(_ detail: String) {
        self.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        refresh()
    }

    private func refresh() {
        let dot = switch phase {
        case "Off": "○"
        case "Listening": "●"
        case "Waiting for your OK": "◆"
        default: "◉"
        }
        label.stringValue = detail.isEmpty ? "\(dot) \(phase)" : "\(dot) \(phase) — \(detail)"
    }
}
