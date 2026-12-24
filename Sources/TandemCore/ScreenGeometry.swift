import CoreGraphics

/// Maps between the picture the model sees and the real display.
public struct ScreenGeometry: Equatable, Sendable {
    /// Size of the screenshot sent to the model, in pixels.
    public let image: CGSize
    /// The display in global points, origin at the top left of the main display (what CGEvent uses).
    public let display: CGRect

    public init(display: CGRect, maxEdge: Int = 1456, maxTokens: Int = 1800) {
        self.display = display
        let size = Self.fit(width: Int(display.width), height: Int(display.height), maxEdge: maxEdge, maxTokens: maxTokens)
        self.image = CGSize(width: size.width, height: size.height)
    }

    public func toDisplay(_ p: CGPoint) -> CGPoint {
        CGPoint(x: display.minX + p.x * display.width / image.width,
                y: display.minY + p.y * display.height / image.height)
    }

    public func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: ((p.x - display.minX) * image.width / display.width).rounded(),
                y: ((p.y - display.minY) * image.height / display.height).rounded())
    }

    public func contains(_ p: CGPoint) -> Bool {
        p.x >= 0 && p.y >= 0 && p.x < image.width && p.y < image.height
    }

    /// The largest size with the same shape that stays within the model's image limits.
    /// The API rejects oversized screenshots, so this has to be exact. Never enlarges.
    public static func fit(width: Int, height: Int, maxEdge: Int, maxTokens: Int) -> (width: Int, height: Int) {
        func tiles(_ n: Int) -> Int { (n + 27) / 28 }
        func fits(_ w: Int, _ h: Int) -> Bool {
            tiles(w) * 28 <= maxEdge && tiles(h) * 28 <= maxEdge && tiles(w) * tiles(h) <= maxTokens
        }
        if fits(width, height) { return (width, height) }
        if height > width {
            let r = fit(width: height, height: width, maxEdge: maxEdge, maxTokens: maxTokens)
            return (r.height, r.width)
        }
        let aspect = Double(width) / Double(height)
        func heightFor(_ w: Int) -> Int { max(Int((Double(w) / aspect).rounded(.toNearestOrEven)), 1) }
        var lo = 1, hi = width
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if fits(mid, heightFor(mid)) { lo = mid } else { hi = mid }
        }
        return (lo, heightFor(lo))
    }
}
