import AppKit
import AVFoundation
import Combine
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
    @Published var status = "" { didSet { if talking, phase == .working, !status.isEmpty { write(status) } } }
    @Published var steps = 0
    /// Shrunk to just the icon.
    @Published var compact = false
    /// Voice mode: listen, work, write the answer beside the icon, listen again.
    @Published private(set) var talking = false
    /// What's written beside the icon in voice mode.
    @Published private(set) var written = ""
    /// Where `written` is heading.
    private(set) var writingTo = ""
    /// The pointer is over the bar, so someone is reading it.
    @Published var hovering = false

    let preferences: Preferences
    let hands: MacHands?
    var openSettings: () -> Void = {}
    var releaseKeyboard: () -> Void = {}
    var onExpand: () -> Void = {}
    var onHide: () -> Void = {}
    /// Someone said "Tandem".
    var onWake: () -> Void = {}

    private let listener: Listener
    /// Listens for the wake word when nothing's happening, and for interruptions while a task runs in voice mode.
    private let porch: Listener
    private enum Duty { case wake, task }
    private var porchEars = EndOfSpeech()
    private var waiting: Duty?
    /// Phrases being turned into text right now.
    private var deciphering = 0
    /// Until then, you've just said "Tandem", so what you say next is for it.
    private var named = Date.distantPast
    /// Tandem's own chimes aren't something you said.
    private var chiming = Date.distantPast
    /// Requests to run after this one.
    private var queue: [String] = []
    /// What you've said to change about the current request.
    private var correction: String?
    /// The AI has the request, so it can be interrupted.
    private var sending = false
    /// Answers from earlier requests in the same run, still to be shown.
    private var answers: [String] = []
    private var porchHeard = Date()
    private var porchRound = 0
    private var watchers = Set<AnyCancellable>()
    private var lastHeard = Date()
    /// The AI understood that you want voice mode to end after this request.
    private var ending = false { didSet { if !ending { showsLastAnswer = false } } }
    /// You asked for that yourself, mid-task, so the answer is still wanted.
    private var showsLastAnswer = false
    /// Counts each time the microphone opens. Words that arrive late belong to an earlier request, and are dropped.
    private var round = 0
    private var pen: Task<Void, Never>?
    private var wiping: Task<Void, Never>?
    /// Voice mode ends by itself after this long without a word, so the microphone isn't left on.
    static let patience = 180.0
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

    init(preferences: Preferences, hands: MacHands?, listener: Listener = Listener(), porch: Listener = Listener()) {
        self.listener = listener
        self.porch = porch
        self.preferences = preferences
        self.hands = hands
        if let hands {
            toolbox = Toolbox(hands: hands, ask: { [weak self] in await self?.ask($0) ?? false }, onStep: { [weak self] in self?.show($0) })
            toolbox?.onStopListening = { [weak self] in
                guard let self, talking else { return false }
                ending = true
                tend()
                return true
            }
        }
    }

    // MARK: the wake word

    /// Turns the wake word on and off as the setting and Tandem's work change.
    func startWaiting() {
        Publishers.CombineLatest3($phase, $talking, preferences.$wakeWord).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.tend() }.store(in: &watchers)
        // Changing headphones or waking from sleep can stop the sound without a word.
        Timer.publish(every: 15, tolerance: 5, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self else { return }
            if waiting != nil, Date().timeIntervalSince(porchHeard) > 5 { stopWaiting() }
            tend()
        }.store(in: &watchers)
    }

    private func tend() {
        let should: Duty? = talking && isBusy && !ending ? .task : preferences.wakeWord && !talking && !isBusy && phase != .listening ? .wake : nil
        guard should != waiting else { return }
        stopWaiting()
        guard let should else { return }
        waiting = should
        let round = porchRound
        Task {
            let model = preferences.speech.isDownloaded(preferences.speechModel) ? preferences.speechModel : .apple
            guard await porch.authorize(model) else {
                guard should == .wake else { return }
                preferences.wakeWord = false
                preferences.wakeProblem = "Turn on Hear you below first, then switch this on again."
                return
            }
            guard waiting == should, round == porchRound else { return }
            porchEars = Self.freshEars
            porchHeard = Date()
            // Only records. Nothing is turned into text until there's been a phrase.
            do { try porch.start(.parakeet, onText: { _ in }, onSound: { rms, seconds in Task { @MainActor in if round == self.porchRound { self.overhear(rms, seconds, model) } } }) }
            catch { waiting = nil }  // no microphone right now; the timer tries again
        }
    }
    private static var freshEars: EndOfSpeech { var e = EndOfSpeech(); e.pause = 0.6; e.patience = .infinity; return e }

    private func stopWaiting() {
        guard waiting != nil else { return }
        if waiting == .task { level = 0 }
        waiting = nil
        porchRound += 1
        deciphering = 0
        named = .distantPast
        porch.stop()
        porch.forgetEverything()
        porchEars = Self.freshEars
    }

    private func overhear(_ rms: Float, _ seconds: Double, _ model: SpeechModel) {
        guard let duty = waiting else { return }
        porchHeard = Date()
        // Replies read aloud would sound like someone talking to it.
        guard !voice.isSpeaking, Date() > chiming else { porchEars = Self.freshEars; level = 0; return porch.forgetEverything() }
        if duty == .task { follow(rms) }
        let verdict = porchEars.add(rms, seconds: seconds)
        if !porchEars.spoke { return porch.forgetSilence() }
        guard verdict == .finished else { return }
        let phrase = porch.recording(), round = porchRound
        porch.forgetEverything()
        porchEars = Self.freshEars
        // Long talk isn't a request.
        guard phrase.count < 16000 * 20 else { return }
        deciphering += 1
        Task {
            let raw = model == .apple ? await Listener.appleText(phrase) : (try? await preferences.speech.transcriber(model).transcribe(phrase)) ?? ""
            guard waiting == duty, round == porchRound else { return }
            deciphering -= 1
            let text = Transcript.clean(raw)
            if duty == .task { interject(text) } else if let request = WakeWord.request(in: text) { wake(request) }
        }
    }

    // MARK: speaking while it works

    /// Never two tasks at once, since they'd share one mouse and keyboard. What you say stops, corrects or follows the current one.
    private func interject(_ text: String) {
        guard isBusy, !text.isEmpty else { return }
        let what = Interjection.sort(text, stopPhrase: preferences.stopPhrase, nameNeeded: preferences.nameWhileWorking && Date() > named)
        guard what != .ignored else { return }
        named = .distantPast
        lastHeard = Date()
        switch what {
        case .ignored: break
        case .stop: cancelWork()
        case .stopListening:
            ending = true
            showsLastAnswer = true
            tend()
        case .attention:
            named = Date().addingTimeInterval(8)
            chime("Pop")
        case .next(let request):
            queue.append(request)
            status = "Next: \(request)"
        case .correction(let said):
            // Approving something takes a click, never a voice.
            if case .asking = phase, ["yes", "yeah", "yep", "ok", "okay", "sure", "allow", "allow it", "go ahead", "do it"].contains(said.lowercased().trimmingCharacters(in: .punctuationCharacters)) { return }
            correction = correction.map { $0 + ". " + said } ?? said
            status = "Changing that"
            // Nothing more is clicked for the old idea. The AI winds down, then hears the correction.
            toolbox?.end()
            if sending { assistant?.interrupt() }
            reply(false)
        }
    }

    private func chime(_ name: String) {
        chiming = Date().addingTimeInterval(0.35)
        NSSound(named: name)?.play()
    }

    /// If you're in the middle of saying something as the task ends, let you finish.
    private func hearOut() async {
        let limit = Date().addingTimeInterval(5)
        while waiting == .task, porchEars.spoke || deciphering > 0, Date() < limit, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func wake(_ request: String) {
        stopWaiting()
        onWake()
        if request.isEmpty {
            NSSound(named: "Pop")?.play()
            listen()
        } else {
            shrinking?.cancel()
            talking = true
            compact = true
            lastHeard = Date()
            erase()
            submit(request, spoken: true)
        }
    }

    var isBusy: Bool {
        switch phase { case .working, .asking: true; default: false }
    }

    // MARK: listening

    /// Starts voice mode. It keeps going until you click the icon, press Esc, or say "stop" or your own phrase.
    func listen() {
        guard !isBusy, phase != .listening else { return }
        talking = true
        lastHeard = Date()
        erase()
        hear()
    }

    /// Ends voice mode. Anything you were in the middle of saying still counts.
    func stopTalking(finishing: Bool = false) {
        guard talking else { return }
        talking = false
        voice.stopSpeaking(at: .immediate)
        erase()
        if finishing, phase == .listening, hearing == .apple ? !heard.isEmpty : ears.spoke { finishListening() } else { stopListening() }
    }

    /// You asked to stop listening. Voice mode ends and Tandem hides, once you've had time to read any answer.
    private func pauseListening(after answer: String? = nil) {
        stopListening()
        stopTalking()
        phase = .idle
        shrinking?.cancel()
        compact = true
        guard let answer else { return onHide() }
        write(answer)
        shrinking = Task {
            try? await Task.sleep(for: .seconds(readingTime(answer)))
            while !Task.isCancelled, hovering { try? await Task.sleep(for: .milliseconds(400)) }
            // Unless you've opened it or started something else.
            if !Task.isCancelled, compact, !talking, phase == .idle { erase(); onHide() }
        }
    }

    private func hear() {
        guard !isBusy, phase != .listening else { return }
        stopWaiting()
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
        ears.patience = 50
        round += 1
        let round = round
        Task {
            guard await listener.authorize(model) else { if phase == .listening { fail(Listener.Problem.denied(needsSpeech: model == .apple).localizedDescription) }; return }
            guard phase == .listening, round == self.round else { return }
            do {
                try listener.start(model,
                    onText: { t in Task { @MainActor in if round == self.round { self.hear(t) } } },
                    onSound: { rms, seconds in Task { @MainActor in if round == self.round { self.sound(rms, seconds) } } })
                // Apple's recognizer stops by itself after about a minute, so start afresh before that.
                if model == .apple { waitForSilence(50) } else { _ = try? await preferences.speech.transcriber(model) }  // loads while you talk
            } catch { fail(error.localizedDescription) }
        }
    }

    private func fail(_ why: String) { talking = false; erase(); expand(); phase = .failed(why) }

    /// After an answer, or a silence: listen again, unless nobody has said anything for a while.
    private func hearAgain() {
        guard talking, !isBusy else { return }
        guard Date().timeIntervalSince(lastHeard) < Self.patience else { return stopTalking() }
        if phase != .idle { phase = .idle }
        hear()
    }

    // MARK: writing beside the icon

    private func write(_ text: String) {
        wiping?.cancel()
        writingTo = text
        guard pen == nil else { return }
        pen = Task {
            while !Task.isCancelled, written != writingTo {
                written = nextWritten(written, toward: writingTo)
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { pen = nil }
        }
    }
    /// For trying out how an answer looks.
    func showSample(_ text: String) { compact = true; write(text) }
    private func erase() { pen?.cancel(); pen = nil; wiping?.cancel(); writingTo = ""; written = "" }

    /// Leaves the answer up long enough to read, and longer while you point at it.
    private func eraseSoon() {
        wiping?.cancel()
        let answer = writingTo
        wiping = Task {
            try? await Task.sleep(for: .seconds(readingTime(answer) + 5))
            while !Task.isCancelled, hovering || voice.isSpeaking { try? await Task.sleep(for: .milliseconds(400)) }
            if !Task.isCancelled, writingTo == answer { erase() }
        }
    }

    private func hear(_ text: String) {
        guard phase == .listening, !text.isEmpty else { return }
        heard = text
        lastHeard = Date()
        // The stop phrase needs only long enough to be sure you aren't saying more.
        waitForSilence(StopPhrase.matches(text, preferences.stopPhrase) ? 0.35 : 1.1)
    }

    private func sound(_ rms: Float, _ seconds: Double) {
        guard phase == .listening, status.isEmpty else { return }
        follow(rms)
        guard hearing != .apple else { return }
        if !ears.spoke { listener.forgetSilence() }
        switch ears.add(rms, seconds: seconds) {
        case .waiting: break
        case .finished: finishListening()
        case .nobody: stopListening(); hearAgain()
        }
    }

    /// Quick to brighten, slow to fade, so the glow follows your voice without flickering.
    private func follow(_ rms: Float) {
        let now = Double(min(1, max(0, rms - 0.008) * 11))
        level += (now - level) * (now > level ? 0.5 : 0.12)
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
            if !text.isEmpty { submit(text, spoken: true) } else { hearAgain() }
            return
        }
        guard ears.spoke else { stopListening(); return hearAgain() }
        let recording = listener.recording()
        listener.stop()
        level = 0
        status = "Writing that down"
        writing = Task {
            do {
                let text = Transcript.clean(try await preferences.speech.transcriber(hearing).transcribe(recording))
                guard !Task.isCancelled, phase == .listening else { return }
                phase = .idle
                // A cough or a door isn't a request.
                if !text.isEmpty { lastHeard = Date(); submit(text, spoken: true) } else { hearAgain() }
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
        if talking { return carryOn() }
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
    /// In voice mode: leave the answer beside the icon and listen for what's next.
    private func carryOn() {
        switch phase {
        case .done(let text): write(text); eraseSoon()
        case .idle: erase()
        default: return
        }
        lastHeard = Date()
        Task {
            // With replies read aloud, wait, or Tandem would hear itself.
            while voice.isSpeaking { try? await Task.sleep(for: .milliseconds(200)) }
            hearAgain()
        }
    }

    /// The icon opens and closes the bar. In voice mode, it ends voice mode.
    func tapIcon() {
        if talking {
            let working = isBusy
            stopTalking(finishing: true)
            if working { onExpand() }  // it's still going, so show it
        } else if compact { onExpand() } else { shrinking?.cancel(); compact = true }
    }
    func expand() { shrinking?.cancel(); compact = false }

    // MARK: working

    func submit(_ raw: String, spoken: Bool = false) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isBusy, let hands, let toolbox else { return }
        if spoken, StopPhrase.matches(text, preferences.stopPhrase) { return pauseListening() }
        stopListening()
        if !spoken { stopTalking() }
        draft = ""
        ending = false
        queue = []
        answers = []
        if LocalCommand.parse(text) == .stop {
            if !talking { expand() }
            heard = text
            phase = .idle
            stopTalking()
            if spoken { compact = true }
            return
        }
        run(text, hands, toolbox)
    }

    private func run(_ text: String, _ hands: MacHands, _ toolbox: Toolbox) {
        if !talking { expand() }
        heard = text
        steps = 0
        correction = nil
        releaseKeyboard()
        hands.pointer.hide()

        let command = LocalCommand.parse(text)
        switch command {
        case .stop: phase = .idle; settle(); return
        case .newConversation: newConversation(); phase = .done("New conversation."); settle(); return
        default: break
        }
        guard Permission.control.granted else { return needs("Turn on Accessibility for Tandem first.") }

        phase = .working
        work = Task {
            defer { settle() }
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
                toolbox.policy = RiskPolicy(askAboutEverything: preferences.askAboutEverything)
                var request = text, prompt = text, reply = ""
                // Once, and again for each time you correct it.
                repeat {
                    if let said = correction {
                        correction = nil
                        prompt = Interjection.prompt(for: said, during: request)
                        request += ". Then the user added: " + said
                    }
                    do { reply = try await attempt(prompt, hands, toolbox) } catch { if correction == nil || Task.isCancelled { throw error } }
                    try Task.checkCancellation()
                } while correction != nil
                lastUsed = Date()
                phase = .done(reply.isEmpty ? "Done." : reply)
                if preferences.speakReplies { voice.speak(AVSpeechUtterance(string: reply)) }
            } catch {
                if Task.isCancelled || error is CancellationError { phase = .done("Stopped.") } else { fail(friendly(error)) }
            }
        }
    }

    /// Takes a fresh picture and asks the AI. Its tools close again as soon as this ends.
    private func attempt(_ prompt: String, _ hands: MacHands, _ toolbox: Toolbox) async throws -> String {
        status = "Looking"
        hands.begin()
        defer { toolbox.end(); hands.letGo() }
        let picture = try await toolbox.begin()
        try Task.checkCancellation()
        status = "Thinking"
        let assistant = try await assistant(toolbox)
        // You may have spoken up already. Don't send what's out of date.
        if correction != nil { throw CancellationError() }
        requests += 1
        sending = true
        defer { sending = false }
        let reply = try await assistant.send(prompt, jpeg: picture)
        sending = false
        await hearOut()
        return reply
    }

    /// After each request: the next one in line, or show how it went.
    private func settle() {
        // Too late to change it, so it's a request of its own.
        if let c = correction { correction = nil; queue.insert(c, at: 0) }
        if case .failed(let why) = phase {
            if let next = queue.first { phase = .failed(why + " I didn’t start “\(next)”.") }
            queue = []
            answers = []
            ending = false
            return shrinkSoon()
        }
        if !queue.isEmpty, let hands, let toolbox {
            if case .done(let text) = phase { answers.append(text) }
            return run(queue.removeFirst(), hands, toolbox)
        }
        let wasLast = answers.isEmpty
        if case .done(let text) = phase { answers.append(text) }
        if !answers.isEmpty { phase = .done(answers.joined(separator: "\n")) }
        let all = answers.joined(separator: "\n")
        answers = []
        guard ending, talking else { ending = false; return shrinkSoon() }
        // If it did something too, show what. Otherwise the AI's "I've stopped listening" adds nothing.
        let show = showsLastAnswer || steps > 0 || !wasLast
        ending = false
        pauseListening(after: show && !all.isEmpty ? all : nil)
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
        chime("Tink")
        // An unanswered question is a no.
        let expiry = Task { try? await Task.sleep(for: .seconds(180)); if !Task.isCancelled { reply(false) } }
        defer { expiry.cancel() }
        let yes = await withCheckedContinuation { c in
            answer = c
            phase = .asking(what)
        }
        if !Task.isCancelled { phase = .working; if talking { compact = true } }
        return yes
    }

    func reply(_ yes: Bool) { answer?.resume(returning: yes); answer = nil }

    func stop() {
        stopTalking()
        voice.stopSpeaking(at: .immediate)
        stopListening()
        cancelWork()
    }

    /// Drops the current request and anything waiting behind it. In voice mode, Tandem keeps listening.
    private func cancelWork() {
        queue = []
        correction = nil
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
