import AVFoundation
import Combine
import TandemCore

/// Tries out voice mode with recordings instead of the microphone, and prints what happens:
/// --rehearse first.wav second.wav
/// Add --overhear name.wav to start it with the wake word, instead of by opening voice mode,
/// and --again name.wav to say it once more after voice mode has ended.
/// --during a.wav b.wav is said while the first task runs, and --during2 while the second does.
/// --clip 123 takes process 123, silenced, as the video that's playing, and --for 20 ends after 20 seconds.
/// Whatever the recordings ask for really happens, so keep to "new conversation".
@MainActor
enum Rehearsal {
    static let listener: Recordings? = {
        files(after: "--rehearse").map { Recordings($0.map { [$0] }) }
    }()
    static let porch: Recordings? = files(after: "--during").map { Recordings([$0] + (files(after: "--during2").map { [$0] } ?? [])) } ?? files(after: "--overhear").map { Recordings([$0] + (files(after: "--again").map { [$0] } ?? [])) } ?? (listener == nil ? nil : Recordings([]))
    static let clip: pid_t? = value(after: "--clip").flatMap { pid_t($0) }
    private static func value(after flag: String) -> String? {
        CommandLine.arguments.firstIndex(of: flag).flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
    }
    private static func files(after flag: String) -> [String]? {
        guard let i = CommandLine.arguments.firstIndex(of: flag) else { return nil }
        return Array(CommandLine.arguments[(i + 1)...].prefix { $0.hasSuffix(".wav") })
    }
    private static var watchers = Set<AnyCancellable>()

    /// --clicks: shrinks, hides and reopens Tandem as if you clicked its icons, and prints what's on screen after each.
    /// Leaves your keyboard alone while it does.
    static let isClicking = CommandLine.arguments.contains("--clicks")
    static func clicks(_ session: Session, click: @escaping @MainActor () -> Void, looks: @escaping @MainActor () -> String) {
        Task { @MainActor in
            @MainActor func step(_ name: String, _ body: @MainActor () -> Void) async {
                MainActor.assertIsolated()
                body()
                try? await Task.sleep(for: .seconds(1.1))
                print("\(name): \(looks())"); fflush(stdout)
            }
            await step("start") {}
            await step("type a draft") { session.draft = "half a thought" }
            await step("shrink to the icon") { session.tapIcon() }
            await step("click the Dock") { click() }
            await step("click the Dock") { click() }
            await step("open the icon") { session.tapIcon() }
            await step("click the Dock") { click() }
            await step("click the Dock") { click() }
            await step("get a reply") { session.draft = ""; session.phase = .done("It’s open in Preview.") }
            await step("click the Dock") { click() }
            await step("click the Dock") { click() }
            for i in 1...12 { session.draft = "draft \(i)"; click(); try? await Task.sleep(for: .milliseconds(i % 3 == 0 ? 120 : 600)) }
            await step("twelve quick clicks") {}
            await step("start work, shrunk") { session.phase = .working; session.compact = true }
            await step("click the Dock") { click() }
            await step("finish while hidden") { session.phase = .done("All done.") }
            await step("click the Dock") { click() }
            exit(0)
        }
    }

    static func run(_ session: Session, looks: @escaping @MainActor () -> String) {
        let start = Date()
        func log(_ s: String) { print(String(format: "%5.2f ", Date().timeIntervalSince(start)) + s); fflush(stdout) }
        session.$phase.removeDuplicates().sink { log("\($0)") }.store(in: &watchers)
        session.$status.removeDuplicates().sink { if !$0.isEmpty { log("  \($0)") } }.store(in: &watchers)
        session.$compact.removeDuplicates().sink { log($0 ? "icon only" : "bar open") }.store(in: &watchers)
        session.$written.map(\.isEmpty).removeDuplicates().sink { log($0 ? "nothing written" : "writing") }.store(in: &watchers)
        Task {
            if CommandLine.arguments.contains("--overhear") { session.preferences.wakeWord = true } else { session.listen() }
            // Finished once every recording was used and Tandem has either listened again or stopped.
            if let s = value(after: "--for").flatMap(Double.init) { try? await Task.sleep(for: .seconds(s)) }
            else { while let l = listener, !(l.usedAll && (l.opened > l.total || l.total > 0 && !session.talking && session.phase == .idle)) { try? await Task.sleep(for: .milliseconds(100)) } }
            // --linger waits longer first, to see an answer leave by itself.
            if CommandLine.arguments.contains("--linger") { try? await Task.sleep(for: .seconds(5)) }
            try? await Task.sleep(for: .seconds(1.5))
            log("written: \(session.written), voice mode \(session.talking ? "on" : "off")")
            log("on screen: \(looks())")
            log("microphone for requests \(listener?.isOpen == true ? "open" : "closed"), for the wake word \(porch?.isOpen == true ? "open" : "closed")")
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

/// Plays one group of recordings into Tandem each time it listens, at the speed of speech, with quiet around it.
final class Recordings: Listener, @unchecked Sendable {
    private var groups: [[String]]
    private var feeding: Task<Void, Never>?
    private var heard: [Float] = []
    private(set) var opened = 0
    let total: Int
    init(_ groups: [[String]]) { self.groups = groups; total = groups.count }
    var usedAll: Bool { groups.isEmpty && opened >= total }
    var isOpen: Bool { feeding != nil }

    override func authorize(_ model: SpeechModel) async -> Bool { true }
    override func start(_ model: SpeechModel, overSound: Bool, onText: @escaping @Sendable (String) -> Void, onSound: @escaping @Sendable (Float, Double) -> Void) throws {
        stop()
        opened += 1
        heard = []
        var sound = [Float](repeating: 0.0005, count: 16000)
        for path in groups.isEmpty ? [] : groups.removeFirst() {
            guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)), let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: b)) != nil else { continue }
            sound += Listener.prepare(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))), file.processingFormat.sampleRate)
            sound += [Float](repeating: 0.0005, count: 24000)
        }
        feeding = Task { @MainActor in
            var at = 0
            while !Task.isCancelled {
                let chunk = at < sound.count ? Array(sound[at..<min(at + 800, sound.count)]) : [Float](repeating: 0.0005, count: 800)
                at += 800
                self.heard += chunk
                onSound((chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count)).squareRoot(), 0.05)
                // Apple's recognizer writes as you talk, so its words arrive as the recording ends.
                if model == .apple, sound.count > 16000, at - 800 < sound.count - 24000, at >= sound.count - 24000 {
                    let said = Array(sound.dropLast(24000))
                    Task { onText(await Listener.appleText(said)) }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    override func forgetSilence() { if heard.count > 32000 { heard.removeFirst(heard.count - 16000) } }
    override func keepLast(_ seconds: Double) { if heard.count > Int(16000 * seconds) { heard.removeFirst(heard.count - Int(16000 * seconds)) } }
    override func forgetEverything() { heard = [] }
    override func recording() -> [Float] { heard }
    override func stop() { feeding?.cancel(); feeding = nil }
}
