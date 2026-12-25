import AppKit
import AVFoundation
import Foundation
import Security
import Speech
import TandemCore

@MainActor
final class Preferences: ObservableObject {
    private let store = UserDefaults.standard
    @Published var provider: Provider { didSet { store.set(provider.rawValue, forKey: "provider"); models = []; modelsProblem = nil; signInProblem = nil } }
    @Published private var chosenModels: [String: String] { didSet { store.set(chosenModels, forKey: "models") } }
    @Published private var addresses: [String: String] { didSet { store.set(addresses, forKey: "addresses") } }
    @Published var positions: Positions { didSet { store.set(positions.rawValue, forKey: "positions") } }
    @Published var effort: Effort { didSet { store.set(effort.rawValue, forKey: "effort") } }
    @Published var askAboutEverything: Bool { didSet { store.set(askAboutEverything, forKey: "askAboutEverything") } }
    /// Off by default, so nothing is ever charged by surprise.
    @Published var allowClaudeBilling: Bool {
        didSet { store.set(allowClaudeBilling, forKey: "allowClaudeBilling"); accounts[.claude] = nil; Task { await checkAccount(.claude) } }
    }
    @Published var listenOnOpen: Bool { didSet { store.set(listenOnOpen, forKey: "listenOnOpen") } }
    /// Off by default, because the microphone has to stay on to hear it.
    @Published var wakeWord: Bool { didSet { if Rehearsal.listener == nil { store.set(wakeWord, forKey: "wakeWord") }; if wakeWord { wakeProblem = nil } } }
    @Published var wakeProblem: String?
    /// While a task runs, only "stop" works without "Tandem" first. On by default, so other voices can't steer it.
    @Published var nameWhileWorking: Bool { didSet { store.set(nameWhileWorking, forKey: "nameWhileWorking") } }
    /// Saying this ends voice mode. Empty means only "stop" does.
    @Published var stopPhrase: String { didSet { store.set(stopPhrase, forKey: "stopPhrase") } }
    @Published var speakReplies: Bool { didSet { store.set(speakReplies, forKey: "speakReplies") } }
    @Published var showInDock: Bool { didSet { store.set(showInDock, forKey: "showInDock") } }

    @Published var speechModel: SpeechModel {
        didSet {
            store.set(speechModel.rawValue, forKey: "speechModel")
            if speechModel != .apple, speech.isDownloaded(speechModel) { Task { _ = try? await speech.transcriber(speechModel) } }
        }
    }
    let speech = SpeechModels()

    @Published private(set) var accounts: [Provider: ClaudeInstall.Account] = [:]
    @Published private(set) var signingIn: Provider?
    @Published private(set) var signInProblem: String?
    @Published private(set) var models: [ModelInfo] = []
    @Published private(set) var modelsProblem: String?
    @Published private(set) var loadingModels = false
    @Published private(set) var savedKeys: Set<Provider>
    private var cancelSignIn: (() -> Void)?

    init() {
        store.register(defaults: ["listenOnOpen": true, "showInDock": true, "nameWhileWorking": true])
        provider = Provider(rawValue: store.string(forKey: "provider") ?? "") ?? .claude
        chosenModels = store.dictionary(forKey: "models") as? [String: String] ?? [:]
        addresses = store.dictionary(forKey: "addresses") as? [String: String] ?? [:]
        positions = Positions(rawValue: store.string(forKey: "positions") ?? "") ?? .automatic
        effort = Effort(rawValue: store.string(forKey: "effort") ?? "") ?? .low
        speechModel = .chosen
        askAboutEverything = store.bool(forKey: "askAboutEverything")
        allowClaudeBilling = store.bool(forKey: "allowClaudeBilling")
        listenOnOpen = store.bool(forKey: "listenOnOpen")
        wakeWord = store.bool(forKey: "wakeWord")
        nameWhileWorking = store.bool(forKey: "nameWhileWorking")
        stopPhrase = store.string(forKey: "stopPhrase") ?? StopPhrase.standard
        speakReplies = store.bool(forKey: "speakReplies")
        showInDock = store.bool(forKey: "showInDock")
        savedKeys = Set(Provider.allCases.filter { $0.kind == .key && Keychain.exists($0.rawValue) })
    }

    var model: String {
        get { chosenModels[provider.rawValue] ?? (provider == .claude ? ClaudeModel.opus.rawValue : "") }
        set { chosenModels[provider.rawValue] = newValue }
    }
    var address: String {
        get { addresses[provider.rawValue] ?? provider.address }
        set { addresses[provider.rawValue] = newValue }
    }
    var choice: AIChoice {
        AIChoice(provider: provider, model: model, effort: effort, address: provider.kind == .local ? address : provider.address, positions: positions, billed: provider == .claude && isBilled(.claude) && allowClaudeBilling)
    }

    // MARK: the programs behind each account

    private static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tandem")
    private static let helper = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    private static var claude: ClaudeInstall? {
        let inside = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/claude.app/Contents/MacOS/claude")
        let own = URL(fileURLWithPath: NSHomeDirectory() + "/.local/bin/claude")
        let binary = [inside, own].first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? desktopClaude
        return binary.map { ClaudeInstall(binary: $0, home: support.appendingPathComponent("claude"), allowsBilling: UserDefaults.standard.bool(forKey: "allowClaudeBilling")) }
    }
    static var includesClaude: Bool { FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/Contents/Helpers/claude.app") }
    /// The newest Claude Code that the Claude desktop app keeps for itself, if Anthropic signed it.
    private static var desktopClaude: URL? {
        let files = FileManager.default, root = support.deletingLastPathComponent().appendingPathComponent("Claude/claude-code")
        func inside(_ u: URL) -> [URL] { (try? files.contentsOfDirectory(at: u, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? [] }
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        let apps = inside(root).flatMap(inside).map { $0.appendingPathComponent("claude.app") }.filter { files.fileExists(atPath: $0.path) }
        return apps.sorted { date($0) > date($1) }.first(where: isAnthropics)?.appendingPathComponent("Contents/MacOS/claude")
    }
    private static func isAnthropics(_ app: URL) -> Bool {
        var code: SecStaticCode?, rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple generic and certificate leaf[subject.OU] = \"Q6L2SF6YDW\"" as CFString, [], &rule) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), rule) == errSecSuccess
    }
    private static var codex: CodexInstall? { CodexInstall.find().map { CodexInstall(binary: $0, home: support.appendingPathComponent("codex")) } }
    static func isInstalled(_ p: Provider) -> Bool { p == .claude ? claude != nil : p == .chatgpt ? codex != nil : true }

    private func withCodex<T>(_ body: (Codex) async throws -> T) async throws -> T {
        guard let install = Self.codex else { throw ModelError("Install the ChatGPT app first. Codex, the part Tandem uses, comes with it.") }
        let codex = try Codex(install, helper: Self.helper, toolbox: nil)
        defer { codex.close() }
        try await codex.connect()
        return try await body(codex)
    }

    // MARK: signing in

    @discardableResult
    func checkAccount(_ p: Provider) async -> ClaudeInstall.Account {
        let found: ClaudeInstall.Account
        switch p {
        case .claude: found = await Self.claude?.account() ?? .signedOut
        case .chatgpt: found = (try? await withCodex { try await $0.account() }) ?? .signedOut
        default: return .signedOut
        }
        if accounts[p] != found { accounts[p] = found }
        return found
    }

    /// Signed in, but to an account charged per use rather than a plan.
    func isBilled(_ p: Provider) -> Bool { if case .other = accounts[p] { true } else { false } }
    /// Signed in to an account Tandem may use.
    func canUse(_ p: Provider) -> Bool { accounts[p] == .plan || (p == .claude && allowClaudeBilling && isBilled(p)) }

    /// The official program opens its own sign-in page. Tandem never sees a password or a token.
    func signIn(_ p: Provider, console: Bool = false) {
        guard signingIn == nil else { return }
        signingIn = p
        signInProblem = nil
        Task {
            do {
                if p == .claude {
                    guard let install = Self.claude else { throw ModelError("Install Claude Code first. Tandem uses it to reach your Claude account.") }
                    let login = try install.signIn(console: console && allowClaudeBilling)
                    cancelSignIn = { login.terminate() }
                    while login.isRunning { try await Task.sleep(for: .milliseconds(300)) }
                } else {
                    try await withCodex { codex in
                        cancelSignIn = { codex.close() }
                        try await codex.signIn { NSWorkspace.shared.open($0) }
                    }
                }
                await checkAccount(p)
                if !canUse(p), cancelSignIn != nil { signInProblem = "Sign-in didn’t finish. Try again." }
            } catch { if cancelSignIn != nil { signInProblem = error.localizedDescription } }
            cancelSignIn = nil
            signingIn = nil
            if p == provider { await loadModels() }
        }
    }
    func stopSignIn() { let c = cancelSignIn; cancelSignIn = nil; c?() }

    func signOut(_ p: Provider) {
        Task {
            do {
                if p == .claude { if let i = Self.claude { try await Task.detached { try i.signOut() }.value } }
                else { try await withCodex { try await $0.signOut() } }
            } catch { signInProblem = error.localizedDescription }
            await checkAccount(p)
        }
    }

    // MARK: models

    func loadModels() async {
        let p = provider
        guard p != .claude else { return }
        if p == .chatgpt, accounts[p] != .plan { return }
        if p.kind == .key, !savedKeys.contains(p) { return }
        loadingModels = true
        defer { loadingModels = false }
        do {
            let list = p == .chatgpt ? try await withCodex { try await $0.models() } : try await ChatAPI.models(address: choice.address, key: Keychain.read(p.rawValue), provider: p)
            guard p == provider else { return }
            models = list
            modelsProblem = list.isEmpty ? "\(p.title) has no models yet." : nil
            // Codex already lists its recommended model first.
            if model.isEmpty, p.kind != .key, let first = list.first(where: { $0.problem == nil }) { model = first.id }
        } catch {
            guard p == provider else { return }
            models = []
            modelsProblem = error is URLError ? "\(p.title) isn’t answering at \(choice.address)." : error.localizedDescription
        }
    }

    // MARK: getting to work

    /// What's missing before the chosen AI can work, or nil when it's ready.
    func problem() async -> String? {
        let p = provider
        if p.kind == .account {
            guard Self.isInstalled(p) else { return p == .claude ? "Install Claude Code first. Tandem uses it to reach your Claude account." : "Install the ChatGPT app first." }
            if !canUse(p) { await checkAccount(p) }
            if canUse(p) { return nil }
            switch accounts[p] {
            case .other: return p == .claude ? "This Claude account is billed per use. Allow that in Settings, or sign in with a plan." : "\(p.title) isn’t signed in with a plan. Sign in again in Settings."
            default: return "Sign in to \(p.title) first."
            }
        }
        if p.kind == .key, !savedKeys.contains(p) { return "Add your \(p.title) key first." }
        if model.isEmpty { return "Choose a model for \(p.title) first." }
        if let why = models.first(where: { $0.id == model })?.problem { return "\(model) \(why). Choose another model." }
        return nil
    }

    /// Whether the last check found everything in place. Quick, for deciding what to show.
    var looksReady: Bool {
        switch provider.kind {
        case .account: canUse(provider)
        case .local: !model.isEmpty
        case .key: savedKeys.contains(provider) && !model.isEmpty
        }
    }

    func makeAssistant(toolbox: Toolbox, onText: @escaping (String) -> Void) async throws -> Assistant {
        switch provider {
        case .claude:
            guard let install = Self.claude else { throw ModelError("Install Claude Code first. Tandem uses it to reach your Claude account.") }
            return try ClaudeCode(install, helper: Self.helper, model: model, effort: effort, toolbox: toolbox, allowAPIKey: choice.billed, onText: onText)
        case .chatgpt:
            guard let install = Self.codex else { throw ModelError("Install the ChatGPT app first.") }
            let codex = try Codex(install, helper: Self.helper, model: model, effort: effort, toolbox: toolbox, onText: onText)
            do {
                try await codex.connect()
                guard try await codex.account() == .plan else { accounts[.chatgpt] = .signedOut; throw ModelError("Sign in to ChatGPT in Settings first.") }
            } catch { codex.close(); throw error }
            return codex
        default:
            return try ChatAPI(address: choice.address, key: Keychain.read(provider.rawValue), model: model, positions: positions, toolbox: toolbox)
        }
    }

    // MARK: keys

    func saveKey(_ key: String) -> Bool {
        guard Keychain.write(key.trimmingCharacters(in: .whitespacesAndNewlines), provider.rawValue) else { return false }
        savedKeys.insert(provider)
        return true
    }
    func removeKey() { Keychain.remove(provider.rawValue); savedKeys.remove(provider); models = [] }
}

enum Keychain {
    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.tandem.mac", kSecAttrAccount: name]
    }
    static func exists(_ name: String) -> Bool { SecItemCopyMatching(query(name) as CFDictionary, nil) == errSecSuccess }
    static func read(_ name: String) -> String? {
        var out: CFTypeRef?
        let q = query(name).merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ s: String, _ name: String) -> Bool {
        remove(name)
        return SecItemAdd(query(name).merging([kSecValueData: Data(s.utf8)]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
    static func remove(_ name: String) { SecItemDelete(query(name) as CFDictionary) }
}

enum Permission: String, CaseIterable, Identifiable {
    case screen, control, microphone
    var id: String { rawValue }
    var title: String {
        switch self { case .screen: "See your screen"; case .control: "Click and type"; case .microphone: "Hear you" }
    }
    var detail: String {
        switch self {
        case .screen: "Screen Recording. Pictures are taken only while it's working on something you asked for."
        case .control: "Accessibility. Also how it checks a button's name before pressing it."
        case .microphone: SpeechModel.chosen == .apple ? "Microphone and Speech Recognition. Optional, since you can always type." : "Microphone. Optional, since you can always type."
        }
    }
    var granted: Bool {
        switch self {
        case .screen: CGPreflightScreenCaptureAccess()
        case .control: AXIsProcessTrusted()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && (SpeechModel.chosen != .apple || SFSpeechRecognizer.authorizationStatus() == .authorized)
        }
    }
    @MainActor func request() async {
        let pane: String
        switch self {
        case .screen:
            if CGRequestScreenCaptureAccess() { return }
            pane = "Privacy_ScreenCapture"
        case .control:
            // The system's own dialog has the button that leads to Settings.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            return
        case .microphone:
            if await Listener().authorize(.chosen) { return }
            pane = "Privacy_Microphone"
        }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}
