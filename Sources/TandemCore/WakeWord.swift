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
        let a = Array(word), b = Array(name)
        var row = Array(0...b.count)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = i
            for j in 1...b.count { (corner, row[j]) = (row[j], min(row[j] + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1))) }
        }
        return row[b.count] <= 1
    }
}
