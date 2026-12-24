import Foundation

/// A version such as 0.3.1. Missing parts count as zero, so 1.2 and 1.2.0 are equal.
public struct Version: Comparable, CustomStringConvertible, Sendable {
    let parts: [Int]
    public init?(_ s: String) {
        let numbers = (s.hasPrefix("v") ? String(s.dropFirst()) : s).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(numbers.count) else { return nil }
        var parts: [Int] = []
        for n in numbers {
            guard !n.isEmpty, n.count < 7, n.allSatisfy({ $0.isASCII && $0.isNumber }), let i = Int(n) else { return nil }
            parts.append(i)
        }
        self.parts = parts + Array(repeating: 0, count: 4 - parts.count)
        description = numbers.joined(separator: ".")
    }
    public let description: String
    public static func == (a: Version, b: Version) -> Bool { a.parts == b.parts }
    public static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

/// What GitHub says about the newest release. It only says where to look: the download has to prove itself.
public struct Release: Sendable {
    public static let assetName = "Tandem.zip"
    public static let sizeLimit = 300_000_000
    public let version: Version
    public let download: URL

    /// Nil when there's nothing to offer, such as a draft or a release without the app attached.
    public init?(_ data: Data, feed: URL) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? JSON,
              o["draft"] as? Bool != true, o["prerelease"] as? Bool != true,
              let tag = o["tag_name"] as? String, let version = Version(tag),
              let asset = (o["assets"] as? [JSON])?.first(where: { $0["name"] as? String == Self.assetName }),
              (asset["size"] as? Int ?? 0) <= Self.sizeLimit,
              let link = asset["browser_download_url"] as? String, let url = URL(string: link),
              url.scheme == "https" || (feed.scheme == "http" && url.host == feed.host) else { return nil }
        self.version = version
        download = url
    }
}
