import CoreAudio
import Foundation

/// Tells whether this Mac is playing sound that the microphone could pick up, such as a video.
/// It measures loudness and keeps nothing. Some apps hold the sound output open while silent, so asking who's "playing" isn't enough.
@MainActor
final class Playback {
    private var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var output = AudioObjectID(kAudioObjectUnknown)
    private let meter = Meter()
    private(set) var isMeasuring = false
    /// The tap couldn't be made, so any app with the output open counts as playing.
    private(set) var isGuessing = false

    /// Quiet gaps between sentences don't count as the end.
    nonisolated static let gap = 3.0
    nonisolated static let threshold: Float = 0.0015

    /// Loudness of what's playing now, from 0 to 1.
    var level: Float { meter.level }

    var isOn: Bool {
        guard Self.reachesTheRoom else { return false }
        return isGuessing ? Self.someoneHasTheOutput : meter.isPlaying
    }
    /// Whether any sound at all came out since then, however short.
    func made(soundSince date: Date) -> Bool { Self.reachesTheRoom && meter.lastSound > date }
    /// Tandem's own voice isn't something else playing.
    func forget() { meter.reset() }

    /// Starts measuring, or starts over if you've switched to another speaker. Cheap to call often.
    func start(only pid: pid_t? = nil) {
        let now = Self.system(kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown))
        if isMeasuring || isGuessing { if now == output { return }; stop() }
        output = now
        let all = CATapDescription(stereoGlobalTapButExcludeProcesses: [Self.object(for: getpid())].compactMap { $0 })
        var description = all
        // For tests: only that program, and silenced.
        if let pid, let o = Self.object(for: pid) { description = CATapDescription(stereoMixdownOfProcesses: [o]); description.muteBehavior = .muted }
        description.isPrivate = true
        description.name = "Tandem"
        guard let uid = Self.uid(of: output), AudioHardwareCreateProcessTap(description, &tap) == noErr else { return giveUp() }
        let whole: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Tandem", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(whole as CFDictionary, &device) == noErr else { return giveUp() }
        let meter = meter
        guard AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil, { _, input, _, _, _ in meter.add(input) }) == noErr, AudioDeviceStart(device, proc) == noErr else { return giveUp() }
        isMeasuring = true
    }

    func stop() {
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil; device = AudioObjectID(kAudioObjectUnknown); tap = AudioObjectID(kAudioObjectUnknown)
        isMeasuring = false; isGuessing = false
        meter.reset()
    }
    private func giveUp() { stop(); isGuessing = true }

    /// Written on the sound thread, read on the main one.
    private final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private var now: Float = 0, last = Date.distantPast
        /// Loud time in this stretch of sound, so a chime doesn't count as a video.
        private var loud = 0.0
        var level: Float { lock.withLock { now } }
        var lastSound: Date { lock.withLock { last } }
        var isPlaying: Bool { lock.withLock { loud > 1 && Date().timeIntervalSince(last) < Playback.gap } }
        func reset() { lock.withLock { now = 0; last = .distantPast; loud = 0 } }
        func add(_ list: UnsafePointer<AudioBufferList>) {
            var sum: Float = 0, count = 0
            for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)) {
                guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let n = Int(b.mDataByteSize) / MemoryLayout<Float>.size
                for i in 0..<n { sum += d[i] * d[i] }
                count += n
            }
            guard count > 0 else { return }
            let rms = (sum / Float(count)).squareRoot()
            lock.withLock {
                now = rms
                guard rms > Playback.threshold else { return }
                let t = Date(), since = t.timeIntervalSince(last)
                loud = since < Playback.gap ? loud + min(since, 0.1) : 0
                last = t
            }
        }
    }

    // MARK: asking macOS

    /// Not with the sound off, or through wired headphones.
    private static var reachesTheRoom: Bool {
        let out = system(kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown))
        guard out != kAudioObjectUnknown else { return false }
        if read(out, kAudioDevicePropertyMute, UInt32(0), kAudioObjectPropertyScopeOutput) == 1 { return false }
        return read(out, kAudioDevicePropertyDataSource, UInt32(0), kAudioObjectPropertyScopeOutput) != 0x6864_706E  // 'hdpn'
    }
    private static var someoneHasTheOutput: Bool {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n) == noErr else { return false }
        var all = [AudioObjectID](repeating: 0, count: Int(n) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &all) == noErr else { return false }
        let me = object(for: getpid())
        return all.contains { $0 != me && read($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) == 1 }
    }
    private static func object(for pid: pid_t) -> AudioObjectID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = pid, o = AudioObjectID(kAudioObjectUnknown), n = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<pid_t>.size), &pid, &n, &o) == noErr && o != kAudioObjectUnknown ? o : nil
    }
    private static func uid(of o: AudioObjectID) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var s: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &s) == noErr ? s?.takeRetainedValue() as String? : nil
    }
    private static func system(_ what: AudioObjectPropertySelector, _ otherwise: UInt32) -> UInt32 { read(AudioObjectID(kAudioObjectSystemObject), what, otherwise) ?? otherwise }
    private static func read(_ o: AudioObjectID, _ what: AudioObjectPropertySelector, _ blank: UInt32, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var v = blank, n = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? v : nil
    }
}
