import Combine
import FluidAudio
import Foundation
import WhisperKit

enum SpeechModel: String, CaseIterable, Identifiable {
    case apple, parakeet, whisper
    var id: String { rawValue }
    var title: String {
        switch self { case .apple: "Apple"; case .parakeet: "Parakeet v3"; case .whisper: "Whisper Large v3 Turbo" }
    }
    var detail: String {
        switch self {
        case .apple: "Built into macOS. Nothing to download."
        case .parakeet: "Fastest. 25 European languages. About 500 MB."
        case .whisper: "Most languages, a little slower. About 630 MB."
        }
    }
    static var chosen: SpeechModel { SpeechModel(rawValue: UserDefaults.standard.string(forKey: "speechModel") ?? "") ?? .apple }
}

/// Turns 16 kHz sound into text.
protocol Transcriber: Sendable {
    func transcribe(_ samples: [Float]) async throws -> String
}

actor Parakeet: Transcriber {
    private let manager: AsrManager
    init(_ folder: URL, progress: ProgressHandler? = nil) async throws {
        let models = try await AsrModels.downloadAndLoad(to: folder, version: .v3, progressHandler: progress)
        manager = AsrManager(config: .default)
        try await manager.loadModels(models)
    }
    func transcribe(_ samples: [Float]) async throws -> String {
        var state = TdtDecoderState.make()
        return try await manager.transcribe(samples, decoderState: &state).text
    }
}

actor Whisper: Transcriber {
    private let kit: WhisperKit
    static let variant = "openai_whisper-large-v3-v20240930_626MB"  // OpenAI's Large v3 Turbo, compressed by Argmax
    init(model: URL, base: URL) async throws {
        kit = try await WhisperKit(WhisperKitConfig(downloadBase: base, modelFolder: model.path, tokenizerFolder: base, verbose: false, logLevel: .none, prewarm: false, load: true, download: false))
    }
    func transcribe(_ samples: [Float]) async throws -> String {
        let options = DecodingOptions(task: .transcribe, detectLanguage: true, skipSpecialTokens: true, withoutTimestamps: true)
        let result: [TranscriptionResult] = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        return result.map(\.text).joined(separator: " ")
    }
}

/// Downloads the speech models, keeps the chosen one loaded, and says how that's going.
@MainActor
final class SpeechModels: ObservableObject {
    enum State: Equatable { case missing, downloading(Double), preparing, ready, failed(String) }
    @Published private(set) var states: [SpeechModel: State] = [:]
    private var loading: [SpeechModel: Task<any Transcriber, Error>] = [:]
    private let root: URL

    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tandem/speech")) {
        self.root = root
        for m in SpeechModel.allCases { states[m] = m == .apple || isDownloaded(m) ? .ready : .missing }
    }

    /// Everything for one model lives in one folder, so removing it leaves nothing behind.
    private func folder(_ m: SpeechModel) -> URL { root.appendingPathComponent(m.rawValue) }
    private func marker(_ m: SpeechModel) -> URL { folder(m).appendingPathComponent("complete") }
    func isDownloaded(_ m: SpeechModel) -> Bool { m == .apple || FileManager.default.fileExists(atPath: marker(m).path) }

    func download(_ m: SpeechModel) {
        guard m != .apple, loading[m] == nil else { return }
        states[m] = .downloading(0)
        Task {
            do { _ = try await start(m).value } catch is CancellationError { states[m] = .missing } catch {
                // Stopping a download can surface as any number of errors.
                if states[m] != .missing { states[m] = .failed(error is URLError ? "The download stopped. Check your connection and try again." : error.localizedDescription) }
            }
        }
    }

    func cancel(_ m: SpeechModel) { states[m] = .missing; loading[m]?.cancel(); loading[m] = nil }

    func remove(_ m: SpeechModel) {
        guard m != .apple else { return }
        cancel(m)
        try? FileManager.default.removeItem(at: folder(m))
    }

    /// Loads the model if it isn't already. Never downloads unless you asked for that.
    func transcriber(_ m: SpeechModel) async throws -> any Transcriber {
        guard isDownloaded(m) else { throw CocoaError(.fileNoSuchFile) }
        for other in SpeechModel.allCases where other != m && isDownloaded(other) { loading[other] = nil }
        return try await start(m).value
    }

    private func start(_ m: SpeechModel) -> Task<any Transcriber, Error> {
        if let t = loading[m] { return t }
        let have = isDownloaded(m), folder = folder(m), marker = marker(m)
        if have { states[m] = .preparing }
        let report: @Sendable (Double) -> Void = { f in
            Task { @MainActor [weak self] in
                guard let self, case .downloading(let old) = states[m] else { return }
                states[m] = f >= 1 ? .preparing : .downloading(max(old, f))
            }
        }
        let task = Task.detached { () async throws -> any Transcriber in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let made: any Transcriber
            if m == .parakeet {
                let name = AsrModels.defaultCacheDirectory(for: .v3).lastPathComponent
                made = try await Parakeet(folder.appendingPathComponent(name)) { report($0.fractionCompleted * 2) }  // the second half is preparing
            } else {
                let saved = folder.appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(Whisper.variant)")
                let model = have ? saved : try await WhisperKit.download(variant: Whisper.variant, downloadBase: folder) { report($0.fractionCompleted) }
                try Task.checkCancellation()
                report(1)
                made = try await Whisper(model: model, base: folder)
            }
            try Task.checkCancellation()
            // The first run is slow while macOS fits the model to this Mac. Get that over with now.
            _ = try? await made.transcribe([Float](repeating: 0, count: 16000))
            try Data().write(to: marker)
            return made
        }
        loading[m] = task
        Task {
            do { _ = try await task.value; if loading[m] == task { states[m] = .ready } } catch { if loading[m] == task { loading[m] = nil; if have { states[m] = .failed(error.localizedDescription) } } }
        }
        return task
    }
}
