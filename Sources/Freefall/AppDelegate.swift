import AppKit
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var agent: Agent!
    private var menuBar: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        agent = Agent()
        menuBar = MenuBarController(agent: agent)

        let controlOption = UInt32(controlKey | optionKey)
        // ⌃⌥Space: start or stop listening.
        HotKeys.shared.register(keyCode: UInt32(kVK_Space), modifiers: controlOption) { [weak self] in
            Task { @MainActor in self?.agent.toggleListening() }
        }
        // ⌃⌥Esc: kill switch. Stops the current task immediately.
        HotKeys.shared.register(keyCode: UInt32(kVK_Escape), modifiers: controlOption) { [weak self] in
            Task { @MainActor in self?.agent.stopTask(reason: "Stopped.") }
        }

        Permissions.requestAll()
        if agent.credentials.source == .none {
            menuBar.promptForSignIn()
        }
        agent.start()
    }
}
