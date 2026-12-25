import Foundation
import Network
import Testing
@testable import TandemCore

/// A tiny HTTP server on this Mac that plays the part of the Claude API.
final class PretendAPI: @unchecked Sendable {
    let listener: NWListener
    private let queue = DispatchQueue(label: "pretend")
    private var bodies: [JSON] = []
    private var script: [[JSON]]
    /// Fixed answers by path.
    var pages: [String: String] = [:]
    var requests: [JSON] { queue.sync { bodies } }
    var port: UInt16 { listener.port!.rawValue }

    /// Each entry is the content of one reply, in order.
    init(_ script: [[JSON]]) async throws {
        self.script = script
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.read(c, Data()) }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { c.resume() } }
            listener.start(queue: queue)
        }
        listener.stateUpdateHandler = nil
    }

    private func read(_ c: NWConnection, _ so: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, _ in
            let all = so + (data ?? Data())
            if let split = all.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: all[..<split.lowerBound], as: UTF8.self)
                let length = head.lowercased().split(separator: "\r\n").first { $0.hasPrefix("content-length:") }.flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if all.count - split.upperBound >= length { return self.reply(c, head, Data(all[split.upperBound...])) }
            }
            if !done { self.read(c, all) }
        }
    }

    private func reply(_ c: NWConnection, _ head: String, _ body: Data) {
        var type = "application/json", out = "{}"
        let j = (try? JSONSerialization.jsonObject(with: body) as? JSON) ?? [:]
        if head.hasPrefix("POST /v1/messages"), !head.contains("count_tokens"), j["stream"] as? Bool == true {
            bodies.append(j)
            let blocks = script.isEmpty ? [["type": "text", "text": "Out of script."]] : script.removeFirst()
            type = "text/event-stream"
            out = Self.events(blocks, model: j["model"] as? String ?? "")
        } else if head.hasPrefix("POST"), head.contains("/chat/completions ") {
            bodies.append(j)
            if !script.isEmpty { out = String(decoding: try! JSONSerialization.data(withJSONObject: script.removeFirst()[0]), as: UTF8.self) }
        } else if head.hasPrefix("POST"), head.contains("/responses ") {
            bodies.append(j)
            type = "text/event-stream"
            let items = script.isEmpty ? [] : script.removeFirst()
            let list: [JSON] = [["type": "response.created", "response": ["id": "r"]]] + items.map { ["type": "response.output_item.done", "item": $0] }
                + [["type": "response.completed", "response": ["id": "r", "usage": ["input_tokens": 1, "output_tokens": 1, "total_tokens": 2]] as JSON]]
            out = list.map { "event: \($0["type"]!)\ndata: \(String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self))\n\n" }.joined()
        } else if let page = pages.first(where: { head.contains(" \($0.key) ") }) { out = page.value }
        let raw = Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(out.utf8.count)\r\nConnection: close\r\n\r\n\(out)".utf8)
        c.send(content: raw, completion: .contentProcessed { _ in c.cancel() })
    }

    static func events(_ blocks: [JSON], model: String) -> String {
        var list: [JSON] = [["type": "message_start", "message": ["id": "msg_\(UUID().uuidString)", "type": "message", "role": "assistant", "model": model, "content": [], "stop_reason": NSNull(), "usage": ["input_tokens": 1, "output_tokens": 1]] as JSON]]
        var tools = false
        for (i, b) in blocks.enumerated() {
            var start = b, delta: JSON
            if b["type"] as? String == "tool_use" {
                tools = true
                start["input"] = JSON()
                delta = ["type": "input_json_delta", "partial_json": String(decoding: try! JSONSerialization.data(withJSONObject: b["input"]!), as: UTF8.self)]
            } else { start["text"] = ""; delta = ["type": "text_delta", "text": b["text"]!] }
            list += [["type": "content_block_start", "index": i, "content_block": start], ["type": "content_block_delta", "index": i, "delta": delta], ["type": "content_block_stop", "index": i]]
        }
        list += [["type": "message_delta", "delta": ["stop_reason": tools ? "tool_use" : "end_turn"], "usage": ["output_tokens": 5]], ["type": "message_stop"]]
        return list.map { "event: \($0["type"]!)\ndata: \(String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self))\n\n" }.joined()
    }
}

/// Runs the real Claude Code program against the pretend API. No account, no plan usage, no network.
/// TANDEM_CLAUDE=/path/to/claude TANDEM_HELPER=/path/to/Tandem swift test
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TANDEM_CLAUDE"] != nil))
struct ClaudeCodeTests {
    let env = ProcessInfo.processInfo.environment
    func start(_ api: PretendAPI, _ box: Toolbox, allowAPIKey: Bool = true) throws -> ClaudeCode {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-test-\(UUID().uuidString)")
        let install = ClaudeInstall(binary: URL(fileURLWithPath: env["TANDEM_CLAUDE"]!), home: home, extra: [
            "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(api.port)", "ANTHROPIC_API_KEY": "pretend", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"])
        return try ClaudeCode(install, helper: URL(fileURLWithPath: env["TANDEM_HELPER"]!), model: ClaudeModel.opus.rawValue, effort: .low, toolbox: box, allowAPIKey: allowAPIKey, onText: { _ in })
    }
    func use(_ tool: String, _ input: JSON) -> JSON { ["type": "tool_use", "id": "toolu_\(UUID().uuidString.prefix(12))", "name": "mcp__tandem__\(tool)", "input": input] }

    @Test(.timeLimit(.minutes(1))) func clicksThroughTheRealProgramAndRemembers() async throws {
        let api = try await PretendAPI([[use("act", ["actions": [["action": "left_click", "coordinate": [10, 20]]]])], [["type": "text", "text": "Clicked it."]], [["type": "text", "text": "Still here."]]])
        let hands = FakeHands()
        hands.picture = try Data(contentsOf: URL(fileURLWithPath: env["TANDEM_PICTURE"]!))
        let box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        let claude = try start(api, box)
        defer { claude.close() }
        #expect(try await claude.send("click it", jpeg: try await box.begin()) == "Clicked it.")
        #expect(hands.performed == [.click(CGPoint(x: 10, y: 20), .left, count: 1, modifiers: [])])
        #expect(try await claude.send("and now?", jpeg: try await box.begin()) == "Still here.")

        let r = api.requests
        #expect(r.count == 3)
        // Only Tandem's tools are on offer.
        let names = Set((r[0]["tools"] as? [JSON] ?? []).compactMap { $0["name"] as? String })
        print("TOOLS", names.sorted())
        #expect(names == Set(["look", "zoom", "act", "point_at", "stop_listening", "ask_first"].map { "mcp__tandem__" + $0 }))
        // Pictures have to arrive untouched, or every click would land in the wrong place.
        func pictures(_ v: Any) -> [String] {
            if let d = v as? JSON { if d["type"] as? String == "base64", let s = d["data"] as? String { return [s] }; return d.values.flatMap(pictures) }
            if let a = v as? [Any] { return a.flatMap(pictures) }
            return []
        }
        let mine = hands.picture.base64EncodedString()
        print("PICTURES", pictures(r[2]["messages"]!).map(\.count), "sent", mine.count)
        #expect(pictures(r[2]["messages"]!) == [mine, mine, mine])
    }

    @Test(.timeLimit(.minutes(1))) func refusesAKeyUnlessAllowed() async throws {
        let api = try await PretendAPI([[["type": "text", "text": "This would have cost money."]]])
        let hands = FakeHands()
        hands.picture = try Data(contentsOf: URL(fileURLWithPath: env["TANDEM_PICTURE"]!))
        let box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        let claude = try start(api, box, allowAPIKey: false)
        defer { claude.close() }
        await #expect(throws: ModelError.self) { try await claude.send("hello", jpeg: try await box.begin()) }
        try await Task.sleep(for: .seconds(1))
        print("REFUSED, requests sent:", api.requests.count)
        #expect(api.requests.isEmpty)
    }

    /// The same path the setting uses: the key comes from your environment, and only when billing is allowed.
    @Test(.timeLimit(.minutes(1))) func reportsAccountsFromTheRealProgram() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-test-\(UUID().uuidString)")
        let binary = URL(fileURLWithPath: env["TANDEM_CLAUDE"]!)
        #expect(await ClaudeInstall(binary: binary, home: home).account() == .signedOut)
        #expect(await ClaudeInstall(binary: binary, home: home, extra: ["ANTHROPIC_API_KEY": "pretend"]).account() == .other("api_key"))
    }

    @Test(.timeLimit(.minutes(1))) func stopsQuicklyAndCanCarryOn() async throws {
        let api = try await PretendAPI([[use("act", ["actions": [["action": "type", "text": "a"], ["action": "type", "text": "b"]]])], [["type": "text", "text": "Back again."]], [["type": "text", "text": "Back again."]]])
        let hands = FakeHands()
        hands.picture = try Data(contentsOf: URL(fileURLWithPath: env["TANDEM_PICTURE"]!))
        let box = Toolbox(hands: hands, ask: { _ in true }, onStep: { _ in })
        let claude = try start(api, box)
        defer { claude.close() }
        var stopped = Date()
        hands.onPerform = { stopped = Date(); box.end(); claude.interrupt() }
        await #expect(throws: CancellationError.self) { try await claude.send("type", jpeg: try await box.begin()) }
        print("STOP TOOK", Date().timeIntervalSince(stopped), "still running:", claude.isRunning)
        #expect(hands.performed == [.type("a")])
        hands.onPerform = nil
        #expect(claude.isRunning)
        #expect(try await claude.send(Interjection.prompt(for: "no, the other tab", during: "type"), jpeg: try await box.begin()) == "Back again.")
        let last = String(decoding: try JSONSerialization.data(withJSONObject: api.requests.last!["messages"]!), as: UTF8.self)
        print("CLAUDE CORRECTION TOOLS remembers the task:", last.contains("tool_use"), "has the correction:", last.contains("the other tab"))
        #expect(last.contains("\"text\":\"type\"") && last.contains("tool_use") && last.contains("the other tab"))
    }
}

@Suite struct ClaudeAccountTests {
    @Test func passesOnlySignInSettingsAlong() {
        let all = ["ANTHROPIC_API_KEY": "a", "CLAUDE_CODE_USE_BEDROCK": "1", "AWS_REGION": "x", "OPENAI_API_KEY": "no", "PATH": "/evil", "GITHUB_TOKEN": "no", "CLAUDE_CONFIG_DIR": "/other"]
        #expect(Set(ClaudeInstall.credentials(in: all).keys) == ["ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK", "AWS_REGION"])
    }
    @Test func billingIsOffUnlessAskedFor() {
        #expect(!ClaudeInstall(binary: URL(fileURLWithPath: "/x"), home: URL(fileURLWithPath: "/y")).allowsBilling)
        #expect(!AIChoice(provider: .claude, model: "m", effort: .low, address: "").billed)
    }
    @Test func onlyAPlanGetsPastTheFirstCheck() {
        #expect(ClaudeCode.isPlan(["tokenSource": "claude.ai", "apiProvider": "firstParty"]))
        #expect(ClaudeCode.isPlan(["apiKeySource": "none"]))
        #expect(!ClaudeCode.isPlan(["apiKeySource": "ANTHROPIC_API_KEY", "apiProvider": "firstParty"]))
        #expect(!ClaudeCode.isPlan(["apiKeySource": "/login managed key"]))
        #expect(!ClaudeCode.isPlan(["apiProvider": "bedrock"]))
        #expect(!ClaudeCode.isPlan(nil))
    }
    @Test func tellsPlansFromBilledAccounts() {
        func account(_ s: String) -> ClaudeInstall.Account { ClaudeInstall.account(from: Data(s.utf8)) }
        #expect(account(#"{"loggedIn":true,"authMethod":"claude.ai"}"#) == .plan)
        #expect(account(#"{"loggedIn":true,"authMethod":"api_key"}"#) == .other("api_key"))
        #expect(account(#"{"loggedIn":true}"#) == .other("unknown"))
        #expect(account(#"{"loggedIn":false}"#) == .signedOut)
    }
}
