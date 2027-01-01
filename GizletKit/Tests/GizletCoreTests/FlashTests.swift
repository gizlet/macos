import Foundation
@testable import GizletCore
import Testing

@Suite struct ImageTests {
    func image(_ size: Int, r36s: Bool = true) -> Data {
        var data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })
        if r36s {
            data.replaceSubrange(440..<444, with: [0x30, 0x50, 0x33, 0x36])
            data[510] = 0x55
            data[511] = 0xAA
        }
        return data
    }

    @Test func unpacksAGzipImageAndHashesIt() async throws {
        let directory = try temporaryDirectory()
        let raw = image(3 << 20)
        let gz = try runTool("/usr/bin/gzip", ["-c"], input: raw)
        let file = try write(gz, to: directory, name: "card.img.gz")
        let prepared = try await ImagePreparer(cache: directory.appendingPathComponent("cache")).prepare(.file(file)) { _, _, _ in }
        #expect(prepared.size == UInt64(raw.count))
        #expect(prepared.sha256 == sha256(of: raw))
        #expect(prepared.isGizletR36S)
        #expect(try Data(contentsOf: prepared.url) == raw)
    }

    @Test func readsMultipleGzipMembers() throws {
        var decoder = GzipDecoder()
        var out = Data()
        let first = try runTool("/usr/bin/gzip", ["-c"], input: Data("hello ".utf8))
        let second = try runTool("/usr/bin/gzip", ["-c"], input: Data("world".utf8))
        for byte in first + second { try decoder.feed(Data([byte])) { out.append(contentsOf: $0) } }
        try decoder.finish()
        #expect(String(decoding: out, as: UTF8.self) == "hello world")
    }

    @Test func refusesACorruptOrShortGzipImage() async throws {
        let directory = try temporaryDirectory()
        var gz = try runTool("/usr/bin/gzip", ["-c"], input: image(1 << 20))
        gz[gz.count - 6] ^= 0xFF
        let preparer = ImagePreparer(cache: directory.appendingPathComponent("cache"))
        await #expect(throws: FlashError.self) { try await preparer.prepare(.file(try write(gz, to: directory, name: "bad.img.gz"))) { _, _, _ in } }
        let whole = try runTool("/usr/bin/gzip", ["-c"], input: image(1 << 20))
        let short = Data(whole.prefix(whole.count / 2))
        await #expect(throws: (any Error).self) { try await preparer.prepare(.file(try write(short, to: directory, name: "short.img.gz"))) { _, _, _ in } }
        let noTrailer = Data(whole.dropLast(8))
        await #expect(throws: FlashError.self) { try await preparer.prepare(.file(try write(noTrailer, to: directory, name: "trailerless.img.gz"))) { _, _, _ in } }
        // No partial image is left in the cache.
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("cache/local/card.img").path))
    }

    @Test func takesARawImageAsItIs() async throws {
        let directory = try temporaryDirectory()
        let raw = image(1 << 20, r36s: false)
        let file = try write(raw, to: directory, name: "other.img")
        let prepared = try await ImagePreparer(cache: directory.appendingPathComponent("cache")).prepare(.file(file)) { _, _, _ in }
        #expect(prepared.url == file)
        #expect(!prepared.isGizletR36S)
    }

    @Test func downloadsAReleaseImageAgainstItsSignedDigest() async throws {
        let directory = try temporaryDirectory()
        let gz = try runTool("/usr/bin/gzip", ["-c"], input: image(1 << 20))
        let url = URL(string: "https://dl.test/releases/v9.9.9/boards/gameconsole/r36s/gizlet-os-r36s.img.gz")!
        let session = StubProtocol.session([url.absoluteString: .init(status: 200, body: gz)])
        let release = OSImageRelease(tag: "v9.9.9", image: url, sha256: sha256(of: gz), bytes: UInt64(gz.count))
        let prepared = try await ImagePreparer(cache: directory, session: session).prepare(.release(release)) { _, _, _ in }
        #expect(prepared.releaseTag == "v9.9.9")
        #expect(prepared.size == 1 << 20)

        // The server sends other bytes than the release signed.
        var tampered = gz
        tampered[tampered.count / 2] ^= 0x55
        StubProtocol.responses[url.absoluteString] = .init(status: 200, body: tampered)
        try FileManager.default.removeItem(at: directory)
        await #expect(throws: FlashError.self) { try await ImagePreparer(cache: directory, session: session).prepare(.release(release)) { _, _, _ in } }
    }

    @Test func cachesBoardsIndependentlyAndWritesOfflineAfterRestart() async throws {
        let directory = try temporaryDirectory()
        let other = try #require(OSBoard(vendor: "example", model: "other"))
        let raw = image(4096)
        let archive = try runTool("/usr/bin/gzip", ["-c"], input: raw)
        let url = URL(string: "https://images.test/cache/handheld.img.gz")!
        let session = StubProtocol.session([url.absoluteString: .init(status: 200, body: archive)])
        let cache = OSImageCache(root: directory, session: session)
        var release = OSImageRelease(tag: "v1.0.0", image: url, sha256: sha256(of: archive), bytes: UInt64(archive.count))
        let first = try await cache.install(release, for: .r36s) { _, _, _ in }
        let second = try await cache.install(release, for: other) { _, _, _ in }
        release.tag = "v1.1.0"
        StubProtocol.responses[url.absoluteString] = .init(status: 200, body: Data(repeating: 0, count: archive.count))
        await #expect(throws: FlashError.self) { try await cache.install(release, for: .r36s) { _, _, _ in } }
        StubProtocol.responses[url.absoluteString] = nil
        let before = StubProtocol.requests.filter { $0.url == url }.count
        let restarted = OSImageCache(root: directory, session: session)
        #expect(restarted.installed() == [.r36s: first, other: second])
        for index in 0..<2 {
            let cached = try #require(restarted.installed()[.r36s])
            let card = try write(Data(count: raw.count), to: directory, name: "test-card-\(index)")
            let descriptor = open(card.path, O_RDWR)
            #expect(descriptor >= 0)
            defer { close(descriptor) }
            try CardWriter().write(cached, to: descriptor, blockSize: 512, capacity: UInt64(raw.count)) { _, _, _ in }
            #expect(try Data(contentsOf: card) == raw)
        }
        #expect(StubProtocol.requests.filter { $0.url == url }.count == before)
        StubProtocol.responses[url.absoluteString] = .init(status: 200, body: archive)
        let upgraded = try await cache.install(release, for: .r36s) { _, _, _ in }
        #expect(restarted.installed() == [.r36s: upgraded, other: second])
        #expect(upgraded.releaseTag == "v1.1.0")
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
        try FileManager.default.removeItem(at: upgraded.url)
        #expect(restarted.installed() == [other: second])
    }

    @Test func resumesInterruptedCacheInstall() async throws {
        let directory = try temporaryDirectory()
        let raw = image(4096)
        let url = URL(string: "https://resume.test/handheld.img")!
        let session = StubProtocol.session([url.absoluteString: .init(status: 200, body: raw.prefix(1024))])
        let release = OSImageRelease(tag: "v1.0.0", image: url, sha256: sha256(of: raw), bytes: UInt64(raw.count))
        let cache = OSImageCache(root: directory, session: session)
        await #expect(throws: (any Error).self) { try await cache.install(release, for: .r36s) { _, _, _ in } }
        StubProtocol.responses[url.absoluteString] = .init(status: 200, body: raw)
        let restarted = OSImageCache(root: directory, session: session)
        let installed = try await restarted.install(release, for: .r36s) { _, _, _ in }
        #expect(StubProtocol.requests.last(where: { $0.url == url })?.value(forHTTPHeaderField: "Range") == "bytes=1024-")
        #expect(try Data(contentsOf: installed.url) == raw)
    }

    @Test func recognizesMultiSoCImagesAndHealsLegacyReceipts() async throws {
        let directory = try temporaryDirectory()
        for (board, signature) in [(OSBoard.rk3326, CardLayout.diskSignature), (.h700, CardLayout.h700DiskSignature), (.a133, CardLayout.a133DiskSignature)] {
            var raw = image(4096, r36s: false)
            for i in 0..<4 { raw[440 + i] = UInt8((signature >> (8 * UInt32(i))) & 0xFF) }
            raw[510] = 0x55
            raw[511] = 0xAA
            let file = try write(raw, to: directory, name: "\(board.model).img")
            let prepared = try await ImagePreparer(cache: directory.appendingPathComponent("cache")).prepare(.file(file)) { _, _, _ in }
            #expect(prepared.isGizletR36S)
            #expect(prepared.isGizletOS)

            // Simulate a receipt written by an earlier Launcher that recorded isGizletR36S: false for non-RK3326 images.
            let boardFolder = directory.appendingPathComponent("os-images/\(board.id)", isDirectory: true)
            try FileManager.default.createDirectory(at: boardFolder, withIntermediateDirectories: true)
            let id = UUID()
            try raw.write(to: boardFolder.appendingPathComponent("\(id.uuidString).img"))
            let legacyReceipt = #"{"file":"\#(id.uuidString)","tag":"v0.17.1","size":\#(raw.count),"sha256":"\#(sha256(of: raw))","isGizletR36S":false}"#
            try Data(legacyReceipt.utf8).write(to: boardFolder.appendingPathComponent("current.json"))
        }
        let cache = OSImageCache(root: directory.appendingPathComponent("os-images"))
        let installed = cache.installed()
        #expect(installed[.rk3326]?.isGizletR36S == true)
        #expect(installed[.h700]?.isGizletR36S == true)
        #expect(installed[.a133]?.isGizletR36S == true)

        // Discarding a healed legacy image must remove both the receipt and image file.
        let healedA133 = try #require(installed[.a133])
        try cache.discard(.a133, ifMatching: healedA133)
        #expect(!FileManager.default.fileExists(atPath: healedA133.url.path))
        #expect(cache.installed()[.a133] == nil)
        #expect(cache.installed()[.h700] != nil)
    }

    @Test func removesCachedBoardImageAndOrphansWithoutAffectingOtherBoards() async throws {
        let directory = try temporaryDirectory()
        let raw = image(4096)
        let archive = try runTool("/usr/bin/gzip", ["-c"], input: raw)
        let url = URL(string: "https://images.test/remove/handheld.img.gz")!
        let session = StubProtocol.session([url.absoluteString: .init(status: 200, body: archive)])
        let cache = OSImageCache(root: directory, session: session)
        let release = OSImageRelease(tag: "v1.0.0", image: url, sha256: sha256(of: archive), bytes: UInt64(archive.count))
        _ = try await cache.install(release, for: .rk3326) { _, _, _ in }
        let kept = try await cache.install(release, for: .h700) { _, _, _ in }

        let rkFolder = directory.appendingPathComponent(OSBoard.rk3326.id, isDirectory: true)
        let orphan = rkFolder.appendingPathComponent("\(UUID().uuidString).img")
        let incoming = rkFolder.appendingPathComponent(".incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: incoming.appendingPathComponent("part"))
        try Data("orphan".utf8).write(to: orphan)

        // While `.install.lock` is held, remove refuses with EBUSY and deletes nothing.
        let lock = open(rkFolder.appendingPathComponent(".install.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        #expect(lock >= 0)
        #expect(flock(lock, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: POSIXError.self) { try cache.remove(.rk3326) }
        #expect(cache.installed()[.rk3326] != nil)
        close(lock)

        try cache.remove(.rk3326)
        #expect(cache.installed()[.rk3326] == nil)
        #expect(!FileManager.default.fileExists(atPath: rkFolder.appendingPathComponent("current.json").path))
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(!FileManager.default.fileExists(atPath: incoming.path))
        #expect(cache.installed()[.h700] == kept)
    }

    @Test func prunesUnusedBundlesWithoutBlocking() throws {
        let directory = try temporaryDirectory()
        let fm = FileManager.default
        let bundles = OSBundleCache(root: directory)
        for tag in ["v1.0.0", "v1.1.0"] {
            let folder = directory.appendingPathComponent(tag, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent("manifest.json"))
            try Data(#"{"tag":"\#(tag)","bytes":4096}"#.utf8).write(to: directory.appendingPathComponent("\(tag).json"))
        }

        // Held lock skips pruning without throwing or removing files.
        let lock = open(directory.appendingPathComponent(OSBundleCache.lockName).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        #expect(lock >= 0)
        #expect(flock(lock, LOCK_EX | LOCK_NB) == 0)
        bundles.pruneUnused(keeping: ["v1.1.0"])
        #expect(bundles.installed("v1.0.0") != nil)
        close(lock)

        bundles.pruneUnused(keeping: ["v1.1.0"])
        #expect(bundles.installed("v1.0.0") == nil)
        #expect(bundles.installed("v1.1.0") != nil)
    }

    @Test func cachesDevTagsInImageAndBundleCaches() async throws {
        let directory = try temporaryDirectory()
        let raw = image(4096)
        let archive = try runTool("/usr/bin/gzip", ["-c"], input: raw)
        let url = URL(string: "https://images.test/dev/rk3326.img.gz")!
        let session = StubProtocol.session([url.absoluteString: .init(status: 200, body: archive)])
        let cache = OSImageCache(root: directory.appendingPathComponent("os-images-dev"), session: session)
        let release = OSImageRelease(tag: "v0.43.6-dev.12", image: url, sha256: sha256(of: archive), bytes: UInt64(archive.count))
        let installed = try await cache.install(release, for: .rk3326) { _, _, _ in }
        #expect(installed.releaseTag == "v0.43.6-dev.12")
        #expect(OSImageCache(root: directory.appendingPathComponent("os-images-dev")).installed()[.rk3326] == installed)

        let bundles = OSBundleCache(root: directory.appendingPathComponent("os-bundles"))
        let tag = "v0.43.6-dev.12"
        let folder = bundles.root.appendingPathComponent(tag, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("manifest.json"))
        try Data(#"{"tag":"\#(tag)","bytes":4096}"#.utf8).write(to: bundles.root.appendingPathComponent("\(tag).json"))
        #expect(bundles.installed(tag)?.bytes == 4096)
    }
}

@Suite struct DiskTests {
    func card(_ change: (inout DiskInfo) -> Void = { _ in }) -> DiskInfo {
        var disk = DiskInfo(bsdName: "disk4", mediaName: "SD Card", vendor: "Apple", model: "SDXC Reader", size: 32_000_000_000, blockSize: 512,
                            isRemovable: true, isEjectable: true, isInternal: true, isWritable: true, protocolName: "Secure Digital",
                            isVirtual: false, isSynthesized: false, appearanceTime: 1, volumes: [])
        change(&disk)
        return disk
    }

    @Test func allowsRemovableCardsOnly() {
        #expect(diskProblem(card(), protected: []) == nil)
        #expect(diskProblem(card { $0.isInternal = false; $0.protocolName = "USB" }, protected: []) == nil)
        #expect(diskProblem(card(), protected: ["disk4"]) != nil)
        #expect(diskProblem(card { $0.isRemovable = false; $0.isEjectable = false; $0.isInternal = true }, protected: []) != nil)
        #expect(diskProblem(card { $0.isRemovable = false; $0.isEjectable = false; $0.isInternal = false }, protected: []) != nil)
        #expect(diskProblem(card { $0.isVirtual = true }, protected: []) != nil)
        #expect(diskProblem(card { $0.isVirtual = true }, protected: [], allowDiskImages: true) == nil)
        #expect(diskProblem(card { $0.isSynthesized = true }, protected: []) != nil)
        #expect(diskProblem(card { $0.isWritable = false }, protected: []) != nil)
        #expect(diskProblem(card { $0.bsdName = "disk4s1" }, protected: []) != nil)
        #expect(diskProblem(card { $0.size = 100 << 20 }, protected: []) != nil)
        #expect(card { $0.size = 512_000_000_000 }.isUnusuallyLarge)
    }

    @Test func protectsTheStartupDisk() {
        let protected = protectedDisks()
        #expect(!protected.isEmpty)
        #expect(protected.allSatisfy { $0.hasPrefix("disk") })
    }
}

@Suite struct WriterTests {
    @Test func writesAndReadsBackAnImage() throws {
        let directory = try temporaryDirectory()
        let raw = Data((0..<(9 << 20) + 100).map { UInt8(truncatingIfNeeded: $0 >> 3) })
        let imageURL = try write(raw, to: directory, name: "card.img")
        let image = PreparedImage(url: imageURL, size: UInt64(raw.count), sha256: sha256(of: raw), isGizletR36S: false, releaseTag: nil)
        let card = directory.appendingPathComponent("card")
        try Data(repeating: 0xEE, count: 16 << 20).write(to: card)
        let descriptor = open(card.path, O_RDWR)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        var phases: [WritePhase] = []
        try CardWriter().write(image, to: descriptor, blockSize: 512, capacity: 16 << 20) { phase, _, _ in
            if phases.last != phase { phases.append(phase) }
        }
        #expect(phases == [.writing, .verifying])
        let written = try Data(contentsOf: card)
        #expect(written.prefix(raw.count) == raw)
        // The last sector is padded with zeros.
        let padEnd = (raw.count + 511) / 512 * 512
        #expect(written[raw.count..<padEnd].allSatisfy { $0 == 0 })
        #expect(written[padEnd] == 0xEE)
    }

    @Test func refusesAnImageThatChangedSinceItWasChecked() throws {
        let directory = try temporaryDirectory()
        let checked = Data(repeating: 1, count: 1 << 20)
        let imageURL = try write(checked, to: directory, name: "card.img")
        let image = PreparedImage(url: imageURL, size: UInt64(checked.count), sha256: sha256(of: checked), isGizletR36S: false, releaseTag: nil)
        let card = directory.appendingPathComponent("card")
        try Data(count: 4 << 20).write(to: card)
        let descriptor = open(card.path, O_RDWR)
        defer { close(descriptor) }
        // A larger file put in its place: refused before anything is written.
        try Data(repeating: 2, count: 2 << 20).write(to: imageURL)
        #expect(throws: FlashError.self) { try CardWriter().write(image, to: descriptor, blockSize: 512, capacity: 4 << 20) { _, _, _ in } }
        #expect(try Data(contentsOf: card) == Data(count: 4 << 20))
        // Other bytes of the same size: the write fails instead of reporting success.
        try Data(repeating: 3, count: 1 << 20).write(to: imageURL)
        #expect(throws: FlashError.self) { try CardWriter().write(image, to: descriptor, blockSize: 512, capacity: 4 << 20) { _, _, _ in } }
    }

    @Test func refusesASmallCard() throws {
        let directory = try temporaryDirectory()
        let imageURL = try write(Data(count: 4096), to: directory, name: "card.img")
        let image = PreparedImage(url: imageURL, size: 4096, sha256: "", isGizletR36S: false, releaseTag: nil)
        #expect(throws: FlashError.self) { try CardWriter().write(image, to: -1, blockSize: 512, capacity: 2048) { _, _, _ in } }
    }
}
