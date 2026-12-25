import Foundation

public enum ClaudeModel: String, CaseIterable, Sendable {
    case opus = "claude-opus-5-6"
    case sonnet = "claude-sonnet-5-6"
    case haiku = "claude-haiku-5-5"
}

public enum Effort: String, CaseIterable, Sendable { case low, medium, high }

/// Where Claude Code is and how to start it.
public struct ClaudeInstall: Sendable {
    public var binary: URL
    /// Tandem's own Claude Code settings, apart from any other Claude Code you use.
    public var home: URL
    /// Whether the person said Claude Code may use accounts billed per use. Off unless they turn it on.
    public var allowsBilling = false
    /// Only tests add to this.
    public var extra: [String: String] = [:]
    public init(binary: URL, home: URL, allowsBilling: Bool = false, extra: [String: String] = [:]) { self.binary = binary; self.home = home; self.allowsBilling = allowsBilling; self.extra = extra }

    /// Built from scratch, never inherited. An API key set anywhere on this Mac can't reach Claude Code,
    /// so work can only be charged to the plan you signed in with. If you allow billing, your own keys and
    /// cloud provider settings go through, and Claude Code picks between them as it always does.
    var environment: [String: String] {
        let mine = ProcessInfo.processInfo.environment
        var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CLAUDE_CONFIG_DIR": home.path, "MAX_MCP_OUTPUT_TOKENS": "100000", "DISABLE_AUTOUPDATER": "1",
                   // Five tools don't need a search step in front of them.
                   "ENABLE_TOOL_SEARCH": "false"]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "HTTPS_PROXY", "NO_PROXY"] { env[key] = mine[key] }
        if allowsBilling { env.merge(Self.credentials(in: mine)) { ours, _ in ours } }
        return env.merging(extra) { $1 }
    }

    /// The settings Claude Code reads for API keys, Amazon Bedrock, Google Cloud and Microsoft Foundry.
    static func credentials(in all: [String: String]) -> [String: String] {
        let families = ["ANTHROPIC_", "CLAUDE_CODE_USE_", "CLAUDE_CODE_SKIP_", "AWS_", "GOOGLE_", "GCLOUD_", "CLOUD_ML_", "VERTEX_", "AZURE_"]
        return all.filter { pair in families.contains { pair.key.hasPrefix($0) } }
    }

    func process(_ arguments: [String]) throws -> Process {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let p = Process()
        p.executableURL = binary
        p.arguments = arguments
        p.environment = environment
        p.currentDirectoryURL = home
        return p
    }

    public enum Account: Equatable, Sendable { case signedOut, plan, other(String) }

    public func account() async -> Account {
        guard let p = try? process(["auth", "status", "--json"]) else { return .signedOut }
        let out = Pipe()
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                guard (try? p.run()) != nil else { return c.resume(returning: .signedOut) }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: Self.account(from: data))
            }
        }
    }

    static func account(from data: Data) -> Account {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? JSON, j["loggedIn"] as? Bool == true else { return .signedOut }
        let method = j["authMethod"] as? String ?? "unknown"
        return method == "claude.ai" ? .plan : .other(method)
    }

    /// Claude Code opens the browser and handles the whole sign-in. Tandem never sees a password or token.
    /// `console` signs in to a Claude Console account, which is billed per use.
    public func signIn(console: Bool = false) throws -> Process {
        let p = try process(["auth", "login", console ? "--console" : "--claudeai"])
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = Pipe()
        try p.run()
        return p
    }
    public func signOut() throws {
        let p = try process(["auth", "logout"])
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
    }
}

/// One conversation with a running Claude Code.
@MainActor
public final class ClaudeCode: Assistant {
    private let process: Process
    private let input = Pipe()
    private let server: ToolServer
    private var waiting: CheckedContinuation<String, Error>?
    private var stopping = false
    /// Which interruption this is, so the time limit on one never cuts off a later request.
    private var interruptions = 0
    /// Nothing is sent until Claude Code has said which account it would use.
    private var cleared = false
    private var held: JSON?
    private var words = ""
    private let onText: (String) -> Void
    public let model: String
    public let effort: Effort
    public var isRunning: Bool { process.isRunning }

    public init(_ install: ClaudeInstall, helper: URL, model: String, effort: Effort, toolbox: Toolbox, allowAPIKey: Bool = false,
                onText: @escaping (String) -> Void) throws {
        self.model = model; self.effort = effort; self.onText = onText
        toolbox.thousandths = false
        server = try ToolServer(helper: helper) { name, input in await toolbox.call(name, input) }
        process = try install.process([
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--model", model, "--effort", effort.rawValue,
            "--system-prompt", Toolbox.system,
            // No terminal, files or web. Tandem's tools are all there is, and anything else is denied.
            "--tools", "", "--mcp-config", server.config.path, "--strict-mcp-config", "--allowedTools", "mcp__\(ToolServer.name)",
            "--permission-mode", "dontAsk", "--disable-slash-commands", "--setting-sources", "",
            // Screenshots stay out of the history on disk.
            "--no-session-persistence",
        ])
        let out = Pipe()
        process.standardInput = input
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        signal(SIGPIPE, SIG_IGN)
        do { try process.run() } catch { server.close(); throw ModelError("Claude Code couldn't start.") }
        let fd = out.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            let lines = LineReader(fd.fileDescriptor)
            while let line = lines.next() {
                guard let j = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(j, allowAPIKey: allowAPIKey) } }
            }
            _ = fd  // keeps the pipe open until the last line
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(.failure(ModelError("Claude Code stopped unexpectedly. Try again."))) } }
        }
        write(["type": "control_request", "request_id": "account", "request": ["subtype": "initialize"]])
    }

    /// Whether the account Claude Code reports is a plan, and not a key or a cloud provider that charges per use.
    nonisolated static func isPlan(_ account: JSON?) -> Bool {
        guard let account else { return false }
        return ["none", nil].contains(account["apiKeySource"] as? String) && ["firstParty", nil].contains(account["apiProvider"] as? String)
    }

    public func send(_ text: String, jpeg: Data) async throws -> String {
        guard process.isRunning, waiting == nil else { throw ModelError("Claude Code isn't ready. Try again.") }
        words = ""
        stopping = false
        let content: [JSON] = [["type": "text", "text": text],
                               ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]]
        return try await withCheckedThrowingContinuation { c in
            waiting = c
            let message: JSON = ["type": "user", "message": ["role": "user", "content": content] as JSON]
            if cleared { write(message) } else { held = message }
        }
    }

    /// Asks Claude Code to drop what it's doing. If it hasn't within two seconds, it's shut down.
    public func interrupt() {
        guard waiting != nil, !stopping else { return }
        stopping = true
        interruptions += 1
        let this = interruptions
        write(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]])
        Task {
            try? await Task.sleep(for: .seconds(2))
            if stopping, waiting != nil, this == interruptions { close() }
        }
    }

    public func close() {
        if process.isRunning { process.terminate() }
        server.close()
        finish(.failure(CancellationError()))
    }

    private let writer = DispatchQueue(label: "claude.write")
    private func write(_ j: JSON) {
        guard var data = try? JSONSerialization.data(withJSONObject: j, options: .withoutEscapingSlashes) else { return }
        data.append(10)
        let fd = input.fileHandleForWriting
        writer.async { ToolServer.writeAll(fd.fileDescriptor, data) }
    }

    private func receive(_ j: JSON, allowAPIKey: Bool) {
        switch j["type"] as? String {
        case "control_response" where !cleared:
            let answer = j["response"] as? JSON
            guard answer?["request_id"] as? String == "account" else { return }
            guard allowAPIKey || Self.isPlan((answer?["response"] as? JSON)?["account"] as? JSON) else {
                held = nil
                finish(.failure(ModelError("Claude Code would charge an account per use, so I stopped before sending anything. Check the account in Settings.")))
                return close()
            }
            cleared = true
            if let held { write(held) }
            held = nil
        case "system" where j["subtype"] as? String == "init":
            // A second lock on the door: refuse to run on anything billed per use, unless that was allowed.
            if !allowAPIKey, let source = j["apiKeySource"] as? String, source != "none" {
                finish(.failure(ModelError("Claude Code switched to an API key, so I stopped. Check the account in Settings.")))
                close()
            } else if let servers = j["mcp_servers"] as? [JSON], servers.first(where: { $0["name"] as? String == ToolServer.name })?["status"] as? String == "failed" {
                finish(.failure(ModelError("Claude Code couldn't reach Tandem's tools. Try again.")))
                close()
            }
        case "stream_event":
            guard let e = j["event"] as? JSON else { return }
            if e["type"] as? String == "message_start" { words = "" }
            if let d = e["delta"] as? JSON, d["type"] as? String == "text_delta" {
                words += d["text"] as? String ?? ""
                onText(words)
            }
        case "result":
            if stopping { finish(.failure(CancellationError())); return }
            let text = j["result"] as? String ?? ""
            if j["is_error"] as? Bool == true || (j["subtype"] as? String).map({ $0 != "success" }) == true {
                finish(.failure(ModelError(text.isEmpty ? "Claude couldn't finish that. Try again." : text)))
            } else { finish(.success(text)) }
        default: break
        }
    }

    private func finish(_ r: Result<String, Error>) {
        stopping = false
        let c = waiting
        waiting = nil
        c?.resume(with: r)
    }
}
