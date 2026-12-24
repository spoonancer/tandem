import AppKit
import SwiftUI

/// Tandem's own pointer, so you can always tell its moves from yours.
@MainActor
final class PointerOverlay {
    private var panel: NSPanel?
    private var fade: Task<Void, Never>?

    func glide(to p: CGPoint, label: String?) async {
        fade?.cancel()
        let panel = self.panel ?? make()
        self.panel = panel
        let view = NSHostingView(rootView: PointerMark(label: label))
        view.setFrameSize(view.fittingSize)
        panel.setContentSize(view.fittingSize)
        panel.contentView = view
        // CGEvent counts from the top of the main display, AppKit from the bottom. The tip sits 4 points in.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let origin = CGPoint(x: p.x - 4, y: top - p.y - view.fittingSize.height + 4)
        if !panel.isVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrameOrigin(origin)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 1
            await NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.18
                c.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrameOrigin(origin)
            }
        }
        let stay = label == nil ? 2.5 : 8
        fade = Task { [weak self] in
            try? await Task.sleep(for: .seconds(stay))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() { fade?.cancel(); panel?.orderOut(nil) }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.setAccessibilityElement(false)
        return p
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
