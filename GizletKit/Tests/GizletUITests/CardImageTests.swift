import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

/// A Gizlet site for one test's model, by URL; anything it does not serve
/// fails as an unreachable server does. Each test uses its own origin.
final class FakeSiteProtocol: URLProtocol {
    nonisolated(unsafe) private static var stored: [String: Data] = [:]
    nonisolated(unsafe) private static var storedRequests: [String] = []
    nonisolated(unsafe) private static var held: Set<String> = []
    private static let lock = NSLock()

    static func serve(_ responses: [String: Data]) {
        lock.withLock { stored.merge(responses) { $1 } }
    }

    static func drop(_ keys: some Sequence<String>) {
        lock.withLock {
            for key in keys { stored.removeValue(forKey: key) }
        }
    }

    /// Keeps the answer to `url` back until `release`, as a slow site does.
    static func hold(_ url: String) { lock.withLock { _ = held.insert(url) } }
    static func release(_ url: String) { lock.withLock { _ = held.remove(url) } }

    static func requests(to origin: String) -> [String] {
        lock.withLock { storedRequests.filter { $0.hasPrefix(origin) } }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeSiteProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.url!.absoluteString
        Self.lock.withLock { Self.storedRequests.append(key) }
        while Self.lock.withLock({ Self.held.contains(key) }) { usleep(5_000) }
        let body = Self.lock.withLock { Self.stored[key] }
        guard let body else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "\(body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Runs a tool and returns what it wrote, failing the test when it fails.
@discardableResult
func run(_ tool: String, _ arguments: [String], input: Data? = nil) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let pipe = Pipe()
    if input != nil { process.standardInput = pipe }
    try process.run()
    if let input {
        pipe.fileHandleForWriting.write(input)
        try pipe.fileHandleForWriting.close()
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0, "\(tool) failed")
    return data
}

/// A Gizlet OS release with an R36 image and its Runtime and Launcher, as
/// the site serves it, signed with a key made for the test.
struct FakeRelease {
    let origin: String
    let tag: String
    let key: String
    let responses: [String: Data]

    init(origin: String, tag: String) throws {
        var raw = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
        raw.replaceSubrange(440..<444, with: [0x30, 0x50, 0x33, 0x36])
        raw[510] = 0x55
        raw[511] = 0xAA
        raw.replaceSubrange(1024..<1024 + tag.utf8.count, with: Data(tag.utf8))
        let gz = try run("/usr/bin/gzip", ["-c"], input: raw)
        let runtime = Data(repeating: 1, count: 3000), launcher = Data(repeating: 2, count: 2000)
        let manifest = Data("""
            {"schema_version": 1, "tag": "\(tag)",
             "boards": {"gameconsole": {"r36": {"image": {"path": "boards/gameconsole/r36/gizlet-os-r36.img.gz", "sha256": "\(sha256(of: gz))", "bytes": \(gz.count)}}}},
             "ota": {"protocol": 2, "arch": "aarch64", "runtime_abi": 1,
                     "runtime": {"path": "runtime/gizlet-runtime-1.sqfs", "sha256": "\(sha256(of: runtime))", "bytes": \(runtime.count)},
                     "launcher": {"path": "launcher/gizlet-launcher.gizlet", "sha256": "\(sha256(of: launcher))", "bytes": \(launcher.count)}}}
            """.utf8)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-ui-sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keyFile = directory.appendingPathComponent("key"), message = directory.appendingPathComponent("manifest.json")
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", keyFile.path])
        try manifest.write(to: message)
        try run("/usr/bin/ssh-keygen", ["-q", "-Y", "sign", "-f", keyFile.path, "-n", TrustedKeys.osReleaseNamespace, message.path])
        let base = "\(origin)/assets/releases/\(tag)"
        self.origin = origin
        self.tag = tag
        key = try String(contentsOf: keyFile.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        responses = [
            "\(origin)/api/v1/os/releases/latest": Data(#"{"tag": "\#(tag)", "manifest_url": "\#(base)/manifest.json", "signature_url": "\#(base)/manifest.json.sig"}"#.utf8),
            "\(base)/manifest.json": manifest,
            "\(base)/manifest.json.sig": try Data(contentsOf: message.appendingPathExtension("sig")),
            "\(base)/boards/gameconsole/r36/gizlet-os-r36.img.gz": gz,
            "\(base)/runtime/gizlet-runtime-1.sqfs": runtime,
            "\(base)/launcher/gizlet-launcher.gizlet": launcher,
        ]
    }
}

/// The system update of release `tag`, as the Launcher keeps one beside the images.
func cacheBundle(in root: DataRoot, tag: String) throws {
    let bundles = root.launcher.appendingPathComponent("os-bundles", isDirectory: true)
    try FileManager.default.createDirectory(at: bundles.appendingPathComponent(tag, isDirectory: true), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: bundles.appendingPathComponent("\(tag)/manifest.json"))
    try Data(#"{"tag": "\#(tag)", "bytes": 4096}"#.utf8).write(to: bundles.appendingPathComponent("\(tag).json"))
}

let r36 = OSBoard(vendor: "gameconsole", model: "r36")!

@Suite(.serialized) @MainActor struct CardImageTests {
    /// A model whose Gizlet site is a fake one at its own origin: `release`
    /// when it has one, else a site that cannot be reached.
    func siteModel(_ root: DataRoot, release tag: String?, online: Bool = true) throws -> (AppModel, FakeRelease?) {
        let origin = "https://r\(UUID().uuidString.lowercased().filter(\.isHexDigit)).test"
        // The model's site is fixed when it is made: no site detection, no real network.
        setenv("GIZLET_MIRROR", origin, 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = englishModel(root)
        try #require(model.site.origin.absoluteString.hasPrefix(origin))
        let release = try tag.map { try FakeRelease(origin: origin, tag: $0) }
        if let release, online { FakeSiteProtocol.serve(release.responses) }
        let session = FakeSiteProtocol.session()
        let key = release?.key ?? TrustedKeys.osRelease
        model.flashModel.session = session
        model.flashModel.makeFeed = { site in try OSReleaseFeed(site: site, key: key, session: session) }
        return (model, release)
    }

    /// The user's case: v0.5.0 and its system update on this Mac, v0.5.1 on the
    /// site. Selecting a card downloads v0.5.1 with its Runtime and Launcher,
    /// and Update System… then writes v0.5.1, with no visit to Updates.
    @Test func aSelectedCardGetsTheNewestImageAndItsSystemUpdate() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        let (model, _) = try siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        #expect(model.cardModel.systemSource?.tag == "v0.5.0")

        await flash.refreshCardImage(reason: "disk9 selected")
        #expect(flash.installed[r36]?.releaseTag == "v0.5.1")
        #expect(flash.bundles.installed("v0.5.1") != nil)
        #expect(flash.bundles.installed("v0.5.0") == nil)
        #expect(flash.cardImageStatus == .current("v0.5.1"))
        #expect(model.cardModel.systemSource?.tag == "v0.5.1")

        model.cardModel.requestSystemUpdate(card())
        #expect(model.cardModel.notice == nil)
        #expect(model.cardModel.confirming == .updateSystem(card()))
        let log = launcherLog(root)
        #expect(log.contains("Card: downloading Gizlet OS v0.5.1 for gameconsole/r36 (disk9 selected); this Mac has v0.5.0."))
        #expect(log.contains("Card: Gizlet OS v0.5.1 is downloaded."))
        #expect(log.contains("Card: asking to confirm the update of disk9 to Gizlet OS v0.5.1."))
    }

    /// Erase and Write with no image on this Mac gets the newest one.
    @Test func eraseAndWriteGetsAnImageWhenNoneIsHere() async throws {
        let root = try scratchRoot()
        let (model, _) = try siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        #expect(!flash.sourceReady)
        await flash.refreshCardImage(reason: "Erase and Write")
        #expect(flash.sourceReady)
        #expect(flash.cachedImage?.releaseTag == "v0.5.1")
        #expect(flash.cachedImage?.isGizletR36S == true)
        #expect(flash.bundles.installed("v0.5.1") != nil)
    }

    /// An image kept under a board the release no longer lists is replaced by the release's.
    @Test func anImageOfAnEarlierBoardNameGivesWayToTheRelease() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36s", tag: "v0.4.62")
        let (model, _) = try siteModel(root, release: "v0.5.1")
        await model.flashModel.refreshCardImage(reason: "disk9 selected")
        #expect(model.flashModel.cardBoard == r36)
        #expect(model.cardModel.systemSource?.tag == "v0.5.1")
    }

    /// The newest image here, its system update missing: only that downloads.
    @Test func aMissingSystemUpdateDownloadsAlone() async throws {
        let root = try scratchRoot()
        let (model, release) = try siteModel(root, release: "v0.5.1")
        let origin = try #require(release).origin
        await model.flashModel.refreshCardImage(reason: "first")
        let bundles = model.flashModel.bundles
        try FileManager.default.removeItem(at: bundles.root.appendingPathComponent("v0.5.1.json"))
        #expect(bundles.installed("v0.5.1") == nil)
        let images = FakeSiteProtocol.requests(to: origin).filter { $0.hasSuffix(".img.gz") }.count
        await model.flashModel.refreshCardImage(reason: "disk9 opened")
        #expect(bundles.installed("v0.5.1") != nil)
        #expect(FakeSiteProtocol.requests(to: origin).filter { $0.hasSuffix(".img.gz") }.count == images)
        #expect(launcherLog(root).contains("Card: downloading the Runtime and Launcher of Gizlet OS v0.5.1 (disk9 opened)."))
    }

    /// Offline, the image on this Mac is used, and the page says so.
    @Test func offlineTheImageHereIsUsed() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        let (model, _) = try siteModel(root, release: nil)
        await model.flashModel.refreshCardImage(reason: "disk9 selected")
        guard case .offline(let cached, let reason) = model.flashModel.cardImageStatus else {
            Issue.record("expected offline, got \(String(describing: model.flashModel.cardImageStatus))")
            return
        }
        #expect(cached == "v0.5.0")
        #expect(!reason.isEmpty)
        #expect(model.cardModel.systemSource?.tag == "v0.5.0")
        model.cardModel.requestSystemUpdate(card())
        #expect(model.cardModel.confirming == .updateSystem(card()))
        #expect(launcherLog(root).contains("Card: the newest Gizlet OS cannot be found (disk9 selected)"))
        #expect(launcherLog(root).contains("using v0.5.0 from this Mac"))
    }

    /// Offline with no image, Update System… says why, and how to get one.
    @Test func offlineWithNoImageSaysWhy() async throws {
        let root = try scratchRoot()
        let (model, _) = try siteModel(root, release: nil)
        await model.flashModel.refreshCardImage(reason: "disk9 selected")
        guard case .offline(nil, _) = model.flashModel.cardImageStatus else {
            Issue.record("expected offline with no image, got \(String(describing: model.flashModel.cardImageStatus))")
            return
        }
        model.cardModel.requestSystemUpdate(card())
        #expect(model.cardModel.confirming == nil)
        #expect(model.cardModel.notice?.message.contains("No Gizlet OS image is on this Mac, and the newest could not be downloaded") == true)
        #expect(model.cardModel.notice?.message.contains("Updates") == false)
    }
}

@Suite(.serialized) @MainActor struct CardImageWaitTests {
    /// Offline with no image, then the site answers again (here, as the
    /// check every two minutes does): the image downloads without another click.
    @Test func theImageDownloadsOnceTheSiteAnswersAgain() async throws {
        let root = try scratchRoot()
        let (model, release) = try CardImageTests().siteModel(root, release: "v0.5.1", online: false)
        let flash = model.flashModel!
        await flash.refreshCardImage(reason: "disk9 selected")
        guard case .offline(nil, _) = flash.cardImageStatus else {
            Issue.record("expected offline, got \(String(describing: flash.cardImageStatus))")
            return
        }
        FakeSiteProtocol.serve(try #require(release).responses)
        await flash.loadRelease()
        // The download runs on its own: wait for it, image and Runtime and Launcher, to finish.
        for _ in 0..<400 where flash.cardImageStatus != .current("v0.5.1") {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(flash.cardImageStatus == .current("v0.5.1"))
        #expect(flash.installed[r36]?.releaseTag == "v0.5.1")
        #expect(launcherLog(root).contains("Card: downloading Gizlet OS v0.5.1 for gameconsole/r36 (the Gizlet site answered again); this Mac has no image."))
    }

    /// While the newest release is looked for, Erase and Write waits rather
    /// than write the older image here, and a confirmation says why.
    @Test func eraseWaitsForTheNewestRelease() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        let (model, release) = try CardImageTests().siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        #expect(flash.sourceReady)
        let latest = "\(try #require(release).origin)/api/v1/os/releases/latest"
        FakeSiteProtocol.hold(latest)
        let refresh = Task { await flash.refreshCardImage(reason: "Erase and Write") }
        for _ in 0..<1000 where flash.cardImageWork == nil { await Task.yield() }
        #expect(flash.cardImageWork == .checking)
        #expect(!flash.sourceReady)
        await model.cardModel.confirm(.erase(card()))
        #expect(model.cardModel.notice?.title == "Erase and Write cannot start yet")
        #expect(model.cardModel.phase == .idle)
        #expect(launcherLog(root).contains("Card: Erase and Write of disk9 waits for the image: The Gizlet site is being asked for the newest Gizlet OS."))
        FakeSiteProtocol.release(latest)
        await refresh.value
        #expect(flash.sourceReady)
        #expect(flash.cachedImage?.releaseTag == "v0.5.1")
    }

    /// A confirmed system update waits the same way, whichever way it would write.
    @Test func aConfirmedUpdateWaitsForTheNewestRelease() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        let (model, release) = try CardImageTests().siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        let latest = "\(try #require(release).origin)/api/v1/os/releases/latest"
        FakeSiteProtocol.hold(latest)
        let refresh = Task { await flash.refreshCardImage(reason: "disk9 selected") }
        for _ in 0..<1000 where flash.cardImageWork == nil { await Task.yield() }
        #expect(flash.cardImageWork == .checking)
        await model.cardModel.confirm(.updateSystem(card()))
        #expect(model.cardModel.notice?.title == "The system cannot be updated now")
        #expect(model.cardModel.phase == .idle)
        #expect(launcherLog(root).contains("Card: Update System for disk9 refused: Checking the Gizlet site for the newest Gizlet OS."))
        FakeSiteProtocol.release(latest)
        await refresh.value
        #expect(model.cardModel.systemSource?.tag == "v0.5.1")
    }
}
