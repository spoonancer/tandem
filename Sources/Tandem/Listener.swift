import AVFoundation
import FluidAudio
import Speech
import TandemCore

/// Turns speech into text on this Mac. The recording stays in memory and never leaves it.
final class Listener: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapped = false
    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 48000.0
    static let longest = 120.0

    enum Problem: LocalizedError {
        case denied(needsSpeech: Bool), unavailable, noMicrophone
        var errorDescription: String? {
            switch self {
            case .denied(let speech): "I need permission to hear you. Turn on Microphone\(speech ? " and Speech Recognition" : "") for Tandem in System Settings, or type instead."
            case .unavailable: "Apple's on-device speech isn't available for your language yet. Choose Parakeet or Whisper in Settings, or type instead."
            case .noMicrophone: "I can't find a microphone. You can type instead."
            }
        }
    }

    static func authorize(_ model: SpeechModel) async -> Bool {
        // Only Apple's recognizer needs the Speech Recognition permission.
        if model == .apple {
            let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
            guard speech else { return false }
        }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// `onText` is called only for Apple's recognizer, which writes as you talk. The others read `recording()`.
    func start(_ model: SpeechModel, onText: @escaping @Sendable (String) -> Void, onSound: @escaping @Sendable (_ rms: Float, _ seconds: Double) -> Void) throws {
        stop()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem.noMicrophone }
        lock.withLock { samples = []; rate = format.sampleRate }
        var request: SFSpeechAudioBufferRecognitionRequest?
        if model == .apple {
            guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw Problem.unavailable }
            let r = SFSpeechAudioBufferRecognitionRequest()
            r.requiresOnDeviceRecognition = true
            r.shouldReportPartialResults = true
            r.taskHint = .search
            request = r
            task = recognizer.recognitionTask(with: r) { result, _ in if let result { onText(result.bestTranscription.formattedString) } }
        }
        self.request = request
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request?.append(buffer)
            guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let chunk = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
            var sum: Float = 0
            for x in chunk { sum += x * x }
            if model != .apple, let self { self.lock.withLock { if Double(self.samples.count) < self.rate * Self.longest { self.samples.append(contentsOf: chunk) } } }
            onSound((sum / Float(chunk.count)).squareRoot(), Double(chunk.count) / format.sampleRate)
        }
        tapped = true
        engine.prepare()
        do { try engine.start() } catch { stop(); throw Problem.noMicrophone }
    }

    /// Everything heard so far, at the 16 kHz the models expect.
    func recording() -> [Float] {
        let (raw, rate) = lock.withLock { (samples, rate) }
        return Self.prepare(raw, rate)
    }

    static func prepare(_ raw: [Float], _ rate: Double) -> [Float] {
        guard !raw.isEmpty, var out = try? AudioConverter(sampleRate: 16000).resample(raw, from: rate) else { return [] }
        // The models want at least a second.
        if out.count < 16000 { out += [Float](repeating: 0, count: 16000 - out.count) }
        return out
    }

    func stop() {
        if engine.isRunning { engine.stop() }
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }
}
