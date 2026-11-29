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

    private func update(_ image: Data, card: Data, in directory: URL, progress: (WritePhase, URL) -> Void = { _, _ in }) throws -> Data {
        let imageURL = try write(image, to: directory, name: "image")
        let cardURL = try write(card, to: directory, name: "card")
        let prepared = PreparedImage(url: imageURL, size: UInt64(image.count), sha256: sha256(of: image),
                                     isGizletR36S: true, releaseTag: nil)
        let descriptor = open(cardURL.path, O_RDWR)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        try CardWriter().write(prepared, to: descriptor, blockSize: 512, capacity: UInt64(card.count), keepData: true) { phase, _, _ in
            progress(phase, imageURL)
        }
        return try Data(contentsOf: cardURL)
    }
}
