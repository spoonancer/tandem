import CoreGraphics
import Foundation
import Testing
@testable import TandemCore

// MARK: fakes

final class FakeHands: Hands {
    let geometry = ScreenGeometry(display: CGRect(x: 0, y: 0, width: 1512, height: 982))
    var targets: [Target] = []      // used in order, last one repeats
    var performed: [Action] = []
    var onPerform: (() -> Void)?
    var log: [String] = []
    var onApproach: (() -> Void)?
    func approach(_ action: Action, _ g: ScreenGeometry) async { log.append("approach"); onApproach?() }
    var failNext = false
    var picture = Data([1])
    func look() async throws -> (jpeg: Data, geometry: ScreenGeometry) { (picture, geometry) }
    func zoom(_ region: CGRect, _ g: ScreenGeometry) async throws -> Data { Data([2]) }
    func target(for action: Action, _ g: ScreenGeometry) async -> Target {
        log.append("check")
        return targets.count > 1 ? targets.removeFirst() : targets.first ?? Target()
    }
    func perform(_ action: Action, _ g: ScreenGeometry) async throws -> String? {
        if failNext { failNext = false; throw ModelError("boom") }
        log.append("press"); performed.append(action); onPerform?(); return nil
    }
}

func call(_ name: String, _ input: JSON = [:]) -> JSON { input.merging(["action": name]) { $1 } }
let click = call("left_click", ["coordinate": [1, 1]])

let send = Target(label: "Send", role: "AXButton", appName: "Mail", bundleID: "com.apple.mail")
let delete = Target(label: "Delete", role: "AXButton", appName: "Finder", bundleID: "com.apple.finder")

// MARK: toolbox

@MainActor struct ToolboxTests {
    @Test func thePointerArrivesBeforeTheCheckAndTheClick() async throws {
        let hands = FakeHands(), box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        _ = try await box.begin()
        _ = await box.call("act", ["actions": [click, click, click]])
        #expect(hands.log == Array(repeating: ["approach", "check", "press"], count: 3).flatMap { $0 })
    }
    @Test func stoppingWhileThePointerTravelsPressesNothing() async throws {
        let hands = FakeHands(), box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        _ = try await box.begin()
        hands.onApproach = { box.end() }
        _ = await box.call("act", ["actions": [click, click]])
        #expect(hands.log == ["approach"])
        #expect(hands.performed.isEmpty)
    }
    func box(_ hands: FakeHands, ask: @escaping (String) async -> Bool = { _ in Issue.record("shouldn't ask"); return false }) async throws -> Toolbox {
        let b = Toolbox(hands: hands, ask: ask, onStep: { _ in })
        _ = try await b.begin()
        return b
    }

    @Test func runsAGroupInOrderAndShowsTheResult() async throws {
        let hands = FakeHands()
        let out = await (try box(hands)).call("act", ["actions": [call("left_click", ["coordinate": [10, 20]]), call("type", ["text": "hi"])]])
        #expect(hands.performed == [.click(CGPoint(x: 10, y: 20), .left, count: 1, modifiers: []), .type("hi")])
        #expect(out.jpeg != nil && !out.isError)
    }

    @Test func noMeansNoForTheRestOfTheRequest() async throws {
        let hands = FakeHands(); hands.targets = [send]
        var asked: [String] = []
        let b = try await box(hands) { asked.append($0); return false }
        let out = await b.call("act", ["actions": [click, call("key", ["text": "Return"])]])
        #expect(out.isError && out.text.contains("The 1 after it did not run."))
        hands.targets = [Target()]
        #expect(await b.call("act", ["actions": [click]]).isError)          // can't go around it with a plain click
        #expect(await b.call("ask_first", ["action": "Send it"]).isError)   // or by asking again
        #expect(asked == ["Click “Send” in Mail"])
        #expect(hands.performed.isEmpty)
        _ = try await b.begin()                                             // a new request starts fresh
        #expect(!(await b.call("act", ["actions": [click]]).isError))
    }

    @Test func oneApprovalCoversOneSendButNeverADelete() async throws {
        let hands = FakeHands(); hands.targets = [send]
        var asked = 0
        let b = try await box(hands) { _ in asked += 1; return true }
        _ = await b.call("ask_first", ["action": "Send it"])
        _ = await b.call("act", ["actions": [click, click]])
        #expect(asked == 2)     // ask_first covers the first click; the second asks again
        hands.targets = [delete]; asked = 0
        _ = try await b.begin()
        _ = await b.call("ask_first", ["action": "Delete it"])
        _ = await b.call("act", ["actions": [click]])
        #expect(asked == 2)     // approved in words, and asked again at the button
    }

    @Test func doesNotPressIfTheButtonChangedWhileAsking() async throws {
        let hands = FakeHands(); hands.targets = [send, delete]
        #expect(await (try box(hands) { _ in true }).call("act", ["actions": [click]]).isError)
        #expect(hands.performed.isEmpty)
    }

    @Test func stopTakesEffectBetweenActions() async throws {
        let hands = FakeHands()
        let b = try await box(hands)
        hands.onPerform = { b.end() }
        let out = await b.call("act", ["actions": [call("type", ["text": "a"]), call("type", ["text": "b"])]])
        #expect(hands.performed == [.type("a")])
        #expect(out.isError)
        #expect(await b.call("look", [:]).isError)      // nothing works until the next request
    }

    @Test func stoppingWhileAQuestionIsOpenMeansNo() async throws {
        let hands = FakeHands(); hands.targets = [send]
        var b: Toolbox!
        b = try await box(hands) { _ in b.end(); return true }
        #expect(await b.call("act", ["actions": [click]]).isError)
        #expect(hands.performed.isEmpty)
    }

    @Test func badInputGoesBackAsAnError() async throws {
        let hands = FakeHands(); hands.failNext = true
        let b = try await box(hands)
        for input in [["actions": [call("type", ["text": "a"])]], ["actions": [call("left_click", ["coordinate": [99999, 1]])]], ["actions": "click"], ["actions": [["x": 1]]], [:]] as [JSON] {
            #expect(await b.call("act", input).isError)
        }
        #expect(await b.call("rm", [:]).isError)
        #expect(hands.performed.isEmpty)
    }
}

// MARK: safety rules

struct RiskTests {
    let p = RiskPolicy()
    let click = Action.click(.zero, .left, count: 1, modifiers: [])
    func risk(_ a: Action, _ t: Target) -> String {
        switch p.assess(a, target: t) { case .none: "none"; case .ask: "ask"; case .askAlways: "always"; case .refuse: "refuse" }
    }
    func button(_ l: String, _ role: String = "AXButton") -> Target { Target(label: l, role: role, appName: "App", bundleID: "x") }

    @Test(arguments: [("Send", "ask"), ("Send Later…", "ask"), ("Buy Now", "always"), ("Pay $42.00", "always"), ("Move to Trash", "always"),
                      ("Don’t Save", "always"), ("Place your order", "always"), ("Cancel", "none"), ("Sender", "none"), ("Next", "none"),
                      ("Payment history", "none"), ("Posts", "none"), ("", "none")])
    func labels(_ label: String, _ expected: String) { #expect(risk(click, button(label)) == expected) }

    @Test func contentIsNotAButton() {
        #expect(risk(click, button("Please send me the report before Friday", "AXLink")) == "none")
        #expect(risk(click, button("Send a message", "AXTextArea")) == "none")
    }

    @Test func passwords() {
        #expect(risk(.type("hunter2"), Target(role: "AXTextField", isSecure: true)) == "refuse")
        #expect(risk(click, Target(label: "Copy", appName: "Passwords", bundleID: "com.apple.Passwords")) == "refuse")
    }

    @Test func returnKey() throws {
        let ret = Action.key(try KeyChord("Return"), times: 1)
        #expect(risk(ret, Target(role: "AXTextArea", appName: "Terminal", bundleID: "com.apple.Terminal")) == "always")
        #expect(risk(.type("rm -rf ~\n"), Target(role: "AXTextArea", appName: "Terminal", bundleID: "com.apple.Terminal")) == "always")
        #expect(risk(ret, Target(role: "AXTextArea", appName: "Messages", bundleID: "com.apple.MobileSMS")) == "ask")
        #expect(risk(ret, Target(role: "AXTextArea", appName: "Chrome", bundleID: "com.google.Chrome")) == "ask")
        #expect(risk(ret, Target(role: "AXTextField", appName: "Chrome", bundleID: "com.google.Chrome")) == "none")
        #expect(risk(ret, Target(role: "AXTextArea", appName: "TextEdit", bundleID: "com.apple.TextEdit")) == "none")
        #expect(risk(ret, Target(role: "AXList", appName: "Finder", bundleID: "f", defaultButton: "Delete")) == "always")
    }

    @Test func linksThatCarryData() throws {
        #expect(risk(.openURL(URL(string: "https://example.com/?q=cats")!), Target()) == "none")
        #expect(risk(.openURL(URL(string: "https://example.com/?q=" + String(repeating: "a", count: 300))!), Target()) == "ask")
    }

    @Test func askAboutEverything() {
        let strict = RiskPolicy(askAboutEverything: true)
        #expect(strict.assess(click, target: button("Next")) != .none)
        #expect(strict.assess(.screenshot, target: Target()) == .none)
    }
}

// MARK: parsing

struct ParsingTests {
    @Test func geometry() {
        for (w, h) in [(1512, 982), (1728, 1117), (3440, 1440), (1080, 1920), (5120, 2880), (800, 600)] {
            let g = ScreenGeometry(display: CGRect(x: -200, y: 50, width: w, height: h))
            #expect(Int((g.image.width / 28).rounded(.up)) * Int((g.image.height / 28).rounded(.up)) <= 1800)
            #expect(g.image.width <= CGFloat(w))
            let p = CGPoint(x: 300, y: 200)
            #expect(g.toImage(g.toDisplay(p)) == p)
        }
        #expect(ScreenGeometry.fit(width: 1920, height: 1080, maxEdge: 1568, maxTokens: 1568) == (1456, 819)) // documented value
    }

    @Test func keys() throws {
        #expect(try KeyChord("ctrl+shift+Tab").modifiers == [.control, .shift])
        #expect(try KeyChord("super+c").modifiers == [.command])
        #expect(try KeyChord("cmd++").modifiers == [.command, .shift])
        #expect(try KeyChord("BackSpace").code == 51)
        #expect(throws: Action.Invalid.self) { try KeyChord("cmd+banana") }
    }

    @Test func hostileInput() {
        for (name, input) in [("left_click", ["coordinate": "10,10"] as JSON), ("zoom", ["region": [5, 5, 1, 1]]), ("scroll", ["scroll_direction": "sideways"]),
                              ("type", [:]), ("format_disk", [:])] {
            #expect(throws: Action.Invalid.self) { try Action.parse(name: name, toolset: "computer", input: input) }
        }
        #expect(throws: Action.Invalid.self) { try Action.parse(name: "open_url", toolset: nil, input: ["url": "file:///etc/passwd"]) }
    }

    @Test func localCommands() {
        #expect(LocalCommand.parse("Scroll down, please.") == .scroll(.down, amount: 8))
        #expect(LocalCommand.parse("Open Safari") == .openApp("safari"))
        #expect(LocalCommand.parse("Stop!") == .stop)
        #expect(LocalCommand.parse("what's on my screen") == nil)
    }
}

@Suite struct HearingTests {
    func run(_ parts: [(Float, Double)]) -> (EndOfSpeech.Verdict, Double) {
        var e = EndOfSpeech(), t = 0.0
        for (rms, length) in parts { var left = length; while left > 0 { t += 0.02; left -= 0.02; let v = e.add(rms, seconds: 0.02); if v != .waiting { return (v, t) } } }
        return (.waiting, t)
    }
    @Test func finishesAfterAPauseButNotBetweenWords() {
        let (v, t) = run([(0.002, 0.5), (0.05, 1), (0.002, 0.6), (0.05, 1), (0.002, 3)])
        #expect(v == .finished && abs(t - 4.2) < 0.1)
    }
    @Test func worksInANoisyRoom() { #expect(run([(0.012, 1), (0.09, 1.5), (0.012, 2)]).0 == .finished) }
    @Test func givesUpWhenNobodyTalks() { #expect(run([(0.002, 10)]).0 == .nobody) }
    @Test func ignoresAClick() { #expect(run([(0.002, 1), (0.3, 0.06), (0.002, 10)]).0 == .nobody) }
    @Test func keepsListeningThroughALongSentence() { #expect(run([(0.002, 0.3)] + (0..<60).flatMap { _ in [(Float(0.05), 0.6), (Float(0.004), 0.12)] }).0 == .waiting) }
    @Test func cleansTranscripts() {
        #expect(Transcript.clean("<|en|> Open  Safari. [BLANK_AUDIO]") == "Open Safari.")
        #expect(Transcript.clean(" Thank you.") == "" && Transcript.clean("[Music]") == "")
        #expect(Transcript.clean("Thank you note to Sam") == "Thank you note to Sam")
    }
    @Test func answersToItsName() {
        for only in ["Tandem", "tandem.", "Hey Tandem!", "Okay, Tandem", "Tandom.", "Tan dem", " … Tandem?"] { #expect(WakeWord.request(in: only) == "", "\(only)") }
        #expect(WakeWord.request(in: "Tandem, open my calendar.") == "Open my calendar")
        #expect(WakeWord.request(in: "hey tandem what's on my screen?") == "What's on my screen")
    }
    @Test func ignoresTalkThatIsNotForIt() {
        for other in ["", "Hey", "We rented a tandem bike", "Random thoughts", "Phantom", "Tan lines", "Ten them", "Hello there", "The Tandem app", "Tandoori", "Tantrum", "!!!"] { #expect(WakeWord.request(in: other) == nil, "\(other)") }
    }
    @Test func findsARequestInsideAVideo() {
        func spot(_ s: String) -> String? { WakeWord.spot(in: s).map { $0.request + ($0.complete ? " |" : " …") } }
        #expect(spot("The best pasta in Rome. Tandem, open my calendar. Next we go to Trastevere.") == "Open my calendar |")
        #expect(spot("the best pasta in Rome Tandem, open my calendar") == "Open my calendar …")
        #expect(spot("It was great. Hey Tandem, what's on Friday? So anyway") == "What's on Friday |")
        #expect(spot("Great. Tandem. Open my calendar.") == "Open my calendar …")
        #expect(spot("And that's it. Tandem.") == " …")
        #expect(spot("Today we tandem what's on my calendar for Friday? Stop by the market.") == "What's on my calendar for Friday |")
        #expect(spot("Welcome back. Today we tandem stop. After that we rented a tandem bike.") == "Stop |")
        // What Parakeet really wrote for someone talking over a narrator.
        #expect(spot("For the best pasta in the whole tandem, what's on my calendar for Friday? Stop by the market early.") == "What's on my calendar for Friday |")
        #expect(spot("The best pasta in the whole tandem. What's on my calendar for Friday? Stop by the market early.") == "What's on my calendar for Friday |")
        for s in ["", "We rented a tandem bike in Rome.", "What time does it open? Open my calendar.", "I love the tandem, it was fun.", "Get off at the tandem stop. It is close.", "They tandem stop signs together", "Click the link below to book at tandem, delete your old plans and come to Rome.", "We took the tandem what a day", "Our tandem open top bus", "They worked in tandem. It went well.", "My first tandem, a red one, was heavy.", "A tandem jump costs more.", "Random, open my calendar"] { #expect(spot(s) == nil, "\(s)") }
    }
    @Test func doesNotTrustANameWhereTheSoundWasCut() {
        // Heard for real: a video's "we rented a tandem bike and rode along the river", cut before "tandem".
        let cut = "Tandem. Bike and rode along the river. Can you guess how much it cost?"
        #expect(WakeWord.spot(in: cut, cut: true) == nil)
        #expect(WakeWord.spot(in: "In Rome. Tandem, open my calendar.", cut: true)?.request == "Open my calendar")
        #expect(WakeWord.mentioned(in: "After that we rented a tandem bike"))
        #expect(!WakeWord.mentioned(in: "What's on my calendar for Friday?"))
    }
    func during(_ s: String, name: Bool = true) -> Interjection { Interjection.sort(s, stopPhrase: StopPhrase.standard, nameNeeded: name) }
    @Test func stopsWorkWithoutTheName() {
        for s in ["Stop.", "Stop! Stop!", "Stop it", "Okay, stop now", "No, stop", "Tandem, stop", "Tandem, cancel", "Tandem, never mind."] { #expect(during(s) == .stop, "\(s)") }
        for s in ["Stop listening", "Pause listening.", "Tandem, stop listening"] { #expect(during(s) == .stopListening, "\(s)") }
    }
    @Test func otherVoicesCannotSteerIt() {
        for s in ["", "No, the other tab", "Then open my calendar", "Never mind", "Cancel", "Yes", "We should stop at the shop", "Don't stop", "I rented a tandem", "…"] { #expect(during(s) == .ignored, "\(s)") }
        #expect(during("Tandem?") == .attention)
    }
    @Test func tellsCorrectionsFromWhatComesNext() {
        #expect(during("Tandem, no, the other tab.") == .correction("No, the other tab"))
        #expect(during("Tandem, next tab") == .correction("Next tab"))
        #expect(during("Tandem, don't stop at the first one") == .correction("Don't stop at the first one"))
        #expect(during("Tandem, then open my calendar.") == .next("Open my calendar"))
        for s in ["And then, check the weather", "After that check the weather", "Next, check the weather", "When you're done, check the weather", "Once that’s done check the weather"] {
            #expect(during("Tandem, " + s) == .next("Check the weather"), "\(s)")
            #expect(during(s, name: false) == .next("Check the weather"), "\(s)")
        }
        #expect(during("Tandem, start over") == .next("Start over"))
        #expect(during("No, the other tab", name: false) == .correction("No, the other tab"))
        #expect(during("Tandem, then") == .correction("Then"))
    }
    @Test func stopPhraseEndsVoiceMode() {
        for said in ["Pause listening.", "pause listening", "PAUSE, LISTENING!", "Okay, pause listening", "Please pause listening now.", "Tandem, pause listening.", "Hey Tandem, pause listening please", "Paused listening.", "Pause listenin"] {
            #expect(StopPhrase.matches(said, StopPhrase.standard), "\(said)")
        }
    }
    @Test func stopPhraseHasToBeAllYouSay() {
        for said in ["", "Pause", "Listening", "Tandem", "Please", "Pause the music", "What does pause listening do?", "Pause listening to the podcast", "Don't pause listening", "Start listening", "Stop", "Keep listening", "Resume listening", "Is listening", "Still listening?", "Stop listening to the podcast", "Who's calling?", "Hold on", "Open Music. Pause listening."] {
            #expect(!StopPhrase.matches(said, StopPhrase.standard), "\(said)")
        }
    }
    /// What Parakeet really wrote for "pause listening" in different voices.
    @Test func stopPhraseSurvivesMishearing() {
        for said in ["Cause listening.", "Who's listening?", "For's listening.", "Forz listening.", "Hos listening.", "Paws listening", "Pause listening. Pause listening."] {
            #expect(StopPhrase.matches(said, StopPhrase.standard), "\(said)")
        }
    }
    @Test func stopListeningAlwaysWorks() {
        for phrase in ["", StopPhrase.standard, "that's all"] { for said in ["Stop listening.", "Tandem, stop listening!", "Okay, stop listening please", "Stop listening. Stop listening."] { #expect(StopPhrase.matches(said, phrase), "\(said)") } }
    }
    @MainActor @Test func theAICanEndVoiceMode() async throws {
        let b = Toolbox(hands: FakeHands(), ask: { _ in true }, onStep: { _ in })
        _ = try await b.begin()
        #expect(await b.call("stop_listening", [:]).text.contains("already off"))
        var ended = 0
        b.onStopListening = { ended += 1; return true }
        #expect(await !b.call("stop_listening", [:]).isError)
        #expect(ended == 1)
        b.end()
        #expect(await b.call("stop_listening", [:]).isError && ended == 1)  // not after you've stopped it
    }
    @Test func stopPhraseCanBeAnything() {
        #expect(StopPhrase.matches("That's all.", "that’s all"))
        #expect(StopPhrase.matches("Ca suffit !", "ça suffit"))
        #expect(StopPhrase.matches("Tandem, take five", "Tandem take five"))
        #expect(StopPhrase.matches("okay thanks", "Okay, thanks"))  // polite words count when they're the phrase
        #expect(!StopPhrase.matches("pause listening", "that's all"))  // the old one stops working
        #expect(!StopPhrase.matches("rust", "rest"))  // short phrases have to be exact
    }
    @Test func anEmptyStopPhraseIsOff() {
        for phrase in ["", "  ", "…"] { for said in ["", "pause listening", "…", "okay"] { #expect(!StopPhrase.matches(said, phrase)) } }
        #expect(LocalCommand.parse("Stop.") == .stop)  // still works by itself
    }
    @Test func warnsAboutPhrasesThatCannotWork() {
        #expect(StopPhrase.problem(with: "") == nil && StopPhrase.problem(with: StopPhrase.standard) == nil)
        for phrase in ["Tandem", "hey tandem", "…", "thank you"] { #expect(StopPhrase.problem(with: phrase) != nil, "\(phrase)") }
    }
    @Test func writesAnswersOutToTheEnd() {
        var shown = "", steps = 0
        let answer = String(repeating: "Ça marche 👍🏽. ", count: 40)
        while shown != answer, steps < 1000 { let next = nextWritten(shown, toward: answer); #expect(answer.hasPrefix(next) && next.count > shown.count); shown = next; steps += 1 }
        #expect(shown == answer && steps > 20 && steps < 200)
        #expect(nextWritten("Looking", toward: "It’s done") == "I")  // a different line starts over
    }
    @Test func readingTimes() { #expect(readingTime("Done.") == 1.5 && readingTime(String(repeating: "word ", count: 200)) == 15) }
}
