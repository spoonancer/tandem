import AppKit
import AVFoundation
import TandemCore

/// Everything the bar shows, and the only place that starts or stops work.
@MainActor
final class Session: ObservableObject {
    enum Phase: Equatable {
        case idle, listening, working
        case asking(String)
        case done(String)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var draft = ""
    @Published var heard = ""
    @Published var level: Double = 0
    @Published var status = ""
    @Published var steps = 0
    /// Shrunk to just the icon.
    @Published var compact = false
    /// The pointer is over the bar, so someone is reading it.
    @Published var hovering = false

    let preferences: Preferences
    let hands: MacHands?
    var openSettings: () -> Void = {}
    var releaseKeyboard: () -> Void = {}
    var onExpand: () -> Void = {}
    var onHide: () -> Void = {}

    private let listener = Listener()
    private var ears = EndOfSpeech()
    private var writing: Task<Void, Never>?
    private var hearing: SpeechModel = .apple
    private var shrinking: Task<Void, Never>?
    private let voice = AVSpeechSynthesizer()
    private var toolbox: Toolbox?
    private var assistant: Assistant?
    private var assistantChoice: AIChoice?
    private var work: Task<Void, Never>?
    private var silence: Task<Void, Never>?
    private var answer: CheckedContinuation<Bool, Never>?
    private var lastUsed = Date()
    private var requests = 0

    init(preferences: Preferences, hands: MacHands?) {
        self.preferences = preferences
        self.hands = hands
        if let hands {
            toolbox = Toolbox(hands: hands, ask: { [weak self] in await self?.ask($0) ?? false }, onStep: { [weak self] in self?.show($0) })
        }
    }

    var isBusy: Bool {
        switch phase { case .working, .asking: true; default: false }
    }

    // MARK: listening

    func listen() {
        guard !isBusy, phase != .listening else { return }
        // Speech needs only the icon. Its glow shows you're being heard.
        shrinking?.cancel()
        compact = true
        voice.stopSpeaking(at: .immediate)
        heard = ""
        status = ""
        phase = .listening
        // Until a chosen model is downloaded, Apple's does the job.
        let model = preferences.speech.isDownloaded(preferences.speechModel) ? preferences.speechModel : .apple
        hearing = model
        ears = EndOfSpeech()
        Task {
            guard await Listener.authorize(model) else { if phase == .listening { fail(Listener.Problem.denied(needsSpeech: model == .apple).localizedDescription) }; return }
            guard phase == .listening else { return }
            do {
                try listener.start(model,
                    onText: { t in Task { @MainActor in self.hear(t) } },
                    onSound: { rms, seconds in Task { @MainActor in self.sound(rms, seconds) } })
                // Don't keep the microphone open if nobody's talking.
                if model == .apple { waitForSilence(8) } else { _ = try? await preferences.speech.transcriber(model) }  // loads while you talk
            } catch { fail(error.localizedDescription) }
        }
    }

    private func fail(_ why: String) { expand(); phase = .failed(why) }

    private func hear(_ text: String) {
        guard phase == .listening, !text.isEmpty else { return }
        heard = text
        waitForSilence(1.1)
    }

    private func sound(_ rms: Float, _ seconds: Double) {
        guard phase == .listening, status.isEmpty else { return }
        // Quick to brighten, slow to fade, so the glow follows your voice without flickering.
        let now = Double(min(1, max(0, rms - 0.008) * 11))
        level += (now - level) * (now > level ? 0.5 : 0.12)
        guard hearing != .apple else { return }
        switch ears.add(rms, seconds: seconds) {
        case .waiting: break
        case .finished: finishListening()
        case .nobody: stopListening()
        }
    }

    private func waitForSilence(_ seconds: Double) {
        silence?.cancel()
        silence = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { finishListening() }
        }
    }

    func finishListening() {
        guard phase == .listening, status.isEmpty else { return }
        guard hearing != .apple else {
            let text = heard
            stopListening()
            if !text.isEmpty { submit(text) }
            return
        }
        guard ears.spoke else { return stopListening() }
        let recording = listener.recording()
        listener.stop()
        level = 0
        status = "Writing that down"
        writing = Task {
            do {
                let text = Transcript.clean(try await preferences.speech.transcriber(hearing).transcribe(recording))
                guard !Task.isCancelled, phase == .listening else { return }
                phase = .idle
                if !text.isEmpty { submit(text) }
            } catch {
                if !Task.isCancelled, phase == .listening { fail("\(hearing.title) couldn't make that out. Try again, or type instead.") }
            }
        }
    }

    func stopListening() {
        silence?.cancel()
        writing?.cancel()
        listener.stop()
        level = 0
        if phase == .listening { phase = .idle }
    }

    // MARK: shrinking

    /// Leaves the reply up long enough to read, then shrinks to the icon. Problems stay up until you've dealt with them.
    private func shrinkSoon() {
        // If you shrank it while it was working, open up to show how it went.
        if compact, phase != .idle { compact = false }
        shrinking?.cancel()
        let wait: Double
        switch phase {
        case .done(let text): wait = readingTime(text)
        case .idle: wait = 0.8
        default: return
        }
        let before = phase
        shrinking = Task {
            try? await Task.sleep(for: .seconds(wait))
            while !Task.isCancelled, hovering || voice.isSpeaking { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled, phase == before, draft.isEmpty else { return }
            compact = true
        }
    }
    /// The icon opens and closes the bar. While you're speaking, it means you've finished.
    func tapIcon() {
        if phase == .listening {
            let said = hearing == .apple ? !heard.isEmpty : ears.spoke
            finishListening()
            if !said { onExpand() }
        } else if compact { onExpand() } else { shrinking?.cancel(); compact = true }
    }
    func expand() { shrinking?.cancel(); compact = false }

    // MARK: working

    func submit(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy, let hands, let toolbox else { return }
        stopListening()
        expand()
        draft = ""
        heard = text
        steps = 0
        releaseKeyboard()
        hands.pointer.hide()

        let command = LocalCommand.parse(text)
        switch command {
        case .stop: phase = .idle; return
        case .newConversation: newConversation(); phase = .done("New conversation."); shrinkSoon(); return
        default: break
        }
        guard Permission.control.granted else { return needs("Turn on Accessibility for Tandem first.") }

        phase = .working
        work = Task {
            defer { shrinkSoon() }
            do {
                switch command {
                case .scroll(let d, let n):
                    status = "Scrolling"
                    try await hands.scroll(d, n)
                    phase = .idle
                    return
                case .openApp(let name) where Apps.find(name) != nil:
                    status = "Opening \(name.capitalized)"
                    _ = try await hands.perform(.openApp(name), ScreenGeometry(display: CGDisplayBounds(CGMainDisplayID())))
                    phase = .idle
                    return
                default: break
                }
                guard Permission.screen.granted else { return needs("Turn on Screen Recording for Tandem first.") }
                if let problem = await preferences.problem() { return needs(problem) }
                // After a break, start clean instead of dragging along old screenshots.
                if Date().timeIntervalSince(lastUsed) > 600 || requests >= 25 { newConversation() }
                status = "Looking"
                hands.begin()
                defer { toolbox.end(); hands.letGo() }
                toolbox.policy = RiskPolicy(askAboutEverything: preferences.askAboutEverything)
                let picture = try await toolbox.begin()
                try Task.checkCancellation()
                status = "Thinking"
                let assistant = try await assistant(toolbox)
                requests += 1
                let reply = try await assistant.send(text, jpeg: picture)
                lastUsed = Date()
                phase = .done(reply.isEmpty ? "Done." : reply)
                if preferences.speakReplies { voice.speak(AVSpeechUtterance(string: reply)) }
            } catch {
                phase = Task.isCancelled || error is CancellationError ? .done("Stopped.") : .failed(friendly(error))
            }
        }
    }

    private func needs(_ message: String) { fail(message); openSettings() }

    private func friendly(_ error: Error) -> String {
        if let e = error as? URLError {
            return e.code == .timedOut ? "That took too long. Try again." : "I can't reach \(preferences.choice.provider.title). Check that it's running and you're online."
        }
        return error.localizedDescription
    }

    private func show(_ step: String) {
        guard work?.isCancelled != true else { return }
        status = step
        steps += 1
    }

    /// Keeps one assistant running between requests, so follow-ups are quick and it remembers.
    private func assistant(_ toolbox: Toolbox) async throws -> Assistant {
        let choice = preferences.choice
        if let assistant, assistant.isRunning, assistantChoice == choice { return assistant }
        newConversation()
        let made = try await preferences.makeAssistant(toolbox: toolbox) { [weak self] text in
            guard let self, phase == .working, !text.isEmpty else { return }
            status = text
        }
        assistant = made
        assistantChoice = choice
        return made
    }

    func newConversation() {
        assistant?.close()
        assistant = nil
        requests = 0
    }

    private func ask(_ what: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        expand()
        NSSound(named: "Tink")?.play()
        // An unanswered question is a no.
        let expiry = Task { try? await Task.sleep(for: .seconds(180)); if !Task.isCancelled { reply(false) } }
        defer { expiry.cancel() }
        let yes = await withCheckedContinuation { c in
            answer = c
            phase = .asking(what)
        }
        if !Task.isCancelled { phase = .working }
        return yes
    }

    func reply(_ yes: Bool) { answer?.resume(returning: yes); answer = nil }

    func stop() {
        voice.stopSpeaking(at: .immediate)
        stopListening()
        // The toolbox closes first, so nothing else is clicked while the AI winds down.
        toolbox?.end()
        assistant?.interrupt()
        work?.cancel()
        reply(false)
        hands?.pointer.hide()
        if isBusy { status = "Stopping" }
    }

    func clear() { if !isBusy { phase = .idle; heard = "" } }
}
