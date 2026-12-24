import Foundation

public enum Modifier: String, Hashable, Sendable, CaseIterable { case command, control, option, shift }

/// A key press such as "cmd+shift+t". Accepts the xdotool-style names the model uses.
public struct KeyChord: Equatable, Sendable {
    public let key: String
    public let code: UInt16
    public let modifiers: Set<Modifier>

    public init(_ text: String) throws {
        // "cmd++" means Command and the plus key.
        var parts = text.split(separator: "+", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        if text == "+" || text.hasSuffix("++") { parts.append("plus") }
        guard let last = parts.last else { throw Action.Invalid(message: "Empty key.") }
        var mods = Set<Modifier>()
        for p in parts.dropLast() {
            guard let m = Self.modifierNames[p] else { throw Action.Invalid(message: "Unknown modifier \(p).") }
            mods.insert(m)
        }
        if let (base, _) = Self.shifted[last] { mods.insert(.shift); key = base } else { key = Self.aliases[last] ?? last }
        guard let c = Self.codes[key] else { throw Action.Invalid(message: "Unknown key \(last).") }
        code = c
        modifiers = mods
    }

    public static func modifiers(from text: String) throws -> Set<Modifier> {
        try Set(text.split(separator: "+").map {
            let n = $0.trimmingCharacters(in: .whitespaces).lowercased()
            guard let m = modifierNames[n] else { throw Action.Invalid(message: "Unknown modifier \(n).") }
            return m
        })
    }

    public var label: String {
        let order: [(Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let names = ["return": "Return", "escape": "Esc", "delete": "Delete", "space": "Space", "tab": "Tab"]
        return order.filter { modifiers.contains($0.0) }.map(\.1).joined() + (names[key] ?? key.uppercased())
    }

    static let modifierNames: [String: Modifier] = [
        "cmd": .command, "command": .command, "super": .command, "meta": .command, "win": .command, "super_l": .command,
        "ctrl": .control, "control": .control, "control_l": .control,
        "alt": .option, "option": .option, "opt": .option, "alt_l": .option,
        "shift": .shift, "shift_l": .shift,
    ]
    static let aliases: [String: String] = [
        "enter": "return", "kp_enter": "return", "esc": "escape", "backspace": "delete", "back_space": "delete",
        "forward_delete": "forwarddelete", "del": "forwarddelete",
        "page_up": "pageup", "prior": "pageup", "page_down": "pagedown", "next": "pagedown",
        "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
        "spacebar": "space", " ": "space", "minus": "-", "equal": "=", "comma": ",", "period": ".", "slash": "/",
        "backslash": "\\", "semicolon": ";", "apostrophe": "'", "grave": "`", "bracketleft": "[", "bracketright": "]",
    ]
    static let shifted: [String: (String, Bool)] = [
        "plus": ("=", true), "?": ("/", true), "question": ("/", true), "!": ("1", true), "@": ("2", true), "#": ("3", true),
        "$": ("4", true), "%": ("5", true), "^": ("6", true), "&": ("7", true), "*": ("8", true), "(": ("9", true),
        ")": ("0", true), "_": ("-", true), "underscore": ("-", true), ":": (";", true), "colon": (";", true),
        "\"": ("'", true), "<": (",", true), ">": (".", true), "{": ("[", true), "}": ("]", true), "|": ("\\", true), "~": ("`", true),
    ]
    /// Virtual key codes for a US layout.
    static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "l": 37, "j": 38, "'": 39,
        "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51,
        "escape": 53, "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101, "f11": 103, "f10": 109, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "f4": 118, "end": 119, "f2": 120, "pagedown": 121, "f1": 122,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]
}
