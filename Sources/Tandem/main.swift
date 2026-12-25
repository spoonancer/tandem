import AppKit
import AVFoundation
import SwiftUI
import TandemCore

let arguments = CommandLine.arguments
// Claude Code and Codex start Tandem this way to reach the tools in the running app.
if arguments.count == 3, arguments[1] == "--bridge" {
    ToolServer.bridge(to: arguments[2])
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    if let i = arguments.firstIndex(of: "--snapshots"), i + 1 < arguments.count {
        app.setActivationPolicy(.prohibited)
        Snapshots.write(to: URL(fileURLWithPath: arguments[i + 1]))
        exit(0)
    }
    // Times a speech model on a sound file: --hear parakeet|whisper file.wav [folder for the models]
    if let i = arguments.firstIndex(of: "--hear"), i + 2 < arguments.count, let model = SpeechModel(rawValue: arguments[i + 1]) {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let speech = i + 3 < arguments.count ? SpeechModels(root: URL(fileURLWithPath: arguments[i + 3])) : SpeechModels()
            do {
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: arguments[i + 2]))
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
                try file.read(into: buffer)
                let raw = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
                let sound = Listener.prepare(raw, file.processingFormat.sampleRate)
                var start = Date()
                if !speech.isDownloaded(model) { speech.download(model) }
                var last = ""
                while speech.states[model] != .ready {
                    let now = "\(speech.states[model]!)"
                    if now != last, Int(Date().timeIntervalSince(start) * 2) % 10 == 0 || !now.hasPrefix("downloading") { print(now); last = now }
                    if case .failed = speech.states[model] { exit(1) }
                    if speech.isDownloaded(model) { _ = try await speech.transcriber(model) }
                    try await Task.sleep(for: .milliseconds(200))
                }
                print(String(format: "ready after %.1f s", Date().timeIntervalSince(start)))
                let ai = try await speech.transcriber(model)
                for _ in 0..<2 {
                    start = Date()
                    let text = Transcript.clean(try await ai.transcribe(sound))
                    print(String(format: "%.2f s: ", Date().timeIntervalSince(start)) + text)
                }
                print("silence: \"\(Transcript.clean(try await ai.transcribe([Float](repeating: 0, count: 32000))))\"")
            } catch { print("failed: \(error)"); exit(1) }
            exit(0)
        }
        app.run()
    }
    // Updates without opening anything: --update
    // Prints how loud this Mac's own sound is for five seconds: --playing [process to measure, silenced]
    if let i = arguments.firstIndex(of: "--playing") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let playback = Playback()
            playback.start(only: i + 1 < arguments.count ? pid_t(arguments[i + 1]) : nil)
            print(playback.isMeasuring ? "measuring" : "guessing")
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(500))
                print(String(format: "%.4f %@", playback.level, playback.isOn ? "playing" : "quiet")); fflush(stdout)
            }
            playback.stop()
            exit(0)
        }
    }
    // Films the pointer against real clicks, sent only to a window of its own: --pointer [folder for pictures]
    if let i = arguments.firstIndex(of: "--pointer") {
        app.setActivationPolicy(.accessory)
        Task { @MainActor in await PointerCheck().run(folder: i + 1 < arguments.count ? arguments[i + 1] : nil); exit(0) }
        app.run()
    }
    if arguments.contains("--update") {
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let updater = Updater()
            await updater.check()
            print("\(Updater.current): \(updater.state)")
            guard case .ready = updater.state else { exit(1) }
            do { try updater.install(); print("installed") } catch { print("not installed: \(error.localizedDescription)"); exit(1) }
            exit(0)
        }
        app.run()
    }
    if arguments.contains("--check") {
        app.setActivationPolicy(.prohibited)
        for p in Permission.allCases { print("\(p.title): \(p.granted ? "on" : "off")") }
        Task { @MainActor in
            let hands = MacHands()
            hands.begin()
            do {
                // The picture stays in memory and is thrown away.
                let start = Date()
                let (jpeg, g) = try await hands.look()
                let closeUp = try await hands.zoom(CGRect(x: 0, y: 0, width: 300, height: 200), g)
                func size(_ d: Data) -> String { NSBitmapImageRep(data: d).map { "\($0.pixelsWide)x\($0.pixelsHigh)" } ?? "unreadable" }
                print("Screen \(Int(g.display.width))x\(Int(g.display.height)), sent as \(size(jpeg)), \(jpeg.count / 1024) KB. Close-up \(size(closeUp)). Took \(String(format: "%.2f", Date().timeIntervalSince(start))) s.")
            } catch { print("Screen capture failed: \(error.localizedDescription)") }
            exit(0)
        }
        app.run()
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(UserDefaults.standard.object(forKey: "showInDock") as? Bool ?? true ? .regular : .accessory)
    withExtendedLifetime(delegate) { app.run() }
}
