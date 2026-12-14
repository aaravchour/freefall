import AppKit
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var agent: Agent!
    private var menuBar: MenuBarController!
    private var setup: SetupWindowController!

    /// Clicking the Dock icon (shown while setup is open) brings the setup
    /// window forward.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        setup.show()
        return false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        agent = Agent()
        menuBar = MenuBarController(agent: agent)
        setup = SetupWindowController(credentials: agent.credentials) { [weak self] in
            self?.agent.start()
        }
        menuBar.onShowSetup = { [weak self] in self?.setup.show() }
        agent.onNeedsSetup = { [weak self] in self?.setup.show() }

        let controlOption = UInt32(controlKey | optionKey)
        // ⌃⌥Space: start or stop listening.
        HotKeys.shared.register(keyCode: UInt32(kVK_Space), modifiers: controlOption) { [weak self] in
            Task { @MainActor in self?.agent.toggleListening() }
        }
        // ⌃⌥Esc: kill switch. Stops the current task immediately.
        HotKeys.shared.register(keyCode: UInt32(kVK_Escape), modifiers: controlOption) { [weak self] in
            Task { @MainActor in self?.agent.stopTask(reason: "Stopped.") }
        }

        // Permissions are asked for one at a time in the setup window, not all at once.
        if SetupModel.needsSetup(credentials: agent.credentials) {
            setup.show()
        } else {
            agent.start()
        }
    }
}
