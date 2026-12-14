import Foundation

public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)
    public static let function = KeyModifiers(rawValue: 1 << 4)
}

public struct KeyCombo: Equatable, Sendable {
    public var keyCode: UInt16
    public var modifiers: KeyModifiers

    public init(keyCode: UInt16, modifiers: KeyModifiers = []) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// Translates the computer-use tool's xdotool-style key names ("Return",
/// "ctrl+s", "super+Tab") into macOS virtual key codes.
public enum KeyMap {
    public static func modifier(named name: String) -> KeyModifiers? {
        switch name.lowercased() {
        case "ctrl", "control": return .control
        case "shift": return .shift
        case "alt", "option", "opt": return .option
        case "super", "cmd", "command", "meta", "win", "windows": return .command
        case "fn", "function": return .function
        default: return nil
        }
    }

    /// Parses the optional modifier string that click and scroll actions accept.
    public static func modifiers(_ text: String?) -> KeyModifiers? {
        guard let text, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        var result: KeyModifiers = []
        for part in text.split(separator: "+") {
            guard let mod = modifier(named: part.trimmingCharacters(in: .whitespaces)) else { return nil }
            result.insert(mod)
        }
        return result
    }

    public static func parse(_ text: String) -> KeyCombo? {
        var parts = text.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // "ctrl++" means ctrl and the plus key.
        if parts.count >= 2, parts[parts.count - 1].isEmpty, parts[parts.count - 2].isEmpty {
            parts.removeLast(2)
            parts.append("plus")
        }
        guard let keyName = parts.last, !keyName.isEmpty else { return nil }
        var modifiers: KeyModifiers = []
        for name in parts.dropLast() {
            guard let mod = modifier(named: name) else { return nil }
            modifiers.insert(mod)
        }
        guard var combo = key(named: keyName) else { return nil }
        combo.modifiers.formUnion(modifiers)
        return combo
    }

    static func key(named name: String) -> KeyCombo? {
        if let code = named[name.lowercased()] {
            return KeyCombo(keyCode: code)
        }
        if name == "plus" { return KeyCombo(keyCode: 24, modifiers: .shift) }
        if name.count == 1, let char = name.first {
            if char.isLetter, char.isUppercase, let code = characters[Character(char.lowercased())] {
                return KeyCombo(keyCode: code, modifiers: .shift)
            }
            if let code = characters[char] { return KeyCombo(keyCode: code) }
        }
        return nil
    }

    static let characters: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50, " ": 49,
    ]

    static let named: [String: UInt16] = [
        "return": 36, "enter": 36, "kp_enter": 76,
        "tab": 48, "space": 49, "backspace": 51, "delete": 117, "forwarddelete": 117,
        "escape": 53, "esc": 53,
        "home": 115, "end": 119, "page_up": 116, "pageup": 116, "prior": 116,
        "page_down": 121, "pagedown": 121, "next": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98,
        "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "minus": 27, "equal": 24, "comma": 43, "period": 47, "slash": 44,
        "backslash": 42, "semicolon": 41, "apostrophe": 39, "grave": 50,
        "bracketleft": 33, "bracketright": 30,
        "shift": 56, "shift_l": 56, "control": 59, "ctrl": 59, "control_l": 59,
        "alt": 58, "option": 58, "alt_l": 58,
        "super": 55, "super_l": 55, "cmd": 55, "command": 55, "meta": 55,
        "capslock": 57, "caps_lock": 57,
    ]
}
