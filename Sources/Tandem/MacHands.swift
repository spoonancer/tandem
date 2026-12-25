import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit
import TandemCore

/// Sees the screen through ScreenCaptureKit and acts through CGEvent and Accessibility.
@MainActor
final class MacHands: Hands {
    /// Marks our own key presses, so Tandem pressing Esc doesn't count as you pressing Esc.
    nonisolated static let signature: Int64 = 0x7A4D

    let pointer = PointerOverlay()
    weak var bar: NSPanel?
    private var displayID = CGMainDisplayID()
    private var holding = false
    private let source = CGEventSource(stateID: .privateState)

    /// Work on whichever display the user is on.
    func begin() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        displayID = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        // Electron apps keep their button names to themselves until asked.
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    // MARK: seeing

    func look() async throws -> (jpeg: Data, geometry: ScreenGeometry) {
        try await Task.sleep(for: .milliseconds(300))   // let the last action finish drawing
        let geometry = ScreenGeometry(display: CGDisplayBounds(displayID))
        return (try await capture(region: nil, size: geometry.image), geometry)
    }

    func zoom(_ region: CGRect, _ g: ScreenGeometry) async throws -> Data {
        let sx = g.display.width / g.image.width, sy = g.display.height / g.image.height
        let source = CGRect(x: region.minX * sx, y: region.minY * sy, width: region.width * sx, height: region.height * sy)
        let scale = min(g.image.width / source.width, g.image.height / source.height, 3)
        let size = ScreenGeometry.fit(width: max(Int(source.width * scale), 1), height: max(Int(source.height * scale), 1), maxEdge: 1456, maxTokens: 1800)
        return try await capture(region: source, size: CGSize(width: size.width, height: size.height))
    }

    private func capture(region: CGRect?, size: CGSize) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ModelError("I can't see that display.")
        }
        // Tandem's own windows and password managers never appear in a screenshot.
        let hidden = content.applications.filter {
            $0.processID == ProcessInfo.processInfo.processIdentifier || RiskPolicy.offLimits.contains($0.bundleIdentifier)
        }
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.showsCursor = true
        if let region { config.sourceRect = region }
        let filter = SCContentFilter(display: display, excludingApplications: hidden, exceptingWindows: [])
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw ModelError("I couldn't read the screen.")
        }
        return data
    }

    // MARK: checking what's there

    func target(for action: Action, _ g: ScreenGeometry) async -> Target {
        switch action {
        case .click(let p, _, _, _): return element(at: p.map(g.toDisplay) ?? cursor)
        case .drag(_, let to, _):
            // Where it's dropped matters more than where it starts.
            return element(at: g.toDisplay(to))
        case .mouseDown, .mouseUp: return element(at: cursor)
        case .type, .key, .holdKey: return focused()
        default: return Target()
        }
    }

    private var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private func element(at p: CGPoint) -> Target {
        func hit() -> AXUIElement? {
            var e: AXUIElement?
            AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &e)
            return e
        }
        func pid(_ e: AXUIElement) -> pid_t { var id: pid_t = 0; AXUIElementGetPid(e, &id); return id }
        let me = ProcessInfo.processInfo.processIdentifier
        guard var e = hit() else { return Target() }
        if pid(e) == me {
            // Our own bar is in the way. Look at what's behind it.
            let wasVisible = bar?.isVisible == true
            bar?.orderOut(nil)
            var behind = hit()
            // The pointer waits right on the target, so it must never be what gets checked.
            if let b = behind, pid(b) == me { behind = pointer.aside(hit) }
            if wasVisible { bar?.orderFrontRegardless() }
            guard let behind, pid(behind) != me else { return Target() }
            e = behind
        }
        var t = app(pid(e))
        t.isSecure = string(e, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
        t.label = label(e)
        t.role = string(e, kAXRoleAttribute) ?? ""
        // Text and icons sit inside the button they belong to.
        var node = e
        for _ in 0..<4 {
            let role = string(node, kAXRoleAttribute) ?? ""
            if Self.pressable.contains(role) {
                let name = label(node)
                t.role = role
                if !name.isEmpty { t.label = name }
                break
            }
            guard let parent = child(node, kAXParentAttribute) else { break }
            node = parent
        }
        return t
    }

    private static let pressable: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton"]

    private func focused() -> Target {
        guard let front = NSWorkspace.shared.frontmostApplication else { return Target() }
        var t = app(front.processIdentifier)
        let appElement = AXUIElementCreateApplication(front.processIdentifier)
        if let e = child(appElement, kAXFocusedUIElementAttribute) {
            t.role = string(e, kAXRoleAttribute) ?? ""
            t.isSecure = string(e, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            // What's in a text box is the user's writing, not a button name.
            t.label = ["AXTextField", "AXTextArea", "AXComboBox"].contains(t.role) ? "" : label(e)
        } else if IsSecureEventInputEnabled() {
            t.isSecure = true
        }
        if let window = child(appElement, kAXFocusedWindowAttribute), let button = child(window, kAXDefaultButtonAttribute) {
            t.defaultButton = label(button)
        }
        return t
    }

    private func app(_ pid: pid_t) -> Target {
        let a = NSRunningApplication(processIdentifier: pid)
        return Target(appName: a?.localizedName ?? "", bundleID: a?.bundleIdentifier ?? "")
    }
    private func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    private func string(_ e: AXUIElement, _ key: String) -> String? { value(e, key) as? String }
    private func child(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = value(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    private func label(_ e: AXUIElement) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute] {
            if let s = string(e, key)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        }
        return ""
    }

    // MARK: acting

    /// Where finished events go. The pointer check sends them to its own window instead of your Mac.
    var deliver: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }

    func approach(_ action: Action, _ g: ScreenGeometry) async {
        switch action {
        case .click(let p, _, _, _): await pointer.glide(to: p.map(g.toDisplay) ?? cursor, label: nil)
        case .drag(let from, _, _): await pointer.glide(to: g.toDisplay(from), label: nil)
        // With the button held, the pointer and the drag move together.
        case .move(let p) where !holding: await pointer.glide(to: g.toDisplay(p), label: nil)
        case .scroll(let p?, _, _, _): await pointer.glide(to: g.toDisplay(p), label: nil)
        case .mouseDown, .mouseUp: await pointer.glide(to: cursor, label: nil)
        default: break
        }
    }

    /// Drags in small steps, with the pointer on every one of them.
    private func drag(from: CGPoint, to: CGPoint, _ mods: Set<Modifier>) async throws {
        let steps = min(30, max(12, Int(hypot(to.x - from.x, to.y - from.y) / 20)))
        for i in 1...steps {
            let f = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f)
            pointer.place(p)
            mouse(.leftMouseDragged, p, .left, 1, mods)
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    func perform(_ action: Action, _ g: ScreenGeometry) async throws -> String? {
        switch action {
        case .click(let p, let button, let count, let mods):
            let at = p.map(g.toDisplay) ?? cursor
            await pointer.glide(to: at, label: nil)
            try await throughBar {
                try await click(at, button, count, mods)
            }
        case .drag(let a, let b, let mods):
            let from = g.toDisplay(a), to = g.toDisplay(b)
            await pointer.glide(to: from, label: nil)
            try await throughBar {
                pointer.flash(at: from)
                mouse(.leftMouseDown, from, .left, 1, mods)
                // Whatever happens, never leave the button held down.
                defer { mouse(.leftMouseUp, to, .left, 1, mods) }
                try await drag(from: from, to: to, mods)
                pointer.flash(at: to)
            }
        case .move(let p):
            let at = g.toDisplay(p)
            if holding { try await drag(from: cursor, to: at, []); break }
            await pointer.glide(to: at, label: nil)
            mouse(.mouseMoved, at, .left, 0, [])
        case .mouseDown: holding = true; pointer.flash(at: cursor); mouse(.leftMouseDown, cursor, .left, 1, [])
        case .mouseUp:
            if holding { pointer.flash(at: cursor) }
            letGo()
        case .cursorPosition:
            let p = g.toImage(cursor)
            return "X=\(Int(p.x)), Y=\(Int(p.y))"
        case .scroll(let p, let direction, let amount, let mods):
            if let p { await pointer.glide(to: g.toDisplay(p), label: nil); mouse(.mouseMoved, g.toDisplay(p), .left, 0, []) }
            try await scroll(direction, amount, mods)
        case .type(let text): try await type(text)
        case .key(let chord, let times):
            releaseFocus()
            for _ in 0..<times {
                try Task.checkCancellation()
                press(chord, down: true); press(chord, down: false)
                try await Task.sleep(for: .milliseconds(25))
            }
        case .holdKey(let chord, let seconds):
            releaseFocus()
            press(chord, down: true)
            defer { press(chord, down: false) }
            try await Task.sleep(for: .seconds(seconds))
        case .wait(let s): try await Task.sleep(for: .seconds(s))
        case .openApp(let name):
            guard let url = Apps.find(name) else { throw ModelError("There's no app called \(name) on this Mac.") }
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
            try await Task.sleep(for: .milliseconds(500))
        case .openURL(let url):
            NSWorkspace.shared.open(url)
            try await Task.sleep(for: .milliseconds(700))
        case .point(let p, let label):
            await pointer.glide(to: g.toDisplay(p), label: label)
        case .screenshot, .zoom, .askFirst: break
        }
        return nil
    }

    /// Called when work ends for any reason, so a stopped drag never leaves the button down.
    func letGo() {
        guard holding else { return }
        holding = false
        mouse(.leftMouseUp, cursor, .left, 1, [])
    }

    func scroll(_ direction: ScrollDirection, _ amount: Int, _ mods: Set<Modifier> = []) async throws {
        let step: Int32 = 60
        for _ in 0..<amount {
            try Task.checkCancellation()
            let (dy, dx): (Int32, Int32) = switch direction { case .up: (step, 0); case .down: (-step, 0); case .left: (0, step); case .right: (0, -step) }
            let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
            e?.flags = flags(mods)
            post(e)
            try await Task.sleep(for: .milliseconds(amount > 50 ? 2 : 8))
        }
    }

    private func click(_ p: CGPoint, _ button: MouseButton, _ count: Int, _ mods: Set<Modifier>) async throws {
        let (down, up, b): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
        mouse(.mouseMoved, p, .left, 0, mods)
        try await Task.sleep(for: .milliseconds(20))
        for n in 1...count {
            // Two clicks at once would look like one. Apps allow far longer than this for a double-click.
            if n > 1 { try await Task.sleep(for: .milliseconds(70)) }
            pointer.flash(at: p)
            mouse(down, p, b, n, mods)
            mouse(up, p, b, n, mods)
        }
        try await Task.sleep(for: .milliseconds(60))
    }

    /// Lets a click pass through Tandem's bar to whatever is behind it.
    private func throughBar(_ body: () async throws -> Void) async throws {
        bar?.ignoresMouseEvents = true
        defer { bar?.ignoresMouseEvents = false }
        try await body()
    }

    /// Typing must never land in our own text field.
    private func releaseFocus() {
        if bar?.isKeyWindow == true { bar?.orderOut(nil); bar?.orderFrontRegardless() }
    }

    private func type(_ text: String) async throws {
        releaseFocus()
        let newline = try KeyChord("return")
        for (i, line) in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if i > 0 { press(newline, down: true); press(newline, down: false) }
            var rest = line[...]
            while !rest.isEmpty {
                try Task.checkCancellation()
                let chunk = rest.prefix(8)      // whole characters, so emoji stay in one piece
                rest = rest.dropFirst(8)
                let units = Array(chunk.utf16)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    e?.flags = []
                    e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    post(e)
                }
                try await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private func press(_ chord: KeyChord, down: Bool) {
        let e = CGEvent(keyboardEventSource: source, virtualKey: chord.code, keyDown: down)
        e?.flags = flags(chord.modifiers)
        post(e)
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ b: CGMouseButton, _ clicks: Int, _ mods: Set<Modifier>) {
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: b)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        e?.flags = flags(mods)
        post(e)
    }

    private func post(_ e: CGEvent?) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: Self.signature)
        deliver(e)
    }

    private func flags(_ mods: Set<Modifier>) -> CGEventFlags {
        var f: CGEventFlags = []
        if mods.contains(.command) { f.insert(.maskCommand) }
        if mods.contains(.control) { f.insert(.maskControl) }
        if mods.contains(.option) { f.insert(.maskAlternate) }
        if mods.contains(.shift) { f.insert(.maskShift) }
        return f
    }
}

enum Apps {
    static func find(_ name: String) -> URL? {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == want }) {
            return running.bundleURL
        }
        let fm = FileManager.default
        let roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                     NSHomeDirectory() + "/Applications", "/System/Library/CoreServices", "/System/Cryptexes/App/System/Applications"]
        for root in roots {
            for item in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where item.lowercased() == want + ".app" {
                return URL(fileURLWithPath: root).appendingPathComponent(item)
            }
        }
        return nil
    }
}
