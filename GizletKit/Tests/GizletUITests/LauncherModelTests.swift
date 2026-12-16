import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

/// A fresh data folder for one test.
func scratchRoot(_ name: String = #function) throws -> DataRoot {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("gizlet-ui-tests-\(name.filter { $0.isLetter || $0.isNumber })-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return DataRoot(url: url)
}

/// A model of a scratch folder, in English.
@MainActor func englishModel(_ root: DataRoot) -> AppModel {
    let model = AppModel(root: root)
    model.update { $0.language = .english }
    return model
}

func card(_ name: String = "disk9", gizlet: Bool = true, writable: Bool = true) -> DiskInfo {
    DiskInfo(bsdName: name, mediaName: "SD Card", vendor: "SanDisk", model: nil, size: 32_000_000_000, blockSize: 512,
             isRemovable: true, isEjectable: true, isInternal: false, isWritable: writable, protocolName: "Secure Digital",
             isVirtual: false, isSynthesized: false, appearanceTime: 1,
             volumes: gizlet ? [VolumeInfo(bsdName: "\(name)s1", name: "GIZLETBOOT", kind: "msdos", mountPoint: nil)] : [])
}

/// A downloaded image of release `tag` for `board`, as the Launcher keeps one.
func cacheImage(in root: DataRoot, board: String = "gameconsole/r36s", tag: String = "v0.5.1") throws {
    let folder = root.launcher.appendingPathComponent("os-images/\(board)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = UUID()
    let image = Data(count: 4096)
    try image.write(to: folder.appendingPathComponent("\(file.uuidString).img"))
    let receipt = #"{"file": "\#(file.uuidString)", "tag": "\#(tag)", "size": 4096, "sha256": "\#(GizletCore.sha256(of: image))", "isGizletR36S": true}"#
    try Data(receipt.utf8).write(to: folder.appendingPathComponent("current.json"))
}

func launcherLog(_ root: DataRoot) -> String {
    (try? String(contentsOf: root.device.appendingPathComponent("launcher.log"), encoding: .utf8)) ?? ""
}

@Suite(.serialized) @MainActor struct AppModelLifetimeTests {
    /// SwiftUI makes scenes again whenever what their parent read changes:
    /// making one must never make a model, or each model made makes the next.
    @Test func scenesMakeNoModel() {
        let before = AppModel.made
        for _ in 0..<5 { _ = GizletScene() }
        #expect(AppModel.made == before)
    }

    /// The app's one model, made once.
    @Test func sharedIsOneModel() throws {
        let root = try scratchRoot()
        setenv("GIZLET_PREFIX", root.url.path, 1)
        defer { unsetenv("GIZLET_PREFIX") }
        // Never the real data folder: the prefix must be in effect before the model is made.
        try #require(DataRoot.standard() == root)
        let before = AppModel.made
        let first = AppModel.shared
        let second = AppModel.shared
        #expect(first === second)
        #expect(AppModel.made - before <= 1)
        _ = GizletScene()
        #expect(AppModel.shared === first)
        #expect(launcherLog(first.root).components(separatedBy: "Gizlet Launcher ").count - 1 <= 1)
    }

    /// A model starts nothing until `start()`, and nothing it made keeps it alive.
    @Test func aModelThatIsDroppedGoes() throws {
        let root = try scratchRoot()
        weak var gone: AppModel?
        do {
            let model = AppModel(root: root)
            gone = model
        }
        #expect(gone == nil)
        #expect(launcherLog(root).components(separatedBy: "Gizlet Launcher ").count - 1 == 1)
    }

    @Test func aTimerGoesWithItsOwner() {
        var watch: RepeatingMainTimer? = RepeatingMainTimer(interval: 60) {}
        let timer = watch!.underlying
        #expect(timer.isValid)
        watch = nil
        #expect(!timer.isValid)
    }
}

@MainActor @Test func uninstallRefreshesStoreAndLibraryAndKeepsTheStoreFavorite() throws {
    let root = try scratchRoot()
    let model = englishModel(root)
    let summary = try JSONDecoder().decode(StoreSummary.self, from: Data(#"{"repo":"github.com/dev/snail","id":"dev.example.snail","name":"Snail"}"#.utf8))
    let manifest = #"{"id":"\#(summary.appID)","name":"Snail","version":"1.0.0","target":"\#(model.platform.primaryTarget)","tier":"lite","entry":"bin/snail"}"#
    let package = uiTestPackage(manifest: manifest)
    let file = root.url.appendingPathComponent("snail.gzl")
    try package.write(to: file)
    let origin = StoreOrigin(repo: summary.repo, repositoryID: 7, version: "1.0.0", tag: "v1.0.0", sha256: sha256(of: package))
    let app = try model.library.install(file, expectedID: summary.appID, origin: origin, isRunning: { _ in false })
    model.refreshApps()
    model.update { $0.favorites = [app.id] }
    let save = model.profileStore.saveDirectory(for: app.id).appendingPathComponent("progress")
    try writeAtomically(Data([17]), to: save)
    #expect(model.storeModel.installed(summary) == app)
    #expect(model.visibleApps == [app])

    model.uninstall(app.id)

    #expect(model.notice == nil)
    #expect(model.storeModel.installed(summary) == nil)
    #expect(model.visibleApps.isEmpty)
    #expect(model.origin(of: app.id) == nil)
    #expect(!FileManager.default.fileExists(atPath: app.directory.path))
    #expect(try Data(contentsOf: save) == Data([17]))
    #expect(model.isFavorite(app.id))
    #expect(model.handheldModel.records[app.id]?.repo == summary.repo)

    model.importPackage(file)
    #expect(model.storeModel.installed(summary)?.id == app.id)
    #expect(model.origin(of: app.id) == nil)
    model.uninstall(app.id)
    #expect(model.notice == nil)
    #expect(model.isFavorite(app.id))
    #expect(model.handheldModel.records[app.id]?.repo == summary.repo)
}

@MainActor @Test func launchSharesContentAcrossProfilesAndKeepsSavesSeparate() async throws {
    let root = try scratchRoot()
    let model = englishModel(root)
    let first = model.profile
    let second = try model.profiles.create(name: "Second")
    let id = "dev.example.reader"
    let package = root.apps.appendingPathComponent(id, isDirectory: true)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    let manifest = #"{"schema":1,"id":"\#(id)","name":"Reader","version":"1.0.0","target":"\#(model.platform.primaryTarget)","tier":"lite","entry":"read"}"#
    try Data(manifest.utf8).write(to: package.appendingPathComponent("manifest.json"))
    let script = """
        #!/bin/sh
        set -eu
        test -d "$GIZLET_SHARED_DIR"
        printf '%s' "$GIZLET_SHARED_DIR" > "$GIZLET_SAVE_DIR/path"
        printf '%s' "$GIZLET_PROFILE_ID" >> "$GIZLET_SHARED_DIR/readers"
        """
    let entry = package.appendingPathComponent("read")
    try Data(script.utf8).write(to: entry)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
    let app = try #require(model.library.app(id))
    let shared = root.device.appendingPathComponent("shared/\(id)", isDirectory: true)
    for profile in [first, second] {
        model.switchProfile(profile.id)
        model.launch(app)
        try #require(model.notice == nil)
        for _ in 0..<200 {
            if !model.runningApps.isRunning(id) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.runningApps.isRunning(id))
        let saves = root.profiles.appendingPathComponent("\(profile.id)/apps/\(id)/path")
        #expect(try String(contentsOf: saves, encoding: .utf8) == shared.path)
    }
    model.deleteProfile(first.id)
    #expect(!FileManager.default.fileExists(atPath: model.profiles.directory(first.id).path))
    #expect(try String(contentsOf: shared.appendingPathComponent("readers"), encoding: .utf8) == first.id + second.id)
}

@Suite(.serialized) @MainActor struct UpdateSystemRequestTests {
    /// "Update System…" is never a silent no-op: a request that cannot start says why, and logs it.
    @Test func aCardThatIsNotGizletOSSaysSo() throws {
        let root = try scratchRoot()
        try cacheImage(in: root)
        let model = englishModel(root)
        model.cardModel.requestSystemUpdate(card(gizlet: false))
        #expect(model.cardModel.confirming == nil)
        #expect(model.cardModel.notice?.message.contains("not a Gizlet OS card") == true)
        #expect(launcherLog(root).contains("Card: Update System requested for disk9."))
        #expect(launcherLog(root).contains("Card: Update System for disk9 refused: This is not a Gizlet OS card"))
    }

    @Test func aDiskThatCannotBeWrittenSaysSo() throws {
        let root = try scratchRoot()
        try cacheImage(in: root)
        let model = englishModel(root)
        model.cardModel.requestSystemUpdate(card(writable: false))
        #expect(model.cardModel.confirming == nil)
        #expect(model.cardModel.notice?.message == "This disk cannot be written: write-protected.")
    }

    @Test func noDownloadedImageSaysSo() async throws {
        let root = try scratchRoot()
        let model = englishModel(root)
        model.cardModel.requestSystemUpdate(card())
        #expect(model.cardModel.confirming == nil)
        #expect(model.cardModel.notice?.message.contains("No Gizlet OS image is on this Mac") == true)
        // The change in the Apps tab says so too, rather than doing nothing.
        model.cardModel.notice = nil
        let added = await model.cardModel.toggleSystem()
        #expect(!added)
        #expect(model.cardModel.notice?.message.contains("No Gizlet OS image is on this Mac") == true)
    }

    /// With an image and a Gizlet OS card, it asks to confirm, in the log too.
    @Test func aGizletCardWithAnImageAsksToConfirm() throws {
        let root = try scratchRoot()
        try cacheImage(in: root, tag: "v0.5.1")
        let model = englishModel(root)
        let disk = card()
        model.cardModel.requestSystemUpdate(disk)
        #expect(model.cardModel.notice == nil)
        #expect(model.cardModel.confirming == .updateSystem(disk))
        #expect(launcherLog(root).contains("Card: asking to confirm the update of disk9 to Gizlet OS v0.5.1."))
    }

    /// The alert's button runs after dismissing it has cleared `confirming`;
    /// it passes the confirmation it showed, which still runs. (Here the disk
    /// is not attached, so it stops at the identity check, in the log.)
    @Test func aConfirmationRunsAfterTheAlertIsDismissed() async throws {
        let root = try scratchRoot()
        try cacheImage(in: root)
        let model = englishModel(root)
        let disk = card()
        model.cardModel.requestSystemUpdate(disk)
        let shown = try #require(model.cardModel.confirming)
        model.cardModel.confirming = nil
        await model.cardModel.confirm(shown)
        #expect(launcherLog(root).contains("Card: disk9 changed before the confirmation; nothing was written."))
        #expect(model.cardModel.phase != .idle)
    }

    @Test func aServiceIsAddedAfterTheAlertIsDismissed() throws {
        let root = try scratchRoot()
        let model = englishModel(root)
        let request = CardModel.ServiceRequest(name: "Sync", change: nil, favorite: "io.example.sync")
        model.cardModel.serviceRequest = request
        model.cardModel.serviceRequest = nil
        model.cardModel.confirmService(request)
        #expect(model.cardModel.checkedServices.contains("io.example.sync"))
    }
}

@MainActor @Test("Regression P2: archive import reserves app against concurrent launch and refuses while running")
func archiveImportReservesAppAgainstConcurrentLaunchAndRefusesWhileRunning() async throws {
    let root = try scratchRoot()
    let model = englishModel(root)
    let id = "dev.example.importlock"
    let package = root.apps.appendingPathComponent(id, isDirectory: true)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)

    let slot = ManifestAsset(name: "gamedata", mount: "assets/data", kind: .dir, download: false, required: true, title: "Game Data")
    let manifest = #"{"schema":5,"kind":"app","id":"\#(id)","name":"ImportLock","version":"1.0.0","target":"\#(model.platform.primaryTarget)","tier":"lite","entry":"run","assets":[{"name":"gamedata","mount":"assets/data","kind":"dir","download":false,"required":true,"title":"Game Data"}]}"#
    try Data(manifest.utf8).write(to: package.appendingPathComponent("manifest.json"))
    let script = """
        #!/bin/sh
        set -eu
        cp "assets/data/ver.txt" "$GIZLET_SAVE_DIR/seen.txt"
        sleep 30
        """
    let entry = package.appendingPathComponent("run")
    try Data(script.utf8).write(to: entry)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
    let app = try #require(model.library.app(id))

    let zipV1 = root.url.appendingPathComponent("v1.zip")
    let zipV2 = root.url.appendingPathComponent("v2.zip")
    try writeStoredArchive([("ver.txt", Data("v1".utf8))], to: zipV1)
    try writeStoredArchive([("ver.txt", Data("v2".utf8))], to: zipV2)

    // 1. Hold import mid-flight while reserved: concurrent `model.launch(app)` MUST be refused without mounting or launching!
    let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()
    let (releaseStream, releaseContinuation) = AsyncStream<Void>.makeStream()
    model.assetsModel.onImportArchiveReserved = {
        enteredContinuation.yield()
        enteredContinuation.finish()
        for await _ in releaseStream { break }
    }
    let importTask = Task { await model.assetsModel.importArchive(app: app, slot: slot, url: zipV1) }
    for await _ in enteredStream { break }
    #expect(model.runningApps.isReserved(id))
    #expect(model.busyApps.contains(id))

    model.launch(app)
    #expect(!model.runningApps.isRunning(id))
    #expect(model.notice != nil)
    #expect(!FileManager.default.fileExists(atPath: app.directory.appendingPathComponent("assets/data").path))

    // Finish v1 import cleanly.
    releaseContinuation.yield()
    releaseContinuation.finish()
    await importTask.value
    model.assetsModel.onImportArchiveReserved = nil
    #expect(!model.runningApps.isReserved(id))
    #expect(!model.busyApps.contains(id))
    model.notice = nil

    // 2. Launch the app with v1 mounted; while it is running, importing v2 MUST be refused without disturbing mounted v1!
    model.launch(app)
    #expect(model.notice == nil)
    #expect(model.runningApps.isRunning(id))
    defer { model.stop(id) }

    let seenFile = model.profileStore.saveDirectory(for: id).appendingPathComponent("seen.txt")
    for _ in 0..<200 {
        if FileManager.default.fileExists(atPath: seenFile.path) { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect((try? String(contentsOf: seenFile, encoding: .utf8)) == "v1")
    let mountedVer = app.directory.appendingPathComponent("assets/data/ver.txt")
    #expect(try String(contentsOf: mountedVer, encoding: .utf8) == "v1")

    await model.assetsModel.importArchive(app: app, slot: slot, url: zipV2)
    #expect(model.notice != nil)
    #expect(try String(contentsOf: mountedVer, encoding: .utf8) == "v1")
    #expect(try String(contentsOf: root.userAssetDirectory(for: id, slot: "gamedata").appendingPathComponent("ver.txt"), encoding: .utf8) == "v1")

    model.stop(id)
    for _ in 0..<200 {
        if !model.runningApps.isRunning(id) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
}

private func writeStoredArchive(_ files: [(String, Data)], to url: URL) throws {
    var out = Data(), central = Data()
    func u16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]) }
    func u32(_ value: UInt32, _ data: inout Data) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(value >> UInt32(shift) & 0xFF)) } }
    for (name, body) in files {
        let nameData = Data(name.utf8)
        let crc = crc32(body)
        let offset = UInt32(out.count)
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x800, &out); u16(0, &out); u16(0, &out); u16(0, &out)
        u32(crc, &out); u32(UInt32(body.count), &out); u32(UInt32(body.count), &out)
        u16(nameData.count, &out); u16(0, &out); out.append(nameData); out.append(body)
        u32(0x0201_4B50, &central); u16(0x31E, &central); u16(20, &central); u16(0x800, &central); u16(0, &central)
        u16(0, &central); u16(0, &central); u32(crc, &central); u32(UInt32(body.count), &central); u32(UInt32(body.count), &central)
        u16(nameData.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u32(0o100644 << 16, &central); u32(offset, &central); central.append(nameData)
    }
    let centralOffset = UInt32(out.count)
    out.append(central)
    u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
    u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(0, &out)
    try out.write(to: url)
}
