import Foundation

/// Requests simple enough to run right away, with no model and no network.
public enum LocalCommand: Equatable, Sendable {
    case stop, newConversation
    case scroll(ScrollDirection, amount: Int)
    /// Only runs locally if an app with exactly this name is installed.
    case openApp(String)

    public static func parse(_ text: String) -> LocalCommand? {
        var s = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if s.hasPrefix("please ") { s = String(s.dropFirst(7)) }
        if s.hasSuffix(" please") { s = String(s.dropLast(7)).trimmingCharacters(in: .punctuationCharacters) }
        switch s {
        case "stop", "cancel", "never mind", "nevermind": return .stop
        case "new conversation", "start over", "forget that": return .newConversation
        case "scroll down", "page down": return .scroll(.down, amount: 8)
        case "scroll up", "page up": return .scroll(.up, amount: 8)
        case "scroll down a little", "scroll down a bit": return .scroll(.down, amount: 3)
        case "scroll up a little", "scroll up a bit": return .scroll(.up, amount: 3)
        case "scroll to the top", "scroll to top": return .scroll(.up, amount: 400)
        case "scroll to the bottom", "scroll to bottom": return .scroll(.down, amount: 400)
        default: break
        }
        for verb in ["open ", "launch ", "switch to "] where s.hasPrefix(verb) {
            var name = String(s.dropFirst(verb.count))
            if name.hasPrefix("the ") { name = String(name.dropFirst(4)) }
            if name.hasSuffix(" app") { name = String(name.dropLast(4)) }
            return name.isEmpty ? nil : .openApp(name)
        }
        return nil
    }
}
