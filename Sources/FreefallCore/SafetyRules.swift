import Foundation

/// Local rules that run before an action, independent of the model.
public enum SafetyRules {
    /// Button and menu labels that usually mean an irreversible or outward-facing action.
    public static let riskyLabelPattern =
        #"\b(send|pay|purchase|buy|checkout|check out|place order|order now|delete|erase|empty trash|submit|post|publish|transfer|withdraw|unsubscribe|reply all|forward)\b"#

    public static func isRisky(label: String) -> Bool {
        label.range(of: riskyLabelPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Apps Freefall never screenshots or touches.
    public static let blockedBundleIDs: Set<String> = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.lastpass.LastPass",
        "com.dashlane.Dashlane",
        "org.keepassxc.keepassxc",
    ]

    public static let blockedAppNamePattern = #"(1password|keychain access|passwords|bitwarden|lastpass|dashlane|keepass)"#

    public static func isBlocked(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return blockedBundleIDs.contains(bundleID)
    }

    public static func isBlocked(appName: String) -> Bool {
        appName.range(of: blockedAppNamePattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Interprets a spoken reply to a confirmation prompt. `nil` means "not an answer".
    public static func confirmationAnswer(_ text: String) -> Bool? {
        let normalized = " " + words(text).joined(separator: " ") + " "
        let no = ["no", "nope", "don't", "dont", "do not", "stop", "cancel", "deny", "denied", "never mind", "nevermind", "wait"]
        let yes = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "confirm", "confirmed", "approve", "approved",
                   "go ahead", "do it", "send it", "go for it", "correct"]
        if no.contains(where: { normalized.contains(" \($0) ") }) { return false }
        if yes.contains(where: { normalized.contains(" \($0) ") }) { return true }
        return nil
    }

    /// Short spoken commands that stop the current task immediately, even mid-sentence.
    public static func isStopCommand(_ text: String) -> Bool {
        let w = words(text)
        guard !w.isEmpty, w.count <= 4 else { return false }
        let joined = " " + w.joined(separator: " ") + " "
        return [" stop ", " cancel ", " cancel that ", " hold on ", " never mind ", " nevermind ", " abort "]
            .contains(where: { joined.contains($0) })
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }
}
