// Cuts the two icons out of Artwork/original.png: swift Artwork/cutout.swift Artwork/original.png <output folder>
import AppKit

let source = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!.cgImage!
let out = URL(fileURLWithPath: CommandLine.arguments[2])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func context(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
let W = source.width / 2, H = source.height
for (n, name) in ["parachute", "chevron"].enumerated() {
    let c = context(W, H)
    c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
    c.draw(source, in: CGRect(x: -n * W, y: 0, width: source.width, height: H))
    let px = c.data!.bindMemory(to: UInt8.self, capacity: W * H * 4)
    // Everything near white that connects to the edge of the picture is background. White inside the cloud isn't.
    func white(_ i: Int) -> Bool { min(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) > 236 }
    var outside = [Bool](repeating: false, count: W * H), stack: [Int] = []
    for x in 0..<W { stack += [x, (H - 1) * W + x] }
    for y in 0..<H { stack += [y * W, y * W + W - 1] }
    while let i = stack.popLast() {
        if outside[i] || !white(i) { continue }
        outside[i] = true
        let x = i % W
        if x > 0 { stack.append(i - 1) }; if x < W - 1 { stack.append(i + 1) }
        if i >= W { stack.append(i - W) }; if i < W * (H - 1) { stack.append(i + W) }
    }
    // Keep only the cloud: drop specks that aren't joined to the middle.
    var cloud = [Bool](repeating: false, count: W * H); stack = [H / 2 * W + W / 2]
    while let i = stack.popLast() {
        if cloud[i] || outside[i] { continue }
        cloud[i] = true
        let x = i % W
        if x > 0 { stack.append(i - 1) }; if x < W - 1 { stack.append(i + 1) }
        if i >= W { stack.append(i - W) }; if i < W * (H - 1) { stack.append(i + W) }
    }
    // Trim the pale rim, then carry the cloud's own color outward so no white shows through the soft edge.
    for _ in 0..<2 { let old = cloud; for y in 1..<H - 1 { for x in 1..<W - 1 { let i = y * W + x; if old[i], !(old[i - 1] && old[i + 1] && old[i - W] && old[i + W]) { cloud[i] = false } } } }
    var known = cloud
    for _ in 0..<5 {
        let old = known
        for y in 1..<H - 1 { for x in 1..<W - 1 {
            let i = y * W + x
            if old[i] { continue }
            var sum = (0, 0, 0), count = 0
            for j in [i - 1, i + 1, i - W, i + W, i - W - 1, i - W + 1, i + W - 1, i + W + 1] where old[j] { sum.0 += Int(px[j * 4]); sum.1 += Int(px[j * 4 + 1]); sum.2 += Int(px[j * 4 + 2]); count += 1 }
            if count > 0 { px[i * 4] = UInt8(sum.0 / count); px[i * 4 + 1] = UInt8(sum.1 / count); px[i * 4 + 2] = UInt8(sum.2 / count); known[i] = true }
        } }
    }
    var alpha = cloud.map { $0 ? 1.0 : 0.0 }
    for _ in 0..<12 { let a = alpha; for y in 1..<H - 1 { for x in 1..<W - 1 { let i = y * W + x; var s = 0.0; for d in [-W - 1, -W, -W + 1, -1, 0, 1, W - 1, W, W + 1] { s += a[i + d] }; alpha[i] = s / 9 } } }
    // The blur evened out the outline. Sharpen it again.
    alpha = alpha.map { min(1, max(0, ($0 - 0.5) * 4 + 0.5)) }
    var box = (W, H, 0, 0)
    for y in 0..<H { for x in 0..<W { let i = y * W + x; if alpha[i] > 0.02 { box = (min(box.0, x), min(box.1, y), max(box.2, x), max(box.3, y)) }; for k in 0..<3 { px[i * 4 + k] = UInt8(Double(px[i * 4 + k]) * alpha[i]) }; px[i * 4 + 3] = UInt8(alpha[i] * 255) } }
    let cut = c.makeImage()!.cropping(to: CGRect(x: box.0, y: box.1, width: box.2 - box.0 + 1, height: box.3 - box.1 + 1))!
    print(name, cut.width, cut.height)
    // Both sit the same way on a square, so nothing jumps when they swap.
    let size = 1024, s = context(size, size), w = 920.0, h = w * Double(cut.height) / Double(cut.width)
    s.interpolationQuality = .high
    s.draw(cut, in: CGRect(x: (1024 - w) / 2, y: (1024 - h) / 2, width: w, height: h))
    let rep = NSBitmapImageRep(cgImage: s.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
}

// macOS puts a gray tile behind any app icon that isn't a square, so the resting icon brings its own white one.
let tile = context(1024, 1024)
tile.drawLinearGradient(CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), CGColor(srgbRed: 0.90, green: 0.95, blue: 1, alpha: 1)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: 1024), end: .zero, options: [])
tile.interpolationQuality = .high
tile.draw(NSBitmapImageRep(data: try! Data(contentsOf: out.appendingPathComponent("parachute.png")))!.cgImage!, in: CGRect(x: 92, y: 92, width: 840, height: 840))
try! NSBitmapImageRep(cgImage: tile.makeImage()!).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("tile.png"))
