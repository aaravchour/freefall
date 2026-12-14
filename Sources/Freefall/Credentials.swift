import AppKit
import FreefallCore

/// Finds a credential for the Claude API, in this order:
/// 1. `ANTHROPIC_API_KEY` in the environment
/// 2. an API key saved in the Keychain
/// 3. a browser sign-in made with Anthropic's `ant` CLI (`ant auth login`),
///    read with `ant auth print-credentials --access-token`
///
/// The `ant` sign-in is a Claude Console account, billed like an API key.
/// Freefall never reads ant's credential file itself; it always asks `ant`,
/// which also refreshes the token when it's about to expire.
@MainActor
final class CredentialProvider {
    private var cachedToken: (value: String, fetchedAt: Date)?
    /// ant's access tokens are short-lived; re-ask well before they could lapse.
    private let tokenLifetime: TimeInterval = 5 * 60
    static let signInLabel = "Anthropic Console sign-in"

    enum Source: Equatable {
        case environmentKey, keychainKey, antSignIn, none
    }

    /// The credential to use for the next request, or nil if there's none.
    func current() async -> Credential? {
        if let key = APIKeyStore.environmentKey() { return .apiKey(key) }
        if let key = APIKeyStore.keychainKey() { return .apiKey(key) }
        if let cachedToken, Date().timeIntervalSince(cachedToken.fetchedAt) < tokenLifetime {
            return .bearer(cachedToken.value, source: Self.signInLabel)
        }
        guard let token = await Self.antAccessToken() else { return nil }
        cachedToken = (token, Date())
        return .bearer(token, source: Self.signInLabel)
    }

    /// Forget the cached token, e.g. after the API answers 401.
    func invalidate() {
        cachedToken = nil
    }

    /// Which source would be used, for the menu. Doesn't run `ant`.
    var source: Source {
        if APIKeyStore.environmentKey() != nil { return .environmentKey }
        if APIKeyStore.keychainKey() != nil { return .keychainKey }
        if cachedToken != nil || (Self.antPath() != nil && Self.antLooksSignedIn()) { return .antSignIn }
        return .none
    }

    // MARK: - ant

    /// Anthropic's `ant` binary. Apps launched from Finder don't get the shell's
    /// PATH, so check the usual install locations too.
    static func antPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let environment = ProcessInfo.processInfo.environment
        var candidates = (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/ant" }
        if let gobin = environment["GOBIN"] { candidates.insert("\(gobin)/ant", at: 0) }
        candidates += [
            "/opt/homebrew/bin/ant",
            "/usr/local/bin/ant",
            "\(home)/go/bin/ant",
            "\(home)/.local/bin/ant",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) && !isApacheAnt($0) }
    }

    /// Apache Ant (the Java build tool) is also called `ant`; skip it.
    private static func isApacheAnt(_ path: String) -> Bool {
        let resolved = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? path
        return resolved.lowercased().contains("apache") || resolved.contains("Cellar/ant/")
    }

    /// Cheap check for the menu: has ant saved a sign-in? Only checks that a
    /// credentials file exists in ant's store; never opens it.
    private static func antLooksSignedIn() -> Bool {
        let base = ProcessInfo.processInfo.environment["ANTHROPIC_CONFIG_DIR"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/anthropic").path
        let dir = URL(fileURLWithPath: base).appendingPathComponent("credentials")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.contains { $0.hasSuffix(".json") }
    }

    private static func antAccessToken() async -> String? {
        guard let path = antPath() else { return nil }
        // An exported key or token would win inside ant too; leave them out so we
        // get the sign-in's token.
        var environment = ProcessInfo.processInfo.environment
        environment["ANTHROPIC_API_KEY"] = nil
        environment["ANTHROPIC_AUTH_TOKEN"] = nil
        let output = await run(path, ["auth", "print-credentials", "--access-token"], environment: environment, timeout: 15)
        guard let output, output.status == 0 else { return nil }
        let token = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare token is one word; JSON or an error message isn't usable.
        guard !token.isEmpty, !token.contains(where: { $0.isWhitespace }), !token.hasPrefix("{") else { return nil }
        return token
    }

    private struct Output: Sendable {
        let status: Int32
        let stdout: String
    }

    private static func run(_ path: String, _ arguments: [String], environment: [String: String],
                            timeout: TimeInterval) async -> Output? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Output?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.environment = environment
                let stdout = Pipe()
                process.standardOutput = stdout
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(returning: nil)
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning { process.terminate() }
                }
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: Output(status: process.terminationStatus,
                                                      stdout: String(decoding: data, as: UTF8.self)))
            }
        }
    }

    // MARK: - Sign-in

    /// Opens Terminal running `ant auth login`. The login may ask for a code, so
    /// it needs a real terminal rather than a background process.
    static func startBrowserSignIn() {
        guard let path = antPath() else {
            showInstallHelp()
            return
        }
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = """
        #!/bin/zsh
        clear
        echo "Signing Freefall in to your Anthropic Console account."
        echo "Approve in the browser tab that opens. Usage is billed to the Console organization you pick."
        echo
        unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
        \(quoted) auth login
        echo
        echo "Done. You can close this window and go back to Freefall."
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("freefall-sign-in.command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't open Terminal"
            alert.informativeText = "Run this in a terminal instead:\n\nant auth login"
            alert.runModal()
        }
    }

    static func showInstallHelp() {
        let command = "brew install anthropics/tap/ant"
        let alert = NSAlert()
        alert.messageText = "Install Anthropic's ant CLI first"
        alert.informativeText = "Browser sign-in uses Anthropic's command-line tool. Install it with Homebrew:\n\n\(command)\n\nThen choose “Sign In with Browser…” again."
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        }
    }
}
