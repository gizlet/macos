import Darwin
import Foundation

/// Pure-Swift cleanroom formatter for Microsoft exFAT (Revision 1.00) partitions,
/// producing `GIZLETDATA` with canonical `apps/` and `shared/` top-level directories
/// directly on a raw disk descriptor or file buffer without mounting through DiskArbitration.
public enum ExFATFormatter {
    public static let sectorSize: UInt64 = 512
    public static let bytesPerSectorShift: UInt8 = 9
    public static let defaultVolumeLabel = "GIZLETDATA"
    public static let defaultDirectories = ["apps", "shared"]

    /// Canonical `shared/launcher/README.md` written into fresh `GIZLETDATA` volumes so users
    /// immediately see custom BGM/SFX instructions even before the handheld's first boot.
    /// Must stay under 4,096 bytes so it always fits in a single exFAT cluster.
    public static let launcherReadmeText = """
    # Gizlet Launcher Custom Audio / 质子 OS 启动器自定义音乐与音效

    Place your own audio files in this folder (`GIZLETDATA/shared/launcher/`) to customize the Gizlet OS Launcher's background music (BGM) and UI sound effects (SFX).

    把自己的音频文件放到这个目录（`GIZLETDATA/shared/launcher/`）即可自定义质子 OS 启动器的背景音乐（BGM）与界面音效（SFX）。

    > This `README.md` is created and updated automatically by Gizlet OS. Your other files in this folder are never modified or removed.
    > 本 `README.md` 会在刷机或系统更新后自动创建并更新，目录中你的其他文件不会被修改或删除。

    ## Directory Layout / 目录结构

    ```text
    shared/launcher/
      README.md          (managed by Gizlet OS / 系统自动维护)
      bgm.mp3            (optional single BGM: .mp3, .ogg, or .wav / 单曲背景音乐)
      bgm/               (optional playlist folder; plays in alphabetical order / 多曲循环目录)
        01-shop.mp3
        02-plaza.ogg
      sfx/               (optional UI sound overrides: .wav, .ogg, or .mp3 / 界面音效目录)
        move.wav
        confirm.wav
        back.wav
        open.wav
        close.wav
        on.wav
        off.wav
        edge.wav
        tab.wav
        volume.wav
        launch.wav
    ```

    ## Background Music (BGM) / 背景音乐

    - **Single track / 单曲循环**: Put `bgm.mp3`, `bgm.ogg`, or `bgm.wav` directly in `shared/launcher/` (priority: `.mp3` > `.ogg` > `.wav`).
    - **Playlist / 多曲轮播**: Put `.mp3`, `.ogg`, or `.wav` files in `shared/launcher/bgm/` (used when no root `bgm.*` file is present; played in alphabetical order, up to 64 tracks).
    - **Limit / 限制**: Max 24 MB per file. Unreadable files are skipped; if none can play, the built-in BGM plays instead.

    ## UI Sound Effects (SFX) / 界面音效

    Place matching files in `shared/launcher/sfx/` (or directly in `shared/launcher/`). Priority per cue: `.wav` > `.ogg` > `.mp3`.

    | File / 文件名 | Trigger / 触发场景 |
    | --- | --- |
    | `move` | Move focus / 移动焦点 |
    | `confirm` | Confirm (`A`) / 确认（A 键） |
    | `back` | Go back (`B`) / 返回（B 键） |
    | `open` | Open drawer or menu / 打开抽屉或菜单 |
    | `close` | Close drawer or menu / 关闭抽屉或菜单 |
    | `on` | Toggle on / 开关打开 |
    | `off` | Toggle off / 开关关闭 |
    | `edge` | Hit list edge / 到达列表边缘 |
    | `tab` | Switch tab (`L1` / `R1`) / 切换标签页（L1 / R1） |
    | `volume` | Volume feedback / 音量调节反馈 |
    | `launch` | Launch app or game / 启动游戏或应用 |

    - **Limits / 限制**: Max 1 MB and 3 seconds per file. `.wav` gives the lowest latency.
    - **Formats / 支持格式**: `.wav`, `.ogg`, `.mp3` (case-insensitive; `.flac` and `.m4a` are not supported).
    - **Reset / 恢复默认**: Delete any custom file and restart the launcher (or open and close an app) to restore the built-in sound.

    Full guide / 完整教程: https://gizlet.io/blog/custom-launcher-audio

    """
    public static let launcherReadmeData = Data(launcherReadmeText.utf8)

    /// Computed geometry for an exFAT volume.
    public struct Geometry: Equatable, Sendable {
        public let partitionOffset: UInt64
        public let volumeLength: UInt64
        public let sectorsPerClusterShift: UInt8
        public let sectorsPerCluster: UInt64
        public let clusterBytes: UInt64
        public let fatOffset: UInt32
        public let fatLength: UInt32
        public let clusterHeapOffset: UInt32
        public let clusterCount: UInt32
        public let bitmapBytes: UInt64
        public let bitmapClusters: UInt32
        public let upcaseStartCluster: UInt32
        public let upcaseClusters: UInt32
        public let rootCluster: UInt32
        public let directoryClusters: [UInt32]
        /// Optional `shared/launcher/` directory cluster and its `README.md` file cluster.
        public let launcherCluster: UInt32?
        public let launcherReadmeCluster: UInt32?
        public let allocatedClusters: UInt32

        /// Byte offset of `cluster` (2-based) relative to the start of the partition.
        public func clusterOffset(_ cluster: UInt32) -> UInt64 {
            UInt64(clusterHeapOffset) * sectorSize + UInt64(cluster - 2) * clusterBytes
        }

        /// Free bytes available to user files right after formatting.
        public var freeBytes: UInt64 {
            guard clusterCount > allocatedClusters else { return 0 }
            return UInt64(clusterCount - allocatedClusters) * clusterBytes
        }
    }

    /// Compressed BMP Unicode Up-case Table (exFAT 1.00 §7.2) plus its 65,536-entry lookup table
    /// and 32-bit `TableChecksum`. Built once per process from the Unicode BMP simple uppercase mapping.
    public struct UpcaseTable: Sendable {
        public let encoded: Data
        public let checksum: UInt32
        private let map: [UInt16]

        public static let shared = UpcaseTable()

        private init() {
            var table = [UInt16](repeating: 0, count: 65536)
            for code in 0..<65536 {
                table[code] = UInt16(code)
            }
            // Populate cleanroom simple 1:1 BMP uppercase mappings using Foundation's root Unicode mapping.
            for code in 0..<65536 {
                if (0xD800...0xDFFF).contains(code) { continue }
                guard let scalar = Unicode.Scalar(code) else { continue }
                let upper = String(scalar).uppercased()
                var iterator = upper.utf16.makeIterator()
                if let first = iterator.next(), iterator.next() == nil, first != UInt16(code) {
                    table[code] = first
                }
            }
            self.map = table
            let encoded = Self.compress(table)
            self.encoded = encoded
            self.checksum = Self.tableChecksum(encoded)
        }

        public func upper(_ codeUnit: UInt16) -> UInt16 {
            map[Int(codeUnit)]
        }

        /// Encodes the full 65,536-entry table with exFAT 0xFFFF identity-run compression (§7.2.1.3).
        static func compress(_ table: [UInt16]) -> Data {
            let limit = table.count
            var out = Data()
            out.reserveCapacity(8192)
            var i = 0
            while i < limit {
                if table[i] == UInt16(i) {
                    var runEnd = i
                    while runEnd < limit && table[runEnd] == UInt16(runEnd) && (runEnd - i) < 0xFFFF {
                        runEnd += 1
                    }
                    let runLen = runEnd - i
                    if runLen >= 3 {
                        appendLE16(&out, 0xFFFF)
                        appendLE16(&out, UInt16(runLen))
                        i = runEnd
                        continue
                    }
                }
                appendLE16(&out, table[i])
                i += 1
            }
            return out
        }

        /// exFAT 1.00 §7.2.1.2 32-bit TableChecksum.
        public static func tableChecksum(_ data: Data) -> UInt32 {
            var sum: UInt32 = 0
            for byte in data {
                sum = ((sum & 1) != 0 ? 0x8000_0000 : 0) &+ (sum >> 1) &+ UInt32(byte)
            }
            return sum
        }

        /// exFAT 1.00 §7.6.4 16-bit NameHash over uppercased UTF-16LE code units.
        public func nameHash(_ name: String) -> UInt16 {
            var hash: UInt16 = 0
            for unit in name.utf16 {
                let u = upper(unit)
                let lo = UInt8(truncatingIfNeeded: u)
                let hi = UInt8(truncatingIfNeeded: u >> 8)
                hash = ((hash & 1) != 0 ? 0x8000 : 0) &+ (hash >> 1) &+ UInt16(lo)
                hash = ((hash & 1) != 0 ? 0x8000 : 0) &+ (hash >> 1) &+ UInt16(hi)
            }
            return hash
        }
    }

    /// Standard exFAT cluster-size shift for a volume of `sectors` 512-byte sectors:
    /// - `< 256 MiB` -> 4 KiB (`shift = 3`)
    /// - `< 32 GiB`  -> 32 KiB (`shift = 6`)
    /// - `>= 32 GiB` -> 128 KiB (`shift = 8`)
    public static func sectorsPerClusterShift(forSectors sectors: UInt64) -> UInt8 {
        if sectors < (256 << 11) { return 3 }  // < 256 MiB -> 4 KiB
        if sectors < (32 << 21) { return 6 }   // < 32 GiB  -> 32 KiB
        return 8                                // >= 32 GiB -> 128 KiB
    }

    /// Computes exFAT volume geometry for a partition of `volumeLength` 512-byte sectors at
    /// `partitionOffset` sectors from disk byte 0. Returns `nil` if the partition is too small.
    public static func geometry(partitionOffset: UInt64, volumeLength: UInt64,
                                directoryCount: Int = defaultDirectories.count,
                                includeLauncherReadme: Bool = true) -> Geometry? {
        guard volumeLength >= 256, directoryCount >= 0 else { return nil }
        let spcShift = sectorsPerClusterShift(forSectors: volumeLength)
        let spc = UInt64(1) << UInt64(spcShift)
        let clusterBytes = spc * sectorSize
        let largeVolume = volumeLength >= 16_384 // >= 8 MiB: align FAT & Cluster Heap to 1 MiB
        let fatOffset64: UInt64 = largeVolume ? 2048 : 24
        let heapAlignment: UInt64 = largeVolume ? max(2048, spc) : spc
        guard volumeLength > fatOffset64 else { return nil }

        // Converge on (fatLength, clusterHeapOffset, clusterCount) so FAT always covers clusterCount + 2 entries.
        var clusterCount64 = (volumeLength - fatOffset64) / spc
        var fatLength64: UInt64 = 0
        var heapOffset64: UInt64 = 0
        for _ in 0..<8 {
            let maxClusters: UInt64 = 0xFFFF_FFF5
            clusterCount64 = min(clusterCount64, maxClusters)
            fatLength64 = ((clusterCount64 + 2) * 4 + sectorSize - 1) / sectorSize
            heapOffset64 = ((fatOffset64 + fatLength64 + heapAlignment - 1) / heapAlignment) * heapAlignment
            guard volumeLength > heapOffset64 else { return nil }
            let nextCount = min((volumeLength - heapOffset64) / spc, maxClusters)
            if nextCount == clusterCount64 {
                break
            }
            clusterCount64 = nextCount
        }
        // Recompute fatLength/heapOffset one last time for the converged clusterCount, verifying invariant.
        fatLength64 = ((clusterCount64 + 2) * 4 + sectorSize - 1) / sectorSize
        heapOffset64 = ((fatOffset64 + fatLength64 + heapAlignment - 1) / heapAlignment) * heapAlignment
        guard volumeLength > heapOffset64 else { return nil }
        clusterCount64 = min((volumeLength - heapOffset64) / spc, 0xFFFF_FFF5)
        guard fatLength64 * (sectorSize / 4) >= clusterCount64 + 2,
              fatOffset64 <= UInt64(UInt32.max),
              fatLength64 <= UInt64(UInt32.max),
              heapOffset64 <= UInt64(UInt32.max),
              clusterCount64 <= UInt64(UInt32.max) else {
            return nil
        }

        let bitmapBytes = (clusterCount64 + 7) / 8
        let bitmapClusters64 = (bitmapBytes + clusterBytes - 1) / clusterBytes
        let upcaseBytes = UInt64(UpcaseTable.shared.encoded.count)
        let upcaseClusters64 = (upcaseBytes + clusterBytes - 1) / clusterBytes
        let extraLauncherClusters: UInt64 = includeLauncherReadme ? 2 : 0
        let allocated64 = bitmapClusters64 + upcaseClusters64 + 1 + UInt64(directoryCount) + extraLauncherClusters
        guard clusterCount64 >= allocated64 + 1 else { return nil }

        let bitmapClusters = UInt32(bitmapClusters64)
        let upcaseStart = 2 + bitmapClusters
        let upcaseClusters = UInt32(upcaseClusters64)
        let rootCluster = upcaseStart + upcaseClusters
        let dirClusters = (0..<directoryCount).map { rootCluster + 1 + UInt32($0) }
        let launcherCluster: UInt32? = includeLauncherReadme ? (rootCluster + 1 + UInt32(directoryCount)) : nil
        let launcherReadmeCluster: UInt32? = launcherCluster.map { $0 + 1 }

        return Geometry(
            partitionOffset: partitionOffset,
            volumeLength: volumeLength,
            sectorsPerClusterShift: spcShift,
            sectorsPerCluster: spc,
            clusterBytes: clusterBytes,
            fatOffset: UInt32(fatOffset64),
            fatLength: UInt32(fatLength64),
            clusterHeapOffset: UInt32(heapOffset64),
            clusterCount: UInt32(clusterCount64),
            bitmapBytes: bitmapBytes,
            bitmapClusters: bitmapClusters,
            upcaseStartCluster: upcaseStart,
            upcaseClusters: upcaseClusters,
            rootCluster: rootCluster,
            directoryClusters: dirClusters,
            launcherCluster: launcherCluster,
            launcherReadmeCluster: launcherReadmeCluster,
            allocatedClusters: UInt32(allocated64)
        )
    }

    /// Exact free bytes available in a freshly formatted exFAT partition of `sectors` 512-byte sectors.
    public static func freeBytes(sectors: UInt64, directoryCount: Int = defaultDirectories.count,
                                 includeLauncherReadme: Bool = true) -> UInt64? {
        geometry(partitionOffset: 0, volumeLength: sectors, directoryCount: directoryCount,
                 includeLauncherReadme: includeLauncherReadme)?.freeBytes
    }

    /// Result metadata from formatting an exFAT partition.
    public struct FormatResult: Equatable, Sendable {
        public let geometry: Geometry
        public let volumeSerial: UInt32
        public let volumeLabel: String
    }

    /// Formats an exFAT partition starting at `partitionByteOffset` (which must be a multiple of
    /// `blockSize` and 512 bytes) inside open descriptor `descriptor`. Writes and verifies Main &
    /// Backup Boot Regions, FAT, Allocation Bitmap, Up-case Table, Root Directory (`volumeLabel` +
    /// `directories`), and zeroed initial directory clusters. Does NOT modify the MBR.
    public static func format(
        descriptor: Int32,
        partitionStartSector: UInt64,
        volumeLengthSectors: UInt64,
        blockSize: Int = 512,
        volumeLabel: String = defaultVolumeLabel,
        directories: [String] = defaultDirectories,
        volumeSerial: UInt32? = nil,
        date: Date = Date()
    ) throws -> FormatResult {
        try format(
            descriptor: descriptor,
            partitionStartSector: partitionStartSector,
            volumeLengthSectors: volumeLengthSectors,
            blockSize: blockSize,
            volumeLabel: volumeLabel,
            directories: directories,
            volumeSerial: volumeSerial,
            date: date,
            beforeVerify: nil
        )
    }

    static func format(
        descriptor: Int32,
        partitionStartSector: UInt64,
        volumeLengthSectors: UInt64,
        blockSize: Int = 512,
        volumeLabel: String = defaultVolumeLabel,
        directories: [String] = defaultDirectories,
        volumeSerial: UInt32? = nil,
        date: Date = Date(),
        beforeVerify: ((Geometry) throws -> Void)?
    ) throws -> FormatResult {
        guard blockSize > 0, (4096 % blockSize) == 0 else {
            throw FlashError.write("Unsupported sector size (\(blockSize)) for exFAT formatting")
        }
        let partitionByteOffset = partitionStartSector * sectorSize
        guard partitionByteOffset % UInt64(blockSize) == 0 else {
            throw FlashError.write("Partition 4 offset is not aligned to disk sector size")
        }
        let labelUnits = Array(volumeLabel.utf16)
        guard labelUnits.count <= 11 else {
            throw FlashError.write("exFAT volume label exceeds 11 characters")
        }
        for name in directories {
            guard !name.isEmpty, name.utf16.count <= 255 else {
                throw FlashError.write("Invalid exFAT initial directory name")
            }
        }
        let sharedIndex = directories.firstIndex { $0.caseInsensitiveCompare("shared") == .orderedSame }
        let includeLauncherReadme = sharedIndex != nil
        guard let geom = geometry(partitionOffset: partitionStartSector, volumeLength: volumeLengthSectors,
                                  directoryCount: directories.count,
                                  includeLauncherReadme: includeLauncherReadme) else {
            throw FlashError.write("Partition 4 is too small to format as exFAT")
        }
        guard !includeLauncherReadme || UInt64(launcherReadmeData.count) <= geom.clusterBytes else {
            throw FlashError.write("Launcher README exceeds exFAT cluster size")
        }

        let serial = volumeSerial ?? randomNonZeroSerial()
        let bootRegion = buildBootRegion(geometry: geom, serial: serial)
        let fatHead = buildFATHead(geometry: geom)
        let bitmap = buildAllocationBitmap(geometry: geom)
        let upcase = buildUpcaseClusterData(geometry: geom)
        let rootDir = buildRootDirectory(geometry: geom, volumeLabel: volumeLabel, directories: directories, date: date)
        let emptyCluster = Data(count: Int(geom.clusterBytes))
        let timestamp = dosTimestampUTC(date)
        let upcaseTable = UpcaseTable.shared
        let sharedDirData: Data? = geom.launcherCluster.map { launcherCluster in
            var cluster = Data(count: Int(geom.clusterBytes))
            let entrySet = buildDirectoryEntrySet(
                name: "launcher",
                firstCluster: launcherCluster,
                clusterBytes: geom.clusterBytes,
                timestamp: timestamp,
                upcase: upcaseTable
            )
            cluster.replaceSubrange(0..<entrySet.count, with: entrySet)
            return cluster
        }
        let launcherDirData: Data? = geom.launcherReadmeCluster.map { readmeCluster in
            var cluster = Data(count: Int(geom.clusterBytes))
            let entrySet = buildFileEntrySet(
                name: "README.md",
                firstCluster: readmeCluster,
                dataLength: UInt64(launcherReadmeData.count),
                timestamp: timestamp,
                upcase: upcaseTable
            )
            cluster.replaceSubrange(0..<entrySet.count, with: entrySet)
            return cluster
        }
        let readmeClusterData: Data? = geom.launcherReadmeCluster.map { _ in
            var cluster = Data(count: Int(geom.clusterBytes))
            cluster.replaceSubrange(0..<launcherReadmeData.count, with: launcherReadmeData)
            return cluster
        }

        // 1. Main Boot Region (sectors 0..11) + Backup Boot Region (sectors 12..23) = 12 KiB (4 KiB aligned).
        var bothBootRegions = Data(capacity: bootRegion.count * 2)
        bothBootRegions.append(bootRegion)
        bothBootRegions.append(bootRegion)
        try writeAligned(descriptor, at: partitionByteOffset, data: bothBootRegions, blockSize: blockSize)

        // 2. FAT Region: write active entries and zero-fill the rest of the FAT so no stale sectors remain.
        let fatByteOffset = partitionByteOffset + UInt64(geom.fatOffset) * sectorSize
        let fatTotalBytes = UInt64(geom.fatLength) * sectorSize
        let fatTailOffset = fatByteOffset + UInt64(fatHead.count)
        let fatTailLength = fatTotalBytes > UInt64(fatHead.count) ? (fatTotalBytes - UInt64(fatHead.count)) : 0
        try writeAligned(descriptor, at: fatByteOffset, data: fatHead, blockSize: blockSize)
        if fatTailLength > 0 {
            try zeroRange(descriptor, at: fatTailOffset, length: fatTailLength, blockSize: blockSize)
        }

        // 3. Allocation Bitmap clusters (starting at cluster 2).
        let bitmapOffset = partitionByteOffset + geom.clusterOffset(2)
        try writeAligned(descriptor, at: bitmapOffset, data: bitmap, blockSize: blockSize)

        // 4. Up-case Table clusters.
        let upcaseOffset = partitionByteOffset + geom.clusterOffset(geom.upcaseStartCluster)
        try writeAligned(descriptor, at: upcaseOffset, data: upcase, blockSize: blockSize)

        // 5. Root Directory cluster.
        let rootOffset = partitionByteOffset + geom.clusterOffset(geom.rootCluster)
        try writeAligned(descriptor, at: rootOffset, data: rootDir, blockSize: blockSize)

        // 6. Initial top-level directory clusters (`apps/`, `shared/`) plus `shared/launcher/README.md`.
        for (index, cluster) in geom.directoryClusters.enumerated() {
            let dirOffset = partitionByteOffset + geom.clusterOffset(cluster)
            let data = (index == sharedIndex ? sharedDirData : nil) ?? emptyCluster
            try writeAligned(descriptor, at: dirOffset, data: data, blockSize: blockSize)
        }
        if let launcherCluster = geom.launcherCluster, let launcherDirData {
            try writeAligned(descriptor, at: partitionByteOffset + geom.clusterOffset(launcherCluster),
                             data: launcherDirData, blockSize: blockSize)
        }
        if let readmeCluster = geom.launcherReadmeCluster, let readmeClusterData {
            try writeAligned(descriptor, at: partitionByteOffset + geom.clusterOffset(readmeCluster),
                             data: readmeClusterData, blockSize: blockSize)
        }

        // Flush to media and read back EVERY written metadata region before committing the MBR entry.
        try syncDescriptor(descriptor)
        try beforeVerify?(geom)
        try verifyAligned(descriptor, at: partitionByteOffset, expected: bothBootRegions, blockSize: blockSize, label: "exFAT boot region")
        try verifyAligned(descriptor, at: fatByteOffset, expected: fatHead, blockSize: blockSize, label: "exFAT FAT")
        if fatTailLength > 0 {
            try verifyZeroRange(descriptor, at: fatTailOffset, length: fatTailLength, blockSize: blockSize, label: "exFAT FAT tail")
        }
        try verifyAligned(descriptor, at: bitmapOffset, expected: bitmap, blockSize: blockSize, label: "exFAT allocation bitmap")
        try verifyAligned(descriptor, at: upcaseOffset, expected: upcase, blockSize: blockSize, label: "exFAT up-case table")
        try verifyAligned(descriptor, at: rootOffset, expected: rootDir, blockSize: blockSize, label: "exFAT root directory")
        for (index, cluster) in geom.directoryClusters.enumerated() {
            let dirOffset = partitionByteOffset + geom.clusterOffset(cluster)
            if index == sharedIndex, let sharedDirData {
                try verifyAligned(descriptor, at: dirOffset, expected: sharedDirData, blockSize: blockSize,
                                  label: "exFAT directory \(directories[index])")
            } else {
                try verifyZeroRange(descriptor, at: dirOffset, length: geom.clusterBytes, blockSize: blockSize,
                                    label: "exFAT directory \(directories[index])")
            }
        }
        if let launcherCluster = geom.launcherCluster, let launcherDirData {
            try verifyAligned(descriptor, at: partitionByteOffset + geom.clusterOffset(launcherCluster),
                              expected: launcherDirData, blockSize: blockSize, label: "exFAT directory shared/launcher")
        }
        if let readmeCluster = geom.launcherReadmeCluster, let readmeClusterData {
            try verifyAligned(descriptor, at: partitionByteOffset + geom.clusterOffset(readmeCluster),
                              expected: readmeClusterData, blockSize: blockSize, label: "exFAT file shared/launcher/README.md")
        }

        return FormatResult(geometry: geom, volumeSerial: serial, volumeLabel: volumeLabel)
    }

    // MARK: On-disk structure builders (Microsoft exFAT 1.00)

    /// Main Boot Region: sectors 0..11 (6,144 bytes).
    static func buildBootRegion(geometry geom: Geometry, serial: UInt32) -> Data {
        var region = Data(count: 12 * Int(sectorSize))

        // Sector 0: Main Boot Sector (§3.1)
        region[0] = 0xEB; region[1] = 0x76; region[2] = 0x90
        region.replaceSubrange(3..<11, with: "EXFAT   ".utf8)
        // 11..<64 MustBeZero (already 0)
        putLE64(&region, 64, geom.partitionOffset)
        putLE64(&region, 72, geom.volumeLength)
        putLE32(&region, 80, geom.fatOffset)
        putLE32(&region, 84, geom.fatLength)
        putLE32(&region, 88, geom.clusterHeapOffset)
        putLE32(&region, 92, geom.clusterCount)
        putLE32(&region, 96, geom.rootCluster)
        putLE32(&region, 100, serial)
        putLE16(&region, 104, 0x0100) // FileSystemRevision 1.00
        putLE16(&region, 106, 0x0000) // VolumeFlags: clean, ActiveFat 0
        region[108] = bytesPerSectorShift
        region[109] = geom.sectorsPerClusterShift
        region[110] = 1               // NumberOfFats
        region[111] = 0x80            // DriveSelect
        let percentInUse = UInt8(min(100, (UInt64(geom.allocatedClusters) * 100) / UInt64(geom.clusterCount)))
        region[112] = percentInUse
        // 113..<510 Reserved + BootCode (zeros)
        region[510] = 0x55
        region[511] = 0xAA

        // Sectors 1..8: Extended Boot Sectors (§3.2) — signature 0xAA550000 at bytes 508..511.
        for sector in 1...8 {
            let base = sector * Int(sectorSize)
            region[base + 508] = 0x00
            region[base + 509] = 0x00
            region[base + 510] = 0x55
            region[base + 511] = 0xAA
        }

        // Sector 9: OEM Parameters (zeros), Sector 10: Reserved (zeros).

        // Sector 11: Boot Checksum Sector (§3.3.4) — 128 LE copies of the 32-bit checksum over sectors 0..10.
        let checksum = bootChecksum(region.prefix(11 * Int(sectorSize)))
        let checksumBase = 11 * Int(sectorSize)
        for i in stride(from: 0, to: Int(sectorSize), by: 4) {
            putLE32(&region, checksumBase + i, checksum)
        }
        return region
    }

    /// exFAT 1.00 §3.3.4 Boot Checksum over sectors 0..10 (5,632 bytes), skipping VolumeFlags (106..107) and PercentInUse (112).
    public static func bootChecksum(_ sectors0To10: Data) -> UInt32 {
        var sum: UInt32 = 0
        let count = min(sectors0To10.count, 11 * Int(sectorSize))
        for i in 0..<count {
            if i == 106 || i == 107 || i == 112 { continue }
            let byte = sectors0To10[sectors0To10.startIndex + i]
            sum = ((sum & 1) != 0 ? 0x8000_0000 : 0) &+ (sum >> 1) &+ UInt32(byte)
        }
        return sum
    }

    /// Builds the populated leading portion of the FAT (padded up to a multiple of 4096 bytes, capped at fatLength * 512).
    static func buildFATHead(geometry geom: Geometry) -> Data {
        let entriesNeeded = Int(2 + geom.allocatedClusters)
        let bytesNeeded = entriesNeeded * 4
        let fatTotalBytes = Int(min(UInt64(geom.fatLength) * sectorSize, UInt64(Int.max)))
        let aligned = min(fatTotalBytes, ((bytesNeeded + 4095) / 4096) * 4096)
        let length = max(aligned, min(fatTotalBytes, 4096))
        var fat = Data(count: length)

        putLE32(&fat, 0, 0xFFFF_FFF8) // Media descriptor
        putLE32(&fat, 4, 0xFFFF_FFFF) // Reserved

        func writeChain(start: UInt32, count: UInt32) {
            guard count > 0 else { return }
            for i in 0..<count {
                let cluster = start + i
                let next: UInt32 = (i + 1 < count) ? (cluster + 1) : 0xFFFF_FFFF
                putLE32(&fat, Int(cluster) * 4, next)
            }
        }

        writeChain(start: 2, count: geom.bitmapClusters)
        writeChain(start: geom.upcaseStartCluster, count: geom.upcaseClusters)
        writeChain(start: geom.rootCluster, count: 1)
        for cluster in geom.directoryClusters {
            writeChain(start: cluster, count: 1)
        }
        if let launcherCluster = geom.launcherCluster {
            writeChain(start: launcherCluster, count: 1)
        }
        if let readmeCluster = geom.launcherReadmeCluster {
            writeChain(start: readmeCluster, count: 1)
        }
        return fat
    }

    /// Builds the full Allocation Bitmap cluster buffer (`bitmapClusters * clusterBytes`), setting bits 0..<allocatedClusters.
    static func buildAllocationBitmap(geometry geom: Geometry) -> Data {
        var data = Data(count: Int(UInt64(geom.bitmapClusters) * geom.clusterBytes))
        for i in 0..<Int(geom.allocatedClusters) {
            data[i / 8] |= UInt8(1 << (i % 8))
        }
        return data
    }

    /// Builds the Up-case Table cluster buffer (`upcaseClusters * clusterBytes`).
    static func buildUpcaseClusterData(geometry geom: Geometry) -> Data {
        var data = Data(count: Int(UInt64(geom.upcaseClusters) * geom.clusterBytes))
        let encoded = UpcaseTable.shared.encoded
        data.replaceSubrange(0..<encoded.count, with: encoded)
        return data
    }

    /// Builds the Root Directory cluster (Volume Label + Allocation Bitmap + Up-case Table + directory entry sets).
    static func buildRootDirectory(geometry geom: Geometry, volumeLabel: String,
                                   directories: [String], date: Date) -> Data {
        var cluster = Data(count: Int(geom.clusterBytes))
        var cursor = 0

        // 1. Volume Label Directory Entry (0x83, §7.3)
        let labelUnits = Array(volumeLabel.utf16)
        if !labelUnits.isEmpty {
            cluster[cursor] = 0x83
            cluster[cursor + 1] = UInt8(labelUnits.count)
            for (i, unit) in labelUnits.enumerated() {
                putLE16(&cluster, cursor + 2 + i * 2, unit)
            }
            cursor += 32
        }

        // 2. Allocation Bitmap Directory Entry (0x81, §7.1)
        cluster[cursor] = 0x81
        cluster[cursor + 1] = 0x00 // First Allocation Bitmap
        putLE32(&cluster, cursor + 20, 2)
        putLE64(&cluster, cursor + 24, geom.bitmapBytes)
        cursor += 32

        // 3. Up-case Table Directory Entry (0x82, §7.2)
        let upcase = UpcaseTable.shared
        cluster[cursor] = 0x82
        putLE32(&cluster, cursor + 4, upcase.checksum)
        putLE32(&cluster, cursor + 20, geom.upcaseStartCluster)
        putLE64(&cluster, cursor + 24, UInt64(upcase.encoded.count))
        cursor += 32

        // 4. Initial directory entry sets (`apps/`, `shared/`)
        let timestamp = dosTimestampUTC(date)
        for (index, name) in directories.enumerated() {
            let entrySet = buildDirectoryEntrySet(
                name: name,
                firstCluster: geom.directoryClusters[index],
                clusterBytes: geom.clusterBytes,
                timestamp: timestamp,
                upcase: upcase
            )
            cluster.replaceSubrange(cursor..<(cursor + entrySet.count), with: entrySet)
            cursor += entrySet.count
        }
        return cluster
    }

    /// Builds a File (0x85) + Stream Extension (0xC0) + File Name (0xC1...) entry set for a directory.
    static func buildDirectoryEntrySet(name: String, firstCluster: UInt32, clusterBytes: UInt64,
                                       timestamp: UInt32, upcase: UpcaseTable) -> Data {
        buildEntrySet(name: name, fileAttributes: 0x0010, firstCluster: firstCluster,
                      dataLength: clusterBytes, timestamp: timestamp, upcase: upcase)
    }

    /// Builds a File (0x85) + Stream Extension (0xC0) + File Name (0xC1...) entry set for a regular file.
    static func buildFileEntrySet(name: String, firstCluster: UInt32, dataLength: UInt64,
                                  timestamp: UInt32, upcase: UpcaseTable) -> Data {
        buildEntrySet(name: name, fileAttributes: 0x0020, firstCluster: firstCluster,
                      dataLength: dataLength, timestamp: timestamp, upcase: upcase)
    }

    private static func buildEntrySet(name: String, fileAttributes: UInt16, firstCluster: UInt32,
                                      dataLength: UInt64, timestamp: UInt32, upcase: UpcaseTable) -> Data {
        let nameUnits = Array(name.utf16)
        let nameEntryCount = (nameUnits.count + 14) / 15
        let secondaryCount = 1 + nameEntryCount
        var set = Data(count: (1 + secondaryCount) * 32)

        // Primary: File Directory Entry (0x85, §7.4)
        set[0] = 0x85
        set[1] = UInt8(secondaryCount)
        // Bytes 2..3: SetChecksum (computed below)
        putLE16(&set, 4, fileAttributes)
        putLE32(&set, 8, timestamp)  // CreateTimestamp
        putLE32(&set, 12, timestamp) // LastModifiedTimestamp
        putLE32(&set, 16, timestamp) // LastAccessedTimestamp
        set[20] = 0    // Create10msIncrement
        set[21] = 0    // LastModified10msIncrement
        set[22] = 0x80 // CreateUtcOffset: valid, UTC+0
        set[23] = 0x80 // LastModifiedUtcOffset: valid, UTC+0
        set[24] = 0x80 // LastAccessedUtcOffset: valid, UTC+0

        // Secondary 1: Stream Extension Directory Entry (0xC0, §7.6)
        let s1 = 32
        set[s1] = 0xC0
        set[s1 + 1] = 0x01 // GeneralSecondaryFlags: AllocationPossible = 1, NoFatChain = 0
        set[s1 + 3] = UInt8(nameUnits.count)
        putLE16(&set, s1 + 4, upcase.nameHash(name))
        putLE64(&set, s1 + 8, dataLength)  // ValidDataLength
        putLE32(&set, s1 + 20, firstCluster)
        putLE64(&set, s1 + 24, dataLength) // DataLength

        // Secondary 2..N: File Name Directory Entries (0xC1, §7.7)
        for entryIdx in 0..<nameEntryCount {
            let base = (2 + entryIdx) * 32
            set[base] = 0xC1
            set[base + 1] = 0x00
            let start = entryIdx * 15
            let end = min(start + 15, nameUnits.count)
            for j in start..<end {
                putLE16(&set, base + 2 + (j - start) * 2, nameUnits[j])
            }
        }

        // Compute SetChecksum (§7.4.1.2) over all entries in set, skipping bytes 2 and 3.
        putLE16(&set, 2, entrySetChecksum(set))
        return set
    }

    /// exFAT 1.00 §7.4.1.2 16-bit Entry Set Checksum.
    public static func entrySetChecksum(_ entries: Data) -> UInt16 {
        var sum: UInt16 = 0
        for i in 0..<entries.count {
            if i == 2 || i == 3 { continue }
            let byte = entries[entries.startIndex + i]
            sum = ((sum & 1) != 0 ? 0x8000 : 0) &+ (sum >> 1) &+ UInt16(byte)
        }
        return sum
    }

    /// DOS 32-bit timestamp in UTC (§7.4.8).
    public static func dosTimestampUTC(_ date: Date) -> UInt32 {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = UInt32(max(0, min(127, (c.year ?? 2026) - 1980)))
        let month = UInt32(max(1, min(12, c.month ?? 1)))
        let day = UInt32(max(1, min(31, c.day ?? 1)))
        let hour = UInt32(max(0, min(23, c.hour ?? 0)))
        let minute = UInt32(max(0, min(59, c.minute ?? 0)))
        let doubleSecond = UInt32(max(0, min(29, (c.second ?? 0) / 2)))
        return (year << 25) | (month << 21) | (day << 16) | (hour << 11) | (minute << 5) | doubleSecond
    }

    private static func randomNonZeroSerial() -> UInt32 {
        while true {
            let value = UInt32.random(in: 1...UInt32.max)
            if value != 0 { return value }
        }
    }

    // MARK: Aligned raw-disk I/O helpers

    fileprivate static func writeAligned(_ descriptor: Int32, at offset: UInt64, data: Data, blockSize: Int) throws {
        guard !data.isEmpty else { return }
        let rounded = ((data.count + blockSize - 1) / blockSize) * blockSize
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: rounded, alignment: 4096)
        defer { buffer.deallocate() }
        data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: data.count)
        if rounded > data.count {
            buffer.advanced(by: data.count).initializeMemory(as: UInt8.self, repeating: 0, count: rounded - data.count)
        }
        try transfer(rounded, at: offset) { pwrite(descriptor, buffer.advanced(by: $0), $1, off_t($2)) }
    }

    fileprivate static func zeroRange(_ descriptor: Int32, at offset: UInt64, length: UInt64, blockSize: Int) throws {
        let chunkSize = 4 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 4096)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: chunkSize)
        var done: UInt64 = 0
        while done < length {
            let raw = Int(min(UInt64(chunkSize), length - done))
            let rounded = ((raw + blockSize - 1) / blockSize) * blockSize
            try transfer(rounded, at: offset + done) { pwrite(descriptor, buffer.advanced(by: $0), $1, off_t($2)) }
            done += UInt64(rounded)
        }
    }

    fileprivate static func verifyAligned(_ descriptor: Int32, at offset: UInt64, expected: Data,
                                          blockSize: Int, label: String) throws {
        let chunkSize = 4 << 20
        var done = 0
        while done < expected.count {
            let count = min(chunkSize, expected.count - done)
            let readBack = try readBytes(descriptor, at: offset + UInt64(done), count: count, sector: blockSize)
            let slice = expected[(expected.startIndex + done)..<(expected.startIndex + done + count)]
            guard readBack.count == count, readBack.elementsEqual(slice) else {
                throw FlashError.verify("The card did not keep the \(label) written at byte \(offset + UInt64(done)); it may be failing or have fake capacity.")
            }
            done += count
        }
    }

    fileprivate static func verifyZeroRange(_ descriptor: Int32, at offset: UInt64, length: UInt64,
                                            blockSize: Int, label: String) throws {
        guard length > 0 else { return }
        let maxChunk = 4 << 20
        let firstRaw = Int(min(UInt64(maxChunk), length))
        let allocSize = min(maxChunk, ((firstRaw + blockSize - 1) / blockSize) * blockSize)
        let zeroBuffer = UnsafeMutableRawPointer.allocate(byteCount: allocSize, alignment: 4096)
        let readBuffer = UnsafeMutableRawPointer.allocate(byteCount: allocSize, alignment: 4096)
        defer {
            zeroBuffer.deallocate()
            readBuffer.deallocate()
        }
        zeroBuffer.initializeMemory(as: UInt8.self, repeating: 0, count: allocSize)

        var done: UInt64 = 0
        while done < length {
            let raw = Int(min(UInt64(allocSize), length - done))
            let rounded = ((raw + blockSize - 1) / blockSize) * blockSize
            var movedTotal = 0
            while movedTotal < rounded {
                let moved = pread(descriptor, readBuffer.advanced(by: movedTotal), rounded - movedTotal,
                                  off_t(offset + done) + off_t(movedTotal))
                if moved < 0 {
                    if errno == EINTR { continue }
                    throw FlashError.disk("The card cannot be read (\(String(cString: strerror(errno))))")
                }
                guard moved > 0 else {
                    throw FlashError.verify("The card ended early while verifying the \(label) at byte \(offset + done + UInt64(movedTotal)); it may be failing or have fake capacity.")
                }
                movedTotal += moved
            }
            guard memcmp(readBuffer, zeroBuffer, raw) == 0 else {
                throw FlashError.verify("The card did not keep the \(label) written at byte \(offset + done); it may be failing or have fake capacity.")
            }
            done += UInt64(raw)
        }
    }

    fileprivate static func syncDescriptor(_ descriptor: Int32) throws {
        if fsync(descriptor) != 0 && errno != EINVAL && errno != ENOTSUP && errno != ENOTTY {
            throw FlashError.write("The card did not finish writing (\(String(cString: strerror(errno))))")
        }
        // DKIOCSYNCHRONIZECACHE on raw BSD block/char disk devices (ignored on plain files).
        _ = ioctl(descriptor, 0x2000_6416)
    }

    private static func transfer(_ length: Int, at offset: UInt64, _ io: (Int, Int, UInt64) -> Int) throws {
        var done = 0
        while done < length {
            let moved = io(done, length - done, offset + UInt64(done))
            if moved < 0 {
                if errno == EINTR { continue }
                throw FlashError.write("The card stopped at byte \(offset + UInt64(done)) (\(String(cString: strerror(errno))))")
            }
            guard moved > 0 else {
                throw FlashError.write("The card ended at byte \(offset + UInt64(done))")
            }
            done += moved
        }
    }

    private static func appendLE16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    fileprivate static func putLE16(_ data: inout Data, _ offset: Int, _ value: UInt16) {
        data[data.startIndex + offset] = UInt8(truncatingIfNeeded: value)
        data[data.startIndex + offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    fileprivate static func putLE32(_ data: inout Data, _ offset: Int, _ value: UInt32) {
        data[data.startIndex + offset] = UInt8(truncatingIfNeeded: value)
        data[data.startIndex + offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        data[data.startIndex + offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        data[data.startIndex + offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    fileprivate static func putLE64(_ data: inout Data, _ offset: Int, _ value: UInt64) {
        for i in 0..<8 {
            data[data.startIndex + offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
        }
    }
}

/// Partition 4 (`GIZLETDATA` exFAT) creation and atomic MBR update for fresh `storage-v2` cards.
public enum CardPartitioning {
    public struct UserDataPartition: Equatable, Sendable {
        public let startSector: UInt64
        public let sectors: UInt64
        public let volumeSerial: UInt32
        public let freeBytes: UInt64

        public var startBytes: UInt64 { startSector * CardLayout.sectorSize }
        public var bytes: UInt64 { sectors * CardLayout.sectorSize }
    }

    /// Creates and formats MBR partition 4 (`type = 0x07`, exFAT `GIZLETDATA` with `apps/` and
    /// `shared/`) on a freshly flashed `storage-v2` card after partition 3 has been grown to its
    /// capped target size.
    ///
    /// Ordering is crash-safe:
    /// 1. Formats and verifies the entire exFAT filesystem at the 1 MiB-aligned region after p3.
    /// 2. Atomically commits MBR entry 4 (`494..<510`), syncs the device, and verifies sector 0.
    ///
    /// Returns `nil` if the card already has partition 4 or has less than 512 MiB remaining.
    @discardableResult
    public static func createAndFormatUserDataPartition(
        descriptor: Int32,
        capacity: UInt64,
        blockSize: Int = 512,
        minimumBytes: UInt64 = CardGrowth.minimumUserDataBytes,
        volumeLabel: String = ExFATFormatter.defaultVolumeLabel,
        directories: [String] = ExFATFormatter.defaultDirectories,
        volumeSerial: UInt32? = nil,
        date: Date = Date()
    ) throws -> UserDataPartition? {
        try createAndFormatUserDataPartition(
            descriptor: descriptor,
            capacity: capacity,
            blockSize: blockSize,
            minimumBytes: minimumBytes,
            volumeLabel: volumeLabel,
            directories: directories,
            volumeSerial: volumeSerial,
            date: date,
            beforeVerify: nil
        )
    }

    @discardableResult
    static func createAndFormatUserDataPartition(
        descriptor: Int32,
        capacity: UInt64,
        blockSize: Int = 512,
        minimumBytes: UInt64 = CardGrowth.minimumUserDataBytes,
        volumeLabel: String = ExFATFormatter.defaultVolumeLabel,
        directories: [String] = ExFATFormatter.defaultDirectories,
        volumeSerial: UInt32? = nil,
        date: Date = Date(),
        beforeVerify: ((ExFATFormatter.Geometry) throws -> Void)?
    ) throws -> UserDataPartition? {
        let mbrReadSize = max(512, blockSize)
        var sector0 = try readBytes(descriptor, at: 0, count: mbrReadSize, sector: blockSize)
        guard sector0.count == mbrReadSize else {
            throw FlashError.disk("The card's partition table cannot be read")
        }
        let layout = try CardLayout.parse(mbr: sector0, capacity: capacity)
        guard !layout.isFourPartition else {
            return nil
        }
        let p3EndSector = (layout.dataStart + layout.dataBytes) / CardLayout.sectorSize
        let p4StartSector = ((p3EndSector + 2047) / 2048) * 2048
        let diskSectors = capacity / CardLayout.sectorSize
        let alignedDiskEnd = min((diskSectors / 2048) * 2048, 0xFFFF_FFFF)
        guard alignedDiskEnd > p4StartSector else { return nil }
        let p4Sectors = alignedDiskEnd - p4StartSector
        guard p4Sectors * CardLayout.sectorSize >= minimumBytes,
              p4StartSector <= UInt64(UInt32.max),
              p4Sectors <= UInt64(UInt32.max) else {
            return nil
        }

        // Step 1: Write and verify ALL exFAT metadata before touching the MBR.
        let formatted = try ExFATFormatter.format(
            descriptor: descriptor,
            partitionStartSector: p4StartSector,
            volumeLengthSectors: p4Sectors,
            blockSize: blockSize,
            volumeLabel: volumeLabel,
            directories: directories,
            volumeSerial: volumeSerial,
            date: date,
            beforeVerify: beforeVerify
        )

        // Step 2: Populate MBR partition 4 entry (bytes 494..<510), flush, and verify.
        let entry = CardLayout.userDataEntryOffset
        sector0[entry + 0] = 0x00 // inactive
        sector0[entry + 1] = 0xFE // start CHS
        sector0[entry + 2] = 0xFF
        sector0[entry + 3] = 0xFF
        sector0[entry + 4] = CardLayout.userDataPartitionType // 0x07 exFAT
        sector0[entry + 5] = 0xFE // end CHS
        sector0[entry + 6] = 0xFF
        sector0[entry + 7] = 0xFF
        ExFATFormatter.putLE32(&sector0, entry + 8, UInt32(p4StartSector))
        ExFATFormatter.putLE32(&sector0, entry + 12, UInt32(p4Sectors))

        try ExFATFormatter.writeAligned(descriptor, at: 0, data: sector0, blockSize: blockSize)
        try ExFATFormatter.syncDescriptor(descriptor)
        try ExFATFormatter.verifyAligned(descriptor, at: 0, expected: sector0, blockSize: blockSize, label: "partition table")

        return UserDataPartition(
            startSector: p4StartSector,
            sectors: p4Sectors,
            volumeSerial: formatted.volumeSerial,
            freeBytes: formatted.geometry.freeBytes
        )
    }
}
