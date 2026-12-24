import AVFoundation
import Combine
import TandemCore

/// Tries out voice mode with recordings instead of the microphone, and prints what happens:
/// --rehearse first.wav second.wav
/// Add --overhear name.wav to start it with the wake word, instead of by opening voice mode.
/// Whatever the recordings ask for really happens, so keep to "new conversation".
@MainActor
enum Rehearsal {
    static let listener: Recordings? = {
        files(after: "--rehearse").map { Recordings($0) }
    }()
    static let porch: Recordings? = files(after: "--overhear").map { Recordings($0, together: true) } ?? (listener == nil ? nil : Recordings([]))
    private static func files(after flag: String) -> [String]? {
        guard let i = CommandLine.arguments.firstIndex(of: flag) else { return nil }
        return Array(CommandLine.arguments[(i + 1)...].prefix { $0.hasSuffix(".wav") })
    }
    private static var watchers = Set<AnyCancellable>()

    static func run(_ session: Session) {
        let start = Date()
        func log(_ s: String) { print(String(format: "%5.2f ", Date().timeIntervalSince(start)) + s); fflush(stdout) }
        session.$phase.removeDuplicates().sink { log("\($0)") }.store(in: &watchers)
        session.$compact.removeDuplicates().sink { log($0 ? "icon only" : "bar open") }.store(in: &watchers)
        session.$written.map(\.isEmpty).removeDuplicates().sink { log($0 ? "nothing written" : "writing") }.store(in: &watchers)
        Task {
            if CommandLine.arguments.contains("--overhear") { session.preferences.wakeWord = true } else { session.listen() }
            while !(listener?.isDone ?? true) { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1.5))
            log("written: \(session.written), voice mode \(session.talking ? "on" : "off")")
            session.tapIcon()
            try? await Task.sleep(for: .seconds(0.5))
            log("after a click: \(session.phase), voice mode \(session.talking ? "on" : "off")")
            // How a longer answer looks. It's made up, so nothing is asked of any AI.
            session.showSample("Your dentist appointment is on Friday at 3 now. I moved it from Tuesday, and nothing else on Friday overlaps with it.")
            try? await Task.sleep(for: .seconds(3))
            exit(0)
        }
    }
}

/// Plays one recording into Tandem each time it listens, at the speed of speech, with quiet around it.
final class Recordings: Listener, @unchecked Sendable {
    private var files: [String]
    private var feeding: Task<Void, Never>?
    private var heard: [Float] = []
    private(set) var opened = 0
    private let total: Int, together: Bool
    /// `together` plays every file in a row the first time, as if overheard in a room.
    init(_ files: [String], together: Bool = false) { self.files = files; total = files.count; self.together = together }
    /// Every recording was used, and Tandem has started listening again.
    var isDone: Bool { files.isEmpty && opened > total }

    override func authorize(_ model: SpeechModel) async -> Bool { true }
    override func start(_ model: SpeechModel, onText: @escaping @Sendable (String) -> Void, onSound: @escaping @Sendable (Float, Double) -> Void) throws {
        stop()
        opened += 1
        heard = []
        var sound = [Float](repeating: 0.0005, count: 16000)
        for _ in 0..<(together ? files.count : 1) {
        if !files.isEmpty, let file = try? AVAudioFile(forReading: URL(fileURLWithPath: files.removeFirst())), let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: b)) != nil {
            sound += Listener.prepare(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))), file.processingFormat.sampleRate)
        }
        if together { sound += [Float](repeating: 0.0005, count: 24000) }
        }
        feeding = Task { @MainActor in
            var at = 0
            while !Task.isCancelled {
                let chunk = at < sound.count ? Array(sound[at..<min(at + 800, sound.count)]) : [Float](repeating: 0.0005, count: 800)
                at += 800
                self.heard += chunk
                onSound((chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count)).squareRoot(), 0.05)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    override func forgetSilence() { if heard.count > 32000 { heard.removeFirst(heard.count - 16000) } }
    override func forgetEverything() { heard = [] }
    override func recording() -> [Float] { heard }
    override func stop() { feeding?.cancel(); feeding = nil }
}
