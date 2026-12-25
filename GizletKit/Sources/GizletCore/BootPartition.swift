import Darwin
import Foundation

/// Where a Gizlet OS card's partitions are, from its MBR: partition 1 the FAT16
/// `GIZLETBOOT`, partition 2 the system, partition 3 the ext4 data/system-state
/// partition (`GIZLETVAR` / legacy `GIZLETDATA`), and optionally partition 4 the
/// exFAT user data partition (`GIZLETDATA`, `storage-v2`).
public struct CardLayout: Equatable, Sendable {
    public static let sectorSize: UInt64 = 512
    /// MBR partition entry offsets (16 bytes each).
    public static let bootEntryOffset = 446
    public static let systemEntryOffset = 462
    public static let dataEntryOffset = 478
    public static let userDataEntryOffset = 494
    /// MBR partition type for exFAT user data partition 4 (`GIZLETDATA`).
    public static let userDataPartitionType: UInt8 = 0x07
    /// RK3326 (R36S / R36MAX2 / K36) MBR disk signature.
    public static let diskSignature: UInt32 = 0x3633_5030
    /// Rockchip RK3566 (Anbernic RG353 family) MBR disk signature.
    public static let rk3566DiskSignature: UInt32 = 0x3335_3636
    /// Allwinner H700 (LPDDR4) MBR disk signature.
    public static let h700DiskSignature: UInt32 = 0x4837_3030
    /// Allwinner H700 (LPDDR3) MBR disk signature.
    public static let h700Lpddr3DiskSignature: UInt32 = 0x4837_3033
    /// Allwinner A133 / A133P MBR disk signature.
    public static let a133DiskSignature: UInt32 = 0x4131_3333

    /// Every supported Gizlet OS SoC MBR disk signature mapped to its canonical `OSBoard`.
    public static let knownDiskSignatures: [UInt32: OSBoard] = [
        diskSignature: .rk3326,
        rk3566DiskSignature: .rk3566,
        h700DiskSignature: .h700,
        h700Lpddr3DiskSignature: .h700Lpddr3,
        a133DiskSignature: .a133,
    ]

    public static func board(forDiskSignature signature: UInt32) -> OSBoard? {
        knownDiskSignatures[signature]
    }

    public static func isKnownDiskSignature(_ signature: UInt32) -> Bool {
        knownDiskSignatures[signature] != nil
    }

    /// Whether two MBR disk signatures share the same `dtbs/` board family (so `dtbs/selection.txt`
    /// stays valid across updates between them, such as H700 LPDDR4 ↔ H700 LPDDR3).
    public static func sharesStartBoards(_ lhs: UInt32, _ rhs: UInt32) -> Bool {
        if lhs == rhs { return true }
        guard let left = board(forDiskSignature: lhs), let right = board(forDiskSignature: rhs) else { return false }
        return left.dtbFamily == right.dtbFamily
    }

    public var diskSignature: UInt32
    /// The canonical SoC board matching this card's MBR disk signature.
    public var board: OSBoard? { Self.board(forDiskSignature: diskSignature) }
    public var bootStart: UInt64
    public var bootBytes: UInt64
    /// Partition 3's first byte: the `--offset` given to `gizlet-card`.
    public var dataStart: UInt64
    public var dataBytes: UInt64
    /// Partition 4's first byte on a 4-partition (`storage-v2`) card (exFAT `GIZLETDATA`);
    /// `nil` on a legacy 3-partition card.
    public var userDataStart: UInt64?
    /// Partition 4's size in bytes on a 4-partition (`storage-v2`) card; `nil` on a legacy 3-partition card.
    public var userDataBytes: UInt64?

    /// `true` when MBR partition 4 (exFAT `GIZLETDATA`) is present.
    public var isFourPartition: Bool { userDataStart != nil && userDataBytes != nil }

    public init(bootStart: UInt64, bootBytes: UInt64, dataStart: UInt64, dataBytes: UInt64,
                diskSignature: UInt32 = CardLayout.diskSignature,
                userDataStart: UInt64? = nil, userDataBytes: UInt64? = nil) {
        self.diskSignature = diskSignature
        self.bootStart = bootStart
        self.bootBytes = bootBytes
        self.dataStart = dataStart
        self.dataBytes = dataBytes
        self.userDataStart = userDataStart
        self.userDataBytes = userDataBytes
    }

    /// Reads the first sector; accepts both legacy 3-partition MBRs (entry 4 all zero)
    /// and `storage-v2` 4-partition MBRs (entry 4 type `0x07`, non-overlapping after p3).
    /// When `capacity` (disk size in bytes) is given, verifies every partition fits within it.
    public static func parse(mbr: Data, capacity: UInt64? = nil) throws -> CardLayout {
        guard mbr.count >= 512 else {
            throw FlashError.disk("This card is not laid out as a Gizlet OS card")
        }
        let signature = mbr.u32(440)
        guard mbr.u16(510) == 0xAA55, signature != 0,
              mbr[mbr.startIndex + 450] == 0x0E,
              mbr[mbr.startIndex + 466] == 0x83,
              mbr[mbr.startIndex + 482] == 0x83 else {
            throw FlashError.disk("This card is not laid out as a Gizlet OS card")
        }
        func startSector(_ entry: Int) -> UInt64 { UInt64(mbr.u32(entry + 8)) }
        func sectorCount(_ entry: Int) -> UInt64 { UInt64(mbr.u32(entry + 12)) }
        let p1Start = startSector(bootEntryOffset)
        let p1Sectors = sectorCount(bootEntryOffset)
        let p2Start = startSector(systemEntryOffset)
        let p2Sectors = sectorCount(systemEntryOffset)
        let p3Start = startSector(dataEntryOffset)
        let p3Sectors = sectorCount(dataEntryOffset)
        guard p1Start > 0, p1Sectors > 0,
              p2Sectors > 0, p2Start >= p1Start + p1Sectors,
              p3Sectors > 0, p3Start >= p2Start + p2Sectors else {
            throw FlashError.disk("This card's partition table is damaged")
        }
        let p3End = p3Start + p3Sectors
        let diskSectors = capacity.map { $0 / sectorSize }
        if let diskSectors, p3End > diskSectors {
            throw FlashError.disk("This card's partition table is damaged")
        }

        let entry4 = mbr[(mbr.startIndex + userDataEntryOffset)..<(mbr.startIndex + 510)]
        var userDataStart: UInt64?
        var userDataBytes: UInt64?
        if !entry4.allSatisfy({ $0 == 0 }) {
            guard mbr[mbr.startIndex + userDataEntryOffset + 4] == userDataPartitionType else {
                throw FlashError.disk("This card is not laid out as a Gizlet OS card")
            }
            let p4Start = startSector(userDataEntryOffset)
            let p4Sectors = sectorCount(userDataEntryOffset)
            guard p4Sectors > 0, p4Start >= p3End else {
                throw FlashError.disk("This card's partition table is damaged")
            }
            if let diskSectors, p4Start + p4Sectors > diskSectors {
                throw FlashError.disk("This card's partition table is damaged")
            }
            userDataStart = p4Start * sectorSize
            userDataBytes = p4Sectors * sectorSize
        }

        return CardLayout(bootStart: p1Start * sectorSize, bootBytes: p1Sectors * sectorSize,
                          dataStart: p3Start * sectorSize, dataBytes: p3Sectors * sectorSize,
                          diskSignature: signature,
                          userDataStart: userDataStart, userDataBytes: userDataBytes)
    }

    /// Reads the layout through `read(offset, count)`.
    public static func read(capacity: UInt64? = nil, _ read: (UInt64, Int) throws -> Data) throws -> CardLayout {
        try parse(mbr: read(0, 512), capacity: capacity)
    }
}

/// One supported RK3326 board profile described in `GIZLETBOOT/dtbs/boards.json`.
public struct BoardOption: Equatable, Hashable, Sendable, Codable, Identifiable {
    public var id: String
    public var dtb: String
    public var name: String
    public var hint: [String: String]
    public var root: String

    public init(id: String, dtb: String, name: String, hint: [String: String] = [:], root: String = "") {
        self.id = id
        self.dtb = dtb
        self.name = name
        self.hint = hint
        self.root = root
    }

    /// Returns the localized silkscreen/panel hint for `languageTag` (`en`, `zh-CN`, `zh-TW`, `ja`).
    public func localizedHint(for languageTag: String) -> String {
        hint[languageTag] ?? hint["en"] ?? hint.values.sorted().first ?? ""
    }
}

/// Board catalog parsed from `GIZLETBOOT/dtbs/boards.json`.
public struct BoardCatalog: Equatable, Sendable, Codable {
    public var schemaVersion: Int
    /// Whether this SoC's U-Boot supports hardware auto-detection (`auto` in `dtbs/selection.txt`).
    /// Older RK3326 catalogs that omit `supports_auto` default to `true`.
    public var supportsAuto: Bool
    public var defaultDTB: String
    public var boards: [BoardOption]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case supportsAuto = "supports_auto"
        case defaultDTB = "default_dtb"
        case boards
    }

    public init(schemaVersion: Int = 1, supportsAuto: Bool = true, defaultDTB: String, boards: [BoardOption]) {
        self.schemaVersion = schemaVersion
        self.supportsAuto = supportsAuto
        self.defaultDTB = defaultDTB
        self.boards = boards
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        supportsAuto = try container.decodeIfPresent(Bool.self, forKey: .supportsAuto) ?? true
        defaultDTB = try container.decode(String.self, forKey: .defaultDTB)
        boards = try container.decode([BoardOption].self, forKey: .boards)
    }

    /// The default selection for this image: `.auto` when supported, else `defaultDTB` (or the first board).
    public var defaultSelection: BoardSelection {
        if supportsAuto { return .auto }
        if !defaultDTB.isEmpty { return .dtb(defaultDTB.lowercased()) }
        if let first = boards.first { return .dtb(first.dtb.lowercased()) }
        return .auto
    }

    private func scanPartUUIDs() -> (board: OSBoard?, conflict: Bool) {
        var matched = Set<OSBoard>()
        for board in boards {
            if let found = BootInfo.board(fromPARTUUIDText: board.root) {
                matched.insert(found)
            }
        }
        if matched.count == 1, let only = matched.first { return (only, false) }
        return (nil, matched.count > 1)
    }

    /// Canonical SoC/memory board explicitly named by `boards[].root` (`PARTUUID=<sig>-...`),
    /// or `nil` when absent or conflicting.
    public var detectedPartUUIDBoard: OSBoard? {
        scanPartUUIDs().board
    }

    /// Canonical SoC board inferred from `boards[].root` (`PARTUUID=<sig>-...`) or board DTB filenames.
    public var detectedBoard: OSBoard? {
        let scanned = scanPartUUIDs()
        if let only = scanned.board { return only }
        if scanned.conflict { return nil }
        var dtbs = boards.map(\.dtb)
        if !defaultDTB.isEmpty { dtbs.append(defaultDTB) }
        return BootInfo.board(fromDTBNames: dtbs)
    }
}

/// Board boot selection stored in `GIZLETBOOT/dtbs/selection.txt`.
public enum BoardSelection: Equatable, Hashable, Sendable {
    case auto
    case dtb(String)

    public static let maxFileNameLength = 64

    /// Normalized value written to `dtbs/selection.txt` without newline.
    public var rawValue: String {
        switch self {
        case .auto: "auto"
        case .dtb(let name): name.lowercased()
        }
    }

    /// UTF-8 file contents written to `dtbs/selection.txt`.
    public var fileContent: String { rawValue + "\n" }

    /// Whether `name` is a safe single-segment `*.dtb` filename matching U-Boot `gizlet_select`.
    public static func isValidDTBFileName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard bytes.count >= 5, bytes.count <= maxFileNameLength, bytes.first != UInt8(ascii: ".") else {
            return false
        }
        var prevDot = false
        for b in bytes {
            let allowed = (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
                || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
                || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
                || b == UInt8(ascii: ".") || b == UInt8(ascii: "_") || b == UInt8(ascii: "-")
            if !allowed { return false }
            if b == UInt8(ascii: ".") {
                if prevDot { return false }
                prevDot = true
            } else {
                prevDot = false
            }
        }
        return name.lowercased().hasSuffix(".dtb")
    }

    /// Parses `dtbs/selection.txt` using the same rules as U-Boot `gizlet_parse_selection`.
    /// Returns `nil` when the first non-comment line is invalid.
    public static func parse(_ text: String) -> BoardSelection? {
        var content = text
        if content.hasPrefix("\u{FEFF}") {
            content.removeFirst()
        }
        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
            let trimmed = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.caseInsensitiveCompare("auto") == .orderedSame {
                return .auto
            }
            if isValidDTBFileName(trimmed) {
                return .dtb(trimmed.lowercased())
            }
            return nil
        }
        return .auto
    }

    /// First non-blank, non-comment line (trimmed), useful for reporting invalid values.
    public static func firstActiveToken(_ text: String) -> String? {
        var content = text
        if content.hasPrefix("\u{FEFF}") {
            content.removeFirst()
        }
        for rawLine in content.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
            let trimmed = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            return trimmed
        }
        return nil
    }

    /// Parses `dtbs/selection.txt` data, falling back to `.auto` when absent or invalid.
    public static func parseOrAuto(_ data: Data?) -> BoardSelection {
        guard let data, !data.isEmpty else { return .auto }
        let text = String(decoding: data.prefix(512), as: UTF8.self)
        return parse(text) ?? .auto
    }
}

/// Board selection state read from a mounted `GIZLETBOOT` volume's `dtbs/` directory.
public struct CardBoardConfig: Equatable, Sendable {
    public var selection: BoardSelection
    /// Present when `dtbs/selection.txt` held an invalid token that U-Boot falls back from.
    public var invalidToken: String?
    public var catalog: BoardCatalog?
    /// Lowercase `*.dtb` filenames present in `GIZLETBOOT/dtbs/`.
    public var availableDTBs: [String]
    public var hasSelectionFile: Bool

    public init(selection: BoardSelection = .auto, invalidToken: String? = nil,
                catalog: BoardCatalog? = nil, availableDTBs: [String] = [], hasSelectionFile: Bool = false) {
        self.selection = selection
        self.invalidToken = invalidToken
        self.catalog = catalog
        self.availableDTBs = availableDTBs
        self.hasSelectionFile = hasSelectionFile
    }

    /// `true` for Gizlet OS >= v0.13.0 cards that carry `GIZLETBOOT/dtbs/`.
    public var supportsSelection: Bool {
        hasSelectionFile || catalog != nil || !availableDTBs.isEmpty
    }
}

/// Deterministic byte overlay that updates `GIZLETBOOT/dtbs/selection.txt` in-place inside a
/// raw image stream without modifying FAT tables or allocating clusters.
public struct FAT16SelectionPatch: Equatable, Sendable {
    public let dirEntrySizeOffset: UInt64
    public let dataSectorOffset: UInt64
    public let payload: Data

    public init(dirEntrySizeOffset: UInt64, dataSectorOffset: UInt64, payload: Data) {
        self.dirEntrySizeOffset = dirEntrySizeOffset
        self.dataSectorOffset = dataSectorOffset
        self.payload = payload
    }

    /// Locates `dtbs/selection.txt` in `image` via `read(offset, count)` and constructs the
    /// 2-sector patch for `selection`. Returns `nil` for non-Gizlet images or older images
    /// that do not ship `dtbs/selection.txt`.
    public static func locate(inImage read: (UInt64, Int) throws -> Data, selection: BoardSelection) throws -> FAT16SelectionPatch? {
        guard let layout = try? CardLayout.read(read) else { return nil }
        let payload = Data(selection.fileContent.utf8)
        guard payload.count <= 128 else {
            throw FlashError.write("Invalid board selection payload")
        }
        guard let volume = try FATRootReader.parseVolume(partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, read: read),
              let entry = try FATRootReader.locateEntry(path: "dtbs/selection.txt", in: volume, read: read) else {
            return nil
        }
        guard !entry.isDirectory,
              volume.clusterBytes >= 512,
              entry.firstCluster >= 2,
              entry.firstCluster < 0xFFF0,
              entry.size <= 512,
              entry.dataOffset % 512 == 0,
              (entry.dirEntryOffset % 512) + 32 <= 512,
              entry.dataOffset + 512 <= layout.bootStart + layout.bootBytes else {
            throw FlashError.write("The image's dtbs/selection.txt layout cannot be patched safely")
        }
        let fatEntry = try read(volume.fatEntryOffset(for: entry.firstCluster), 2)
        guard fatEntry.count == 2, fatEntry.u16(0) >= 0xFFF8 else {
            throw FlashError.write("The image's dtbs/selection.txt spans multiple clusters")
        }
        return FAT16SelectionPatch(
            dirEntrySizeOffset: entry.dirEntryOffset + 28,
            dataSectorOffset: entry.dataOffset,
            payload: payload
        )
    }

    /// Applies the 4-byte `file_size` update and the 512-byte zero-padded data sector into
    /// `buffer` for the chunk covering `[chunkOffset, chunkOffset + length)`.
    public func apply(to buffer: UnsafeMutableRawPointer, chunkOffset: UInt64, length: Int) {
        guard length > 0 else { return }
        let chunkEnd = chunkOffset + UInt64(length)
        let bytes = buffer.assumingMemoryBound(to: UInt8.self)

        let sizeVal = UInt32(payload.count)
        let sizeBytes: [UInt8] = [
            UInt8(truncatingIfNeeded: sizeVal),
            UInt8(truncatingIfNeeded: sizeVal >> 8),
            UInt8(truncatingIfNeeded: sizeVal >> 16),
            UInt8(truncatingIfNeeded: sizeVal >> 24),
        ]
        for i in 0..<4 {
            let pos = dirEntrySizeOffset + UInt64(i)
            if pos >= chunkOffset && pos < chunkEnd {
                bytes[Int(pos - chunkOffset)] = sizeBytes[i]
            }
        }

        let sectorEnd = dataSectorOffset + 512
        let overlapStart = max(chunkOffset, dataSectorOffset)
        let overlapEnd = min(chunkEnd, sectorEnd)
        if overlapStart < overlapEnd {
            let payloadCount = payload.count
            for pos in overlapStart..<overlapEnd {
                let rel = Int(pos - dataSectorOffset)
                bytes[Int(pos - chunkOffset)] = rel < payloadCount ? payload[payload.startIndex + rel] : 0
            }
        }
    }
}

/// Reads files from the root folder (or a 1-level subdirectory such as `dtbs/`) of a FAT16
/// partition, as the card's boot partition is, without mounting it.
public enum FATRootReader {
    struct Volume {
        let partitionStart: UInt64
        let partitionBytes: UInt64
        let sectorSize: Int
        let clusterSectors: Int
        let reserved: Int
        let fatCount: Int
        let rootEntries: Int
        let fatSectors: Int
        let rootStart: UInt64
        let rootBytes: Int
        let dataStart: UInt64
        let clusterBytes: Int

        func clusterOffset(_ cluster: Int) -> UInt64 {
            partitionStart + dataStart + UInt64(cluster - 2) * UInt64(clusterBytes)
        }

        func fatEntryOffset(for cluster: Int) -> UInt64 {
            partitionStart + UInt64(reserved * sectorSize + cluster * 2)
        }
    }

    struct Entry {
        let isDirectory: Bool
        let size: Int
        let firstCluster: Int
        let dirEntryOffset: UInt64
        let dataOffset: UInt64
    }

    static func parseVolume(partitionStart: UInt64, partitionBytes: UInt64,
                            read: (UInt64, Int) throws -> Data) throws -> Volume? {
        let boot = try read(partitionStart, 512)
        guard boot.count == 512 else { return nil }
        let sectorSize = Int(boot.u16(11))
        let clusterSectors = Int(boot[boot.startIndex + 13])
        let reserved = Int(boot.u16(14))
        let fatCount = Int(boot[boot.startIndex + 16])
        let rootEntries = Int(boot.u16(17))
        let fatSectors = Int(boot.u16(22))
        guard [512, 1024, 2048, 4096].contains(sectorSize), clusterSectors > 0, clusterSectors.nonzeroBitCount == 1,
              reserved > 0, fatCount > 0, rootEntries > 0, fatSectors > 0 else { return nil }
        let rootStart = UInt64((reserved + fatCount * fatSectors) * sectorSize)
        let rootBytes = (rootEntries * 32 + sectorSize - 1) / sectorSize * sectorSize
        let dataStart = rootStart + UInt64(rootBytes)
        let clusterBytes = clusterSectors * sectorSize
        guard dataStart < partitionBytes else { return nil }
        return Volume(
            partitionStart: partitionStart, partitionBytes: partitionBytes,
            sectorSize: sectorSize, clusterSectors: clusterSectors,
            reserved: reserved, fatCount: fatCount, rootEntries: rootEntries, fatSectors: fatSectors,
            rootStart: rootStart, rootBytes: rootBytes, dataStart: dataStart, clusterBytes: clusterBytes
        )
    }

    static func locateEntry(path: String, in volume: Volume,
                            read: (UInt64, Int) throws -> Data) throws -> Entry? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let bad = FlashError.disk("The boot partition cannot be read")

        let root = try read(volume.partitionStart + volume.rootStart, volume.rootBytes)
        guard root.count == volume.rootBytes else { throw bad }

        if parts.count == 1 {
            return scanEntries(in: root, baseOffset: volume.partitionStart + volume.rootStart,
                               wanted: parts[0].lowercased(), wantDirectory: false, volume: volume)
        }

        guard let dir = scanEntries(in: root, baseOffset: volume.partitionStart + volume.rootStart,
                                    wanted: parts[0].lowercased(), wantDirectory: true, volume: volume),
              dir.firstCluster >= 2, dir.firstCluster < 0xFFF0 else {
            return nil
        }

        var cluster = dir.firstCluster
        var visited = 0
        var longName = ""
        let targetName = parts[1].lowercased()
        while cluster >= 2, cluster < 0xFFF0, visited < 1 << 12 {
            visited += 1
            let relOffset = volume.dataStart + UInt64(cluster - 2) * UInt64(volume.clusterBytes)
            guard relOffset + UInt64(volume.clusterBytes) <= volume.partitionBytes else { throw bad }
            let blockOffset = volume.partitionStart + relOffset
            let block = try read(blockOffset, volume.clusterBytes)
            guard block.count == volume.clusterBytes else { throw bad }
            switch scanEntriesStep(in: block, baseOffset: blockOffset, wanted: targetName,
                                   wantDirectory: false, volume: volume, longName: &longName) {
            case .found(let entry): return entry
            case .endOfDirectory: return nil
            case .continueNext: break
            }
            let fatEntry = try read(volume.fatEntryOffset(for: cluster), 2)
            guard fatEntry.count == 2 else { throw bad }
            cluster = Int(fatEntry.u16(0))
        }
        return nil
    }

    private enum ScanStep {
        case found(Entry)
        case endOfDirectory
        case continueNext
    }

    private static func scanEntries(in block: Data, baseOffset: UInt64, wanted: String,
                                    wantDirectory: Bool, volume: Volume) -> Entry? {
        var longName = ""
        if case .found(let entry) = scanEntriesStep(in: block, baseOffset: baseOffset, wanted: wanted,
                                                    wantDirectory: wantDirectory, volume: volume, longName: &longName) {
            return entry
        }
        return nil
    }

    private static func scanEntriesStep(in block: Data, baseOffset: UInt64, wanted: String,
                                        wantDirectory: Bool, volume: Volume, longName: inout String) -> ScanStep {
        let nameOffsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
        for entry in stride(from: 0, to: block.count - (block.count % 32), by: 32) {
            let first = block[block.startIndex + entry]
            if first == 0 { return .endOfDirectory }
            if first == 0xE5 { longName = ""; continue }
            let attributes = block[block.startIndex + entry + 11]
            if attributes == 0x0F {
                if first & 0x40 != 0 { longName = "" }
                if longName.utf16.count < 260 {
                    let fragment = nameOffsets.map { block.u16(entry + $0) }.prefix { $0 != 0 && $0 != 0xFFFF }
                    longName = String(decoding: fragment, as: UTF16.self) + longName
                }
                continue
            }
            defer { longName = "" }
            guard attributes & 0x08 == 0 else { continue } // volume label
            let isDir = (attributes & 0x10) != 0
            guard isDir == wantDirectory else { continue }
            let base = String(decoding: block[(block.startIndex + entry)..<(block.startIndex + entry + 8)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let ext = String(decoding: block[(block.startIndex + entry + 8)..<(block.startIndex + entry + 11)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let shortName = ext.isEmpty ? base : "\(base).\(ext)"
            let matched = (!longName.isEmpty && longName.lowercased() == wanted)
                || (longName.isEmpty && shortName.lowercased() == wanted)
            guard matched else { continue }
            let size = Int(block.u32(entry + 28))
            let cluster = Int(block.u16(entry + 26))
            let dataOffset = cluster >= 2 ? volume.clusterOffset(cluster) : 0
            return .found(Entry(isDirectory: isDir, size: size, firstCluster: cluster,
                                dirEntryOffset: baseOffset + UInt64(entry), dataOffset: dataOffset))
        }
        return .continueNext
    }

    private static func readEntry(_ entry: Entry, in volume: Volume, limit: Int,
                                  read: (UInt64, Int) throws -> Data) throws -> Data {
        let bad = FlashError.disk("The boot partition cannot be read")
        var cluster = entry.firstCluster
        var contents = Data()
        let wantedBytes = min(entry.size, limit)
        var visited = 0
        while contents.count < wantedBytes {
            guard cluster >= 2, cluster < 0xFFF0, visited < 1 << 16 else { break }
            visited += 1
            let offset = volume.dataStart + UInt64(cluster - 2) * UInt64(volume.clusterBytes)
            guard offset + UInt64(volume.clusterBytes) <= volume.partitionBytes else { throw bad }
            contents.append(try read(volume.partitionStart + offset, min(volume.clusterBytes, wantedBytes - contents.count)))
            let fatEntry = try read(volume.fatEntryOffset(for: cluster), 2)
            guard fatEntry.count == 2 else { throw bad }
            cluster = Int(fatEntry.u16(0))
        }
        return contents
    }

    /// The contents of the file `name` (root file or `"dir/file"`, matched without case), at
    /// most `limit` bytes; nil when there is no such file.
    public static func file(_ name: String, partitionStart: UInt64, partitionBytes: UInt64, limit: Int = 4 << 20,
                            read: (UInt64, Int) throws -> Data) throws -> Data? {
        let bad = FlashError.disk("The boot partition cannot be read")
        guard let volume = try parseVolume(partitionStart: partitionStart, partitionBytes: partitionBytes, read: read) else {
            throw bad
        }
        guard let entry = try locateEntry(path: name, in: volume, read: read) else { return nil }
        return try readEntry(entry, in: volume, limit: limit, read: read)
    }

    /// Reads `dtbs/boards.json` from a FAT16 boot partition when `dtbs/selection.txt` is also present.
    public static func boardCatalog(partitionStart: UInt64, partitionBytes: UInt64,
                                    read: (UInt64, Int) throws -> Data) throws -> BoardCatalog? {
        guard let volume = try parseVolume(partitionStart: partitionStart, partitionBytes: partitionBytes, read: read),
              try locateEntry(path: "dtbs/selection.txt", in: volume, read: read) != nil,
              let jsonEntry = try locateEntry(path: "dtbs/boards.json", in: volume, read: read) else {
            return nil
        }
        let data = try readEntry(jsonEntry, in: volume, limit: 256 << 10, read: read)
        return try? JSONDecoder().decode(BoardCatalog.self, from: data)
    }
}

/// What a Gizlet OS card's boot partition tells without opening the card:
/// the handheld's model and when it last started, from `gizlet.log`, and the
/// features of its system, from `features`.
public struct BootInfo: Equatable, Sendable {
    public static let cardInbox = "card-inbox"
    /// Gizlet OS 0.5.2 and later also take stars a computer left for a card
    /// with no profile yet (`device/inbox-stars`), as on a new card.
    public static let cardInstall = "card-install"
    /// Gizlet OS 4-partition TF1 storage layout: fixed ext4 p3 (`/var/lib/gizlet`) +
    /// exFAT p4 (`GIZLETDATA` at `/media/tf1`).
    public static let storageV2 = "storage-v2"

    public var model: String?
    /// The kernel's `Machine model:` exactly, as an image's update models list it.
    public var machineModel: String?
    public var lastBoot: Date?
    public var features: Set<String>
    /// Canonical SoC board detected from the card's boot partition or MBR disk signature.
    /// Used only as the initial default selection when selecting a card; never locks or blocks cross-SoC writes.
    public var board: OSBoard?

    public init(model: String? = nil, machineModel: String? = nil, lastBoot: Date? = nil,
                features: Set<String> = [], board: OSBoard? = nil) {
        self.model = model
        self.machineModel = machineModel
        self.lastBoot = lastBoot
        self.features = features
        self.board = board
    }

    /// Whether the system applies changes left in `device/inbox/` (Gizlet OS 0.5.0 and later).
    public var supportsInbox: Bool { features.contains(Self.cardInbox) }

    /// Whether the system uses the 4-partition TF1 storage layout (`storage-v2`).
    public var supportsStorageV2: Bool { features.contains(Self.storageV2) }

    /// Reads the boot partition mounted at `volume`.
    public static func read(volume: URL) -> BootInfo {
        let log = volume.appendingPathComponent("gizlet.log")
        let date = (try? FileManager.default.attributesOfItem(atPath: log.path)[.modificationDate]) as? Date
        let text = readHead(log, limit: 1 << 20)
        let machine = machineModel(fromLog: text)
        let detected = detectBoard(volume: volume, machineModel: machine)
        return BootInfo(model: model(fromLog: text), machineModel: machine, lastBoot: date,
                        features: features(readHead(volume.appendingPathComponent("features"), limit: 64 << 10)),
                        board: detected)
    }

    /// Reads the boot partition of a card or image through `read(offset, count)`.
    public static func read(layout: CardLayout, _ read: (UInt64, Int) throws -> Data) throws -> BootInfo {
        let log = try FATRootReader.file("gizlet.log", partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, limit: 1 << 20, read: read)
        let features = try FATRootReader.file("features", partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, limit: 64 << 10, read: read)
        let machine = machineModel(fromLog: log)
        let detected = layout.board ?? board(fromMachineModel: machine)
        return BootInfo(model: model(fromLog: log), machineModel: machine,
                        features: self.features(features), board: detected)
    }

    /// Detects the canonical SoC board of a mounted `GIZLETBOOT` volume from `dtbs/boards.json`,
    /// `boot.scr` `PARTUUID=`, DTB filenames, or `gizlet.log` `Machine model:`.
    public static func detectBoard(volume: URL, machineModel: String? = nil) -> OSBoard? {
        let catalog: BoardCatalog? = {
            guard let boardsData = readHead(inSubdirectory: "dtbs", fileName: "boards.json", under: volume, limit: 256 << 10) else {
                return nil
            }
            return try? JSONDecoder().decode(BoardCatalog.self, from: boardsData)
        }()
        // Prefer explicit PARTUUID evidence from boards.json and boot.scr before DTB-filename inference
        // so a rootless H700 boards.json never shadows an explicit LPDDR3 PARTUUID in boot.scr.
        if let fromCatalogPartUUID = catalog?.detectedPartUUIDBoard {
            return fromCatalogPartUUID
        }
        if let bootScr = readHead(volume.appendingPathComponent("boot.scr"), limit: 64 << 10),
           let fromBootScr = board(fromPARTUUIDData: bootScr) {
            return fromBootScr
        }
        if let fromCatalogDTBs = catalog?.detectedBoard {
            return fromCatalogDTBs
        }
        let dtbsDir = volume.appendingPathComponent("dtbs", isDirectory: true)
        if let dtbEntries = listRegularDTBNames(in: dtbsDir),
           let fromDTBs = board(fromDTBNames: dtbEntries) {
            return fromDTBs
        }
        if let rootEntries = listRegularDTBNames(in: volume),
           let fromRootDTBs = board(fromDTBNames: rootEntries) {
            return fromRootDTBs
        }
        return board(fromMachineModel: machineModel)
    }

    /// Parses known Gizlet OS `PARTUUID=<8-hex>-...` disk signatures from UTF-8 text.
    public static func board(fromPARTUUIDText text: String) -> OSBoard? {
        board(fromPARTUUIDData: Data(text.utf8))
    }

    /// Scans raw bytes (such as `boot.scr` with its binary U-Boot header) for known
    /// `PARTUUID=<8-hex>` disk signatures. Returns `nil` if none match or multiple SoCs conflict.
    public static func board(fromPARTUUIDData data: Data) -> OSBoard? {
        let prefix: [UInt8] = Array("partuuid=".utf8)
        let bytes = Array(data)
        guard bytes.count >= prefix.count + 8 else { return nil }
        var matched = Set<OSBoard>()
        var i = 0
        let limit = bytes.count - prefix.count - 8
        while i <= limit {
            var isMatch = true
            for j in 0..<prefix.count {
                let b = bytes[i + j]
                let lower = (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z")) ? (b + 32) : b
                if lower != prefix[j] {
                    isMatch = false
                    break
                }
            }
            if isMatch {
                let hexStart = i + prefix.count
                var sig: UInt32 = 0
                var validHex = true
                for k in 0..<8 {
                    guard let nibble = hexValue(bytes[hexStart + k]) else {
                        validHex = false
                        break
                    }
                    sig = (sig << 4) | nibble
                }
                let nextIndex = hexStart + 8
                let boundaryOK = nextIndex == bytes.count || hexValue(bytes[nextIndex]) == nil
                if validHex && boundaryOK, let found = CardLayout.board(forDiskSignature: sig) {
                    matched.insert(found)
                }
                i = nextIndex
            } else {
                i += 1
            }
        }
        return matched.count == 1 ? matched.first : nil
    }

    /// Infers a canonical SoC board from `*.dtb` filenames (`dtbs/` or boot root).
    /// Returns `nil` when unrecognized or when names from multiple distinct SoCs are mixed.
    public static func board(fromDTBNames names: [String]) -> OSBoard? {
        var matched = Set<OSBoard>()
        for raw in names {
            let name = (raw as NSString).lastPathComponent.lowercased()
            guard name.hasSuffix(".dtb") else { continue }
            if name.hasPrefix("sun50i-a133-") {
                matched.insert(.a133)
            } else if name.hasPrefix("sun50i-h700-") {
                matched.insert(.h700)
            } else if name.hasPrefix("rk3566-") || name.hasPrefix("rg353") {
                matched.insert(.rk3566)
            } else if name.hasPrefix("rk3326-")
                        || name.hasPrefix("r36s-")
                        || name.hasPrefix("r36max-")
                        || name.hasPrefix("rg351")
                        || name == "k36.dtb"
                        || name == "g80c.dtb"
                        || name == "rgb10x.dtb"
                        || name == "rgb20s.dtb" {
                matched.insert(.rk3326)
            }
        }
        return matched.count == 1 ? matched.first : nil
    }

    /// Fallback canonical SoC board inference from the kernel `Machine model:` string.
    public static func board(fromMachineModel model: String?) -> OSBoard? {
        guard let lower = model?.lowercased(), !lower.isEmpty else { return nil }
        if lower.contains("a133") || lower.contains("trimui brick") { return .a133 }
        if lower.contains("h700") || lower.contains("rg35xx") || lower.contains("rg40xx")
            || lower.contains("rg28xx") || lower.contains("rgcubexx") || lower.contains("rg34xx") {
            return .h700
        }
        if lower.contains("rk3566") || lower.contains("rg353") { return .rk3566 }
        if lower.contains("rk3326") || lower.contains("r36s") || lower.contains("r36max")
            || lower.contains("k36") || lower.contains("g80c") || lower.contains("rg351")
            || lower.contains("rgb10x") || lower.contains("rgb20s") {
            return .rk3326
        }
        return nil
    }

    private static func hexValue(_ byte: UInt8) -> UInt32? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): UInt32(byte - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f"): UInt32(byte - UInt8(ascii: "a") + 10)
        case UInt8(ascii: "A")...UInt8(ascii: "F"): UInt32(byte - UInt8(ascii: "A") + 10)
        default: nil
        }
    }

    /// The device tree's model, from the kernel's `Machine model:` line, without a
    /// leading "Game Console ".
    public static func model(fromLog log: Data?) -> String? {
        guard var model = machineModel(fromLog: log) else { return nil }
        if model.hasPrefix("Game Console ") { model = String(model.dropFirst("Game Console ".count)) }
        return model.isEmpty ? nil : String(model.prefix(80))
    }

    /// The first `[ <time>] Machine model: <model>` line's model, as `flash.sh` reads it.
    public static func machineModel(fromLog log: Data?) -> String? {
        guard let log else { return nil }
        for line in String(decoding: log, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("["), let range = line.range(of: "] Machine model: ") else { continue }
            let model = String(line[range.upperBound...])
            return model.isEmpty ? nil : model
        }
        return nil
    }

    /// One feature name per line.
    public static func features(_ data: Data?) -> Set<String> {
        guard let data else { return [] }
        return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") })
    }

    private static func readHead(_ url: URL, limit: Int) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        return readRegularDescriptor(fd, limit: limit)
    }

    private static func readHead(inSubdirectory dirName: String, fileName: String, under volume: URL, limit: Int) -> Data? {
        let dirFD = open(volume.appendingPathComponent(dirName).path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return nil }
        defer { close(dirFD) }
        let fd = openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        return readRegularDescriptor(fd, limit: limit)
    }

    private static func readRegularDescriptor(_ fd: Int32, limit: Int) -> Data? {
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, limit > 0 else { return nil }
        let toRead = min(limit, Int(min(Int64(limit), st.st_size)))
        guard toRead > 0 else { return Data() }
        var buffer = Data(count: toRead)
        var offset = 0
        while offset < toRead {
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress! + offset, toRead - offset)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            offset += n
        }
        return offset == toRead ? buffer : buffer.prefix(offset)
    }

    private static func listRegularDTBNames(in directory: URL) -> [String]? {
        let dirFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return nil }
        guard let dir = fdopendir(dirFD) else {
            close(dirFD)
            return nil
        }
        defer { closedir(dir) }
        var result: [String] = []
        while let entry = readdir(dir) {
            if result.count >= 256 { break }
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            guard name.lowercased().hasSuffix(".dtb") else { continue }
            var st = stat()
            if fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                result.append(name)
            }
        }
        return result
    }
}

/// The boards an image's system may replace, from its second sector: a
/// `GIZLET-UPDATE-MODELS-1` line, then one device-tree model per line. As
/// Gizlet OS's `flash.sh` does, an update whose second sector differs from the
/// card's must list the model the card's kernel reported in `gizlet.log`.
public enum UpdateModels {
    public static let marker = "GIZLET-UPDATE-MODELS-1"

    public static func check(image: Data, card: Data, model: String?) throws {
        let lines = String(decoding: image.filter { $0 != 0 }, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        guard lines.contains(marker), image != card else { return }
        guard let model, !model.contains(where: \.isNewline), lines.dropFirst().contains(model) else { throw FlashError.updateModel }
    }
}

/// Reads `count` bytes at `offset` of an open descriptor; fewer only at its
/// end. Raw disks take only whole sectors, so it reads the sectors around them.
public func readBytes(_ descriptor: Int32, at offset: UInt64, count: Int, sector: Int = 512) throws -> Data {
    guard count > 0 else { return Data() }
    let first = offset / UInt64(sector) * UInt64(sector)
    let skip = Int(offset - first)
    let length = (skip + count + sector - 1) / sector * sector
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 4096)
    defer { buffer.deallocate() }
    var done = 0
    while done < length {
        let moved = pread(descriptor, buffer + done, length - done, off_t(first) + off_t(done))
        if moved < 0 {
            if errno == EINTR { continue }
            throw FlashError.disk("The card cannot be read (\(String(cString: strerror(errno))))")
        }
        if moved == 0 { break }
        done += moved
    }
    guard done > skip else { return Data() }
    return Data(bytes: buffer + skip, count: min(count, done - skip))
}
