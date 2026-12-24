import AppKit
import SwiftUI

/// `Tandem --snapshots <folder>` draws every state of the bar without running anything.
@MainActor
enum Snapshots {
    static func write(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let states: [(String, (Session) -> Void)] = [
            ("icon", { $0.compact = true }),
            ("idle", { _ in }),
            ("listening", { $0.compact = true; $0.phase = .listening; $0.level = 0.8 }),
            ("working", { $0.phase = .working; $0.status = "Click “Search” in Safari" }),
            ("asking", { $0.phase = .asking("Click “Send” in Mail") }),
            ("asking, long", { $0.phase = .asking("Send “Running late, start without me” to Sam Ortiz and Priya Nair in Messages") }),
            ("done", { $0.heard = "What’s over budget?"; $0.phase = .done("Groceries by 142 and eating out by 141. Everything else is on track.") }),
            ("failed", { $0.phase = .failed("Sign in to Claude first.") }),
        ]
        for scheme in [ColorScheme.light, .dark] {
            let sheet = VStack(spacing: 18) {
                ForEach(states, id: \.0) { name, configure in
                    let s = Session(preferences: Preferences(), hands: nil)
                    let _ = configure(s)
                    BarView(session: s, flat: true)
                }
            }
            .padding(36)
            .background(LinearGradient(colors: scheme == .light ? [Color(white: 0.86), Color(red: 0.70, green: 0.76, blue: 0.80)] : [Color(red: 0.20, green: 0.25, blue: 0.30), Color(red: 0.08, green: 0.10, blue: 0.13)], startPoint: .top, endPoint: .bottom))
            .environment(\.colorScheme, scheme)
            save(sheet, scheme == .light ? "bar-light" : "bar-dark", folder)
        }
        save(SettingsView(preferences: Preferences(), form: SettingsForm(), updater: Updater()), "settings", folder)
        save(PointerMark(label: "Export is here").padding(20).background(.white), "pointer", folder)
    }

    private static func save(_ view: some View, _ name: String, _ folder: URL, scale: CGFloat = 2) {
        let host = NSHostingView(rootView: view)
        host.setFrameSize(host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let size = host.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
