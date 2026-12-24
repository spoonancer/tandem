import Foundation

/// Decides from loudness alone when someone has started talking and when they've finished.
public struct EndOfSpeech: Sendable {
    /// Quiet this long after talking means they're done.
    public var pause = 1.1
    /// Nothing said at all for this long means nobody's there.
    public var patience = 8.0
    public private(set) var spoke = false
    private var floor: Float = 0.01
    private var loud = 0.0, quiet = 0.0, total = 0.0
    public init() {}

    public enum Verdict: Equatable, Sendable { case waiting, finished, nobody }

    /// Takes the average loudness of the next stretch of sound.
    public mutating func add(_ rms: Float, seconds: Double) -> Verdict {
        total += seconds
        let talking = rms > max(0.006, floor * 3)
        if talking {
            loud += seconds
            quiet = 0
            // A click or a cough is shorter than a word.
            if loud > 0.12 { spoke = true }
        } else {
            quiet += seconds
            if quiet > 0.3, !spoke { loud = 0 }
        }
        // Follow the room: drop to a quieter level at once, rise to a louder one slowly.
        floor = rms < floor ? rms : min(0.05, floor + (rms - floor) * Float(min(1, seconds * 0.15)))
        if spoke { return quiet >= pause ? .finished : .waiting }
        return total >= patience ? .nobody : .waiting
    }
}

public enum Transcript {
    /// Whisper describes sounds in brackets, and invents a polite sign-off when it hears nothing.
    public static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"<\|[^|]*\|>|\[[^\]]*\]|\([^)]*\)|♪"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = s.lowercased().trimmingCharacters(in: .punctuationCharacters)
        return ["", "you", "thank you", "thanks for watching", "thank you for watching"].contains(bare) ? "" : s
    }
}

/// How long to leave a reply up before the bar shrinks to its icon.
public func readingTime(_ text: String) -> Double {
    let words = text.split(whereSeparator: \.isWhitespace).count
    return words <= 2 ? 1.5 : min(15, 1.5 + Double(words) * 0.3)
}

/// The next frame of an answer being written out. Long answers are written faster, so none takes long.
public func nextWritten(_ shown: String, toward whole: String) -> String {
    let start = whole.hasPrefix(shown) ? shown.count : 0
    return String(whole.prefix(start + max(1, (whole.count - start) / 24)))
}
