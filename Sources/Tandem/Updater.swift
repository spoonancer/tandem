import AppKit
import Security
import TandemCore

/// Keeps a downloaded copy of Tandem up to date from its GitHub releases.
/// A new version is used only if it's signed with the same certificate as this one and its number is higher.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable { case idle, checking, downloading(String), ready(String), failed(String) }
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    @Published private(set) var state = State.idle
    @Published var automatic: Bool { didSet { UserDefaults.standard.set(automatic, forKey: "automaticUpdates"); if automatic { checkIfDue() } } }
    /// Whether restarting right now would go unnoticed.
    var canRestart: () -> Bool = { false }

    static let current = Version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ?? Version("0")!
    /// Only copies made for download have this. A copy you built yourself is yours to rebuild.
    static let feed = (Bundle.main.object(forInfoDictionaryKey: "TandemUpdates") as? String).flatMap(URL.init(string:))
    var isAvailable: Bool { Self.feed != nil }

    private var staged: (app: URL, folder: URL)?
    private var timer: Timer?

    init() {
        UserDefaults.standard.register(defaults: ["automaticUpdates": true])
        automatic = UserDefaults.standard.bool(forKey: "automaticUpdates")
    }

    func start() {
        guard isAvailable else { return }
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.automatic else { return }
                if case .ready = self.state { if self.canRestart() { self.restart(quietly: true) } } else { self.checkIfDue() }
            }
        }
        timer?.tolerance = 20
    }

    private func checkIfDue() {
        guard isAvailable, automatic, staged == nil, state != .checking else { return }
        if case .downloading = state { return }
        let last = UserDefaults.standard.double(forKey: "lastUpdateCheck"), now = Date().timeIntervalSince1970
        if now - last > 86_400 || last > now { Task { await check() } }
    }

    func check() async {
        guard staged == nil, state != .checking else { return }
        if case .downloading = state { return }
        state = .checking
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
        do {
            guard let feed = Self.feed else { return state = .idle }
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(from: feed)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return state = .idle }  // nothing released yet
            guard status == 200 else { throw Problem("GitHub didn’t answer. Try again later.") }
            guard let release = Release(data, feed: feed), release.version > Self.current else { return state = .idle }

            try Self.checkPlace()
            state = .downloading("\(release.version)")
            let (zip, answer) = try await session.download(from: release.download)
            defer { try? FileManager.default.removeItem(at: zip) }
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("The download didn’t finish. Try again later.") }
            guard (try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= Release.sizeLimit else { throw Problem("The download is far too big to be Tandem, so it wasn’t used.") }
            staged = try await Task.detached { try Self.unpack(zip, expecting: release.version) }.value
            state = .ready("\(release.version)")
        } catch { state = .failed(error.localizedDescription) }
    }

    /// Puts the new version in place of this one. The old copy stays until the new one is fully there.
    func install() throws {
        guard let staged else { return }
        defer { try? FileManager.default.removeItem(at: staged.folder); self.staged = nil }
        // It has been waiting on disk, so look once more before trusting it.
        try Self.verify(staged.app)
        _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: staged.app, options: .usingNewMetadataOnly)
    }

    func restart(quietly: Bool = false) {
        do { try install() } catch { return state = .failed(error.localizedDescription) }
        state = .idle
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits for this copy to quit, then opens the new one.
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; if [ -n \"$3\" ]; then exec open \"$2\" --args --updated; else exec open \"$2\"; fi", "sh", "\(getpid())", Bundle.main.bundlePath, quietly ? "1" : ""]
        try? p.run()
        NSApp.terminate(nil)
    }

    func installOnQuit() { if automatic, staged != nil { try? install() } }

    // MARK: is it really Tandem?

    private static func checkPlace() throws {
        let here = Bundle.main.bundleURL
        guard !here.path.contains("/AppTranslocation/"), !here.path.hasPrefix("/Volumes/") else { throw Problem("Move Tandem to your Applications folder to get updates.") }
        guard FileManager.default.isWritableFile(atPath: here.deletingLastPathComponent().path) else { throw Problem("Tandem can’t change the folder it’s in. Download the new version from its website.") }
    }

    nonisolated private static func unpack(_ zip: URL, expecting version: Version) throws -> (URL, URL) {
        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: Bundle.main.bundleURL, create: true)
        do {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, folder.path]
            p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            let app = folder.appendingPathComponent("Tandem.app")
            guard p.terminationStatus == 0, files.fileExists(atPath: app.path), try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Problem("The download was damaged, so it wasn’t used.") }
            try verify(app)
            // The signature covers these, unlike what GitHub says.
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            guard let found = (info?["CFBundleShortVersionString"] as? String).flatMap(Version.init), found == version,
                  let mine = Version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""), found > mine else { throw Problem("The download isn’t the version it claims to be, so it wasn’t used.") }
            if let needs = info?["LSMinimumSystemVersion"] as? String {
                let v = needs.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: v[0], minorVersion: v[1], patchVersion: v[2])) else { throw Problem("The next version needs macOS \(needs).") }
            }
            return (app, folder)
        } catch { try? files.removeItem(at: folder); throw error }
    }

    /// Passes only an intact app that meets this copy's own signing requirement: same app, same certificate.
    nonisolated private static func verify(_ app: URL) throws {
        let refused = Problem("The download isn’t signed by Tandem’s maker, so it wasn’t used.")
        var me: SecCode?, mine: SecStaticCode?, rule: SecRequirement?, info: CFDictionary?, theirs: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopySigningInformation(mine, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [Any], !certificates.isEmpty,
              SecCodeCopyDesignatedRequirement(mine, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCreateWithPath(app as CFURL, [], &theirs) == errSecSuccess, let theirs else { throw refused }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(theirs, flags, rule) == errSecSuccess else { throw refused }
    }
}
