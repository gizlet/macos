import Foundation

struct CardUpdate {
    static let sectorSize = 512
    static let dataEntry = 478
    private static let profilesUUID: [UInt8] = [0xce, 0xf5, 0x8f, 0x4f, 0xa7, 0xa3, 0x40, 0xac, 0x9c, 0xb3, 0xbd, 0x8d, 0x89, 0xaa, 0xb6, 0x5f]
    let end: UInt64
    let mbr: Data

    init(image: FileHandle, size: UInt64, capacity: UInt64, readCard: (UInt64, Int) throws -> Data) throws {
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
        try Self.checkBootFiles(offset: Self.start(cardMBR, entry: 446),
                                length: Self.sectors(cardMBR, entry: 446) * UInt64(Self.sectorSize), readCard: readCard)
        var updatedMBR = imageMBR
        let dataRange = Self.dataEntry..<(Self.dataEntry + 16)
        updatedMBR.replaceSubrange(dataRange, with: cardMBR[dataRange])
        mbr = updatedMBR
        end = cardStart
    }

    private static func dataStart(_ mbr: Data, capacity: UInt64) throws -> UInt64 {
        guard mbr.count == sectorSize, u16(mbr, 510) == 0xaa55, u32(mbr, 440) == 0x36335030,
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
