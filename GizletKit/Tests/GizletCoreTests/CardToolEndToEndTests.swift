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

    static let dataStart: UInt64 = 4 << 20
    static let profile = "0123456789abcdef"

    /// A disk image: the Gizlet OS MBR, and partition 3 an ext4 filesystem made
    /// from a folder with an installed app, an origins file and a profile with a home folder.
    static func makeCard(in directory: URL, dataBytes: UInt64 = 64 << 20, diskBytes: UInt64? = nil) throws -> URL {
        let root = directory.appendingPathComponent("root")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("device/packages/apps/io.gizlet.hello"), withIntermediateDirectories: true)
        try Data(#"{"schema": 1, "id": "io.gizlet.hello", "name": "hello", "version": "0.1.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "hello"}"#.utf8)
            .write(to: root.appendingPathComponent("device/packages/apps/io.gizlet.hello/manifest.json"))
        try fm.createDirectory(at: root.appendingPathComponent("device/store"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: root.appendingPathComponent("device/store/origins.json"))
        let home = root.appendingPathComponent("profiles/\(profile)/home/music")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("name = 小明\ncreated = 1796000000\n".utf8).write(to: root.appendingPathComponent("profiles/\(profile)/profile.ini"))
        try Data("la la la\n".utf8).write(to: home.appendingPathComponent("晴天.txt"))
        try Data("A\n".utf8).write(to: home.appendingPathComponent("A.txt"))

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

    /// `e2fsck -fn` on the image's data partition, when e2fsck is there; true when it is clean.
    static func fsckClean(_ disk: URL, in directory: URL) throws -> Bool {
        guard let e2fsck = e2fsprogs("e2fsck") else { return true }
        let handle = try FileHandle(forReadingFrom: disk)
        defer { try? handle.close() }
        let mbr = try handle.read(upToCount: 512) ?? Data()
        let layout = try CardLayout.parse(mbr: mbr)
        try handle.seek(toOffset: layout.dataStart)
        let copy = directory.appendingPathComponent("check.img")
        try (try handle.read(upToCount: Int(layout.dataBytes)) ?? Data()).write(to: copy)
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

@Suite(.enabled(if: CardToolEndToEnd.available, "needs gizlet-card and mke2fs"), .serialized)
struct CardToolEndToEndTests {
    @Test func managesAppsAndFilesOnACardImage() async throws {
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
        // Writing the same plan again, with its file, keeps the file; no plan removes it and the file.
        _ = try await client.stage(plan: stage.plan, files: stage.files, dirs: stage.dirs)
        #expect(try await client.info().inbox.contains { $0.name == package.inboxName })
        _ = try await client.stage(plan: nil, files: [], dirs: [])
        contents = try await client.info()
        #expect(contents.plan == nil)
        #expect(!contents.inbox.contains { $0.name == package.inboxName })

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

    @Test func refusesToStageMoreThanFits() async throws {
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

    /// As a new card is: the image's 128 MiB data filesystem (one block group) grown over a larger card.
    @Test func growsTheDataPartitionToTheEndOfTheCard() async throws {
        let directory = try temporaryDirectory()
        let disk = try CardToolEndToEnd.makeCard(in: directory, dataBytes: 128 << 20, diskBytes: 512 << 20)
        let tool = try #require(CardToolEndToEnd.tool)
        let fd = open(disk.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        let grown = try CardToolProcess.run(tool: tool, device: .descriptor(fd), command: ["grow"], as: CardGrowResult.self)
        #expect(grown.grown)
        let layout = try CardLayout.read { try readBytes(fd, at: $0, count: $1) }
        #expect(layout.dataStart + layout.dataBytes == 512 << 20)
        let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .descriptor(fd), offset: layout.dataStart))
        #expect(try await client.open().freeBytes > 256 << 20)
        _ = try await client.close()
        #expect(try CardToolEndToEnd.fsckClean(disk, in: directory))
    }
}
