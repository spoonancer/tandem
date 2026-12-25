import Combine
import SwiftUI
import TandemCore

/// A plain object rather than @State, which needs full Xcode to build on recent SDKs.
@MainActor
final class SettingsForm: ObservableObject {
    @Published var key = ""
    @Published var keyProblem = false
    @Published var refresh = 0
}

struct SettingsView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var form: SettingsForm
    let updater: Updater
    private let tick = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()
    private var provider: Provider { preferences.provider }

    var body: some View {
        Form {
            Section {
                Picker("AI", selection: $preferences.provider) {
                    Section("Sign in, uses your plan") { choices(.account) }
                    Section("Runs on this Mac or your network") { choices(.local) }
                    Section("API key, billed per use") { choices(.key) }
                }
                switch provider.kind {
                case .account: account
                case .local: server
                case .key: key
                }
                if provider.kind == .account {
                    Picker("Thinking", selection: $preferences.effort) {
                        Text("Quick").tag(Effort.low); Text("Balanced").tag(Effort.medium); Text("Careful").tag(Effort.high)
                    }
                } else {
                    Picker(selection: $preferences.positions) {
                        Text("Automatic").tag(Positions.automatic); Text("Pixels").tag(Positions.pixels); Text("0 to 1000").tag(Positions.thousandths)
                    } label: { Text("Click positions"); Text("Change this if clicks land in the wrong place.") }
                }
            } footer: { note(privacy) }
            SpeechSection(preferences: preferences, speech: preferences.speech)
            Section("Permissions") {
                ForEach(Permission.allCases) { p in
                    LabeledContent {
                        if p.granted { Label("On", systemImage: "checkmark").foregroundStyle(.secondary) }
                        else { Button("Turn on…") { Task { await p.request(); form.refresh += 1 } } }
                    } label: { Text(p.title); Text(p.detail) }
                }
            }
            .id(form.refresh)
            Section {
                Toggle(isOn: $preferences.askAboutEverything) { Text("Ask before every click and keystroke"); Text("Otherwise it asks before sending, buying, deleting and similar steps.") }
                Toggle(isOn: $preferences.showInDock) { Text("Show in Dock"); Text("Tandem stays in the menu bar either way.") }
            } header: { Text("Behavior") } footer: { note("Press ⌃⌥Space to open Tandem. Press Esc to stop it.") }
            UpdateSection(updater: updater)
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 700)
        .onReceive(tick) { _ in form.refresh += 1 }
        .task(id: provider) {
            if provider.kind == .account { await preferences.checkAccount(provider) }
            await preferences.loadModels()
        }
    }

    private func choices(_ kind: Provider.Kind) -> some View {
        ForEach(Provider.allCases.filter { $0.kind == kind }) { Text($0.title).tag($0) }
    }
    private func note(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: signing in

    @ViewBuilder private var account: some View {
        LabeledContent {
            if !Preferences.isInstalled(provider) {
                if provider == .chatgpt { Link("Get the ChatGPT app", destination: URL(string: "https://chatgpt.com/download")!) } else { Link("Get Claude Code", destination: URL(string: "https://claude.com/product/claude-code")!) }
            } else if preferences.signingIn == provider {
                HStack { ProgressView().controlSize(.small); Text("Finish in your browser").foregroundStyle(.secondary); Button("Cancel") { preferences.stopSignIn() } }
            } else {
                switch preferences.accounts[provider] {
                case .plan: HStack { Label("Signed in", systemImage: "checkmark").foregroundStyle(.secondary); Button("Sign out") { preferences.signOut(provider) } }
                case .other: HStack { Label("Billed per use", systemImage: "dollarsign.circle").foregroundStyle(.secondary); Button("Sign out") { preferences.signOut(provider) } }
                case nil: ProgressView().controlSize(.small)
                case .signedOut where provider == .claude && preferences.allowClaudeBilling:
                    Menu("Sign in…") {
                        Button("With your Claude plan") { preferences.signIn(.claude) }
                        Button("With a Console account, billed per use") { preferences.signIn(.claude, console: true) }
                    }.fixedSize().disabled(preferences.signingIn != nil)
                default: Button("Sign in…") { preferences.signIn(provider) }.buttonStyle(.borderedProminent).disabled(preferences.signingIn != nil)
                }
            }
        } label: {
            Text("\(provider.title) account")
            Text(provider == .claude ? Preferences.includesClaude ? "Runs through Claude Code, included in Tandem." : "Runs through Claude Code, installed on this Mac." : "Runs through Codex, included in the ChatGPT app.")
        }
        if let p = preferences.signInProblem { Text(p).foregroundStyle(.red) }
        if provider == .claude {
            Toggle(isOn: $preferences.allowClaudeBilling) { Text("Allow accounts billed per use"); Text("Lets Claude Code use a Claude Console account or your own API key. Each request then costs money, outside any plan.") }
            if preferences.isBilled(.claude), !preferences.allowClaudeBilling { Text("This account is billed per use, so Tandem won’t use it until you allow that.").foregroundStyle(.secondary) }
        }
        if provider == .claude {
            Picker("Model", selection: Binding { preferences.model } set: { preferences.model = $0 }) {
                Text("Opus 5.6, most capable").tag(ClaudeModel.opus.rawValue)
                Text("Sonnet 5.6, goes easier on your limits").tag(ClaudeModel.sonnet.rawValue)
                Text("Haiku 5.5, lightest").tag(ClaudeModel.haiku.rawValue)
            }
        } else if preferences.accounts[provider] == .plan { modelPicker }
    }

    // MARK: local and keyed

    @ViewBuilder private var server: some View {
        TextField("Address", text: Binding { preferences.address } set: { preferences.address = $0 }).onSubmit { Task { await preferences.loadModels() } }
        modelPicker
    }

    @ViewBuilder private var key: some View {
        if preferences.savedKeys.contains(provider) {
            LabeledContent("\(provider.title) key") { HStack { Text("Saved in your keychain").foregroundStyle(.secondary); Button("Remove") { preferences.removeKey() } } }
            modelPicker
        } else {
            LabeledContent("\(provider.title) key") {
                HStack {
                    SecureField("", text: $form.key, prompt: Text("Paste your key")).labelsHidden().onSubmit(save)
                    Button("Save", action: save).disabled(form.key.isEmpty)
                }
            }
            if form.keyProblem { Text("The keychain wouldn’t save that key. Unlock it and try again.").foregroundStyle(.red) }
            if let page = provider.keyPage { Link("Get a key from \(provider.title)", destination: page) }
        }
    }

    @ViewBuilder private var modelPicker: some View {
        LabeledContent("Model") {
            HStack {
                if preferences.loadingModels { ProgressView().controlSize(.small) }
                Picker("Model", selection: Binding { preferences.model } set: { preferences.model = $0 }) {
                    if preferences.model.isEmpty { Text("Choose…").tag("") }
                    else if !preferences.models.contains(where: { $0.id == preferences.model }) { Text(preferences.model).tag(preferences.model) }
                    ForEach(preferences.models) { m in Text(m.problem.map { "\(m.id) (\($0))" } ?? m.id).tag(m.id) }
                }
                .labelsHidden()
                Button { Task { await preferences.loadModels() } } label: { Image(systemName: "arrow.clockwise") }.help("Check again")
            }
        }
        if let p = preferences.modelsProblem { Text(p).foregroundStyle(.secondary) }
    }

    private var privacy: String {
        switch provider {
        case .claude where preferences.choice.billed: return "While it works, pictures of your whole screen go to Anthropic or the cloud provider you set up, and each request is charged to your account."
        case .claude: return "While it works, pictures of your whole screen go to Anthropic. It counts toward your Claude plan’s limits and never uses an API key."
        case .chatgpt: return "While it works, pictures of your whole screen go to OpenAI. It counts toward your ChatGPT plan’s limits and never uses an API key."
        case .ollama: return "Pictures of your screen go only to the address above. Pick a model that can see and use tools, and set Ollama’s context length to 16K or more."
        case .lmstudio, .custom: return "Pictures of your screen go only to the address above. Pick a model that can see and use tools, with a context length of 16K or more."
        default: return "While it works, pictures of your whole screen go to \(provider.title), and \(provider.title) charges your key for each use."
        }
    }

    private func save() {
        form.keyProblem = !preferences.saveKey(form.key)
        if !form.keyProblem { form.key = ""; Task { await preferences.loadModels() } }
    }
}

struct UpdateSection: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Section("Updates") {
            LabeledContent {
                if updater.isAvailable { control }
            } label: { Text("Tandem \(Updater.current.description)"); Text(detail) }
            if updater.isAvailable { Toggle(isOn: $updater.automatic) { Text("Update automatically"); Text("Checks GitHub once a day, and restarts only while Tandem is hidden and idle.") } }
        }
    }
    @ViewBuilder private var control: some View {
        switch updater.state {
        case .checking, .downloading: ProgressView().controlSize(.small)
        case .ready: Button("Restart to update") { updater.restart() }.buttonStyle(.borderedProminent)
        default: Button("Check now") { Task { await updater.check() } }
        }
    }
    private var detail: String {
        guard updater.isAvailable else { return "You built this copy yourself, so it doesn’t update itself." }
        switch updater.state {
        case .idle: return "No newer version found."
        case .checking: return "Checking for a newer version."
        case .downloading(let v): return "Downloading \(v)."
        case .ready(let v): return "\(v) is downloaded."
        case .failed(let why): return why
        }
    }
}

struct SpeechSection: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var speech: SpeechModels

    var body: some View {
        Section {
            Picker(selection: $preferences.speechModel) {
                ForEach(SpeechModel.allCases) { Text($0.title).tag($0) }
            } label: { Text("Speech to text"); Text(preferences.speechModel.detail) }
            if preferences.speechModel != .apple { status(preferences.speechModel) }
            Toggle(isOn: $preferences.wakeWord) { Text("Start when I say “Tandem”"); Text("Keeps your microphone on to hear it, which can make Bluetooth headphones sound worse. What it hears stays on this Mac.") }
            if let p = preferences.wakeProblem { Text(p).foregroundStyle(.red) }
            TextField(text: $preferences.stopPhrase, prompt: Text("Off")) { Text("Stop when I say"); Text("Ends voice mode and hides Tandem, which keeps running. “Stop listening” always works too.") }
            if let p = StopPhrase.problem(with: preferences.stopPhrase) { Text(p).foregroundStyle(.red) }
            Toggle(isOn: $preferences.nameWhileWorking) { Text("Say “Tandem” to interrupt a task"); Text("In voice mode, you can correct a task or line up the next one while it runs. Turn this off to do it without the name, but then anyone talking nearby can too. “Stop” never needs it.") }
            Toggle("Start listening when the bar opens", isOn: $preferences.listenOnOpen)
            Toggle("Read replies aloud", isOn: $preferences.speakReplies)
        } header: { Text("Voice") } footer: {
            Text(speech.isDownloaded(preferences.speechModel) ? "Your voice is turned into text on this Mac and never leaves it." : "Tandem uses Apple’s until this one is downloaded. All of them run on this Mac, so your voice never leaves it.")
                .foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func status(_ m: SpeechModel) -> some View {
        switch speech.states[m] ?? .missing {
        case .missing: LabeledContent("Not downloaded") { Button("Download") { speech.download(m) }.buttonStyle(.borderedProminent) }
        case .downloading(let f):
            LabeledContent("Downloading") { HStack { ProgressView(value: f).frame(width: 140); Text(f, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary); Button("Cancel") { speech.cancel(m) } } }
        case .preparing: LabeledContent("Getting it ready") { ProgressView().controlSize(.small) }
        case .ready: LabeledContent("Downloaded") { Button("Remove") { speech.remove(m) } }
        case .failed(let why): LabeledContent { Button("Try again") { speech.download(m) } } label: { Text("That didn’t work"); Text(why) }
        }
    }
}
