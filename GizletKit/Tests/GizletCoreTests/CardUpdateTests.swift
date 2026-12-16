import Foundation
@testable import GizletCore
import Testing

@Suite struct CardUpdateTests {
    let dataOffset = 2 << 20
    let bootOffset = 64 * 512

    private func image() -> Data {
        var image = Data(repeating: 0, count: 3 << 20)
        image.replaceSubrange(440..<444, with: [0x30, 0x50, 0x33, 0x36])
        for (entry, type, sector, size) in [(446, 0x0e, 64, 128), (462, 0x83, 192, 3904), (478, 0x83, 4096, 2048)] {
            image[entry + 4] = UInt8(type)
            setInteger(sector, at: entry + 8, in: &image, bytes: 4)
            setInteger(size, at: entry + 12, in: &image, bytes: 4)
        }
        image.replaceSubrange(510..<512, with: [0x55, 0xaa])
        setInteger(512, at: bootOffset + 11, in: &image, bytes: 2)
        setInteger(1, at: bootOffset + 14, in: &image, bytes: 2)
        image[bootOffset + 16] = 2
        setInteger(16, at: bootOffset + 17, in: &image, bytes: 2)
        setInteger(1, at: bootOffset + 22, in: &image, bytes: 2)
        let superblock = dataOffset + 1024
        image.replaceSubrange((superblock + 56)..<(superblock + 58), with: [0x53, 0xef])
        image.replaceSubrange((superblock + 104)..<(superblock + 120),
                              with: [0xce, 0xf5, 0x8f, 0x4f, 0xa7, 0xa3, 0x40, 0xac, 0x9c, 0xb3, 0xbd, 0x8d, 0x89, 0xaa, 0xb6, 0x5f])
        return image
    }

    private func setInteger(_ value: Int, at offset: Int, in data: inout Data, bytes: Int) {
        for index in 0..<bytes {
            data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    @Test func updatesSystemAndPreservesEveryDataByte() throws {
        let directory = try temporaryDirectory()
        var original = image()
        var card = original
        card.append(Data(repeating: 0xda, count: 2 << 20))
        setInteger(6144, at: 490, in: &card, bytes: 4)
        card[dataOffset + 2048] = 0xab
        original[bootOffset + 4096] = 0x42
        let result = try update(original, card: card, in: directory)
        #expect(result[bootOffset + 4096] == 0x42)
        #expect(result[478..<494] == card[478..<494])
        #expect(result[dataOffset...] == card[dataOffset...])
    }

    @Test func rejectsAnOlderDataLayoutWithoutWriting() throws {
        let directory = try temporaryDirectory()
        let original = image()
        var card = original
        card[dataOffset + 1024 + 104] ^= 1
        #expect(throws: FlashError.updateIncompatible) { try update(original, card: card, in: directory) }
        #expect(try Data(contentsOf: directory.appendingPathComponent("card")) == card)
    }

    @Test func rejectsBootSetupWithoutWriting() throws {
        let directory = try temporaryDirectory()
        let original = image()
        var card = original
        let root = bootOffset + 1536
        card.replaceSubrange(root..<(root + 11), with: "SETUP   INI".utf8)
        #expect(throws: FlashError.updateBootFiles) { try update(original, card: card, in: directory) }
        #expect(try Data(contentsOf: directory.appendingPathComponent("card")) == card)
    }

    @Test func updatingReadsOnlyItsVerifiedSnapshot() throws {
        let directory = try temporaryDirectory()
        var original = image()
        var card = original
        original.append(Data(repeating: 0, count: 4 << 20))
        card.append(Data(repeating: 0, count: 4 << 20))
        let movedDataOffset = 5 << 20
        setInteger(movedDataOffset / 512, at: 486, in: &original, bytes: 4)
        setInteger(movedDataOffset / 512, at: 486, in: &card, bytes: 4)
        let originalSuperblock = (dataOffset + 1024)..<(dataOffset + 2048)
        let movedSuperblock = (movedDataOffset + 1024)..<(movedDataOffset + 2048)
        let superblock = original[originalSuperblock]
        original.replaceSubrange(movedSuperblock, with: superblock)
        card.replaceSubrange(movedSuperblock, with: superblock)
        let laterByte = 4 << 20 | 8192
        original[laterByte] = 0xde
        var replaced = false
        let result = try update(original, card: card, in: directory) { phase, imageURL in
            guard phase == .writing, !replaced else { return }
            let handle = try! FileHandle(forWritingTo: imageURL)
            try! handle.seek(toOffset: UInt64(laterByte))
            try! handle.write(contentsOf: Data([0xad]))
            try! handle.close()
            replaced = true
        }
        #expect(replaced)
        #expect(result[laterByte] == 0xde)
        #expect(result[movedDataOffset...] == card[movedDataOffset...])
    }

    private func update(_ image: Data, card: Data, in directory: URL, boardSelection: BoardSelection? = nil,
                        progress: (WritePhase, URL) -> Void = { _, _ in }) throws -> Data {
        let imageURL = try write(image, to: directory, name: "image")
        let cardURL = try write(card, to: directory, name: "card")
        let prepared = PreparedImage(url: imageURL, size: UInt64(image.count), sha256: sha256(of: image),
                                     isGizletR36S: true, releaseTag: nil)
        let descriptor = open(cardURL.path, O_RDWR)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        try CardWriter().write(prepared, to: descriptor, blockSize: 512, capacity: UInt64(card.count), keepData: true,
                               boardSelection: boardSelection) { phase, _, _ in
            progress(phase, imageURL)
        }
        return try Data(contentsOf: cardURL)
    }

    /// Builds a minimal FAT16 layout inside `bootOffset` containing `dtbs/` with LFN entries
    /// for `selection.txt` and `boards.json` (plus an optional root `force-*` flag).
    private func imageWithDtbs(selection: String? = "auto\n", boardsJSON: String? = nil, legacyForceFlag: String? = nil) -> Data {
        var img = image()
        // FAT16 geometry in `image()`: sectorSize=512, reserved=1, fatCount=2, fatSectors=1, rootEntries=16
        // -> clusterSectors = 1 (512B clusters), fat1=boot+512, fat2=boot+1024, root=boot+1536 (512B), data=boot+2048
        img[bootOffset + 13] = 1
        let fat1 = bootOffset + 512
        let root = bootOffset + 1536
        let dataStart = bootOffset + 2048
        // FAT header entries 0, 1
        setInteger(0xFFF8, at: fat1, in: &img, bytes: 2)
        setInteger(0xFFFF, at: fat1 + 2, in: &img, bytes: 2)

        func writeLFN(name: String, short83: [UInt8], attr: UInt8, cluster: Int, size: Int, at offset: inout Int) {
            let utf16 = Array(name.utf16)
            let chunks = (utf16.count + 12) / 13
            // Checksum of 11-byte short name
            var sum: UInt8 = 0
            for b in short83 { sum = ((sum & 1) << 7) &+ (sum >> 1) &+ b }
            let nameOffsets = [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]
            for seq in stride(from: chunks, through: 1, by: -1) {
                let base = offset
                img[base] = UInt8(seq) | (seq == chunks ? 0x40 : 0)
                img[base + 11] = 0x0F
                img[base + 13] = sum
                let startChar = (seq - 1) * 13
                for idx in 0..<13 {
                    let pos = startChar + idx
                    let code: UInt16
                    if pos < utf16.count { code = utf16[pos] }
                    else if pos == utf16.count { code = 0x0000 }
                    else { code = 0xFFFF }
                    setInteger(Int(code), at: base + nameOffsets[idx], in: &img, bytes: 2)
                }
                offset += 32
            }
            img.replaceSubrange(offset..<(offset + 11), with: short83)
            img[offset + 11] = attr
            setInteger(cluster, at: offset + 26, in: &img, bytes: 2)
            setInteger(size, at: offset + 28, in: &img, bytes: 4)
            offset += 32
        }

        var rootPos = root
        if selection != nil || boardsJSON != nil {
            // Root entry for directory "DTBS" at cluster 2
            img.replaceSubrange(rootPos..<(rootPos + 11), with: Array("DTBS       ".utf8))
            img[rootPos + 11] = 0x10
            setInteger(2, at: rootPos + 26, in: &img, bytes: 2)
            setInteger(0xFFFF, at: fat1 + 2 * 2, in: &img, bytes: 2)
            rootPos += 32

            var dtbsPos = dataStart // cluster 2
            var nextCluster = 3
            if let selection {
                let bytes = Array(selection.utf8)
                writeLFN(name: "selection.txt", short83: Array("SELECT~1TXT".utf8), attr: 0x20,
                         cluster: nextCluster, size: bytes.count, at: &dtbsPos)
                setInteger(0xFFFF, at: fat1 + nextCluster * 2, in: &img, bytes: 2)
                let off = dataStart + (nextCluster - 2) * 512
                img.replaceSubrange(off..<(off + bytes.count), with: bytes)
                nextCluster += 1
            }
            if let boardsJSON {
                let bytes = Array(boardsJSON.utf8)
                writeLFN(name: "boards.json", short83: Array("BOARDS~1JSO".utf8), attr: 0x20,
                         cluster: nextCluster, size: bytes.count, at: &dtbsPos)
                setInteger(0xFFFF, at: fat1 + nextCluster * 2, in: &img, bytes: 2)
                let off = dataStart + (nextCluster - 2) * 512
                img.replaceSubrange(off..<(off + bytes.count), with: bytes)
                nextCluster += 1
            }
        }
        if let legacyForceFlag {
            writeLFN(name: legacyForceFlag, short83: Array("FORCE-~1   ".utf8), attr: 0x20,
                     cluster: 0, size: 0, at: &rootPos)
        }
        return img
    }

    @Test func parsesBoardSelectionRulesMatchingUBoot() {
        #expect(BoardSelection.parse("auto\n") == .auto)
        #expect(BoardSelection.parse("\u{FEFF}# comment\r\n  AUTO \r\n") == .auto)
        #expect(BoardSelection.parse("") == .auto)
        #expect(BoardSelection.parse("G80C.DTB\r\n") == .dtb("g80c.dtb"))
        #expect(BoardSelection.parse("# pick\n\t r36max-1024.dtb \n") == .dtb("r36max-1024.dtb"))
        #expect(BoardSelection.parse("../etc/passwd.dtb") == nil)
        #expect(BoardSelection.parse("sub/g80c.dtb") == nil)
        #expect(BoardSelection.parse("g80c.txt") == nil)
        #expect(BoardSelection.parse(".hidden.dtb") == nil)
        #expect(BoardSelection.parse("a..b.dtb") == nil)
    }

    @Test func readsDtbsCatalogAndPatchesSelectionOnEraseAndVerify() throws {
        let directory = try temporaryDirectory()
        let catalogJSON = #"{"schema_version":1,"default_dtb":"r36s-v30.dtb","boards":[{"id":"r36-g80ca","dtb":"g80c.dtb","name":"R36S Clone (G80C)","hint":{"en":"G80CA"},"root":"PARTUUID=36335030-02"}]}"#
        let raw = imageWithDtbs(selection: "auto\n", boardsJSON: catalogJSON)
        let readRaw: (UInt64, Int) throws -> Data = { off, cnt in
            Data(raw[Int(off)..<min(raw.count, Int(off) + cnt)])
        }
        let layout = try CardLayout.read(readRaw)
        let catalog = try #require(try FATRootReader.boardCatalog(partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, read: readRaw))
        #expect(catalog.boards.count == 1)
        #expect(catalog.boards[0].dtb == "g80c.dtb")

        let imageURL = try write(raw, to: directory, name: "new.img")
        let cardURL = try write(Data(count: raw.count), to: directory, name: "card.img")
        let prepared = PreparedImage(url: imageURL, size: UInt64(raw.count), sha256: sha256(of: raw), isGizletR36S: true, releaseTag: "v0.13.0")
        let fd = open(cardURL.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }
        try CardWriter().write(prepared, to: fd, blockSize: 512, capacity: UInt64(raw.count),
                               boardSelection: .dtb("g80c.dtb")) { _, _, _ in }

        let written = try Data(contentsOf: cardURL)
        let readWritten: (UInt64, Int) throws -> Data = { off, cnt in
            Data(written[Int(off)..<min(written.count, Int(off) + cnt)])
        }
        let selData = try #require(try FATRootReader.file("dtbs/selection.txt", partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, read: readWritten))
        #expect(String(decoding: selData, as: UTF8.self) == "g80c.dtb\n")
        // Verify source image on disk was not mutated
        #expect(try Data(contentsOf: imageURL) == raw)
    }

    @Test func keepDataUpdatePreservesSelectionAndMigratesLegacyForceFlag() throws {
        let directory = try temporaryDirectory()
        let newImg = imageWithDtbs(selection: "auto\n")

        // 1. Existing card has dtbs/selection.txt = r36s-v20.dtb -> preserved across update
        let cardWithSel = imageWithDtbs(selection: "r36s-v20.dtb\n")
        let updated1 = try update(newImg, card: cardWithSel, in: directory)
        let read1: (UInt64, Int) throws -> Data = { off, cnt in Data(updated1[Int(off)..<min(updated1.count, Int(off) + cnt)]) }
        let layout1 = try CardLayout.read(read1)
        let sel1 = try #require(try FATRootReader.file("dtbs/selection.txt", partitionStart: layout1.bootStart, partitionBytes: layout1.bootBytes, read: read1))
        #expect(String(decoding: sel1, as: UTF8.self) == "r36s-v20.dtb\n")

        // 2. Older card has legacy force-g80c without dtbs/ -> migrated to g80c.dtb
        let legacyCard = imageWithDtbs(selection: nil, boardsJSON: nil, legacyForceFlag: "force-g80c")
        let updated2 = try update(newImg, card: legacyCard, in: directory)
        let read2: (UInt64, Int) throws -> Data = { off, cnt in Data(updated2[Int(off)..<min(updated2.count, Int(off) + cnt)]) }
        let layout2 = try CardLayout.read(read2)
        let sel2 = try #require(try FATRootReader.file("dtbs/selection.txt", partitionStart: layout2.bootStart, partitionBytes: layout2.bootBytes, read: read2))
        #expect(String(decoding: sel2, as: UTF8.self) == "g80c.dtb\n")

        // 3. Flashing an older image without dtbs/selection.txt skips patching cleanly
        let oldImg = imageWithDtbs(selection: nil, boardsJSON: nil)
        let updated3 = try update(oldImg, card: cardWithSel, in: directory)
        let read3: (UInt64, Int) throws -> Data = { off, cnt in Data(updated3[Int(off)..<min(updated3.count, Int(off) + cnt)]) }
        let layout3 = try CardLayout.read(read3)
        #expect(try FATRootReader.file("dtbs/selection.txt", partitionStart: layout3.bootStart, partitionBytes: layout3.bootBytes, read: read3) == nil)
    }

    @Test func updatesMultiSoCAndCrossSoCCardsPreservingDataAndSelection() throws {
        let directory = try temporaryDirectory()
        func withSignature(_ data: Data, _ sig: UInt32) -> Data {
            var copy = data
            for i in 0..<4 { copy[440 + i] = UInt8((sig >> (8 * UInt32(i))) & 0xFF) }
            return copy
        }

        // Same-SoC updates succeed on A133 and H700 while preserving the data partition.
        for sig in [CardLayout.a133DiskSignature, CardLayout.h700DiskSignature] {
            var newImage = withSignature(image(), sig)
            var card = newImage
            card.append(Data(repeating: 0xda, count: 1 << 20))
            setInteger(4096, at: 490, in: &card, bytes: 4)
            card[dataOffset + 2048] = 0x99
            newImage[bootOffset + 4096] = 0x77
            let result = try update(newImage, card: card, in: directory)
            #expect(result[bootOffset + 4096] == 0x77)
            #expect(result[dataOffset...] == card[dataOffset...])
        }

        // Cross-SoC keep-data update (A133 card -> RK3326 image) preserves GIZLETDATA,
        // writes the target SoC disk signature, and leaves RK3326's default dtbs/selection.txt
        // intact when no explicit boardSelection is given (never copying A133's DTB over).
        var a133Card = withSignature(imageWithDtbs(selection: "sun50i-a133-trimui-brick-pro.dtb\n"), CardLayout.a133DiskSignature)
        a133Card.append(Data(repeating: 0x5c, count: 1 << 20))
        setInteger(4096, at: 490, in: &a133Card, bytes: 4)
        a133Card[dataOffset + 2048] = 0xab
        let rk3326Image = imageWithDtbs(selection: "auto\n")
        let crossResult1 = try update(rk3326Image, card: a133Card, in: directory)
        #expect(crossResult1[440..<444] == rk3326Image[440..<444])
        #expect(crossResult1[478..<494] == a133Card[478..<494])
        #expect(crossResult1[dataOffset...] == a133Card[dataOffset...])
        let readCross1: (UInt64, Int) throws -> Data = { off, cnt in Data(crossResult1[Int(off)..<min(crossResult1.count, Int(off) + cnt)]) }
        let layoutCross1 = try CardLayout.read(readCross1)
        let selCross1 = try #require(try FATRootReader.file("dtbs/selection.txt", partitionStart: layoutCross1.bootStart, partitionBytes: layoutCross1.bootBytes, read: readCross1))
        #expect(String(decoding: selCross1, as: UTF8.self) == "auto\n")

        // Cross-SoC keep-data update with explicit boardSelection (RK3326 card -> H700 image + RG40XX H DTB).
        let h700Image = withSignature(imageWithDtbs(selection: "sun50i-h700-anbernic-rg35xx-plus.dtb\n"), CardLayout.h700DiskSignature)
        let crossResult2 = try update(h700Image, card: a133Card, in: directory,
                                      boardSelection: .dtb("sun50i-h700-anbernic-rg40xx-h.dtb"))
        #expect(crossResult2[440..<444] == h700Image[440..<444])
        #expect(crossResult2[dataOffset...] == a133Card[dataOffset...])
        let readCross2: (UInt64, Int) throws -> Data = { off, cnt in Data(crossResult2[Int(off)..<min(crossResult2.count, Int(off) + cnt)]) }
        let layoutCross2 = try CardLayout.read(readCross2)
        let selCross2 = try #require(try FATRootReader.file("dtbs/selection.txt", partitionStart: layoutCross2.bootStart, partitionBytes: layoutCross2.bootBytes, read: readCross2))
        #expect(String(decoding: selCross2, as: UTF8.self) == "sun50i-h700-anbernic-rg40xx-h.dtb\n")
    }
}
