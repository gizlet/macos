import Foundation
@testable import GizletBridgeCore
import Testing

@Suite struct VirtualPadChannelTests {
    @Test func writesExact136ByteGZVISeqlockRecordAndPressCounts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-vpad-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let path = dir.appendingPathComponent("pad.bin")
        let channel = try VirtualPadChannel(path: path)
        defer { channel.close() }

        let initial = try Data(contentsOf: path)
        #expect(initial.count == 136)
        #expect(Array(initial[0..<4]) == VirtualPadChannel.magic)

        let mask = GizletButton.mask(from: ["up", "a"])
        let res = try channel.setState(VirtualPadSnapshot(
            buttons: mask,
            presses: GizletButton.start.bit,
            leftStick: (0.5, -0.25),
            rightStick: (-1.0, 1.0),
            triggers: (0.25, 0.75),
            ttlMs: 500
        ))
        #expect(res.seq == 2)

        let bytes = try Data(contentsOf: path)
        #expect(bytes.count == 136)
        let seqHead = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self).littleEndian }
        let seqTail = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 128, as: UInt64.self).littleEndian }
        let buttons = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian }
        let presses = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self).littleEndian }
        let lx = Float(bitPattern: bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self).littleEndian })
        let ly = Float(bitPattern: bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self).littleEndian })
        let r2 = Float(bitPattern: bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 44, as: UInt32.self).littleEndian })
        let ttl = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 48, as: UInt32.self).littleEndian }
        let countUp = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 64 + 0 * 4, as: UInt32.self).littleEndian }
        let countA = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 64 + 4 * 4, as: UInt32.self).littleEndian }
        let countStart = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 64 + 13 * 4, as: UInt32.self).littleEndian }

        #expect(seqHead == 2 && seqTail == 2)
        #expect(buttons == mask)
        #expect((presses & GizletButton.start.bit) != 0)
        #expect(lx == 0.5 && ly == -0.25)
        #expect(r2 == 0.75)
        #expect(ttl == 500)
        #expect(countUp == 1 && countA == 1 && countStart == 1)
    }

    @Test func timedActionReleasesWithoutClobberingBaseState() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-vpad-action-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let path = dir.appendingPathComponent("pad.bin")
        let channel = try VirtualPadChannel(path: path)
        defer { channel.close() }

        _ = try channel.setState(VirtualPadSnapshot(buttons: GizletButton.right.bit))
        let pressed = try channel.triggerAction(buttons: GizletButton.a.bit, holdMs: 40)
        #expect(pressed.effective.buttons == (GizletButton.right.bit | GizletButton.a.bit))

        try await Task.sleep(nanoseconds: 120_000_000)

        let bytes = try Data(contentsOf: path)
        let afterButtons = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian }
        #expect(afterButtons == GizletButton.right.bit)
    }

    @Test func timedActionDoesNotResurrectExpiredBaseState() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-vpad-ttl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let path = dir.appendingPathComponent("pad.bin")
        let channel = try VirtualPadChannel(path: path)
        defer { channel.close() }

        _ = try channel.setState(VirtualPadSnapshot(buttons: GizletButton.a.bit, ttlMs: 40))
        try await Task.sleep(nanoseconds: 90_000_000)

        let triggered = try channel.triggerAction(buttons: GizletButton.b.bit, holdMs: 80)
        #expect(triggered.effective.buttons == GizletButton.b.bit)
        #expect((triggered.effective.buttons & GizletButton.a.bit) == 0)

        let bytes = try Data(contentsOf: path)
        let writtenButtons = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self).littleEndian }
        #expect(writtenButtons == GizletButton.b.bit)
    }
}
