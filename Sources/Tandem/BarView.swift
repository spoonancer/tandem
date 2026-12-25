import SwiftUI
import TandemCore

/// One shape that is either the icon or the bar, so opening and closing is a single movement.
/// Everything hangs from its left edge: as it grows, the icon glides left and uncovers the rest.
struct BarView: View {
    @ObservedObject var session: Session
    var flat = false
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let width: CGFloat = 480
    static let iconSize: CGFloat = 56
    private var compact: Bool { session.compact }

    var body: some View {
        VStack(spacing: 10) {
            bar
            if compact, !session.written.isEmpty { words.transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity)) }
        }
        .animation(reduceMotion ? nil : Motion.morph, value: session.written.isEmpty)
        .animation(reduceMotion ? nil : Motion.morph, value: compact)
        .onHover { session.hovering = $0 }
    }

    /// Voice mode's answers, written out under the icon.
    private var words: some View {
        let short = session.writingTo.count < 38 && !session.writingTo.contains("\n")
        return Text(session.written).font(.system(size: 15)).lineSpacing(3).lineLimit(18).multilineTextAlignment(short ? .center : .leading)
            .fixedSize(horizontal: short, vertical: true)
            .frame(width: short ? nil : 340, alignment: .leading)
            .padding(.horizontal, 17).padding(.vertical, 12)
            .modifier(Glass(flat: flat, radius: 21))
            .accessibilityLabel(session.writingTo)
    }

    private var bar: some View {
        full
            .opacity(compact ? 0 : 1)
            // Words leave before the bar closes and arrive once there's room for them.
            .animation(reduceMotion ? nil : compact ? .easeOut(duration: 0.12) : .easeOut(duration: 0.26).delay(0.1), value: compact)
            .allowsHitTesting(!compact)
            .accessibilityHidden(compact)
            .frame(width: compact ? Self.iconSize : Self.width, height: compact ? Self.iconSize : nil, alignment: .topLeading)
            .clipShape(.rect(cornerRadius: compact ? Self.iconSize / 2 : 25))
            .background { Color.clear.modifier(Glass(flat: flat)).opacity(compact ? 0 : 1) }
            .overlay(alignment: .topLeading) { cloud }
            .animation(reduceMotion ? nil : Motion.morph, value: compact)
            .animation(reduceMotion ? nil : Motion.morph, value: session.phase)
            .onAppear { typing = true }
            .onChange(of: session.phase) { _, p in if p == .idle, !compact { typing = true } }
            .onChange(of: compact) { _, c in typing = !c }
    }

    private var cloud: some View {
        Cloud(image: Look.parachute, mood: mood, murmur: session.isBusy ? min(session.level, 1) : 0)
            .frame(width: compact ? Self.iconSize : 34, height: compact ? Self.iconSize : 34)
            .shadow(color: .black.opacity(compact ? 0.22 : 0), radius: 5, y: 2)
            .scaleEffect(session.hovering && compact && !reduceMotion ? 1.07 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: session.hovering)
            .contentShape(.circle)
            .onTapGesture(perform: session.tapIcon)
            .simultaneousGesture(WindowDragGesture())
            .contextMenu {
                Button(compact ? "Open" : "Shrink") { session.tapIcon() }
                Button("Settings…") { session.openSettings() }
                Button("Hide") { session.onHide() }
            }
            .help(iconLabel)
            .accessibilityElement().accessibilityLabel(iconLabel).accessibilityAddTraits(.isButton)
            .accessibilityAction { session.tapIcon() }
            .padding(compact ? 0 : 8)
    }
    private var iconLabel: String { session.talking ? "Stop voice mode" : compact ? "Open Tandem" : "Shrink to the icon" }

    private var full: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Color.clear.frame(width: 28, height: 28)  // the cloud sits here
                middle.frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .padding(.leading, 11).padding(.trailing, 10).padding(.vertical, 9).frame(minHeight: 50)
            answer.transition(.opacity)
        }
        .font(.system(size: 15))
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var mood: Cloud.Mood {
        switch session.phase {
        case .listening: session.status.isEmpty ? .listening(min(session.level, 1)) : .working
        case .working: .working
        default: .still
        }
    }

    @ViewBuilder private var middle: some View {
        switch session.phase {
        case .working:
            Text(session.status.isEmpty ? "Thinking" : session.status).lineLimit(2).contentTransition(.opacity).animation(Motion.fade, value: session.status)
        case .asking(let what):
            Text(what + "?").fontWeight(.medium).lineLimit(8).fixedSize(horizontal: false, vertical: true)
        default:
            TextField("", text: $session.draft)
                .textFieldStyle(.plain).focused($typing)
                .onSubmit { session.submit(session.draft) }
                .accessibilityLabel("Request")
                // The system placeholder is too faint to read on glass.
                .background(alignment: .leading) {
                    if session.draft.isEmpty { Text("Ask, or say what to do").foregroundStyle(.primary.opacity(0.62)).accessibilityHidden(true) }
                }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch session.phase {
        case .asking:
            HStack(spacing: 6) {
                Button("Don’t") { session.reply(false) }.buttonStyle(Pill())
                Button("Allow") { session.reply(true) }.buttonStyle(Pill(strong: true))
            }.fixedSize()
        case .working:
            Button("Stop") { session.stop() }.buttonStyle(Pill(strong: true)).fixedSize().help("Stop (Esc)")
        default:
            Button { session.listen() } label: { Image(systemName: "mic") }
                .buttonStyle(RoundButton()).foregroundStyle(.primary.opacity(0.75)).accessibilityLabel("Talk").help("Talk")
        }
    }

    @ViewBuilder private var answer: some View {
        switch session.phase {
        case .done(let text): reply(text)
        case .failed(let text):
            HStack(alignment: .firstTextBaseline) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Settings") { session.openSettings() }.buttonStyle(Pill())
            }
            .padding(.leading, 50).padding(.trailing, 10).padding(.bottom, 12)
        default: EmptyView()
        }
    }

    private func reply(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !session.heard.isEmpty { Text(session.heard).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
            Text(text).lineSpacing(3).lineLimit(12).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(.leading, 50).padding(.trailing, 22).padding(.bottom, 17)
    }
}
