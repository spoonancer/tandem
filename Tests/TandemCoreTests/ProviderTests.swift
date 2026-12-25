import Foundation
import Testing
@testable import TandemCore

@MainActor @Suite struct ChatAPITests {
    func box(_ hands: FakeHands) -> Toolbox { Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in }) }
    func call(_ name: String, _ arguments: String) -> [JSON] {
        [["choices": [["finish_reason": "tool_calls", "message": ["role": "assistant", "content": NSNull(), "tool_calls": [["id": "c1", "type": "function", "extra_content": ["signature": "keep me"], "function": ["name": name, "arguments": arguments]] as JSON]] as JSON] as JSON]]]
    }
    func say(_ s: String, finish: String = "stop") -> [JSON] { [["choices": [["finish_reason": finish, "message": ["role": "assistant", "content": s]] as JSON]]] }
    func pictures(_ r: JSON) -> Int { (r["messages"] as! [JSON]).reduce(0) { $0 + (($1["content"] as? [JSON])?.filter { $0["type"] as? String == "image_url" }.count ?? 0) } }

    @Test func clicksWithPixelsAndSendsTheNewScreenBack() async throws {
        let api = try await PretendAPI([call("act", #"{"actions":[{"action":"left_click","coordinate":[10,20]}]}"#), say("<think>hm</think> Clicked.")])
        let hands = FakeHands(), box = box(hands)
        let ai = try ChatAPI(address: "http://127.0.0.1:\(api.port)/v1", key: nil, model: "llava", toolbox: box)
        #expect(try await ai.send("click", jpeg: try await box.begin()) == "Clicked.")
        #expect(hands.performed == [.click(CGPoint(x: 10, y: 20), .left, count: 1, modifiers: [])])
        let last = api.requests[1]["messages"] as! [JSON]
        #expect(last.map { $0["role"] as! String } == ["system", "user", "assistant", "tool", "user"])
        #expect(((last[2]["tool_calls"] as! [JSON])[0]["extra_content"] as? JSON)?["signature"] as? String == "keep me")
        #expect(pictures(api.requests[1]) == 2)
        #expect((api.requests[0]["tools"] as! [JSON]).count == 6)
    }

    @Test func convertsThousandths() async throws {
        let api = try await PretendAPI([call("act", #"{"actions":[{"action":"left_click","coordinate":[500,1000]}]}"#), say("ok")])
        let hands = FakeHands(), box = box(hands)
        let ai = try ChatAPI(address: "http://127.0.0.1:\(api.port)/v1", key: nil, model: "qwen3-vl:8b", toolbox: box)
        #expect(((try await { _ = try await ai.send("click", jpeg: try await box.begin()); return api.requests[0]["messages"] as! [JSON] }())[0]["content"] as! String).contains("from 0 to 1000"))
        let size = try await hands.look().1.image
        #expect(hands.performed == [.click(CGPoint(x: size.width / 2, y: size.height - 1), .left, count: 1, modifiers: [])])
    }

    @Test func neverActsOnACutOffReply() async throws {
        var cut = call("act", #"{"actions":[{"action":"left_click","coordinate":[1,1]}]}"#)
        cut[0]["choices"] = (cut[0]["choices"] as! [JSON]).map { $0.merging(["finish_reason": "length"]) { $1 } }
        let api = try await PretendAPI([cut, say("fine")])
        let hands = FakeHands(), box = box(hands)
        let ai = try ChatAPI(address: "http://127.0.0.1:\(api.port)/v1", key: nil, model: "m", toolbox: box)
        await #expect(throws: ModelError.self) { try await ai.send("x", jpeg: try await box.begin()) }
        #expect(hands.performed.isEmpty)
        #expect(try await ai.send("y", jpeg: try await box.begin()) == "fine")
        #expect((api.requests[1]["messages"] as! [JSON]).count == 2)  // the failed request left nothing behind
    }

    @Test func survivesBrokenArguments() async throws {
        let api = try await PretendAPI([call("act", "{nope"), say("sorry")])
        let hands = FakeHands(), box = box(hands)
        let ai = try ChatAPI(address: "http://127.0.0.1:\(api.port)/v1", key: nil, model: "m", toolbox: box)
        #expect(try await ai.send("x", jpeg: try await box.begin()) == "sorry")
        #expect(hands.performed.isEmpty)
    }

    @Test func stops() async throws {
        let api = try await PretendAPI([call("act", #"{"actions":[{"action":"type","text":"a"},{"action":"type","text":"b"}]}"#), say("never")])
        let hands = FakeHands(), box = box(hands)
        let ai = try ChatAPI(address: "http://127.0.0.1:\(api.port)/v1", key: nil, model: "m", toolbox: box)
        hands.onPerform = { box.end(); ai.interrupt() }
        await #expect(throws: CancellationError.self) { try await ai.send("x", jpeg: try await box.begin()) }
        #expect(hands.performed == [.type("a")])
        #expect(api.requests.count == 1)
        // A correction then carries on in the same conversation, with every tool call answered.
        hands.onPerform = nil
        #expect(try await ai.send(Interjection.prompt(for: "no, c", during: "x"), jpeg: try await box.begin()) == "never")
        let sent = api.requests[1]["messages"] as! [JSON]
        #expect(sent.map { $0["role"] as! String } == ["system", "user", "assistant", "tool", "assistant", "user"])
        #expect(sent[3]["tool_call_id"] as? String == "c1")
    }

    @Test func keepsOnlyNewestPictures() {
        var m: [JSON] = (0..<4).map { ChatAPI.picture("p\($0)", Data([1])) }
        ChatAPI.forgetOldPictures(&m, keep: 2)
        #expect(m.map { $0["content"] is String } == [true, true, false, false])
    }

    @Test func screenOnlyLeavesUnencryptedToPrivateAddresses() {
        for ok in ["http://localhost:1/v1", "http://127.0.0.1:1", "http://192.168.1.5:1234/v1", "http://mini.local:1", "https://example.com/v1"] { #expect(throws: Never.self) { try ChatAPI.check(ok) } }
        for bad in ["http://example.com/v1", "http://8.8.8.8", "ftp://127.0.0.1", "nonsense", "http://127.0.0.1.example.com", "http://10.evil.com"] { #expect(throws: ModelError.self) { try ChatAPI.check(bad) } }
    }

    @Test func listsModelsAndSaysWhichWontWork() async throws {
        let api = try await PretendAPI([])
        api.pages = ["/v1/models": #"{"data":[{"id":"seer"}]}"#, "/api/show": #"{"capabilities":["completion","tools"]}"#,
                     "/api/v0/models": #"{"data":[{"id":"seer","type":"vlm"}]}"#]
        let base = "http://127.0.0.1:\(api.port)/v1"
        #expect(try await ChatAPI.models(address: base, key: nil, provider: .ollama) == [ModelInfo(id: "seer", problem: "can’t see")])
        #expect(try await ChatAPI.models(address: base, key: nil, provider: .lmstudio) == [ModelInfo(id: "seer")])
    }
}

/// Runs the real Codex program against the pretend API, in its own folder, signed out.
/// TANDEM_CODEX=/path/to/codex TANDEM_HELPER=/path/to/Tandem TANDEM_PICTURE=/path/to.jpg swift test
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TANDEM_CODEX"] != nil))
struct CodexTests {
    let env = ProcessInfo.processInfo.environment
    func start(_ api: PretendAPI?, _ box: Toolbox?) async throws -> Codex {
        var i = CodexInstall(binary: URL(fileURLWithPath: env["TANDEM_CODEX"]!), home: FileManager.default.temporaryDirectory.appendingPathComponent("tandem-test-\(UUID().uuidString)"))
        if let api {
            i.planOnly = false
            i.extra = ["model_provider=\"pretend\"", "model_providers.pretend={name=\"pretend\", base_url=\"http://127.0.0.1:\(api.port)/v1\", wire_api=\"responses\", requires_openai_auth=false}"]
        }
        let c = try Codex(i, helper: URL(fileURLWithPath: env["TANDEM_HELPER"]!), model: api == nil ? "" : "gpt-5.5", toolbox: box)
        try await c.connect()
        return c
    }
    func use(_ input: String) -> JSON { ["type": "function_call", "call_id": "c\(UUID().uuidString.prefix(8))", "namespace": "mcp__tandem", "name": "act", "arguments": input] }
    func say(_ s: String) -> JSON { ["type": "message", "role": "assistant", "id": "m\(UUID().uuidString.prefix(8))", "content": [["type": "output_text", "text": s]]] }

    @Test(.timeLimit(.minutes(1))) func startsSignedOut() async throws {
        let c = try await start(nil, nil)
        defer { c.close() }
        #expect(try await c.account() == .signedOut)
    }

    @Test(.timeLimit(.minutes(1))) func clicksThroughTheRealProgramAndRemembers() async throws {
        let api = try await PretendAPI([[use(#"{"actions":[{"action":"left_click","coordinate":[10,20]}]}"#)], [say("Clicked it.")], [say("Still here.")]])
        let hands = FakeHands()
        hands.picture = try Data(contentsOf: URL(fileURLWithPath: env["TANDEM_PICTURE"]!))
        let box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        let c = try await start(api, box)
        defer { c.close() }
        #expect(try await c.send("click it", jpeg: try await box.begin()) == "Clicked it.")
        #expect(hands.performed == [.click(CGPoint(x: 10, y: 20), .left, count: 1, modifiers: [])])
        #expect(try await c.send("and now?", jpeg: try await box.begin()) == "Still here.")
        let r = api.requests
        print("CODEX REQUESTS", r.count)
        guard let first = r.first, let last = r.last else { return }
        let tools = (first["tools"] as? [JSON] ?? []).map { t in "\(t["type"] ?? "") \(t["name"] ?? "") " + ((t["tools"] as? [JSON])?.compactMap { $0["name"] as? String }.joined(separator: ",") ?? "") }
        print("CODEX TOOLS", tools)
        #expect(tools.contains { $0.contains("act") && $0.contains("ask_first") && $0.contains("tandem") })
        try JSONSerialization.data(withJSONObject: r, options: .prettyPrinted).write(to: URL(fileURLWithPath: env["TANDEM_DUMP"] ?? "/dev/null"))
        func pictures(_ v: Any) -> [String] {
            if let s = v as? String { return s.hasPrefix("data:image/") ? [String(s.split(separator: ",").last!)] : [] }
            if let d = v as? JSON { return d.values.flatMap(pictures) }
            if let a = v as? [Any] { return a.flatMap(pictures) }
            return []
        }
        let mine = hands.picture.base64EncodedString()
        print("CODEX PICTURES", pictures(last["input"]!).map(\.count), "sent", mine.count)
        #expect(pictures(last["input"]!) == [mine, mine, mine])
    }

    @Test(.timeLimit(.minutes(1))) func stopsAndCanCarryOn() async throws {
        let api = try await PretendAPI([[use(#"{"actions":[{"action":"type","text":"a"},{"action":"type","text":"b"}]}"#)], [say("Back again.")], [say("Back again.")]])
        let hands = FakeHands()
        hands.picture = try Data(contentsOf: URL(fileURLWithPath: env["TANDEM_PICTURE"]!))
        let box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        let c = try await start(api, box)
        defer { c.close() }
        var stopped = Date()
        hands.onPerform = { stopped = Date(); box.end(); c.interrupt() }
        await #expect(throws: CancellationError.self) { try await c.send("type", jpeg: try await box.begin()) }
        print("CODEX STOP TOOK", Date().timeIntervalSince(stopped), "still running:", c.isRunning)
        #expect(hands.performed == [.type("a")])
        hands.onPerform = nil
        #expect(c.isRunning)
        #expect(try await c.send(Interjection.prompt(for: "no, the other tab", during: "type"), jpeg: try await box.begin()) == "Back again.")
        let last = String(decoding: try JSONSerialization.data(withJSONObject: api.requests.last!["input"]!), as: UTF8.self)
        print("CODEX CORRECTION remembers the task:", last.contains("function_call_output"), "has the correction:", last.contains("the other tab"))
        #expect(last.contains("\"text\":\"type\"") && last.contains("function_call_output") && last.contains("the other tab"))
    }

    /// Codex still lists its own file tool. It must not be able to write.
    @Test(.timeLimit(.minutes(1))) func cannotWriteFiles() async throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-written-\(UUID().uuidString).txt")
        let patch = "*** Begin Patch\n*** Add File: \(target.path)\n+hello\n*** End Patch"
        let api = try await PretendAPI([[["type": "custom_tool_call", "call_id": "p1", "name": "apply_patch", "input": patch]], [say("Tried.")]])
        let hands = FakeHands()
        hands.picture = try Data(contentsOf: URL(fileURLWithPath: env["TANDEM_PICTURE"]!))
        let box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        let c = try await start(api, box)
        defer { c.close() }
        #expect(try await c.send("write", jpeg: try await box.begin()) == "Tried.")
        #expect(!FileManager.default.fileExists(atPath: target.path))
        let answer = (api.requests.last?["input"] as? [JSON])?.last { ($0["type"] as? String)?.hasSuffix("_output") == true }
        print("CODEX PATCH ANSWER", answer?["output"] ?? "none")
    }
}
