import Foundation
@testable import GizletCore
import Testing

@Suite struct HostFilesTests {
    @Test func scansMixedFilesNestedFoldersAndMaximalLeafEmptyDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("host-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let topFile = root.appendingPathComponent("readme.txt")
        try Data(repeating: 0x41, count: 12).write(to: topFile)

        let folder = root.appendingPathComponent("Games", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("GBA/Saves"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("EmptyParent/EmptyChild"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("SoloEmpty"), withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 100).write(to: folder.appendingPathComponent("GBA/rom.gba"))

        let plan = try HostTransferPlan.build(from: [topFile, folder])

        #expect(plan.roots.count == 2)
        #expect(plan.totalBytes == 112)
        #expect(plan.files.map(\.relativePath) == ["readme.txt", "Games/GBA/rom.gba"])
        #expect(plan.files.map(\.size) == [12, 100])
        #expect(plan.emptyDirectories == ["Games/EmptyParent/EmptyChild", "Games/GBA/Saves", "Games/SoloEmpty"])
        #expect(plan.skipped.isEmpty)
    }

    @Test func deduplicatesOverlappingParentAndChildInputs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("host-dedup-\(UUID().uuidString)", isDirectory: true)
        let dir = root.appendingPathComponent("Pack", isDirectory: true)
        let sub = dir.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = sub.appendingPathComponent("data.bin")
        try Data(repeating: 0x11, count: 42).write(to: file)

        let plan = try HostTransferPlan.build(from: [dir, sub, file, dir])

        #expect(plan.roots.count == 1)
        #expect(plan.files.count == 1)
        #expect(plan.files.first?.relativePath == "Pack/Sub/data.bin")
        #expect(plan.totalBytes == 42)
    }

    @Test func skipsSystemJunkAndSymlinksWithoutFollowingTargets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("host-skip-\(UUID().uuidString)", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        let pack = root.appendingPathComponent("Upload", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let secret = outside.appendingPathComponent("secret.txt")
        try Data(repeating: 0x99, count: 999).write(to: secret)

        try Data(repeating: 0x01, count: 10).write(to: pack.appendingPathComponent("keep.txt"))
        try Data(repeating: 0x02, count: 5).write(to: pack.appendingPathComponent(".DS_Store"))
        try Data(repeating: 0x02, count: 5).write(to: pack.appendingPathComponent("._keep.txt"))
        try Data(repeating: 0x02, count: 5).write(to: pack.appendingPathComponent("Thumbs.db"))
        try Data(repeating: 0x02, count: 5).write(to: pack.appendingPathComponent("desktop.ini"))
        try FileManager.default.createSymbolicLink(at: pack.appendingPathComponent("file-link.txt"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: pack.appendingPathComponent("dir-link"), withDestinationURL: outside)

        let plan = try HostTransferPlan.build(from: [pack])

        #expect(plan.files.map(\.relativePath) == ["Upload/keep.txt"])
        #expect(plan.totalBytes == 10)
        #expect(plan.skipped.filter { $0.reason == HostTransferPlan.reasonSystem }.count == 4)
        #expect(plan.skipped.filter { $0.reason == HostTransferPlan.reasonLink }.count == 2)
        #expect(!plan.files.contains { $0.relativePath.contains("secret") })
    }

    @Test func validatesPosixSegmentsAndUtf8LengthLimits() {
        #expect(HostTransferPlan.validateSegment("normal-file.bin") == nil)
        #expect(HostTransferPlan.validateSegment("") == HostTransferPlan.reasonInvalid)
        #expect(HostTransferPlan.validateSegment(".") == HostTransferPlan.reasonInvalid)
        #expect(HostTransferPlan.validateSegment("..") == HostTransferPlan.reasonInvalid)
        #expect(HostTransferPlan.validateSegment("a/b") == HostTransferPlan.reasonInvalid)
        // 86 CJK characters = 258 UTF-8 bytes (> 255).
        #expect(HostTransferPlan.validateSegment(String(repeating: "中", count: 86)) == HostTransferPlan.reasonTooLong)
        // 85 CJK characters = 255 UTF-8 bytes (exact limit).
        #expect(HostTransferPlan.validateSegment(String(repeating: "中", count: 85)) == nil)
    }
}
