import CryptoKit
import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing
import zlib

/// A card as `gizlet-card serve` 0.2.0 keeps it (contract §6), in memory:
/// installed packages with their origins, the inbox with its plan, profiles.
/// It answers `open`, `info`, `check`, `stage`, `install`, `uninstall` and `close`.
final class FakeCard: CardToolTransport, @unchecked Sendable {
    struct Installed {
        var version: String
        var name: String
        var kind = "app"
        var bytes: UInt64 = 40960
        var assets: [[String: Any]]? = nil
        var installedAssets: [String]? = nil
        var schema: Int? = nil
    }

    private let lock = NSLock()
    private var lines: [Data] = []
    private let ready = DispatchSemaphore(value: 0)

    var free: UInt64 = 1 << 30
    var packages: [String: Installed] = [:]
    var origins: [String: [String: Any]] = [:]
    var plan: [String: Any]?
    var inbox: [String: UInt64] = [:]
    var profiles: [[String: String]] = [["id": "0123456789abcdef", "name": "小明"]]
    var bootProfile: String? = "0123456789abcdef"
    /// The version each package holds, by SHA-256, as its manifest says.
    var versions: [String: String] = [:]
    /// Installs that are refused, by ID, with the error code.
    var failing: [String: String] = [:]
    /// Installs whose first `reuse: true` attempt fails with `reuse_invalid`.
    var failReuseOnce: Set<String> = []
    /// What `check` finds; false gives a problem.
    var checkOK = true
    /// `device/info.json` as `info` returns it.
    var deviceInfo: [String: Any] = ["schema": 1, "targets": ["aarch64-unknown-linux-gnu", "aarch64-unknown-linux-musl"], "tier": "lite", "base": "v0.5.1", "inbox": 1]

    /// Where the next `stage` fails, as `gizlet-card stage` can once it changed the
    /// inbox: after copying its new files, with the plan as it was; or after
    /// writing the plan and deleting what it no longer names, as it reads back.
    enum StageFailure: String, CaseIterable, Sendable {
        case afterCopy, afterPlan
    }
    var stageFailure: StageFailure?
    private(set) var requests: [[String: Any]] = []
    /// Runs on the helper's side as a request arrives, before it is answered.
    var beforeAnswer: ((_ op: String, _ request: [String: Any]) -> Void)?

    var ops: [String] { lock.withLock { requests.map { $0["op"] as? String ?? "" } } }
    func requests(_ op: String) -> [[String: Any]] { lock.withLock { requests.filter { $0["op"] as? String == op } } }

    func send(_ line: Data) throws {
        let request = try JSONSerialization.jsonObject(with: line) as! [String: Any]
        beforeAnswer?(request["op"] as? String ?? "", request)
        lock.withLock {
            requests.append(request)
            let id = request["id"] as! Int
            var answer: [String: Any] = ["id": id]
            do {
                answer["ok"] = true
                answer["result"] = try handle(request)
            } catch let error as CardToolError {
                answer["ok"] = false
                answer["error"] = ["code": error.code, "message": error.message]
            } catch {
                answer["ok"] = false
                answer["error"] = ["code": "io", "message": "\(error)"]
            }
            lines.append(try! JSONSerialization.data(withJSONObject: answer))
            ready.signal()
        }
    }

    func receiveLine() throws -> Data? {
        ready.wait()
        return lock.withLock { lines.isEmpty ? nil : lines.removeFirst() }
    }

    func finish() {}
    func terminate() {}

    private func handle(_ request: [String: Any]) throws -> Any {
        switch request["op"] as? String {
        case "open":
            return ["state": "clean", "writable": true, "free_bytes": free, "block_size": 4096]
        case "info":
            return [
                "free_bytes": free, "boot_profile": bootProfile as Any? ?? NSNull(),
                "packages": packages.sorted { $0.key < $1.key }.map { id, package in
                    var manifest: [String: Any] = ["id": id, "name": package.name, "version": package.version]
                    if let assets = package.assets { manifest["schema"] = package.schema ?? 4; manifest["assets"] = assets }
                    var entry: [String: Any] = ["kind": package.kind, "id": id, "manifest": manifest, "bytes": package.bytes]
                    if let installedAssets = package.installedAssets { entry["installed_assets"] = installedAssets }
                    return entry
                },
                "origins": origins,
                "info": deviceInfo,
                "plan": plan ?? NSNull(), "results": NSNull(),
                "inbox": inbox.sorted { $0.key < $1.key }.map { ["name": $0.key, "bytes": $0.value] },
                "profiles": profiles,
            ] as [String: Any]
        case "check":
            return ["ok": checkOK, "problems": checkOK ? [String]() : ["Inode 12 has a bad extent"]]
        case "stage":
            var named = Set<String>()
            var written: UInt64 = 0
            for file in request["files"] as? [[String: Any]] ?? [] {
                let name = file["name"] as! String
                named.insert(name)
                if let src = file["src"] as? String {
                    // Copied from the host, which must still have it.
                    guard FileManager.default.fileExists(atPath: src) else { throw CardToolError(code: "not_found", message: "\(src) is gone") }
                    inbox[name] = (file["size"] as! NSNumber).uint64Value
                    written += inbox[name]!
                } else if inbox[name] != (file["size"] as! NSNumber).uint64Value {
                    throw CardToolError(code: "not_found", message: "\(name) is not in the inbox")
                }
            }
            for dir in request["dirs"] as? [[String: Any]] ?? [] {
                let name = dir["name"] as! String
                named.insert(name)
                if dir["src"] != nil { inbox[name] = 1 << 20 } else if inbox[name] == nil { throw CardToolError(code: "not_found", message: name) }
            }
            if stageFailure == .afterCopy {
                stageFailure = nil
                throw CardToolError(code: "io", message: "writing plan.json.new failed")
            }
            plan = request["plan"] as? [String: Any]
            inbox = inbox.filter { named.contains($0.key) }
            if stageFailure == .afterPlan {
                stageFailure = nil
                throw CardToolError(code: "checksum", message: "a file read back is not what was written")
            }
            return ["written": written, "verified": true]
        case "install":
            let id = request[CardInstallRequest.appKey] as! String
            if let code = failing[id] { throw CardToolError(code: code, message: "\(id) is refused") }
            if let assets = request["assets"] as? [[String: Any]],
               assets.contains(where: { ($0["reuse"] as? Bool) == true }),
               failReuseOnce.remove(id) != nil {
                throw CardToolError(code: "reuse_invalid", message: "asset checksum mismatch on card")
            }
            if let name = request["inbox"] as? String, inbox[name] == nil { throw CardToolError(code: "not_found", message: "\(name) is not in the inbox") }
            let version = versions[request["sha256"] as! String] ?? "1.0.0"
            let replaced = packages[id]?.version
            let installedAssets = (request["assets"] as? [[String: Any]])?.map { asset -> [String: Any] in
                ["name": asset["name"] ?? "", "mount": asset["mount"] ?? "", "size": asset["size"] ?? 0, "sha256": asset["sha256"] ?? ""]
            }
            packages[id] = Installed(version: version, name: packages[id]?.name ?? id, assets: installedAssets)
            if let origin = request["origin"] as? [String: Any] { origins[id] = origin } else { origins[id] = nil }
            let favorite = request["favorite"] as? Bool ?? false
            return ["id": id, "version": version, "files": 3, "bytes": 40960, "replaced": replaced as Any? ?? NSNull(), "starred": favorite] as [String: Any]
        case "uninstall":
            let id = request[CardInstallRequest.appKey] as! String
            origins[id] = nil
            return ["removed": packages.removeValue(forKey: id) != nil, "gc_runtimes": [String]()]
        case "close":
            return ["check": ["ok": true, "problems": [String]()]]
        default:
            throw CardToolError(code: "invalid", message: "unknown op")
        }
    }
}

/// A `.gzl` as the Store builds one, stored: `manifest.json`, an executable, `CHECKSUMS`.
func handheldGZL(id: String, name: String, version: String, kind: String? = nil, capabilities: [String]? = nil,
                 runner: String? = nil, payload: String? = nil, rootfs: String? = nil, in directory: URL) throws -> URL {
    let schema = (runner != nil || payload != nil || rootfs != nil || kind == "runtime") ? 3 : (kind == nil ? 1 : 2)
    let entryField = (kind == "runtime" || runner != nil) ? "" : #", "entry": "bin/app""#
    let declaredKind = kind ?? (schema >= 2 ? "app" : nil)
    let declared = (declaredKind.map { #", "kind": "\#($0)""# } ?? "")
        + (capabilities.map { #", "capabilities": [\#($0.map { "\"\($0)\"" }.joined(separator: ", "))]"# } ?? "")
        + (runner.map { #", "runner": "\#($0)""# } ?? "")
        + (payload.map { #", "payload": "\#($0)""# } ?? "")
        + (rootfs.map { #", "rootfs": "\#($0)""# } ?? "")
    let manifest = #"{"schema": \#(schema), "id": "\#(id)", "name": "\#(name)", "version": "\#(version)", "target": "aarch64-unknown-linux-gnu", "tier": "lite"\#(entryField)\#(declared)}"#
    var contentFiles: [(String, Data, UInt32)] = []
    if kind != "runtime" && runner == nil {
        contentFiles.append(("bin/app", Data(repeating: 7, count: 5000), 0o100755))
    }
    if let rootfs { contentFiles.append((rootfs, Data(repeating: 8, count: 4096), 0o100644)) }
    if let payload { contentFiles.append((payload, Data(repeating: 9, count: 4096), 0o100644)) }
    let sums = ([("manifest.json", Data(manifest.utf8))] + contentFiles.map { ($0.0, $0.1) })
        .map { "\(SHA256.hash(data: $0.1).map { String(format: "%02x", $0) }.joined())  \($0.0)\n" }.joined()
    let files: [(String, Data, UInt32)] = [("manifest.json", Data(manifest.utf8), 0o100644)] + contentFiles + [("CHECKSUMS", Data(sums.utf8), 0o100644)]
    var out = Data(), central = Data()
    func u16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]) }
    func u32(_ value: UInt32, _ data: inout Data) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(value >> UInt32(shift) & 0xFF)) } }
    for (path, data, mode) in files {
        let nameBytes = Data(path.utf8)
        let crc = data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
        let offset = UInt32(out.count)
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x800, &out); u16(0, &out); u16(0, &out); u16(0, &out)
        u32(crc, &out); u32(UInt32(data.count), &out); u32(UInt32(data.count), &out)
        u16(nameBytes.count, &out); u16(0, &out); out.append(nameBytes); out.append(data)
        u32(0x0201_4B50, &central); u16(0x31E, &central); u16(20, &central); u16(0x800, &central); u16(0, &central)
        u16(0, &central); u16(0, &central); u32(crc, &central); u32(UInt32(data.count), &central); u32(UInt32(data.count), &central)
        u16(nameBytes.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u32(mode << 16, &central); u32(offset, &central); central.append(nameBytes)
    }
    let centralOffset = UInt32(out.count)
    out.append(central)
    u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
    u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(0, &out)
    let url = directory.appendingPathComponent("\(id)-\(version).gzl")
    try out.write(to: url)
    return url
}

@Suite(.serialized) @MainActor struct CardDirectInstallTests {
    let layout = CardLayout(bootStart: 1 << 20, bootBytes: 64 << 20, dataStart: 352_321_536, dataBytes: 32 << 30)

    func open(_ fake: FakeCard, root: DataRoot, features: Set<String> = [BootInfo.cardInbox]) async throws -> AppModel {
        let model = englishModel(root)
        try await model.cardModel.attach(disk: card("disk6"), layout: layout, boot: BootInfo(features: features), client: CardToolClient(transport: fake))
        model.cardModel.ejectDisk = { _ in }
        return model
    }

    /// The user's card: a write by v0.2.4 left an uninstall, an update and an install in
    /// the inbox, with the system update. Opened now, the apps are this Mac's to do, and
    /// the page offers to do them; Install Now does them on the card at once, from the
    /// inbox, and leaves only the system for the handheld.
    @Test func installsTheAppChangesAnEarlierWriteLeftOnTheCard() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let gnu = "aarch64-unknown-linux-gnu"
        let browserFile = "io.gizlet.browser-0.3.8-dev.21-\(gnu)-lite.gzl", supertuxFile = "io.gizlet.supertux-0.6.3-\(gnu)-lite.gzl"
        let browserSHA = String(repeating: "b", count: 64), supertuxSHA = String(repeating: "c", count: 64)
        fake.packages = ["io.gizlet.old": .init(version: "1.0.0", name: "Old"), "io.gizlet.browser": .init(version: "0.3.7", name: "Browser")]
        fake.origins = ["io.gizlet.browser": ["repo": "github.com/gizlet/browser", "repository_id": 7, "channel": "dev"]]
        fake.inbox = [browserFile: 30_000_000, supertuxFile: 60_000_000, "system-v0.5.1": 118_910_976]
        fake.versions = [browserSHA: "0.3.8-dev.21", supertuxSHA: "0.6.3"]
        fake.plan = ["schema": 1, "id": "20261207T091116Z-d1ed", "from": "Gizlet for macOS 0.2.4", "created": "2026-12-07T09:11:16Z", "changes": [
            ["op": "uninstall", "id": "io.gizlet.old", "kind": "app"],
            ["op": "install", "file": browserFile, "id": "io.gizlet.browser", "version": "0.3.8-dev.21", "kind": "app", "size": 30_000_000, "sha256": browserSHA,
             "repo": "github.com/gizlet/browser", "repository_id": 7, "channel": "dev"],
            ["op": "install", "file": supertuxFile, "id": "io.gizlet.supertux", "version": "0.6.3", "kind": "app", "size": 60_000_000, "sha256": supertuxSHA,
             "repo": "github.com/gizlet/supertux", "repository_id": 9, "channel": "stable", "favorite": true],
            ["op": "system", "tag": "v0.5.1", "dir": "system-v0.5.1"],
        ]]
        let model = try await open(fake, root: root)
        let card = model.cardModel!

        #expect(card.changes.count == 4)
        // It has a valid profile: this Mac installs its apps, though its system is older than card-install.
        #expect(card.appsDirect)
        #expect(card.inboxApps.map(\.key) == ["io.gizlet.old", "io.gizlet.browser", "io.gizlet.supertux"])
        #expect(card.offersInstallNow)
        // Only the system waits for the handheld.
        #expect(card.waitingOnCard == 1)
        #expect(card.tag(for: try #require(card.change(for: "io.gizlet.browser"))) == CardChangeTag(action: .update(to: "0.3.8-dev.21"), state: .inInbox))
        #expect(card.tag(for: try #require(card.change(for: CardChange.systemKey))).state == .onCard)
        #expect(card.canWrite)

        #expect(await card.writeChanges() == .written)
        // The card's plan already holds the three app changes: they stay in it until made,
        // so nothing is staged before the apps; one stage after them drops them.
        #expect(fake.ops == ["open", "info", "check", "uninstall", "install", "install", "stage", "check", "info", "close"])
        let installs = fake.requests("install")
        #expect(installs.map { $0["inbox"] as? String } == [browserFile, supertuxFile])
        #expect(installs.map { $0["favorite"] as? Bool } == [false, true])
        #expect((installs[0]["origin"] as? [String: Any])?["channel"] as? String == "dev")
        // The stage after the apps keeps only the system, and lets the installed packages go.
        let last = fake.requests("stage")[0]
        #expect(((last["plan"] as? [String: Any])?["changes"] as? [[String: Any]])?.map { $0["op"] as? String } == ["system"])
        #expect((last["files"] as? [Any])?.isEmpty == true)
        #expect(fake.inbox.keys.sorted() == ["system-v0.5.1"])
        #expect(fake.packages.mapValues(\.version) == ["io.gizlet.browser": "0.3.8-dev.21", "io.gizlet.supertux": "0.6.3"])

        guard case .done(let done) = card.phase else {
            Issue.record("expected done, got \(card.phase)")
            return
        }
        #expect(done.apps.map(\.id) == ["io.gizlet.old", "io.gizlet.browser", "io.gizlet.supertux"])
        #expect(done.apps.allSatisfy { $0.status == .done })
        #expect(done.apps[1].action == .update(from: "0.3.7"))
        #expect(done.apps[1].version == "0.3.8-dev.21")
        #expect(done.apps[2].starred)
        #expect(done.detail == "Put it back in the handheld and start it: it updates the system. No connection needed.")
        let log = launcherLog(root)
        #expect(log.contains("Card: uninstalled io.gizlet.old."))
        #expect(log.contains("Card: installed io.gizlet.supertux 0.6.3 from the inbox: 3 files, 40960 bytes, starred."))
        #expect(log.contains("Card: 3 app changes from the card's plan are made and left it"))
    }

    /// Contract §6 amendment: a write stopped after the first of two app installs an
    /// earlier version left in the inbox writes the plan again with only the second,
    /// whose package stays, so the handheld or the next write still makes it.
    @Test func aStopAfterTheFirstOfTwoInboxInstallsKeepsTheSecondInThePlan() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let gnu = "aarch64-unknown-linux-gnu"
        let browserFile = "io.gizlet.browser-0.3.8-\(gnu)-lite.gzl", supertuxFile = "io.gizlet.supertux-0.6.3-\(gnu)-lite.gzl"
        let browserSHA = String(repeating: "b", count: 64), supertuxSHA = String(repeating: "c", count: 64)
        fake.inbox = [browserFile: 30_000_000, supertuxFile: 60_000_000, "system-v0.5.1": 118_910_976]
        fake.versions = [browserSHA: "0.3.8", supertuxSHA: "0.6.3"]
        fake.plan = ["schema": 1, "id": "20261207T091116Z-d1ed", "from": "Gizlet for macOS 0.2.4", "created": "2026-12-07T09:11:16Z", "changes": [
            ["op": "install", "file": browserFile, "id": "io.gizlet.browser", "version": "0.3.8", "kind": "app", "size": 30_000_000, "sha256": browserSHA],
            ["op": "install", "file": supertuxFile, "id": "io.gizlet.supertux", "version": "0.6.3", "kind": "app", "size": 60_000_000, "sha256": supertuxSHA],
            ["op": "system", "tag": "v0.5.1", "dir": "system-v0.5.1"],
        ]]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        #expect(card.offersInstallNow)
        // Stop is pressed while the first app goes in: the write ends before the second.
        fake.beforeAnswer = { op, request in
            guard op == "install", request["app"] as? String == "io.gizlet.browser" else { return }
            let stopped = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { card.stop() }
                stopped.signal()
            }
            stopped.wait()
        }

        #expect(await card.writeChanges() == .failed)
        #expect(fake.ops == ["open", "info", "check", "install", "stage", "info"])
        // The plan keeps the second install and the system; the first's package goes, the second's stays.
        let changes = try #require(fake.plan?["changes"] as? [[String: Any]])
        #expect(changes.map { ($0["id"] ?? $0["tag"]) as? String } == ["io.gizlet.supertux", "v0.5.1"])
        #expect(fake.inbox.keys.sorted() == [supertuxFile, "system-v0.5.1"].sorted())
        #expect(fake.packages["io.gizlet.browser"]?.version == "0.3.8")
        #expect(fake.packages["io.gizlet.supertux"] == nil)
        guard case .failed(let message) = card.phase else {
            Issue.record("expected failed, got \(card.phase)")
            return
        }
        #expect(message.hasPrefix("Stopped."))
        #expect(message.contains("Done on the card: io.gizlet.browser."))
        #expect(message.contains("Not done, and still on the page to write again: io.gizlet.supertux."))
        // The page shows the second still waiting on the card, for Install Now.
        #expect(card.inboxApps.map(\.key) == ["io.gizlet.supertux"])
        #expect(card.session?.contents.package("io.gizlet.browser")?.version == "0.3.8")
        #expect(launcherLog(root).contains("Card: the write stopped part-way; the plan keeps the app changes not made: io.gizlet.supertux."))
    }

    /// A Store update check made before a write updated an app offers nothing for it afterwards.
    @Test func anUpdateCheckedBeforeTheAppWasUpdatedIsNotOfferedAgain() throws {
        func status(installed: String, version: String) throws -> StoreUpdateStatus {
            try JSONDecoder().decode(StoreUpdateStatus.self, from: Data(#"{"repo": "github.com/gizlet/browser", "id": "io.gizlet.browser", "installed": "\#(installed)", "status": "update", "version": "\#(version)"}"#.utf8))
        }
        let checked = try status(installed: "0.3.7", version: "0.3.8")
        #expect(CardModel.storeUpdate(checked, installed: "0.3.7") == "0.3.8")
        // The write installed 0.3.8: the same answer offers nothing now, nor for a newer version installed.
        #expect(CardModel.storeUpdate(checked, installed: "0.3.8") == nil)
        #expect(CardModel.storeUpdate(checked, installed: "0.4.0") == nil)
        #expect(CardModel.storeUpdate(nil, installed: "0.3.7") == nil)
    }

    /// Edits only of apps on a card with nothing waiting: no stage, the apps one at a
    /// time. The second is refused: the first stays installed, the rest is not done, and
    /// the page keeps the ones not done to write again.
    @Test func aRefusedAppStopsTheRestAndKeepsThemOnThePage() async throws {
        let root = try scratchRoot()
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fake = FakeCard()
        fake.packages = ["io.gizlet.hello": .init(version: "0.1.0", name: "Hello")]
        fake.failing = ["io.example.two": "origin"]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        #expect(!card.offersInstallNow)
        #expect(card.waitingOnCard == nil)

        let one = try handheldGZL(id: "io.example.one", name: "One", version: "1.2.0", in: directory)
        fake.versions[try GizletCore.sha256(of: one)] = "1.2.0"
        await card.addPackage(one)
        await card.addPackage(try handheldGZL(id: "io.example.two", name: "Two", version: "2.0.0", in: directory))
        let hello = try #require(card.session?.contents.package("io.gizlet.hello"))
        card.uninstall(hello)
        #expect(card.changes.count == 3)
        #expect(card.canWrite)

        #expect(await card.writeChanges() == .failed)
        #expect(fake.ops == ["open", "info", "check", "uninstall", "install", "install", "info"])
        #expect(fake.requests("install").map { $0["src"] as? String != nil } == [true, true])
        #expect(fake.requests("install").allSatisfy { $0["origin"] is NSNull })
        guard case .failed(let message) = card.phase else {
            Issue.record("expected failed, got \(card.phase)")
            return
        }
        #expect(message.hasPrefix("Two could not be installed: An app with this ID is on the card from somewhere else"))
        #expect(message.contains("Done on the card: Hello, One."))
        #expect(message.contains("Not done, and still on the page to write again: Two."))
        // The card holds what was done; the page, what was not.
        #expect(card.session?.contents.package("io.example.one")?.version == "1.2.0")
        #expect(card.session?.contents.package("io.gizlet.hello") == nil)
        #expect(card.changes.map(\.key) == ["io.example.two"])
        #expect(launcherLog(root).contains("Card: installing io.example.two 2.0.0 failed"))
    }

    /// A write with an app and a service: the service goes into the inbox for the handheld,
    /// the app onto the card, and the done view says what waits for the next start.
    @Test func aServiceGoesToTheInboxAndAnAppOntoTheCard() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let gnu = "aarch64-unknown-linux-gnu"
        // A service waiting from an earlier write stays in the plan, as the handheld's to do.
        let serviceFile = "io.gizlet.tailscale-0.2.0-\(gnu)-lite.gzl"
        fake.inbox = [serviceFile: 9_000_000]
        fake.plan = ["schema": 1, "id": "p1", "from": "Gizlet for macOS 0.2.4", "created": "c", "changes": [
            ["op": "install", "file": serviceFile, "id": "io.gizlet.tailscale", "version": "0.2.0", "kind": "service", "size": 9_000_000, "sha256": String(repeating: "d", count: 64)],
        ]]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        #expect(card.waitingOnCard == 1)
        #expect(!card.offersInstallNow)
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await card.addPackage(try handheldGZL(id: "io.example.one", name: "One", version: "1.2.0", in: directory))

        #expect(await card.writeChanges() == .written)
        // The plan is as it was: the inbox is not written again.
        #expect(fake.ops == ["open", "info", "check", "install", "check", "info", "close"])
        #expect((fake.plan?["id"] as? String) == "p1")
        guard case .done(let done) = card.phase else {
            Issue.record("expected done, got \(card.phase)")
            return
        }
        #expect(done.apps.map(\.name) == ["One"])
        #expect(done.detail == "Put it back in the handheld and start it: it installs and updates 1 service. No connection needed.")
    }

    /// What uninstalls and replaced versions free counts toward what fits.
    @Test func whatAnUpdateReplacesCountsTowardTheSpace() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        fake.free = 40 << 20
        fake.packages = ["io.gizlet.big": .init(version: "1.0.0", name: "Big", bytes: 300 << 20)]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await card.addPackage(try handheldGZL(id: "io.example.one", name: "One", version: "1.2.0", in: directory))
        // A small package fits beside the margin in 40 MiB.
        #expect(card.space?.fits == true)
        // 40 MiB free is short for a 30 MiB app with the margin, unless Big's 300 MiB is freed first.
        let staged = StagedPackage(id: "io.example.thirty", version: "1", kind: .app, file: "io.example.thirty-1-aarch64-unknown-linux-gnu-lite.gzl",
                                   size: 10 << 20, sha256: String(repeating: "e", count: 64), unpackedBytes: 30 << 20,
                                   source: URL(fileURLWithPath: "/tmp/thirty.gzl"), store: nil, favorite: false)
        let changes = card.orderedChanges + [.install(staged)]
        let contents = try #require(card.session?.contents)
        #expect(!CardSpace.estimate(free: contents.freeBytes, changes: changes, inbox: [], installed: contents.installedBytes).fits)
        #expect(CardSpace.estimate(free: contents.freeBytes, changes: [.uninstall(id: "io.gizlet.big", kind: .app)] + changes, inbox: [],
                                   installed: contents.installedBytes).fits)
    }

    // MARK: Cards whose apps go through the inbox (contract §6 amendment)

    /// A card written with an image older than card-install, not started yet: no profile,
    /// favorites waiting in its inbox. Opened, the apps wait for the handheld as services
    /// do, nothing is offered to install now, and an app added goes into the plan too.
    func newCardFromAnOlderImage(_ fake: FakeCard) -> (app: String, service: String) {
        let gnu = "aarch64-unknown-linux-gnu"
        let app = "io.gizlet.supertux-0.6.3-\(gnu)-lite.gzl", service = "io.gizlet.tailscale-0.2.0-\(gnu)-lite.gzl"
        fake.bootProfile = nil
        fake.profiles = []
        fake.inbox = [app: 60_000_000, service: 9_000_000]
        fake.plan = ["schema": 1, "id": "20261207T101500Z-0a1b", "from": "Gizlet for macOS 0.2.5", "created": "2026-12-07T10:15:00Z", "changes": [
            ["op": "install", "file": app, "id": "io.gizlet.supertux", "version": "0.6.3", "kind": "app", "size": 60_000_000, "sha256": String(repeating: "c", count: 64),
             "repo": "github.com/gizlet/supertux", "repository_id": 9, "channel": "stable", "favorite": true],
            ["op": "install", "file": service, "id": "io.gizlet.tailscale", "version": "0.2.0", "kind": "service", "size": 9_000_000, "sha256": String(repeating: "d", count: 64)],
        ]]
        return (app, service)
    }

    @Test func aCardWithNoProfileAndAnOlderSystemGetsItsAppsThroughTheInbox() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let files = newCardFromAnOlderImage(fake)
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        #expect(!card.appsDirect)
        let supertux = try #require(card.change(for: "io.gizlet.supertux"))
        #expect(card.tag(for: supertux) == CardChangeTag(action: .install, state: .onCard))
        #expect(card.inboxApps.isEmpty)
        #expect(!card.offersInstallNow)
        #expect(card.waitingOnCard == 2)
        #expect(!card.canWrite)

        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await card.addPackage(try handheldGZL(id: "io.example.one", name: "One", version: "1.2.0", in: directory))
        #expect(card.canWrite)
        #expect(await card.writeChanges() == .written)
        // Everything goes into the plan, the new app copied from this Mac; nothing is installed.
        #expect(fake.ops == ["open", "info", "check", "stage", "check", "info", "close"])
        let stage = fake.requests("stage")[0]
        let changes = try #require((stage["plan"] as? [String: Any])?["changes"] as? [[String: Any]])
        #expect(changes.map { $0["id"] as? String } == ["io.gizlet.supertux", "io.gizlet.tailscale", "io.example.one"])
        #expect(changes[0]["favorite"] as? Bool == true)
        let staged = try #require(stage["files"] as? [[String: Any]])
        #expect(staged.map { $0["name"] as? String }.prefix(2) == [files.app, files.service])
        #expect(staged.map { $0["src"] != nil } == [false, false, true])
        #expect(fake.packages.isEmpty)
        guard case .done(let done) = card.phase else {
            Issue.record("expected done, got \(card.phase)")
            return
        }
        #expect(done.apps.isEmpty)
        #expect(done.detail == "Put it back in the handheld and start it: it installs and updates 3. No connection needed.")
    }

    /// Read again after a write that failed once the plan was written, the same card
    /// still waits for the handheld: the app just written is on the card, not offered now.
    @Test func readAgainACardWithNoProfileStillWaitsForTheHandheld() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        _ = newCardFromAnOlderImage(fake)
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await card.addPackage(try handheldGZL(id: "io.example.one", name: "One", version: "1.2.0", in: directory))
        fake.beforeAnswer = { op, _ in if op == "stage" { fake.checkOK = false } }

        #expect(await card.writeChanges() == .failed)
        #expect(fake.ops == ["open", "info", "check", "stage", "check", "info"])
        #expect(!card.appsDirect)
        let one = try #require(card.change(for: "io.example.one"))
        #expect(card.isOnCard("io.example.one"))
        #expect(card.tag(for: one) == CardChangeTag(action: .install, state: .onCard))
        #expect(card.inboxApps.isEmpty)
        #expect(card.waitingOnCard == 3)
    }

    /// A card with no profile whose system takes the stars of a card with none
    /// (card-install, Gizlet OS 0.5.2) gets its apps from this Mac, starred.
    @Test func aCardWithNoProfileWhoseSystemTakesStarsGetsItsAppsFromThisMac() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let files = newCardFromAnOlderImage(fake)
        fake.versions = [String(repeating: "c", count: 64): "0.6.3"]
        let model = try await open(fake, root: root, features: [BootInfo.cardInbox, BootInfo.cardInstall])
        let card = model.cardModel!
        #expect(card.appsDirect)
        #expect(card.inboxApps.map(\.key) == ["io.gizlet.supertux"])
        #expect(card.offersInstallNow)
        #expect(card.waitingOnCard == 1)

        #expect(await card.writeChanges() == .written)
        #expect(fake.ops == ["open", "info", "check", "install", "stage", "check", "info", "close"])
        let install = try #require(fake.requests("install").first)
        #expect(install["inbox"] as? String == files.app)
        #expect(install["favorite"] as? Bool == true)
        #expect(fake.packages["io.gizlet.supertux"]?.version == "0.6.3")
        guard case .done(let done) = card.phase else {
            Issue.record("expected done, got \(card.phase)")
            return
        }
        #expect(done.apps.map(\.starred) == [true])
    }

    /// Contract §6 amendment: the stage after the apps keeps what the first one copied,
    /// with no `src`, so a source gone from this Mac meanwhile does not fail it.
    @Test func theStageAfterTheAppsCopiesNothingAgain() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let gnu = "aarch64-unknown-linux-gnu"
        let supertuxFile = "io.gizlet.supertux-0.6.3-\(gnu)-lite.gzl", supertuxSHA = String(repeating: "c", count: 64)
        fake.inbox = [supertuxFile: 60_000_000]
        fake.versions = [supertuxSHA: "0.6.3"]
        fake.plan = ["schema": 1, "id": "p1", "from": "Gizlet for macOS 0.2.4", "created": "c", "changes": [
            ["op": "install", "file": supertuxFile, "id": "io.gizlet.supertux", "version": "0.6.3", "kind": "app", "size": 60_000_000, "sha256": supertuxSHA],
        ]]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = try handheldGZL(id: "io.gizlet.relay", name: "Relay", version: "1.0.0", kind: "service", in: directory)
        await card.addPackage(source)
        card.confirmService(try #require(card.serviceRequest))
        #expect(card.changes.map(\.key) == ["io.gizlet.supertux", "io.gizlet.relay"])
        // The service's package leaves this Mac while the app goes in.
        fake.beforeAnswer = { op, _ in if op == "install" { try? FileManager.default.removeItem(at: source) } }

        #expect(await card.writeChanges() == .written)
        #expect(fake.ops == ["open", "info", "check", "stage", "install", "stage", "check", "info", "close"])
        let stages = fake.requests("stage")
        #expect((stages[0]["files"] as? [[String: Any]])?.map { $0["src"] != nil } == [false, true])
        let last = try #require(stages[1]["files"] as? [[String: Any]])
        #expect(last.map { $0["name"] as? String } == ["io.gizlet.relay-1.0.0-\(gnu)-lite.gzl"])
        #expect(last.allSatisfy { $0["src"] == nil })
        #expect(((fake.plan?["changes"] as? [[String: Any]])?.map { $0["id"] as? String }) == ["io.gizlet.relay"])
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    /// The service confirmation: a card whose system still runs services as root says
    /// so; one whose `device/info.json` says `unprivileged` lists what the service
    /// declares it needs, or that it needs nothing special.
    @Test func aServiceConfirmationSaysRootOnlyWhereTheSystemStillUsesIt() async throws {
        let root = try scratchRoot()
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let split = try handheldGZL(id: "io.example.split", name: "Split", version: "1.0.0", kind: "service",
                                    capabilities: ["CAP_NET_ADMIN", "CAP_NET_RAW"], in: directory)
        let plain = try handheldGZL(id: "io.example.plain", name: "Plain", version: "1.0.0", kind: "service", in: directory)

        // An older system: today's text, whatever the service declares.
        let older = try await open(FakeCard(), root: root)
        await older.cardModel.addPackage(split)
        let asRoot = try #require(older.cardModel.serviceRequest)
        #expect(!asRoot.unprivileged)
        #expect(asRoot.capabilities == ["CAP_NET_ADMIN", "CAP_NET_RAW"])
        #expect(asRoot.message(Localizer(language: .english)).hasPrefix("A service runs in the background on the handheld as root"))
        #expect(asRoot.message(Localizer(language: .chinese)).hasPrefix("服务会在掌机后台以 root 身份运行"))

        // A system without root: the capabilities, one per line.
        let fake = FakeCard()
        fake.deviceInfo["unprivileged"] = true
        let model = try await open(fake, root: try scratchRoot(#function + "-new"))
        let card = model.cardModel!
        #expect(card.session?.contents.info?.unprivileged == true)
        await card.addPackage(split)
        let listed = try #require(card.serviceRequest)
        #expect(listed.unprivileged)
        let english = listed.message(Localizer(language: .english))
        #expect(english == """
            A service runs in the background on the handheld as its own user, not as root, and may start at boot. It asks for these permissions:
            • Change network settings: interfaces, routes and firewall (CAP_NET_ADMIN)
            • Use raw network sockets, as ping does (CAP_NET_RAW)

            As when installing a service from the Store, it needs your confirmation.

            Once confirmed, the handheld does not ask again when it installs it.
            """)
        for language in [ProfileSettings.Language.chinese, .japanese, .traditionalChinese] {
            let text = listed.message(Localizer(language: language))
            #expect(text.contains("CAP_NET_ADMIN") && text.contains("CAP_NET_RAW"), "\(language)")
            #expect(!text.contains("root として") && !text.contains("root 身份") && !text.contains("root 身分"), "\(language)")
        }
        #expect(CardModel.ServiceRequest.describe("CAP_SYS_ADMIN", Localizer(language: .english)) == "CAP_SYS_ADMIN")
        card.confirmService(listed)
        #expect(card.changes.map(\.key) == ["io.example.split"])

        // One that declares nothing.
        await card.addPackage(plain)
        let none = try #require(card.serviceRequest)
        #expect(none.capabilities.isEmpty)
        #expect(none.message(Localizer(language: .english)).contains("It needs no special permissions."))
        #expect(none.message(Localizer(language: .traditionalChinese)).contains("它不需要特殊權限。"))
    }

    // MARK: Erase and Write

    func newCardPackages(in root: DataRoot) throws -> [StagedPackage] {
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let gnu = "aarch64-unknown-linux-gnu"
        return try [("io.example.one", PackageKind.app, nil), ("io.example.relay", .service, "service")].map { id, kind, declared in
            let url = try handheldGZL(id: id, name: id, version: "1.2.0", kind: declared, in: directory)
            let size = UInt64(try Data(contentsOf: url).count)
            return StagedPackage(id: id, version: "1.2.0", kind: kind, file: "\(id)-1.2.0-\(gnu)-lite.gzl", size: size, sha256: try GizletCore.sha256(of: url),
                                 unpackedBytes: 1 << 20, source: url, store: nil, favorite: true)
        }
    }

    /// An image whose system takes the stars of a card with no profile (card-install):
    /// the new card gets its apps installed and starred, its services in the inbox.
    @Test func aNewCardFromAnImageWithCardInstallGetsItsAppsInstalled() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        fake.bootProfile = nil
        fake.profiles = []
        let model = englishModel(root)
        let card = model.cardModel!
        let direct = CardModel.newCardAppsDirect(features: [BootInfo.cardInbox, BootInfo.cardInstall])
        #expect(direct)
        var results: [CardModel.AppResult] = []
        var started = false
        let next = try await card.fillNewCard(CardToolClient(transport: fake), packages: try newCardPackages(in: root), direct: direct, stop: CardStop(),
                                              step: 4, results: &results, appsStarted: &started)
        #expect(fake.ops == ["open", "check", "stage", "install", "close"])
        #expect(next == 8)
        let plan = try #require(fake.requests("stage")[0]["plan"] as? [String: Any])
        #expect((plan["changes"] as? [[String: Any]])?.map { $0["id"] as? String } == ["io.example.relay"])
        #expect(fake.requests("install").map { $0["favorite"] as? Bool } == [true])
        #expect(results.map(\.id) == ["io.example.one"])
        #expect(results.allSatisfy { $0.status == .done && $0.starred })
        #expect(started)
        #expect(card.newCardDetail(apps: 1, services: 1, direct: true).hasPrefix("Its apps are installed."))
    }

    /// An older image (a v0.5.1 kept on an offline Mac): the new card gets every favorite
    /// in its inbox with `favorite`, as v0.2.4 did, for its first start to install and star.
    @Test func aNewCardFromAnOlderImageGetsItsAppsInItsInbox() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        fake.bootProfile = nil
        fake.profiles = []
        let model = englishModel(root)
        let card = model.cardModel!
        let direct = CardModel.newCardAppsDirect(features: [BootInfo.cardInbox])
        #expect(!direct)
        var results: [CardModel.AppResult] = []
        var started = false
        let next = try await card.fillNewCard(CardToolClient(transport: fake), packages: try newCardPackages(in: root), direct: direct, stop: CardStop(),
                                              step: 4, results: &results, appsStarted: &started)
        #expect(fake.ops == ["open", "check", "stage", "close"])
        #expect(next == 7)
        let stage = fake.requests("stage")[0]
        let changes = try #require((stage["plan"] as? [String: Any])?["changes"] as? [[String: Any]])
        #expect(changes.map { $0["id"] as? String } == ["io.example.one", "io.example.relay"])
        #expect(changes.map { $0["kind"] as? String } == ["app", "service"])
        #expect(changes[0]["favorite"] as? Bool == true)
        #expect((stage["files"] as? [[String: Any]])?.allSatisfy { $0["src"] != nil } == true)
        #expect(fake.packages.isEmpty)
        #expect(results.isEmpty && !started)
        #expect(card.newCardDetail(apps: 1, services: 1, direct: false)
                == "Put it in the handheld: at its first start it installs 1 app, starred on Home, and 1 service.")
        #expect(card.newCardDetail(apps: 2, services: 0, direct: false)
                == "Put it in the handheld: at its first start it installs 2 apps and stars them on Home.")
    }

    // MARK: A write that fails

    /// Contract §6 amendment: a write whose first stage fails once it changed the inbox,
    /// before any app is made, reads the card back and keeps every change on the page:
    /// the app changes to make, the service to stage, and the undo of the one waiting.
    /// Written again, it makes them all.
    @Test(arguments: FakeCard.StageFailure.allCases)
    func aFailedFirstStageKeepsEveryChangeOnThePage(_ failure: FakeCard.StageFailure) async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let gnu = "aarch64-unknown-linux-gnu"
        let waitingFile = "io.gizlet.tailscale-0.2.0-\(gnu)-lite.gzl"
        fake.packages = ["io.gizlet.hello": .init(version: "0.1.0", name: "Hello")]
        fake.inbox = [waitingFile: 9_000_000]
        fake.plan = ["schema": 1, "id": "p1", "from": "Gizlet for macOS 0.2.4", "created": "c", "changes": [
            ["op": "install", "file": waitingFile, "id": "io.gizlet.tailscale", "version": "0.2.0", "kind": "service", "size": 9_000_000, "sha256": String(repeating: "d", count: 64)],
        ]]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The page: the waiting service undone, a new service, a new app, an app uninstalled.
        card.undo("io.gizlet.tailscale")
        await card.addPackage(try handheldGZL(id: "io.gizlet.relay", name: "Relay", version: "1.0.0", kind: "service", in: directory))
        card.confirmService(try #require(card.serviceRequest))
        let one = try handheldGZL(id: "io.example.one", name: "One", version: "1.2.0", in: directory)
        fake.versions[try GizletCore.sha256(of: one)] = "1.2.0"
        await card.addPackage(one)
        card.uninstall(try #require(card.session?.contents.package("io.gizlet.hello")))
        let chosen = card.changes.map(\.key)
        #expect(chosen == ["io.gizlet.relay", "io.example.one", "io.gizlet.hello"])
        fake.stageFailure = failure

        #expect(await card.writeChanges() == .failed)
        #expect(fake.ops == ["open", "info", "check", "stage", "info"])
        guard case .failed = card.phase else {
            Issue.record("expected failed, got \(card.phase)")
            return
        }
        // The stage changed the inbox: the relay's package went in, and with the new plan the waiting one went.
        let relayFile = "io.gizlet.relay-1.0.0-\(gnu)-lite.gzl"
        #expect(fake.inbox.keys.sorted() == (failure == .afterCopy ? [waitingFile, relayFile] : [relayFile]).sorted())
        #expect((fake.plan?["id"] as? String == "p1") == (failure == .afterCopy))
        // The page shows the inbox and the plan as the card left them...
        let contents = try #require(card.session?.contents)
        #expect(contents.inbox.map(\.name).sorted() == fake.inbox.keys.sorted())
        #expect(contents.plan?.id == fake.plan?["id"] as? String)
        #expect(card.isOnCard("io.gizlet.relay") == (failure == .afterPlan))
        // ...and keeps every change chosen: nothing disappears, and the undone service stays undone.
        #expect(card.changes.map(\.key).sorted() == chosen.sorted())
        #expect(card.change(for: "io.gizlet.tailscale") == nil)
        let relay = try #require(card.change(for: "io.gizlet.relay"))
        #expect(card.tag(for: relay).state == (failure == .afterPlan ? .onCard : .edit))
        #expect(card.tag(for: try #require(card.change(for: "io.example.one"))) == CardChangeTag(action: .install, state: .edit))
        #expect(card.tag(for: try #require(card.change(for: "io.gizlet.hello"))) == CardChangeTag(action: .uninstall, state: .edit))
        #expect(card.canWrite)
        #expect(launcherLog(root).contains("Card: the write failed; done on the card: none; kept on the page to write again: "))

        // Written again, everything is made; a plan already on the card is not staged again.
        #expect(await card.writeChanges() == .written)
        let retry = Array(fake.ops.dropFirst(5))
        #expect(retry == (failure == .afterCopy ? ["check", "stage", "uninstall", "install", "check", "info", "close"]
                                                : ["check", "uninstall", "install", "check", "info", "close"]))
        #expect(((fake.plan?["changes"] as? [[String: Any]])?.map { $0["id"] as? String }) == ["io.gizlet.relay"])
        #expect(fake.inbox.keys.sorted() == [relayFile])
        #expect(fake.packages.keys.sorted() == ["io.example.one"])
    }

    /// The same once an app is made: a write stopped among its apps keeps on the page
    /// the service it staged as on the card, and the app changes not made.
    @Test func aWriteThatFailsAfterAnAppKeepsTheRestOnThePage() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        fake.packages = ["io.gizlet.hello": .init(version: "0.1.0", name: "Hello")]
        fake.failing = ["io.example.one": "no_space"]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await card.addPackage(try handheldGZL(id: "io.gizlet.relay", name: "Relay", version: "1.0.0", kind: "service", in: directory))
        card.confirmService(try #require(card.serviceRequest))
        await card.addPackage(try handheldGZL(id: "io.example.one", name: "One", version: "1.2.0", in: directory))
        card.uninstall(try #require(card.session?.contents.package("io.gizlet.hello")))

        #expect(await card.writeChanges() == .failed)
        #expect(fake.ops == ["open", "info", "check", "stage", "uninstall", "install", "info"])
        // Hello is uninstalled: done, it leaves the page. The service is on the card; One is still to install.
        #expect(card.changes.map(\.key) == ["io.gizlet.relay", "io.example.one"])
        #expect(card.isOnCard("io.gizlet.relay"))
        #expect(card.tag(for: try #require(card.change(for: "io.example.one"))).state == .edit)
        #expect(launcherLog(root).contains("Card: the write failed; done on the card: io.gizlet.hello; kept on the page to write again: io.gizlet.relay, io.example.one (plan "))
    }

    @Test func schemaThreeAppStagesMissingCachedRuntimeFirstAndExcludesRuntimesFromCardPackages() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        fake.packages = [
            "io.gizlet.hello": .init(version: "0.1.0", name: "Hello"),
            "io.gizlet.rt.existing": .init(version: "1.0.0", name: "Existing RT", kind: "runtime"),
        ]
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        #expect(card.cardPackages.map(\.id) == ["io.gizlet.hello"])
        #expect(card.cardRuntimes.map(\.id) == ["io.gizlet.rt.existing"])

        let cache = HandheldCache(root: root)
        let cacheFolder = cache.directory.appendingPathComponent("io.gizlet.rt.love2d", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        let rtURL = try handheldGZL(id: "io.gizlet.rt.love2d", name: "Love2D", version: "11.5.0", kind: "runtime", rootfs: "runtime.sqfs", in: cacheFolder)
        let cachedRTName = "io.gizlet.rt.love2d-11.5.0-aarch64-unknown-linux-gnu-lite.gzl"
        let cachedRTURL = cacheFolder.appendingPathComponent(cachedRTName)
        try FileManager.default.moveItem(at: rtURL, to: cachedRTURL)
        let rtRecord = CachedHandheldPackage(
            id: "io.gizlet.rt.love2d", version: "11.5.0", kind: "runtime",
            size: UInt64(try Data(contentsOf: cachedRTURL).count),
            sha256: try GizletCore.sha256(of: cachedRTURL),
            repo: "github.com/gizlet/love2d", repositoryID: 99, channel: .stable
        )
        try writeAtomically(JSONEncoder.sorted.encode(rtRecord), to: cacheFolder.appendingPathComponent(cachedRTName + ".json"))

        // A starred favorite on this Mac references Love2D, so refreshing keeps the cached runtime
        // (reading the favorite's manifest transitively before async inspect populates `inspected`).
        let starredFolder = cache.directory.appendingPathComponent("io.gizlet.starredlove", isDirectory: true)
        try FileManager.default.createDirectory(at: starredFolder, withIntermediateDirectories: true)
        let starredURL = try handheldGZL(id: "io.gizlet.starredlove", name: "Starred Love", version: "1.0.0",
                                           runner: "github.com/gizlet/love2d", payload: "package.sqfs", in: starredFolder)
        let starredName = "io.gizlet.starredlove-1.0.0-aarch64-unknown-linux-gnu-lite.gzl"
        let cachedStarredURL = starredFolder.appendingPathComponent(starredName)
        try FileManager.default.moveItem(at: starredURL, to: cachedStarredURL)
        let starredRecord = CachedHandheldPackage(
            id: "io.gizlet.starredlove", version: "1.0.0", kind: "app",
            size: UInt64(try Data(contentsOf: cachedStarredURL).count),
            sha256: try GizletCore.sha256(of: cachedStarredURL),
            repo: "github.com/gizlet/starred-love", repositoryID: 100, channel: .stable
        )
        try writeAtomically(JSONEncoder.sorted.encode(starredRecord), to: starredFolder.appendingPathComponent(starredName + ".json"))
        model.setFavorite("io.gizlet.starredlove", true)

        model.handheldModel.refresh(force: true)
        // Wait briefly for initial inspect to populate `inspected`.
        for _ in 0..<50 where model.handheldModel.inspected[rtRecord.sha256] == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(model.handheldModel.inspected[rtRecord.sha256] != nil)

        // Adding a Schema 3 game needing Love2D stages Love2D before the game!
        let directory = root.url.appendingPathComponent("packages", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let gameURL = try handheldGZL(id: "io.gizlet.loveapp", name: "Love App", version: "1.0.0",
                                      runner: "github.com/gizlet/love2d", payload: "package.sqfs", in: directory)
        fake.versions[rtRecord.sha256] = "11.5.0"
        fake.versions[try GizletCore.sha256(of: gameURL)] = "1.0.0"
        await card.addPackage(gameURL)
        #expect(card.orderedChanges.map(\.key) == ["io.gizlet.rt.love2d", "io.gizlet.loveapp"])

        // Undoing the app cleans up the auto-staged runtime dependency too.
        card.undo("io.gizlet.loveapp")
        #expect(card.changes.isEmpty)

        // Staging a runtime manually first means undoing an app later keeps the runtime.
        await card.addPackage(cachedRTURL)
        await card.addPackage(gameURL)
        #expect(card.orderedChanges.map(\.key) == ["io.gizlet.rt.love2d", "io.gizlet.loveapp"])
        card.undo("io.gizlet.loveapp")
        #expect(card.orderedChanges.map(\.key) == ["io.gizlet.rt.love2d"])
        card.undo("io.gizlet.rt.love2d")
        #expect(card.changes.isEmpty)

        // Staging again and writing installs the runtime before the app.
        await card.addPackage(gameURL)
        #expect(await card.writeChanges() == .written)
        #expect(fake.requests("install").map { $0["app"] as? String } == ["io.gizlet.rt.love2d", "io.gizlet.loveapp"])

        // Unstarring the favorite that kept Love2D allows GC to remove the cached runtime.
        model.setFavorite("io.gizlet.starredlove", false)
        model.handheldModel.collectGarbage()
        #expect(model.handheldModel.packages["io.gizlet.rt.love2d"] == nil)
    }

    /// Write size breakdown separates app size and missing shared runtimes on both opened cards and new cards,
    /// deduplicating shared runtimes across chosen favorites and omitting runtimes already installed on the card.
    @Test func computesRuntimeWriteSizeBreakdownOnCardAndErase() async throws {
        let root = try scratchRoot()
        let fake = FakeCard()
        let model = try await open(fake, root: root)
        let card = model.cardModel!
        let cache = HandheldCache(root: root)

        // Seed cached Love2D runtime + two games that both depend on it.
        let rtDir = cache.directory.appendingPathComponent("io.gizlet.rt.love2d", isDirectory: true)
        try FileManager.default.createDirectory(at: rtDir, withIntermediateDirectories: true)
        let rtSrc = try handheldGZL(id: "io.gizlet.rt.love2d", name: "Love2D", version: "11.5.0", kind: "runtime", rootfs: "runtime.sqfs", in: rtDir)
        let rtName = "io.gizlet.rt.love2d-11.5.0-aarch64-unknown-linux-gnu-lite.gzl"
        let rtURL = rtDir.appendingPathComponent(rtName)
        try FileManager.default.moveItem(at: rtSrc, to: rtURL)
        let rtSize = UInt64(try Data(contentsOf: rtURL).count)
        let rtRec = CachedHandheldPackage(id: "io.gizlet.rt.love2d", version: "11.5.0", kind: "runtime", size: rtSize,
                                          sha256: try GizletCore.sha256(of: rtURL), repo: "github.com/gizlet/love2d", repositoryID: 99, channel: .stable)
        try writeAtomically(JSONEncoder.sorted.encode(rtRec), to: rtDir.appendingPathComponent(rtName + ".json"))

        var gameSizes: [UInt64] = []
        for idx in 1...2 {
            let gid = "io.gizlet.lovegame\(idx)"
            let gDir = cache.directory.appendingPathComponent(gid, isDirectory: true)
            try FileManager.default.createDirectory(at: gDir, withIntermediateDirectories: true)
            let gSrc = try handheldGZL(id: gid, name: "Love Game \(idx)", version: "1.0.0",
                                       runner: "github.com/gizlet/love2d", payload: "game.sqfs", in: gDir)
            let gName = "\(gid)-1.0.0-aarch64-unknown-linux-gnu-lite.gzl"
            let gURL = gDir.appendingPathComponent(gName)
            try FileManager.default.moveItem(at: gSrc, to: gURL)
            let gSize = UInt64(try Data(contentsOf: gURL).count)
            gameSizes.append(gSize)
            let gRec = CachedHandheldPackage(id: gid, version: "1.0.0", kind: "app", size: gSize,
                                             sha256: try GizletCore.sha256(of: gURL), repo: "github.com/gizlet/lovegame\(idx)", repositoryID: UInt64(100 + idx), channel: .stable)
            try writeAtomically(JSONEncoder.sorted.encode(gRec), to: gDir.appendingPathComponent(gName + ".json"))
            model.setFavorite(gid, true)
        }

        model.handheldModel.refresh(force: true)
        for _ in 0..<60 where model.handheldModel.inspected.count < 3 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        // On an empty card, favorite 1 needs app + Love2D runtime.
        let single = try #require(card.writeSizeBreakdown(forFavorite: "io.gizlet.lovegame1", onCard: card.session?.contents))
        #expect(single.appBytes == gameSizes[0])
        #expect(single.runtimeBytes == rtSize && single.runtimeCount == 1)
        #expect(single.totalBytes == gameSizes[0] + rtSize)

        // New-card erase breakdown deduplicates Love2D across BOTH games (counted once).
        let erase = card.eraseWriteSizeBreakdown
        #expect(erase.appBytes == gameSizes[0] + gameSizes[1])
        #expect(erase.runtimeBytes == rtSize && erase.runtimeCount == 1)
        #expect(erase.totalBytes == gameSizes[0] + gameSizes[1] + rtSize)

        // Staging game 1 updates stagedWriteSizeBreakdown to report both app + runtime.
        card.install(favorite: "io.gizlet.lovegame1")
        let staged = card.stagedWriteSizeBreakdown
        #expect(staged.appBytes == gameSizes[0])
        #expect(staged.runtimeBytes == rtSize && staged.runtimeCount == 1)

        // Once Love2D is already installed on the card, favorite 2 reports 0 missing runtimes.
        var installedContents = try #require(card.session?.contents)
        let rtManifest = try JSONDecoder().decode(CardManifest.self, from: Data(#"{"id":"io.gizlet.rt.love2d","name":"Love2D","version":"11.5.0"}"#.utf8))
        let rtOrigin = CardOrigin(repo: "github.com/gizlet/love2d", version: "11.5.0")
        installedContents.packages.append(CardPackage(kind: .runtime, id: "io.gizlet.rt.love2d", manifest: rtManifest, bytes: rtSize, origin: rtOrigin))
        card.undo("io.gizlet.lovegame1")
        let afterRT = try #require(card.writeSizeBreakdown(forFavorite: "io.gizlet.lovegame2", onCard: installedContents))
        #expect(afterRT.appBytes == gameSizes[1] && afterRT.runtimeBytes == 0 && afterRT.runtimeCount == 0)
    }

    @Test func describesCardVerifyErrorInAllLanguages() {
        let withOffset = CardToolError(code: "verify", message: "mismatch at byte 17397972992", offset: 17_397_972_992)
        let withoutOffset = CardToolError(code: "verify", message: "mismatch")
        for (language, needle) in [
            (ProfileSettings.Language.english, "fake capacity"),
            (.chinese, "扩容卡"),
            (.japanese, "容量偽装カード"),
            (.traditionalChinese, "擴容卡"),
        ] {
            let l = Localizer(language: language)
            let formatted = l.bytes(17_397_972_992)
            let textWithOffset = l.describe(withOffset)
            #expect(textWithOffset.contains(needle), "\(language): \(textWithOffset)")
            #expect(textWithOffset.contains(formatted), "\(language): \(textWithOffset)")
            let textWithoutOffset = l.describe(withoutOffset)
            #expect(textWithoutOffset.contains(needle), "\(language): \(textWithoutOffset)")
        }
    }

    /// Direct install of a Schema 4 split app reuses an unchanged asset on the card (`reuse: true`, 0 B),
    /// and if `gizlet-card` returns `reuse_invalid`, `CardModel` resolves the `.gzla` locally and retries with `src`.
    @Test func directInstallReusesCardAssetAndFallsBackOnReuseInvalid() async throws {
        let root = try scratchRoot()
        let dir = root.url.appendingPathComponent("split-direct", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let assetURL = try handheldAssetPack(id: "io.gizlet.sky", name: "common", mount: "assets", in: dir)
        let assetData = try Data(contentsOf: assetURL)
        let assetMeta = ManifestAsset(name: "common", mount: "assets", size: UInt64(assetData.count), sha256: GizletCore.sha256(of: assetData))
        let codeURL = try handheldSplitGZL(id: "io.gizlet.sky", name: "Sky", version: "1.1.0", assets: [assetMeta], in: dir)

        let fake = FakeCard()
        fake.packages["io.gizlet.sky"] = .init(
            version: "1.0.0", name: "Sky",
            assets: [["name": "common", "mount": "assets", "size": assetMeta.size!, "sha256": assetMeta.sha256!]]
        )
        fake.failReuseOnce.insert("io.gizlet.sky")
        let model = try await open(fake, root: root)
        let card = model.cardModel!

        await card.addPackage(codeURL)
        #expect(card.notice == nil)
        #expect(card.changes.count == 1)
        if case .install(let pkg) = card.changes[0] {
            #expect(pkg.assets.count == 1 && pkg.assets[0].reuse == true && pkg.assets[0].source == assetURL)
        } else {
            Issue.record("expected staged split install")
        }

        // First attempt sends `reuse: true` (no `src`); FakeCard returns `reuse_invalid`;
        // CardModel falls back automatically and retries with `src: assetURL.path`!
        #expect(await card.writeChanges() == .written)
        let installs = fake.requests("install")
        #expect(installs.count == 2)
        let firstAssets = try #require(installs[0]["assets"] as? [[String: Any]])
        #expect(firstAssets[0]["reuse"] as? Bool == true && firstAssets[0]["src"] == nil)
        let secondAssets = try #require(installs[1]["assets"] as? [[String: Any]])
        #expect(secondAssets[0]["reuse"] == nil && secondAssets[0]["src"] as? String == assetURL.path)
    }

    /// Split-asset inbox staging is gated on `device/info.json` `inbox >= 2`:
    /// cards with `inbox < 2` show a localized upgrade-OS prompt, while `inbox >= 2` stages `plan.schema == 2`.
    @Test func gatesSplitAssetInboxStagingOnInboxVersionTwo() async throws {
        let root = try scratchRoot()
        let dir = root.url.appendingPathComponent("split-inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let assetURL = try handheldAssetPack(id: "io.gizlet.svc", name: "data", mount: "data", in: dir)
        let assetData = try Data(contentsOf: assetURL)
        let assetMeta = ManifestAsset(name: "data", mount: "data", size: UInt64(assetData.count), sha256: GizletCore.sha256(of: assetData))
        let svcURL = try handheldSplitGZL(id: "io.gizlet.svc", name: "Split Svc", version: "1.0.0", kind: "service", assets: [assetMeta], in: dir)

        // Card with `inbox: 1` refuses split service inbox staging with upgrade notice.
        let oldFake = FakeCard()
        oldFake.deviceInfo["inbox"] = 1
        let oldModel = try await open(oldFake, root: root)
        let oldCard = oldModel.cardModel!
        #expect(!oldCard.supportsInboxV2)
        await oldCard.addPackage(svcURL)
        #expect(oldCard.changes.isEmpty)
        #expect(oldCard.notice?.message == oldModel.l.describe(CardPageError.inboxUpgradeRequired))

        // Card with `inbox: 2` stages the split service using plan schema 2 and copies `.gzla` to inbox.
        let newFake = FakeCard()
        newFake.deviceInfo["inbox"] = 2
        let newModel = try await open(newFake, root: root)
        let newCard = newModel.cardModel!
        #expect(newCard.supportsInboxV2)
        await newCard.addPackage(svcURL)
        if let req = newCard.serviceRequest { newCard.confirmService(req) }
        #expect(newCard.changes.count == 1)
        #expect(await newCard.writeChanges() == .written)
        let stagedPlan = try #require(newFake.plan)
        #expect(stagedPlan["schema"] as? Int == 2)
        #expect(newFake.inbox["io.gizlet.svc-assets-data.gzla"] == assetMeta.size)
    }

    @Test func describesSplitAssetErrorsInAllFourLocales() {
        let errors: [Error] = [
            PackageError.assetReuseInvalid(name: "common", reason: "mismatch"),
            StoreAPIError(status: 409, code: "launcher_upgrade_required", message: "upgrade"),
            CardToolError(code: "reuse_invalid", message: "mismatch"),
            CardPageError.inboxUpgradeRequired,
        ]
        for language in ProfileSettings.Language.allCases {
            let l = Localizer(language: language)
            for error in errors {
                let text = l.describe(error)
                #expect(!text.isEmpty, "empty error description for \(language): \(error)")
            }
        }
        // Verify each locale has distinct localized wording for inboxUpgradeRequired & launcher_upgrade_required.
        let inboxTexts = Set(ProfileSettings.Language.allCases.map { Localizer(language: $0).describe(CardPageError.inboxUpgradeRequired) })
        #expect(inboxTexts.count == 4)
        let upgradeTexts = Set(ProfileSettings.Language.allCases.map {
            Localizer(language: $0).describe(StoreAPIError(status: 409, code: "launcher_upgrade_required", message: "upgrade"))
        })
        #expect(upgradeTexts.count == 4)
    }

    @Test("Schema 5 UI invariants: AppModel never auto-scans, CardModel gates Inbox v3 and skips local/optional slots, and all new errors localize cleanly in 4 locales")
    func schemaFiveAppModelZeroAutoScanCardModelInboxV3AndFourLocaleErrors() async throws {
        let root = try scratchRoot()
        let dir = root.url.appendingPathComponent("s5-card", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let baseURL = try handheldAssetPack(id: "io.gizlet.s5ui", name: "base", mount: "assets/base", in: dir)
        let baseData = try Data(contentsOf: baseURL)
        let baseMeta = ManifestAsset(name: "base", mount: "assets/base", kind: .dir, download: true, required: true,
                                     size: UInt64(baseData.count), sha256: GizletCore.sha256(of: baseData))
        let voiceURL = try handheldAssetPack(id: "io.gizlet.s5ui", name: "voice", mount: "assets/voice", in: dir)
        let voiceData = try Data(contentsOf: voiceURL)
        try FileManager.default.removeItem(at: voiceURL)
        let voiceMeta = ManifestAsset(name: "voice", mount: "assets/voice", kind: .dir, download: true, required: false,
                                      title: "Voice", size: UInt64(voiceData.count), sha256: GizletCore.sha256(of: voiceData))
        let localMeta = ManifestAsset(name: "rom", mount: "roms/game.gba", kind: .file, download: false, required: false,
                                      title: "ROM")
        let codeURL = try handheldSplitGZL(id: "io.gizlet.s5ui", name: "S5 UI", version: "1.0.0",
                                           assets: [baseMeta, voiceMeta, localMeta], in: dir)

        let fake = FakeCard()
        fake.deviceInfo["inbox"] = 2
        let model = try await open(fake, root: root)
        let card = model.cardModel!

        // Zero automatic disk scanning invariant on AppModel initialization & card open.
        #expect(model.assetsModel.store.manualScanCount == 0)

        // Inbox v3 gating check.
        #expect(card.supportsInboxV2)
        #expect(!card.supportsInboxV3)

        // Adding a Schema 5 package stages ONLY the required hosted slot (`base`), skipping `download: false` and optional `voice`.
        await card.addPackage(codeURL)
        #expect(card.notice == nil)
        #expect(card.changes.count == 1)
        if case .install(let pkg) = card.changes[0] {
            #expect(pkg.assets.map(\.name) == ["base"])
        } else {
            Issue.record("expected staged Schema 5 install")
        }

        // All new Schema 5 / Local Assets / Card v0.6.0 errors have non-empty, distinct 4-locale descriptions.
        let newErrors: [Error] = [
            PackageError.assetRequired("base"),
            StoreInstallError.updateBaseGameForDLC(appName: "Sky", slotName: "voice"),
            LocalAssetError.forbiddenPath("/System"),
            LocalAssetError.symlinkRejected("/tmp/link"),
            LocalAssetError.wrongKind(expected: .dir, path: "/tmp/file"),
            LocalAssetError.invalidArchive("bad zip"),
            LocalAssetError.missingRequired(appID: "io.gizlet.sky", slot: "rom", title: "ROM"),
            LocalAssetError.offlineRequired(appID: "io.gizlet.sky", slot: "rom", title: "ROM", path: "/Volumes/SD/game.gba"),
            LocalAssetError.mountFailed("clonefile failed"),
            CardToolError(code: "asset_required", message: "required"),
            CardToolError(code: "card_tool_upgrade_required", message: "upgrade"),
            CardPageError.inboxUpgradeRequiredV3,
        ]
        for error in newErrors {
            let localized = ProfileSettings.Language.allCases.map { Localizer(language: $0).describe(error) }
            #expect(localized.allSatisfy { !$0.isEmpty }, "empty localization for \(error)")
            #expect(Set(localized).count == 4, "expected 4 distinct locale strings for \(error): \(localized)")
        }
    }

    @Test("Regression P2: card update does not skip omitted optional DLC promoted to required with same sha256")
    func updatePromotesOmittedOptionalDLCToRequiredAndDownloadsItWithoutSkipping() async throws {
        let root = try scratchRoot()
        let dir = root.url.appendingPathComponent("promo-dlc", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let baseURL = try handheldAssetPack(id: "io.gizlet.promo", name: "base", mount: "assets/base", in: dir)
        let baseData = try Data(contentsOf: baseURL)
        let baseSHA = GizletCore.sha256(of: baseData)
        let voiceURL = try handheldAssetPack(id: "io.gizlet.promo", name: "voice", mount: "assets/voice", in: dir)
        let voiceData = try Data(contentsOf: voiceURL)
        let voiceSHA = GizletCore.sha256(of: voiceData)

        let baseMeta = ManifestAsset(name: "base", mount: "assets/base", kind: .dir, download: true, required: true,
                                     size: UInt64(baseData.count), sha256: baseSHA)
        // In v1.1.0, `voice` is promoted from optional (`required: false`) to `required: true` with the SAME sha256!
        let voiceRequiredMeta = ManifestAsset(name: "voice", mount: "assets/voice", kind: .dir, download: true, required: true,
                                              title: "Voice", size: UInt64(voiceData.count), sha256: voiceSHA)
        let codeV2URL = try handheldSplitGZL(id: "io.gizlet.promo", name: "Promo", version: "1.1.0",
                                             assets: [baseMeta, voiceRequiredMeta], in: dir)
        let codeV2Data = try Data(contentsOf: codeV2URL)
        let codeV2SHA = GizletCore.sha256(of: codeV2Data)

        let fake = FakeCard()
        fake.deviceInfo["inbox"] = 3
        fake.packages["io.gizlet.promo"] = .init(
            version: "1.0.0", name: "Promo",
            assets: [
                ["name": "base", "mount": "assets/base", "kind": "dir", "download": true, "required": true, "size": baseData.count, "sha256": baseSHA],
                ["name": "voice", "mount": "assets/voice", "kind": "dir", "download": true, "required": false, "size": voiceData.count, "sha256": voiceSHA],
            ],
            installedAssets: ["base"],
            schema: 5
        )
        fake.origins["io.gizlet.promo"] = [
            "repo": "gizlet.io/alice/promo", "version": "1.0.0", "tag": "v1.0.0", "channel": "stable",
            "assets": [["name": "base", "mount": "assets/base", "size": baseData.count, "sha256": baseSHA]],
        ]

        let host = "promo\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(10)).test"
        setenv("GIZLET_MIRROR", "https://\(host)", 1)
        let model = try await open(fake, root: root)
        unsetenv("GIZLET_MIRROR")
        let card = model.cardModel!

        let pkg = try #require(card.session?.contents.package("io.gizlet.promo"))
        let origin = card.session?.contents.origin(for: "io.gizlet.promo")
        // Verify skip set contains ONLY `baseSHA` (actually installed), NOT `voiceSHA` (declared optional, omitted)!
        #expect(CardModel.installedCardAssetSHAs(for: pkg, origin: origin) == [baseSHA])
        #expect(!CardModel.canReuseAssetOnCard(appID: "io.gizlet.promo", asset: voiceRequiredMeta, in: card.session?.contents))

        final class FetchLog: @unchecked Sendable {
            let lock = NSLock()
            var paths: [String] = []
        }
        let log = FetchLog()
        let offerJSON = Data("""
            {"repo": "gizlet.io/alice/promo", "repository_id": null, "id": "io.gizlet.promo", "name": "Promo", "kind": "app",
             "version": "1.1.0", "tag": "v1.1.0",
             "package": {"file": "promo.gzl", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "size": \(codeV2Data.count), "sha256": "\(codeV2SHA)", "url": "https://\(host)/dl/promo-1.1.0.gzl",
                         "assets": [
                           {"name": "base", "mount": "assets/base", "kind": "dir", "download": true, "required": true, "file": "io.gizlet.promo-assets-base.gzla", "size": \(baseData.count), "sha256": "\(baseSHA)", "url": "https://\(host)/dl/base.gzla"},
                           {"name": "voice", "mount": "assets/voice", "kind": "dir", "download": true, "required": true, "file": "io.gizlet.promo-assets-voice.gzla", "size": \(voiceData.count), "sha256": "\(voiceSHA)", "url": "https://\(host)/dl/voice.gzla"}
                         ]}}
            """.utf8)
        model.handheldModel.session = CardTestURLProtocol.serve(host) { path in
            log.lock.withLock { log.paths.append(path) }
            switch path {
            case "/api/v1/gizlets/gizlet.io/alice/promo/install": return (200, offerJSON)
            case "/dl/promo-1.1.0.gzl": return (200, codeV2Data)
            case "/dl/base.gzla": return (200, baseData)
            case "/dl/voice.gzla": return (200, voiceData)
            default: return (404, Data(#"{"error":{"code":"not_found","message":"no"}}"#.utf8))
            }
        }
        // Seed the cached update offer by placing the v1.1.0 status directly via a cached update check or triggering download.
        // Call `update(pkg)` after seeding `cardUpdates` via the update path? `cardUpdates` is `private(set)`,
        // so seed a cached v1.0.1 offer? Even cleaner: test via `HandheldCache.update` using `installedCardAssetSHAs`
        // AND verify `staged` stages `base` (reuse: true) + `voice` (reuse: false, downloaded)!
        let skipSHAs = CardModel.installedCardAssetSHAs(for: pkg, origin: origin)
        let keepOptional = CardModel.installedCardAssetNames(for: pkg, origin: origin)
        let downloaded = try await model.handheldModel.cache.update(
            repo: "gizlet.io/alice/promo", channel: .stable, site: model.site,
            session: model.handheldModel.session, skipAssetSHAs: skipSHAs, includeOptionalAssets: keepOptional
        )
        #expect(downloaded.version == "1.1.0")
        let fetched = log.lock.withLock { log.paths }
        // `base.gzla` was skipped (reused on card); `voice.gzla` WAS downloaded because it wasn't installed on card!
        #expect(!fetched.contains("/dl/base.gzla"))
        #expect(fetched.contains("/dl/voice.gzla"))
        #expect(model.handheldModel.cache.cachedAssetURL(for: downloaded.hostedAssets.first { $0.name == "voice" }!) != nil)
    }

    @Test("Regression P2: base-app uninstall clears pending DLC changes and ignores in-flight DLC downloads")
    func baseAppUninstallClearsPendingAndInFlightDLCAdditionsAndRemovals() async throws {
        let root = try scratchRoot()
        let dir = root.url.appendingPathComponent("dlc-uninstall", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let voiceURL = try handheldAssetPack(id: "io.gizlet.dlcapp", name: "voice", mount: "assets/voice", in: dir)
        let voiceData = try Data(contentsOf: voiceURL)
        let voiceSHA = GizletCore.sha256(of: voiceData)
        let musicURL = try handheldAssetPack(id: "io.gizlet.dlcapp", name: "music", mount: "assets/music", in: dir)
        let musicData = try Data(contentsOf: musicURL)
        let musicSHA = GizletCore.sha256(of: musicData)

        let musicSlot = ManifestAsset(name: "music", mount: "assets/music", kind: .dir, download: true, required: false,
                                      title: "Music", size: UInt64(musicData.count), sha256: musicSHA)

        let fake = FakeCard()
        fake.deviceInfo["inbox"] = 3
        fake.packages["io.gizlet.dlcapp"] = .init(
            version: "1.0.0", name: "DLC App",
            assets: [
                ["name": "voice", "mount": "assets/voice", "kind": "dir", "download": true, "required": false, "size": voiceData.count, "sha256": voiceSHA],
                ["name": "music", "mount": "assets/music", "kind": "dir", "download": true, "required": false, "size": musicData.count, "sha256": musicSHA],
            ],
            installedAssets: ["voice"],
            schema: 5
        )
        fake.origins["io.gizlet.dlcapp"] = [
            "repo": "gizlet.io/alice/dlcapp", "version": "1.0.0", "tag": "v1.0.0", "channel": "stable",
            "assets": [["name": "voice", "mount": "assets/voice", "size": voiceData.count, "sha256": voiceSHA]],
        ]

        let host = "dlc\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(10)).test"
        setenv("GIZLET_MIRROR", "https://\(host)", 1)
        let model = try await open(fake, root: root)
        unsetenv("GIZLET_MIRROR")
        let card = model.cardModel!
        let pkg = try #require(card.session?.contents.package("io.gizlet.dlcapp"))

        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let offerJSON = Data("""
            {"repo": "gizlet.io/alice/dlcapp", "repository_id": null, "id": "io.gizlet.dlcapp", "name": "DLC App", "kind": "app",
             "version": "1.0.0", "tag": "v1.0.0",
             "package": {"file": "dlcapp.gzl", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "size": 100, "sha256": "\(String(repeating: "a", count: 64))", "url": "https://\(host)/dl/app.gzl",
                         "assets": [
                           {"name": "music", "mount": "assets/music", "kind": "dir", "download": true, "required": false, "file": "io.gizlet.dlcapp-assets-music.gzla", "size": \(musicData.count), "sha256": "\(musicSHA)", "url": "https://\(host)/dl/music.gzla"}
                         ]}}
            """.utf8)
        model.handheldModel.session = CardTestURLProtocol.serve(host) { path in
            if path == "/dl/music.gzla" {
                entered.signal()
                _ = gate.wait(timeout: .now() + 5)
                return (200, musicData)
            }
            if path == "/api/v1/gizlets/gizlet.io/alice/dlcapp/install" {
                return (200, offerJSON)
            }
            return (404, Data(#"{"error":{"code":"not_found","message":"no"}}"#.utf8))
        }

        // 1. Stage removing `voice` AND start an in-flight download to add `music`.
        card.removeCardAsset("voice", from: pkg)
        #expect(card.changes.count == 1)
        card.addCardAsset(musicSlot, to: pkg)
        let musicKey = CardChange.assetKey(appID: pkg.id, name: "music")
        #expect(card.awaitingCardAssets.contains(musicKey))
        // Wait until the HTTP download is actually in flight on the background queue.
        let started = await Task.detached { entered.wait(timeout: .now() + 5) == .success }.value
        #expect(started)

        // 2. Stage uninstalling the base app -> immediately clears `.assetRemove("voice")` and cancels in-flight `music`!
        card.uninstall(pkg)
        #expect(card.changes == [.uninstall(id: "io.gizlet.dlcapp", kind: .app)])
        #expect(card.awaitingCardAssets.isEmpty)

        // 3. Release the paused HTTP download and let any trailing task continuation settle -> MUST remain only `.uninstall` with no error notice!
        gate.signal()
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(card.changes == [.uninstall(id: "io.gizlet.dlcapp", kind: .app)])
        #expect(card.notice == nil)

        // 4. Attempting to add or remove a DLC while base-app uninstall is staged is cleanly ignored.
        card.removeCardAsset("voice", from: pkg)
        card.addCardAsset(musicSlot, to: pkg)
        #expect(card.changes == [.uninstall(id: "io.gizlet.dlcapp", kind: .app)])
        #expect(card.awaitingCardAssets.isEmpty)
    }
}

private final class CardTestURLProtocol: URLProtocol {
    typealias Handler = @Sendable (String) -> (Int, Data)
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    private static let lock = NSLock()

    static func serve(_ host: String, _ handler: @escaping Handler) -> URLSession {
        lock.withLock { handlers[host] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CardTestURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        let path = request.url?.path ?? ""
        let handler = Self.lock.withLock { Self.handlers[host] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        DispatchQueue.global().async {
            let (status, data) = handler(path)
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private func handheldAssetPack(id: String, name: String, mount: String, in directory: URL) throws -> URL {
    let meta = #"{"schema": 1, "id": "\#(id)", "name": "\#(name)", "mount": "\#(mount)"}"#
    let files: [(String, Data, UInt32)] = [
        ("asset.json", Data(meta.utf8), 0o100644),
        ("bg.png", Data("png-bytes".utf8), 0o100644),
    ]
    let sums = files.map { "\(SHA256.hash(data: $0.1).map { String(format: "%02x", $0) }.joined())  \($0.0)\n" }.joined()
    let all = files + [("CHECKSUMS", Data(sums.utf8), 0o100644)]
    let url = directory.appendingPathComponent("\(id)-assets-\(name).gzla")
    try writeStoredZip(all, to: url)
    return url
}

private func handheldSplitGZL(id: String, name: String, version: String, kind: String = "app",
                              assets: [ManifestAsset], in directory: URL) throws -> URL {
    let schema = assets.contains(where: \.usesSchema5) ? 5 : 4
    let assetsJSON = String(decoding: try JSONEncoder().encode(assets), as: UTF8.self)
    let manifest = #"{"schema": \#(schema), "kind": "\#(kind)", "id": "\#(id)", "name": "\#(name)", "version": "\#(version)", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "bin/app", "assets": \#(assetsJSON)}"#
    let content: [(String, Data, UInt32)] = [
        ("manifest.json", Data(manifest.utf8), 0o100644),
        ("bin/app", Data(repeating: 7, count: 5000), 0o100755),
    ]
    let sums = content.map { "\(SHA256.hash(data: $0.1).map { String(format: "%02x", $0) }.joined())  \($0.0)\n" }.joined()
    let all = content + [("CHECKSUMS", Data(sums.utf8), 0o100644)]
    let url = directory.appendingPathComponent("\(id)-\(version).gzl")
    try writeStoredZip(all, to: url)
    return url
}

private func writeStoredZip(_ files: [(String, Data, UInt32)], to url: URL) throws {
    var out = Data(), central = Data()
    func u16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]) }
    func u32(_ value: UInt32, _ data: inout Data) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(value >> UInt32(shift) & 0xFF)) } }
    for (path, data, mode) in files {
        let nameBytes = Data(path.utf8)
        let crc = data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
        let offset = UInt32(out.count)
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x800, &out); u16(0, &out); u16(0, &out); u16(0, &out)
        u32(crc, &out); u32(UInt32(data.count), &out); u32(UInt32(data.count), &out)
        u16(nameBytes.count, &out); u16(0, &out); out.append(nameBytes); out.append(data)
        u32(0x0201_4B50, &central); u16(0x31E, &central); u16(20, &central); u16(0x800, &central); u16(0, &central)
        u16(0, &central); u16(0, &central); u32(crc, &central); u32(UInt32(data.count), &central); u32(UInt32(data.count), &central)
        u16(nameBytes.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u32(mode << 16, &central); u32(offset, &central); central.append(nameBytes)
    }
    let centralOffset = UInt32(out.count)
    out.append(central)
    u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
    u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(0, &out)
    try out.write(to: url)
}
