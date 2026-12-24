import Foundation

/// What macOS says is under the pointer or has keyboard focus.
public struct Target: Equatable, Sendable {
    public var label: String
    public var role: String
    public var appName: String
    public var bundleID: String
    /// The button Return would press in the front window, if there is one.
    public var defaultButton: String?
    public var isSecure: Bool

    public init(label: String = "", role: String = "", appName: String = "", bundleID: String = "", defaultButton: String? = nil, isSecure: Bool = false) {
        self.label = label; self.role = role; self.appName = appName; self.bundleID = bundleID
        self.defaultButton = defaultButton; self.isSecure = isSecure
    }
}

public enum Risk: Equatable, Sendable {
    case none
    /// Ask, unless the user just approved this step through `ask_first`.
    case ask(String)
    /// Money and deletion: ask every time, whatever was approved before.
    case askAlways(String)
    case refuse(String)
}

/// The check that doesn't depend on the model behaving. It runs before every action.
public struct RiskPolicy: Sendable {
    public var askAboutEverything: Bool
    public init(askAboutEverything: Bool = false) { self.askAboutEverything = askAboutEverything }

    static let grave = ["pay", "buy", "purchase", "order", "checkout", "check out", "transfer", "donate", "bid",
                        "delete", "remove", "erase", "trash", "discard", "don't save", "wipe", "reset", "unsubscribe"]
    static let consequential = ["send", "post", "submit", "publish", "share", "tweet", "confirm", "book", "reserve", "subscribe",
                                "accept", "agree", "allow", "install", "record", "invite", "sign", "approve", "authorize", "call", "merge"]

    static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
                                         "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm"]
    static let messengers: Set<String> = ["com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp",
                                          "ru.keepcoder.Telegram", "org.telegram.desktop", "com.microsoft.teams2", "org.whispersystems.signal-desktop",
                                          "com.facebook.archon"]
    static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser.Browser",
                                        "company.thebrowser.dia", "com.microsoft.edgemac", "com.brave.Browser", "com.openai.atlas"]
    public static let offLimits: Set<String> = ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password",
                                         "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal",
                                         "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent"]

    public func assess(_ action: Action, target: Target) -> Risk {
        if action.isPassive { return .none }
        if Self.offLimits.contains(target.bundleID) {
            return .refuse("Tandem doesn't work in \(target.appName.isEmpty ? "password apps" : target.appName).")
        }
        let risk = specific(action, target)
        if case .none = risk, askAboutEverything { return .ask(Self.describe(action, target)) }
        return risk
    }

    private func specific(_ action: Action, _ t: Target) -> Risk {
        switch action {
        case .click, .mouseDown, .drag, .mouseUp:
            return Self.judge(label: t.label, role: t.role, sentence: Self.describe(action, t))
        case .type(let text):
            if t.isSecure { return .refuse("Tandem doesn't type into password fields. Please fill this one in yourself.") }
            return text.contains(where: \.isNewline) ? pressingReturn(t, command: false, typed: text) : .none
        case .key(let chord, _), .holdKey(let chord, _):
            if t.isSecure && chord.key != "tab" && chord.key != "escape" {
                return .refuse("Tandem doesn't type into password fields. Please fill this one in yourself.")
            }
            if chord.key == "return" { return pressingReturn(t, command: chord.modifiers.contains(.command), typed: nil) }
            if chord.key == "space", chord.modifiers.isEmpty, !Self.isTextInput(t.role) {
                return Self.judge(label: t.label, role: t.role, sentence: "Press “\(t.label)” in \(t.appName)")
            }
            if ["delete", "forwarddelete"].contains(chord.key), chord.modifiers.contains(.command), !Self.isTextInput(t.role) {
                return .askAlways("Press \(chord.label) in \(t.appName), which can delete things")
            }
            if chord.key == "d", chord.modifiers == [.command, .shift], t.bundleID == "com.apple.mail" {
                return .ask("Send this email")
            }
            return .none
        case .openURL(let url):
            // A long query string is how a malicious page would smuggle your data out.
            if (url.query?.count ?? 0) + (url.fragment?.count ?? 0) > 200 {
                return .ask("Open a link on \(url.host ?? "a website") that carries a lot of data")
            }
            return .none
        default: return .none
        }
    }

    private func pressingReturn(_ t: Target, command: Bool, typed: String?) -> Risk {
        if Self.terminals.contains(t.bundleID) {
            return .askAlways("Run " + (typed.map { "“\($0.trimmingCharacters(in: .whitespacesAndNewlines))”" } ?? "the typed command") + " in \(t.appName)")
        }
        if Self.messengers.contains(t.bundleID) { return .ask("Send this message in \(t.appName)") }
        if Self.browsers.contains(t.bundleID), command || t.role == "AXTextArea" { return .ask("Send what's typed in \(t.appName)") }
        if let button = t.defaultButton {
            let r = Self.judge(label: button, role: "AXButton", sentence: "Press “\(button)” in \(t.appName)")
            if r != .none { return r }
        }
        if !Self.isTextInput(t.role) { return Self.judge(label: t.label, role: t.role, sentence: "Press “\(t.label)” in \(t.appName)") }
        return .none
    }

    static func isTextInput(_ role: String) -> Bool { ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) }

    static func judge(label: String, role: String, sentence: String) -> Risk {
        guard !isTextInput(role) else { return .none }
        let words = label.lowercased().replacingOccurrences(of: "’", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
        // Long labels are content, like an email subject. Buttons are short.
        guard !words.isEmpty, words.count <= (role == "AXButton" || role == "AXMenuItem" ? 10 : 5) else { return .none }
        let padded = " " + words.joined(separator: " ") + " "
        func hit(_ list: [String]) -> Bool { list.contains { padded.contains(" \($0) ") } }
        if hit(grave) { return .askAlways(sentence) }
        if hit(consequential) { return .ask(sentence) }
        return .none
    }

    public static func describe(_ action: Action, _ t: Target) -> String {
        let place = t.appName.isEmpty ? "" : " in \(t.appName)"
        let name = t.label.isEmpty ? "here" : "“\(t.label.prefix(60))”"
        switch action {
        case .click(_, let b, let n, _): return (b == .right ? "Right-click " : n == 2 ? "Double-click " : "Click ") + name + place
        case .mouseDown: return "Press the mouse on \(name)\(place)"
        case .mouseUp: return "Release the mouse on \(name)\(place)"
        case .drag: return "Drag \(name)\(place)"
        case .type(let s): return "Type “\(s.count > 120 ? s.prefix(120) + "…" : s[...])”\(place)"
        case .key(let c, _), .holdKey(let c, _): return "Press \(c.label)\(place)"
        case .openApp(let n): return "Open \(n)"
        case .openURL(let u): return "Open \(u.host ?? u.absoluteString)"
        case .scroll(_, let d, _, _): return "Scroll \(d.rawValue)\(place)"
        case .screenshot: return "Look at the screen"
        case .zoom: return "Look closer"
        case .wait: return "Wait a moment"
        case .move: return "Move the pointer"
        case .point(_, let l): return l.isEmpty ? "Point it out" : "Point to \(l)"
        case .cursorPosition: return "Check the pointer"
        case .askFirst(let s): return s
        }
    }
}
