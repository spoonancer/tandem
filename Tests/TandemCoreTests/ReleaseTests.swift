import Foundation
import Testing
@testable import TandemCore

@Suite struct ReleaseTests {
    let feed = URL(string: "https://api.github.com/repos/a/b/releases/latest")!
    func json(_ tag: String = "v0.3.1", name: String = "Tandem.zip", url: String = "https://github.com/a/b/Tandem.zip", size: Int = 100, extra: JSON = [:]) -> Data {
        let o: JSON = ["tag_name": tag, "assets": [["name": name, "browser_download_url": url, "size": size] as JSON]]
        return try! JSONSerialization.data(withJSONObject: o.merging(extra) { $1 })
    }

    @Test func versionsCompareByNumber() {
        #expect(Version("0.10.0")! > Version("0.9.9")!)
        #expect(Version("v1.2")! == Version("1.2.0")!)
        #expect(Version("0.3.0")! < Version("0.3.1")!)
        for bad in ["", "v", "1..2", "1.2-beta", "1.-2", "1.2.3.4.5", "９.0"] { #expect(Version(bad) == nil) }
    }
    @Test func readsARelease() {
        let r = Release(json(), feed: feed)
        #expect(r?.version == Version("0.3.1")!)
        #expect(r?.download.host == "github.com")
    }
    @Test func ignoresWhatItShouldNotInstall() {
        #expect(Release(json(extra: ["draft": true]), feed: feed) == nil)
        #expect(Release(json(extra: ["prerelease": true]), feed: feed) == nil)
        #expect(Release(json(name: "Other.zip"), feed: feed) == nil)
        #expect(Release(json(url: "http://github.com/a/b/Tandem.zip"), feed: feed) == nil)
        #expect(Release(json(url: "file:///tmp/Tandem.zip"), feed: feed) == nil)
        #expect(Release(json(size: 900_000_000), feed: feed) == nil)
        #expect(Release(json("nightly"), feed: feed) == nil)
        #expect(Release(Data("<html>".utf8), feed: feed) == nil)
    }
}
