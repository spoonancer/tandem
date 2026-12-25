import AppKit
import SwiftUI

/// The interface is black, white and glass. The icons and the pointer carry the only color.
enum Look {
    static let blue = Color(red: 0.13, green: 0.47, blue: 1.0)
    /// A press. Lighter than the pointer, so the two stand apart.
    static let press = CGColor(srgbRed: 0.10, green: 0.66, blue: 1.0, alpha: 1)
    static let deep = Color(red: 0.06, green: 0.30, blue: 0.90)

    /// The parachute while the chat is away, and the V, which puts it away, while it's open.
    static let parachute = art("parachute"), chevron = art("chevron")
    static func art(_ name: String) -> NSImage {
        let url = Bundle.main.url(forResource: name, withExtension: "png") ?? URL(fileURLWithPath: "Artwork/\(name).png")
        return NSImage(contentsOf: url) ?? NSImage(systemSymbolName: "cloud.fill", accessibilityDescription: nil)!
    }
    static func menuBar(_ image: NSImage) -> NSImage {
        let small = image.copy() as! NSImage
        small.size = NSSize(width: 24, height: 24)
        return small
    }
}

/// How everything moves. One spring for the bar's shape, a quicker one for things you press.
enum Motion {
    static let morph = Animation.spring(duration: 0.46, bounce: 0.16)
    static let press = Animation.spring(duration: 0.24, bounce: 0.35)
    static let fade = Animation.smooth(duration: 0.24)
    static let morphSeconds = 0.46
}

/// The parachute cloud. It glows as you speak and sways while working.
struct Cloud: View {
    enum Mood: Equatable { case still, listening(Double), working }
    var image: NSImage
    var mood: Mood = .still
    /// How loudly you're speaking while it works.
    var murmur = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: mood != .working || reduceMotion)) { t in
            picture.modifier(Sway(time: t.date.timeIntervalSinceReferenceDate, amount: mood == .working && !reduceMotion ? 1 : 0))
                .animation(.easeInOut(duration: 0.4), value: mood == .working)
        }
        .scaleEffect(reduceMotion ? 1 : 1 + voice * 0.07)
        .background { picture.saturation(1.3).blur(radius: 7).scaleEffect(1.1 + voice * 0.12).opacity(glow) }
        .animation(.smooth(duration: 0.18), value: voice)
        .animation(.smooth(duration: 0.35), value: glow > 0)
        .accessibilityHidden(true)
    }
    private var picture: some View { Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
    private var voice: Double { if case .listening(let v) = mood { v } else { murmur } }
    /// Barely there while the microphone is open, brighter with your voice.
    private var glow: Double { if case .listening(let v) = mood { 0.18 + v * 0.72 } else { murmur > 0.05 ? 0.18 + murmur * 0.72 : 0 } }
}

/// Like something hanging from a parachute. The amount eases in and out, so it never jerks.
struct Sway: ViewModifier, Animatable {
    var time: Double
    var amount: Double
    var animatableData: Double { get { amount } set { amount = newValue } }
    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(sin(time * 2.4) * 7 * amount)).offset(y: sin(time * 3.6) * 1.5 * amount)
    }
}

struct Glass: ViewModifier {
    /// Glass can't be drawn off screen, so snapshots use a plain stand-in.
    var flat: Bool
    var radius: CGFloat = 25
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        if flat {
            content.background(scheme == .dark ? Color(white: 0.13).opacity(0.88) : Color.white.opacity(0.86), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(scheme == .dark ? 0.16 : 0.7), lineWidth: 0.5))
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
        }
    }
}

struct Pill: ButtonStyle {
    var strong = false
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(strong ? (scheme == .dark ? Color.black : .white) : .primary)
            .padding(.horizontal, 13).frame(height: 30)
            .background(strong ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.09)), in: .capsule)
            .contentShape(.capsule)
            .modifier(Pressed(isPressed: configuration.isPressed))
    }
}

/// The small give when you press something.
struct Pressed: ViewModifier {
    var isPressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.scaleEffect(isPressed && !reduceMotion ? 0.92 : 1).opacity(isPressed ? 0.75 : 1).animation(Motion.press, value: isPressed)
    }
}

struct RoundButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .medium)).frame(width: 30, height: 30).contentShape(.circle)
            .background(.primary.opacity(configuration.isPressed ? 0.14 : 0), in: .circle)
            .modifier(Pressed(isPressed: configuration.isPressed))
    }
}
