import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

final class BarPanel: NSPanel {
    var acceptsKeyboard = true
    override var canBecomeKey: Bool { acceptsKeyboard }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = Preferences()
    private let updater = Updater()
    private let hands = MacHands()
    private lazy var session = Session(preferences: preferences, hands: hands, listener: Rehearsal.listener ?? Listener(), porch: Rehearsal.porch ?? Listener())
    private var bar: BarPanel!
    private var item: NSStatusItem!
    private var statusMenu: NSMenu?
    private var settings: NSWindow?
    private var watchers = Set<AnyCancellable>()
    private var hotKey: HotKey?
    private var trimming: Task<Void, Never>?
    /// Room around the bar for its shadow.
    private static let margin: CGFloat = 20
    private static let stage = CGSize(width: BarView.width + 2 * margin, height: 620)
    /// On screen, or on its way there. The window itself lingers while it animates out.
    private var shown = false
    private var leaving: Task<Void, Never>?
    /// How it looked when you hid it, so it comes back the same.
    private var leftAsIcon = false
    private var leftPhase = Session.Phase.idle
    private let menuIcons = (away: Look.menuBar(Look.parachute), up: Look.menuBar(Look.chevron))
    /// The app you were in, to hand the keyboard back to.
    private var lastApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ n: Notification) {
        makeMenus()
        makeBar()
        session.openSettings = { [weak self] in self?.showSettings() }
        session.releaseKeyboard = { [weak self] in self?.releaseKeyboard() }
        session.$phase.sink { [weak self] p in
            // A question has to be seen, even if you hid the bar.
            // The text field comes back when there's something to type into, but never steals the keyboard.
            if case .working = p { self?.bar.acceptsKeyboard = false } else if case .asking = p { self?.appear(keyboard: false) } else { self?.bar.acceptsKeyboard = true }
        }.store(in: &watchers)
        session.onExpand = { [weak self] in self?.expandBar() }
        session.onHide = { [weak self] in self?.hideBar() }
        session.onWake = { [weak self] in self?.appear(keyboard: false, asIcon: true) }
        session.startWaiting()
        // An icon has nothing to type into, so give the keyboard back.
        session.$compact.dropFirst().removeDuplicates().sink { [weak self] c in
            DispatchQueue.main.async { self?.updateIcons() }
            guard c else { return }
            Task { try? await Task.sleep(for: .seconds(Motion.morphSeconds)); if let self, self.shown, self.session.compact { self.releaseKeyboard() } }
        }.store(in: &watchers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification).sink { [weak self] n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, a != .current { self?.lastApp = a }
        }.store(in: &watchers)
        lastApp = NSWorkspace.shared.frontmostApplication
        hotKey = HotKey { [weak self] in self?.toggle() }

        // Esc stops work from any app. Key presses Tandem makes itself are ignored.
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in _ = self?.escape(e) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.escape(e) == true ? nil : e }

        preferences.$showInDock.dropFirst().sink { [weak self] show in
            NSApp.setActivationPolicy(show ? .regular : .accessory)
            // Leaving the Dock sends an app's windows to the back.
            DispatchQueue.main.async { NSApp.activate(); self?.settings?.makeKeyAndOrderFront(nil) }
        }.store(in: &watchers)

        if preferences.speechModel != .apple { Task { _ = try? await preferences.speech.transcriber(preferences.speechModel) } }
        updater.canRestart = { [weak self] in
            guard let self else { return false }
            return !self.shown && !self.bar.isVisible && !self.session.isBusy && self.session.phase != .listening && self.settings?.isVisible != true && self.preferences.signingIn == nil
        }
        updater.start()
        // Back from an update nobody was watching, so stay out of the way.
        if CommandLine.arguments.contains("--updated") { return }
        if Rehearsal.isClicking { appear(keyboard: false); return Rehearsal.clicks(session, click: showOrHide) { self.looks } }
        if Rehearsal.listener != nil { appear(keyboard: false, asIcon: true); return Rehearsal.run(session) { self.looks } }
        // Shows the bar finishing something, without doing anything.
        if CommandLine.arguments.contains("--demo") {
            appear(keyboard: false)
            Task {
                try? await Task.sleep(for: .seconds(1)); session.submit("new conversation")
                // Then the look of speech mode, with a made-up voice and the microphone off.
                try? await Task.sleep(for: .seconds(4))
                session.phase = .listening
                for i in 0..<120 { session.level = i < 20 || i > 95 ? 0 : 0.5 + 0.45 * sin(Double(i) * 0.35); try? await Task.sleep(for: .milliseconds(25)) }
                session.phase = .idle
            }
            return
        }
        guard Permission.screen.granted, Permission.control.granted else { return showSettings() }
        Task { if await preferences.problem() == nil { showBar(listen: false) } else { showSettings() } }
    }

    func applicationWillTerminate(_ n: Notification) { updater.installOnQuit() }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showOrHide(); return false }

    private func escape(_ e: NSEvent) -> Bool {
        guard e.keyCode == 53, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != MacHands.signature else { return false }
        if session.isBusy || session.talking || session.phase == .listening { session.stop(); return true }
        guard bar.isKeyWindow else { return false }
        hideBar()
        return true
    }

    // MARK: bar

    private func makeBar() {
        bar = BarPanel(contentRect: .init(x: 0, y: 0, width: BarView.width + 2 * Self.margin, height: 50 + 2 * Self.margin), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.level = .statusBar
        bar.isOpaque = false
        bar.backgroundColor = .clear
        // Glass draws its own edge and shadow. The window's would double them up.
        bar.hasShadow = false
        bar.hidesOnDeactivate = false
        bar.isMovableByWindowBackground = true
        bar.animationBehavior = .none
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bar.title = "Tandem"
        let root = BarView(session: session).padding(Self.margin).onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] in self?.resize($0) }
            .frame(width: Self.stage.width, height: Self.stage.height, alignment: .top)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        bar.contentView = Stage(host, size: Self.stage)
        hands.bar = bar
    }

    /// Grows at once, and shrinks only after the animation, so nothing is cut off on the way.
    private func resize(_ size: CGSize) {
        guard size.height > 0 else { return }
        trimming?.cancel()
        fit(CGSize(width: max(size.width, bar.frame.width), height: max(size.height, bar.frame.height)))
        trimming = Task {
            try? await Task.sleep(for: .seconds(Motion.morphSeconds + 0.25))
            if !Task.isCancelled { fit(size) }
        }
    }
    /// Keeps the top edge and the middle where they are.
    private func fit(_ size: CGSize) {
        guard size != bar.frame.size else { return }
        bar.setFrame(CGRect(x: bar.frame.midX - size.width / 2, y: bar.frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    // MARK: coming and going

    /// Fades in as the icon, then grows into the bar unless it should stay an icon.
    private func appear(keyboard: Bool, asIcon: Bool = false) {
        leaving?.cancel()
        leaving = nil
        if !shown {
            shown = true
            if !bar.isVisible { place(); bar.alphaValue = 0; session.compact = true }
            bar.orderFrontRegardless()
            fade(to: 1, 0.14)
        }
        // On the next turn, so the icon is drawn before it starts to grow.
        DispatchQueue.main.async { [self] in
            guard shown else { return }
            if !asIcon { session.expand() }
            if keyboard { bar.acceptsKeyboard = true; if !Rehearsal.isClicking { bar.makeKeyAndOrderFront(nil) } }
            updateIcons()
        }
        updateIcons()
    }

    /// Shrinks to the icon, then fades out. Work carries on while hidden, and Esc still stops it.
    private func hideBar() {
        guard shown else { return }
        shown = false
        session.stopTalking()
        session.stopListening()
        leftAsIcon = session.compact
        leftPhase = session.phase
        session.compact = true
        hands.pointer.hide()
        updateIcons()
        leaving = Task {
            try? await Task.sleep(for: .seconds(0.26))
            guard !Task.isCancelled else { return }
            fade(to: 0, 0.16)
            try? await Task.sleep(for: .seconds(0.18))
            guard !Task.isCancelled else { return }
            releaseKeyboard()
            bar.orderOut(nil)
            bar.alphaValue = 1
        }
    }

    private func fade(to alpha: CGFloat, _ seconds: Double) {
        NSAnimationContext.runAnimationGroup { $0.duration = seconds; bar.animator().alphaValue = alpha }
    }

    /// Opens the icon back into the bar, with the last reply still there.
    private func expandBar() {
        session.stopTalking()
        appear(keyboard: !session.isBusy)
    }

    /// What a click on the menu bar or Dock icon does.
    @objc private func showOrHide() {
        if shown { hideBar() } else { reopen() }
    }

    /// Comes back the way you left it: the bar with its last reply, or just the icon.
    private func reopen() {
        // If something finished while it was hidden, open up to show how it went.
        let asIcon = leftAsIcon && session.phase == leftPhase
        appear(keyboard: !asIcon && !session.isBusy, asIcon: asIcon)
        // An icon has nothing to type into, so the app you were in keeps the keyboard.
        if asIcon { Task { try? await Task.sleep(for: .milliseconds(200)); if shown, session.compact { releaseKeyboard() } } }
    }

    /// The Dock and menu bar show the V, which hides Tandem, while it's up as either the bar or its icon.
    /// The floating icon itself is always the parachute.
    private func updateIcons() {
        NSApp.applicationIconImage = shown ? Look.chevron : Look.parachute
        item.button?.image = shown ? menuIcons.up : menuIcons.away
        item.button?.toolTip = shown ? "Hide Tandem" : "Show Tandem"
    }

    /// For rehearsals: what's on screen, in words.
    private var looks: String {
        "\(bar.isVisible ? session.compact ? "icon" : "bar" : "hidden"), menu bar \(item.button?.image === menuIcons.up ? "arrow" : "parachute"), cursor \(bar.firstResponder is NSText ? "in the field" : "away"), reply \(session.phase), draft \"\(session.draft)\""
    }

    private func place() {
        if !bar.isVisible {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            if let f = screen?.visibleFrame { bar.setFrameTopLeftPoint(CGPoint(x: f.midX - bar.frame.width / 2, y: f.maxY - 8 + Self.margin)) }
        }
    }

    private func showBar(listen: Bool) {
        session.clear()
        appear(keyboard: !listen, asIcon: listen)
        if listen { session.listen() }
    }

    /// Hands the keyboard back to the app underneath before any typing happens.
    private func releaseKeyboard() {
        bar.acceptsKeyboard = false
        // Opening from the Dock made Tandem the active app. Typing has to land in the one you were using.
        if NSApp.isActive, settings?.isVisible != true, let app = lastApp, !app.isTerminated { NSApp.yieldActivation(to: app); app.activate() }
        guard bar.isVisible, bar.isKeyWindow else { return }
        bar.orderOut(nil)
        bar.orderFrontRegardless()
    }

    @objc private func toggle() {
        if session.isBusy { session.stop() }
        else if session.talking { session.stopTalking(finishing: true) }
        else if shown && bar.isKeyWindow && !session.compact && session.phase == .idle { hideBar() }
        else { showBar(listen: preferences.listenOnOpen && preferences.looksReady) }
    }

    // MARK: menus and settings

    private func makeMenus() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = menuIcons.away
        item.button?.setAccessibilityLabel("Tandem")
        let menu = NSMenu()
        let open = menu.addItem(withTitle: "Open Tandem", action: #selector(openBar), keyEquivalent: " ")
        open.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Tandem", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        // Click to show or hide. Right-click, or Control-click, for the menu.
        statusMenu = menu
        item.button?.target = self
        item.button?.action = #selector(clickedStatusItem)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // Without an Edit menu, ⌘V wouldn't work in the key field.
        let appItem = NSMenuItem(), appMenu = NSMenu()
        for i in menu.items { appMenu.addItem(i.copy() as! NSMenuItem) }
        appItem.submenu = appMenu
        let main = NSMenu(), editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(appItem)
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func clickedStatusItem() {
        let e = NSApp.currentEvent
        guard e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true else { return showOrHide() }
        item.menu = statusMenu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func openBar() { showBar(listen: false) }

    @objc private func showSettings() {
        if settings == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(preferences: preferences, form: SettingsForm(), updater: updater)))
            w.title = "Tandem Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }
}

/// Holds the bar's drawing perfectly still while the window around it changes size.
final class Stage: NSView {
    private let host: NSView, size: CGSize
    init(_ host: NSView, size: CGSize) {
        self.host = host; self.size = size
        super.init(frame: .zero)
        autoresizesSubviews = false
        addSubview(host)
        setFrameSize(.zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        host.frame = CGRect(x: (s.width - size.width) / 2, y: s.height - size.height, width: size.width, height: size.height)
    }
}

/// ⌃⌥Space from anywhere. Carbon's hot keys need no extra permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x544E444D, id: 1), GetApplicationEventTarget(), 0, &ref)
    }
}
