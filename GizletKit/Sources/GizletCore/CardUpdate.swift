import Darwin
import Foundation

/// A file preserved from `GIZLETBOOT` across a keep-data system update.
public struct PreservedBootFile: Equatable, Sendable {
    public static let maxBytes = 1 << 20
    public static let preservedNames = ["authorized_keys", "setup.ini"]

    public let name: String
    public let data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }

    public static func isPreservedName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\0") else {
            return false
        }
        return preservedNames.contains(name.lowercased())
    }
}

/// Safely reads and restores `authorized_keys` and `setup.ini` on `GIZLETBOOT`,
/// allowing only regular non-symlink files up to 1 MiB each.
public enum PreservedBootFiles {
    public static let maxFileBytes = PreservedBootFile.maxBytes
    private static let sectorSize = 512

    /// Reads `authorized_keys` and `setup.ini` from a raw FAT16 boot partition before overwriting it.
    /// Rejects directories, duplicate case-insensitive entries, files larger than `limit`, and corrupt,
    /// cyclic, or truncated cluster chains without modifying the card.
    static func readFromFAT16(partitionStart: UInt64, partitionBytes: UInt64, limit: Int = maxFileBytes,
                              read: (UInt64, Int) throws -> Data) throws -> [PreservedBootFile] {
        guard limit >= 0 else {
            throw FlashError.updateBootFilesInvalid("Invalid size limit for preserved boot files")
        }
        let boot = try read(partitionStart, sectorSize)
        guard boot.count == sectorSize else { throw FlashError.updateIncompatible }
        let entries = UInt64(u16(boot, 17))
        let reserved = UInt64(u16(boot, 14))
        let fatCount = UInt64(boot[boot.startIndex + 16])
        let fatSectors = UInt64(u16(boot, 22))
        let sector = UInt64(sectorSize)
        guard u16(boot, 11) == sectorSize, reserved > 0, fatCount > 0, fatSectors > 0, entries > 0 else {
            throw FlashError.updateIncompatible
        }
        let (fatTotalSectors, fatOverflow) = fatCount.multipliedReportingOverflow(by: fatSectors)
        let (rootStartSectors, rootSecOverflow) = reserved.addingReportingOverflow(fatTotalSectors)
        let (rootStart, rootStartOverflow) = rootStartSectors.multipliedReportingOverflow(by: sector)
        let (rawRootBytes, rawRootOverflow) = entries.multipliedReportingOverflow(by: 32)
        let (paddedRawRoot, padOverflow) = rawRootBytes.addingReportingOverflow(sector - 1)
        guard !fatOverflow, !rootSecOverflow, !rootStartOverflow, !rawRootOverflow, !padOverflow else {
            throw FlashError.updateIncompatible
        }
        let rootBytes = (paddedRawRoot / sector) * sector
        let (dataStart, dataOverflow) = rootStart.addingReportingOverflow(rootBytes)
        guard !dataOverflow, dataStart <= partitionBytes else {
            throw FlashError.updateIncompatible
        }

        let fatTableBytes = fatSectors * sector
        let clusterSectors = Int(boot[boot.startIndex + 13])
        var longName = ""
        let nameOffsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
        var seen = Set<String>()
        var preserved: [PreservedBootFile] = []

        for position in stride(from: UInt64(0), to: rootBytes, by: sectorSize) {
            let chunk = try read(partitionStart + rootStart + position, sectorSize)
            guard chunk.count == sectorSize else { throw FlashError.updateIncompatible }
            for entry in stride(from: 0, to: sectorSize, by: 32) {
                let first = chunk[chunk.startIndex + entry]
                if first == 0 {
                    return preserved.sorted { $0.name.lowercased() < $1.name.lowercased() }
                }
                let attributes = chunk[chunk.startIndex + entry + 11]
                if first != 0xe5 && attributes == 0x0f {
                    if first & 0x40 != 0 { longName = "" }
                    if longName.utf16.count < 260 {
                        let fragment = nameOffsets.map { u16(chunk, entry + $0) }.prefix { $0 != 0 && $0 != 0xffff }
                        longName = String(decoding: fragment, as: UTF16.self) + longName
                    }
                    continue
                }
                let currentLong = longName
                longName = ""
                if first == 0xe5 || (attributes & 0x08) != 0 { continue }

                let shortName = chunk[(chunk.startIndex + entry)..<(chunk.startIndex + entry + 11)]
                let matchedName: String?
                if !currentLong.isEmpty {
                    matchedName = PreservedBootFile.isPreservedName(currentLong) ? currentLong : nil
                } else if shortName.elementsEqual("SETUP   INI".utf8) {
                    matchedName = "setup.ini"
                } else {
                    matchedName = nil
                }
                guard let matchedName else { continue }

                guard (attributes & 0x10) == 0 else {
                    throw FlashError.updateBootFilesInvalid("“\(matchedName)” on GIZLETBOOT is a directory, not a regular file.")
                }
                guard seen.insert(matchedName.lowercased()).inserted else {
                    throw FlashError.updateBootFilesInvalid("GIZLETBOOT contains duplicate entries for “\(matchedName)”.")
                }

                let fileSize = UInt64(u32(chunk, entry + 28))
                guard fileSize <= UInt64(limit) else {
                    throw FlashError.updateBootFilesInvalid("“\(matchedName)” exceeds the \(limit) byte limit.")
                }
                if fileSize == 0 {
                    preserved.append(PreservedBootFile(name: matchedName, data: Data()))
                    continue
                }

                guard clusterSectors > 0, clusterSectors.nonzeroBitCount == 1, dataStart < partitionBytes else {
                    throw FlashError.updateBootFilesInvalid("“\(matchedName)” cannot be read because the FAT16 geometry is invalid.")
                }
                let clusterBytes = UInt64(clusterSectors) * sector
                var cluster = Int(u16(chunk, entry + 26))
                var visited = Set<Int>()
                var contents = Data()
                contents.reserveCapacity(Int(fileSize))

                while UInt64(contents.count) < fileSize {
                    guard cluster >= 2, cluster < 0xFFF0, visited.insert(cluster).inserted else {
                        throw FlashError.updateBootFilesInvalid("“\(matchedName)” has a damaged or cyclic cluster chain.")
                    }
                    let (clusterOffset, multOverflow) = UInt64(cluster - 2).multipliedReportingOverflow(by: clusterBytes)
                    let (relOffset, addOverflow) = dataStart.addingReportingOverflow(clusterOffset)
                    let (endOffset, endOverflow) = relOffset.addingReportingOverflow(clusterBytes)
                    guard !multOverflow, !addOverflow, !endOverflow, endOffset <= partitionBytes else {
                        throw FlashError.updateBootFilesInvalid("“\(matchedName)” extends beyond the boot partition.")
                    }
                    let remaining = Int(fileSize - UInt64(contents.count))
                    let want = min(Int(clusterBytes), remaining)
                    let dataChunk = try read(partitionStart + relOffset, want)
                    guard dataChunk.count == want else {
                        throw FlashError.updateBootFilesInvalid("“\(matchedName)” ended early while reading from GIZLETBOOT.")
                    }
                    contents.append(dataChunk)
                    if UInt64(contents.count) >= fileSize { break }

                    let fatOffsetInTable = UInt64(cluster) * 2
                    guard fatOffsetInTable + 2 <= fatTableBytes else {
                        throw FlashError.updateBootFilesInvalid("“\(matchedName)” points outside the FAT16 allocation table.")
                    }
                    let fatEntry = try read(partitionStart + reserved * sector + fatOffsetInTable, 2)
                    guard fatEntry.count == 2 else {
                        throw FlashError.updateBootFilesInvalid("“\(matchedName)” failed while reading the FAT16 allocation table.")
                    }
                    cluster = Int(u16(fatEntry, 0))
                }
                preserved.append(PreservedBootFile(name: matchedName, data: contents))
            }
        }
        return preserved.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Reads `authorized_keys` and `setup.ini` from a mounted `GIZLETBOOT` root without following symlinks.
    public static func readFromMountedRoot(at mountURL: URL, limit: Int = maxFileBytes) throws -> [PreservedBootFile] {
        guard limit >= 0 else {
            throw FlashError.updateBootFilesInvalid("Invalid size limit for preserved boot files")
        }
        let dirFD = open(mountURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            if errno == ELOOP || errno == ENOTDIR {
                throw FlashError.updateBootFilesInvalid("Boot partition root must be a real directory, not a symlink.")
            }
            throw FlashError.updateBootFilesInvalid("Cannot open boot partition: \(String(cString: strerror(errno)))")
        }
        defer { close(dirFD) }

        let entries = try listEntries(in: dirFD)
        var seen = Set<String>()
        var files: [PreservedBootFile] = []

        for name in entries where PreservedBootFile.isPreservedName(name) {
            guard seen.insert(name.lowercased()).inserted else {
                throw FlashError.updateBootFilesInvalid("Boot partition contains duplicate entries for “\(name)”.")
            }
            let data = try readRegularFile(named: name, in: dirFD, limit: limit)
            files.append(PreservedBootFile(name: name, data: data))
        }
        return files.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Writes preserved files to a mounted `GIZLETBOOT` root without following symlinks, flushes them,
    /// and reads every file back (bypassing the page cache where supported) to verify byte-for-byte equality.
    public static func writeAndVerify(_ files: [PreservedBootFile], toMountedRoot mountURL: URL,
                                      verifyVolume: ((Int32) throws -> Void)? = nil) throws {
        guard !files.isEmpty else { return }
        var seen = Set<String>()
        for file in files {
            guard PreservedBootFile.isPreservedName(file.name) else {
                throw FlashError.updateBootFilesInvalid("Refused unexpected boot file name “\(file.name)”.")
            }
            guard seen.insert(file.name.lowercased()).inserted else {
                throw FlashError.updateBootFilesInvalid("Duplicate preserved boot file “\(file.name)”.")
            }
            guard file.data.count <= maxFileBytes else {
                throw FlashError.updateBootFilesInvalid("“\(file.name)” exceeds the \(maxFileBytes) byte limit.")
            }
        }

        let dirFD = open(mountURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            if errno == ELOOP || errno == ENOTDIR {
                throw FlashError.updateBootFilesInvalid("Boot partition root must be a real directory, not a symlink.")
            }
            throw FlashError.updateBootFilesInvalid("Cannot open mounted GIZLETBOOT: \(String(cString: strerror(errno)))")
        }
        defer { close(dirFD) }

        try verifyVolume?(dirFD)

        var existingEntries = try listEntries(in: dirFD)
        for file in files {
            try verifyVolume?(dirFD)
            let existing = existingEntries.first(where: { $0.caseInsensitiveCompare(file.name) == .orderedSame })
            let writeFD: Int32
            if let existing {
                var st = stat()
                guard fstatat(dirFD, existing, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw FlashError.updateBootFilesInvalid("Cannot inspect existing “\(existing)”: \(String(cString: strerror(errno)))")
                }
                guard (st.st_mode & S_IFMT) == S_IFREG else {
                    throw FlashError.updateBootFilesInvalid("Existing “\(existing)” on GIZLETBOOT is not a regular file.")
                }
                if existing != file.name {
                    guard unlinkat(dirFD, existing, 0) == 0 else {
                        throw FlashError.updateBootFilesInvalid("Cannot replace “\(existing)”: \(String(cString: strerror(errno)))")
                    }
                    writeFD = openat(dirFD, file.name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
                } else {
                    writeFD = openat(dirFD, file.name, O_WRONLY | O_TRUNC | O_NOFOLLOW)
                }
            } else {
                writeFD = openat(dirFD, file.name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
            }
            guard writeFD >= 0 else {
                if errno == ELOOP {
                    throw FlashError.updateBootFilesInvalid("Refused symlink “\(file.name)” on GIZLETBOOT.")
                }
                throw FlashError.updateBootFilesInvalid("Cannot write “\(file.name)”: \(String(cString: strerror(errno)))")
            }

            do {
                var openedStat = stat()
                guard fstat(writeFD, &openedStat) == 0, (openedStat.st_mode & S_IFMT) == S_IFREG else {
                    throw FlashError.updateBootFilesInvalid("“\(file.name)” is not a regular file.")
                }
                try file.data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var written = 0
                    while written < raw.count {
                        let moved = write(writeFD, base.advanced(by: written), raw.count - written)
                        if moved < 0 {
                            if errno == EINTR { continue }
                            throw FlashError.updateBootFilesInvalid("Write failed for “\(file.name)”: \(String(cString: strerror(errno)))")
                        }
                        guard moved > 0 else {
                            throw FlashError.updateBootFilesInvalid("Short write for “\(file.name)”.")
                        }
                        written += moved
                    }
                }
                guard fsync(writeFD) == 0 else {
                    throw FlashError.updateBootFilesInvalid("Flush failed for “\(file.name)”: \(String(cString: strerror(errno)))")
                }
                close(writeFD)
            } catch {
                close(writeFD)
                throw error
            }

            try verifyVolume?(dirFD)
            let readBack = try readRegularFile(named: file.name, in: dirFD, limit: maxFileBytes, bypassCache: true)
            guard readBack == file.data else {
                throw FlashError.updateBootFilesInvalid("Verification failed after writing “\(file.name)”: read-back bytes did not match.")
            }
            if !existingEntries.contains(file.name) {
                existingEntries.removeAll { $0.caseInsensitiveCompare(file.name) == .orderedSame }
                existingEntries.append(file.name)
            }
        }
        _ = fsync(dirFD)
    }

    /// Writes a recoverable backup copy of `files` into a unique `0700` subdirectory under `backupRoot`
    /// with `0600` files using `O_CREAT | O_EXCL | O_NOFOLLOW` before overwriting the boot partition.
    public static func saveRecoveryBackup(_ files: [PreservedBootFile], in backupRoot: URL) throws -> URL {
        guard !files.isEmpty else {
            throw FlashError.updateBootFilesInvalid("No preserved boot files to back up.")
        }
        var seen = Set<String>()
        for file in files {
            guard PreservedBootFile.isPreservedName(file.name) else {
                throw FlashError.updateBootFilesInvalid("Refused unexpected boot file name “\(file.name)”.")
            }
            guard seen.insert(file.name.lowercased()).inserted else {
                throw FlashError.updateBootFilesInvalid("Duplicate preserved boot file “\(file.name)”.")
            }
            guard file.data.count <= maxFileBytes else {
                throw FlashError.updateBootFilesInvalid("“\(file.name)” exceeds the \(maxFileBytes) byte limit.")
            }
        }

        let fm = FileManager.default
        try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(backupRoot.path, 0o700)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "")
        let backupDir = backupRoot.appendingPathComponent("boot-backup-\(stamp)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        guard mkdir(backupDir.path, 0o700) == 0 else {
            throw FlashError.updateBootFilesInvalid("Cannot create boot backup directory: \(String(cString: strerror(errno)))")
        }
        let dirFD = open(backupDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            try? fm.removeItem(at: backupDir)
            throw FlashError.updateBootFilesInvalid("Cannot open boot backup directory: \(String(cString: strerror(errno)))")
        }
        defer { close(dirFD) }

        do {
            for file in files {
                let fd = openat(dirFD, file.name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else {
                    throw FlashError.updateBootFilesInvalid("Cannot create backup file “\(file.name)”: \(String(cString: strerror(errno)))")
                }
                defer { close(fd) }
                try file.data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var written = 0
                    while written < raw.count {
                        let moved = write(fd, base.advanced(by: written), raw.count - written)
                        if moved < 0 {
                            if errno == EINTR { continue }
                            throw FlashError.updateBootFilesInvalid("Cannot write backup file “\(file.name)”: \(String(cString: strerror(errno)))")
                        }
                        guard moved > 0 else {
                            throw FlashError.updateBootFilesInvalid("Short write for backup file “\(file.name)”.")
                        }
                        written += moved
                    }
                }
                guard fsync(fd) == 0 else {
                    throw FlashError.updateBootFilesInvalid("Cannot flush backup file “\(file.name)”: \(String(cString: strerror(errno)))")
                }
            }
            _ = fsync(dirFD)
            return backupDir
        } catch {
            try? fm.removeItem(at: backupDir)
            throw error
        }
    }

    /// Best-effort cleanup of a recovery backup directory after restoration succeeds and verifies.
    public static func deleteRecoveryBackup(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func listEntries(in dirFD: Int32) throws -> [String] {
        let dupFD = dup(dirFD)
        guard dupFD >= 0 else {
            throw FlashError.updateBootFilesInvalid("Cannot list boot partition: \(String(cString: strerror(errno)))")
        }
        guard let dir = fdopendir(dupFD) else {
            let err = errno
            close(dupFD)
            throw FlashError.updateBootFilesInvalid("Cannot list boot partition: \(String(cString: strerror(err)))")
        }
        defer { closedir(dir) }
        rewinddir(dir)

        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        return names
    }

    private static func readRegularFile(named name: String, in dirFD: Int32, limit: Int, bypassCache: Bool = false) throws -> Data {
        var st = stat()
        guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw FlashError.updateBootFilesInvalid("Cannot inspect “\(name)”: \(String(cString: strerror(errno)))")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw FlashError.updateBootFilesInvalid("Refused non-regular file or symlink “\(name)”.")
        }
        guard st.st_size >= 0, st.st_size <= Int64(limit) else {
            throw FlashError.updateBootFilesInvalid("“\(name)” exceeds the \(limit) byte limit.")
        }

        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ELOOP {
                throw FlashError.updateBootFilesInvalid("Refused symlink “\(name)”.")
            }
            throw FlashError.updateBootFilesInvalid("Cannot read “\(name)”: \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }
        if bypassCache {
            _ = fcntl(fd, F_NOCACHE, 1)
        }

        var openedStat = stat()
        guard fstat(fd, &openedStat) == 0, (openedStat.st_mode & S_IFMT) == S_IFREG else {
            throw FlashError.updateBootFilesInvalid("Refused non-regular file or symlink “\(name)”.")
        }
        guard openedStat.st_size >= 0, openedStat.st_size <= Int64(limit) else {
            throw FlashError.updateBootFilesInvalid("“\(name)” exceeds the \(limit) byte limit.")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < limit {
            let want = min(buffer.count, limit - data.count)
            let moved = read(fd, &buffer, want)
            if moved < 0 {
                if errno == EINTR { continue }
                throw FlashError.updateBootFilesInvalid("Read failed for “\(name)”: \(String(cString: strerror(errno)))")
            }
            if moved == 0 { break }
            data.append(buffer, count: moved)
        }
        var extra: UInt8 = 0
        if read(fd, &extra, 1) > 0 {
            throw FlashError.updateBootFilesInvalid("“\(name)” exceeds the \(limit) byte limit.")
        }
        return data
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) | (UInt16(data[data.startIndex + offset + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(u16(data, offset)) | (UInt32(u16(data, offset + 2)) << 16)
    }
}

struct CardUpdate {
    static let sectorSize = 512
    static let dataEntry = 478
    static let userDataEntry = 494
    private static let profilesUUID: [UInt8] = [0xce, 0xf5, 0x8f, 0x4f, 0xa7, 0xa3, 0x40, 0xac, 0x9c, 0xb3, 0xbd, 0x8d, 0x89, 0xaa, 0xb6, 0x5f]
    let end: UInt64
    let mbr: Data
    let selectionPatch: FAT16SelectionPatch?
    let preservedBootFiles: [PreservedBootFile]

    private struct ParsedMBR {
        let dataStart: UInt64
        let isFourPartition: Bool
    }

    init(image: FileHandle, size: UInt64, capacity: UInt64, boardSelection: BoardSelection? = nil,
         readCard: (UInt64, Int) throws -> Data) throws {
        try image.seek(toOffset: 0)
        guard let imageMBR = try image.read(upToCount: Self.sectorSize), imageMBR.count == Self.sectorSize else {
            throw FlashError.updateIncompatible
        }
        let cardMBR = try readCard(0, Self.sectorSize)
        let imageInfo = try Self.parseMBR(imageMBR, capacity: size)
        let cardInfo = try Self.parseMBR(cardMBR, capacity: capacity)
        let imageStart = imageInfo.dataStart
        let cardStart = cardInfo.dataStart
        guard imageStart == cardStart,
              Self.sectors(cardMBR, entry: Self.dataEntry) >= Self.sectors(imageMBR, entry: Self.dataEntry),
              Self.samePartition(imageMBR, cardMBR, entry: 446),
              Self.samePartition(imageMBR, cardMBR, entry: 462) else { throw FlashError.updateIncompatible }

        try image.seek(toOffset: imageStart + 1024)
        guard let imageSuperblock = try image.read(upToCount: 1024), Self.validData(imageSuperblock),
              try Self.validData(readCard(cardStart + 1024, 1024)) else { throw FlashError.updateIncompatible }

        let readImage: (UInt64, Int) throws -> Data = { offset, count in
            try image.seek(toOffset: offset)
            return try image.read(upToCount: count) ?? Data()
        }
        // Anti-downgrade guard: a 4-partition (storage-v2) card must only be updated with an
        // image whose p1/features declares `storage-v2`, refusing before any byte is written.
        let imageBootOffset = Self.start(imageMBR, entry: 446)
        let imageBootLength = Self.sectors(imageMBR, entry: 446) * UInt64(Self.sectorSize)
        let imageFeaturesData = try? FATRootReader.file("features", partitionStart: imageBootOffset,
                                                        partitionBytes: imageBootLength, limit: 64 << 10,
                                                        read: readImage)
        let imageFeatures = BootInfo.features(imageFeaturesData)
        if cardInfo.isFourPartition && !imageFeatures.contains(BootInfo.storageV2) {
            throw FlashError.updateImageTooOldForFourPartition
        }

        let bootOffset = Self.start(cardMBR, entry: 446)
        let bootLength = Self.sectors(cardMBR, entry: 446) * UInt64(Self.sectorSize)
        preservedBootFiles = try PreservedBootFiles.readFromFAT16(partitionStart: bootOffset, partitionBytes: bootLength, read: readCard)

        // Apply the caller's chosen board selection when given. Otherwise, on same-DTB-family updates
        // (including H700 LPDDR4 ↔ H700 LPDDR3), preserve existing dtbs/selection.txt (or migrate
        // legacy RK3326 force-* root flags once); on cross-SoC updates without an explicit selection,
        // leave the target image's default intact.
        let sameDTBFamily = CardLayout.sharesStartBoards(Self.u32(imageMBR, 440), Self.u32(cardMBR, 440))
        let effectiveSelection: BoardSelection? = {
            if let boardSelection { return boardSelection }
            guard sameDTBFamily else { return nil }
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
        selectionPatch = try effectiveSelection.flatMap { selection in
            try FAT16SelectionPatch.locate(inImage: readImage, selection: selection)
        }

        var updatedMBR = imageMBR
        // Preserve BOTH partition 3 (478..<494) and partition 4 (494..<510) from the card's MBR.
        // On a 3-partition card bytes 494..<510 are all zero, so copying 478..<510 handles both.
        let preservedRange = Self.dataEntry..<510
        updatedMBR.replaceSubrange(preservedRange, with: cardMBR[preservedRange])
        mbr = updatedMBR
        end = cardStart
    }

    private static func parseMBR(_ mbr: Data, capacity: UInt64) throws -> ParsedMBR {
        guard mbr.count == sectorSize, u16(mbr, 510) == 0xaa55, u32(mbr, 440) != 0,
              mbr[450] == 0x0e, mbr[466] == 0x83, mbr[482] == 0x83 else { throw FlashError.updateIncompatible }
        let diskSectors = capacity / UInt64(sectorSize)
        var end: UInt64 = 1
        for entry in [446, 462, dataEntry] {
            let sector = UInt64(u32(mbr, entry + 8))
            let count = sectors(mbr, entry: entry)
            guard sector >= end, count > 0, sector + count <= diskSectors else {
                throw FlashError.updateIncompatible
            }
            end = sector + count
        }
        let isFourPartition: Bool
        if mbr[userDataEntry..<510].allSatisfy({ $0 == 0 }) {
            isFourPartition = false
        } else {
            guard mbr[userDataEntry + 4] == CardLayout.userDataPartitionType else {
                throw FlashError.updateIncompatible
            }
            let p4Sector = UInt64(u32(mbr, userDataEntry + 8))
            let p4Count = sectors(mbr, entry: userDataEntry)
            guard p4Sector >= end, p4Count > 0, p4Sector + p4Count <= diskSectors else {
                throw FlashError.updateIncompatible
            }
            isFourPartition = true
        }
        let dataStart = start(mbr, entry: dataEntry)
        guard dataStart >= 2 << 20, dataStart % (1 << 20) == 0, sectors(mbr, entry: dataEntry) >= 4 else {
            throw FlashError.updateIncompatible
        }
        return ParsedMBR(dataStart: dataStart, isFourPartition: isFourPartition)
    }

    private static func validData(_ superblock: Data) -> Bool {
        superblock.count == 1024 && u16(superblock, 56) == 0xef53
            && superblock[104..<120].elementsEqual(profilesUUID)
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
