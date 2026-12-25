import Foundation

/// What something said while Tandem is working should do.
public enum Interjection: Equatable, Sendable {
    /// Drop the task.
    case stop
    /// Turn the microphone off and let the task finish.
    case stopListening
    /// Only the name was said, so what comes next is for Tandem.
    case attention
    /// Do this once the task is done.
    case next(String)
    /// Change what's being done now.
    case correction(String)
    /// Not meant for Tandem.
    case ignored

    /// With `nameNeeded`, only the stops work without "Tandem" first, so other voices can't steer it.
    public static func sort(_ heard: String, stopPhrase: String, nameNeeded: Bool) -> Interjection {
        if StopPhrase.matches(heard, stopPhrase) { return .stopListening }
        let named = WakeWord.request(in: heard)
        let said = (named ?? heard).trimmingCharacters(in: .whitespacesAndNewlines)
        if isStop(said) { return .stop }
        if named == "" { return .attention }
        guard named != nil || !nameNeeded, !bare(said).isEmpty else { return .ignored }
        switch LocalCommand.parse(said) {
        case .stop: return .stop   // "cancel" and "never mind"
        case .newConversation: return .next(said)
        default: break
        }
        if let later = afterwards(said) { return .next(later) }
        return .correction(said)
    }

    /// Someone who wants it to stop may say so more than once.
    private static func isStop(_ s: String) -> Bool {
        let w = bare(s)
        return w.contains("stop") && w.allSatisfy { ["stop", "it", "that", "now", "please", "ok", "okay", "hey", "no", WakeWord.name].contains($0) }
    }

    private static let openings = ["and then", "then", "after that", "after this", "afterwards", "afterward", "next",
                                   "when youre done", "once youre done", "when thats done", "once thats done", "when youre finished", "once youre finished"].map { $0.split(separator: " ").map(String.init) }
    /// "The next tab" is about now, not later.
    private static let nextThings: Set<String> = ["tab", "page", "one", "window", "song", "track", "slide", "photo", "picture", "message", "email", "video", "button", "result", "item", "line", "day", "week", "month", "year", "to"]

    /// The request without its "then", or nil if it isn't for later.
    private static func afterwards(_ s: String) -> String? {
        let words = s.split(whereSeparator: \.isWhitespace), plain = words.map { $0.lowercased().filter(\.isLetter) }
        guard let o = openings.first(where: { plain.starts(with: $0) }), words.count > o.count else { return nil }
        if o == ["next"], nextThings.contains(plain[1]) { return nil }
        let rest = words.dropFirst(o.count).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-–—…"))
        guard let c = rest.first else { return nil }
        return c.uppercased() + rest.dropFirst()
    }
    private static func bare(_ s: String) -> [String] {
        s.split(whereSeparator: \.isWhitespace).map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
    }

    /// How a correction is put to the AI. It repeats the request, in case the AI had to be restarted.
    public static func prompt(for said: String, during request: String) -> String {
        """
        You were interrupted while working on this request: "\(request)"
        The user now says: "\(said)"
        Carry on with that in mind. Parts may already be done, and an action may have been cut short, so go by the new screenshot. Don't repeat what's finished.
        """
    }
}
