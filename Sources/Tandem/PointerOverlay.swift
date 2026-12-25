import AppKit
import SwiftUI

/// Tandem's own pointer. It travels to each target before anything is pressed, and marks every press as it happens.
@MainActor
final class PointerOverlay {
    private var panel: NSPanel?
    private var size = CGSize.zero
    private var label: String?
    private var fade: Task<Void, Never>?
    /// Goes up when the pointer is sent somewhere else or put away, so an older trip ends where it is.
    private var trip = 0
    private var needsFront = false
    private var rings: [Ring] = []
    private var nextRing = 0
    /// Where the tip is, counted from the top left of the main display as CGEvent does.
    private(set) var tip: CGPoint?
    var isVisible: Bool { panel?.isVisible == true }
    /// For the pointer check: where the windows themselves are, whatever was asked of them.
    var shownTip: CGPoint? { panel.flatMap { $0.isVisible ? CGPoint(x: $0.frame.minX + 4, y: (NSScreen.screens.first?.frame.maxY ?? 0) - $0.frame.maxY + 4) : nil } }
    var shownRings: [CGPoint] { rings.compactMap(\.center) }

    /// Long enough to follow, short enough not to hold things up.
    static func seconds(for distance: CGFloat) -> Double { min(0.5, 0.2 + Double(distance) / 3500) }

    /// Moves there and returns on arrival. The first trip starts from your own cursor.
    func glide(to p: CGPoint, label: String?) async {
        trip += 1
        let mine = trip
        show(label)
        let start = tip ?? CGEvent(source: nil)?.location ?? p
        place(start)
        if needsFront { panel?.orderFrontRegardless() }
        let far = hypot(p.x - start.x, p.y - start.y)
        if far > 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let began = ProcessInfo.processInfo.systemUptime, length = Self.seconds(for: far)
            while true {
                // Cancelled work doesn't press anything, so there's nothing left to travel to.
                do { try await Task.sleep(for: .milliseconds(7)) } catch { return }
                guard mine == trip else { return }
                let t = min(1, (ProcessInfo.processInfo.systemUptime - began) / length)
                let eased = CGFloat(t * t * (3 - 2 * t))
                if t == 1 { break }
                place(CGPoint(x: start.x + (p.x - start.x) * eased, y: start.y + (p.y - start.y) * eased))
            }
        }
        place(p)
        // Pointing something out stays long enough to read. Otherwise it waits here for the next step.
        if label != nil { leave(after: 8) }
    }

    /// Steps out of the way for a moment, without losing its place.
    func aside<T>(_ body: () -> T) -> T {
        let shown = [panel].compactMap { $0 }.filter(\.isVisible) + rings.compactMap(\.visible)
        shown.forEach { $0.orderOut(nil) }
        defer { shown.reversed().forEach { $0.orderFrontRegardless() } }
        return body()
    }

    /// Goes there at once, for following a drag.
    func place(_ p: CGPoint) {
        tip = p
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        // AppKit counts from the bottom. The tip sits 4 points in.
        panel?.setFrameOrigin(CGPoint(x: p.x - 4, y: top - p.y - size.height + 4))
    }

    /// Marks a press. Call it right before sending the press, so both reach the screen together.
    func flash(at p: CGPoint) {
        warm()
        let ring = rings[nextRing]
        nextRing = (nextRing + 1) % rings.count
        ring.play(at: p, below: panel)
    }

    /// The task is over. A label stays up for as long as it takes to read.
    func rest() { if label == nil { leave(after: 1.2) } }

    func hide() {
        trip += 1
        fade?.cancel()
        panel?.orderOut(nil)
        tip = nil
    }

    private func leave(after seconds: Double) {
        fade?.cancel()
        fade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, let panel = self.panel else { return }
            await NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 0 }
            if !Task.isCancelled { self.hide() }
        }
    }

    private func show(_ text: String?) {
        fade?.cancel()
        warm()
        let panel = self.panel ?? Self.window()
        if self.panel == nil || text != label {
            let view = NSHostingView(rootView: PointerMark(label: text))
            size = view.fittingSize
            view.setFrameSize(size)
            panel.setContentSize(size)
            panel.contentView = view
            label = text
        }
        self.panel = panel
        panel.alphaValue = 1
        if !panel.isVisible { tip = nil }
        needsFront = !panel.isVisible
    }

    /// Makes the rings ahead of time, so the first click isn't late. Enough of them that fast clicks don't share one.
    private func warm() { if rings.isEmpty { rings = (0..<6).map { _ in Ring() } } }

    fileprivate static func window() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.setAccessibilityElement(false)
        return p
    }

    /// One ring per press. It stays where the press was while the pointer moves on.
    @MainActor private final class Ring {
        static let side: CGFloat = 64, seconds = 0.45
        private let panel = PointerOverlay.window()
        private let circle = CAShapeLayer()
        private var plays = 0
        var visible: NSPanel? { panel.isVisible ? panel : nil }
        var center: CGPoint? { panel.isVisible && circle.animation(forKey: "opacity") != nil ? CGPoint(x: panel.frame.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - panel.frame.midY) : nil }

        init() {
            let view = NSView(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
            view.wantsLayer = true
            panel.setContentSize(view.frame.size)
            panel.contentView = view
            circle.frame = view.bounds
            circle.path = CGPath(ellipseIn: view.bounds.insetBy(dx: 8, dy: 8), transform: nil)
            circle.fillColor = Look.press.copy(alpha: 0.3)
            circle.strokeColor = Look.press
            circle.lineWidth = 4
            circle.opacity = 0
            // A light edge keeps it visible on blue and on dark windows.
            circle.shadowColor = .white
            circle.shadowOpacity = 0.9
            circle.shadowRadius = 1.5
            circle.shadowOffset = .zero
            view.layer?.addSublayer(circle)
        }

        func play(at p: CGPoint, below pointer: NSPanel?) {
            plays += 1
            let mine = plays
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            panel.setFrameOrigin(CGPoint(x: p.x - Self.side / 2, y: top - p.y - Self.side / 2))
            if let pointer, pointer.isVisible { panel.order(.below, relativeTo: pointer.windowNumber) } else { panel.orderFrontRegardless() }
            CATransaction.begin()
            let out = CAKeyframeAnimation(keyPath: "opacity")
            out.values = [1, 1, 0]
            out.keyTimes = [0, 0.35, 1]
            let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = still ? 0.8 : 0.45
            grow.toValue = still ? 0.8 : 1
            grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for a in [out, grow] as [CAAnimation] { a.duration = Self.seconds; circle.add(a, forKey: (a as? CAPropertyAnimation)?.keyPath) }
            CATransaction.commit()
            // Sent to the screen now, not whenever the app is next idle.
            CATransaction.flush()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.seconds + 0.05))
                if let self, self.plays == mine { self.panel.orderOut(nil) }
            }
        }
    }
}

struct PointerMark: View {
    let label: String?
    var body: some View {
        HStack(alignment: .bottom, spacing: 1) {
            Arrow().fill(LinearGradient(colors: [Look.blue, Look.deep], startPoint: .top, endPoint: .bottom))
                .overlay(Arrow().stroke(.white, style: .init(lineWidth: 1.75, lineJoin: .round)))
                .frame(width: 18, height: 24)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            if let label, !label.isEmpty {
                Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Look.deep, in: .capsule)
                    .offset(y: 9)
            }
        }
        .padding(4).padding(.bottom, 8).fixedSize()
    }
    struct Arrow: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            for (i, c) in [(0, 0), (0, 0.86), (0.27, 0.66), (0.47, 1), (0.66, 0.92), (0.48, 0.6), (0.86, 0.58)].enumerated() {
                let q = CGPoint(x: r.minX + c.0 * r.width, y: r.minY + c.1 * r.height)
                if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
            }
            p.closeSubpath()
            return p
        }
    }
}
