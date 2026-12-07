import Foundation

/// Where a Gizlet OS card's partitions are, from its MBR: partition 1 the FAT16
/// `GIZLETBOOT`, partition 2 the system, partition 3 the ext4 data partition.
public struct CardLayout: Equatable, Sendable {
    public static let sectorSize: UInt64 = 512
    public static let diskSignature: UInt32 = 0x3633_5030

    public var bootStart: UInt64
    public var bootBytes: UInt64
    /// Partition 3's first byte: the `--offset` given to `gizlet-card`.
    public var dataStart: UInt64
    public var dataBytes: UInt64

    /// Reads the first sector; fails unless it is laid out as a Gizlet OS card.
    public static func parse(mbr: Data) throws -> CardLayout {
        guard mbr.count >= 512, mbr.u16(510) == 0xAA55, mbr.u32(440) == diskSignature,
              mbr[mbr.startIndex + 450] == 0x0E, mbr[mbr.startIndex + 466] == 0x83, mbr[mbr.startIndex + 482] == 0x83 else {
            throw FlashError.disk("This card is not laid out as a Gizlet OS card")
        }
        func start(_ entry: Int) -> UInt64 { UInt64(mbr.u32(entry + 8)) * sectorSize }
        func bytes(_ entry: Int) -> UInt64 { UInt64(mbr.u32(entry + 12)) * sectorSize }
        let layout = CardLayout(bootStart: start(446), bootBytes: bytes(446), dataStart: start(478), dataBytes: bytes(478))
        guard layout.bootStart > 0, layout.bootBytes > 0, layout.dataStart > layout.bootStart, layout.dataBytes > 0 else {
            throw FlashError.disk("This card's partition table is damaged")
        }
        return layout
    }

    /// Reads the layout through `read(offset, count)`.
    public static func read(_ read: (UInt64, Int) throws -> Data) throws -> CardLayout {
        try parse(mbr: read(0, 512))
    }
}

/// Reads files from the root folder of a FAT16 partition, as the card's boot
/// partition is, without mounting it: `features` and `gizlet.log`.
public enum FATRootReader {
    /// The contents of the root-folder file `name` (matched without case), at
    /// most `limit` bytes; nil when there is no such file.
    public static func file(_ name: String, partitionStart: UInt64, partitionBytes: UInt64, limit: Int = 4 << 20,
                            read: (UInt64, Int) throws -> Data) throws -> Data? {
        let bad = FlashError.disk("The boot partition cannot be read")
        let boot = try read(partitionStart, 512)
        guard boot.count == 512 else { throw bad }
        let sectorSize = Int(boot.u16(11))
        let clusterSectors = Int(boot[boot.startIndex + 13])
        let reserved = Int(boot.u16(14))
        let fatCount = Int(boot[boot.startIndex + 16])
        let rootEntries = Int(boot.u16(17))
        let fatSectors = Int(boot.u16(22))
        guard [512, 1024, 2048, 4096].contains(sectorSize), clusterSectors > 0, clusterSectors.nonzeroBitCount == 1,
              reserved > 0, fatCount > 0, rootEntries > 0, fatSectors > 0 else { throw bad }
        let rootStart = UInt64((reserved + fatCount * fatSectors) * sectorSize)
        let rootBytes = (rootEntries * 32 + sectorSize - 1) / sectorSize * sectorSize
        let dataStart = rootStart + UInt64(rootBytes)
        let clusterBytes = clusterSectors * sectorSize
        guard dataStart < partitionBytes else { throw bad }
        let root = try read(partitionStart + rootStart, rootBytes)
        guard root.count == rootBytes else { throw bad }

        var longName = ""
        let nameOffsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
        let wanted = name.lowercased()
        for entry in stride(from: 0, to: rootBytes, by: 32) {
            let first = root[root.startIndex + entry]
            if first == 0 { break }
            if first == 0xE5 { longName = ""; continue }
            let attributes = root[root.startIndex + entry + 11]
            if attributes == 0x0F {
                if first & 0x40 != 0 { longName = "" }
                if longName.utf16.count < 260 {
                    let fragment = nameOffsets.map { root.u16(entry + $0) }.prefix { $0 != 0 && $0 != 0xFFFF }
                    longName = String(decoding: fragment, as: UTF16.self) + longName
                }
                continue
            }
            defer { longName = "" }
            guard attributes & 0x18 == 0 else { continue }  // volume labels and folders
            let base = String(decoding: root[(root.startIndex + entry)..<(root.startIndex + entry + 8)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let ext = String(decoding: root[(root.startIndex + entry + 8)..<(root.startIndex + entry + 11)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let shortName = ext.isEmpty ? base : "\(base).\(ext)"
            guard longName.lowercased() == wanted || (longName.isEmpty && shortName.lowercased() == wanted) else { continue }
            let size = Int(root.u32(entry + 28))
            var cluster = Int(root.u16(entry + 26))
            var contents = Data()
            let wantedBytes = min(size, limit)
            var visited = 0
            while contents.count < wantedBytes {
                guard cluster >= 2, cluster < 0xFFF0, visited < 1 << 16 else { break }
                visited += 1
                let offset = dataStart + UInt64(cluster - 2) * UInt64(clusterBytes)
                guard offset + UInt64(clusterBytes) <= partitionBytes else { throw bad }
                contents.append(try read(partitionStart + offset, min(clusterBytes, wantedBytes - contents.count)))
                let fatEntry = try read(partitionStart + UInt64(reserved * sectorSize + cluster * 2), 2)
                guard fatEntry.count == 2 else { throw bad }
                cluster = Int(fatEntry.u16(0))
            }
            return contents
        }
        return nil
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

    public var model: String?
    /// The kernel's `Machine model:` exactly, as an image's update models list it.
    public var machineModel: String?
    public var lastBoot: Date?
    public var features: Set<String>

    public init(model: String? = nil, machineModel: String? = nil, lastBoot: Date? = nil, features: Set<String> = []) {
        self.model = model
        self.machineModel = machineModel
        self.lastBoot = lastBoot
        self.features = features
    }

    /// Whether the system applies changes left in `device/inbox/` (Gizlet OS 0.5.0 and later).
    public var supportsInbox: Bool { features.contains(Self.cardInbox) }

    /// Reads the boot partition mounted at `volume`.
    public static func read(volume: URL) -> BootInfo {
        let log = volume.appendingPathComponent("gizlet.log")
        let date = (try? FileManager.default.attributesOfItem(atPath: log.path)[.modificationDate]) as? Date
        let text = readHead(log, limit: 1 << 20)
        return BootInfo(model: model(fromLog: text), machineModel: machineModel(fromLog: text), lastBoot: date,
                        features: features(readHead(volume.appendingPathComponent("features"), limit: 64 << 10)))
    }

    /// Reads the boot partition of a card or image through `read(offset, count)`.
    public static func read(layout: CardLayout, _ read: (UInt64, Int) throws -> Data) throws -> BootInfo {
        let log = try FATRootReader.file("gizlet.log", partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, limit: 1 << 20, read: read)
        let features = try FATRootReader.file("features", partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, limit: 64 << 10, read: read)
        return BootInfo(model: model(fromLog: log), machineModel: machineModel(fromLog: log), features: self.features(features))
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
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: limit)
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
