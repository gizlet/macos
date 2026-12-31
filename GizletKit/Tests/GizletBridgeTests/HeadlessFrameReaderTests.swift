import CoreVideo
import Darwin
import Foundation
@testable import GizletBridgeCore
import Testing

@Suite struct HeadlessFrameReaderTests {
    @Test func decodesValidGZFRHeaderAndRejectsBadHeaders() {
        var bytes = [UInt8](repeating: 0, count: 32)
        bytes.replaceSubrange(0..<4, with: HeadlessFrameHeader.magic)
        bytes[4] = 1
        bytes[8] = 7
        bytes[16] = 0xE8
        bytes[17] = 0x03 // 1000 ms
        bytes[24] = 0x40
        bytes[25] = 0x01 // 320
        bytes[28] = 0xF0 // 240

        let header = HeadlessFrameHeader.decode(bytes)
        #expect(header == HeadlessFrameHeader(seq: 7, timestampMs: 1000, width: 320, height: 240))
        #expect(header?.payloadByteCount == 320 * 240 * 4)

        var badMagic = bytes
        badMagic[0] = 0
        #expect(HeadlessFrameHeader.decode(badMagic) == nil)

        var badVersion = bytes
        badVersion[4] = 2
        #expect(HeadlessFrameHeader.decode(badVersion) == nil)
    }

    @Test func streamsRGBAFrameFromPipeIntoBGRAPixelBuffer() throws {
        var fds: [Int32] = [-1, -1]
        #expect(Darwin.pipe(&fds) == 0)

        let width = 4
        let height = 2
        var packet = Data(count: 32 + width * height * 4)
        packet.replaceSubrange(0..<4, with: HeadlessFrameHeader.magic)
        packet[4] = 1
        packet[8] = 3 // seq = 3
        packet[16] = 42 // ts = 42
        packet[24] = UInt8(width)
        packet[28] = UInt8(height)
        // Pixel 0: RGBA = (10, 20, 30, 255) -> BGRA = (30, 20, 10, 255)
        packet[32] = 10
        packet[33] = 20
        packet[34] = 30
        packet[35] = 255

        let reader = HeadlessFrameReader(fd: fds[0])
        let received = LockedBox<CapturedVideoFrame?>(nil)
        let done = DispatchSemaphore(value: 0)
        reader.start(
            onFrame: { frame in
                received.set(frame)
            },
            onEOF: {
                done.signal()
            }
        )

        packet.withUnsafeBytes { raw in
            _ = Darwin.write(fds[1], raw.baseAddress!, raw.count)
        }
        Darwin.close(fds[1])
        #expect(done.wait(timeout: .now() + 2) == .success)

        let frame = try #require(received.get())
        #expect(frame.seq == 3)
        #expect(frame.timestampMs == 42)
        #expect(frame.width == width && frame.height == height)
        CVPixelBufferLockBaseAddress(frame.pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame.pixelBuffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(frame.pixelBuffer)?.assumingMemoryBound(to: UInt8.self))
        #expect(base[0] == 30 && base[1] == 20 && base[2] == 10 && base[3] == 255)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func set(_ next: T) { lock.lock(); value = next; lock.unlock() }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
}
