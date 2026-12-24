import Foundation

/// Any AI that can take a request and work through the toolbox.
@MainActor
public protocol Assistant: AnyObject {
    var isRunning: Bool { get }
    /// Returns the final reply. Throws CancellationError when interrupted.
    func send(_ text: String, jpeg: Data) async throws -> String
    func interrupt()
    func close()
}

public enum Provider: String, CaseIterable, Identifiable, Sendable {
    case claude, chatgpt, ollama, lmstudio, custom, gemini, openrouter, grok, mistral, groq
    public var id: String { rawValue }

    public enum Kind: Sendable { case account, local, key }
    public var kind: Kind {
        switch self {
        case .claude, .chatgpt: .account
        case .ollama, .lmstudio, .custom: .local
        default: .key
        }
    }
    public var title: String {
        switch self {
        case .claude: "Claude"
        case .chatgpt: "ChatGPT"
        case .ollama: "Ollama"
        case .lmstudio: "LM Studio"
        case .custom: "Your own server"
        case .gemini: "Gemini"
        case .openrouter: "OpenRouter"
        case .grok: "Grok"
        case .mistral: "Mistral"
        case .groq: "Groq"
        }
    }
    /// Base address of the OpenAI-compatible API.
    public var address: String {
        switch self {
        case .claude, .chatgpt: ""
        case .ollama: "http://127.0.0.1:11434/v1"
        case .lmstudio: "http://127.0.0.1:1234/v1"
        case .custom: "http://127.0.0.1:8000/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .grok: "https://api.x.ai/v1"
        case .mistral: "https://api.mistral.ai/v1"
        case .groq: "https://api.groq.com/openai/v1"
        }
    }
    public var keyPage: URL? {
        switch self {
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .openrouter: URL(string: "https://openrouter.ai/settings/keys")
        case .grok: URL(string: "https://console.x.ai")
        case .mistral: URL(string: "https://console.mistral.ai/api-keys")
        case .groq: URL(string: "https://console.groq.com/keys")
        default: nil
        }
    }
}

public struct AIChoice: Equatable, Sendable {
    public var provider: Provider
    public var model: String
    public var effort: Effort
    public var address: String
    public var positions: Positions
    /// Claude Code may use an account billed per use.
    public var billed: Bool
    public init(provider: Provider, model: String, effort: Effort, address: String, positions: Positions = .automatic, billed: Bool = false) {
        self.provider = provider; self.model = model; self.effort = effort; self.address = address; self.positions = positions; self.billed = billed
    }
}

/// How a model says where to click.
public enum Positions: String, CaseIterable, Sendable { case automatic, pixels, thousandths }

public enum Coordinates {
    /// Qwen-VL and Gemini describe positions as 0 to 1000 across the picture, whatever its size.
    public static func usesThousandths(model: String) -> Bool {
        let m = model.lowercased()
        // Qwen 2.5 VL is the exception: it was trained on pixels.
        if m.contains("qwen2.5") || m.contains("qwen2_5") || m.contains("qwen-2.5") { return false }
        return m.contains("qwen") || m.contains("gemini") || m.contains("gemma")
    }
}
