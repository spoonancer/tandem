import CoreGraphics
import Foundation

public typealias JSON = [String: Any]

public enum MouseButton: Sendable { case left, right, middle }
public enum ScrollDirection: String, Sendable { case up, down, left, right }

/// One thing the model asked to do. Coordinates are still in screenshot pixels.
public enum Action: Equatable, Sendable {
    case screenshot
    case zoom(CGRect)
    case click(CGPoint?, MouseButton, count: Int, modifiers: Set<Modifier>)
    case drag(from: CGPoint, to: CGPoint, modifiers: Set<Modifier>)
    case move(CGPoint)
    case mouseDown, mouseUp
    case cursorPosition
    case scroll(CGPoint?, ScrollDirection, amount: Int, modifiers: Set<Modifier>)
    case type(String)
    case key(KeyChord, times: Int)
    case holdKey(KeyChord, seconds: Double)
    case wait(Double)
    // Tandem's own tools
    case openApp(String)
    case openURL(URL)
    case point(CGPoint, label: String)
    case askFirst(String)

    public struct Invalid: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Model output is untrusted input: everything is checked before it becomes an action.
    public static func parse(name: String, toolset: String?, input: JSON) throws -> Action {
        func fail(_ m: String) -> Invalid { Invalid(message: m) }
        func number(_ v: Any?) -> Double? {
            guard let n = v as? NSNumber, n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        func point(_ key: String) throws -> CGPoint? {
            guard let raw = input[key], !(raw is NSNull) else { return nil }
            guard let a = raw as? [Any], a.count == 2, let x = number(a[0]), let y = number(a[1]) else {
                throw fail("\(key) must be [x, y].")
            }
            return CGPoint(x: x, y: y)
        }
        func needPoint(_ key: String) throws -> CGPoint {
            guard let p = try point(key) else { throw fail("\(name) needs \(key).") }
            return p
        }
        func string(_ key: String) throws -> String {
            guard let s = input[key] as? String, !s.isEmpty else { throw fail("\(name) needs \(key).") }
            return s
        }
        func modifiers() throws -> Set<Modifier> {
            guard let s = input["text"] as? String, !s.isEmpty else { return [] }
            return try KeyChord.modifiers(from: s)
        }
        func seconds() throws -> Double {
            guard let d = number(input["duration"]), d >= 0 else { throw fail("\(name) needs duration.") }
            return min(d, 30)
        }

        if toolset == "computer" {
            switch name {
            case "screenshot": return .screenshot
            case "zoom":
                guard let a = input["region"] as? [Any], a.count == 4 else { throw fail("region must be [x0, y0, x1, y1].") }
                let n = a.compactMap(number)
                guard n.count == 4, n[2] > n[0], n[3] > n[1] else { throw fail("region must be [x0, y0, x1, y1] with x1 > x0 and y1 > y0.") }
                return .zoom(CGRect(x: n[0], y: n[1], width: n[2] - n[0], height: n[3] - n[1]))
            case "left_click": return .click(try point("coordinate"), .left, count: 1, modifiers: try modifiers())
            case "right_click": return .click(try point("coordinate"), .right, count: 1, modifiers: try modifiers())
            case "middle_click": return .click(try point("coordinate"), .middle, count: 1, modifiers: try modifiers())
            case "double_click": return .click(try point("coordinate"), .left, count: 2, modifiers: try modifiers())
            case "triple_click": return .click(try point("coordinate"), .left, count: 3, modifiers: try modifiers())
            case "left_click_drag":
                return .drag(from: try needPoint("start_coordinate"), to: try needPoint("coordinate"), modifiers: try modifiers())
            case "mouse_move": return .move(try needPoint("coordinate"))
            case "left_mouse_down": return .mouseDown
            case "left_mouse_up": return .mouseUp
            case "cursor_position": return .cursorPosition
            case "scroll":
                guard let d = ScrollDirection(rawValue: try string("scroll_direction")) else { throw fail("Unknown scroll_direction.") }
                let n = number(input["scroll_amount"]) ?? 3
                return .scroll(try point("coordinate"), d, amount: Int(min(max(n, 1), 50)), modifiers: try modifiers())
            case "type": return .type(try string("text"))
            case "key":
                let times = Int(min(max(number(input["repeat"]) ?? 1, 1), 100))
                return .key(try KeyChord(try string("text")), times: times)
            case "hold_key": return .holdKey(try KeyChord(try string("text")), seconds: try seconds())
            case "wait": return .wait(try seconds())
            default: throw fail("Tandem doesn't support \(name).")
            }
        }

        switch name {
        case "open_app": return .openApp(try string("name"))
        case "open_url":
            guard let url = URL(string: try string("url")), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.host != nil else { throw fail("Only http and https links can be opened.") }
            return .openURL(url)
        case "point_at": return .point(try needPoint("coordinate"), label: (input["label"] as? String) ?? "")
        case "ask_first": return .askFirst(try string("action"))
        default: throw fail("Tandem doesn't have a tool called \(name).")
        }
    }

    /// Every screenshot coordinate the action uses, so bounds can be checked in one place.
    public var points: [CGPoint] {
        switch self {
        case .click(let p, _, _, _), .scroll(let p, _, _, _): return p.map { [$0] } ?? []
        case .drag(let a, let b, _): return [a, b]
        case .move(let p), .point(let p, _): return [p]
        default: return []
        }
    }

    /// True when the action only looks, waits or points.
    public var isPassive: Bool {
        switch self {
        case .screenshot, .zoom, .cursorPosition, .wait, .point, .move, .scroll, .askFirst: return true
        default: return false
        }
    }
}
