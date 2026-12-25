import Foundation

/// Codex, OpenAI's own program, signed in with your ChatGPT plan.
public struct CodexInstall: Sendable {
    public var binary: URL
    /// Tandem's own Codex settings, apart from any other Codex you use.
    public var home: URL
    /// Only tests change these.
    public var extra: [String] = []
    public var planOnly = true
    public init(binary: URL, home: URL) { self.binary = binary; self.home = home }

    /// The ChatGPT app includes Codex.
    public static func find() -> URL? {
        let user = NSHomeDirectory()
        return ["/Applications/ChatGPT.app", user + "/Applications/ChatGPT.app"].map { $0 + "/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex" }
            .appending(contentsOf: ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", user + "/.local/bin/codex"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}
private extension Array { func appending(contentsOf o: [Element]) -> [Element] { self + o } }

/// Talks to `codex app-server`, the interface OpenAI provides for using Codex inside another app.
@MainActor
public final class Codex: Assistant {
    private let process = Process()
    private let input = Pipe()
    private let server: ToolServer?
    private let model: String
    private let effort: Effort
    private let onText: (String) -> Void
    private var nextID = 0
    private var replies: [Int: CheckedContinuation<JSON, Error>] = [:]
    private var waiting: CheckedContinuation<String, Error>?
    private var thread: String?
    private var turn: String?
    private var words = ""
    private var lastMessage = ""
    private var stopping = false
    /// Which interruption this is, so the time limit on one never cuts off a later request.
    private var interruptions = 0
    private var onSignIn: ((String?) -> Void)?
    public var isRunning: Bool { process.isRunning }

    /// Without a toolbox it can only handle signing in.
    public init(_ install: CodexInstall, helper: URL, model: String = "", effort: Effort = .low, toolbox: Toolbox?, onText: @escaping (String) -> Void = { _ in }) throws {
        self.model = model; self.effort = effort; self.onText = onText
        try FileManager.default.createDirectory(at: install.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Tandem's tools are the only ones wanted. The sandbox and the refusals below cover anything left over.
        var config = ["web_search=\"disabled\"", "cli_auth_credentials_store=\"keyring\"", "history.persistence=\"none\"", "skills.include_instructions=false", "skills.bundled.enabled=false", "project_doc_max_bytes=0"]
        if let toolbox {
            toolbox.thousandths = false
            let server = try ToolServer(helper: helper) { name, input in await toolbox.call(name, input) }
            self.server = server
            let entry = "mcp_servers.\(ToolServer.name)"
            config += ["\(entry).command=\(Self.quote(helper.path))", "\(entry).args=[\"--bridge\", \(Self.quote(server.path))]", "\(entry).env={TANDEM_TOKEN_FILE=\(Self.quote(server.tokenFile.path))}",
                       "\(entry).default_tools_approval_mode=\"approve\"", "\(entry).tool_timeout_sec=600",
                       // Offered up front rather than behind a search, and with the full description of each.
                       "\(entry).omit_tools_from=[\"deferred\"]", "\(entry).tool_input_schema_max_bytes=100000", "\(entry).required=true"]
        } else { server = nil }
        process.executableURL = install.binary
        process.arguments = ["app-server"] + (install.planOnly ? ["--forced-login-method", "chatgpt"] : [])
            + ["shell_tool", "unified_exec", "apps", "browser_use", "computer_use", "image_generation", "plugins", "multi_agent", "view_image", "goals", "hooks"].flatMap { ["--disable", $0] }
            + (config + install.extra).flatMap { ["-c", $0] }
        // Built from scratch, so an API key set on this Mac never reaches it.
        let mine = ProcessInfo.processInfo.environment
        var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CODEX_HOME": install.home.path]
        for k in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "HTTPS_PROXY", "NO_PROXY"] { env[k] = mine[k] }
        process.environment = env
        process.currentDirectoryURL = install.home
        let out = Pipe()
        process.standardInput = input; process.standardOutput = out; process.standardError = FileHandle.nullDevice
        signal(SIGPIPE, SIG_IGN)
        do { try process.run() } catch { server?.close(); throw ModelError("Codex couldn't start.") }
        let fd = out.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            let lines = LineReader(fd.fileDescriptor)
            while let line = lines.next() {
                guard let j = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(j) } }
            }
            _ = fd
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.fail(ModelError("Codex stopped unexpectedly. Try again.")) } }
        }
    }

    public func connect() async throws {
        _ = try await request("initialize", ["clientInfo": ["name": "tandem", "title": "Tandem", "version": "0.2.0"]])
        write(["method": "initialized", "params": JSON()])
    }

    // MARK: account

    public func account() async throws -> ClaudeInstall.Account {
        guard let a = try await request("account/read", ["refreshToken": false])["account"] as? JSON, let type = a["type"] as? String else { return .signedOut }
        return type == "chatgpt" ? .plan : .other(type)
    }
    /// Codex runs the sign-in itself. Tandem only opens the page.
    public func signIn(open: (URL) -> Void) async throws {
        let r = try await request("account/login/start", ["type": "chatgpt"])
        guard let s = r["authUrl"] as? String, let url = URL(string: s), url.scheme == "https", let host = url.host,
              host == "openai.com" || host.hasSuffix(".openai.com") || host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") else { throw ModelError("Codex didn't give a sign-in page.") }
        open(url)
        let problem = await withCheckedContinuation { c in onSignIn = { c.resume(returning: $0) } }
        if let problem { throw ModelError(problem) }
    }
    public func signOut() async throws { _ = try await request("account/logout", nil) }
    public func models() async throws -> [ModelInfo] {
        (try await request("model/list", [:])["data"] as? [JSON] ?? []).compactMap { m in
            guard let id = m["model"] as? String ?? m["id"] as? String, m["hidden"] as? Bool != true else { return nil }
            if let kinds = m["inputModalities"] as? [String], !kinds.contains("image") { return ModelInfo(id: id, problem: "can’t see") }
            return ModelInfo(id: id)
        }
    }

    // MARK: working

    public func send(_ text: String, jpeg: Data) async throws -> String {
        guard waiting == nil else { throw ModelError("Still working on the last request.") }
        stopping = false
        words = ""; lastMessage = ""
        if thread == nil {
            var p: JSON = ["cwd": process.currentDirectoryURL!.path, "sandbox": "read-only", "approvalPolicy": "never", "ephemeral": true, "baseInstructions": Toolbox.system]
            if !model.isEmpty { p["model"] = model }
            thread = (try await request("thread/start", p)["thread"] as? JSON)?["id"] as? String
        }
        guard let thread else { throw ModelError("Codex couldn't start a conversation.") }
        if stopping { throw CancellationError() }
        let content: [JSON] = [["type": "text", "text": text], ["type": "image", "url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]
        let r = try await request("turn/start", ["threadId": thread, "effort": effort.rawValue, "input": content])
        turn = (r["turn"] as? JSON)?["id"] as? String
        if let early = finished.removeValue(forKey: turn ?? "") { return try early.get() }
        if stopping { interruptTurn() }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }
    /// Turns that ended before we started waiting for them.
    private var finished: [String: Result<String, Error>] = [:]

    public func interrupt() {
        guard !stopping else { return }
        stopping = true
        interruptions += 1
        let this = interruptions
        interruptTurn()
        Task {
            try? await Task.sleep(for: .seconds(2))
            if stopping, waiting != nil, this == interruptions { close() }
        }
    }
    private func interruptTurn() {
        guard let thread, let turn else { return }
        Task { _ = try? await request("turn/interrupt", ["threadId": thread, "turnId": turn]) }
    }

    public func close() {
        if process.isRunning { process.terminate() }
        server?.close()
        fail(CancellationError())
    }

    private func receive(_ j: JSON) {
        let params = j["params"] as? JSON ?? [:]
        guard let method = j["method"] as? String else {
            guard let id = j["id"] as? Int, let c = replies.removeValue(forKey: id) else { return }
            if let e = j["error"] as? JSON { c.resume(throwing: ModelError(e["message"] as? String ?? "Codex had a problem.")) }
            else { c.resume(returning: j["result"] as? JSON ?? [:]) }
            return
        }
        if let id = j["id"] {
            // Codex is asking permission for something. Tandem's own tools have their own checks; everything else is a no.
            if method == "mcpServer/elicitation/request", params["serverName"] as? String == ToolServer.name {
                write(["id": id, "result": ["action": "accept", "content": JSON()] as JSON])
            } else {
                write(["id": id, "error": ["code": -32000, "message": "Not allowed in Tandem."] as JSON])
            }
            return
        }
        switch method {
        case "item/agentMessage/delta":
            words += params["delta"] as? String ?? ""
            onText(words)
        case "item/completed":
            if let i = params["item"] as? JSON, i["type"] as? String == "agentMessage" { lastMessage = i["text"] as? String ?? words; words = "" }
        case "turn/completed":
            let t = params["turn"] as? JSON ?? [:]
            let result: Result<String, Error> = switch t["status"] as? String {
            case "completed": .success(lastMessage)
            case "interrupted": .failure(CancellationError())
            default: .failure(ModelError((t["error"] as? JSON)?["message"] as? String ?? "ChatGPT couldn't finish that. Try again."))
            }
            stopping = false
            if let c = waiting { waiting = nil; c.resume(with: result) } else if let id = t["id"] as? String { finished[id] = result }
        case "account/login/completed":
            let ok = params["success"] as? Bool == true
            let done = onSignIn; onSignIn = nil
            done?(ok ? nil : params["error"] as? String ?? "Sign-in didn't finish.")
        default: break
        }
    }

    private func fail(_ e: Error) {
        let open = replies.values; replies = [:]
        open.forEach { $0.resume(throwing: e) }
        let c = waiting; waiting = nil; c?.resume(throwing: e)
        let done = onSignIn; onSignIn = nil; done?("Sign-in was canceled.")
    }

    private func request(_ method: String, _ params: JSON?) async throws -> JSON {
        guard process.isRunning else { throw ModelError("Codex isn't running. Try again.") }
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation { c in
            replies[id] = c
            var m: JSON = ["id": id, "method": method]
            if let params { m["params"] = params }
            write(m)
        }
    }
    private let writer = DispatchQueue(label: "codex.write")
    private func write(_ j: JSON) {
        guard var data = try? JSONSerialization.data(withJSONObject: j, options: .withoutEscapingSlashes) else { return }
        data.append(10)
        let fd = input.fileHandleForWriting
        writer.async { ToolServer.writeAll(fd.fileDescriptor, data) }
    }
    static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
}
