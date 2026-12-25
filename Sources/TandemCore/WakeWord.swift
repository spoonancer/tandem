import Foundation

/// Hears whether someone is talking to Tandem.
public enum WakeWord {
    static let name = "tandem"
    private static let greetings: Set<String> = ["hey", "hi", "hello", "ok", "okay", "yo"]

    /// What was asked after the name, empty if only the name was said, or nil if this wasn't meant for Tandem.
    /// The name has to come first, so talking about tandem bikes doesn't count.
    public static func request(in heard: String) -> String? {
        var words = heard.split(whereSeparator: \.isWhitespace)[...]
        func bare(_ s: Substring) -> String { s.lowercased().filter(\.isLetter) }
        while let w = words.first, bare(w).isEmpty { words.removeFirst() }
        if let w = words.first, greetings.contains(bare(w)) { words.removeFirst() }
        guard let first = words.first else { return nil }
        if sounds(like: bare(first)) { words.removeFirst() }
        // Sometimes it's written as two words.
        else if words.count > 1, bare(first).count > 1, bare(first) + bare(words[words.startIndex + 1]) == name { words.removeFirst(2) }
        else { return nil }
        let rest = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?;:-–—…"))
        guard let c = rest.first else { return "" }
        return c.uppercased() + rest.dropFirst()
    }

    /// Allows for one letter heard wrong.
    private static func sounds(like word: String) -> Bool {
        if word == name { return true }
        guard word.first == "t", abs(word.count - name.count) <= 1 else { return false }
        return nearlyEqual(word, name)
    }
}

/// The phrase that ends voice mode. You choose it in Settings; an empty one turns it off.
public enum StopPhrase {
    public static let standard = "pause listening"
    private static let before: Set<String> = ["ok", "okay", "please", "now", "hey", "um", "uh"]
    private static let after: Set<String> = ["please", "now", "thanks"]

    /// Whether the phrase was all that was said, apart from Tandem's name and a polite word or two.
    /// Talking about the phrase, or saying more after it, is an ordinary request.
    public static func matches(_ heard: String, _ phrase: String) -> Bool {
        let wanted = words(phrase)
        var said = words(heard)
        guard !wanted.isEmpty else { return false }
        if same(said, wanted) { return true }
        while let w = said.first, before.contains(w) { said.removeFirst(); if same(said, wanted) { return true } }
        while let w = said.last, after.contains(w) { said.removeLast(); if same(said, wanted) { return true } }
        return false
    }

    /// Why a phrase wouldn't work, or nil if it's fine.
    public static func problem(with phrase: String) -> String? {
        guard !phrase.allSatisfy(\.isWhitespace) else { return nil }
        if WakeWord.request(in: phrase) == "" { return "That's what starts voice mode. Choose something else to stop it." }
        if words(phrase).isEmpty || Transcript.clean(phrase).isEmpty { return "Tandem can't hear that reliably. Try two or more words." }
        return nil
    }

    private static func words(_ s: String) -> [String] {
        var s = s
        if let rest = WakeWord.request(in: s), !rest.isEmpty { s = rest }
        return s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: \.isWhitespace)
            .map { $0.filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty }
    }
    /// Spaces don't count, and a longer phrase may have one letter heard wrong.
    private static func same(_ a: [String], _ b: [String]) -> Bool {
        let a = a.joined(), b = b.joined()
        return a == b || (b.count >= 8 && nearlyEqual(a, b))
    }
}

/// Whether one letter added, dropped or changed makes these the same.
func nearlyEqual(_ x: String, _ y: String) -> Bool {
    guard abs(x.count - y.count) <= 1 else { return false }
    let a = Array(x), b = Array(y)
    let start = zip(a, b).prefix { $0 == $1 }.count
    let end = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
    return start + end >= max(a.count, b.count) - 1
}
