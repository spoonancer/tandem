import Darwin
import Foundation

/// Offers the toolbox to Claude Code and Codex over MCP.
///
/// They start `Tandem --bridge`, which only passes bytes to this socket. The tools run here, in the app,
/// because the app is what you gave permission to. Exactly one connection is accepted, and only with the right token.
public final class ToolServer: @unchecked Sendable {
    public static let name = "tandem"
    public let folder: URL
    public let config: URL
    public let tokenFile: URL
    public let path: String
    /// Each handle is closed exactly once: a number that has been closed soon belongs to something else.
    private var listener: Int32
    private var peer: Int32 = -1
    private let token = (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 36) }.joined()
    private let call: @Sendable (String, JSON) async -> ToolOutput
    private let writing = NSLock()

    public init(helper: URL, call: @escaping @Sendable (String, JSON) async -> ToolOutput) throws {
        self.call = call
        // Socket paths have to be short, so this lives in the per-user temporary folder.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-\(UInt32.random(in: .min ... .max))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        config = folder.appendingPathComponent("mcp.json")
        path = folder.appendingPathComponent("s").path
        tokenFile = folder.appendingPathComponent("token")
        guard FileManager.default.createFile(atPath: tokenFile.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ModelError("Tandem couldn't connect its tools.")
        }
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0, Self.withAddress(path, { bind(listener, $0, $1) }) == 0, listen(listener, 4) == 0 else {
            throw ModelError("Tandem couldn't connect its tools.")
        }
        let json: JSON = ["mcpServers": [Self.name: ["type": "stdio", "command": helper.path, "args": ["--bridge", path], "env": ["TANDEM_TOKEN_FILE": tokenFile.path]] as JSON]]
        let data = try JSONSerialization.data(withJSONObject: json)
        guard FileManager.default.createFile(atPath: config.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw ModelError("Tandem couldn't connect its tools.")
        }
        Thread.detachNewThread { [self] in accept() }
    }

    public func close() {
        writing.lock()
        if listener >= 0 { shutdown(listener, SHUT_RDWR); Darwin.close(listener); listener = -1 }
        if peer >= 0 { shutdown(peer, SHUT_RDWR) }  // its reading thread closes it
        writing.unlock()
        try? FileManager.default.removeItem(at: folder)
    }

    private func accept() {
        while true {
            let door = writing.withLock { listener }
            guard door >= 0 else { return }
            let fd = Darwin.accept(door, nil, nil)
            guard fd >= 0 else { return }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let lines = LineReader(fd)
            guard lines.next() == Data(token.utf8) else { Darwin.close(fd); continue }
            // That's our bridge. Nobody else gets in.
            let open = writing.withLock {
                guard listener >= 0 else { return false }
                Darwin.close(listener)
                listener = -1
                peer = fd
                return true
            }
            guard open else { Darwin.close(fd); return }
            while let line = lines.next() {
                guard let message = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
                Task { if let answer = await self.answer(message) { self.send(answer) } }
            }
            writing.withLock { peer = -1; Darwin.close(fd) }
            return
        }
    }

    private func send(_ message: JSON) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) else { return }
        data.append(10)
        writing.lock(); defer { writing.unlock() }
        if peer >= 0 { Self.writeAll(peer, data) }
    }

    public func answer(_ message: JSON) async -> JSON? {
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let params = message["params"] as? JSON ?? [:]
        var result: JSON
        switch method {
        case "initialize":
            result = ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": JSON()], "serverInfo": ["name": Self.name, "version": "1"]]
        case "ping": result = [:]
        case "tools/list": result = ["tools": await Toolbox.tools]
        case "tools/call":
            let out = await call(params["name"] as? String ?? "", params["arguments"] as? JSON ?? [:])
            var content: [JSON] = [["type": "text", "text": out.text]]
            if let jpeg = out.jpeg { content.append(["type": "image", "mimeType": "image/jpeg", "data": jpeg.base64EncodedString()]) }
            result = ["content": content, "isError": out.isError]
        default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"] as JSON]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    // MARK: the bridge process

    /// Joins stdin and stdout to the app's socket. Knows nothing about tools.
    public static func bridge(to path: String) -> Never {
        guard let file = ProcessInfo.processInfo.environment["TANDEM_TOKEN_FILE"], let token = try? String(contentsOfFile: file, encoding: .utf8) else { exit(1) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, withAddress(path, { connect(fd, $0, $1) }) == 0 else { exit(1) }
        writeAll(fd, Data((token + "\n").utf8))
        Thread.detachNewThread { pump(from: fd, to: 1); exit(0) }
        pump(from: 0, to: fd)
        exit(0)
    }

    private static func pump(from: Int32, to: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(from, &buffer, buffer.count)
            guard n > 0 else { return }
            writeAll(to, Data(buffer[0..<n]))
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n <= 0 { return }
                sent += n
            }
        }
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }
}

/// Reads whole lines from a file descriptor, blocking.
final class LineReader {
    private let fd: Int32
    private var buffer = Data()
    init(_ fd: Int32) { self.fd = fd }
    func next() -> Data? {
        while true {
            if let i = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<i])
                buffer = Data(buffer[(i + 1)...])
                return line
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}
