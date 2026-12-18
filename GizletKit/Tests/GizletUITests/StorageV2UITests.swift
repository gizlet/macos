import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

@Suite(.serialized) @MainActor struct StorageV2UITests {
    @Test func localizesAntiDowngradeErrorInAllLanguages() {
        for language in [ProfileSettings.Language.english, .chinese, .japanese, .traditionalChinese] {
            let l = Localizer(language: language)
            let text = l.describe(FlashError.updateImageTooOldForFourPartition)
            #expect(!text.isEmpty)
            #expect(text.contains("4"))
        }
        let en = Localizer(language: .english).describe(FlashError.updateImageTooOldForFourPartition)
        #expect(en.contains("4-partition"))
        #expect(en.contains("Erase and Write"))
    }

    @Test func formatsStorageLabelsForFourPartitionAndLegacyHandhelds() {
        let systemVol = HandheldInfo.Storage(id: "data", path: "/var/lib/gizlet", fs: "ext4", free: 2 << 30, total: 4 << 30)
        let tf1Vol = HandheldInfo.Storage(id: "tf1", path: "/media/tf1", fs: "exfat", free: 50 << 30, total: 60 << 30)
        let tf2Vol = HandheldInfo.Storage(id: "tf2", path: "/media/tf2", fs: "exfat", free: 10 << 30, total: 16 << 30)

        let en = Localizer(language: .english)
        // Legacy 3-partition handheld (no separate TF1 volume)
        #expect(en.handheldStorageRowLabel(systemVol, hasSeparateTF1: false) == "Storage")
        #expect(!en.handheldStorageChip(systemVol, hasSeparateTF1: false).hasPrefix("System "))
        // 4-partition storage-v2 handheld
        #expect(en.handheldStorageRowLabel(systemVol, hasSeparateTF1: true) == "System storage")
        #expect(en.handheldStorageRowLabel(tf1Vol, hasSeparateTF1: true) == "TF1 user storage")
        #expect(en.handheldStorageRowLabel(tf2Vol, hasSeparateTF1: true) == "TF2 card")
        #expect(en.handheldStorageChip(systemVol, hasSeparateTF1: true).hasPrefix("System "))
        #expect(en.handheldStorageChip(tf1Vol, hasSeparateTF1: true).hasPrefix("TF1 "))
        #expect(en.handheldStorageChip(tf2Vol, hasSeparateTF1: true).hasPrefix("TF2 "))
        #expect(en.handheldPlaceName(HandheldInfo.Place(id: "tf1", path: "/media/tf1")).contains("GIZLETDATA"))

        // Verify all 4 locales return distinct non-empty labels for system vs TF1
        for language in [ProfileSettings.Language.english, .chinese, .japanese, .traditionalChinese] {
            let l = Localizer(language: language)
            let sysRow = l.handheldStorageRowLabel(systemVol, hasSeparateTF1: true)
            let tf1Row = l.handheldStorageRowLabel(tf1Vol, hasSeparateTF1: true)
            let tf2Row = l.handheldStorageRowLabel(tf2Vol, hasSeparateTF1: true)
            #expect(!sysRow.isEmpty && !tf1Row.isEmpty && !tf2Row.isEmpty)
            #expect(sysRow != tf1Row && tf1Row != tf2Row)
            #expect(l.handheldStorageChip(systemVol, hasSeparateTF1: true) != l.handheldStorageChip(tf1Vol, hasSeparateTF1: true))
            #expect(!l.handheldPlaceName(HandheldInfo.Place(id: "tf1", path: "/media/tf1")).isEmpty)
        }
    }

    @Test func opensFourPartitionCardAndRefusesLegacySystemUpdateProactively() async throws {
        let root = try scratchRoot()

        // Cache a legacy image (without storage-v2 in p1/features) in OSImageCache using `current.json`.
        let imagesRoot = root.launcher.appendingPathComponent("os-images/rockchip/rk3326", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesRoot, withIntermediateDirectories: true)
        var legacyImg = Data(count: 3 << 20)
        // Minimal MBR + FAT16 with features="card-inbox\n" (no storage-v2)
        for (i, b) in [UInt8(0x30), 0x50, 0x33, 0x36].enumerated() { legacyImg[440 + i] = b }
        func putLE(_ v: UInt32, at off: Int) { for i in 0..<4 { legacyImg[off + i] = UInt8(truncatingIfNeeded: v >> UInt32(i * 8)) } }
        func put16(_ v: UInt16, at off: Int) { legacyImg[off] = UInt8(v & 0xFF); legacyImg[off + 1] = UInt8(v >> 8) }
        legacyImg[446 + 4] = 0x0e; putLE(64, at: 446 + 8); putLE(128, at: 446 + 12)
        legacyImg[462 + 4] = 0x83; putLE(192, at: 462 + 8); putLE(3904, at: 462 + 12)
        legacyImg[478 + 4] = 0x83; putLE(4096, at: 478 + 8); putLE(2048, at: 478 + 12)
        legacyImg[510] = 0x55; legacyImg[511] = 0xAA
        let bootOff = 64 * 512
        put16(512, at: bootOff + 11); legacyImg[bootOff + 13] = 1; put16(1, at: bootOff + 14)
        legacyImg[bootOff + 16] = 2; put16(16, at: bootOff + 17); put16(1, at: bootOff + 22)
        put16(0xFFF8, at: bootOff + 512); put16(0xFFFF, at: bootOff + 514); put16(0xFFFF, at: bootOff + 516)
        let rootOff = bootOff + 1536
        legacyImg.replaceSubrange(rootOff..<(rootOff + 11), with: Array("FEATURES   ".utf8))
        legacyImg[rootOff + 11] = 0x20; put16(2, at: rootOff + 26); putLE(11, at: rootOff + 28)
        legacyImg.replaceSubrange((bootOff + 2048)..<(bootOff + 2048 + 11), with: Array("card-inbox\n".utf8))

        let fileUUID = UUID()
        let imageURL = imagesRoot.appendingPathComponent("\(fileUUID.uuidString).img")
        try legacyImg.write(to: imageURL)
        let imageSHA = sha256(of: legacyImg)
        let meta = """
        {"file":"\(fileUUID.uuidString)","tag":"v0.22.4","size":\(legacyImg.count),"sha256":"\(imageSHA)","isGizletR36S":true}
        """
        try Data(meta.utf8).write(to: imagesRoot.appendingPathComponent("current.json"))

        let app = AppModel(root: root)
        app.update { $0.language = .english }
        let card = app.cardModel!

        let disk = DiskInfo(
            bsdName: "disk9",
            mediaName: "SD Card",
            size: 64 << 30,
            blockSize: 512,
            isRemovable: true,
            isEjectable: true,
            isInternal: false,
            isWritable: true,
            protocolName: "Secure Digital",
            isVirtual: false,
            isSynthesized: false,
            appearanceTime: 1,
            volumes: [
                VolumeInfo(bsdName: "disk9s1", name: "GIZLETBOOT", mountPoint: nil),
                VolumeInfo(bsdName: "disk9s4", name: "GIZLETDATA", mountPoint: nil),
            ]
        )
        let layout4 = CardLayout(bootStart: 16 << 20, bootBytes: 64 << 20,
                                 dataStart: 336 << 20, dataBytes: 4096 << 20,
                                 diskSignature: CardLayout.diskSignature,
                                 userDataStart: (336 + 4096) << 20,
                                 userDataBytes: (65536 - 336 - 4096) << 20)
        let fake = FakeCard()
        try await card.attach(disk: disk, layout: layout4,
                              boot: BootInfo(model: "R36S V30", features: [BootInfo.cardInbox, BootInfo.cardInstall, BootInfo.storageV2]),
                              client: CardToolClient(transport: fake))

        #expect(card.session?.isFourPartition == true)
        #expect(card.session?.supportsStorageV2 == true)
        #expect(card.session?.layout.userDataBytes == (65536 - 336 - 4096) << 20)

        // Attempting to stage the legacy v0.22.4 system update on a 4-partition card is proactively refused!
        let staged = await card.toggleSystem()
        #expect(!staged)
        #expect(card.change(for: CardChange.systemKey) == nil)
        #expect(card.notice?.message == Localizer(language: .english).describe(FlashError.updateImageTooOldForFourPartition))
    }

    private func makeFourPartitionFixture(in root: DataRoot, tag: String, features: String,
                                          includeBundle: Bool = false) throws -> (AppModel, DiskInfo, CardLayout) {
        let imagesRoot = root.launcher.appendingPathComponent("os-images/rockchip/rk3326", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesRoot, withIntermediateDirectories: true)
        var img = Data(count: 3 << 20)
        for (i, b) in [UInt8(0x30), 0x50, 0x33, 0x36].enumerated() { img[440 + i] = b }
        func putLE(_ v: UInt32, at off: Int) { for i in 0..<4 { img[off + i] = UInt8(truncatingIfNeeded: v >> UInt32(i * 8)) } }
        func put16(_ v: UInt16, at off: Int) { img[off] = UInt8(v & 0xFF); img[off + 1] = UInt8(v >> 8) }
        img[446 + 4] = 0x0e; putLE(64, at: 446 + 8); putLE(128, at: 446 + 12)
        img[462 + 4] = 0x83; putLE(192, at: 462 + 8); putLE(3904, at: 462 + 12)
        img[478 + 4] = 0x83; putLE(4096, at: 478 + 8); putLE(2048, at: 478 + 12)
        img[510] = 0x55; img[511] = 0xAA
        let bootOff = 64 * 512
        put16(512, at: bootOff + 11); img[bootOff + 13] = 1; put16(1, at: bootOff + 14)
        img[bootOff + 16] = 2; put16(16, at: bootOff + 17); put16(1, at: bootOff + 22)
        put16(0xFFF8, at: bootOff + 512); put16(0xFFFF, at: bootOff + 514); put16(0xFFFF, at: bootOff + 516)
        let rootOff = bootOff + 1536
        let featData = Data(features.utf8)
        img.replaceSubrange(rootOff..<(rootOff + 11), with: Array("FEATURES   ".utf8))
        img[rootOff + 11] = 0x20; put16(2, at: rootOff + 26); putLE(UInt32(featData.count), at: rootOff + 28)
        img.replaceSubrange((bootOff + 2048)..<(bootOff + 2048 + featData.count), with: featData)

        let fileUUID = UUID()
        let imageURL = imagesRoot.appendingPathComponent("\(fileUUID.uuidString).img")
        try img.write(to: imageURL)
        let imageSHA = sha256(of: img)
        let meta = """
        {"file":"\(fileUUID.uuidString)","tag":"\(tag)","size":\(img.count),"sha256":"\(imageSHA)","isGizletR36S":true}
        """
        try Data(meta.utf8).write(to: imagesRoot.appendingPathComponent("current.json"))

        if includeBundle {
            let bundleDir = root.launcher.appendingPathComponent("os-bundles/\(tag)", isDirectory: true)
            try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
            let runtime = Data("runtime".utf8)
            let launcher = Data("launcher".utf8)
            try runtime.write(to: bundleDir.appendingPathComponent("runtime.sqfs"))
            try launcher.write(to: bundleDir.appendingPathComponent("launcher.gizlet"))
            try Data("{}".utf8).write(to: bundleDir.appendingPathComponent("manifest.json"))
            try Data("sig".utf8).write(to: bundleDir.appendingPathComponent("manifest.json.sig"))
            let receipt = """
            {"tag":"\(tag)","bytes":\(runtime.count + launcher.count),"files":[{"path":"runtime.sqfs","sha256":"\(sha256(of: runtime))","bytes":\(runtime.count)},{"path":"launcher.gizlet","sha256":"\(sha256(of: launcher))","bytes":\(launcher.count)}]}
            """
            try Data(receipt.utf8).write(to: bundleDir.appendingPathComponent("receipt.json"))
        }

        let app = AppModel(root: root)
        app.update { $0.language = .english }
        let disk = DiskInfo(
            bsdName: "disk9",
            mediaName: "SD Card",
            size: 64 << 30,
            blockSize: 512,
            isRemovable: true,
            isEjectable: true,
            isInternal: false,
            isWritable: true,
            protocolName: "Secure Digital",
            isVirtual: false,
            isSynthesized: false,
            appearanceTime: 1,
            volumes: [
                VolumeInfo(bsdName: "disk9s1", name: "GIZLETBOOT", mountPoint: nil),
                VolumeInfo(bsdName: "disk9s4", name: "GIZLETDATA", mountPoint: nil),
            ]
        )
        let layout4 = CardLayout(bootStart: 16 << 20, bootBytes: 64 << 20,
                                 dataStart: 336 << 20, dataBytes: 4096 << 20,
                                 diskSignature: CardLayout.diskSignature,
                                 userDataStart: (336 + 4096) << 20,
                                 userDataBytes: (65536 - 336 - 4096) << 20)
        return (app, disk, layout4)
    }

    @Test func toggleSystemMarksPreparingSystemBusyWhileAwaitingFeatures() async throws {
        let root = try scratchRoot()
        let (app, disk, layout4) = try makeFourPartitionFixture(in: root, tag: "v0.22.4", features: "card-inbox\n")
        let card = app.cardModel!
        app.section = .card
        try await card.attach(disk: disk, layout: layout4,
                              boot: BootInfo(model: "R36S V30", features: [BootInfo.cardInbox, BootInfo.storageV2]),
                              client: CardToolClient(transport: FakeCard()))

        var featureContinuation: CheckedContinuation<Set<String>, Never>?
        app.flashModel.readImageFeatures = { _ in
            await withCheckedContinuation { continuation in
                featureContinuation = continuation
            }
        }

        let task = Task { await card.toggleSystem() }
        while featureContinuation == nil { await Task.yield() }

        // While suspended reading image features, preparingSystem and isBusy MUST be true.
        #expect(card.preparingSystem)
        #expect(card.isBusy)

        // A concurrent toggleSystem() call is refused as already preparing.
        let concurrent = await card.toggleSystem()
        #expect(!concurrent)
        #expect(card.notice?.message == "The system update is being prepared already.")

        // Leaving the page defers closing instead of tearing down the session mid-preparation.
        card.pageChanged(to: .discover)
        #expect(card.session != nil)

        // Complete the feature read as a legacy image; toggleSystem returns false and clears preparingSystem.
        featureContinuation?.resume(returning: [BootInfo.cardInbox])
        let staged = await task.value
        #expect(!staged)
        #expect(!card.preparingSystem)
        #expect(card.change(for: CardChange.systemKey) == nil)
    }

    @Test func toggleSystemDiscardsStaleResultWhenSessionTornDownDuringFeatureCheck() async throws {
        let root = try scratchRoot()
        let (app, disk, layout4) = try makeFourPartitionFixture(in: root, tag: "v0.24.0",
                                                                features: "card-inbox\nstorage-v2\n",
                                                                includeBundle: true)
        let card = app.cardModel!
        app.section = .card
        try await card.attach(disk: disk, layout: layout4,
                              boot: BootInfo(model: "R36S V30", features: [BootInfo.cardInbox, BootInfo.storageV2]),
                              client: CardToolClient(transport: FakeCard()))

        var featureContinuation: CheckedContinuation<Set<String>, Never>?
        app.flashModel.readImageFeatures = { _ in
            await withCheckedContinuation { continuation in
                featureContinuation = continuation
            }
        }

        let task = Task { await card.toggleSystem() }
        while featureContinuation == nil { await Task.yield() }
        #expect(card.preparingSystem)

        // Card is physically removed while suspended awaiting features -> lost() tears down the session.
        card.diskDisappeared(disk.bsdName)
        #expect(card.session == nil)
        #expect(card.notice?.title == "The card was removed")

        // Resuming with valid storage-v2 features MUST NOT stage a system change or overwrite notice.
        featureContinuation?.resume(returning: [BootInfo.cardInbox, BootInfo.storageV2])
        let staged = await task.value
        #expect(!staged)
        #expect(!card.preparingSystem)
        #expect(card.change(for: CardChange.systemKey) == nil)
        #expect(card.pendingSystemImage == nil)
        #expect(card.notice?.title == "The card was removed")
    }
}
