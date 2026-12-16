import Darwin
import Foundation
@testable import GizletCore
import Testing

/// Runs the real `gizlet-card` against a disk image laid out as a Gizlet OS
/// card: `GIZLET_CARD_TOOL`, or `build/card-tool/gizlet-card` from
/// `scripts/fetch-card-tool.sh`. The data filesystem is made with e2fsprogs'
/// `mke2fs` (`GIZLET_MKE2FS`, or Homebrew's); without both the suite is skipped.
enum CardToolEndToEnd {
    static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    static var tool: URL? {
        let candidates: [String?] = [ProcessInfo.processInfo.environment["GIZLET_CARD_TOOL"], repository.appendingPathComponent("build/card-tool/gizlet-card").path]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static func e2fsprogs(_ name: String) -> URL? {
        let candidates: [String?] = [ProcessInfo.processInfo.environment["GIZLET_\(name.uppercased().replacingOccurrences(of: ".", with: "_"))"],
                          "/opt/homebrew/opt/e2fsprogs/sbin/\(name)", "/usr/local/opt/e2fsprogs/sbin/\(name)", "/sbin/\(name)", "/usr/sbin/\(name)"]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    static var available: Bool { tool != nil && e2fsprogs("mke2fs") != nil }

    /// Whether the active `gizlet-card` binary is 0.6.0+ (Schema 5, `asset_add`, `asset_remove`, Inbox v3).
    static var supportsSchemaFive: Bool {
        guard let tool,
              let data = try? runTool(tool.path, ["--version"]),
              let text = String(data: data, encoding: .utf8),
              let version = text.split(whereSeparator: \.isWhitespace).last.map(String.init) else {
            return false
        }
        return GizletVersion.compare(version, "0.6.0") >= 0
    }

    static let dataStart: UInt64 = 4 << 20
    static let profile = "0123456789abcdef"

    /// A disk image: the Gizlet OS MBR, and partition 3 an ext4 filesystem made
    /// from a folder with an installed app, an origins file and a profile with a home folder.
    /// `withProfile` false is a new card, which the handheld has not started yet.
    static func makeCard(in directory: URL, dataBytes: UInt64 = 64 << 20, diskBytes: UInt64? = nil, withProfile: Bool = true) throws -> URL {
        let root = directory.appendingPathComponent("root")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("device/packages/apps/io.gizlet.hello"), withIntermediateDirectories: true)
        try Data(#"{"schema": 1, "id": "io.gizlet.hello", "name": "hello", "version": "0.1.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "hello"}"#.utf8)
            .write(to: root.appendingPathComponent("device/packages/apps/io.gizlet.hello/manifest.json"))
        try fm.createDirectory(at: root.appendingPathComponent("device/store"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: root.appendingPathComponent("device/store/origins.json"))
        // A new card's image has an empty profiles/, where its first start makes the first profile.
        try fm.createDirectory(at: root.appendingPathComponent("profiles"), withIntermediateDirectories: true)
        if withProfile {
            let home = root.appendingPathComponent("profiles/\(profile)/home/music")
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            try Data("name = 小明\ncreated = 1796000000\n".utf8).write(to: root.appendingPathComponent("profiles/\(profile)/profile.ini"))
            try Data("la la la\n".utf8).write(to: home.appendingPathComponent("晴天.txt"))
            try Data("A\n".utf8).write(to: home.appendingPathComponent("A.txt"))
            // hello's saves, which uninstalling it keeps.
            let saves = root.appendingPathComponent("profiles/\(profile)/apps/io.gizlet.hello")
            try fm.createDirectory(at: saves, withIntermediateDirectories: true)
            try Data("level 3\n".utf8).write(to: saves.appendingPathComponent("save.dat"))
        }

        let data = directory.appendingPathComponent("data.img")
        let mke2fs = try #require(e2fsprogs("mke2fs"))
        try runTool(mke2fs.path, ["-q", "-F", "-t", "ext4", "-b", "4096", "-O", "meta_bg,^resize_inode", "-U", "cef58f4f-a7a3-40ac-9cb3-bd8d89aab65f",
                                  "-L", "GIZLETDATA", "-d", root.path, data.path, String(dataBytes / 4096)])
        var mbr = Data(count: 512)
        func put32(_ value: UInt32, _ offset: Int) { for i in 0..<4 { mbr[offset + i] = UInt8(value >> (8 * UInt32(i)) & 0xFF) } }
        put32(0x3633_5030, 440)
        mbr[510] = 0x55
        mbr[511] = 0xAA
        for (entry, type, start, count) in [(446, UInt8(0x0E), UInt32(2048), UInt32(2048)), (462, 0x83, 4096, 4096),
                                            (478, 0x83, UInt32(dataStart / 512), UInt32(dataBytes / 512))] {
            mbr[entry + 4] = type
            put32(start, entry + 8)
            put32(count, entry + 12)
        }
        let disk = directory.appendingPathComponent("card.img")
        fm.createFile(atPath: disk.path, contents: nil)
        let handle = try FileHandle(forWritingTo: disk)
        defer { try? handle.close() }
        try handle.write(contentsOf: mbr)
        try handle.seek(toOffset: dataStart)
        try handle.write(contentsOf: Data(contentsOf: data))
        try handle.truncate(atOffset: diskBytes ?? dataStart + dataBytes)
        return disk
    }

    /// A copy of the image's data partition, as a filesystem image of its own.
    static func dataPartition(of disk: URL, in directory: URL) throws -> URL {
        let handle = try FileHandle(forReadingFrom: disk)
        defer { try? handle.close() }
        let mbr = try handle.read(upToCount: 512) ?? Data()
        let layout = try CardLayout.parse(mbr: mbr)
        try handle.seek(toOffset: layout.dataStart)
        let copy = directory.appendingPathComponent("check.img")
        try (try handle.read(upToCount: Int(layout.dataBytes)) ?? Data()).write(to: copy)
        return copy
    }

    /// A file of the data partition, as the handheld will read it, through
    /// debugfs; nil when it is not there.
    static func read(_ path: String, from disk: URL, in directory: URL) throws -> String? {
        let debugfs = try #require(e2fsprogs("debugfs"), "debugfs is missing")
        let copy = try dataPartition(of: disk, in: directory)
        let process = Process()
        process.executableURL = debugfs
        process.arguments = ["-R", "cat /\(path)", copy.path]
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if complaint.contains("not found") { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// `e2fsck -fn` on the image's data partition, when e2fsck is there; true when it is clean.
    static func fsckClean(_ disk: URL, in directory: URL) throws -> Bool {
        guard let e2fsck = e2fsprogs("e2fsck") else { return true }
        let copy = try dataPartition(of: disk, in: directory)
        let process = Process()
        process.executableURL = e2fsck
        process.arguments = ["-fn", copy.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// CI sets `GIZLET_REQUIRE_CARD_E2E=1` (`TEST_RUNNER_GIZLET_REQUIRE_CARD_E2E` under xcodebuild),
/// so a missing helper or e2fsprogs fails there instead of skipping the end-to-end tests.
@Suite struct CardToolEndToEndRequirements {
    @Test("End to end: the helper and e2fsprogs are there", .enabled(if: ProcessInfo.processInfo.environment["GIZLET_REQUIRE_CARD_E2E"] == "1"))
    func toolsArePresent() {
        #expect(CardToolEndToEnd.tool != nil, "gizlet-card is missing")
        #expect(CardToolEndToEnd.e2fsprogs("mke2fs") != nil, "mke2fs is missing")
        #expect(CardToolEndToEnd.e2fsprogs("e2fsck") != nil, "e2fsck is missing")
        #expect(CardToolEndToEnd.e2fsprogs("debugfs") != nil, "debugfs is missing")
    }
}

@Suite(.enabled(if: CardToolEndToEnd.available, "needs gizlet-card and mke2fs"), .serialized)
struct CardToolEndToEndTests {
    @Test("End to end: apps, waiting changes and files on a card image")
    func managesAppsAndFilesOnACardImage() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory)
        let tool = try #require(CardToolEndToEnd.tool)
        // As the app opens a card: a read/write descriptor passed as descriptor 3.
        let fd = open(disk.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        let layout = try CardLayout.read { try readBytes(fd, at: $0, count: $1) }
        #expect(layout.dataStart == CardToolEndToEnd.dataStart)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .descriptor(fd), offset: layout.dataStart))

        let state = try await client.open()
        #expect(state.state == "clean")
        #expect(state.writable)
        var contents = try await client.info()
        #expect(contents.packages.map(\.id) == ["io.gizlet.hello"])
        #expect(contents.profiles == [CardProfile(id: CardToolEndToEnd.profile, name: "小明")])
        #expect(contents.plan == nil)
        #expect(try await client.check().ok)

        // Apps: a package and a plan in the inbox.
        let package = try HandheldPackage.inspect(try write(handheldPackage(), to: directory, name: "live.gzl"), for: .r36)
        let change = StagedPackage(id: package.manifest.id, version: package.manifest.version, kind: .app, file: package.inboxName, size: package.size,
                                   sha256: package.sha256, unpackedBytes: package.unpackedBytes, source: package.url,
                                   store: StoreReference(repo: "github.com/gizlet/live", repositoryID: 901234567, channel: .stable), favorite: true)
        let stage = try CardPlan.build([.uninstall(id: "io.gizlet.hello", kind: .app), .install(change)], id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date())
        let staged = try await client.stage(plan: stage.plan, files: stage.files, dirs: stage.dirs)
        #expect(staged.verified)
        contents = try await client.info()
        #expect(contents.plan == stage.plan)
        #expect(contents.inbox.contains { $0.name == package.inboxName && $0.bytes == package.size })
        // info says what it takes unpacked, from its zip directory: as this Mac counts it or more,
        // which is what a waiting install this Mac has not checked counts in the space check.
        let entry = try #require(contents.inbox.first { $0.name == package.inboxName })
        let zip = try ZipArchive(url: package.url)
        let unpackedBytes = zip.entries.reduce(UInt64(0)) { $0 + $1.size }
        #expect(entry.unpackedBytes == unpackedBytes)
        #expect(entry.unpackedEntries == UInt64(zip.entries.count))
        let estimate = try #require(entry.unpackedEstimate)
        #expect(estimate >= package.unpackedBytes)
        let waiting = CardPlan.pending(on: contents).compactMap { change -> StagedPackage? in if case .install(let p) = change { p } else { nil } }
        #expect(waiting.map(\.unpackedBytes) == [estimate])
        // The plan.json beside it is no package, and has no unpacked size.
        #expect(contents.inbox.first { $0.name == "plan.json" }.map { $0.unpackedBytes == nil && $0.unpackedEntries == nil } == true)
        // A system update beside it, as Update System stages one.
        let bundle = directory.appendingPathComponent("bundle")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("runtime"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: bundle.appendingPathComponent("manifest.json"))
        try Data("sig".utf8).write(to: bundle.appendingPathComponent("manifest.json.sig"))
        try Data(count: 10_000).write(to: bundle.appendingPathComponent("runtime/gizlet-runtime-1.sqfs"))
        let withSystem = try CardPlan.build([.uninstall(id: "io.gizlet.hello", kind: .app), .install(change),
                                             .system(SystemStage(tag: "v9.9.9", source: bundle, bytes: 1 << 20))],
                                            id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date())
        _ = try await client.stage(plan: withSystem.plan, files: withSystem.files, dirs: withSystem.dirs)
        contents = try await client.info()
        #expect(contents.inbox.contains { $0.name == "system-v9.9.9" })

        // Reopened elsewhere: the waiting changes are kept as the inbox has them, with nothing copied.
        let pending = CardPlan.pending(on: contents)
        #expect(pending.map(\.key) == ["io.gizlet.hello", "io.gizlet.live", CardChange.systemKey])
        let rewritten = try CardPlan.build(pending.filter { $0.key != "io.gizlet.hello" }, id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date())
        #expect(rewritten.files.allSatisfy { $0.src == nil } && rewritten.dirs.allSatisfy { $0.src == nil })
        let kept = try await client.stage(plan: rewritten.plan, files: rewritten.files, dirs: rewritten.dirs)
        #expect(kept.written == 0)
        #expect(kept.verified)
        contents = try await client.info()
        #expect(contents.plan == rewritten.plan)
        #expect(contents.inbox.contains { $0.name == package.inboxName } && contents.inbox.contains { $0.name == "system-v9.9.9" })
        // A kept file that is not what the plan says is refused, and nothing changes.
        let zeros = String(repeating: "0", count: 64)
        var wrong = try #require(rewritten.plan)
        wrong.changes = wrong.changes.map { change in
            var change = change
            if change.op == "install" { change.sha256 = zeros }
            return change
        }
        do {
            _ = try await client.stage(plan: wrong, files: [CardStageFile(name: package.inboxName, src: nil, size: package.size, sha256: zeros)], dirs: rewritten.dirs)
            Issue.record("kept a file with another checksum")
        } catch let error as CardToolError {
            #expect(error.code == "checksum")
        }
        #expect(try await client.info().plan == rewritten.plan)
        // No plan removes it and every file.
        _ = try await client.stage(plan: nil, files: [], dirs: [])
        contents = try await client.info()
        #expect(contents.plan == nil)
        #expect(!contents.inbox.contains { $0.name == package.inboxName || $0.name == "system-v9.9.9" })

        // Files: list, copy in (a name taken gets " (2)"), copy out, delete.
        let home = contents.profiles[0].home
        #expect(try await client.list(home).map(\.name) == ["music"])
        let song = directory.appendingPathComponent("晴天.txt")
        try Data("new".utf8).write(to: song)
        let put = try await client.put(song, into: "\(home)/music")
        #expect(put.files == 1)
        // a.txt beside A.txt: ext4 tells them apart, so it keeps its name. (This Mac's
        // disk does not, so it comes from another folder.)
        let lower = directory.appendingPathComponent("lower")
        try FileManager.default.createDirectory(at: lower, withIntermediateDirectories: false)
        try Data("a\n".utf8).write(to: lower.appendingPathComponent("a.txt"))
        _ = try await client.put(lower.appendingPathComponent("a.txt"), into: "\(home)/music")
        let names = try await client.list("\(home)/music").map(\.name).sorted()
        #expect(names == ["A.txt", "a.txt", "晴天 (2).txt", "晴天.txt"].sorted())
        let out = directory.appendingPathComponent("out")
        let got = try await client.get("\(home)/music", to: out)
        #expect(got.files == 4)
        // a.txt and A.txt differ only in case: both come out, one as " (2)".
        let exported = try FileManager.default.contentsOfDirectory(atPath: out.path)
        #expect(exported.count == 4)
        #expect(exported.contains { $0 == "a (2).txt" || $0 == "A (2).txt" })
        try await client.remove("\(home)/music/晴天 (2).txt")
        #expect(try await client.list("\(home)/music").count == 3)
        await #expect(throws: CardToolError.self) { try await client.list("device") }
        await #expect(throws: CardToolError.self) { try await client.remove(home) }
        await #expect(throws: CardToolError.self) { try await client.list("\(home)/../../../device") }

        let closed = try await client.close()
        #expect(closed.check?.ok == true)
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
    }

    @Test("End to end: refuses to stage more than fits")
    func refusesToStageMoreThanFits() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory, dataBytes: 16 << 20)
        let tool = try #require(CardToolEndToEnd.tool)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .path(disk.path), offset: CardToolEndToEnd.dataStart))
        let big = directory.appendingPathComponent("big.gzl")
        try Data(count: 32 << 20).write(to: big)
        let file = CardStageFile(name: "io.gizlet.big-1.0.0-aarch64-unknown-linux-gnu-lite.gzl", src: big.path, size: 32 << 20, sha256: try GizletCore.sha256(of: big))
        let plan = InboxPlan(id: InboxPlan.newID(), from: "test", created: InboxPlan.timestamp(Date()), changes: [
            PlanChange(op: "install", id: "io.gizlet.big", kind: "app", file: file.name, version: "1.0.0", size: file.size, sha256: file.sha256),
        ])
        do {
            _ = try await client.stage(plan: plan, files: [file], dirs: [])
            Issue.record("staged more than fits")
        } catch let error as CardToolError {
            #expect(error.code == "no_space")
            #expect((error.needed ?? 0) > (error.free ?? 0))
        }
        #expect(try await client.info().plan == nil)
        _ = try await client.close()
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
    }

    /// Contract §6: apps go onto the card as the handheld's own installer puts
    /// them there, with their Store origin and their star; an update replaces
    /// the version installed; refusals change nothing; uninstalling keeps saves.
    @Test("End to end: installs, updates and uninstalls apps on the card")
    func installsAppsDirectly() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory)
        let tool = try #require(CardToolEndToEnd.tool)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .path(disk.path), offset: CardToolEndToEnd.dataStart))
        _ = try await client.open()
        let store = StoreReference(repo: "github.com/gizlet/live", repositoryID: 901234567, channel: .stable)
        func request(_ package: HandheldPackage, origin: StoreReference?, favorite: Bool) -> CardInstallRequest {
            CardInstallRequest(source: .host(package.url), size: package.size, sha256: package.sha256, id: package.manifest.id, origin: origin, favorite: favorite)
        }

        let v1 = try HandheldPackage.inspect(try write(handheldPackage(version: "0.9.1"), to: directory, name: "live-0.9.1.gzl"), for: .r36)
        let installed = try await client.install(request(v1, origin: store, favorite: true))
        #expect(installed.id == "io.gizlet.live" && installed.version == "0.9.1")
        #expect(installed.replaced == nil)
        #expect(installed.starred)
        var contents = try await client.info()
        #expect(contents.bootProfile == CardToolEndToEnd.profile)
        let live = try #require(contents.package("io.gizlet.live"))
        #expect(live.kind == .app && live.version == "0.9.1")
        // What this Mac counts for the space an install needs is never less than what it takes.
        let bytes = try #require(live.bytes)
        #expect(bytes > 0)
        #expect(bytes <= v1.unpackedBytes)
        let origin = try #require(contents.origins["io.gizlet.live"])
        #expect(origin.repo == store.repo && origin.repositoryID == store.repositoryID && origin.version == "0.9.1" && origin.channel == .stable)

        // An update replaces the version installed.
        let v2 = try HandheldPackage.inspect(try write(handheldPackage(version: "0.9.2"), to: directory, name: "live-0.9.2.gzl"), for: .r36)
        let updated = try await client.install(request(v2, origin: store, favorite: false))
        #expect(updated.replaced == "0.9.1")
        contents = try await client.info()
        #expect(contents.package("io.gizlet.live")?.version == "0.9.2")
        #expect(contents.origins["io.gizlet.live"]?.version == "0.9.2")

        // Another repository's package for the ID replaces it, and its origin the recorded one.
        let elsewhere = StoreReference(repo: "github.com/someone/live", repositoryID: 5, channel: .stable)
        _ = try await client.install(request(v2, origin: elsewhere, favorite: false))
        contents = try await client.info()
        #expect(contents.origins["io.gizlet.live"]?.repo == "github.com/someone/live")
        #expect(contents.origins["io.gizlet.live"]?.repositoryID == 5)
        _ = try await client.install(request(v2, origin: store, favorite: false))
        #expect(try await client.info().origins["io.gizlet.live"]?.repo == store.repo)
        // Refused before anything is written: another target.
        let x86 = try write(handheldPackage(id: "io.gizlet.x86", target: "x86_64-unknown-linux-gnu"), to: directory, name: "x86.gzl")
        do {
            _ = try await client.install(CardInstallRequest(source: .host(x86), size: UInt64(try Data(contentsOf: x86).count), sha256: try GizletCore.sha256(of: x86),
                                                            id: "io.gizlet.x86", origin: nil, favorite: false))
            Issue.record("installed an app for another target")
        } catch let error as CardToolError {
            #expect(error.code == "target")
        }
        // A package that is not what its size and SHA-256 say.
        do {
            _ = try await client.install(CardInstallRequest(source: .host(v2.url), size: v2.size, sha256: String(repeating: "0", count: 64),
                                                            id: "io.gizlet.live", origin: store, favorite: false))
            Issue.record("installed a package with another checksum")
        } catch let error as CardToolError {
            #expect(error.code == "checksum")
        }
        contents = try await client.info()
        #expect(contents.package("io.gizlet.live")?.version == "0.9.2")
        #expect(contents.package("io.gizlet.x86") == nil)

        // A write by an earlier version left an uninstall and an install in the inbox. This
        // version does them as Write Changes does, from the inbox, keeping each in the plan
        // until it is made: a write that stops part-way leaves the rest for the handheld.
        let other = try HandheldPackage.inspect(try write(handheldPackage(id: "io.gizlet.other", version: "1.0.0"), to: directory, name: "other.gzl"), for: .r36)
        let local = StagedPackage(id: "io.gizlet.other", version: "1.0.0", kind: .app, file: other.inboxName, size: other.size, sha256: other.sha256,
                                  unpackedBytes: other.unpackedBytes, source: other.url, store: nil, favorite: false)
        let earlier = try CardPlan.build([.uninstall(id: "io.gizlet.hello", kind: .app), .install(local)], id: InboxPlan.newID(), from: "Gizlet for macOS 0.2.4", created: Date())
        _ = try await client.stage(plan: earlier.plan, files: earlier.files, dirs: earlier.dirs)
        contents = try await client.info()
        let onCard = CardPlan.pending(on: contents)
        let write = CardWrite.make(onCard, onCard: onCard, cardPlan: contents.plan)
        #expect(write.inbox.isEmpty)
        #expect(write.carried.map(\.key) == ["io.gizlet.hello", "io.gizlet.other"])
        #expect(write.uninstalls == ["io.gizlet.hello"])
        #expect(write.installs.map(\.source) == [nil])
        // The card's plan is already what the first stage would write: the inbox stays as it is.
        #expect(try write.firstStage(id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date()) == nil)
        for id in write.uninstalls { #expect(try await client.uninstall(id).removed) }
        // Stopped here, the plan keeps only the install, and its package stays.
        let stopped = try #require(try write.lastStage(made: ["io.gizlet.hello"], current: contents.plan?.changes,
                                                       id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date()))
        _ = try await client.stage(plan: stopped.plan, files: stopped.files, dirs: stopped.dirs)
        contents = try await client.info()
        #expect(contents.plan?.changes.map(\.op) == ["install"])
        #expect(contents.inbox.contains { $0.name == other.inboxName })
        let rest = CardWrite.make(CardPlan.pending(on: contents), onCard: CardPlan.pending(on: contents), cardPlan: contents.plan)
        #expect(rest.carried.map(\.key) == ["io.gizlet.other"] && rest.uninstalls.isEmpty)
        for package in rest.installs {
            let done = try await client.install(CardInstallRequest(source: .inbox(package.file), size: package.size, sha256: package.sha256,
                                                                   id: package.id, origin: package.store, favorite: package.favorite))
            #expect(done.version == "1.0.0" && !done.starred)
        }
        let last = try #require(try rest.lastStage(made: ["io.gizlet.other"], current: contents.plan?.changes,
                                                   id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date()))
        #expect(last.plan == nil)
        _ = try await client.stage(plan: last.plan, files: last.files, dirs: last.dirs)
        contents = try await client.info()
        #expect(contents.plan == nil)
        #expect(!contents.inbox.contains { $0.name == other.inboxName })
        #expect(contents.packages.map(\.id).sorted() == ["io.gizlet.live", "io.gizlet.other"])
        // A local file has no origin.
        #expect(contents.origins["io.gizlet.other"] == nil)
        #expect(try await client.uninstall("io.gizlet.hello").removed == false)

        let closed = try await client.close()
        #expect(closed.check?.ok == true)
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
        // As the handheld finds the card: the star for its Home, the origins, no install cut short, the saves kept.
        let stars = try #require(try CardToolEndToEnd.read("profiles/\(CardToolEndToEnd.profile)/launcher/inbox-stars", from: disk, in: directory))
        #expect(stars.split(whereSeparator: \.isNewline).map(String.init) == ["io.gizlet.live"])
        let origins = try #require(try CardToolEndToEnd.read("device/store/origins.json", from: disk, in: directory))
        let recorded = try #require(try JSONSerialization.jsonObject(with: Data(origins.utf8)) as? [String: [String: Any]])
        #expect(recorded["io.gizlet.live"]?["repository_id"] as? Int == 901234567)
        #expect(recorded["io.gizlet.live"]?["tag"] as? String == "v0.9.2")
        #expect(try CardToolEndToEnd.read("device/store/pending.json", from: disk, in: directory) == nil)
        #expect(try CardToolEndToEnd.read("profiles/\(CardToolEndToEnd.profile)/apps/io.gizlet.hello/save.dat", from: disk, in: directory) == "level 3\n")
        #expect(try CardToolEndToEnd.read("device/packages/apps/io.gizlet.hello/manifest.json", from: disk, in: directory) == nil)
    }

    /// Contract §6 amendment: the stage after the apps keeps what the first one copied,
    /// with no `src`, so it succeeds with the source gone from this Mac.
    @Test("End to end: the stage after the apps copies nothing again")
    func laterStagesKeepWhatTheFirstCopied() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory)
        let tool = try #require(CardToolEndToEnd.tool)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .path(disk.path), offset: CardToolEndToEnd.dataStart))
        _ = try await client.open()
        func staged(_ package: HandheldPackage, kind: PackageKind) -> StagedPackage {
            StagedPackage(id: package.manifest.id, version: package.manifest.version, kind: kind, file: package.inboxName, size: package.size,
                          sha256: package.sha256, unpackedBytes: package.unpackedBytes, source: package.url, store: nil, favorite: false)
        }
        // An earlier version left an app install in the inbox; this write adds a service from this Mac.
        let app = try HandheldPackage.inspect(try write(handheldPackage(id: "io.gizlet.app", version: "1.0.0"), to: directory, name: "app.gzl"), for: .r36)
        let earlier = try CardPlan.build([.install(staged(app, kind: .app))], id: InboxPlan.newID(), from: "Gizlet for macOS 0.2.4", created: Date())
        _ = try await client.stage(plan: earlier.plan, files: earlier.files, dirs: earlier.dirs)
        var contents = try await client.info()
        let onCard = CardPlan.pending(on: contents)
        let serviceURL = try write(handheldPackage(id: "io.gizlet.svc", version: "2.0.0", kind: "service"), to: directory, name: "svc.gzl")
        let service = try HandheldPackage.inspect(serviceURL, for: .r36)
        let cardWrite = CardWrite.make(onCard + [.install(staged(service, kind: .service))], onCard: onCard, cardPlan: contents.plan)
        let first = try #require(try cardWrite.firstStage(id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date()))
        #expect(first.files.map { $0.src != nil } == [false, true])
        _ = try await client.stage(plan: first.plan, files: first.files, dirs: first.dirs)

        // The service's package leaves this Mac while the app goes in.
        try FileManager.default.removeItem(at: serviceURL)
        for package in cardWrite.installs {
            _ = try await client.install(CardInstallRequest(source: .inbox(package.file), size: package.size, sha256: package.sha256,
                                                            id: package.id, origin: nil, favorite: false))
        }
        let last = try #require(try cardWrite.lastStage(made: ["io.gizlet.app"], current: first.plan?.changes,
                                                        id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date()))
        #expect(last.files.map(\.name) == [service.inboxName] && last.files.allSatisfy { $0.src == nil })
        // Copied again from this Mac, as the first stage named it, it would fail now.
        do {
            _ = try await client.stage(plan: last.plan, files: last.files.map { CardStageFile(name: $0.name, src: serviceURL.path, size: $0.size, sha256: $0.sha256) },
                                       dirs: last.dirs)
            Issue.record("staged a file whose source is gone")
        } catch is CardToolError {}
        _ = try await client.stage(plan: last.plan, files: last.files, dirs: last.dirs)
        contents = try await client.info()
        #expect(contents.plan?.changes.map(\.id) == ["io.gizlet.svc"])
        #expect(contents.inbox.map(\.name).filter { $0.hasSuffix(".gzl") } == [service.inboxName])
        #expect(contents.package("io.gizlet.app")?.version == "1.0.0")
        let closed = try await client.close()
        #expect(closed.check?.ok == true)
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
    }

    /// A new card has no profile yet: an app's star waits in `device/inbox-stars` for the first one.
    @Test("End to end: a new card keeps the stars for its first profile")
    func starsAnAppOnANewCard() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory, withProfile: false)
        let tool = try #require(CardToolEndToEnd.tool)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .path(disk.path), offset: CardToolEndToEnd.dataStart))
        #expect(try await client.info().bootProfile == nil)
        let live = try HandheldPackage.inspect(try write(handheldPackage(), to: directory, name: "live.gzl"), for: .r36)
        let installed = try await client.install(CardInstallRequest(source: .host(live.url), size: live.size, sha256: live.sha256, id: "io.gizlet.live",
                                                                    origin: StoreReference(repo: "github.com/gizlet/live", repositoryID: 9, channel: .dev), favorite: true))
        #expect(installed.starred)
        _ = try await client.close()
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
        let stars = try #require(try CardToolEndToEnd.read("device/inbox-stars", from: disk, in: directory))
        #expect(stars.split(whereSeparator: \.isNewline).map(String.init) == ["io.gizlet.live"])
    }

    /// As a new card is: the image's 128 MiB data filesystem (one block group) grown over a larger card.
    @Test("End to end: grows the data partition to the end of the card")
    func growsTheDataPartitionToTheEndOfTheCard() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory, dataBytes: 128 << 20, diskBytes: 512 << 20)
        let tool = try #require(CardToolEndToEnd.tool)
        // What Erase and Write expects to be free, worked out before the card is written.
        let estimate = try #require(try CardGrowth.freeBytes(image: disk, diskBytes: 512 << 20))
        let fd = open(disk.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        let grown = try CardToolProcess.run(tool: tool, device: .descriptor(fd), command: ["grow"], as: CardGrowResult.self)
        #expect(grown.grown)
        let layout = try CardLayout.read { try readBytes(fd, at: $0, count: $1) }
        #expect(layout.dataStart + layout.dataBytes == 512 << 20)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .descriptor(fd), offset: layout.dataStart))
        let free = try await client.open().freeBytes
        #expect(free > 256 << 20)
        // The estimate is low, but not by much.
        #expect(estimate <= free)
        #expect(estimate >= free * 95 / 100)
        _ = try await client.close()
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
    }

    @Test("End to end: installs Schema 3 runtime and dependent app and GC cleans up on uninstall")
    func installsSchemaThreeRuntimeAndGCsOnUninstall() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory)
        let tool = try #require(CardToolEndToEnd.tool)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .path(disk.path), offset: CardToolEndToEnd.dataStart))
        _ = try await client.open()

        let rtManifest = """
            {"schema": 3, "kind": "runtime", "id": "io.gizlet.rt.love2d", "name": "Love2D", "version": "11.5.0",
             "target": "aarch64-unknown-linux-gnu", "tier": "lite", "rootfs": "runtime.sqfs"}
            """
        let rtURL = try write(makePackage(manifest: rtManifest, files: [ZipFile(name: "runtime.sqfs", data: Data("hsqs".utf8))]),
                              to: directory, name: "rt.gzl")
        let rtPkg = try HandheldPackage.inspect(rtURL, for: .r36)
        let rtOrigin = StoreReference(repo: "gizlet.io/idy/love2d", repositoryID: nil, channel: .stable)
        let rtInstalled = try await client.install(CardInstallRequest(
            source: .host(rtPkg.url), size: rtPkg.size, sha256: rtPkg.sha256,
            id: rtPkg.manifest.id, origin: rtOrigin, favorite: false
        ))
        #expect(rtInstalled.id == "io.gizlet.rt.love2d")

        let appManifest = """
            {"schema": 3, "kind": "app", "id": "io.gizlet.loveapp", "name": "Love App", "version": "1.0.0",
             "target": "aarch64-unknown-linux-gnu", "tier": "lite", "runner": "io.gizlet.rt.love2d",
             "payload": "package.sqfs", "mount_names": ["assets"]}
            """
        let appURL = try write(makePackage(manifest: appManifest, files: [ZipFile(name: "package.sqfs", data: Data("hsqs".utf8))]),
                               to: directory, name: "loveapp.gzl")
        let appPkg = try HandheldPackage.inspect(appURL, for: .r36)
        _ = try await client.install(CardInstallRequest(
            source: .host(appPkg.url), size: appPkg.size, sha256: appPkg.sha256,
            id: appPkg.manifest.id, origin: StoreReference(repo: "gizlet.io/idy/loveapp", repositoryID: nil, channel: .dev), favorite: true
        ))

        var contents = try await client.info()
        #expect(contents.userPackages.map(\.id).contains("io.gizlet.loveapp"))
        #expect(!contents.userPackages.map(\.id).contains("io.gizlet.rt.love2d"))
        let rtInfo = try #require(contents.runtimePackages.first { $0.id == "io.gizlet.rt.love2d" })
        #expect(rtInfo.dependents == ["io.gizlet.loveapp"])
        #expect(contents.origin(for: "io.gizlet.rt.love2d")?.repo == "gizlet.io/idy/love2d")
        #expect(contents.origin(for: "io.gizlet.rt.love2d")?.repositoryID == nil)

        // While referenced by the app, manual uninstall of runtime is refused.
        await #expect(throws: CardToolError.self) {
            _ = try await client.uninstall("io.gizlet.rt.love2d", kind: .runtime)
        }

        // Uninstalling the dependent app automatically collects the unused runtime.
        let uninstalled = try await client.uninstall("io.gizlet.loveapp", kind: .app)
        #expect(uninstalled.removed)
        #expect(uninstalled.gcRuntimes == ["io.gizlet.rt.love2d"])
        contents = try await client.info()
        #expect(contents.runtimePackages.isEmpty)
        _ = try await client.close()
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
    }

    @Test("End to end: installs Schema 4 split app, reuses assets on code update, and rejects stale reuse")
    func installsSchemaFourSplitAppAndReusesAssets() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory)
        let tool = try #require(CardToolEndToEnd.tool)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .path(disk.path), offset: CardToolEndToEnd.dataStart))
        _ = try await client.open()

        let commonV1 = makeAssetPack(id: "io.gizlet.split", name: "common", mount: "assets",
                                     files: [ZipFile(name: "bg.png", data: Data("png-v1".utf8))])
        let assetV1 = manifestAsset(for: commonV1, name: "common", mount: "assets")
        let commonV1URL = try write(commonV1, to: directory, name: "io.gizlet.split-assets-common-v1.gzla")

        let codeV1 = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.split", name: "Split Game", version: "1.0.0",
                                        target: "aarch64-unknown-linux-gnu", entry: "bin/game", assets: [assetV1]),
            files: [ZipFile(name: "bin/game", data: Data("#!/bin/sh\necho v1\n".utf8), mode: 0o100755)]
        )
        let codeV1URL = try write(codeV1, to: directory, name: "split-1.0.0.gzl")
        let inspectedV1 = try HandheldPackage.inspect(codeV1URL, for: .r36)
        let origin = StoreReference(repo: "gizlet.io/alice/split", repositoryID: nil, channel: .dev)

        // 1. Fresh install with host `.gzla` archive.
        let r1 = try await client.install(CardInstallRequest(
            source: .host(inspectedV1.url), size: inspectedV1.size, sha256: inspectedV1.sha256,
            id: "io.gizlet.split", origin: origin, favorite: true,
            assets: [CardInstallAsset(name: "common", mount: "assets", size: assetV1.size!, sha256: assetV1.sha256!,
                                      source: .host(commonV1URL), reuse: false)]
        ))
        #expect(r1.id == "io.gizlet.split" && r1.version == "1.0.0")

        var contents = try await client.info()
        let installedV1 = try #require(contents.package("io.gizlet.split"))
        #expect(installedV1.manifest?.assets == [assetV1])
        #expect(contents.origin(for: "io.gizlet.split")?.assets == [assetV1])

        // 2. Code-only update (1.0.0 -> 1.1.0) reuses the on-card asset (0 B `.gzla` transfer!).
        let codeV2 = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.split", name: "Split Game", version: "1.1.0",
                                        target: "aarch64-unknown-linux-gnu", entry: "bin/game", assets: [assetV1]),
            files: [ZipFile(name: "bin/game", data: Data("#!/bin/sh\necho v2\n".utf8), mode: 0o100755)]
        )
        let codeV2URL = try write(codeV2, to: directory, name: "split-1.1.0.gzl")
        let inspectedV2 = try HandheldPackage.inspect(codeV2URL, for: .r36)
        let r2 = try await client.install(CardInstallRequest(
            source: .host(inspectedV2.url), size: inspectedV2.size, sha256: inspectedV2.sha256,
            id: "io.gizlet.split", origin: origin, favorite: false,
            assets: [CardInstallAsset(name: "common", mount: "assets", size: assetV1.size!, sha256: assetV1.sha256!,
                                      source: nil, reuse: true)]
        ))
        #expect(r2.version == "1.1.0" && r2.replaced == "1.0.0")

        // 3. Passing `reuse: true` when the new manifest demands a different asset hash returns `reuse_invalid`;
        //    retrying with the new `.gzla` succeeds cleanly.
        let commonV2 = makeAssetPack(id: "io.gizlet.split", name: "common", mount: "assets",
                                     files: [ZipFile(name: "bg.png", data: Data("png-v2".utf8))])
        let assetV2 = manifestAsset(for: commonV2, name: "common", mount: "assets")
        let commonV2URL = try write(commonV2, to: directory, name: "io.gizlet.split-assets-common-v2.gzla")
        let codeV3 = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.split", name: "Split Game", version: "1.2.0",
                                        target: "aarch64-unknown-linux-gnu", entry: "bin/game", assets: [assetV2]),
            files: [ZipFile(name: "bin/game", data: Data("#!/bin/sh\necho v3\n".utf8), mode: 0o100755)]
        )
        let codeV3URL = try write(codeV3, to: directory, name: "split-1.2.0.gzl")
        let inspectedV3 = try HandheldPackage.inspect(codeV3URL, for: .r36)
        do {
            _ = try await client.install(CardInstallRequest(
                source: .host(inspectedV3.url), size: inspectedV3.size, sha256: inspectedV3.sha256,
                id: "io.gizlet.split", origin: origin, favorite: false,
                assets: [CardInstallAsset(name: "common", mount: "assets", size: assetV2.size!, sha256: assetV2.sha256!,
                                          source: nil, reuse: true)]
            ))
            Issue.record("expected reuse_invalid from gizlet-card")
        } catch let error as CardToolError {
            #expect(error.code == "reuse_invalid")
        }

        let r3 = try await client.install(CardInstallRequest(
            source: .host(inspectedV3.url), size: inspectedV3.size, sha256: inspectedV3.sha256,
            id: "io.gizlet.split", origin: origin, favorite: false,
            assets: [CardInstallAsset(name: "common", mount: "assets", size: assetV2.size!, sha256: assetV2.sha256!,
                                      source: .host(commonV2URL), reuse: false)]
        ))
        #expect(r3.version == "1.2.0" && r3.replaced == "1.1.0")
        contents = try await client.info()
        #expect(contents.package("io.gizlet.split")?.manifest?.assets == [assetV2])
        #expect(contents.origin(for: "io.gizlet.split")?.assets == [assetV2])
        _ = try await client.close()

        // Verify on-disk layout & filesystem cleanliness.
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
        #expect(try CardToolEndToEnd.read("device/packages/apps/io.gizlet.split/assets/bg.png", from: disk, in: directory) == "png-v2")
        let archivedSums = try #require(try CardToolEndToEnd.read("device/packages/apps/io.gizlet.split/.gizlet/assets/common.CHECKSUMS", from: disk, in: directory))
        #expect(archivedSums.contains("bg.png") && archivedSums.contains("asset.json"))
    }

    @Test("End to end (gizlet-card 0.6.0 / v0.5.0 fallback): Schema 5 install, asset_add/asset_remove, and Inbox v3")
    func schemaFiveInstallAssetAddRemoveAndInboxV3OnRealCard() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory)
        let tool = try #require(CardToolEndToEnd.tool)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .path(disk.path), offset: CardToolEndToEnd.dataStart))
        _ = try await client.open()

        let basePack = makeAssetPack(id: "io.gizlet.s5card", name: "base", mount: "assets/base",
                                     files: [ZipFile(name: "core.bin", data: Data("core".utf8))])
        let voicePack = makeAssetPack(id: "io.gizlet.s5card", name: "voice", mount: "assets/voice",
                                      files: [ZipFile(name: "jp.ogg", data: Data("jp-voice".utf8))])
        let baseURL = try write(basePack, to: directory, name: "io.gizlet.s5card-assets-base.gzla")
        let voiceURL = try write(voicePack, to: directory, name: "io.gizlet.s5card-assets-voice.gzla")

        let baseSlot = ManifestAsset(name: "base", mount: "assets/base", kind: .dir, download: true, required: true,
                                     size: UInt64(basePack.count), sha256: sha256(of: basePack))
        let voiceSlot = ManifestAsset(name: "voice", mount: "assets/voice", kind: .dir, download: true, required: false,
                                      title: "Japanese Voice", size: UInt64(voicePack.count), sha256: sha256(of: voicePack))
        let localSlot = ManifestAsset(name: "steam", mount: "assets/steam", kind: .dir, download: false, required: false,
                                      title: "Steam Files")

        // When running against pinned gizlet-card v0.5.0 (before v0.6.0 is tagged & pinned in CI),
        // verify our graceful upgrade-required fallback against the real v0.5.0 binary!
        guard CardToolEndToEnd.supportsSchemaFive else {
            do {
                _ = try await client.assetAdd(CardAssetAddRequest(
                    app: "io.gizlet.hello", name: "voice", mount: "assets/voice",
                    size: voiceSlot.size!, sha256: voiceSlot.sha256!, source: .host(voiceURL)
                ))
                Issue.record("expected card_tool_upgrade_required on gizlet-card < 0.6.0")
            } catch let error as CardToolError {
                #expect(error.code == "card_tool_upgrade_required")
            }
            do {
                _ = try await client.assetRemove(app: "io.gizlet.hello", name: "voice")
                Issue.record("expected card_tool_upgrade_required on gizlet-card < 0.6.0")
            } catch let error as CardToolError {
                #expect(error.code == "card_tool_upgrade_required")
            }
            let closed = try await client.close()
            #expect(closed.check?.ok == true)
            #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
            return
        }

        let codeBytes = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.s5card", name: "Schema 5 Card Game", version: "1.0.0",
                                        target: "aarch64-unknown-linux-gnu", entry: "bin/game",
                                        assets: [baseSlot, voiceSlot, localSlot]),
            files: [ZipFile(name: "bin/game", data: Data("#!/bin/sh\necho s5\n".utf8), mode: 0o100755)]
        )
        let codeURL = try write(codeBytes, to: directory, name: "s5card-1.0.0.gzl")
        let inspected = try HandheldPackage.inspect(codeURL, for: .r36)
        let origin = StoreReference(repo: "gizlet.io/alice/s5card", repositoryID: nil, channel: .stable)

        // 1. Install Schema 5 app passing ONLY the required hosted slot (`base`); optional `voice` and `download=false` `steam` are omitted.
        let r1 = try await client.install(CardInstallRequest(
            source: .host(inspected.url), size: inspected.size, sha256: inspected.sha256,
            id: "io.gizlet.s5card", origin: origin, favorite: false,
            assets: [CardInstallAsset(name: "base", mount: "assets/base", size: baseSlot.size!, sha256: baseSlot.sha256!,
                                      source: .host(baseURL), reuse: false)]
        ))
        #expect(r1.id == "io.gizlet.s5card" && r1.version == "1.0.0")
        var contents = try await client.info()
        #expect(contents.package("io.gizlet.s5card")?.installedAssets == ["base"])

        // 2. Add optional DLC `voice` via v0.6.0 `asset_add`.
        let added = try await client.assetAdd(CardAssetAddRequest(
            app: "io.gizlet.s5card", name: "voice", mount: "assets/voice",
            size: voiceSlot.size!, sha256: voiceSlot.sha256!, source: .host(voiceURL)
        ))
        #expect(added.id == "io.gizlet.s5card" && added.name == "voice" && added.files >= 2)
        contents = try await client.info()
        #expect(contents.package("io.gizlet.s5card")?.installedAssets == ["base", "voice"])

        // 3. Attempting to remove required `base` slot returns `asset_required`.
        do {
            _ = try await client.assetRemove(app: "io.gizlet.s5card", name: "base")
            Issue.record("expected asset_required for required slot")
        } catch let error as CardToolError {
            #expect(error.code == "asset_required")
        }

        // 4. Removing optional `voice` slot succeeds and updates `installed_assets`.
        let removed = try await client.assetRemove(app: "io.gizlet.s5card", name: "voice")
        #expect(removed.removed)
        contents = try await client.info()
        #expect(contents.package("io.gizlet.s5card")?.installedAssets == ["base"])

        // 5. Stage Inbox v3 plan with `asset_add` and `asset_remove` changes (distinct slot keys).
        let stagedVoice = StagedAsset(name: "voice", mount: "assets/voice", file: "io.gizlet.s5card-assets-voice.gzla",
                                      size: voiceSlot.size!, sha256: voiceSlot.sha256!, unpackedBytes: 4096,
                                      source: voiceURL, reuse: false)
        let built = try CardPlan.build([
            .assetAdd(appID: "io.gizlet.s5card", asset: stagedVoice),
            .assetRemove(appID: "io.gizlet.s5card", name: "music"),
        ], id: InboxPlan.newID(), from: "Gizlet for macOS test", created: Date())
        let plan = try #require(built.plan)
        #expect(plan.schema == InboxPlan.assetSlotsSchema)
        _ = try await client.stage(plan: plan, files: built.files, dirs: built.dirs)
        contents = try await client.info()
        #expect(contents.plan?.schema == 3)
        #expect(contents.plan?.changes.map(\.op) == ["asset_add", "asset_remove"])

        let closed = try await client.close()
        #expect(closed.check?.ok == true)
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
        #expect(try CardToolEndToEnd.read("device/packages/apps/io.gizlet.s5card/assets/base/core.bin", from: disk, in: directory) == "core")
        #expect(try CardToolEndToEnd.read("device/packages/apps/io.gizlet.s5card/assets/voice/jp.ogg", from: disk, in: directory) == nil)
    }
}
