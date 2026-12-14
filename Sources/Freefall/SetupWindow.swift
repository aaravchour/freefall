import AppKit
import ApplicationServices
import AVFoundation
import Speech
import SwiftUI

// MARK: - Model

/// Drives the first-run setup: one page per permission, then the Claude
/// connection. Status is polled every second, so a switch flipped in System
/// Settings shows up here on its own.
@MainActor
final class SetupModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case welcome, accessibility, screen, microphone, speech, claude, done
    }

    @Published var step: Step = .welcome
    @Published private(set) var accessibility = false
    @Published private(set) var screen = false
    @Published private(set) var microphone = false
    @Published private(set) var speech = false
    @Published private(set) var credential: CredentialProvider.Source = .none
    @Published private(set) var antInstalled = false
    @Published var apiKeyDraft = ""
    @Published var keySaved = false
    @Published private(set) var accessibilityRequested = false
    /// Screen Recording often only takes effect after a relaunch.
    @Published private(set) var screenRequested = UserDefaults.standard.bool(forKey: "setupScreenRequested")

    let credentials: CredentialProvider
    var onFinish: (() -> Void)?
    private var timer: Timer?

    static let completedKey = "setupCompleted"

    init(credentials: CredentialProvider) {
        self.credentials = credentials
        refresh()
        // Pick up where a relaunch left off.
        if UserDefaults.standard.bool(forKey: "setupStarted") {
            step = Step.allCases.first { $0 != .welcome && !isComplete($0) } ?? .done
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    static func needsSetup(credentials: CredentialProvider) -> Bool {
        !UserDefaults.standard.bool(forKey: completedKey) || !Permissions.allGranted || credentials.source == .none
    }

    private var probing = false

    func refresh() {
        accessibility = accessibility || Permissions.accessibility
        screen = screen || Permissions.screenRecording
        // Double-check the two that a running app can report out of date.
        if (!accessibility || !screen) && !probing {
            probing = true
            Task { [weak self] in
                let fresh = await Permissions.freshStatus()
                guard let self else { return }
                self.probing = false
                if fresh.accessibility { self.accessibility = true }
                if fresh.screen { self.screen = true }
            }
        }
        microphone = Permissions.microphone
        speech = Permissions.speech
        credential = credentials.source
        antInstalled = CredentialProvider.antPath() != nil
    }

    func isComplete(_ step: Step) -> Bool {
        switch step {
        case .welcome, .done: true
        case .accessibility: accessibility
        case .screen: screen
        case .microphone: microphone
        case .speech: speech
        case .claude: credential != .none
        }
    }

    var missing: [String] {
        var items: [String] = []
        if !accessibility { items.append("Accessibility") }
        if !screen { items.append("Screen Recording") }
        if !microphone { items.append("Microphone") }
        if !speech { items.append("Speech Recognition") }
        if credential == .none { items.append("Claude connection") }
        return items
    }

    // MARK: Navigation

    func next() {
        UserDefaults.standard.set(true, forKey: "setupStarted")
        guard let next = Step(rawValue: step.rawValue + 1) else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { step = next }
    }

    func back() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { step = previous }
    }

    func finish() {
        UserDefaults.standard.set(true, forKey: Self.completedKey)
        stop()
        onFinish?()
    }

    // MARK: Permission requests

    /// The first click shows macOS's own prompt (which has its own "Open System
    /// Settings" button). Later clicks open System Settings directly. Never both
    /// at once.
    func requestAccessibility() {
        accessibilityRequested = true
        if Self.takeFirstPrompt("accessibility") {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        } else {
            Self.openPrivacyPane("Privacy_Accessibility")
        }
        objectWillChange.send()
    }

    func requestScreen() {
        screenRequested = true
        UserDefaults.standard.set(true, forKey: "setupScreenRequested")
        if Self.takeFirstPrompt("screen") {
            _ = CGRequestScreenCaptureAccess()
        } else {
            Self.openPrivacyPane("Privacy_ScreenCapture")
        }
        objectWillChange.send()
    }

    func hasPrompted(_ name: String) -> Bool {
        UserDefaults.standard.bool(forKey: "setupPrompted.\(name)")
    }

    /// True the first time it's called for `name`; false after that.
    private static func takeFirstPrompt(_ name: String) -> Bool {
        let key = "setupPrompted.\(name)"
        guard !UserDefaults.standard.bool(forKey: key) else { return false }
        UserDefaults.standard.set(true, forKey: key)
        return true
    }

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        } else {
            Self.openPrivacyPane("Privacy_Microphone")
        }
    }

    func requestSpeech() {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { _ in }
        } else {
            Self.openPrivacyPane("Privacy_SpeechRecognition")
        }
    }

    /// Removes Freefall's own entry for a privacy service, then asks again.
    /// Needed when System Settings shows Freefall switched on but the switch
    /// belongs to an earlier build with a different signature.
    func resetPermission(_ service: String) {
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.freefall.app"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", service, bundleID]
        UserDefaults.standard.removeObject(forKey: service == "Accessibility" ? "setupPrompted.accessibility" : "setupPrompted.screen")
        task.terminationHandler = { _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch service {
                case "Accessibility": self.requestAccessibility()
                case "ScreenCapture": self.requestScreen()
                default: break
                }
                self.refresh()
            }
        }
        try? task.run()
    }

    func saveAPIKey() {
        let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if APIKeyStore.save(key) {
            apiKeyDraft = ""
            keySaved = true
            credentials.invalidate()
            refresh()
        }
    }

    func copyInstallCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.installCommand, forType: .string)
    }

    static let installCommand = "brew install anthropics/tap/ant"

    static func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Quit and reopen, so macOS applies a newly granted Screen Recording permission.
    func relaunch() {
        UserDefaults.standard.set(true, forKey: "setupStarted")
        let path = Bundle.main.bundlePath
        if path.hasSuffix(".app") {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path]
            try? task.run()
        }
        NSApp.terminate(nil)
    }
}

// MARK: - Window

@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var model: SetupModel?
    private let credentials: CredentialProvider
    private let onFinish: () -> Void

    init(credentials: CredentialProvider, onFinish: @escaping () -> Void) {
        self.credentials = credentials
        self.onFinish = onFinish
    }

    /// Freefall normally lives only in the menu bar. While a window is open it
    /// also appears in the Dock and the app switcher, like a regular app.
    private func setInDock(_ visible: Bool) {
        NSApp.setActivationPolicy(visible ? .regular : .accessory)
    }

    func show() {
        setInDock(true)
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = SetupModel(credentials: credentials)
        model.onFinish = { [weak self] in self?.close() }
        self.model = model

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.title = "Freefall Setup"
        window.contentView = NSHostingView(rootView: SetupView(model: model))
        window.delegate = self
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func close() {
        let window = self.window
        self.window = nil
        window?.close()
        model = nil
        setInDock(false)
        onFinish()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing with the red button counts as "finish later": start anyway.
        guard window != nil else { return }
        window = nil
        model?.stop()
        model = nil
        setInDock(false)
        onFinish()
    }
}

// MARK: - Views

private struct StepInfo {
    let symbol: String
    let color: Color
    let title: String
    let body: String
}

private extension SetupModel.Step {
    var info: StepInfo {
        switch self {
        case .welcome:
            StepInfo(symbol: "waveform", color: .indigo, title: "Welcome to Freefall",
                     body: "Talk to your Mac and watch it work. Setup takes about a minute: four permissions, then connecting to Claude.")
        case .accessibility:
            StepInfo(symbol: "cursorarrow.click.2", color: .blue, title: "Let Freefall use your Mac",
                     body: "Accessibility lets Freefall click, type and press buttons in other apps. It only acts while it's working on something you asked for.")
        case .screen:
            StepInfo(symbol: "rectangle.dashed.badge.record", color: .purple, title: "Let Freefall see your screen",
                     body: "Screen Recording lets Freefall take screenshots so Claude can see what you see. They're sent only while it's working on a request, and never saved.")
        case .microphone:
            StepInfo(symbol: "mic.fill", color: .orange, title: "Let Freefall hear you",
                     body: "Freefall listens for your voice so you can talk to it. Audio never leaves your Mac.")
        case .speech:
            StepInfo(symbol: "text.bubble.fill", color: .pink, title: "Turn your words into text",
                     body: "Speech Recognition turns what you say into text, on your Mac.")
        case .claude:
            StepInfo(symbol: "sparkles", color: .teal, title: "Connect to Claude",
                     body: "Freefall runs on Claude. Sign in with your browser, or paste an API key.")
        case .done:
            StepInfo(symbol: "checkmark", color: .green, title: "You're all set",
                     body: "Freefall lives in your menu bar. Just start talking.")
        }
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(spacing: 0) {
            ProgressDots(current: model.step, isComplete: model.isComplete)
                .padding(.top, 22)

            ZStack {
                page
                    .id(model.step)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            footer
        }
        .frame(width: 640, height: 560)
        .background(background)
    }

    private var background: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [model.step.info.color.opacity(0.16), .clear],
                           center: .top, startRadius: 10, endRadius: 420)
                .animation(.easeInOut(duration: 0.5), value: model.step)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private var page: some View {
        let info = model.step.info
        // The Claude page holds two cards, so it gets a smaller icon to fit.
        let compact = model.step == .claude
        VStack(spacing: compact ? 12 : 18) {
            IconTile(symbol: info.symbol, color: info.color, size: compact ? 64 : 88)
            Text(info.title)
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text(info.body)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
            pageContent
                .padding(.top, 6)
        }
        .padding(.horizontal, 40)
    }

    @ViewBuilder private var pageContent: some View {
        switch model.step {
        case .welcome:
            WelcomeList()
        case .accessibility:
            VStack(spacing: 12) {
                PermissionControls(granted: model.accessibility,
                                   buttonTitle: model.hasPrompted("accessibility") ? "Open System Settings" : "Allow Accessibility",
                                   hint: "Turn on Freefall in Privacy & Security → Accessibility.", action: model.requestAccessibility)
                if (model.accessibilityRequested || model.hasPrompted("accessibility")) && !model.accessibility {
                    StaleEntryHint { model.resetPermission("Accessibility") }
                }
            }
        case .screen:
            VStack(spacing: 12) {
                PermissionControls(granted: model.screen,
                                   buttonTitle: model.hasPrompted("screen") ? "Open System Settings" : "Allow Screen Recording",
                                   hint: "Turn on Freefall in Privacy & Security → Screen Recording.", action: model.requestScreen)
                if model.screenRequested && !model.screen {
                    Button("Already turned it on? Restart Freefall", action: model.relaunch)
                        .buttonStyle(.link)
                        .font(.callout)
                    StaleEntryHint { model.resetPermission("ScreenCapture") }
                }
            }
        case .microphone:
            PermissionControls(granted: model.microphone, buttonTitle: "Allow Microphone",
                               hint: nil, action: model.requestMicrophone)
        case .speech:
            PermissionControls(granted: model.speech, buttonTitle: "Allow Speech Recognition",
                               hint: nil, action: model.requestSpeech)
        case .claude:
            ClaudeConnection(model: model)
        case .done:
            DoneSummary(model: model)
        }
    }

    private var footer: some View {
        HStack {
            if model.step != .welcome {
                Button("Back", action: model.back)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.leftArrow, modifiers: [.command])
            }
            Spacer()
            primaryButton
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .background(.bar)
        .overlay(Divider(), alignment: .top)
    }

    @ViewBuilder private var primaryButton: some View {
        switch model.step {
        case .welcome:
            Button("Get Started", action: model.next)
                .buttonStyle(PillButtonStyle(color: model.step.info.color))
                .keyboardShortcut(.defaultAction)
        case .done:
            Button("Start Freefall", action: model.finish)
                .buttonStyle(PillButtonStyle(color: .green))
                .keyboardShortcut(.defaultAction)
        default:
            if model.isComplete(model.step) {
                Button("Continue", action: model.next)
                    .buttonStyle(PillButtonStyle(color: model.step.info.color))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Skip for Now", action: model.next)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 88

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [color.opacity(0.75), color], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.43, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .shadow(color: color.opacity(0.35), radius: 16, y: 8)
    }
}

private struct ProgressDots: View {
    let current: SetupModel.Step
    let isComplete: (SetupModel.Step) -> Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SetupModel.Step.allCases, id: \.self) { step in
                Capsule()
                    .fill(color(for: step))
                    .frame(width: step == current ? 26 : 8, height: 8)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: current)
    }

    private func color(for step: SetupModel.Step) -> Color {
        if step == current { return current.info.color }
        if step.rawValue < current.rawValue { return isComplete(step) ? .green.opacity(0.7) : .orange.opacity(0.7) }
        return .secondary.opacity(0.25)
    }
}

private struct StatusBadge: View {
    let granted: Bool

    var body: some View {
        Label(granted ? "Allowed" : "Not allowed yet",
              systemImage: granted ? "checkmark.circle.fill" : "circle.dashed")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(granted ? .green : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(granted ? Color.green.opacity(0.12) : Color.secondary.opacity(0.1)))
            .animation(.easeInOut, value: granted)
    }
}

private struct PermissionControls: View {
    let granted: Bool
    let buttonTitle: String
    let hint: String?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            StatusBadge(granted: granted)
            if !granted {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                if let hint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Shown when a permission still isn't detected after asking: the switch in
/// System Settings may belong to an older build of Freefall.
private struct StaleEntryHint: View {
    let reset: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Text("Freefall is switched on in System Settings but this still says “Not allowed”? That switch belongs to an older build.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Button("Reset Freefall's entry and ask again", action: reset)
                .buttonStyle(.link)
                .font(.caption)
        }
        .padding(.top, 4)
    }
}

private struct WelcomeList: View {
    private let rows: [(String, String, Color)] = [
        ("cursorarrow.click.2", "Accessibility", .blue),
        ("rectangle.dashed.badge.record", "Screen Recording", .purple),
        ("mic.fill", "Microphone", .orange),
        ("text.bubble.fill", "Speech Recognition", .pink),
        ("sparkles", "Connect to Claude", .teal),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(rows, id: \.1) { symbol, title, color in
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(color)
                        .frame(width: 22)
                    Text(title).font(.system(size: 14))
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

private struct ClaudeConnection: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(spacing: 14) {
            if model.credential != .none {
                Label(connectedText, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.green.opacity(0.12)))
            }
            HStack(alignment: .top, spacing: 14) {
                OptionCard(symbol: "globe", title: "Sign in with browser", subtitle: "No key to manage") {
                    if model.antInstalled {
                        Button("Sign In…") { CredentialProvider.startBrowserSignIn() }
                            .buttonStyle(.borderedProminent)
                        Text("Approve in the browser, then come back.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Needs Anthropic's ant CLI:")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text(SetupModel.installCommand)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                            Button { model.copyInstallCommand() } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless)
                                .help("Copy")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
                        Text("Run it in Terminal; this page updates by itself.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                OptionCard(symbol: "key.fill", title: "Paste an API key", subtitle: "From platform.claude.com") {
                    SecureField("sk-ant-…", text: $model.apiKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(model.saveAPIKey)
                    Button(model.keySaved ? "Saved" : "Save Key", action: model.saveAPIKey)
                        .disabled(model.apiKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text("Stored in your Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Usage is billed to your Claude Console account. Claude.ai and Claude Code subscriptions can't be used.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }

    private var connectedText: String {
        switch model.credential {
        case .environmentKey: "Connected with ANTHROPIC_API_KEY"
        case .keychainKey: "Connected with your API key"
        case .antSignIn: "Connected with your browser sign-in"
        case .none: ""
        }
    }
}

private struct OptionCard<Content: View>: View {
    let symbol: String
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(14)
        .frame(width: 250, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.quaternary))
    }
}

private struct DoneSummary: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                shortcut("⌃⌥Space", "Start or pause listening")
                shortcut("⌃⌥Esc", "Stop whatever it's doing")
                shortcut("“Stop”", "Also stops it, mid-sentence")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.5)))

            if !model.missing.isEmpty {
                Label("Still needed: \(model.missing.joined(separator: ", ")). Use Back to finish, or open Setup Guide from the menu bar later.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            if model.screenRequested && !model.screen {
                Button("Restart Freefall to apply Screen Recording", action: model.relaunch)
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    private func shortcut(_ keys: String, _ meaning: String) -> some View {
        HStack(spacing: 14) {
            Text(keys)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                .frame(width: 90, alignment: .leading)
            Text(meaning).font(.system(size: 13))
        }
    }
}

private struct PillButtonStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 9)
            .background(Capsule().fill(color.opacity(configuration.isPressed ? 0.75 : 1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
