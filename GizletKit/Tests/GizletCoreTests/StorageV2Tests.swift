import Foundation
@testable import GizletCore
import Testing

@Suite struct StorageV2Tests {
    private static let ext4ProfilesUUID: [UInt8] = [
        0xce, 0xf5, 0x8f, 0x4f, 0xa7, 0xa3, 0x40, 0xac,
        0x9c, 0xb3, 0xbd, 0x8d, 0x89, 0xaa, 0xb6, 0x5f,
    ]

    private func setLE(_ value: UInt64, at offset: Int, in data: inout Data, bytes: Int) {
        for i in 0..<bytes {
            data[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
        }
    }

    /// Builds a compact Gizlet OS raw image (3 MiB: p1 FAT16 at 32 KiB, p2 at 96 KiB, p3 ext4 at 2 MiB)
    /// with optional `features` text in `p1/features`, optional ext4 superblock sizing, and optional MBR p4.
    private func makeImage(
        totalBytes: Int = 3 << 20,
        signature: UInt32 = CardLayout.diskSignature,
        features: String? = "card-inbox\ncard-install\nstorage-v2\n",
        p3Sectors: UInt32 = 2048,
        p4: (type: UInt8, start: UInt32, sectors: UInt32)? = nil,
        ext4FreeBlocks: UInt32 = 30_000
    ) -> Data {
        var img = Data(count: totalBytes)
        let bootOffset = 64 * 512      // sector 64 (32 KiB), 128 sectors (64 KiB)
        let dataOffset = 2 << 20       // sector 4096 (2 MiB)

        setLE(UInt64(signature), at: 440, in: &img, bytes: 4)
        for (entry, type, start, count) in [
            (446, UInt8(0x0e), UInt32(64), UInt32(128)),
            (462, UInt8(0x83), UInt32(192), UInt32(3904)),
            (478, UInt8(0x83), UInt32(4096), p3Sectors),
        ] {
            img[entry + 4] = type
            setLE(UInt64(start), at: entry + 8, in: &img, bytes: 4)
            setLE(UInt64(count), at: entry + 12, in: &img, bytes: 4)
        }
        if let p4 {
            img[494 + 4] = p4.type
            setLE(UInt64(p4.start), at: 494 + 8, in: &img, bytes: 4)
            setLE(UInt64(p4.sectors), at: 494 + 12, in: &img, bytes: 4)
        }
        img[510] = 0x55
        img[511] = 0xAA

        // Minimal valid FAT16 in p1: sectorSize=512, spc=1, reserved=1, fats=2, rootEntries=16, fatSectors=1
        setLE(512, at: bootOffset + 11, in: &img, bytes: 2)
        img[bootOffset + 13] = 1
        setLE(1, at: bootOffset + 14, in: &img, bytes: 2)
        img[bootOffset + 16] = 2
        setLE(16, at: bootOffset + 17, in: &img, bytes: 2)
        setLE(1, at: bootOffset + 22, in: &img, bytes: 2)

        let fat1 = bootOffset + 512
        let root = bootOffset + 1536
        let fatData = bootOffset + 2048
        setLE(0xFFF8, at: fat1, in: &img, bytes: 2)
        setLE(0xFFFF, at: fat1 + 2, in: &img, bytes: 2)
        if let features {
            let bytes = Data(features.utf8)
            img.replaceSubrange(root..<(root + 11), with: Array("FEATURES   ".utf8))
            img[root + 11] = 0x20
            setLE(2, at: root + 26, in: &img, bytes: 2)
            setLE(UInt64(bytes.count), at: root + 28, in: &img, bytes: 4)
            setLE(0xFFFF, at: fat1 + 2 * 2, in: &img, bytes: 2)
            img.replaceSubrange(fatData..<(fatData + bytes.count), with: bytes)
        }

        // Valid ext4 superblock at p3 + 1024 (matching CardGrowthTests geometry + Gizlet profiles UUID).
        let sb = dataOffset + 1024
        setLE(32768, at: sb + 0x04, in: &img, bytes: 4)
        setLE(1638, at: sb + 0x08, in: &img, bytes: 4)
        setLE(UInt64(ext4FreeBlocks), at: sb + 0x0C, in: &img, bytes: 4)
        setLE(2, at: sb + 0x18, in: &img, bytes: 4) // 4 KiB blocks
        setLE(32768, at: sb + 0x20, in: &img, bytes: 4)
        setLE(8192, at: sb + 0x28, in: &img, bytes: 4)
        setLE(0xEF53, at: sb + 0x38, in: &img, bytes: 2)
        setLE(256, at: sb + 0x58, in: &img, bytes: 2)
        setLE(0x80, at: sb + 0x60, in: &img, bytes: 4) // 64-bit
        img.replaceSubrange((sb + 104)..<(sb + 120), with: Self.ext4ProfilesUUID)
        return img
    }

    // MARK: 1. 3-Partition & 4-Partition MBR Parsing

    @Test func parsesLegacyThreePartitionAndV2FourPartitionMBRs() throws {
        // Legacy 3-partition MBR
        let legacy = makeImage(features: "card-inbox\n", p4: nil)
        let layout3 = try CardLayout.parse(mbr: legacy.prefix(512), capacity: UInt64(legacy.count))
        #expect(!layout3.isFourPartition)
        #expect(layout3.userDataStart == nil)
        #expect(layout3.userDataBytes == nil)
        #expect(layout3.bootStart == 64 * 512)
        #expect(layout3.dataStart == 4096 * 512)
        #expect(layout3.dataBytes == 2048 * 512)

        // 4-partition MBR (across RK3326, H700, A133)
        for sig in [CardLayout.diskSignature, CardLayout.h700DiskSignature, CardLayout.a133DiskSignature] {
            let v2 = makeImage(
                totalBytes: 5 << 20,
                signature: sig,
                features: "card-inbox\nstorage-v2\n",
                p3Sectors: 2048,
                p4: (type: 0x07, start: 6144, sectors: 4096)
            )
            let layout4 = try CardLayout.parse(mbr: v2.prefix(512), capacity: UInt64(v2.count))
            #expect(layout4.diskSignature == sig)
            #expect(layout4.isFourPartition)
            #expect(layout4.userDataStart == 6144 * 512)
            #expect(layout4.userDataBytes == 4096 * 512)
        }
    }

    @Test func rejectsCorruptOrUnsupportedPartition4Entries() {
        let capacity: UInt64 = 5 << 20

        // Unsupported partition type (FAT32 0x0B, Linux 0x83)
        for badType: UInt8 in [0x0B, 0x0C, 0x83, 0x05] {
            let img = makeImage(totalBytes: Int(capacity), p4: (type: badType, start: 6144, sectors: 4096))
            #expect(throws: FlashError.self) {
                try CardLayout.parse(mbr: img.prefix(512), capacity: capacity)
            }
        }

        // Overlapping partition 4 (starts before p3 end = 4096 + 2048 = 6144)
        let overlapping = makeImage(totalBytes: Int(capacity), p4: (type: 0x07, start: 6143, sectors: 2048))
        #expect(throws: FlashError.self) {
            try CardLayout.parse(mbr: overlapping.prefix(512), capacity: capacity)
        }

        // Zero sectors with type 0x07
        let zeroSectors = makeImage(totalBytes: Int(capacity), p4: (type: 0x07, start: 6144, sectors: 0))
        #expect(throws: FlashError.self) {
            try CardLayout.parse(mbr: zeroSectors.prefix(512), capacity: capacity)
        }

        // Exceeds disk capacity
        let outOfBounds = makeImage(totalBytes: Int(capacity), p4: (type: 0x07, start: 6144, sectors: 10_000))
        #expect(throws: FlashError.self) {
            try CardLayout.parse(mbr: outOfBounds.prefix(512), capacity: capacity)
        }

        // Non-zero garbage in entry 4 with type 0x00
        var garbage = makeImage(totalBytes: Int(capacity), p4: nil)
        garbage[494] = 0x80
        #expect(throws: FlashError.self) {
            try CardLayout.parse(mbr: garbage.prefix(512), capacity: capacity)
        }
    }

    @Test func bootInfoDetectsStorageV2Feature() {
        let legacy = BootInfo(features: BootInfo.features(Data("card-inbox\ncard-install\n".utf8)))
        #expect(!legacy.supportsStorageV2)
        let v2 = BootInfo(features: BootInfo.features(Data("card-inbox\nstorage-v2\n".utf8)))
        #expect(v2.supportsStorageV2)
    }

    // MARK: 2. CardUpdate Matrix (3-part / 4-part x legacy / storage-v2 + Anti-Downgrade)

    private func runKeepDataUpdate(image: Data, card: Data, in dir: URL) throws -> Data {
        let imageURL = try write(image, to: dir, name: "update-\(UUID().uuidString).img")
        let cardURL = try write(card, to: dir, name: "card-\(UUID().uuidString).img")
        let prepared = PreparedImage(url: imageURL, size: UInt64(image.count), sha256: sha256(of: image),
                                     isGizletR36S: true, releaseTag: nil)
        let fd = open(cardURL.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }
        try CardWriter().write(prepared, to: fd, blockSize: 512, capacity: UInt64(card.count), keepData: true) { _, _, _ in }
        return try Data(contentsOf: cardURL)
    }

    @Test func cardUpdateSupportsAllValidCombinationsAndBlocksDowngrade() throws {
        let dir = try temporaryDirectory()
        let dataOffset = 2 << 20
        let bootMarkerOffset = 64 * 512 + 4096

        var v2Image = makeImage(features: "card-inbox\ncard-install\nstorage-v2\n")
        v2Image[bootMarkerOffset] = 0x22

        var legacyImage = makeImage(features: "card-inbox\ncard-install\n")
        legacyImage[bootMarkerOffset] = 0x11

        // 1. 3-part card + storage-v2 image -> PASS
        var card3 = makeImage(totalBytes: 4 << 20, features: "card-inbox\n", p3Sectors: 4096, p4: nil)
        card3[dataOffset + 2048] = 0xAA
        let res3v2 = try runKeepDataUpdate(image: v2Image, card: card3, in: dir)
        #expect(res3v2[bootMarkerOffset] == 0x22)
        #expect(res3v2[478..<510] == card3[478..<510])
        #expect(res3v2[dataOffset...] == card3[dataOffset...])

        // 2. 4-part card + storage-v2 image -> PASS, preserves BOTH p3 & p4 (including cross-SoC!)
        var card4 = makeImage(
            totalBytes: 6 << 20,
            signature: CardLayout.a133DiskSignature,
            features: "card-inbox\nstorage-v2\n",
            p3Sectors: 4096,
            p4: (type: 0x07, start: 8192, sectors: 4096)
        )
        card4[dataOffset + 2048] = 0xBB
        card4[(4 << 20) + 123] = 0xCC // byte inside p4 (sector 8192 = 4 MiB)
        let res4v2 = try runKeepDataUpdate(image: v2Image, card: card4, in: dir)
        #expect(res4v2[440..<444] == v2Image[440..<444]) // adopted target SoC disk signature
        #expect(res4v2[bootMarkerOffset] == 0x22)
        #expect(res4v2[478..<494] == card4[478..<494]) // p3 MBR entry preserved
        #expect(res4v2[494..<510] == card4[494..<510]) // p4 MBR entry preserved
        #expect(res4v2[dataOffset...] == card4[dataOffset...]) // p3 + p4 data untouched
        let parsed4 = try CardLayout.parse(mbr: res4v2.prefix(512), capacity: UInt64(res4v2.count))
        #expect(parsed4.isFourPartition)
        #expect(parsed4.userDataStart == 8192 * 512)
        #expect(parsed4.userDataBytes == 4096 * 512)

        // 3. 3-part card + legacy image -> PASS
        let res3legacy = try runKeepDataUpdate(image: legacyImage, card: card3, in: dir)
        #expect(res3legacy[bootMarkerOffset] == 0x11)
        #expect(res3legacy[478..<510] == card3[478..<510])
        #expect(res3legacy[dataOffset...] == card3[dataOffset...])

        // 4. 4-part card + legacy image (no storage-v2) -> REFUSED with anti-downgrade error, 0 bytes written!
        let card4URL = try write(card4, to: dir, name: "card4-protected.img")
        let legacyURL = try write(legacyImage, to: dir, name: "legacy-image.img")
        let preparedLegacy = PreparedImage(url: legacyURL, size: UInt64(legacyImage.count),
                                           sha256: sha256(of: legacyImage), isGizletR36S: true, releaseTag: "v0.22.4")
        let fd = open(card4URL.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(throws: FlashError.updateImageTooOldForFourPartition) {
            try CardWriter().write(preparedLegacy, to: fd, blockSize: 512,
                                   capacity: UInt64(card4.count), keepData: true) { _, _, _ in }
        }
        // Zero bytes written: card must remain byte-for-byte identical!
        #expect(try Data(contentsOf: card4URL) == card4)

        // 4b. 4-part card + image with missing features file -> also REFUSED, 0 bytes written!
        let noFeaturesImage = makeImage(features: nil)
        let noFeaturesURL = try write(noFeaturesImage, to: dir, name: "legacy-nofeatures.img")
        let preparedNoFeat = PreparedImage(url: noFeaturesURL, size: UInt64(noFeaturesImage.count),
                                           sha256: sha256(of: noFeaturesImage), isGizletR36S: true, releaseTag: nil)
        #expect(throws: FlashError.updateImageTooOldForFourPartition) {
            try CardWriter().write(preparedNoFeat, to: fd, blockSize: 512,
                                   capacity: UInt64(card4.count), keepData: true) { _, _, _ in }
        }
        #expect(try Data(contentsOf: card4URL) == card4)
    }

    @Test func cardUpdateRejectsCorruptPartition4WithoutWriting() throws {
        let dir = try temporaryDirectory()
        let v2Image = makeImage(features: "card-inbox\nstorage-v2\n")
        let badCard = makeImage(totalBytes: 6 << 20, p3Sectors: 4096, p4: (type: 0x0B, start: 8192, sectors: 2048))
        let cardURL = try write(badCard, to: dir, name: "bad-card4.img")
        let imgURL = try write(v2Image, to: dir, name: "v2-img.img")
        let prepared = PreparedImage(url: imgURL, size: UInt64(v2Image.count), sha256: sha256(of: v2Image),
                                     isGizletR36S: true, releaseTag: nil)
        let fd = open(cardURL.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(throws: FlashError.updateIncompatible) {
            try CardWriter().write(prepared, to: fd, blockSize: 512, capacity: UInt64(badCard.count), keepData: true) { _, _, _ in }
        }
        #expect(try Data(contentsOf: cardURL) == badCard)
    }

    // MARK: 3. CardGrowth, Sizing Thresholds & CardToolProcess.growArguments

    @Test func computesStorageV2TargetP3MiBThresholds() {
        let giB: UInt64 = 1 << 30
        #expect(CardGrowth.targetP3MiB(diskBytes: 4 * giB) == 1536)
        #expect(CardGrowth.targetP3MiB(diskBytes: 8 * giB) == 1536)
        #expect(CardGrowth.targetP3MiB(diskBytes: 10 * giB - 1) == 1536)
        #expect(CardGrowth.targetP3MiB(diskBytes: 10 * giB) == 2048)
        #expect(CardGrowth.targetP3MiB(diskBytes: 16 * giB) == 2048)
        #expect(CardGrowth.targetP3MiB(diskBytes: 24 * giB - 1) == 2048)
        #expect(CardGrowth.targetP3MiB(diskBytes: 24 * giB) == 4096)
        #expect(CardGrowth.targetP3MiB(diskBytes: 32 * giB) == 4096)
        #expect(CardGrowth.targetP3MiB(diskBytes: 64 * giB) == 4096)
        #expect(CardGrowth.targetP3MiB(diskBytes: 128 * giB) == 4096)
    }

    @Test func plansStorageV2PartitionsAndHandlesTinyDiskFallback() {
        let p3Start: UInt64 = 336 * 2048 // 336 MiB
        let p3Initial: UInt64 = 128 * 2048 // 128 MiB

        // 8 GiB card -> p3 = 1536 MiB, p4 = remainder (~6.1 GiB)
        let plan8 = CardGrowth.storageV2Plan(p3StartSector: p3Start, p3Sectors: p3Initial, diskBytes: 8 << 30)
        #expect(plan8.createsUserDataPartition)
        #expect(plan8.p3Bytes == 1536 << 20)
        #expect(plan8.p4StartSector == p3Start + 1536 * 2048)
        #expect((plan8.p4StartBytes ?? 0) % (1 << 20) == 0)
        #expect((plan8.p4Bytes ?? 0) == (8192 - 336 - 1536) << 20)

        // 16 GiB card -> p3 = 2048 MiB, p4 = remainder
        let plan16 = CardGrowth.storageV2Plan(p3StartSector: p3Start, p3Sectors: p3Initial, diskBytes: 16 << 30)
        #expect(plan16.createsUserDataPartition)
        #expect(plan16.p3Bytes == 2048 << 20)
        #expect((plan16.p4Bytes ?? 0) == (16384 - 336 - 2048) << 20)

        // 64 GiB card -> p3 = 4096 MiB, p4 = remainder (~59.6 GiB)
        let plan64 = CardGrowth.storageV2Plan(p3StartSector: p3Start, p3Sectors: p3Initial, diskBytes: 64 << 30)
        #expect(plan64.createsUserDataPartition)
        #expect(plan64.p3Bytes == 4096 << 20)
        #expect((plan64.p4Bytes ?? 0) == (65536 - 336 - 4096) << 20)

        // Tiny 2 GiB card: 2048 - 336 - 1536 = 176 MiB < 512 MiB -> no p4, p3 fills disk
        let planTiny = CardGrowth.storageV2Plan(p3StartSector: p3Start, p3Sectors: p3Initial, diskBytes: 2 << 30)
        #expect(!planTiny.createsUserDataPartition)
        #expect(planTiny.p4StartSector == nil)
        #expect(planTiny.p4Sectors == nil)
        #expect(planTiny.p3Bytes == (2048 - 336) << 20)
    }

    @Test func cardGrowthFreeBytesDistinguishesStorageV2AndLegacyImages() throws {
        let dir = try temporaryDirectory()
        let v2URL = try write(makeImage(features: "card-inbox\nstorage-v2\n"), to: dir, name: "v2.img")
        let legacyURL = try write(makeImage(features: "card-inbox\n"), to: dir, name: "legacy.img")
        let disk64GiB: UInt64 = 64 << 30

        // Storage-v2 image: freeBytes reflects p4 exFAT (~59.9 GiB), systemFreeBytes reflects capped p3 (~3.6 GiB)
        let v2UserFree = try #require(try CardGrowth.freeBytes(image: v2URL, diskBytes: disk64GiB))
        let v2SystemFree = try #require(try CardGrowth.systemFreeBytes(image: v2URL, diskBytes: disk64GiB))
        #expect(v2UserFree > 58 << 30)
        #expect(v2UserFree < 61 << 30)
        #expect(v2SystemFree > 3 << 30)
        #expect(v2SystemFree < 4 << 30)

        // Legacy image: freeBytes == systemFreeBytes == full-disk ext4 p3 (~60+ GiB)
        let legacyFree = try #require(try CardGrowth.freeBytes(image: legacyURL, diskBytes: disk64GiB))
        let legacySystemFree = try #require(try CardGrowth.systemFreeBytes(image: legacyURL, diskBytes: disk64GiB))
        #expect(legacyFree == legacySystemFree)
        #expect(legacyFree > 55 << 30)
    }

    @Test func cardToolGrowArgumentsEncodeOptionalTargetBytes() {
        #expect(CardToolProcess.growArguments(device: .descriptor(3)) == ["--fd", "3", "grow"])
        #expect(CardToolProcess.growArguments(device: .descriptor(3), targetBytes: 4096 << 20)
            == ["--fd", "3", "--target-bytes", "4294967296", "grow"])
        #expect(CardToolProcess.growArguments(device: .path("/dev/rdisk4"), targetBytes: 2048 << 20)
            == ["--device", "/dev/rdisk4", "--target-bytes", "2147483648", "grow"])
    }

    // MARK: 4. Pure-Swift ExFAT Formatter & CardPartitioning

    @Test func exfatClusterSizeTiersAndUpcaseTableAreSpecCompliant() throws {
        #expect(ExFATFormatter.sectorsPerClusterShift(forSectors: 100 << 11) == 3)   // 100 MiB -> 4 KiB
        #expect(ExFATFormatter.sectorsPerClusterShift(forSectors: 256 << 11) == 6)   // 256 MiB -> 32 KiB
        #expect(ExFATFormatter.sectorsPerClusterShift(forSectors: 16 << 21) == 6)    // 16 GiB -> 32 KiB
        #expect(ExFATFormatter.sectorsPerClusterShift(forSectors: 32 << 21) == 8)    // 32 GiB -> 128 KiB
        #expect(ExFATFormatter.sectorsPerClusterShift(forSectors: 128 << 21) == 8)   // 128 GiB -> 128 KiB

        let upcase = ExFATFormatter.UpcaseTable.shared
        #expect(!upcase.encoded.isEmpty)
        #expect(upcase.encoded.count % 2 == 0)
        #expect(upcase.checksum == ExFATFormatter.UpcaseTable.tableChecksum(upcase.encoded))

        // Decompress the encoded table and verify ASCII + non-ASCII mappings round-trip.
        var decoded = [UInt16](repeating: 0, count: 65536)
        for i in 0..<65536 { decoded[i] = UInt16(i) }
        var cp = 0
        var offset = 0
        while offset + 1 < upcase.encoded.count {
            let val = UInt16(upcase.encoded[offset]) | (UInt16(upcase.encoded[offset + 1]) << 8)
            offset += 2
            if val == 0xFFFF {
                #expect(offset + 1 < upcase.encoded.count)
                let run = Int(UInt16(upcase.encoded[offset]) | (UInt16(upcase.encoded[offset + 1]) << 8))
                offset += 2
                cp += run
            } else {
                #expect(cp < 65536)
                decoded[cp] = val
                cp += 1
            }
        }
        #expect(cp == 65536)
        for c in UInt16(UnicodeScalar("a").value)...UInt16(UnicodeScalar("z").value) {
            #expect(decoded[Int(c)] == c - 32)
        }
        #expect(decoded[Int(UnicodeScalar("é").value)] == UInt16(UnicodeScalar("É").value))
        #expect(upcase.nameHash("apps") == upcase.nameHash("APPS"))
        #expect(upcase.nameHash("shared") == upcase.nameHash("SHARED"))
        #expect(upcase.nameHash("apps") != upcase.nameHash("shared"))
    }

    @Test func createsAndFormatsPartition4ExFATWithAppsAndSharedDirectories() throws {
        let dir = try temporaryDirectory()
        // 16 MiB disk image: p1..p3 in first 3 MiB, leaving 13 MiB for p4 (use minimumBytes = 4 MiB in test).
        let diskBytes = 16 << 20
        let raw = makeImage(totalBytes: diskBytes, features: "card-inbox\nstorage-v2\n", p3Sectors: 2048, p4: nil)
        let cardURL = try write(raw, to: dir, name: "fresh-v2.img")

        let fixedDate = Date(timeIntervalSince1970: 1_776_000_000) // 2026-04-12 UTC
        let fd = open(cardURL.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }

        let part = try #require(try CardPartitioning.createAndFormatUserDataPartition(
            descriptor: fd,
            capacity: UInt64(diskBytes),
            blockSize: 512,
            minimumBytes: 4 << 20,
            volumeSerial: 0x1234_5678,
            date: fixedDate
        ))
        // p3 ends at sector 4096 + 2048 = 6144 (3 MiB, already 1 MiB aligned) -> p4 = 3 MiB ..< 16 MiB (13 MiB)
        #expect(part.startSector == 6144)
        #expect(part.sectors == UInt64(diskBytes / 512) - 6144)
        #expect(part.volumeSerial == 0x1234_5678)
        #expect(part.freeBytes > 10 << 20)

        // Idempotent: calling again on an already-4-partition disk returns nil without mutating MBR.
        let diskAfter = try Data(contentsOf: cardURL)
        let second = try CardPartitioning.createAndFormatUserDataPartition(
            descriptor: fd,
            capacity: UInt64(diskBytes),
            blockSize: 512,
            minimumBytes: 4 << 20
        )
        #expect(second == nil)
        #expect(try Data(contentsOf: cardURL) == diskAfter)

        // Verify MBR via CardLayout.parse
        let layout = try CardLayout.parse(mbr: diskAfter.prefix(512), capacity: UInt64(diskBytes))
        #expect(layout.isFourPartition)
        #expect(layout.userDataStart == part.startBytes)
        #expect(layout.userDataBytes == part.bytes)
        #expect(diskAfter[494 + 4] == 0x07)

        // Inspect exFAT partition bytes
        let p4Start = Int(part.startBytes)
        let p4 = Data(diskAfter[p4Start..<(p4Start + Int(part.bytes))])

        // Main Boot Region (0..11) == Backup Boot Region (12..23)
        let mainBoot = Data(p4[0..<(12 * 512)])
        let backupBoot = Data(p4[(12 * 512)..<(24 * 512)])
        #expect(mainBoot == backupBoot)
        #expect(String(decoding: mainBoot[3..<11], as: UTF8.self) == "EXFAT   ")
        #expect(mainBoot[510] == 0x55 && mainBoot[511] == 0xAA)
        #expect(mainBoot.u32(100) == 0x1234_5678)
        #expect(mainBoot.u16(104) == 0x0100)
        #expect(mainBoot[108] == 9)
        #expect(mainBoot[109] == 3) // 13 MiB < 256 MiB -> 4 KiB clusters

        // Extended boot sector signatures (sectors 1..8)
        for s in 1...8 {
            let base = s * 512
            #expect(mainBoot[base + 508] == 0x00)
            #expect(mainBoot[base + 509] == 0x00)
            #expect(mainBoot[base + 510] == 0x55)
            #expect(mainBoot[base + 511] == 0xAA)
        }

        // Boot checksum sector 11 matches computed checksum
        let expectedBootSum = ExFATFormatter.bootChecksum(Data(mainBoot[0..<(11 * 512)]))
        for i in stride(from: 0, to: 512, by: 4) {
            #expect(mainBoot.u32(11 * 512 + i) == expectedBootSum)
        }

        let fatOffset = Int(mainBoot.u32(80)) * 512
        let heapOffset = Int(mainBoot.u32(88)) * 512
        let rootCluster = Int(mainBoot.u32(96))
        let clusterBytes = 512 << Int(mainBoot[109])

        // FAT header + root cluster EOC
        #expect(p4.u32(fatOffset) == 0xFFFF_FFF8)
        #expect(p4.u32(fatOffset + 4) == 0xFFFF_FFFF)
        #expect(p4.u32(fatOffset + rootCluster * 4) == 0xFFFF_FFFF)

        // Root directory entries
        let rootOffset = heapOffset + (rootCluster - 2) * clusterBytes
        let rootDir = Data(p4[rootOffset..<(rootOffset + clusterBytes)])

        // Entry 0: Volume Label (0x83) == "GIZLETDATA"
        #expect(rootDir[0] == 0x83)
        #expect(rootDir[1] == 10)
        let labelUnits = (0..<10).map { rootDir.u16(2 + $0 * 2) }
        #expect(String(decoding: labelUnits, as: UTF16.self) == "GIZLETDATA")

        // Entry 1: Allocation Bitmap (0x81) at cluster 2
        #expect(rootDir[32] == 0x81)
        #expect(rootDir.u32(32 + 20) == 2)

        // Entry 2: Up-case Table (0x82)
        #expect(rootDir[64] == 0x82)
        #expect(rootDir.u32(64 + 4) == ExFATFormatter.UpcaseTable.shared.checksum)
        #expect(rootDir.u32(64 + 24) == UInt32(ExFATFormatter.UpcaseTable.shared.encoded.count))

        // Entries 3..5 ("apps") and 6..8 ("shared")
        for (idx, expectedName) in ["apps", "shared"].enumerated() {
            let base = (3 + idx * 3) * 32
            let entrySet = Data(rootDir[base..<(base + 96)])
            #expect(entrySet[0] == 0x85)
            #expect(entrySet[1] == 2)
            #expect(entrySet.u16(2) == ExFATFormatter.entrySetChecksum(entrySet))
            #expect(entrySet.u16(4) == 0x0010) // Directory attribute
            #expect(entrySet[32] == 0xC0)
            #expect(entrySet[32 + 3] == UInt8(expectedName.utf16.count))
            #expect(entrySet.u16(32 + 4) == ExFATFormatter.UpcaseTable.shared.nameHash(expectedName))
            #expect(entrySet.u32(32 + 8) == UInt32(clusterBytes))  // ValidDataLength == clusterBytes
            #expect(entrySet.u32(32 + 24) == UInt32(clusterBytes)) // DataLength == clusterBytes
            let dirCluster = Int(entrySet.u32(32 + 20))
            #expect(dirCluster > rootCluster)
            #expect(p4.u32(fatOffset + dirCluster * 4) == 0xFFFF_FFFF)
            let dirClusterOff = heapOffset + (dirCluster - 2) * clusterBytes
            if expectedName == "apps" {
                // `apps/` cluster is all zeros (empty exFAT dir has no '.' or '..')
                #expect(p4[dirClusterOff..<(dirClusterOff + clusterBytes)].allSatisfy { $0 == 0 })
            } else {
                // `shared/` contains `launcher/` -> `README.md`
                let sharedDir = Data(p4[dirClusterOff..<(dirClusterOff + clusterBytes)])
                let launcherSet = Data(sharedDir[0..<96])
                #expect(launcherSet[0] == 0x85)
                #expect(launcherSet.u16(2) == ExFATFormatter.entrySetChecksum(launcherSet))
                #expect(launcherSet.u16(4) == 0x0010)
                #expect(launcherSet[32 + 3] == 8)
                #expect(launcherSet.u16(32 + 4) == ExFATFormatter.UpcaseTable.shared.nameHash("launcher"))
                let launcherCluster = Int(launcherSet.u32(32 + 20))
                #expect(p4.u32(fatOffset + launcherCluster * 4) == 0xFFFF_FFFF)
                #expect(sharedDir[96...].allSatisfy { $0 == 0 })

                let launcherOff = heapOffset + (launcherCluster - 2) * clusterBytes
                let launcherDir = Data(p4[launcherOff..<(launcherOff + clusterBytes)])
                let readmeSet = Data(launcherDir[0..<96])
                #expect(readmeSet[0] == 0x85)
                #expect(readmeSet.u16(2) == ExFATFormatter.entrySetChecksum(readmeSet))
                #expect(readmeSet.u16(4) == 0x0020) // Regular file (Archive)
                #expect(readmeSet[32 + 3] == 9)
                #expect(readmeSet.u16(32 + 4) == ExFATFormatter.UpcaseTable.shared.nameHash("README.md"))
                let expectedLen = UInt32(ExFATFormatter.launcherReadmeData.count)
                #expect(readmeSet.u32(32 + 8) == expectedLen)
                #expect(readmeSet.u32(32 + 24) == expectedLen)
                let readmeCluster = Int(readmeSet.u32(32 + 20))
                #expect(p4.u32(fatOffset + readmeCluster * 4) == 0xFFFF_FFFF)
                #expect(launcherDir[96...].allSatisfy { $0 == 0 })

                let readmeOff = heapOffset + (readmeCluster - 2) * clusterBytes
                let readmeData = Data(p4[readmeOff..<(readmeOff + Int(expectedLen))])
                #expect(readmeData == ExFATFormatter.launcherReadmeData)
                #expect(p4[(readmeOff + Int(expectedLen))..<(readmeOff + clusterBytes)].allSatisfy { $0 == 0 })
            }
            // Name entry (0xC1)
            #expect(entrySet[64] == 0xC1)
            let nameUnits = (0..<expectedName.utf16.count).map { entrySet.u16(64 + 2 + $0 * 2) }
            #expect(String(decoding: nameUnits, as: UTF16.self) == expectedName)
        }
    }

    @Test func createAndFormatUserDataPartitionRespectsMinimumSizeAnd4KBlockSize() throws {
        let dir = try temporaryDirectory()

        // Too small for default 512 MiB minimum -> returns nil and leaves MBR untouched.
        let smallRaw = makeImage(totalBytes: 8 << 20, p3Sectors: 2048, p4: nil)
        let smallURL = try write(smallRaw, to: dir, name: "small.img")
        let smallFD = open(smallURL.path, O_RDWR)
        #expect(smallFD >= 0)
        defer { close(smallFD) }
        let skipped = try CardPartitioning.createAndFormatUserDataPartition(
            descriptor: smallFD,
            capacity: UInt64(smallRaw.count),
            blockSize: 4096
        )
        #expect(skipped == nil)
        #expect(try Data(contentsOf: smallURL) == smallRaw)

        // Works with 4096-byte disk sectors when above minimumBytes.
        let ok = try #require(try CardPartitioning.createAndFormatUserDataPartition(
            descriptor: smallFD,
            capacity: UInt64(smallRaw.count),
            blockSize: 4096,
            minimumBytes: 2 << 20,
            volumeSerial: 0xCAFE_BABE
        ))
        #expect(ok.volumeSerial == 0xCAFE_BABE)
        let mbr = try readBytes(smallFD, at: 0, count: 512, sector: 4096)
        let layout = try CardLayout.parse(mbr: mbr, capacity: UInt64(smallRaw.count))
        #expect(layout.isFourPartition)
    }

    @Test func rejectsCorruptedExFATMetadataAcrossEveryRegionBeforeCommittingMBR() throws {
        let dir = try temporaryDirectory()
        // 16 MiB disk -> 13 MiB p4 (4 KiB clusters, > 2048 clusters -> FAT > 8 KiB, so FAT tail > 0).
        let diskBytes = 16 << 20
        let baseImage = makeImage(totalBytes: diskBytes, features: "card-inbox\nstorage-v2\n", p3Sectors: 2048, p4: nil)

        struct CorruptionCase {
            let name: String
            let expectedLabelFragment: String
            let byteOffset: (ExFATFormatter.Geometry) -> UInt64
        }

        let cases: [CorruptionCase] = [
            CorruptionCase(name: "backup-boot", expectedLabelFragment: "boot region") { geom in
                geom.partitionOffset * 512 + 12 * 512 + 10
            },
            CorruptionCase(name: "fat-head", expectedLabelFragment: "exFAT FAT") { geom in
                geom.partitionOffset * 512 + UInt64(geom.fatOffset) * 512 + 8
            },
            CorruptionCase(name: "fat-tail", expectedLabelFragment: "FAT tail") { geom in
                let fatStart = geom.partitionOffset * 512 + UInt64(geom.fatOffset) * 512
                let fatEnd = fatStart + UInt64(geom.fatLength) * 512
                return fatEnd - 1
            },
            CorruptionCase(name: "bitmap", expectedLabelFragment: "allocation bitmap") { geom in
                geom.partitionOffset * 512 + geom.clusterOffset(2) + 1
            },
            CorruptionCase(name: "upcase", expectedLabelFragment: "up-case table") { geom in
                geom.partitionOffset * 512 + geom.clusterOffset(geom.upcaseStartCluster) + 16
            },
            CorruptionCase(name: "root-dir", expectedLabelFragment: "root directory") { geom in
                geom.partitionOffset * 512 + geom.clusterOffset(geom.rootCluster) + 4
            },
            CorruptionCase(name: "dir-apps", expectedLabelFragment: "directory apps") { geom in
                geom.partitionOffset * 512 + geom.clusterOffset(geom.directoryClusters[0]) + 128
            },
            CorruptionCase(name: "dir-shared", expectedLabelFragment: "directory shared") { geom in
                geom.partitionOffset * 512 + geom.clusterOffset(geom.directoryClusters[1]) + 256
            },
            CorruptionCase(name: "dir-launcher", expectedLabelFragment: "directory shared/launcher") { geom in
                geom.partitionOffset * 512 + geom.clusterOffset(geom.launcherCluster!) + 16
            },
            CorruptionCase(name: "file-launcher-readme", expectedLabelFragment: "shared/launcher/README.md") { geom in
                geom.partitionOffset * 512 + geom.clusterOffset(geom.launcherReadmeCluster!) + 16
            },
        ]

        for testCase in cases {
            let url = try write(baseImage, to: dir, name: "corrupt-\(testCase.name).img")
            let fd = open(url.path, O_RDWR)
            #expect(fd >= 0)
            defer { close(fd) }

            var caughtVerifyError: String?
            do {
                _ = try CardPartitioning.createAndFormatUserDataPartition(
                    descriptor: fd,
                    capacity: UInt64(diskBytes),
                    blockSize: 512,
                    minimumBytes: 4 << 20,
                    volumeSerial: 0x1122_3344,
                    beforeVerify: { geom in
                        // Ensure the test disk really exercises a non-empty FAT tail.
                        #expect(UInt64(geom.fatLength) * 512 > 4096)
                        let pos = testCase.byteOffset(geom)
                        var byte: UInt8 = 0
                        #expect(pread(fd, &byte, 1, off_t(pos)) == 1)
                        byte ^= 0xFF
                        #expect(pwrite(fd, &byte, 1, off_t(pos)) == 1)
                    }
                )
            } catch let error as FlashError {
                if case .verify(let message) = error {
                    caughtVerifyError = message
                }
            }

            let message = try #require(caughtVerifyError, "Expected FlashError.verify for \(testCase.name)")
            #expect(message.contains(testCase.expectedLabelFragment), "Unexpected error for \(testCase.name): \(message)")

            // Partition 4 MUST NOT have been committed to the MBR.
            let mbr = try readBytes(fd, at: 0, count: 512, sector: 512)
            let layout = try CardLayout.parse(mbr: mbr, capacity: UInt64(diskBytes))
            #expect(!layout.isFourPartition, "MBR was unexpectedly committed on \(testCase.name) corruption")
            #expect(mbr[494..<510].allSatisfy { $0 == 0 })
        }
    }

    // MARK: 5. Wi-Fi Remote Multi-Volume Storage Model

    @Test func handheldInfoDecodesSeparateSystemAndTF1Volumes() throws {
        let jsonV2 = """
        {
          "device": "gizlet-r36s",
          "places": [
            {"id": "home", "path": "/home"},
            {"id": "tf1", "path": "/media/tf1"},
            {"id": "tf2", "path": "/media/tf2"}
          ],
          "uploads": "/var/lib/gizlet/device/remote-uploads",
          "system": {
            "base": "v0.24.0",
            "launcher": "v0.24.0",
            "gizlet_os": true,
            "storage": [
              {"id": "data", "path": "/var/lib/gizlet", "fs": "ext4", "free": 3221225472, "total": 4294967296},
              {"id": "tf1", "path": "/media/tf1", "fs": "exfat", "free": 53687091200, "total": 60129542144},
              {"id": "tf2", "path": "/media/tf2", "fs": "exfat", "free": 10737418240, "total": 16106127360}
            ]
          }
        }
        """
        let infoV2 = try JSONDecoder().decode(HandheldInfo.self, from: Data(jsonV2.utf8))
        let sysV2 = try #require(infoV2.system)
        #expect(sysV2.hasSeparateTF1Storage)
        #expect(sysV2.storage.count == 3)
        #expect(sysV2.storage[0].isSystemData && !sysV2.storage[0].isTF1UserData && !sysV2.storage[0].isTF2)
        #expect(sysV2.storage[1].isTF1UserData && !sysV2.storage[1].isSystemData && !sysV2.storage[1].isTF2)
        #expect(sysV2.storage[2].isTF2 && !sysV2.storage[2].isTF1UserData && !sysV2.storage[2].isSystemData)

        let jsonLegacy = """
        {
          "device": "gizlet-legacy",
          "places": [{"id": "home", "path": "/home"}],
          "system": {
            "gizlet_os": true,
            "storage": [{"id": "data", "path": "/data", "fs": "ext4", "free": 1000, "total": 2000}]
          }
        }
        """
        let infoLegacy = try JSONDecoder().decode(HandheldInfo.self, from: Data(jsonLegacy.utf8))
        let sysLegacy = try #require(infoLegacy.system)
        #expect(!sysLegacy.hasSeparateTF1Storage)
        #expect(sysLegacy.storage[0].isSystemData)
    }
}
