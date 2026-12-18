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
}
