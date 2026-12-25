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

    /// Words that come before a tandem you can ride, or "in tandem".
    private static let ordinary: Set<String> = ["a", "an", "at", "as", "one", "another", "the", "this", "that", "our", "my", "your", "his", "her", "their", "in", "on", "by", "of", "for", "with", "to", "and", "or", "rented", "first"]

    /// How a request starts, when the name runs straight into it.
    private static let openers: Set<String> = ["what", "whats", "whos", "whens", "wheres", "hows", "open", "close", "show", "turn", "search", "find", "click", "type", "scroll"]

    /// Finds a request in the middle of other talk, such as a video. Only the sentence that starts with the name counts.
    /// It's complete once something follows it; until then you may still be speaking.
    /// `cut` means the sound starts mid-sentence, so a name right at the start could be the end of "we rented a tandem".
    public static func spot(in heard: String, cut: Bool = false) -> (request: String, complete: Bool)? {
        let words = heard.split(whereSeparator: \.isWhitespace).map(String.init)
        func ends(_ w: String) -> Bool { w.last.map { ".!?…".contains($0) } ?? false }
        for i in words.indices.reversed() {
            let word = words[i].lowercased().filter(\.isLetter)
            guard sounds(like: word) else { continue }
            // Talking over someone runs your name onto their sentence: "the best pasta in the whole tandem. What's on Friday?"
            // So a break after the name counts as well as one before it, but not in "a tandem bike" or "on the tandem, we".
            var start = i
            if i > 0, greetings.contains(words[i - 1].lowercased().filter(\.isLetter)) { start = i - 1 }
            let before = start > 0 ? words[start - 1].lowercased().filter(\.isLetter) : ""
            // "Today we tandem stop. After that": the same thing with no break written down. Stopping by mistake does little harm.
            let next = i + 1 < words.count ? words[i + 1] : ""
            let stops = next.lowercased().filter(\.isLetter) == "stop" && (ends(next) || i + 2 == words.count || words[i + 2].lowercased().hasPrefix("listening")) && !ordinary.contains(before)
            // "Today we tandem what's on Friday?" Hardly anyone says that about a bike.
            let asks = word == name && openers.contains(next.lowercased().filter { $0.isLetter }) && !ordinary.contains(before)
            if cut, start == 0 { continue }
            guard stops || asks || start == 0 || ends(words[start - 1]) || (words[i].last.map { ",.!?…".contains($0) } == true && !ordinary.contains(before)) else { continue }
            // "Tandem. Open my calendar." is one request said with a pause.
            var end = i + 1
            while end < words.count, !ends(words[end]) { end += 1 }
            guard let r = request(in: words[i...min(end, words.count - 1)].joined(separator: " ")) else { continue }
            return (r, end + 1 < words.count)
        }
        return nil
    }

    /// Whether the name comes up at all, meant for Tandem or not.
    public static func mentioned(in heard: String) -> Bool {
        heard.split(whereSeparator: \.isWhitespace).contains { sounds(like: $0.lowercased().filter(\.isLetter)) }
    }

    /// Allows for one letter heard wrong.
    private static func sounds(like word: String) -> Bool {
        if word == name { return true }
        guard word.first == "t", abs(word.count - name.count) <= 1 else { return false }
        return nearlyEqual(word, name)
    }
}

/// The phrase that ends voice mode. You choose it in Settings; an empty one turns it off. "Stop listening" always works.
public enum StopPhrase {
    public static let standard = "pause listening"
    private static let always = ["stop listening", "quit listening"]
    /// These turn a phrase around, so "start listening" is never taken for "pause listening".
    private static let opposites: Set<String> = ["start", "keep", "begin", "resume", "restart", "continue", "still", "not", "dont", "is", "yes"]
    private static let before: Set<String> = ["ok", "okay", "please", "now", "hey", "um", "uh"]
    private static let after: Set<String> = ["please", "now", "thanks"]

    /// Whether the phrase was all that was said, apart from Tandem's name and a polite word or two.
    /// Talking about the phrase, or saying more after it, is an ordinary request.
    public static func matches(_ heard: String, _ phrase: String) -> Bool {
        // People repeat themselves when they think they weren't heard.
        let sentences = heard.split(whereSeparator: { ".!?".contains($0) }).map(String.init).filter { !words($0).isEmpty }
        return !sentences.isEmpty && ([phrase] + always).contains { p in sentences.allSatisfy { isPhrase($0, p) } || isPhrase(heard, p) }
    }
    private static func isPhrase(_ heard: String, _ phrase: String) -> Bool {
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
    private static func same(_ x: [String], _ y: [String]) -> Bool {
        let a = x.joined(), b = y.joined()
        return a == b || (b.count >= 8 && nearlyEqual(a, b)) || misheard(x, y)
    }
    /// Short words lose their first sound easily: Parakeet writes "pause listening" as "cause", "who's" or "for's listening".
    /// So one short word may differ if it ends in the same hiss and the rest is right.
    private static func misheard(_ said: [String], _ wanted: [String]) -> Bool {
        guard said.count == wanted.count, wanted.count > 1 else { return false }
        let wrong = said.indices.filter { said[$0] != wanted[$0] }
        guard wrong.count == 1, let i = wrong.first, !opposites.contains(said[i]), said[i].count <= 6, wanted[i].count <= 6,
              wanted.indices.filter({ $0 != i }).contains(where: { wanted[$0].count >= 6 }) else { return false }
        func hisses(_ w: String) -> Bool { ["s", "z", "se", "ze", "ce"].contains { w.hasSuffix($0) } }
        return hisses(said[i]) && hisses(wanted[i])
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
