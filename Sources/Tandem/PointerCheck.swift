import AppKit
import CoreMedia
import ScreenCaptureKit
import TandemCore

/// Films Tandem's pointer while the real toolbox clicks in a window of its own, then compares what was on screen with when each press was sent.
/// Only Tandem's windows are filmed, and no press leaves this process.
@MainActor
final class PointerCheck {
    private let area = CGRect(x: 0, y: 0, width: 900, height: 560)

    /// The real hands, minus the screenshot of your screen.
    private final class TestHands: Hands {
        let real: MacHands, geometry: ScreenGeometry
        init(_ real: MacHands, _ g: ScreenGeometry) { self.real = real; geometry = g }
        func look() async throws -> (jpeg: Data, geometry: ScreenGeometry) { (Data(), geometry) }
        func zoom(_ region: CGRect, _ g: ScreenGeometry) async throws -> Data { Data() }
        func approach(_ a: Action, _ g: ScreenGeometry) async { await real.approach(a, g) }
        func target(for a: Action, _ g: ScreenGeometry) async -> Target { await real.target(for: a, g) }
        func perform(_ a: Action, _ g: ScreenGeometry) async throws -> String? { try await real.perform(a, g) }
    }

    private final class Film: NSObject, SCStreamOutput, @unchecked Sendable {
        let lock = NSLock()
        var frames: [(time: Double, width: Int, height: Int, row: Int, bytes: [UInt8])] = []
        func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
            guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  info[.status] as? Int == SCFrameStatus.complete.rawValue, let shown = info[.displayTime] as? UInt64, let image = b.imageBuffer else { return }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let row = CVPixelBufferGetBytesPerRow(image), h = CVPixelBufferGetHeight(image)
            let bytes = Array(UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(image)!, count: row * h))
            lock.withLock { frames.append((Self.seconds(shown), CVPixelBufferGetWidth(image), h, row, bytes)) }
        }
        static func seconds(_ t: UInt64) -> Double {
            var i = mach_timebase_info_data_t(); mach_timebase_info(&i)
            return Double(t) * Double(i.numer) / Double(i.denom) / 1e9
        }
    }

    func run(folder: String?) async {
        guard let screen = NSScreen.screens.first else { return }
        let top = screen.frame.maxY
        let origin = CGPoint(x: ((screen.frame.width - area.width) / 2).rounded(), y: ((screen.frame.height - area.height) / 2).rounded())
        let window = NSPanel(contentRect: CGRect(x: origin.x, y: top - origin.y - area.height, width: area.width, height: area.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.backgroundColor = .white
        window.orderFrontRegardless()

        let hands = MacHands()
        var sent: [(type: CGEventType, at: CGPoint, time: Double)] = []
        var got: [(at: CGPoint, time: Double)] = []
        // What the windows themselves were doing, which works even with the display off.
        var places: [(time: Double, at: CGPoint)] = []
        var atPress: [(off: CGFloat, ringed: Bool, time: Double, at: CGPoint)] = []
        let watching = Task { @MainActor in
            while !Task.isCancelled {
                if let p = hands.pointer.shownTip, places.last?.at != p { places.append((ProcessInfo.processInfo.systemUptime, p)) }
                try? await Task.sleep(for: .milliseconds(4))
            }
        }
        defer { watching.cancel() }
        hands.deliver = { e in
            if e.type == .leftMouseDown || e.type == .rightMouseDown {
                let p = e.location
                atPress.append((hands.pointer.shownTip.map { hypot($0.x - p.x, $0.y - p.y) } ?? 999, hands.pointer.shownRings.contains { hypot($0.x - p.x, $0.y - p.y) < 1 }, ProcessInfo.processInfo.systemUptime, p))
            }
            sent.append((e.type, e.location, ProcessInfo.processInfo.systemUptime))
            e.postToPid(getpid())
        }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { e in
            guard let c = e.cgEvent, c.getIntegerValueField(.eventSourceUserData) == MacHands.signature else { return e }
            got.append((c.location, ProcessInfo.processInfo.systemUptime))
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }

        // The check on what's under the pointer must see through the pointer.
        await hands.pointer.glide(to: CGPoint(x: origin.x + 450, y: origin.y + 280), label: nil)
        window.orderOut(nil)
        try? await Task.sleep(for: .milliseconds(150))
        var under: AXUIElement?, pid: pid_t = 0
        let asked = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(origin.x + 452), Float(origin.y + 284), &under)
        if let under { AXUIElementGetPid(under, &pid) }
        print("under the pointer: \(asked != .success ? "no answer (\(asked.rawValue))" : pid == getpid() ? "Tandem itself, BAD" : "the app behind it, good")")
        window.orderFrontRegardless()

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let display = content.displays.first { $0.displayID == CGMainDisplayID() }, me = content.applications.first { $0.processID == getpid() }
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(origin: origin, size: area.size)
            config.width = Int(area.width); config.height = Int(area.height)
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = false
            config.queueDepth = 8
            let film = Film()
            var stream: SCStream?
            if let display, let me {
                stream = SCStream(filter: SCContentFilter(display: display, including: [me], exceptingWindows: []), configuration: config, delegate: nil)
                try stream?.addStreamOutput(film, type: .screen, sampleHandlerQueue: DispatchQueue(label: "film"))
                try await stream?.startCapture()
            } else { print("NOT FILMED: the display is off or locked. Window positions only.") }
            try? await Task.sleep(for: .milliseconds(400))

            let g = ScreenGeometry(display: CGDisplayBounds(CGMainDisplayID()))
            let box = Toolbox(hands: TestHands(hands, g), ask: { _ in true }, onStep: { _ in })
            func at(_ x: CGFloat, _ y: CGFloat) -> [Double] { let p = g.toImage(CGPoint(x: origin.x + x, y: origin.y + y)); return [p.x, p.y] }
            func click(_ x: CGFloat, _ y: CGFloat, _ kind: String = "left_click") -> JSON { ["action": kind, "coordinate": at(x, y)] }
            _ = try await box.begin()
            var results: [ToolOutput] = []
            results.append(await box.call("act", ["actions": [click(80, 80), click(800, 460), click(120, 440, "right_click")]]))
            // A pause like the AI's thinking. The pointer has to still be there afterwards.
            try? await Task.sleep(for: .seconds(3.2))
            let stayed = hands.pointer.isVisible
            // Ten in a row: near, far and the same spot again.
            let quick = [(200, 100), (240, 100), (280, 100), (280, 100), (280, 100), (700, 420), (740, 420), (420, 260), (460, 300), (100, 480)]
            results.append(await box.call("act", ["actions": quick.map { click(CGFloat($0.0), CGFloat($0.1)) }]))
            results.append(await box.call("act", ["actions": [click(600, 150, "double_click"), ["action": "left_click_drag", "start_coordinate": at(300, 380), "coordinate": at(660, 380)] as JSON]]))
            try? await Task.sleep(for: .milliseconds(600))
            try await stream?.stopCapture()
            print("all actions ran: \(results.allSatisfy { !$0.isError }), pointer still there after a 3 second pause: \(stayed)")
            print("windows at each press:")
            for (i, a) in atPress.enumerated() {
                let since = i > 0 ? atPress[i - 1].time : 0
                let trip = places.filter { $0.time > since && $0.time <= a.time }
                var hop: CGFloat = 0
                for (x, y) in zip(trip, trip.dropFirst()) { hop = max(hop, hypot(x.at.x - y.at.x, x.at.y - y.at.y)) }
                let far = i > 0 ? hypot(atPress[i - 1].at.x - a.at.x, atPress[i - 1].at.y - a.at.y) : 0
                print(String(format: "%2d +%4.0f ms: pointer %.1f px off, ring %@, %4.0f px in %d steps, biggest %.0f px", i + 1, i > 0 ? (a.time - since) * 1000 : 0, a.off, a.ringed ? "up" : "MISSING", far, trip.count, hop))
            }
            print("presses sent \(atPress.count), received \(got.count)")
            guard stream != nil else { return print(atPress.allSatisfy { $0.off < 1 && $0.ringed } ? "WINDOWS IN SYNC" : "WINDOWS OUT OF SYNC") }
            report(film, sent, got, origin, folder)
        } catch { print("failed: \(error)") }
    }

    private func report(_ film: Film, _ sent: [(type: CGEventType, at: CGPoint, time: Double)], _ got: [(at: CGPoint, time: Double)], _ origin: CGPoint, _ folder: String?) {
        let frames = film.lock.withLock { film.frames }
        func pixel(_ f: Int, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let k = frames[f]
            guard x >= 0, y >= 0, x < k.width, y < k.height else { return (255, 255, 255) }
            let i = y * k.row + x * 4
            return (Int(k.bytes[i + 2]), Int(k.bytes[i + 1]), Int(k.bytes[i]))
        }
        func isPointer(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 200 && c.g < 135 && c.r < 80 }
        func isRing(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 225 && c.g > 145 && c.r < 215 }
        // The arrow's left edge is straight, so its leftmost and topmost blue give the tip.
        let tips: [CGPoint?] = frames.indices.map { f in
            var left = Int.max, up = Int.max, n = 0
            for y in 0..<frames[f].height { for x in 0..<frames[f].width where isPointer(pixel(f, x, y)) { left = min(left, x); up = min(up, y); n += 1 } }
            return n > 60 ? CGPoint(x: left, y: up) : nil
        }
        /// The ring shows above and to the left of the press, where the arrow never is.
        func ringed(_ f: Int, _ p: CGPoint) -> Bool {
            var n = 0
            for a in stride(from: 170.0, through: 280, by: 5) { for r in 8...28 where isRing(pixel(f, Int(p.x + CGFloat(r) * cos(a * .pi / 180)), Int(p.y + CGFloat(r) * sin(a * .pi / 180)))) { n += 1 } }
            return n > 25
        }
        let steady = zip(frames, frames.dropFirst()).map { $1.time - $0.time }.filter { $0 < 0.1 }.sorted()
        print("filmed \(frames.count) frames, usually \(Int((steady.isEmpty ? 0 : steady[steady.count / 2]) * 1000)) ms apart")
        let presses = sent.filter { $0.type == .leftMouseDown || $0.type == .rightMouseDown }
        print("presses sent \(presses.count), received \(got.count), same order and place: \(zip(presses, got).allSatisfy { hypot($0.at.x - $1.at.x, $0.at.y - $1.at.y) < 1 })")
        var worst = 0.0, bad = 0
        for (i, s) in presses.enumerated() {
            let p = CGPoint(x: s.at.x - origin.x, y: s.at.y - origin.y)
            let until = i + 1 < presses.count ? presses[i + 1].time : s.time + 0.4
            // The last picture before the press shows the pointer already there.
            let before = frames.indices.last { frames[$0].time <= s.time + 0.004 }
            let off = before.flatMap { tips[$0] }.map { hypot($0.x - p.x, $0.y - p.y) } ?? 999
            let lit = frames.indices.first { frames[$0].time > s.time - 0.05 && ringed($0, p) && (i == 0 || hypot(presses[i - 1].at.x - s.at.x, presses[i - 1].at.y - s.at.y) > 60 || frames[$0].time > s.time) }
            let late = lit.map { (frames[$0].time - s.time) * 1000 }
            // Time from the press before, and the biggest hop between pictures on the way.
            let from = i > 0 ? presses[i - 1].time : 0
            let trip = frames.indices.filter { frames[$0].time > from && frames[$0].time <= s.time }.compactMap { f in tips[f].map { (frames[f].time, $0) } }
            var hop: CGFloat = 0
            for (a, b) in zip(trip, trip.dropFirst()) { hop = max(hop, hypot(a.1.x - b.1.x, a.1.y - b.1.y)) }
            let whole = i > 0 ? hypot(presses[i - 1].at.x - s.at.x, presses[i - 1].at.y - s.at.y) : 0
            let ok = off < 5 && (late.map { $0 > -20 && $0 < 60 } ?? false)
            if !ok { bad += 1 }
            worst = max(worst, abs(late ?? 999))
            print(String(format: "%2d (%3.0f,%3.0f) +%4.0f ms: pointer %.0f px off just before, ring %@, trip %4.0f px in %d pictures, biggest hop %.0f px%@", i + 1, p.x, p.y, i > 0 ? (s.time - from) * 1000 : 0, off, late.map { String(format: "%+.0f ms", $0) } ?? "NOT SEEN", whole, trip.count, hop, ok ? "" : "  <-- BAD"))
            if let folder, [1, 6, 8, 13].contains(i) {
                for (n, f) in frames.indices.filter({ frames[$0].time > s.time - 0.12 && frames[$0].time < min(until, s.time + 0.12) }).enumerated() where n % 4 == 0 { save(frames[f], "\(folder)/press\(i + 1)-\(n).png") }
            }
        }
        print(bad == 0 ? "IN SYNC, ring at most \(Int(worst)) ms from its press" : "\(bad) OUT OF SYNC")
    }

    private func save(_ f: (time: Double, width: Int, height: Int, row: Int, bytes: [UInt8]), _ path: String) {
        guard let data = CGDataProvider(data: Data(f.bytes) as CFData),
              let image = CGImage(width: f.width, height: f.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: f.row, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
