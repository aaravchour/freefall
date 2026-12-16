import AppKit
import FreefallCore

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let agent: Agent
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    var onShowSetup: (() -> Void)?

    init(agent: Agent) {
        self.agent = agent
        super.init()
        item.button?.image = NSImage(systemSymbolName: "waveform.circle", accessibilityDescription: "Freefall")
        menu.delegate = self
        menu.autoenablesItems = false // items set isEnabled themselves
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

        let modelItem = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
        let modelMenu = NSMenu()
        for model in AgentSettings.models {
            let entry = NSMenuItem(title: model.title, action: #selector(setModel(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = model.id
            entry.state = agent.settings.model == model.id ? .on : .off
            modelMenu.addItem(entry)
        }
        modelItem.submenu = modelMenu
        menu.addItem(modelItem)

        let fast = add("Fast Mode (higher price)", #selector(toggleFastMode))
        fast.state = agent.settings.fastMode && agent.settings.fastModeAvailable ? .on : .off
        fast.isEnabled = agent.settings.fastModeAvailable
        if !agent.settings.fastModeAvailable { fast.toolTip = "Fast mode is only available with Opus 5.5." }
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
        add(Permissions.allGranted ? "Setup Guide…" : "Finish Setup…", #selector(showSetup))
        let timing = NSMenuItem(title: agent.lastTiming, action: nil, keyEquivalent: "")
        timing.isEnabled = false
        menu.addItem(timing)
        let detailed = add("Detailed Logging", #selector(toggleDetailedLogging))
        detailed.state = agent.detailedLogging ? .on : .off
        detailed.toolTip = "Writes what you say, what Freefall says and each action to the system log (category: detail)."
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
    @objc private func showSetup() { onShowSetup?() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func toggleDetailedLogging() { agent.detailedLogging.toggle() }

    @objc private func setModel(_ sender: NSMenuItem) {
        guard let model = sender.representedObject as? String, model != agent.settings.model else { return }
        agent.settings.model = model
        // Thinking from one model can't be read by another, so start fresh.
        agent.newConversation()
    }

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
