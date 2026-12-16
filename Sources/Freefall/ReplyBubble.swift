import AppKit

/// Freefall's replies, written on screen instead of spoken: a floating card
/// under the status pill that fades in, stays long enough to read, then fades out.
@MainActor
final class ReplyBubble {
    private let panel: NSPanel
    private let background = NSVisualEffectView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var hideWork: DispatchWorkItem?

    private static let width: CGFloat = 520
    private static let padding: CGFloat = 16
    /// Gap below the status pill (which sits 8 pt below the menu bar and is 36 pt tall).
    private static let topOffset: CGFloat = 8 + 36 + 8

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 60),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.alphaValue = 0

        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true

        label.font = .systemFont(ofSize: 15, weight: .regular)
        label.textColor = .labelColor
        label.isSelectable = false
        label.maximumNumberOfLines = 12
        background.addSubview(label)
        panel.contentView = background
    }

    /// Shows `text`, replacing any reply already on screen. While the model is
    /// still writing, call it with `final: false` as the text grows; the card
    /// stays up until the final call starts its reading timer.
    func show(_ text: String, final: Bool = true) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != label.stringValue || final else { return }
        label.stringValue = text

        let textWidth = Self.width - Self.padding * 2
        let textHeight = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 10_000)).height ?? 20)
        let height = textHeight + Self.padding * 2
        let screen = NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        panel.setFrame(NSRect(x: screen.midX - Self.width / 2, y: screen.maxY - Self.topOffset - height,
                              width: Self.width, height: height), display: false)
        background.frame = NSRect(x: 0, y: 0, width: Self.width, height: height)
        label.frame = NSRect(x: Self.padding, y: Self.padding, width: textWidth, height: textHeight)

        hideWork?.cancel()
        hideWork = nil
        if !panel.isVisible || panel.alphaValue < 1 {
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                panel.animator().alphaValue = 1
            }
        }
        guard final else { return }

        // About 200 words a minute, at least 4 s and at most 20 s on screen.
        let words = text.split(whereSeparator: \.isWhitespace).count
        let seconds = min(20, max(4, Double(words) * 0.3 + 2))
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.panel.alphaValue == 0 else { return }
                self.panel.orderOut(nil)
            }
        })
    }
}
