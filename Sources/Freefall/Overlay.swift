import AppKit
import FreefallCore

struct OverlayItem {
    enum Kind: String { case text, box, arrow, highlight }
    var kind: Kind
    var a: CGPoint      // global screen points
    var b: CGPoint
    var text: String
    var color: NSColor
    var size: CGFloat
    var summary: String // how the item is described back to the model
}

/// A transparent, click-through layer over the whole main display. Freefall's
/// own windows are excluded from screenshots, so this never confuses the model.
@MainActor
final class OverlayController {
    private let panel: NSPanel
    private let view = OverlayView()

    init() {
        let frame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = view
        panel.orderFrontRegardless()
    }

    var items: [OverlayItem] { view.items }

    func draw(_ newItems: [OverlayItem]) {
        view.items.append(contentsOf: newItems)
        view.needsDisplay = true
    }

    func clear() {
        view.items = []
        view.needsDisplay = true
    }

    func flash(at point: CGPoint) {
        view.flashes.append((point, Date()))
        view.needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak view] in
            view?.flashes.removeAll { Date().timeIntervalSince($0.1) > 0.6 }
            view?.needsDisplay = true
        }
    }

    func showConfirmation(_ text: String?) {
        view.confirmation = text
        view.needsDisplay = true
    }

    /// Overlay contents in screenshot coordinates, for the model.
    func describe() -> String {
        guard !view.items.isEmpty else { return "nothing" }
        return view.items.map(\.summary).joined(separator: "; ")
    }

    static func color(named name: String) -> NSColor {
        switch name {
        case "red": .systemRed
        case "orange": .systemOrange
        case "yellow": .systemYellow
        case "green": .systemGreen
        case "blue": .systemBlue
        case "purple": .systemPurple
        case "white": .white
        case "black": .black
        default: .systemRed
        }
    }
}

final class OverlayView: NSView {
    var items: [OverlayItem] = []
    var flashes: [(CGPoint, Date)] = []
    var confirmation: String?

    override var isFlipped: Bool { true } // top-left origin, like CG screen points

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()
        for item in items { draw(item) }
        for (point, _) in flashes {
            let ring = NSBezierPath(ovalIn: NSRect(x: point.x - 14, y: point.y - 14, width: 28, height: 28))
            ring.lineWidth = 3
            NSColor.systemBlue.withAlphaComponent(0.85).setStroke()
            ring.stroke()
        }
        if let confirmation { drawBanner(confirmation) }
    }

    private func local(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - (window?.frame.minX ?? 0), y: p.y)
    }

    private func draw(_ item: OverlayItem) {
        let a = local(item.a), b = local(item.b)
        item.color.setStroke()
        switch item.kind {
        case .text:
            let font = NSFont.systemFont(ofSize: max(10, item.size), weight: .semibold)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
            shadow.shadowBlurRadius = 3
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: item.color, .shadow: shadow]
            (item.text as NSString).draw(at: a, withAttributes: attributes)
        case .box, .highlight:
            let rect = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            if item.kind == .highlight {
                item.color.withAlphaComponent(0.25).setFill()
                path.fill()
            }
            path.lineWidth = max(2, item.size)
            path.stroke()
            if !item.text.isEmpty {
                let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
                (item.text as NSString).draw(at: CGPoint(x: rect.minX + 6, y: rect.minY + 4),
                                             withAttributes: [.font: font, .foregroundColor: item.color])
            }
        case .arrow:
            let width = max(2, item.size)
            let path = NSBezierPath()
            path.move(to: a)
            path.line(to: b)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head: CGFloat = 10 + width * 2
            for offset in [CGFloat.pi * 0.85, -CGFloat.pi * 0.85] {
                path.move(to: b)
                path.line(to: CGPoint(x: b.x + head * cos(angle + offset), y: b.y + head * sin(angle + offset)))
            }
            path.lineWidth = width
            path.lineCapStyle = .round
            path.stroke()
        }
    }

    private func drawBanner(_ text: String) {
        let font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attributes)
        let rect = NSRect(x: (bounds.width - size.width) / 2 - 24, y: 90, width: size.width + 48, height: size.height + 28)
        NSColor.systemOrange.withAlphaComponent(0.95).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
        (text as NSString).draw(at: CGPoint(x: rect.minX + 24, y: rect.minY + 14), withAttributes: attributes)
    }
}
