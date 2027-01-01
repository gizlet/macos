import AppKit
import Foundation
@testable import GizletCore
@testable import GizletUI
import SwiftUI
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

    /// Local-first behavior: with v0.5.0 on this Mac and v0.5.1 on the site,
    /// selecting a card checks metadata only, keeps v0.5.0 usable immediately,
    /// and advertises v0.5.1. Clicking Update downloads v0.5.1 in place with its
    /// Runtime and Launcher, after which Update System… writes v0.5.1.
    @Test func aSelectedCardKeepsLocalImageAndUpdatesInPlaceWhenRequested() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        let (model, _) = try siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        #expect(model.cardModel.systemSource?.tag == "v0.5.0")

        await flash.refreshCardImage(reason: "disk9 selected")
        #expect(flash.installed[r36]?.releaseTag == "v0.5.0")
        #expect(flash.bundles.installed("v0.5.0") != nil)
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.5.1", cached: "v0.5.0"))
        #expect(flash.cardImageWork == nil)
        #expect(flash.sourceReady)
        #expect(model.cardModel.systemSource?.tag == "v0.5.0")

        // User can update a card immediately with the local v0.5.0 image.
        model.cardModel.requestSystemUpdate(card())
        #expect(model.cardModel.notice == nil)
        #expect(model.cardModel.confirming == .updateSystem(card()))
        model.cardModel.confirming = nil

        // Explicit in-place update replaces v0.5.0 with v0.5.1 and its bundle.
        await flash.download(r36)
        #expect(flash.installed[r36]?.releaseTag == "v0.5.1")
        #expect(flash.bundles.installed("v0.5.1") != nil)
        #expect(flash.bundles.installed("v0.5.0") == nil)
        #expect(flash.cardImageStatus == .current("v0.5.1"))
        #expect(model.cardModel.systemSource?.tag == "v0.5.1")

        model.cardModel.requestSystemUpdate(card())
        #expect(model.cardModel.notice == nil)
        #expect(model.cardModel.confirming == .updateSystem(card()))
        #expect(launcherLog(root).contains("Card: asking to confirm the update of disk9 to Gizlet OS v0.5.1."))
    }

    /// Erase and Write with no image on this Mac advertises the release without auto-downloading
    /// until the user explicitly clicks Download.
    @Test func eraseAndWriteDownloadsOnlyWhenRequested() async throws {
        let root = try scratchRoot()
        let (model, _) = try siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        #expect(!flash.sourceReady)
        await flash.refreshCardImage(reason: "Erase and Write")
        #expect(!flash.sourceReady)
        #expect(flash.installed[r36] == nil)
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.5.1", cached: nil))

        await flash.download(r36)
        #expect(flash.sourceReady)
        #expect(flash.cachedImage?.releaseTag == "v0.5.1")
        #expect(flash.cachedImage?.isGizletR36S == true)
        #expect(flash.bundles.installed("v0.5.1") != nil)
    }

    /// A legacy board name stays usable locally and switches to the release's renamed board
    /// once the user explicitly downloads the update.
    @Test func anImageOfAnEarlierBoardNameGivesWayToTheReleaseOnUpdate() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36s", tag: "v0.4.62")
        let (model, _) = try siteModel(root, release: "v0.5.1")
        await model.flashModel.refreshCardImage(reason: "disk9 selected")
        #expect(model.flashModel.cardBoard == r36)
        #expect(model.cardModel.systemSource?.tag == "v0.4.62")
        #expect(model.flashModel.cardImageStatus == .updateAvailable(tag: "v0.5.1", cached: "v0.4.62"))

        await model.flashModel.download(r36)
        #expect(model.flashModel.cardBoard == r36)
        #expect(model.cardModel.systemSource?.tag == "v0.5.1")
    }

    /// Metadata refresh does not auto-download a missing system update; explicit retry downloads only the bundle.
    @Test func aMissingSystemUpdateDownloadsOnlyOnRetry() async throws {
        let root = try scratchRoot()
        let (model, release) = try siteModel(root, release: "v0.5.1")
        let origin = try #require(release).origin
        await model.flashModel.refreshCardImage(reason: "first")
        await model.flashModel.download(r36)
        let bundles = model.flashModel.bundles
        try FileManager.default.removeItem(at: bundles.root.appendingPathComponent("v0.5.1.json"))
        #expect(bundles.installed("v0.5.1") == nil)
        let images = FakeSiteProtocol.requests(to: origin).filter { $0.hasSuffix(".img.gz") }.count
        await model.flashModel.refreshCardImage(reason: "disk9 opened")
        #expect(bundles.installed("v0.5.1") == nil)

        await model.flashModel.retryCardImageDownload(for: r36)
        #expect(bundles.installed("v0.5.1") != nil)
        #expect(FakeSiteProtocol.requests(to: origin).filter { $0.hasSuffix(".img.gz") }.count == images)
        #expect(launcherLog(root).contains("Card: the Runtime and Launcher of Gizlet OS v0.5.1 are downloaded."))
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
    /// Offline with no image, then the site answers again: metadata updates so the release
    /// is offered without auto-downloading.
    @Test func metadataUpdatesWhenSiteAnswersAgainWithoutAutoDownload() async throws {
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
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.5.1", cached: nil))
        #expect(flash.installed[r36] == nil)
    }

    /// While metadata is being checked, a cached image remains ready and Erase and Write is not blocked.
    @Test func metadataCheckDoesNotBlockWritingACachedImage() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        let (model, release) = try CardImageTests().siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        #expect(flash.sourceReady)
        let latest = "\(try #require(release).origin)/api/v1/os/releases/latest"
        FakeSiteProtocol.hold(latest)
        let refresh = Task { await flash.refreshCardImage(reason: "Erase and Write") }
        for _ in 0..<1000 where flash.cardImageStatus != .checking { await Task.yield() }
        #expect(flash.cardImageStatus == .checking)
        #expect(flash.cardImageWork == nil)
        #expect(flash.sourceReady)
        FakeSiteProtocol.release(latest)
        await refresh.value
        #expect(flash.sourceReady)
        #expect(flash.cachedImage?.releaseTag == "v0.5.0")
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.5.1", cached: "v0.5.0"))
    }

    /// An explicit user-started download blocks Erase and Write and Update System for that board
    /// until it finishes or is cancelled; cancelling keeps the existing cached image intact.
    @Test func explicitDownloadBlocksWritesAndCancelPreservesExistingImage() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        let (model, release) = try CardImageTests().siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        await flash.loadRelease()
        let imageURL = "\(try #require(release).origin)/assets/releases/v0.5.1/boards/gameconsole/r36/gizlet-os-r36.img.gz"
        FakeSiteProtocol.hold(imageURL)
        defer { FakeSiteProtocol.release(imageURL) }

        let downloadTask = Task { await flash.download(r36) }
        for _ in 0..<400 {
            if case .downloading("v0.5.1", false, _) = flash.cardImageStatus(for: r36) { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(flash.cardImageWork(for: r36) == .downloading("v0.5.1"))
        #expect(!flash.sourceReady)
        #expect(!flash.canDelete(r36))
        await model.cardModel.confirm(.erase(card()))
        #expect(model.cardModel.notice?.title == "Erase and Write cannot start yet")
        await model.cardModel.confirm(.updateSystem(card()))
        #expect(model.cardModel.notice?.title == "The system cannot be updated now")

        flash.cancelDownload(r36)
        FakeSiteProtocol.release(imageURL)
        await downloadTask.value
        #expect(flash.installed[r36]?.releaseTag == "v0.5.0")
        #expect(flash.downloadErrors[r36] == nil)
        #expect(flash.cardImageWork(for: r36) == nil)
        #expect(flash.sourceReady)
        #expect(flash.canDelete(r36))
    }

    /// Deleting a cached board removes it, keeps other cached boards, and respects pending update protection.
    @Test func deleteImageRemovesCachedBoardAndRespectsPendingUpdateProtection() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root, board: "gameconsole/r36", tag: "v0.5.0")
        try cacheBundle(in: root, tag: "v0.5.0")
        try cacheImage(in: root, board: "allwinner/h700", tag: "v0.5.0")
        let (model, _) = try CardImageTests().siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        #expect(flash.canDelete(r36))
        #expect(flash.canDelete(.h700))

        // Protect r36 by staging it for a pending system update.
        flash.source = .cached(r36)
        #expect(await model.cardModel.toggleSystem())
        #expect(flash.isProtectedForPendingUpdate(r36))
        #expect(!flash.canDelete(r36))
        #expect(flash.canDelete(.h700))

        try flash.deleteImage(.h700)
        #expect(flash.installed[.h700] == nil)
        #expect(flash.installed[r36] != nil)

        // Undo the pending update, then delete r36 too; its now-unused bundle is pruned immediately
        // so a subsequent download cannot race against a stale deferred snapshot.
        _ = await model.cardModel.toggleSystem()
        #expect(flash.canDelete(r36))
        try flash.deleteImage(r36)
        #expect(flash.installed[r36] == nil)
        #expect(flash.bundles.installed("v0.5.0") == nil)

        await flash.loadRelease()
        await flash.download(r36)
        #expect(flash.installed[r36]?.releaseTag == "v0.5.1")
        #expect(flash.bundles.installed("v0.5.1") != nil)
    }

    /// Cancelling during the Runtime/Launcher phase leaves the image installed, exposes
    /// `.systemBundleMissing`, and allows completing the bundle with a bundle-only download.
    @Test func cancellingSystemBundlePhaseExposesBundleOnlyDownload() async throws {
        let root = try scratchRoot()
        let (model, release) = try CardImageTests().siteModel(root, release: "v0.5.1")
        let flash = model.flashModel!
        await flash.loadRelease()
        let runtimeURL = "\(try #require(release).origin)/assets/releases/v0.5.1/runtime/gizlet-runtime-1.sqfs"
        FakeSiteProtocol.hold(runtimeURL)
        defer { FakeSiteProtocol.release(runtimeURL) }

        let downloadTask = Task { await flash.download(r36) }
        for _ in 0..<400 {
            if case .downloading("v0.5.1", true, _) = flash.cardImageStatus(for: r36) { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard case .downloading("v0.5.1", true, _) = flash.cardImageStatus(for: r36) else {
            Issue.record("expected system bundle downloading, got \(String(describing: flash.cardImageStatus(for: r36)))")
            return
        }

        flash.cancelDownload(r36)
        FakeSiteProtocol.release(runtimeURL)
        await downloadTask.value

        #expect(flash.installed[r36]?.releaseTag == "v0.5.1")
        #expect(flash.bundles.installed("v0.5.1") == nil)
        #expect(flash.downloadErrors[r36] == nil)
        #expect(flash.needsSystemBundle(for: r36))
        #expect(flash.cardImageStatus(for: r36) == .systemBundleMissing(tag: "v0.5.1"))

        await flash.downloadSystem(r36)
        #expect(flash.bundles.installed("v0.5.1") != nil)
        #expect(!flash.needsSystemBundle(for: r36))
        #expect(flash.cardImageStatus(for: r36) == .current("v0.5.1"))
    }
}

/// A multi-SoC Gizlet OS release (RK3326, H700, A133) served from a fake origin.
private struct MultiSoCFakeRelease {
    let origin: String
    let tag: String
    let key: String
    let responses: [String: Data]

    init(origin: String, tag: String) throws {
        let specs: [(OSBoard, UInt32)] = [
            (.rk3326, CardLayout.diskSignature),
            (.h700, CardLayout.h700DiskSignature),
            (.h700Lpddr3, CardLayout.h700Lpddr3DiskSignature),
            (.a133, CardLayout.a133DiskSignature),
        ]
        var boardJSONByVendor: [String: [String: String]] = [:]
        var responses: [String: Data] = [:]
        let base = "\(origin)/assets/releases/\(tag)"
        for (index, (board, signature)) in specs.enumerated() {
            var raw = Data((0..<65_536).map { UInt8(truncatingIfNeeded: ($0 &+ index * 17) &* 2_654_435_761 >> 13) })
            for i in 0..<4 { raw[440 + i] = UInt8((signature >> (8 * UInt32(i))) & 0xFF) }
            raw[510] = 0x55
            raw[511] = 0xAA
            raw.replaceSubrange(1024..<1024 + tag.utf8.count, with: Data(tag.utf8))
            let gz = try run("/usr/bin/gzip", ["-c"], input: raw)
            let path = "soc/\(board.vendor)/\(board.model)/gizlet-os-\(board.model).img.gz"
            responses["\(base)/\(path)"] = gz
            boardJSONByVendor[board.vendor, default: [:]][board.model] =
                #"{"image": {"path": "\#(path)", "sha256": "\#(sha256(of: gz))", "bytes": \#(gz.count)}}"#
        }
        let vendorsJSON = boardJSONByVendor.keys.sorted().map { vendor in
            let models = boardJSONByVendor[vendor]!.keys.sorted().map { model in
                #""\#(model)": \#(boardJSONByVendor[vendor]![model]!)"#
            }.joined(separator: ", ")
            return #""\#(vendor)": {\#(models)}"#
        }.joined(separator: ", ")
        let runtime = Data(repeating: 1, count: 3000), launcher = Data(repeating: 2, count: 2000)
        let manifest = Data("""
            {"schema_version": 1, "tag": "\(tag)",
             "boards": {\(vendorsJSON)},
             "ota": {"protocol": 2, "arch": "aarch64", "runtime_abi": 1,
                     "runtime": {"path": "runtime/gizlet-runtime-1.sqfs", "sha256": "\(sha256(of: runtime))", "bytes": \(runtime.count)},
                     "launcher": {"path": "launcher/gizlet-launcher.gizlet", "sha256": "\(sha256(of: launcher))", "bytes": \(launcher.count)}}}
            """.utf8)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-ui-multisoc-sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keyFile = directory.appendingPathComponent("key"), message = directory.appendingPathComponent("manifest.json")
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", keyFile.path])
        try manifest.write(to: message)
        try run("/usr/bin/ssh-keygen", ["-q", "-Y", "sign", "-f", keyFile.path, "-n", TrustedKeys.osReleaseNamespace, message.path])
        self.origin = origin
        self.tag = tag
        key = try String(contentsOf: keyFile.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        responses["\(origin)/api/v1/os/releases/latest"] = Data(#"{"tag": "\#(tag)", "manifest_url": "\#(base)/manifest.json", "signature_url": "\#(base)/manifest.json.sig"}"#.utf8)
        responses["\(base)/manifest.json"] = manifest
        responses["\(base)/manifest.json.sig"] = try Data(contentsOf: message.appendingPathExtension("sig"))
        responses["\(base)/runtime/gizlet-runtime-1.sqfs"] = runtime
        responses["\(base)/launcher/gizlet-launcher.gizlet"] = launcher
        self.responses = responses
    }
}

@Suite(.serialized) @MainActor struct MultiSoCCardImageTests {
    private func multiSoCModel(_ root: DataRoot, release tag: String?, online: Bool = true) throws -> (AppModel, MultiSoCFakeRelease?) {
        let origin = "https://m\(UUID().uuidString.lowercased().filter(\.isHexDigit)).test"
        setenv("GIZLET_MIRROR", origin, 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = englishModel(root)
        let release = try tag.map { try MultiSoCFakeRelease(origin: origin, tag: $0) }
        if let release, online { FakeSiteProtocol.serve(release.responses) }
        let session = FakeSiteProtocol.session()
        let key = release?.key ?? TrustedKeys.osRelease
        model.flashModel.session = session
        model.flashModel.makeFeed = { site in try OSReleaseFeed(site: site, key: key, session: session) }
        return (model, release)
    }

    private func makeCard(_ bsdName: String, bootVolume: URL) -> DiskInfo {
        DiskInfo(bsdName: bsdName, mediaName: "SD Card", vendor: "SanDisk", model: nil, size: 32_000_000_000, blockSize: 512,
                 isRemovable: true, isEjectable: true, isInternal: false, isWritable: true, protocolName: "Secure Digital",
                 isVirtual: false, isSynthesized: false, appearanceTime: 1,
                 volumes: [VolumeInfo(bsdName: "\(bsdName)s1", name: "GIZLETBOOT", kind: "msdos", mountPoint: bootVolume)])
    }

    private func cacheSoCImage(in root: DataRoot, board: OSBoard, signature: UInt32, tag: String, receiptFlag: Bool = true) throws {
        let folder = root.launcher.appendingPathComponent("os-images/\(board.id)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = UUID()
        var raw = Data(count: 4096)
        for i in 0..<4 { raw[440 + i] = UInt8((signature >> (8 * UInt32(i))) & 0xFF) }
        raw[510] = 0x55
        raw[511] = 0xAA
        try raw.write(to: folder.appendingPathComponent("\(file.uuidString).img"))
        let receipt = #"{"file": "\#(file.uuidString)", "tag": "\#(tag)", "size": 4096, "sha256": "\#(GizletCore.sha256(of: raw))", "isGizletR36S": \#(receiptFlag)}"#
        try Data(receipt.utf8).write(to: folder.appendingPathComponent("current.json"))
    }

    /// Regression test: with allwinner/a133 (even with a legacy isGizletR36S: false receipt),
    /// gameconsole/r36, and rockchip/rk3326 all cached, startup prefers RK3326 over
    /// alphabetical allwinner/a133, selecting an A133 card defaults the image picker to A133,
    /// and the user can still freely switch to RK3326 (cross-SoC) without being overridden.
    @Test func defaultsToInsertedCardSoCWhileAllowingFreeCrossSoCSwitchAndHealsLegacyReceipt() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .a133, signature: CardLayout.a133DiskSignature, tag: "v0.17.1", receiptFlag: false)
        try cacheSoCImage(in: root, board: .r36, signature: CardLayout.diskSignature, tag: "v0.7.3", receiptFlag: true)
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1", receiptFlag: true)
        try cacheBundle(in: root, tag: "v0.17.1")

        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        // Startup prefers RK3326 rather than alphabetical allwinner/a133.
        #expect(flash.source == .cached(.rk3326))
        // Legacy A133 receipt is self-healed on load.
        #expect(flash.installed[.a133]?.isGizletR36S == true)

        let a133Boot = root.url.appendingPathComponent("boot-a133", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Boot, withIntermediateDirectories: true)
        try Data("setenv gizlet_root PARTUUID=41313333-02\n".utf8).write(to: a133Boot.appendingPathComponent("boot.scr"))
        let a133Disk = makeCard("disk7", bootVolume: a133Boot)
        flash.disksChanged([a133Disk])
        flash.selection = a133Disk.bsdName

        // Selecting an A133 card defaults the OS image to A133 (matching the card's SoC).
        await model.cardModel.loadPreview(a133Disk)
        await flash.refreshCardImage(reason: "disk7 selected")
        #expect(flash.source == .cached(.a133))
        #expect(flash.cardBoard == .a133)
        #expect(flash.cardImageStatus == .current("v0.17.1"))
        #expect(model.cardModel.systemSource(for: a133Disk)?.image == flash.installed[.a133])
        model.cardModel.requestSystemUpdate(a133Disk)
        #expect(model.cardModel.notice == nil)
        #expect(model.cardModel.confirming == .updateSystem(a133Disk))

        // User freely switches the image picker to RK3326 (cross-SoC allowed), and re-loading
        // the same card's preview does not override their manual choice.
        model.cardModel.confirming = nil
        flash.source = .cached(.rk3326)
        await model.cardModel.loadPreview(a133Disk)
        await flash.refreshCardImage(reason: "rockchip/rk3326 selected")
        #expect(flash.source == .cached(.rk3326))
        #expect(flash.cardBoard == .rk3326)
        #expect(flash.cardImageStatus == .current("v0.17.1"))
        #expect(model.cardModel.systemSource(for: a133Disk)?.image == flash.installed[.rk3326])
        model.cardModel.requestSystemUpdate(a133Disk)
        #expect(model.cardModel.notice == nil)
        #expect(model.cardModel.confirming == .updateSystem(a133Disk))

        // Erase and Write lists all three current release boards without duplicating legacy gameconsole/r36.
        #expect(flash.eraseBoards == [.rk3326, .a133, .h700, .h700Lpddr3])
    }

    /// Selecting H700 or A133 when only RK3326 is cached checks metadata only and waits
    /// until the user explicitly clicks Download.
    @Test func downloadsSelectedSoCImageOnlyWhenRequested() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        await flash.loadRelease()

        flash.source = .cached(.a133)
        #expect(flash.installed[.a133] == nil)
        await flash.refreshCardImage(reason: "allwinner/a133 selected")
        #expect(flash.cardBoard == .a133)
        #expect(flash.installed[.a133] == nil)
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.17.1", cached: nil))

        await flash.download(.a133)
        #expect(flash.installed[.a133]?.releaseTag == "v0.17.1")
        #expect(flash.installed[.a133]?.isGizletR36S == true)
        #expect(flash.cardImageStatus == .current("v0.17.1"))
        #expect(model.cardModel.systemSource?.image == flash.installed[.a133])
    }

    /// Offline with only RK3326 cached: selecting a card still uses RK3326 rather than
    /// refusing based on card metadata.
    @Test func offlineCardUsesAvailableCachedImageWithoutCardSniffing() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: nil)
        let flash = model.flashModel!

        let a133Boot = root.url.appendingPathComponent("boot-a133", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Boot, withIntermediateDirectories: true)
        try Data([0]).write(to: a133Boot.appendingPathComponent("sun50i-a133-trimui-brick-pro.dtb"))
        let a133Disk = makeCard("disk7", bootVolume: a133Boot)
        flash.disksChanged([a133Disk])
        flash.selection = a133Disk.bsdName

        await model.cardModel.loadPreview(a133Disk)
        await flash.refreshCardImage(reason: "disk7 selected")
        #expect(flash.cardBoard == .rk3326)
        guard case .offline("v0.17.1", _) = flash.cardImageStatus else {
            Issue.record("expected offline with cached RK3326, got \(String(describing: flash.cardImageStatus))")
            return
        }
        #expect(model.cardModel.systemSource?.image == flash.installed[.rk3326])
        model.cardModel.requestSystemUpdate(a133Disk)
        #expect(model.cardModel.confirming == .updateSystem(a133Disk))
    }

    /// Board selection resolution enforces `supportsAuto == false` (H700/A133) by defaulting to
    /// `defaultDTB` instead of `.auto`, while keeping `.auto` for `supportsAuto == true` (RK3326).
    @Test func boardSelectionRespectsSupportsAuto() throws {
        let root = try scratchRoot()
        let model = englishModel(root)
        let card = model.cardModel!

        let rkCatalog = BoardCatalog(
            supportsAuto: true,
            defaultDTB: "r36s-v30.dtb",
            boards: [
                BoardOption(id: "r36s-v30", dtb: "r36s-v30.dtb", name: "R36S V30"),
                BoardOption(id: "g80c", dtb: "g80c.dtb", name: "G80C"),
            ]
        )
        let h700Catalog = BoardCatalog(
            supportsAuto: false,
            defaultDTB: "sun50i-h700-anbernic-rg35xx-plus.dtb",
            boards: [
                BoardOption(id: "rg35xx-plus", dtb: "sun50i-h700-anbernic-rg35xx-plus.dtb", name: "Anbernic RG35XX Plus"),
                BoardOption(id: "rg40xx-h", dtb: "sun50i-h700-anbernic-rg40xx-h.dtb", name: "Anbernic RG40XX H"),
            ]
        )

        card.eraseBoardSelection = .auto
        #expect(card.resolvedBoardSelection(for: rkCatalog) == .auto)
        #expect(card.resolvedBoardSelection(for: h700Catalog) == .dtb("sun50i-h700-anbernic-rg35xx-plus.dtb"))

        card.eraseBoardSelection = .dtb("sun50i-h700-anbernic-rg40xx-h.dtb")
        #expect(card.resolvedBoardSelection(for: h700Catalog) == .dtb("sun50i-h700-anbernic-rg40xx-h.dtb"))
        // Switching back to RK3326 resets the H700 DTB to RK3326's default (.auto).
        #expect(card.resolvedBoardSelection(for: rkCatalog) == .auto)
        #expect(card.resolvedBoardSelection(for: nil) == nil)
    }

    /// Regression test (board rename + failed download): if this Mac has a legacy
    /// `gameconsole/r36` image cached and the release now lists `rockchip/rk3326`
    /// whose download fails, status, Update System, and Erase & Write fall back
    /// to the compatible legacy RK3326 image instead of claiming no image exists.
    @Test func boardRenameDownloadFailureFallsBackToLegacyCachedImage() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .r36, signature: CardLayout.diskSignature, tag: "v0.7.3")
        try cacheBundle(in: root, tag: "v0.7.3")
        let (model, release) = try multiSoCModel(root, release: "v0.17.1")
        let origin = try #require(release).origin
        // Drop the RK3326 image asset so downloading the renamed board fails after the manifest succeeds.
        FakeSiteProtocol.drop(["\(origin)/assets/releases/v0.17.1/soc/rockchip/rk3326/gizlet-os-rk3326.img.gz"])

        let flash = model.flashModel!
        let rkBoot = root.url.appendingPathComponent("boot-rk3326", isDirectory: true)
        try FileManager.default.createDirectory(at: rkBoot, withIntermediateDirectories: true)
        let rkDisk = makeCard("disk8", bootVolume: rkBoot)
        flash.disksChanged([rkDisk])
        flash.selection = rkDisk.bsdName

        await flash.refreshCardImage(reason: "disk8 selected")
        #expect(flash.cardBoard == .rk3326)
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.17.1", cached: "v0.7.3"))
        await flash.download(.rk3326)
        guard case .failed(let tag, let cached, let reason) = flash.cardImageStatus else {
            Issue.record("expected failed with legacy fallback, got \(String(describing: flash.cardImageStatus))")
            return
        }
        #expect(tag == "v0.17.1")
        #expect(cached == "v0.7.3")
        #expect(!reason.isEmpty)
        #expect(model.cardModel.systemSource(for: rkDisk)?.tag == "v0.7.3")
        #expect(model.cardModel.systemSource(for: rkDisk)?.image == flash.installed[.r36])
        model.cardModel.requestSystemUpdate(rkDisk)
        #expect(model.cardModel.notice == nil)
        #expect(model.cardModel.confirming == .updateSystem(rkDisk))

        // Erase and Write pointing at the renamed board also falls back to the compatible legacy cache.
        flash.source = .cached(.rk3326)
        #expect(flash.sourceReady)
        #expect(flash.cachedImage == flash.installed[.r36])
    }

    /// Regression test: switching Erase and Write from a local file back to a downloaded
    /// Gizlet OS image changes `eraseRefreshTaskKey` even when `cardBoard` resolved to
    /// RK3326 while the local file was selected, so SwiftUI restarts the refresh task.
    @Test func switchingBackFromLocalFileChangesEraseRefreshTaskKey() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .a133, signature: CardLayout.a133DiskSignature, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        await flash.loadRelease()
        #expect(flash.releases[.rk3326]?.tag == "v0.17.1")

        model.cardModel.mode = .erase
        flash.source = .cached(.a133)
        let a133Key = flash.eraseRefreshTaskKey
        #expect(a133Key == "cached:allwinner/a133")

        // Choosing a local file makes cardBoard fall back to RK3326, but the task key reflects `.file`.
        let localURL = root.url.appendingPathComponent("custom.img")
        flash.source = .file(localURL)
        #expect(flash.cardBoard == .rk3326)
        let fileKey = flash.eraseRefreshTaskKey
        #expect(fileKey == "file")

        // Switching back to Downloaded selects RK3326; the key must differ from `fileKey` so refresh runs.
        flash.source = .cached(.rk3326)
        #expect(flash.cardBoard == .rk3326)
        #expect(flash.eraseRefreshTaskKey == "cached:rockchip/rk3326")
        #expect(flash.eraseRefreshTaskKey != fileKey)
    }

    /// Regression test: if RK3326 is actively downloading (user-started) and the user switches
    /// to A133 (with an older cached A133 image), A133 remains immediately usable and is not
    /// blocked or auto-downloaded behind RK3326.
    @Test func switchingSoCDoesNotBlockCachedImageWhileAnotherSoCDownloads() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .a133, signature: CardLayout.a133DiskSignature, tag: "v0.16.0")
        try cacheBundle(in: root, tag: "v0.16.0")
        let (model, release) = try multiSoCModel(root, release: "v0.17.1")
        let origin = try #require(release).origin
        let rkImageURL = "\(origin)/assets/releases/v0.17.1/soc/rockchip/rk3326/gizlet-os-rk3326.img.gz"
        FakeSiteProtocol.hold(rkImageURL)
        defer { FakeSiteProtocol.release(rkImageURL) }

        let flash = model.flashModel!
        await flash.loadRelease()
        let a133Boot = root.url.appendingPathComponent("boot-a133", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Boot, withIntermediateDirectories: true)
        let a133Disk = makeCard("disk11", bootVolume: a133Boot)
        flash.disksChanged([a133Disk])
        flash.selection = a133Disk.bsdName

        // Start downloading RK3326 explicitly.
        flash.source = .cached(.rk3326)
        let rkDownload = Task { await flash.download(.rk3326) }
        for _ in 0..<400 {
            if case .downloading("v0.17.1", false, _) = flash.cardImageStatus(for: .rk3326) { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard case .downloading("v0.17.1", false, _) = flash.cardImageStatus(for: .rk3326) else {
            Issue.record("expected RK3326 downloading, got \(String(describing: flash.cardImageStatus(for: .rk3326)))")
            return
        }

        // User switches the image picker to A133 while RK3326 is still downloading.
        flash.source = .cached(.a133)
        await flash.refreshCardImage(reason: "allwinner/a133 selected")
        #expect(flash.cardImageStatus(for: .a133) == .updateAvailable(tag: "v0.17.1", cached: "v0.16.0"))
        #expect(flash.cardImageWork(for: .a133) == nil)
        #expect(flash.sourceReady)

        // Update System can confirm the local v0.16.0 A133 image immediately.
        model.cardModel.requestSystemUpdate(a133Disk)
        #expect(model.cardModel.confirming == .updateSystem(a133Disk))
        #expect(model.cardModel.notice == nil)

        FakeSiteProtocol.release(rkImageURL)
        await rkDownload.value
        #expect(flash.installed[.rk3326]?.releaseTag == "v0.17.1")
        #expect(flash.installed[.a133]?.releaseTag == "v0.16.0")
        #expect(flash.cardImageWork(for: .a133) == nil)
    }

    /// Regression test (Codex P1): Update System defaults `updateBoardSelection` to `nil` so
    /// same-SoC updates preserve the card's existing `dtbs/selection.txt` (or migrate legacy
    /// `force-*` flags) unless the user explicitly selects a Start board override.
    @Test func updateBoardSelectionPreservesCardSettingUnlessExplicitlyOverridden() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        let card = model.cardModel!

        let rkCatalog = BoardCatalog(
            supportsAuto: true,
            defaultDTB: "r36s-v30.dtb",
            boards: [
                BoardOption(id: "r36s-v30", dtb: "r36s-v30.dtb", name: "R36S V30"),
                BoardOption(id: "r36s-v20", dtb: "r36s-v20.dtb", name: "R36S V20"),
                BoardOption(id: "g80c", dtb: "g80c.dtb", name: "G80C"),
            ]
        )
        let h700Catalog = BoardCatalog(
            supportsAuto: false,
            defaultDTB: "sun50i-h700-anbernic-rg35xx-plus.dtb",
            boards: [
                BoardOption(id: "rg35xx-plus", dtb: "sun50i-h700-anbernic-rg35xx-plus.dtb", name: "Anbernic RG35XX Plus"),
                BoardOption(id: "rg40xx-h", dtb: "sun50i-h700-anbernic-rg40xx-h.dtb", name: "Anbernic RG40XX H"),
            ]
        )

        // Default updateBoardSelection is nil regardless of eraseBoardSelection, so CardUpdate preserves existing card DTB.
        card.eraseBoardSelection = .auto
        #expect(card.updateBoardSelection == nil)
        #expect(card.resolvedUpdateBoardSelection(for: rkCatalog) == nil)
        #expect(card.resolvedUpdateBoardSelection(for: h700Catalog) == nil)
        #expect(card.resolvedBoardSelection(for: rkCatalog) == .auto)
        #expect(card.resolvedBoardSelection(for: h700Catalog) == .dtb("sun50i-h700-anbernic-rg35xx-plus.dtb"))

        // Explicit override applies only when valid for the chosen image's catalog.
        card.updateBoardSelection = .dtb("g80c.dtb")
        #expect(card.resolvedUpdateBoardSelection(for: rkCatalog) == .dtb("g80c.dtb"))
        #expect(card.resolvedUpdateBoardSelection(for: h700Catalog) == nil)

        card.updateBoardSelection = .auto
        #expect(card.resolvedUpdateBoardSelection(for: rkCatalog) == .auto)
        #expect(card.resolvedUpdateBoardSelection(for: h700Catalog) == nil)

        // Switching selected card resets any explicit updateBoardSelection override.
        let diskA = makeCard("disk12", bootVolume: root.url)
        let diskB = makeCard("disk13", bootVolume: root.url)
        card.updateBoardSelection = .dtb("g80c.dtb")
        card.resetUpdateBoardIfDiskChanged(diskA)
        #expect(card.updateBoardSelection == nil)
        card.updateBoardSelection = .dtb("r36s-v20.dtb")
        card.resetUpdateBoardIfDiskChanged(diskA)
        #expect(card.updateBoardSelection == .dtb("r36s-v20.dtb"))
        card.resetUpdateBoardIfDiskChanged(diskB)
        #expect(card.updateBoardSelection == nil)

        // Staging a system update via toggleSystem() captures nil when not overridden.
        flash.source = .cached(.rk3326)
        let stagedDefault = await card.toggleSystem()
        #expect(stagedDefault)
        #expect(card.systemBoardSelection == nil)
        _ = await card.toggleSystem() // undo
        #expect(card.change(for: CardChange.systemKey) == nil)
    }

    /// Regression test (Codex P2): with an initially empty cache, starting an explicit
    /// RK3326 download and switching the picker to A133 while it runs must NOT let RK3326's
    /// completion overwrite `flash.source` back to RK3326 or auto-download A133.
    @Test func emptyCacheDownloadPreservesBoardSelectedWhileDownloading() async throws {
        let root = try scratchRoot()
        let (model, release) = try multiSoCModel(root, release: "v0.17.1")
        let origin = try #require(release).origin
        let rkImageURL = "\(origin)/assets/releases/v0.17.1/soc/rockchip/rk3326/gizlet-os-rk3326.img.gz"
        FakeSiteProtocol.hold(rkImageURL)
        defer { FakeSiteProtocol.release(rkImageURL) }

        let flash = model.flashModel!
        await flash.loadRelease()
        #expect(flash.installed.isEmpty)
        flash.source = .cached(.rk3326)
        let rkDownload = Task { await flash.download(.rk3326) }
        for _ in 0..<400 {
            if case .downloading("v0.17.1", false, _) = flash.cardImageStatus(for: .rk3326) { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard case .downloading("v0.17.1", false, _) = flash.cardImageStatus(for: .rk3326) else {
            Issue.record("expected RK3326 downloading, got \(String(describing: flash.cardImageStatus(for: .rk3326)))")
            return
        }

        // User selects A133 while RK3326 is still downloading.
        flash.source = .cached(.a133)
        await flash.refreshCardImage(reason: "allwinner/a133 selected")
        #expect(flash.cardImageStatus(for: .a133) == .updateAvailable(tag: "v0.17.1", cached: nil))

        FakeSiteProtocol.release(rkImageURL)
        await rkDownload.value

        #expect(flash.source == .cached(.a133))
        #expect(flash.cardBoard == .a133)
        #expect(flash.installed[.rk3326]?.releaseTag == "v0.17.1")
        #expect(flash.installed[.a133] == nil)
    }

    /// Regression test (Codex P1): starting with only a cached legacy `gameconsole/r36` image,
    /// explicitly downloading its renamed `rockchip/rk3326` replacement switches `flash.source` to
    /// `.cached(.rk3326)` so Erase and Write writes the newly downloaded image rather than the
    /// stale legacy cache.
    @Test func legacyBoardRenameSwitchesSourceAfterDownload() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .r36, signature: CardLayout.diskSignature, tag: "v0.7.3")
        try cacheBundle(in: root, tag: "v0.7.3")

        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        #expect(flash.source == .cached(.r36))
        #expect(flash.cachedImage?.releaseTag == "v0.7.3")

        await flash.refreshCardImage(reason: "board rename")
        #expect(flash.installed[.rk3326] == nil)
        #expect(flash.cachedImage?.releaseTag == "v0.7.3")

        await flash.download(.rk3326)
        #expect(flash.installed[.rk3326]?.releaseTag == "v0.17.1")
        #expect(flash.source == .cached(.rk3326))
        #expect(flash.cardBoard == .rk3326)
        #expect(flash.cachedImage?.releaseTag == "v0.17.1")
    }

    /// Selecting a card defaults both the OS image (SoC) and Start board context to match the card's
    /// own configuration, switching between cards updates the default to each card, and explicit user
    /// overrides are never clobbered while staying on the same card.
    @Test func cardSelectionDefaultsImageAndStartBoardAndPreservesUserSwitches() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .h700, signature: CardLayout.h700DiskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .a133, signature: CardLayout.a133DiskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        let card = model.cardModel!
        let l = Localizer(language: .english)

        // Build an A133 card (TRIMUI Brick Pro) and an H700 card (Anbernic RG40XX H, non-default DTB).
        let a133Boot = root.url.appendingPathComponent("boot-a133-dtbs", isDirectory: true)
        let a133Dtbs = a133Boot.appendingPathComponent("dtbs", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Dtbs, withIntermediateDirectories: true)
        let a133Catalog = BoardCatalog(
            supportsAuto: false,
            defaultDTB: "sun50i-a133-trimui-brick-pro.dtb",
            boards: [
                BoardOption(id: "trimui-brick-pro", dtb: "sun50i-a133-trimui-brick-pro.dtb", name: "TRIMUI Brick Pro", root: "PARTUUID=41313333-02"),
            ]
        )
        try JSONEncoder().encode(a133Catalog).write(to: a133Dtbs.appendingPathComponent("boards.json"))
        try Data("sun50i-a133-trimui-brick-pro.dtb\n".utf8).write(to: a133Dtbs.appendingPathComponent("selection.txt"))
        try Data([0]).write(to: a133Dtbs.appendingPathComponent("sun50i-a133-trimui-brick-pro.dtb"))

        let h700Boot = root.url.appendingPathComponent("boot-h700-dtbs", isDirectory: true)
        let h700Dtbs = h700Boot.appendingPathComponent("dtbs", isDirectory: true)
        try FileManager.default.createDirectory(at: h700Dtbs, withIntermediateDirectories: true)
        let h700Catalog = BoardCatalog(
            supportsAuto: false,
            defaultDTB: "sun50i-h700-anbernic-rg35xx-plus.dtb",
            boards: [
                BoardOption(id: "rg35xx-plus", dtb: "sun50i-h700-anbernic-rg35xx-plus.dtb", name: "Anbernic RG35XX Plus", root: "PARTUUID=48373030-02"),
                BoardOption(id: "rg40xx-h", dtb: "sun50i-h700-anbernic-rg40xx-h.dtb", name: "Anbernic RG40XX H", root: "PARTUUID=48373030-02"),
            ]
        )
        try JSONEncoder().encode(h700Catalog).write(to: h700Dtbs.appendingPathComponent("boards.json"))
        try Data("sun50i-h700-anbernic-rg40xx-h.dtb\n".utf8).write(to: h700Dtbs.appendingPathComponent("selection.txt"))
        try Data([0]).write(to: h700Dtbs.appendingPathComponent("sun50i-h700-anbernic-rg35xx-plus.dtb"))
        try Data([0]).write(to: h700Dtbs.appendingPathComponent("sun50i-h700-anbernic-rg40xx-h.dtb"))

        let rkCatalog = BoardCatalog(
            supportsAuto: true,
            defaultDTB: "r36s-v30.dtb",
            boards: [
                BoardOption(id: "r36s-v30", dtb: "r36s-v30.dtb", name: "R36S V30", root: "PARTUUID=36335030-02"),
            ]
        )

        let a133Disk = makeCard("disk21", bootVolume: a133Boot)
        let h700Disk = makeCard("disk22", bootVolume: h700Boot)
        flash.disksChanged([a133Disk, h700Disk])

        // 1. Select the A133 card: defaults OS image to A133 and Update Start board label shows TRIMUI Brick Pro.
        flash.selection = a133Disk.bsdName
        card.resetUpdateBoardIfDiskChanged(a133Disk)
        await card.loadPreview(a133Disk)
        #expect(card.detectedCardBoard(for: a133Disk) == .a133)
        #expect(flash.source == .cached(.a133))
        #expect(card.cardBoardSelection(for: a133Disk, in: a133Catalog) == .dtb("sun50i-a133-trimui-brick-pro.dtb"))
        #expect(card.keepCardBoardLabel(for: a133Catalog, l) == "Keep card setting (TRIMUI Brick Pro)")

        // Switching image to RK3326 (cross-SoC) switches the label back to target image's default.
        flash.source = .cached(.rk3326)
        #expect(card.cardBoardSelection(for: a133Disk, in: rkCatalog) == nil)
        #expect(card.keepCardBoardLabel(for: rkCatalog, l) == "Keep card setting (default: Auto-detect)")

        // Staying on the same card preserves the user's RK3326 switch even if loadPreview runs again.
        await card.loadPreview(a133Disk)
        #expect(flash.source == .cached(.rk3326))

        // 2. Switch to the H700 card: defaults OS image to H700 and recognizes non-default RG40XX H board.
        flash.selection = h700Disk.bsdName
        card.resetUpdateBoardIfDiskChanged(h700Disk)
        await card.loadPreview(h700Disk)
        #expect(card.detectedCardBoard(for: h700Disk) == .h700)
        #expect(flash.source == .cached(.h700))
        #expect(card.cardBoardSelection(for: h700Disk, in: h700Catalog) == .dtb("sun50i-h700-anbernic-rg40xx-h.dtb"))
        #expect(card.keepCardBoardLabel(for: h700Catalog, l) == "Keep card setting (Anbernic RG40XX H)")
    }

    /// Inserting an H700 LPDDR3 (`0x48373033`) card preserves `.h700Lpddr3` instead of flipping
    /// to `.h700` (LPDDR4), keeps `.h700` and `.h700Lpddr3` isolated offline, preserves Start board
    /// labels across H700 variants, and reports a memory-variant mismatch on manual switches.
    @Test func h700Lpddr3CardPreservesMemoryVariantAndDetectsManualMismatch() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .h700, signature: CardLayout.h700DiskSignature, tag: "v0.35.1")
        try cacheSoCImage(in: root, board: .h700Lpddr3, signature: CardLayout.h700Lpddr3DiskSignature, tag: "v0.35.1")
        try cacheBundle(in: root, tag: "v0.35.1")
        let (model, _) = try multiSoCModel(root, release: "v0.35.1")
        let flash = model.flashModel!
        let card = model.cardModel!
        let l = Localizer(language: .english)

        // Offline before loadRelease(): both H700 LPDDR4 and H700 LPDDR3 remain distinct in eraseBoards.
        #expect(flash.eraseBoards == [.h700, .h700Lpddr3])

        func makeH700VariantCard(_ bsdName: String, rootPartUUID: String, selectedDtb: String) throws -> (DiskInfo, BoardCatalog) {
            let bootDir = root.url.appendingPathComponent("boot-\(bsdName)", isDirectory: true)
            let dtbsDir = bootDir.appendingPathComponent("dtbs", isDirectory: true)
            try FileManager.default.createDirectory(at: dtbsDir, withIntermediateDirectories: true)
            let catalog = BoardCatalog(
                supportsAuto: false,
                defaultDTB: "sun50i-h700-anbernic-rg35xx-plus.dtb",
                boards: [
                    BoardOption(id: "rg35xx-plus", dtb: "sun50i-h700-anbernic-rg35xx-plus.dtb", name: "Anbernic RG35XX Plus", root: rootPartUUID),
                    BoardOption(id: "rg35xx-pro", dtb: "sun50i-h700-anbernic-rg35xx-pro.dtb", name: "Anbernic RG35XX Pro", root: rootPartUUID),
                ]
            )
            try JSONEncoder().encode(catalog).write(to: dtbsDir.appendingPathComponent("boards.json"))
            try Data("\(selectedDtb)\n".utf8).write(to: dtbsDir.appendingPathComponent("selection.txt"))
            try Data([0]).write(to: dtbsDir.appendingPathComponent("sun50i-h700-anbernic-rg35xx-plus.dtb"))
            try Data([0]).write(to: dtbsDir.appendingPathComponent("sun50i-h700-anbernic-rg35xx-pro.dtb"))
            return (makeCard(bsdName, bootVolume: bootDir), catalog)
        }

        let (lpddr4Disk, lpddr4Catalog) = try makeH700VariantCard("disk41", rootPartUUID: "PARTUUID=48373030-02", selectedDtb: "sun50i-h700-anbernic-rg35xx-pro.dtb")
        let (lpddr3Disk, lpddr3Catalog) = try makeH700VariantCard("disk42", rootPartUUID: "PARTUUID=48373033-02", selectedDtb: "sun50i-h700-anbernic-rg35xx-pro.dtb")
        flash.disksChanged([lpddr4Disk, lpddr3Disk])

        // 1. Select LPDDR3 card: defaults to .h700Lpddr3, no mismatch.
        flash.selection = lpddr3Disk.bsdName
        card.resetUpdateBoardIfDiskChanged(lpddr3Disk)
        await card.loadPreview(lpddr3Disk)
        #expect(card.detectedCardBoard(for: lpddr3Disk) == .h700Lpddr3)
        #expect(flash.source == .cached(.h700Lpddr3))
        #expect(card.memoryVariantMismatch(for: lpddr3Disk) == nil)
        #expect(card.keepCardBoardLabel(for: lpddr3Catalog, l) == "Keep card setting (Anbernic RG35XX Pro)")

        // 2. Manual switch to LPDDR4 on the LPDDR3 card is allowed, preserves Start board label, and flags mismatch.
        flash.source = .cached(.h700)
        #expect(card.memoryVariantMismatch(for: lpddr3Disk)?.card == .h700Lpddr3)
        #expect(card.memoryVariantMismatch(for: lpddr3Disk)?.target == .h700)
        #expect(card.keepCardBoardLabel(for: lpddr4Catalog, l) == "Keep card setting (Anbernic RG35XX Pro)")

        // 3. Switch to LPDDR4 card: defaults to .h700, no mismatch.
        flash.selection = lpddr4Disk.bsdName
        card.resetUpdateBoardIfDiskChanged(lpddr4Disk)
        await card.loadPreview(lpddr4Disk)
        #expect(card.detectedCardBoard(for: lpddr4Disk) == .h700)
        #expect(flash.source == .cached(.h700))
        #expect(card.memoryVariantMismatch(for: lpddr4Disk) == nil)

        // 4. Deleting cached LPDDR3 never falls back to LPDDR4 via installedImage(for:).
        try flash.deleteImage(.h700Lpddr3)
        #expect(flash.installedImage(for: .h700Lpddr3) == nil)
        #expect(flash.installedImage(for: .h700)?.releaseTag == "v0.35.1")
    }

    /// When a card's SoC is not cached locally and `releases` has not loaded yet, `loadPreview`
    /// keeps the usable local source until `loadRelease()` populates the card's SoC — and skips
    /// applying the deferred default if the user already picked another image manually.
    @Test func deferredCardDefaultAppliesOnLoadReleaseUnlessUserSwitched() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .h700, signature: CardLayout.h700DiskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")

        let a133Boot = root.url.appendingPathComponent("boot-a133-defer", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Boot, withIntermediateDirectories: true)
        try Data("setenv gizlet_root PARTUUID=41313333-02\n".utf8).write(to: a133Boot.appendingPathComponent("boot.scr"))
        let a133Disk = makeCard("disk23", bootVolume: a133Boot)

        // Case 1: user doesn't touch the picker; loadRelease() promotes the deferred A133 default.
        let (model1, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash1 = model1.flashModel!
        flash1.disksChanged([a133Disk])
        flash1.selection = a133Disk.bsdName
        await model1.cardModel.loadPreview(a133Disk)
        #expect(flash1.source == .cached(.rk3326))
        await flash1.refreshCardImage(reason: "disk23 selected")
        #expect(flash1.source == .cached(.a133))
        #expect(flash1.cardBoard == .a133)
        #expect(flash1.cardImageStatus == .updateAvailable(tag: "v0.17.1", cached: nil))

        // Case 2: user manually switches to H700 before loadRelease(); loadRelease() respects H700.
        let (model2, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash2 = model2.flashModel!
        flash2.disksChanged([a133Disk])
        flash2.selection = a133Disk.bsdName
        await model2.cardModel.loadPreview(a133Disk)
        flash2.source = .cached(.h700)
        await flash2.loadRelease()
        #expect(flash2.source == .cached(.h700))
        #expect(flash2.cardBoard == .h700)
    }

    /// Regression test: if a Gizlet OS card first appears before macOS mounts `GIZLETBOOT` and
    /// mounts moments later, the card's SoC default still applies once the mount appears.
    @Test func delayedGizletBootMountStillDefaultsToCardSoC() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .a133, signature: CardLayout.a133DiskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        let card = model.cardModel!

        let a133Boot = root.url.appendingPathComponent("boot-a133-delayed", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Boot, withIntermediateDirectories: true)
        try Data("setenv gizlet_root PARTUUID=41313333-02\n".utf8).write(to: a133Boot.appendingPathComponent("boot.scr"))

        let unmounted = DiskInfo(
            bsdName: "disk24", mediaName: "SD Card", size: 32_000_000_000, blockSize: 512,
            isRemovable: true, isEjectable: true, isInternal: false, isWritable: true,
            isVirtual: false, isSynthesized: false, appearanceTime: 1,
            volumes: [VolumeInfo(bsdName: "disk24s1", name: "GIZLETBOOT", kind: "msdos", mountPoint: nil)]
        )
        flash.disksChanged([unmounted])
        flash.selection = unmounted.bsdName
        card.resetUpdateBoardIfDiskChanged(unmounted)
        await card.loadPreview(unmounted)
        #expect(flash.source == .cached(.rk3326))

        let mounted = makeCard("disk24", bootVolume: a133Boot)
        flash.disksChanged([mounted])
        card.resetUpdateBoardIfDiskChanged(mounted)
        await card.loadPreview(mounted)
        #expect(flash.source == .cached(.a133))
        #expect(flash.cardBoard == .a133)
    }

    /// Regression test (Codex P2): an explicit image switch made before `loadPreview` finishes
    /// (or before a delayed `GIZLETBOOT` mount completes) must not be overwritten when preview
    /// loading finishes, whereas internal `FlashModel` source remaps do not suppress card defaults.
    @Test func manualImageChoiceBeforePreviewCompletesIsPreserved() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .h700, signature: CardLayout.h700DiskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .a133, signature: CardLayout.a133DiskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        let card = model.cardModel!

        let a133Boot = root.url.appendingPathComponent("boot-a133-early-switch", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Boot, withIntermediateDirectories: true)
        try Data("setenv gizlet_root PARTUUID=41313333-02\n".utf8).write(to: a133Boot.appendingPathComponent("boot.scr"))
        let a133Disk = makeCard("disk25", bootVolume: a133Boot)

        flash.disksChanged([a133Disk])
        flash.selection = a133Disk.bsdName
        card.resetUpdateBoardIfDiskChanged(a133Disk)

        // User explicitly selects H700 before loadPreview finishes for the A133 card.
        flash.source = .cached(.h700)
        await card.loadPreview(a133Disk)
        await flash.loadRelease()
        #expect(flash.source == .cached(.h700))
        #expect(flash.cardBoard == .h700)

        // Switching to a different A133 card clears the per-disk override and defaults to A133 again.
        let otherA133Disk = makeCard("disk26", bootVolume: a133Boot)
        flash.disksChanged([a133Disk, otherA133Disk])
        flash.selection = otherA133Disk.bsdName
        card.resetUpdateBoardIfDiskChanged(otherA133Disk)
        await card.loadPreview(otherA133Disk)
        #expect(flash.source == .cached(.a133))
        #expect(flash.cardBoard == .a133)
    }

    private func cacheSoCImageWithCatalog(in root: DataRoot, board: OSBoard, signature: UInt32,
                                          tag: String, selection: String, catalog: BoardCatalog) throws {
        let sector = 512
        let bootStart = 1 * sector
        let bootSectors = 16
        let dataStart = (1 + bootSectors + 2) * sector
        var raw = Data(count: dataStart + 4 * sector)

        func setInt(_ value: Int, at offset: Int, bytes: Int) {
            for i in 0..<bytes { raw[offset + i] = UInt8((value >> (8 * i)) & 0xFF) }
        }
        for i in 0..<4 { raw[440 + i] = UInt8((signature >> (8 * UInt32(i))) & 0xFF) }
        raw[446 + 4] = 0x0E; setInt(1, at: 446 + 8, bytes: 4); setInt(bootSectors, at: 446 + 12, bytes: 4)
        raw[462 + 4] = 0x83; setInt(1 + bootSectors, at: 462 + 8, bytes: 4); setInt(2, at: 462 + 12, bytes: 4)
        raw[478 + 4] = 0x83; setInt(1 + bootSectors + 2, at: 478 + 8, bytes: 4); setInt(4, at: 478 + 12, bytes: 4)
        raw[510] = 0x55; raw[511] = 0xAA

        // Minimal FAT16 boot partition: 1 reserved, 2 FATs of 1 sector, 16 root entries (1 sector), 1 sector/cluster.
        setInt(sector, at: bootStart + 11, bytes: 2)
        raw[bootStart + 13] = 1
        setInt(1, at: bootStart + 14, bytes: 2)
        raw[bootStart + 16] = 2
        setInt(16, at: bootStart + 17, bytes: 2)
        setInt(bootSectors, at: bootStart + 19, bytes: 2)
        setInt(1, at: bootStart + 22, bytes: 2)
        raw[bootStart + 510] = 0x55; raw[bootStart + 511] = 0xAA

        let fat1 = bootStart + sector
        let rootDir = bootStart + 3 * sector
        let fatData = bootStart + 4 * sector
        setInt(0xFFF8, at: fat1, bytes: 2)
        setInt(0xFFFF, at: fat1 + 2, bytes: 2)

        // Root entry "DTBS" at cluster 2.
        raw.replaceSubrange(rootDir..<(rootDir + 11), with: Array("DTBS       ".utf8))
        raw[rootDir + 11] = 0x10
        setInt(2, at: rootDir + 26, bytes: 2)
        setInt(0xFFFF, at: fat1 + 2 * 2, bytes: 2)

        func writeLFN(name: String, short83: [UInt8], cluster: Int, size: Int, at pos: inout Int) {
            let utf16 = Array(name.utf16)
            let chunks = (utf16.count + 12) / 13
            var sum: UInt8 = 0
            for b in short83 { sum = ((sum & 1) << 7) &+ (sum >> 1) &+ b }
            let nameOffsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
            for seq in stride(from: chunks, through: 1, by: -1) {
                let base = pos
                raw[base] = UInt8(seq) | (seq == chunks ? 0x40 : 0)
                raw[base + 11] = 0x0F
                raw[base + 13] = sum
                let startChar = (seq - 1) * 13
                for idx in 0..<13 {
                    let i = startChar + idx
                    let code: UInt16 = i < utf16.count ? utf16[i] : (i == utf16.count ? 0x0000 : 0xFFFF)
                    setInt(Int(code), at: base + nameOffsets[idx], bytes: 2)
                }
                pos += 32
            }
            raw.replaceSubrange(pos..<(pos + 11), with: short83)
            raw[pos + 11] = 0x20
            setInt(cluster, at: pos + 26, bytes: 2)
            setInt(size, at: pos + 28, bytes: 4)
            pos += 32
        }

        var dtbsPos = fatData
        var nextCluster = 3
        func writeFile(_ name: String, short83: [UInt8], bytes: [UInt8]) {
            let firstCluster = nextCluster
            writeLFN(name: name, short83: short83, cluster: firstCluster, size: bytes.count, at: &dtbsPos)
            let count = max(1, (bytes.count + sector - 1) / sector)
            for c in 0..<count {
                let cluster = firstCluster + c
                let nextVal = (c + 1 < count) ? (cluster + 1) : 0xFFFF
                setInt(nextVal, at: fat1 + cluster * 2, bytes: 2)
                let start = c * sector
                let end = min(bytes.count, start + sector)
                if start < end {
                    let off = fatData + (cluster - 2) * sector
                    raw.replaceSubrange(off..<(off + (end - start)), with: bytes[start..<end])
                }
            }
            nextCluster += count
        }

        writeFile("selection.txt", short83: Array("SELECT~1TXT".utf8), bytes: Array(selection.utf8))
        let jsonBytes = Array(try JSONEncoder().encode(catalog))
        writeFile("boards.json", short83: Array("BOARDS~1JSO".utf8), bytes: jsonBytes)

        let folder = root.launcher.appendingPathComponent("os-images/\(board.id)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = UUID()
        try raw.write(to: folder.appendingPathComponent("\(file.uuidString).img"))
        let receipt = #"{"file": "\#(file.uuidString)", "tag": "\#(tag)", "size": \#(raw.count), "sha256": "\#(GizletCore.sha256(of: raw))", "isGizletR36S": true}"#
        try Data(receipt.utf8).write(to: folder.appendingPathComponent("current.json"))
    }

    /// Regression test (Codex P2): switching target disks inside Erase and Write refreshes
    /// `eraseBoardSelection` to the newly selected card's Start board (or the image default for a
    /// blank card), never leaking the previous card's DTB onto another card, while preserving an
    /// explicit `selectEraseBoard` override while staying on the same card.
    @Test func switchingEraseTargetCardRefreshesStartBoardAndNeverLeaksPreviousCardDTB() async throws {
        let root = try scratchRoot()
        let h700Catalog = BoardCatalog(
            supportsAuto: false,
            defaultDTB: "sun50i-h700-anbernic-rg35xx-plus.dtb",
            boards: [
                BoardOption(id: "rg35xx-plus", dtb: "sun50i-h700-anbernic-rg35xx-plus.dtb", name: "Anbernic RG35XX Plus", root: "PARTUUID=48373030-02"),
                BoardOption(id: "rg40xx-h", dtb: "sun50i-h700-anbernic-rg40xx-h.dtb", name: "Anbernic RG40XX H", root: "PARTUUID=48373030-02"),
                BoardOption(id: "rg35xx-sp", dtb: "sun50i-h700-anbernic-rg35xx-sp.dtb", name: "Anbernic RG35XX SP", root: "PARTUUID=48373030-02"),
            ]
        )
        try cacheSoCImageWithCatalog(in: root, board: .h700, signature: CardLayout.h700DiskSignature,
                                     tag: "v0.17.1", selection: "sun50i-h700-anbernic-rg35xx-plus.dtb\n", catalog: h700Catalog)
        try cacheBundle(in: root, tag: "v0.17.1")
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        let card = model.cardModel!

        func makeH700Card(_ bsdName: String, dtb: String) throws -> DiskInfo {
            let boot = root.url.appendingPathComponent("boot-\(bsdName)", isDirectory: true)
            let dtbs = boot.appendingPathComponent("dtbs", isDirectory: true)
            try FileManager.default.createDirectory(at: dtbs, withIntermediateDirectories: true)
            try JSONEncoder().encode(h700Catalog).write(to: dtbs.appendingPathComponent("boards.json"))
            try Data("\(dtb)\n".utf8).write(to: dtbs.appendingPathComponent("selection.txt"))
            try Data([0]).write(to: dtbs.appendingPathComponent(dtb))
            return makeCard(bsdName, bootVolume: boot)
        }

        let cardA = try makeH700Card("disk31", dtb: "sun50i-h700-anbernic-rg40xx-h.dtb")
        let cardB = try makeH700Card("disk32", dtb: "sun50i-h700-anbernic-rg35xx-sp.dtb")
        let blankCard = DiskInfo(
            bsdName: "disk33", mediaName: "Blank SD", size: 32_000_000_000, blockSize: 512,
            isRemovable: true, isEjectable: true, isInternal: false, isWritable: true,
            isVirtual: false, isSynthesized: false, appearanceTime: 1, volumes: []
        )
        flash.disksChanged([cardA, cardB, blankCard])

        // Select Card A (RG40XX H) and enter Erase and Write.
        card.mode = .erase
        flash.selection = cardA.bsdName
        card.resetUpdateBoardIfDiskChanged(cardA)
        await card.loadPreview(cardA)
        await card.loadEraseImageFeatures()
        #expect(card.eraseBoardCatalog?.boards.count == 3)
        #expect(card.eraseBoardSelection == .dtb("sun50i-h700-anbernic-rg40xx-h.dtb"))

        // Switch target disk inside Erase and Write to Card B (RG35XX SP): updates immediately to Card B's DTB.
        flash.selection = cardB.bsdName
        card.resetUpdateBoardIfDiskChanged(cardB)
        await card.loadPreview(cardB)
        #expect(card.eraseBoardSelection == .dtb("sun50i-h700-anbernic-rg35xx-sp.dtb"))

        // Switch target disk to a blank card: resets to the H700 image default rather than leaking Card B's DTB.
        flash.selection = blankCard.bsdName
        card.resetUpdateBoardIfDiskChanged(blankCard)
        #expect(card.eraseBoardSelection == .dtb("sun50i-h700-anbernic-rg35xx-plus.dtb"))

        // Switch back to Card A, then to an unmounted Gizlet card, then back to Card A:
        // returning from an unmounted card must still restore Card A's non-default Start board.
        flash.selection = cardA.bsdName
        card.resetUpdateBoardIfDiskChanged(cardA)
        await card.loadPreview(cardA)
        #expect(card.eraseBoardSelection == .dtb("sun50i-h700-anbernic-rg40xx-h.dtb"))

        let unmountedCard = DiskInfo(
            bsdName: "disk35", mediaName: "SD Card", size: 32_000_000_000, blockSize: 512,
            isRemovable: true, isEjectable: true, isInternal: false, isWritable: true,
            isVirtual: false, isSynthesized: false, appearanceTime: 1,
            volumes: [VolumeInfo(bsdName: "disk35s1", name: "GIZLETBOOT", kind: "msdos", mountPoint: nil)]
        )
        flash.disksChanged([cardA, cardB, blankCard, unmountedCard])
        flash.selection = unmountedCard.bsdName
        card.resetUpdateBoardIfDiskChanged(unmountedCard)
        await card.loadPreview(unmountedCard)
        #expect(card.eraseBoardSelection == .dtb("sun50i-h700-anbernic-rg35xx-plus.dtb"))

        flash.selection = cardA.bsdName
        card.resetUpdateBoardIfDiskChanged(cardA)
        await card.loadPreview(cardA)
        #expect(card.eraseBoardSelection == .dtb("sun50i-h700-anbernic-rg40xx-h.dtb"))

        // Override explicitly with selectEraseBoard: reload keeps user choice.
        card.selectEraseBoard(.dtb("sun50i-h700-anbernic-rg35xx-plus.dtb"))
        await card.loadEraseImageFeatures()
        #expect(card.eraseBoardSelection == .dtb("sun50i-h700-anbernic-rg35xx-plus.dtb"))
    }

    /// Regression test (Codex P2): if mounted boot files are inconclusive (`detected == nil`),
    /// later MBR detection on open still supplies the default unless the user already chose an image.
    @Test func inconclusivePreviewAllowsMBRDetectionToSupplyDefault() async throws {
        let root = try scratchRoot()
        try cacheSoCImage(in: root, board: .rk3326, signature: CardLayout.diskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .h700, signature: CardLayout.h700DiskSignature, tag: "v0.17.1")
        try cacheSoCImage(in: root, board: .a133, signature: CardLayout.a133DiskSignature, tag: "v0.17.1")
        try cacheBundle(in: root, tag: "v0.17.1")

        let emptyBoot = root.url.appendingPathComponent("boot-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyBoot, withIntermediateDirectories: true)
        let disk = makeCard("disk34", bootVolume: emptyBoot)

        // Case 1: inconclusive preview followed by MBR detection defaults to A133.
        let (model1, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash1 = model1.flashModel!
        let card1 = model1.cardModel!
        flash1.disksChanged([disk])
        flash1.selection = disk.bsdName
        card1.resetUpdateBoardIfDiskChanged(disk)
        await card1.loadPreview(disk)
        #expect(card1.detectedCardBoard(for: disk) == nil)
        #expect(flash1.source == .cached(.rk3326))
        card1.applyCardDefaultsIfNeeded(for: disk, detectedBoard: .a133)
        #expect(flash1.source == .cached(.a133))
        #expect(flash1.cardBoard == .a133)

        // Case 2: inconclusive preview + manual user switch to H700 -> later MBR detection preserves H700.
        let (model2, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash2 = model2.flashModel!
        let card2 = model2.cardModel!
        flash2.disksChanged([disk])
        flash2.selection = disk.bsdName
        card2.resetUpdateBoardIfDiskChanged(disk)
        await card2.loadPreview(disk)
        flash2.source = .cached(.h700)
        card2.applyCardDefaultsIfNeeded(for: disk, detectedBoard: .a133)
        #expect(flash2.source == .cached(.h700))
        #expect(flash2.cardBoard == .h700)
    }

    /// Regression test (Topic #131): blank and non-Gizlet cards never show the Pick-level
    /// "Gizlet OS" image status bar or trigger Pick-level RK3326 refreshes; entering Write
    /// Gizlet OS… (`mode = .erase`) exposes every release SoC so non-RK3326 users can pick
    /// and download H700 / H700 LPDDR3 / A133 directly.
    @Test func nonGizletCardPickHidesImageSectionAndRoutesToFullMultiSoCEraseView() async throws {
        let root = try scratchRoot()
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        let card = model.cardModel!
        await flash.loadRelease()
        #expect(flash.eraseBoards == [.rk3326, .a133, .h700, .h700Lpddr3])
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.17.1", cached: nil))

        let blankCard = DiskInfo(
            bsdName: "disk40", mediaName: "SD Card", size: 64_000_000_000, blockSize: 512,
            isRemovable: true, isEjectable: true, isInternal: false, isWritable: true,
            protocolName: "Secure Digital", isVirtual: false, isSynthesized: false, appearanceTime: 1,
            volumes: [VolumeInfo(bsdName: "disk40s1", name: "NO NAME", kind: "exfat", mountPoint: nil)]
        )
        let stockCard = DiskInfo(
            bsdName: "disk41", mediaName: "SD Card", size: 64_000_000_000, blockSize: 512,
            isRemovable: true, isEjectable: true, isInternal: false, isWritable: true,
            protocolName: "Secure Digital", isVirtual: false, isSynthesized: false, appearanceTime: 2,
            volumes: [VolumeInfo(bsdName: "disk41s1", name: "ROMS", kind: "exfat", mountPoint: nil)]
        )
        let unformattedCard = DiskInfo(
            bsdName: "disk42", mediaName: "SD Card", size: 64_000_000_000, blockSize: 512,
            isRemovable: true, isEjectable: true, isInternal: false, isWritable: true,
            protocolName: "Secure Digital", isVirtual: false, isSynthesized: false, appearanceTime: 3,
            volumes: []
        )
        let gizletBoot = root.url.appendingPathComponent("boot-gizlet-pick", isDirectory: true)
        try FileManager.default.createDirectory(at: gizletBoot, withIntermediateDirectories: true)
        let gizletCard = makeCard("disk43", bootVolume: gizletBoot)

        // None and every non-Gizlet card hide the Pick-level Gizlet OS section and skip Pick image refresh,
        // even when the multi-SoC release is loaded and `cardImageStatus != nil`.
        #expect(!card.showsPickSystemSection(for: nil))
        #expect(!card.shouldRefreshPickImage(for: nil))
        for nonGizlet in [blankCard, stockCard, unformattedCard] {
            #expect(!card.isGizletCard(nonGizlet))
            #expect(!card.showsPickSystemSection(for: nonGizlet))
            #expect(!card.shouldRefreshPickImage(for: nonGizlet))
        }

        // An existing Gizlet OS card keeps the Pick-level Gizlet OS section (for in-place Update System…).
        #expect(card.isGizletCard(gizletCard))
        #expect(card.showsPickSystemSection(for: gizletCard))
        #expect(card.shouldRefreshPickImage(for: gizletCard))

        // Entering Write Gizlet OS… (`mode = .erase`) for a blank card lets an H700 user pick
        // H700 LPDDR4 and download it directly without ever seeing a hardcoded RK3326-only screen.
        flash.disksChanged([blankCard])
        flash.selection = blankCard.bsdName
        card.mode = .erase
        await flash.refreshCardImage(reason: "Erase and Write")
        #expect(flash.eraseBoards == [.rk3326, .a133, .h700, .h700Lpddr3])

        flash.source = .cached(.h700)
        #expect(flash.cardBoard == .h700)
        #expect(flash.cardImageStatus == .updateAvailable(tag: "v0.17.1", cached: nil))
        await flash.download(.h700)
        #expect(flash.installed[.h700]?.releaseTag == "v0.17.1")
        #expect(flash.sourceReady)
        #expect(flash.cardImageStatus == .current("v0.17.1"))
    }

    /// Four-language copy alignment for non-Gizlet Pick entry button, reassurance hint,
    /// and `.notGizletCard` refusal text.
    @Test func pickWriteCopyAndNotGizletRefusalStayAlignedAcrossLocales() throws {
        let root = try scratchRoot()
        let model = englishModel(root)
        let card = model.cardModel!

        for language in [ProfileSettings.Language.english, .chinese, .japanese, .traditionalChinese] {
            let l = Localizer(language: language)
            let gizletTitle = pickWriteActionTitle(isGizletCard: true, l)
            let otherTitle = pickWriteActionTitle(isGizletCard: false, l)
            let hint = pickNonGizletHint(l)
            let refusal = card.systemUpdateRefusalText(.notGizletCard, l)

            #expect(!gizletTitle.isEmpty)
            #expect(!otherTitle.isEmpty)
            #expect(gizletTitle != otherTitle)
            #expect(hint.contains(otherTitle))
            #expect(refusal.contains(otherTitle))
        }
    }

    /// View smoke test: `CardPickView` renders cleanly across no-card, non-Gizlet card,
    /// and Gizlet OS card states, and `CardEraseView` renders cleanly for a non-Gizlet card.
    @Test func cardPickAndEraseViewsRenderCleanlyAcrossCardStates() async throws {
        let root = try scratchRoot()
        let (model, _) = try multiSoCModel(root, release: "v0.17.1")
        let flash = model.flashModel!
        await flash.loadRelease()

        let blankCard = DiskInfo(
            bsdName: "disk44", mediaName: "SD Card", size: 64_000_000_000, blockSize: 512,
            isRemovable: true, isEjectable: true, isInternal: false, isWritable: true,
            protocolName: "Secure Digital", isVirtual: false, isSynthesized: false, appearanceTime: 1,
            volumes: [VolumeInfo(bsdName: "disk44s1", name: "NO NAME", kind: "exfat", mountPoint: nil)]
        )
        let gizletBoot = root.url.appendingPathComponent("boot-gizlet-render", isDirectory: true)
        try FileManager.default.createDirectory(at: gizletBoot, withIntermediateDirectories: true)
        let gizletCard = makeCard("disk45", bootVolume: gizletBoot)

        let bounds = CGSize(width: 680, height: 560)
        for stateDisks: [DiskInfo] in [[], [blankCard], [gizletCard]] {
            flash.disksChanged(stateDisks)
            flash.selection = stateDisks.first?.bsdName
            let host = NSHostingController(rootView: CardPickView().environment(model))
            let fitted = host.sizeThatFits(in: bounds)
            #expect(fitted.width > 0 && fitted.height > 0)
        }

        flash.disksChanged([blankCard])
        flash.selection = blankCard.bsdName
        model.cardModel.mode = .erase
        let eraseHost = NSHostingController(rootView: CardEraseView().environment(model))
        let eraseFitted = eraseHost.sizeThatFits(in: bounds)
        #expect(eraseFitted.width > 0 && eraseFitted.height > 0)
    }

    /// Dual-track Stable + Dev end-to-end model & view test:
    /// - Parallel `loadRelease()` populates both tracks with isolated errors.
    /// - Downloading Stable and Dev stores them in separate caches (`os-images/` vs `os-images-dev/`)
    ///   without overwriting each other, and deleting one keeps the other's bundle in `os-bundles/`.
    /// - `updatesBoards` sorts cached chips (either track) first while preserving RK3326-first order.
    /// - `CardModel.applyCardChannelDefaultIfNeeded` defaults once from `system_channel` without locking
    ///   manual switches, and `UpdatesView` renders cleanly with dual-track chip cards.
    @Test func dualTrackStableAndDevCachesAreIndependentAndUpdatesViewRenders() async throws {
        let root = try scratchRoot()
        let origin = "https://dual\(UUID().uuidString.lowercased().filter(\.isHexDigit)).test"
        setenv("GIZLET_MIRROR", origin, 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = englishModel(root)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-dual-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyFile = dir.appendingPathComponent("key")
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", keyFile.path])
        let pubKey = try String(contentsOf: keyFile.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)

        func makeMultiRelease(tag: String, channel: OSReleaseChannel) throws -> [String: Data] {
            var responses: [String: Data] = [:]
            let base = "\(origin)/assets/releases/\(tag)"
            let specs: [(OSBoard, UInt32)] = [
                (.rk3326, CardLayout.diskSignature),
                (.h700, CardLayout.h700DiskSignature),
                (.a133, CardLayout.a133DiskSignature),
            ]
            var boardEntries: [String: [String: [String: Any]]] = [:]
            for (board, sig) in specs {
                var raw = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
                for i in 0..<4 { raw[440 + i] = UInt8((sig >> (8 * UInt32(i))) & 0xFF) }
                raw[510] = 0x55
                raw[511] = 0xAA
                raw.replaceSubrange(1024..<1024 + tag.utf8.count, with: Data(tag.utf8))
                let gz = try run("/usr/bin/gzip", ["-c"], input: raw)
                let relPath = "soc/\(board.vendor)/\(board.model)/gizlet-os-\(board.model).img.gz"
                responses["\(base)/\(relPath)"] = gz
                boardEntries[board.vendor, default: [:]][board.model] = [
                    "image": ["path": relPath, "sha256": sha256(of: gz), "bytes": gz.count],
                ]
            }
            let rt = Data(repeating: channel == .dev ? 7 : 3, count: 2048)
            let launcher = Data(repeating: channel == .dev ? 8 : 4, count: 1024)
            responses["\(base)/runtime/gizlet-runtime-1.sqfs"] = rt
            responses["\(base)/launcher/gizlet-launcher.gizlet"] = launcher
            var manifestObj: [String: Any] = [
                "schema_version": 1,
                "tag": tag,
                "boards": boardEntries,
                "ota": [
                    "protocol": 3,
                    "arch": "aarch64",
                    "runtime_abi": 1,
                    "runtime": ["path": "runtime/gizlet-runtime-1.sqfs", "sha256": sha256(of: rt), "bytes": rt.count],
                    "launcher": ["path": "launcher/gizlet-launcher.gizlet", "sha256": sha256(of: launcher), "bytes": launcher.count],
                ],
            ]
            if channel == .dev { manifestObj["channel"] = "dev" }
            let manifest = try JSONSerialization.data(withJSONObject: manifestObj)
            let msgFile = dir.appendingPathComponent("manifest-\(tag).json")
            try manifest.write(to: msgFile)
            try run("/usr/bin/ssh-keygen", ["-q", "-Y", "sign", "-f", keyFile.path, "-n", TrustedKeys.osReleaseNamespace, msgFile.path])
            let sigData = try Data(contentsOf: msgFile.appendingPathExtension("sig"))
            let apiURL = channel == .dev ? "\(origin)/api/v1/os/releases/latest?channel=dev" : "\(origin)/api/v1/os/releases/latest"
            responses[apiURL] = Data(#"{"tag":"\#(tag)","manifest_url":"\#(base)/manifest.json","signature_url":"\#(base)/manifest.json.sig"}"#.utf8)
            responses["\(base)/manifest.json"] = manifest
            responses["\(base)/manifest.json.sig"] = sigData
            return responses
        }

        FakeSiteProtocol.serve(try makeMultiRelease(tag: "v0.43.5", channel: .stable))
        FakeSiteProtocol.serve(try makeMultiRelease(tag: "v0.43.6-dev.12", channel: .dev))
        let session = FakeSiteProtocol.session()
        let flash = model.flashModel!
        flash.session = session
        flash.makeFeed = { site in try OSReleaseFeed(site: site, key: pubKey, session: session) }

        await flash.loadRelease()
        #expect(flash.releaseError(for: .stable) == nil)
        #expect(flash.releaseError(for: .dev) == nil)
        #expect(flash.releases(for: .stable)[.rk3326]?.tag == "v0.43.5")
        #expect(flash.releases(for: .dev)[.rk3326]?.tag == "v0.43.6-dev.12")
        #expect(!flash.devMatchesStable(for: .rk3326))

        // Download Stable for RK3326 and Dev for H700: caches stay strictly isolated.
        await flash.download(.rk3326, channel: .stable)
        await flash.download(.h700, channel: .dev)
        #expect(flash.installed(for: .stable)[.rk3326]?.releaseTag == "v0.43.5")
        #expect(flash.installed(for: .dev)[.rk3326] == nil)
        #expect(flash.installed(for: .dev)[.h700]?.releaseTag == "v0.43.6-dev.12")
        #expect(flash.installed(for: .stable)[.h700] == nil)
        #expect(flash.bundles.installed("v0.43.5") != nil)
        #expect(flash.bundles.installed("v0.43.6-dev.12") != nil)

        // Updates page orders cached chips first (RK3326, H700) before uncached A133.
        #expect(flash.updatesBoards == [.rk3326, .h700, .a133])

        // Deleting Stable RK3326 removes its bundle v0.43.5 while keeping Dev H700's bundle v0.43.6-dev.12!
        try flash.deleteImage(.rk3326, channel: .stable)
        #expect(flash.installed(for: .stable)[.rk3326] == nil)
        #expect(flash.bundles.installed("v0.43.5") == nil)
        #expect(flash.bundles.installed("v0.43.6-dev.12") != nil)
        #expect(flash.updatesBoards == [.h700, .rk3326, .a133])

        // Switching selectedChannel changes eraseImageTaskKey so Start board reloads.
        flash.source = .cached(.h700)
        flash.selectedChannel = .stable
        let stableKey = model.cardModel.eraseImageTaskKey
        flash.selectedChannel = .dev
        let devKey = model.cardModel.eraseImageTaskKey
        #expect(stableKey != devKey)

        // Card channel default follows `device/info.json` `system_channel` once per card without locking user overrides.
        let testDisk = makeCard("disk90", bootVolume: dir)
        flash.disksChanged([testDisk])
        flash.selection = testDisk.bsdName
        model.cardModel.resetUpdateBoardIfDiskChanged(testDisk)
        flash.setChannelInternally(.stable)
        var devContents = CardContents(freeBytes: 1 << 30)
        var devInfo = CardDeviceInfo(base: "v0.43.6-dev.12")
        devInfo.systemChannel = "dev"
        devContents.info = devInfo
        model.cardModel.applyCardChannelDefaultIfNeeded(for: testDisk, contents: devContents)
        #expect(flash.selectedChannel == .dev)
        flash.selectedChannel = .stable
        model.cardModel.applyCardChannelDefaultIfNeeded(for: testDisk, contents: devContents)
        #expect(flash.selectedChannel == .stable)

        // Chip-first UpdatesView renders cleanly.
        let host = NSHostingController(rootView: UpdatesView().environment(model))
        let fitted = host.sizeThatFits(in: CGSize(width: 720, height: 640))
        #expect(fitted.width > 0 && fitted.height > 0)
    }

    /// List-to-update regression test (P1): confirming **Update System…** on an unopened Dev card
    /// while Stable is selected must keep Stable across opening and write the Stable image + plan,
    /// whereas **Open This Card…** still defaults the channel to Dev once per card.
    @Test func listToUpdateSystemPreservesConfirmedChannelOnUnopenedDevCard() async throws {
        let root = try scratchRoot()
        let origin = "https://listupd\(UUID().uuidString.lowercased().filter(\.isHexDigit)).test"
        setenv("GIZLET_MIRROR", origin, 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = englishModel(root)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-listupd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyFile = dir.appendingPathComponent("key")
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", keyFile.path])
        let pubKey = try String(contentsOf: keyFile.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)

        func makeRelease(tag: String, channel: OSReleaseChannel, fillByte: UInt8) throws -> [String: Data] {
            var responses: [String: Data] = [:]
            let base = "\(origin)/assets/releases/\(tag)"
            var raw = Data((0..<65_536).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761 >> 13) ^ Int(fillByte)) })
            for i in 0..<4 { raw[440 + i] = UInt8((CardLayout.diskSignature >> (8 * UInt32(i))) & 0xFF) }
            raw[510] = 0x55
            raw[511] = 0xAA
            raw.replaceSubrange(1024..<1024 + tag.utf8.count, with: Data(tag.utf8))
            let gz = try run("/usr/bin/gzip", ["-c"], input: raw)
            let relPath = "soc/rockchip/rk3326/gizlet-os-rk3326.img.gz"
            responses["\(base)/\(relPath)"] = gz
            let rt = Data(repeating: fillByte, count: 2048)
            let launcher = Data(repeating: fillByte &+ 1, count: 1024)
            responses["\(base)/runtime/gizlet-runtime-1.sqfs"] = rt
            responses["\(base)/launcher/gizlet-launcher.gizlet"] = launcher
            var manifestObj: [String: Any] = [
                "schema_version": 1,
                "tag": tag,
                "boards": ["rockchip": ["rk3326": ["image": ["path": relPath, "sha256": sha256(of: gz), "bytes": gz.count]]]],
                "ota": [
                    "protocol": 3,
                    "arch": "aarch64",
                    "runtime_abi": 1,
                    "runtime": ["path": "runtime/gizlet-runtime-1.sqfs", "sha256": sha256(of: rt), "bytes": rt.count],
                    "launcher": ["path": "launcher/gizlet-launcher.gizlet", "sha256": sha256(of: launcher), "bytes": launcher.count],
                ],
            ]
            if channel == .dev { manifestObj["channel"] = "dev" }
            let manifest = try JSONSerialization.data(withJSONObject: manifestObj)
            let msgFile = dir.appendingPathComponent("manifest-\(tag).json")
            try manifest.write(to: msgFile)
            try run("/usr/bin/ssh-keygen", ["-q", "-Y", "sign", "-f", keyFile.path, "-n", TrustedKeys.osReleaseNamespace, msgFile.path])
            let sigData = try Data(contentsOf: msgFile.appendingPathExtension("sig"))
            let apiURL = channel == .dev ? "\(origin)/api/v1/os/releases/latest?channel=dev" : "\(origin)/api/v1/os/releases/latest"
            responses[apiURL] = Data(#"{"tag":"\#(tag)","manifest_url":"\#(base)/manifest.json","signature_url":"\#(base)/manifest.json.sig"}"#.utf8)
            responses["\(base)/manifest.json"] = manifest
            responses["\(base)/manifest.json.sig"] = sigData
            return responses
        }

        FakeSiteProtocol.serve(try makeRelease(tag: "v0.43.5", channel: .stable, fillByte: 0x11))
        FakeSiteProtocol.serve(try makeRelease(tag: "v0.43.6-dev.12", channel: .dev, fillByte: 0x22))
        let session = FakeSiteProtocol.session()
        let flash = model.flashModel!
        flash.session = session
        flash.makeFeed = { site in try OSReleaseFeed(site: site, key: pubKey, session: session) }
        await flash.loadRelease()
        await flash.download(.rk3326, channel: .stable)
        await flash.download(.rk3326, channel: .dev)
        let stableInstalled = try #require(flash.installedImage(for: .rk3326, channel: .stable))
        let devInstalled = try #require(flash.installedImage(for: .rk3326, channel: .dev))
        #expect(stableInstalled.sha256 != devInstalled.sha256)

        // Start on Stable WITHOUT manually toggling the channel picker (userChoseChannelDisk == nil).
        #expect(flash.selectedChannel == .stable)
        let devDisk = makeCard("disk91", bootVolume: dir)
        flash.disksChanged([devDisk])
        flash.selection = devDisk.bsdName

        let fake = FakeCard()
        fake.deviceInfo = [
            "schema": 1,
            "targets": ["aarch64-unknown-linux-gnu", "aarch64-unknown-linux-musl"],
            "tier": "lite",
            "base": "v0.43.6-dev.12",
            "system_channel": "dev",
            "inbox": 1,
        ]
        let layout = CardLayout(bootStart: 1 << 20, bootBytes: 64 << 20, dataStart: 352_321_536, dataBytes: 32 << 30, diskSignature: CardLayout.diskSignature)
        var writtenImage: PreparedImage?
        let cardModel = model.cardModel!
        cardModel.toolOverride = dir.appendingPathComponent("fake-gizlet-card")
        cardModel.describeDisk = { $0 == devDisk.bsdName ? devDisk : nil }
        cardModel.ejectDisk = { _ in }
        cardModel.sessionOpener = { disk in
            (disk, layout, BootInfo(features: [BootInfo.cardInbox], board: .rk3326), CardToolClient(transport: fake))
        }
        cardModel.writeImageHook = { image, keepData, _ in
            #expect(keepData)
            writtenImage = image
            return []
        }

        // Request and confirm Update System… from the unopened card list.
        cardModel.requestSystemUpdate(devDisk)
        #expect(cardModel.confirming == .updateSystem(devDisk))
        await cardModel.confirm(.updateSystem(devDisk))

        #expect(flash.selectedChannel == .stable)
        #expect(writtenImage?.sha256 == stableInstalled.sha256)
        #expect(writtenImage?.url == stableInstalled.url)
        let stagedChanges = fake.plan?["changes"] as? [[String: Any]] ?? []
        let stagedSystem = stagedChanges.first(where: { ($0["op"] as? String) == "system" })
        #expect(stagedSystem?["tag"] as? String == "v0.43.5")

        // In contrast, opening an unopened Dev card via Open This Card… still defaults the channel to Dev.
        let secondDevDisk = makeCard("disk92", bootVolume: dir)
        let secondFake = FakeCard()
        secondFake.deviceInfo = fake.deviceInfo
        flash.disksChanged([secondDevDisk])
        flash.selection = secondDevDisk.bsdName
        cardModel.describeDisk = { $0 == secondDevDisk.bsdName ? secondDevDisk : nil }
        cardModel.sessionOpener = { disk in
            (disk, layout, BootInfo(features: [BootInfo.cardInbox], board: .rk3326), CardToolClient(transport: secondFake))
        }
        await cardModel.open(secondDevDisk)
        #expect(flash.selectedChannel == .dev)
    }

    /// Fallback truthfulness test (P2): when the Dev feed resolves to the same Stable release
    /// (`v0.44.0`, without `-dev.`), confirmation notices and `channelSwitch` must reflect that the
    /// written image/bundle carries the Stable tag rather than promising the handheld will follow Dev.
    @Test func devResolvingToStableLimitsConfirmationChannelPromise() async throws {
        let root = try scratchRoot()
        let origin = "https://devfb\(UUID().uuidString.lowercased().filter(\.isHexDigit)).test"
        setenv("GIZLET_MIRROR", origin, 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = englishModel(root)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-devfb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyFile = dir.appendingPathComponent("key")
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", keyFile.path])
        let pubKey = try String(contentsOf: keyFile.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)

        let tag = "v0.44.0"
        let base = "\(origin)/assets/releases/\(tag)"
        var raw = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
        for i in 0..<4 { raw[440 + i] = UInt8((CardLayout.diskSignature >> (8 * UInt32(i))) & 0xFF) }
        raw[510] = 0x55
        raw[511] = 0xAA
        let gz = try run("/usr/bin/gzip", ["-c"], input: raw)
        let relPath = "soc/rockchip/rk3326/gizlet-os-rk3326.img.gz"
        let rt = Data(repeating: 5, count: 2048)
        let launcher = Data(repeating: 6, count: 1024)
        let manifestObj: [String: Any] = [
            "schema_version": 1,
            "tag": tag,
            "channel": "stable",
            "boards": ["rockchip": ["rk3326": ["image": ["path": relPath, "sha256": sha256(of: gz), "bytes": gz.count]]]],
            "ota": [
                "protocol": 3,
                "arch": "aarch64",
                "runtime_abi": 1,
                "runtime": ["path": "runtime/gizlet-runtime-1.sqfs", "sha256": sha256(of: rt), "bytes": rt.count],
                "launcher": ["path": "launcher/gizlet-launcher.gizlet", "sha256": sha256(of: launcher), "bytes": launcher.count],
            ],
        ]
        let manifest = try JSONSerialization.data(withJSONObject: manifestObj)
        let msgFile = dir.appendingPathComponent("manifest.json")
        try manifest.write(to: msgFile)
        try run("/usr/bin/ssh-keygen", ["-q", "-Y", "sign", "-f", keyFile.path, "-n", TrustedKeys.osReleaseNamespace, msgFile.path])
        let sigData = try Data(contentsOf: msgFile.appendingPathExtension("sig"))
        let pointer = Data(#"{"tag":"\#(tag)","manifest_url":"\#(base)/manifest.json","signature_url":"\#(base)/manifest.json.sig"}"#.utf8)
        FakeSiteProtocol.serve([
            "\(origin)/api/v1/os/releases/latest": pointer,
            "\(origin)/api/v1/os/releases/latest?channel=dev": pointer,
            "\(base)/manifest.json": manifest,
            "\(base)/manifest.json.sig": sigData,
            "\(base)/\(relPath)": gz,
            "\(base)/runtime/gizlet-runtime-1.sqfs": rt,
            "\(base)/launcher/gizlet-launcher.gizlet": launcher,
        ])

        let session = FakeSiteProtocol.session()
        let flash = model.flashModel!
        flash.session = session
        flash.makeFeed = { site in try OSReleaseFeed(site: site, key: pubKey, session: session) }
        await flash.loadRelease()
        await flash.download(.rk3326, channel: .dev)

        flash.source = .cached(.rk3326)
        flash.selectedChannel = .dev
        let disk = makeCard("disk93", bootVolume: dir)
        flash.disksChanged([disk])
        flash.selection = disk.bsdName

        #expect(flash.devMatchesStable(for: .rk3326))
        #expect(model.cardModel.effectiveTargetChannel(for: disk) == .stable)

        let l = Localizer(language: .english)
        let eraseMsg = CardConfirmationAlert.message(for: .erase(disk), card: model.cardModel, flash: flash, l: l)
        #expect(!eraseMsg.contains("will follow the Dev update channel"))
        #expect(eraseMsg.contains("Dev currently matches the latest Stable release (v0.44.0)"))

        let updateUnopenedMsg = CardConfirmationAlert.message(for: .updateSystem(disk), card: model.cardModel, flash: flash, l: l)
        #expect(!updateUnopenedMsg.contains("will follow Dev"))
        #expect(updateUnopenedMsg.contains("Dev currently matches the latest Stable release (v0.44.0)"))

        // When updating an opened Dev card to a Dev-selected track that resolves to Stable v0.44.0,
        // `channelSwitch` accurately warns that the handheld will switch to Stable.
        let layout = CardLayout(bootStart: 1 << 20, bootBytes: 64 << 20, dataStart: 352_321_536, dataBytes: 32 << 30, diskSignature: CardLayout.diskSignature)
        let devCard = FakeCard()
        devCard.deviceInfo = ["schema": 1, "targets": ["aarch64-unknown-linux-gnu"], "tier": "lite", "base": "v0.43.6-dev.12", "system_channel": "dev", "inbox": 1]
        try await model.cardModel.attach(disk: disk, layout: layout, boot: BootInfo(features: [BootInfo.cardInbox], board: .rk3326), client: CardToolClient(transport: devCard))
        let switched = model.cardModel.channelSwitch(for: disk)
        #expect(switched?.from == .dev)
        #expect(switched?.to == .stable)
        let updateDevCardMsg = CardConfirmationAlert.message(for: .updateSystem(disk), card: model.cardModel, flash: flash, l: l)
        #expect(updateDevCardMsg.contains("switch to Stable"))

        // When updating an opened Stable card, there is no channel switch to Dev.
        let stableCard = FakeCard()
        stableCard.deviceInfo = ["schema": 1, "targets": ["aarch64-unknown-linux-gnu"], "tier": "lite", "base": "v0.43.5", "system_channel": "stable", "inbox": 1]
        try await model.cardModel.attach(disk: disk, layout: layout, boot: BootInfo(features: [BootInfo.cardInbox], board: .rk3326), client: CardToolClient(transport: stableCard))
        #expect(model.cardModel.channelSwitch(for: disk) == nil)
    }

    /// Regression test (P1): when Stable and Dev publish different board sets, selecting a board
    /// that exists only on the other track must stay on that board across subsequent release
    /// refreshes and downloads on other boards, exposing unavailable status instead of silently
    /// switching to an incompatible SoC.
    @Test func differentBoardSetsAcrossChannelsPreserveSelectedBoardAndShowUnavailable() async throws {
        let root = try scratchRoot()
        let origin = "https://diffboards\(UUID().uuidString.lowercased().filter(\.isHexDigit)).test"
        setenv("GIZLET_MIRROR", origin, 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = englishModel(root)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-diffboards-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyFile = dir.appendingPathComponent("key")
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", keyFile.path])
        let pubKey = try String(contentsOf: keyFile.appendingPathExtension("pub"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)

        func makeChannelRelease(tag: String, channel: OSReleaseChannel, specs: [(OSBoard, UInt32)]) throws -> [String: Data] {
            var responses: [String: Data] = [:]
            let base = "\(origin)/assets/releases/\(tag)"
            var boardEntries: [String: [String: [String: Any]]] = [:]
            for (board, sig) in specs {
                var raw = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
                for i in 0..<4 { raw[440 + i] = UInt8((sig >> (8 * UInt32(i))) & 0xFF) }
                raw[510] = 0x55
                raw[511] = 0xAA
                raw.replaceSubrange(1024..<1024 + tag.utf8.count, with: Data(tag.utf8))
                let gz = try run("/usr/bin/gzip", ["-c"], input: raw)
                let relPath = "soc/\(board.vendor)/\(board.model)/gizlet-os-\(board.model).img.gz"
                responses["\(base)/\(relPath)"] = gz
                boardEntries[board.vendor, default: [:]][board.model] = [
                    "image": ["path": relPath, "sha256": sha256(of: gz), "bytes": gz.count],
                ]
            }
            let rt = Data(repeating: channel == .dev ? 9 : 4, count: 2048)
            let launcher = Data(repeating: channel == .dev ? 10 : 5, count: 1024)
            responses["\(base)/runtime/gizlet-runtime-1.sqfs"] = rt
            responses["\(base)/launcher/gizlet-launcher.gizlet"] = launcher
            var manifestObj: [String: Any] = [
                "schema_version": 1,
                "tag": tag,
                "boards": boardEntries,
                "ota": [
                    "protocol": 3,
                    "arch": "aarch64",
                    "runtime_abi": 1,
                    "runtime": ["path": "runtime/gizlet-runtime-1.sqfs", "sha256": sha256(of: rt), "bytes": rt.count],
                    "launcher": ["path": "launcher/gizlet-launcher.gizlet", "sha256": sha256(of: launcher), "bytes": launcher.count],
                ],
            ]
            if channel == .dev { manifestObj["channel"] = "dev" }
            let manifest = try JSONSerialization.data(withJSONObject: manifestObj)
            let msgFile = dir.appendingPathComponent("manifest-\(tag).json")
            try manifest.write(to: msgFile)
            try run("/usr/bin/ssh-keygen", ["-q", "-Y", "sign", "-f", keyFile.path, "-n", TrustedKeys.osReleaseNamespace, msgFile.path])
            let sigData = try Data(contentsOf: msgFile.appendingPathExtension("sig"))
            let apiURL = channel == .dev ? "\(origin)/api/v1/os/releases/latest?channel=dev" : "\(origin)/api/v1/os/releases/latest"
            responses[apiURL] = Data(#"{"tag":"\#(tag)","manifest_url":"\#(base)/manifest.json","signature_url":"\#(base)/manifest.json.sig"}"#.utf8)
            responses["\(base)/manifest.json"] = manifest
            responses["\(base)/manifest.json.sig"] = sigData
            return responses
        }

        // Stable publishes RK3326 + H700; Dev publishes RK3326 + A133 (no H700 on Dev, no A133 on Stable).
        FakeSiteProtocol.serve(try makeChannelRelease(tag: "v0.43.5", channel: .stable, specs: [
            (.rk3326, CardLayout.diskSignature),
            (.h700, CardLayout.h700DiskSignature),
        ]))
        FakeSiteProtocol.serve(try makeChannelRelease(tag: "v0.43.6-dev.15", channel: .dev, specs: [
            (.rk3326, CardLayout.diskSignature),
            (.a133, CardLayout.a133DiskSignature),
        ]))

        let session = FakeSiteProtocol.session()
        let flash = model.flashModel!
        flash.session = session
        flash.makeFeed = { site in try OSReleaseFeed(site: site, key: pubKey, session: session) }
        await flash.loadRelease()

        // 1. Select H700, switch to Dev, cache RK3326 Dev, and refresh releases again.
        flash.source = .cached(.h700)
        flash.selectedChannel = .dev
        #expect(flash.cardBoard == .h700)
        #expect(flash.cardImageStatus == .devImagesUnavailable(cached: nil))
        #expect(!flash.sourceReady)

        await flash.download(.rk3326, channel: .dev)
        #expect(flash.source == .cached(.h700))
        #expect(flash.cardBoard == .h700)
        #expect(flash.cachedImage == nil)
        #expect(!flash.sourceReady)

        await flash.loadRelease()
        #expect(flash.source == .cached(.h700))
        #expect(flash.cardBoard == .h700)
        #expect(flash.cardImageStatus == .devImagesUnavailable(cached: nil))
        #expect(flash.cachedImage == nil)
        #expect(!flash.sourceReady)
        #expect(model.cardModel.systemSource == nil)

        // 2. Symmetric case: select A133 (Dev-only), switch to Stable, cache RK3326 Stable, and refresh.
        flash.source = .cached(.a133)
        flash.selectedChannel = .stable
        #expect(flash.cardBoard == .a133)
        #expect(flash.cardImageStatus == .stableImagesUnavailable(cached: nil))
        #expect(!flash.sourceReady)

        await flash.download(.rk3326, channel: .stable)
        await flash.loadRelease()
        #expect(flash.source == .cached(.a133))
        #expect(flash.cardBoard == .a133)
        #expect(flash.cardImageStatus == .stableImagesUnavailable(cached: nil))
        #expect(flash.cachedImage == nil)
        #expect(!flash.sourceReady)
        #expect(model.cardModel.systemSource == nil)

        // 3. Card-switching scenario: Dev stays selected from a previous RK3326 card (with RK3326 Dev cached),
        // then an H700 Stable card is inserted and opened (H700 is published only on Stable).
        // Previewing the H700 card must default source to H700 immediately (never retaining RK3326),
        // and opening it switches to Stable and offers H700 Stable — while explicit user board choices remain preserved.
        await flash.download(.h700, channel: .stable)
        flash.source = .cached(.rk3326)
        flash.selectedChannel = .dev
        let h700Boot = dir.appendingPathComponent("h700-boot", isDirectory: true)
        try FileManager.default.createDirectory(at: h700Boot, withIntermediateDirectories: true)
        let h700Disk = makeCard("disk94", bootVolume: h700Boot)
        flash.disksChanged([h700Disk])
        flash.selection = h700Disk.bsdName
        let cardModel = model.cardModel!
        cardModel.resetUpdateBoardIfDiskChanged(h700Disk)
        // Simulate preview detecting H700 while Dev is still selected.
        cardModel.applyCardDefaultsIfNeeded(for: h700Disk, detectedBoard: .h700)
        #expect(flash.source == .cached(.h700))
        #expect(flash.cardBoard == .h700)
        #expect(flash.cardImageStatus == .devImagesUnavailable(cached: nil))
        #expect(cardModel.systemSource(for: h700Disk) == nil)

        // Opening the H700 Stable card switches channel to Stable and offers H700 Stable (never RK3326).
        let h700Fake = FakeCard()
        h700Fake.deviceInfo = [
            "schema": 1,
            "targets": ["aarch64-unknown-linux-gnu"],
            "tier": "lite",
            "base": "v0.43.4",
            "system_channel": "stable",
            "inbox": 1,
        ]
        let h700Layout = CardLayout(bootStart: 1 << 20, bootBytes: 64 << 20, dataStart: 352_321_536, dataBytes: 32 << 30, diskSignature: CardLayout.h700DiskSignature)
        cardModel.toolOverride = dir.appendingPathComponent("fake-gizlet-card")
        cardModel.ejectDisk = { _ in }
        cardModel.sessionOpener = { disk in
            (disk, h700Layout, BootInfo(features: [BootInfo.cardInbox], board: .h700), CardToolClient(transport: h700Fake))
        }
        await cardModel.open(h700Disk)
        #expect(flash.selectedChannel == .stable)
        #expect(flash.source == .cached(.h700))
        #expect(cardModel.systemBoard(for: h700Disk) == .h700)
        #expect(cardModel.systemSource(for: h700Disk)?.tag == "v0.43.5")
    }
}
