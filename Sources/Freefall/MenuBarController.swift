import AppKit
import FreefallCore

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let agent: Agent
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()

    init(agent: Agent) {
        self.agent = agent
        super.init()
        item.button?.image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: "Freefall")
        menu.delegate = self
        item.menu = menu
        agent.onChange = { [weak self] in self?.refreshIcon() }
        refreshIcon()
    }

    private func refreshIcon() {
        let symbol = switch agent.phase {
        case .off: "waveform.circle"
        case .listening: "waveform.circle.fill"
        case .confirming: "exclamationmark.circle.fill"
        default: "bolt.circle.fill"
        }
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Freefall")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: "Freefall — \(agent.phase.rawValue)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        add(agent.isListening ? "Stop Listening  (⌃⌥Space)" : "Start Listening  (⌃⌥Space)", #selector(toggleListening))
        let stop = add("Stop Current Task  (⌃⌥Esc)", #selector(stopTask))
        stop.isEnabled = agent.isBusy
        add("New Conversation", #selector(newConversation))
        menu.addItem(.separator())

        let fast = add("Fast Mode (higher price)", #selector(toggleFastMode))
        fast.state = agent.settings.fastMode ? .on : .off
        let effortItem = NSMenuItem(title: "Effort", action: nil, keyEquivalent: "")
        let effortMenu = NSMenu()
        for effort in AgentSettings.efforts {
            let entry = NSMenuItem(title: effort.capitalized, action: #selector(setEffort(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = effort
            entry.state = agent.settings.effort == effort ? .on : .off
            effortMenu.addItem(entry)
        }
        effortItem.submenu = effortMenu
        menu.addItem(effortItem)
        menu.addItem(.separator())

        let account = NSMenuItem(title: accountStatus, action: nil, keyEquivalent: "")
        account.isEnabled = false
        menu.addItem(account)
        add("Sign In with Browser…", #selector(signInWithBrowser))
        add("Set API Key…", #selector(setAPIKey))
        if APIKeyStore.keychainKey() != nil {
            add("Remove Saved API Key", #selector(removeAPIKey))
        }
        menu.addItem(.separator())

        let permissions = NSMenuItem(title: Permissions.summary, action: nil, keyEquivalent: "")
        permissions.isEnabled = false
        menu.addItem(permissions)
        if !Permissions.allGranted {
            add("Open Privacy Settings…", #selector(openPrivacy))
        }
        let timing = NSMenuItem(title: agent.lastTiming, action: nil, keyEquivalent: "")
        timing.isEnabled = false
        menu.addItem(timing)
        menu.addItem(.separator())
        add("Quit Freefall", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        menu.addItem(entry)
        return entry
    }

    @objc private func toggleListening() { agent.toggleListening() }
    @objc private func stopTask() { agent.stopTask(reason: "Stopped.") }
    @objc private func newConversation() { agent.newConversation() }
    @objc private func toggleFastMode() { agent.settings.fastMode.toggle() }
    @objc private func openPrivacy() { Permissions.openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func setEffort(_ sender: NSMenuItem) {
        if let effort = sender.representedObject as? String { agent.settings.effort = effort }
    }

    @objc private func setAPIKey() { promptForAPIKey() }
    @objc private func signInWithBrowser() { CredentialProvider.startBrowserSignIn() }

    @objc private func removeAPIKey() {
        APIKeyStore.delete()
        agent.credentials.invalidate()
    }

    private var accountStatus: String {
        switch agent.credentials.source {
        case .environmentKey: "Using ANTHROPIC_API_KEY from the environment"
        case .keychainKey: "Using your saved API key"
        case .antSignIn: "Using your Anthropic Console sign-in"
        case .none: "Not signed in"
        }
    }

    /// First launch with no credential: offer browser sign-in or a pasted key.
    func promptForSignIn() {
        let alert = NSAlert()
        alert.messageText = "Connect Freefall to Claude"
        alert.informativeText = """
        Sign in with your browser using Anthropic's ant CLI, or paste an API key. \
        Either way, usage is billed to your Claude Console account (platform.claude.com). \
        A Claude.ai or Claude Code subscription can't be used.
        """
        alert.addButton(withTitle: "Sign In with Browser")
        alert.addButton(withTitle: "Paste API Key")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: CredentialProvider.startBrowserSignIn()
        case .alertSecondButtonReturn: promptForAPIKey()
        default: break
        }
    }

    func promptForAPIKey() {
        let alert = NSAlert()
        alert.messageText = "Anthropic API key"
        alert.informativeText = "Freefall calls the Claude API with your own key. It's stored in your macOS Keychain and only sent to api.anthropic.com. Create one at platform.claude.com."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "sk-ant-…"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { APIKeyStore.save(key) }
        }
    }
}
