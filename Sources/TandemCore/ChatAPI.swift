import Foundation

public struct ModelInfo: Equatable, Identifiable, Sendable {
    public var id: String
    /// Why it won't work here, when the server says so.
    public var problem: String?
}

/// Works with any server that speaks the OpenAI chat format: Ollama, LM Studio, vLLM, llama.cpp and most hosted services.
@MainActor
public final class ChatAPI: Assistant {
    private let base: URL
    private let key: String?
    private let model: String
    private let toolbox: Toolbox
    private var messages: [JSON]
    private var current: Task<String, Error>?
    static let maxSteps = 50
    /// Local models have little room, so only the newest pictures are kept.
    static let keptPictures = 2
    public var isRunning: Bool { true }

    public init(address: String, key: String?, model: String, positions: Positions = .automatic, toolbox: Toolbox) throws {
        base = try Self.check(address)
        self.key = key; self.model = model; self.toolbox = toolbox
        toolbox.thousandths = positions == .automatic ? Coordinates.usesThousandths(model: model) : positions == .thousandths
        messages = [["role": "system", "content": Toolbox.system(thousandths: toolbox.thousandths)]]
    }

    /// Your screen never travels unencrypted, except to this Mac or your own network.
    nonisolated public static func check(_ address: String) throws -> URL {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { throw ModelError("That server address doesn't look right. It should be like http://127.0.0.1:8000/v1") }
        if scheme == "http", !isPrivate(host) { throw ModelError("That address isn't encrypted. Use https for a server outside your own network.") }
        return url
    }
    nonisolated static func isPrivate(_ host: String) -> Bool {
        if host == "localhost" || host == "::1" || host == "[::1]" || host.hasSuffix(".local") { return true }
        let p = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard p.count == 4, let a = p[0], let b = p[1], p[2] != nil, p[3] != nil else { return false }
        return a == 127 || a == 10 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b))
    }

    public func send(_ text: String, jpeg: Data) async throws -> String {
        guard current == nil else { throw ModelError("Still working on the last request.") }
        let start = messages.count
        messages.append(Self.picture(text, jpeg))
        let task = Task { try await work() }
        current = task
        defer { current = nil }
        do { return try await task.value } catch {
            // An interrupted request is remembered, so a correction can carry on from it.
            if task.isCancelled { closeOff(); throw CancellationError() }
            // Drop a failed exchange, so the next request starts from a conversation that makes sense.
            messages.removeSubrange(start...)
            throw error
        }
    }
    /// Leaves a conversation every server accepts: each tool call has an answer, and the last word is the assistant's.
    private func closeOff() {
        if let i = messages.lastIndex(where: { $0["role"] as? String == "assistant" }), let calls = messages[i]["tool_calls"] as? [JSON] {
            let answered = messages[(i + 1)...].compactMap { $0["tool_call_id"] as? String }
            for id in calls.map({ $0["id"] as? String ?? "" }) where !answered.contains(id) {
                messages.append(["role": "tool", "tool_call_id": id, "content": "The user interrupted. This may have been done only in part."])
            }
        }
        messages.append(["role": "assistant", "content": "(Interrupted by the user.)"])
    }
    public func interrupt() { current?.cancel() }
    public func close() { current?.cancel() }

    private func work() async throws -> String {
        for _ in 0..<Self.maxSteps {
            try Task.checkCancellation()
            Self.forgetOldPictures(&messages, keep: Self.keptPictures)
            let answer = try await Self.post(base, "chat/completions", key: key, body: [
                "model": model, "messages": messages, "stream": false,
                "tools": Toolbox.tools.map { ["type": "function", "function": ["name": $0["name"]!, "description": $0["description"]!, "parameters": $0["inputSchema"]!] as JSON] as JSON },
            ])
            try Task.checkCancellation()
            guard let choice = (answer["choices"] as? [JSON])?.first, let message = choice["message"] as? JSON else { throw ModelError("\(model) sent back something I couldn't read.") }
            let calls = message["tool_calls"] as? [JSON] ?? []
            // A cut-off reply may hold half a tool call. Never act on one.
            if choice["finish_reason"] as? String == "length" { throw ModelError("\(model) ran out of room. Give it a larger context window, or start a new conversation.") }
            // Everything the model sent goes back as it was; some services sign their tool calls.
            messages.append(message.filter { !($0.value is NSNull) || $0.key == "content" }.merging(["role": "assistant"]) { $1 })
            if calls.isEmpty { return Self.plain(message["content"]) }

            var newest: Data?
            for call in calls {
                let f = call["function"] as? JSON ?? [:]
                var input = f["arguments"] as? JSON
                if input == nil, let s = f["arguments"] as? String { input = s.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? JSON }
                let out: ToolOutput = if let input { await toolbox.call(f["name"] as? String ?? "", input) } else { ToolOutput("Those arguments weren't valid JSON. Try again.", isError: true) }
                try Task.checkCancellation()
                messages.append(["role": "tool", "tool_call_id": call["id"] as? String ?? "", "content": (out.isError ? "Problem: " : "") + out.text])
                if let j = out.jpeg { newest = j }
            }
            // This format has no pictures in tool results, so the screenshot follows as its own message.
            if let newest { messages.append(Self.picture("The picture from that tool call.", newest)) }
        }
        return "I stopped after \(Self.maxSteps) steps. Tell me to keep going if it looks right."
    }

    static func plain(_ content: Any?) -> String {
        var s = content as? String ?? (content as? [JSON])?.compactMap { $0["text"] as? String }.joined() ?? ""
        // Some local models think out loud first.
        if let r = s.range(of: "</think>") { s = String(s[r.upperBound...]) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func picture(_ text: String, _ jpeg: Data) -> JSON {
        ["role": "user", "content": [["type": "text", "text": text], ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]] as JSON]]
    }

    static func forgetOldPictures(_ messages: inout [JSON], keep: Int) {
        var seen = 0
        for i in messages.indices.reversed() {
            guard let content = messages[i]["content"] as? [JSON], content.contains(where: { $0["type"] as? String == "image_url" }) else { continue }
            seen += 1
            if seen > keep {
                messages[i]["content"] = content.compactMap { $0["text"] as? String }.joined() + " (An older screenshot was here.)"
            }
        }
    }

    // MARK: HTTP

    nonisolated static func post(_ base: URL, _ path: String, key: String?, body: JSON?) async throws -> JSON {
        var r = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: body == nil ? 8 : 600)  // local models can be slow
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
        }
        let (data, response) = try await session.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(status) else {
            let j = json as? JSON ?? (json as? [JSON])?.first
            let detail = (j?["error"] as? JSON)?["message"] as? String ?? j?["error"] as? String
            switch status {
            case 401, 403: throw ModelError("That key wasn't accepted. Check it in Settings.")
            case 429: throw ModelError("You've reached this service's limit. Try again later.")
            default: throw ModelError(detail.map { String($0.prefix(300)) } ?? "The server answered with error \(status).")
            }
        }
        guard let j = json as? JSON else { throw ModelError("The server sent back something I couldn't read.") }
        return j
    }

    /// Never follows a redirect: it could carry your screen or key to a different server.
    private final class StayPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }
    nonisolated private static let session = URLSession(configuration: .ephemeral, delegate: StayPut(), delegateQueue: nil)

    /// The models on offer. Ollama also says which ones can see and use tools; both are needed here.
    nonisolated public static func models(address: String, key: String?, provider: Provider) async throws -> [ModelInfo] {
        let base = try check(address)
        let list = try await post(base, "models", key: key, body: nil)
        var found = (list["data"] as? [JSON] ?? []).compactMap { m -> ModelInfo? in
            guard let id = m["id"] as? String else { return nil }
            var info = ModelInfo(id: id.hasPrefix("models/") ? String(id.dropFirst(7)) : id)
            // OpenRouter describes each model in the list itself.
            if let kinds = (m["architecture"] as? JSON)?["input_modalities"] as? [String], !kinds.contains("image") { info.problem = "can’t see" }
            else if let can = m["supported_parameters"] as? [String], !can.contains("tools") { info.problem = "can’t use tools" }
            return info
        }
        if provider == .ollama {
            let root = base.deletingLastPathComponent()
            for i in found.indices {
                guard let caps = try? await post(root, "api/show", key: nil, body: ["model": found[i].id])["capabilities"] as? [String] else { continue }
                if !caps.contains("vision") { found[i].problem = "can’t see" } else if !caps.contains("tools") { found[i].problem = "can’t use tools" }
            }
        }
        if provider == .lmstudio, let all = try? await post(base.deletingLastPathComponent(), "api/v0/models", key: key, body: nil)["data"] as? [JSON] {
            let types = Dictionary(all.compactMap { m in (m["id"] as? String).map { ($0, m["type"] as? String ?? "") } }) { $1 }
            for i in found.indices { if let t = types[found[i].id], t != "vlm" { found[i].problem = "can’t see" } }
        }
        return found.sorted { ($0.problem == nil ? 0 : 1, $0.id) < ($1.problem == nil ? 0 : 1, $1.id) }
    }
}
