import Foundation

struct CardUpdate {
    static let sectorSize = 512
    static let dataEntry = 478
    private static let profilesUUID: [UInt8] = [0xce, 0xf5, 0x8f, 0x4f, 0xa7, 0xa3, 0x40, 0xac, 0x9c, 0xb3, 0xbd, 0x8d, 0x89, 0xaa, 0xb6, 0x5f]
    let end: UInt64
    let mbr: Data
    let selectionPatch: FAT16SelectionPatch?

    init(image: FileHandle, size: UInt64, capacity: UInt64, boardSelection: BoardSelection? = nil,
         readCard: (UInt64, Int) throws -> Data) throws {
        try image.seek(toOffset: 0)
        guard let imageMBR = try image.read(upToCount: Self.sectorSize), imageMBR.count == Self.sectorSize else {
            throw FlashError.updateIncompatible
        }
        let cardMBR = try readCard(0, Self.sectorSize)
        let imageStart = try Self.dataStart(imageMBR, capacity: size)
        let cardStart = try Self.dataStart(cardMBR, capacity: capacity)
        guard imageStart == cardStart,
              Self.sectors(cardMBR, entry: Self.dataEntry) >= Self.sectors(imageMBR, entry: Self.dataEntry),
              Self.samePartition(imageMBR, cardMBR, entry: 446),
              Self.samePartition(imageMBR, cardMBR, entry: 462) else { throw FlashError.updateIncompatible }

        try image.seek(toOffset: imageStart + 1024)
        guard let imageSuperblock = try image.read(upToCount: 1024), Self.validData(imageSuperblock),
              try Self.validData(readCard(cardStart + 1024, 1024)) else { throw FlashError.updateIncompatible }
        let bootOffset = Self.start(cardMBR, entry: 446)
        let bootLength = Self.sectors(cardMBR, entry: 446) * UInt64(Self.sectorSize)
        try Self.checkBootFiles(offset: bootOffset, length: bootLength, readCard: readCard)

        // Apply the caller's chosen board selection when given. Otherwise, on same-SoC updates,
        // preserve existing dtbs/selection.txt (or migrate legacy RK3326 force-* root flags once);
        // on cross-SoC updates without an explicit selection, leave the target image's default intact.
        let sameSoC = Self.u32(imageMBR, 440) == Self.u32(cardMBR, 440)
        let effectiveSelection: BoardSelection? = {
            if let boardSelection { return boardSelection }
            guard sameSoC else { return nil }
            if let existing = try? FATRootReader.file("dtbs/selection.txt", partitionStart: bootOffset,
                                                      partitionBytes: bootLength, limit: 4096, read: readCard) {
                let text = String(decoding: existing.prefix(512), as: UTF8.self)
                if let parsed = BoardSelection.parse(text), parsed != .auto {
                    return parsed
                }
                return nil
            }
            let legacyFlags: [(String, String)] = [
                ("force-r36s", "r36s-v30.dtb"),
                ("force-r36max-1024", "r36max-1024.dtb"),
                ("force-r36s-v12", "r36s-v12.dtb"),
                ("force-g80c", "g80c.dtb"),
                ("force-r36s-v20", "r36s-v20.dtb"),
            ]
            for (flag, dtb) in legacyFlags {
                if (try? FATRootReader.file(flag, partitionStart: bootOffset, partitionBytes: bootLength, limit: 0, read: readCard)) != nil {
                    return .dtb(dtb)
                }
            }
            return nil
        }()
        let readImage: (UInt64, Int) throws -> Data = { offset, count in
            try image.seek(toOffset: offset)
            return try image.read(upToCount: count) ?? Data()
        }
        selectionPatch = try effectiveSelection.flatMap { selection in
            try FAT16SelectionPatch.locate(inImage: readImage, selection: selection)
        }

        var updatedMBR = imageMBR
        let dataRange = Self.dataEntry..<(Self.dataEntry + 16)
        updatedMBR.replaceSubrange(dataRange, with: cardMBR[dataRange])
        mbr = updatedMBR
        end = cardStart
    }

    private static func dataStart(_ mbr: Data, capacity: UInt64) throws -> UInt64 {
        guard mbr.count == sectorSize, u16(mbr, 510) == 0xaa55, u32(mbr, 440) != 0,
              mbr[450] == 0x0e, mbr[466] == 0x83, mbr[482] == 0x83,
              mbr[494..<510].allSatisfy({ $0 == 0 }) else { throw FlashError.updateIncompatible }
        var end: UInt64 = 1
        for entry in [446, 462, dataEntry] {
            let sector = UInt64(u32(mbr, entry + 8))
            let count = sectors(mbr, entry: entry)
            guard sector >= end, count > 0, sector + count <= capacity / UInt64(sectorSize) else {
                throw FlashError.updateIncompatible
            }
            end = sector + count
        }
        let dataStart = start(mbr, entry: dataEntry)
        guard dataStart >= 2 << 20, dataStart % (1 << 20) == 0, sectors(mbr, entry: dataEntry) >= 4 else {
            throw FlashError.updateIncompatible
        }
        return dataStart
    }

    private static func validData(_ superblock: Data) -> Bool {
        superblock.count == 1024 && u16(superblock, 56) == 0xef53
            && superblock[104..<120].elementsEqual(profilesUUID)
    }

    private static func checkBootFiles(offset: UInt64, length: UInt64, readCard: (UInt64, Int) throws -> Data) throws {
        let boot = try readCard(offset, sectorSize)
        let entries = Int(u16(boot, 17))
        let reserved = Int(u16(boot, 14))
        let fatCount = Int(boot[16])
        let fatSectors = Int(u16(boot, 22))
        let rootStart = (reserved + fatCount * fatSectors) * sectorSize
        let rootBytes = (entries * 32 + sectorSize - 1) / sectorSize * sectorSize
        guard u16(boot, 11) == sectorSize, reserved > 0, fatCount > 0, fatSectors > 0, entries > 0,
              UInt64(rootStart + rootBytes) <= length else { throw FlashError.updateIncompatible }
        var longName = ""
        let nameOffsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
        for position in stride(from: 0, to: rootBytes, by: sectorSize) {
            let sector = try readCard(offset + UInt64(rootStart + position), sectorSize)
            for entry in stride(from: 0, to: sectorSize, by: 32) {
                let first = sector[entry]
                if first == 0 { return }
                if first != 0xe5 && sector[entry + 11] == 0x0f {
                    if first & 0x40 != 0 { longName = "" }
                    if longName.utf16.count < 260 {
                        let fragment = nameOffsets.map { u16(sector, entry + $0) }.prefix { $0 != 0 && $0 != 0xffff }
                        longName = String(decoding: fragment, as: UTF16.self) + longName
                    }
                    continue
                }
                if first != 0xe5 {
                    let shortName = sector[entry..<(entry + 11)]
                    if shortName.elementsEqual("SETUP   INI".utf8) || ["authorized_keys", "setup.ini"].contains(longName.lowercased()) {
                        throw FlashError.updateBootFiles
                    }
                }
                longName = ""
            }
        }
    }

    private static func sectors(_ mbr: Data, entry: Int) -> UInt64 { UInt64(u32(mbr, entry + 12)) }
    private static func samePartition(_ image: Data, _ card: Data, entry: Int) -> Bool {
        image[entry + 4] == card[entry + 4] && start(image, entry: entry) == start(card, entry: entry)
            && sectors(image, entry: entry) == sectors(card, entry: entry)
    }
    private static func start(_ mbr: Data, entry: Int) -> UInt64 { UInt64(u32(mbr, entry + 8)) * UInt64(sectorSize) }
    private static func u16(_ data: Data, _ offset: Int) -> UInt16 { UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8) }
    private static func u32(_ data: Data, _ offset: Int) -> UInt32 { UInt32(u16(data, offset)) | (UInt32(u16(data, offset + 2)) << 16) }
}
