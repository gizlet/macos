import CoreMedia
import CoreVideo
import Darwin
import Foundation

/// Decoded 32-byte `GZFR` v1 header emitted by `gizlet-game-host` in headless mode.
public struct HeadlessFrameHeader: Equatable, Sendable {
    public static let magic: [UInt8] = [0x47, 0x5A, 0x46, 0x52] // "GZFR"
    public static let version: UInt32 = 1
    public static let byteSize = 32
    public static let maxDimension: UInt32 = 4096

    public var seq: UInt64
    public var timestampMs: UInt64
    public var width: UInt32
    public var height: UInt32

    public var payloadByteCount: Int {
        Int(width) * Int(height) * 4
    }

    public static func decode(_ bytes: [UInt8]) -> HeadlessFrameHeader? {
        guard bytes.count >= byteSize else { return nil }
        guard bytes[0] == magic[0], bytes[1] == magic[1], bytes[2] == magic[2], bytes[3] == magic[3] else {
            return nil
        }
        let ver = readU32(bytes, at: 4)
        guard ver == version else { return nil }
        let seq = readU64(bytes, at: 8)
        let timestampMs = readU64(bytes, at: 16)
        let width = readU32(bytes, at: 24)
        let height = readU32(bytes, at: 28)
        guard width > 0, height > 0, width <= maxDimension, height <= maxDimension else {
            return nil
        }
        return HeadlessFrameHeader(seq: seq, timestampMs: timestampMs, width: width, height: height)
    }

    private static func readU32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readU64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(bytes[offset + i]) << UInt64(i * 8)
        }
        return value
    }
}

/// Reads a continuous `GZFR` v1 RGBA8 stream from a child process stdout pipe
/// and publishes `BGRA` `CVPixelBuffer` frames into `FrameHub` and `MediaRecorder`.
public final class HeadlessFrameReader: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var stopped = false
    private var thread: Thread?

    public init(fd: Int32) {
        self.fd = fd
    }

    public func start(onFrame: @escaping @Sendable (CapturedVideoFrame) -> Void, onEOF: (@Sendable () -> Void)? = nil) {
        let worker = Thread { [self] in
            defer {
                Darwin.close(self.fd)
                onEOF?()
            }
            var headerBuf = [UInt8](repeating: 0, count: HeadlessFrameHeader.byteSize)
            var rgbaBuf: [UInt8] = []
            while !self.isStopped {
                guard self.readExact(into: &headerBuf, count: HeadlessFrameHeader.byteSize) else {
                    break
                }
                guard let header = HeadlessFrameHeader.decode(headerBuf) else {
                    break
                }
                let payloadCount = header.payloadByteCount
                if rgbaBuf.count != payloadCount {
                    rgbaBuf = [UInt8](repeating: 0, count: payloadCount)
                }
                guard self.readExact(into: &rgbaBuf, count: payloadCount) else {
                    break
                }
                guard let pixelBuffer = Self.makeBGRAPixelBuffer(
                    fromRGBA: rgbaBuf,
                    width: Int(header.width),
                    height: Int(header.height)
                ) else {
                    continue
                }
                let pts = CMClockGetTime(CMClockGetHostTimeClock())
                let frame = CapturedVideoFrame(
                    seq: header.seq,
                    timestampMs: header.timestampMs,
                    pts: pts,
                    pixelBuffer: pixelBuffer,
                    width: Int(header.width),
                    height: Int(header.height)
                )
                onFrame(frame)
            }
        }
        worker.name = "io.gizlet.bridge.headless-reader"
        lock.lock()
        thread = worker
        lock.unlock()
        worker.start()
    }

    public func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func readExact(into buf: inout [UInt8], count: Int) -> Bool {
        buf.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var total = 0
            while total < count {
                if isStopped { return false }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, 50)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                let n = Darwin.read(fd, base.advanced(by: total), count - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                total += n
            }
            return true
        }
    }

    static func makeBGRAPixelBuffer(fromRGBA rgba: [UInt8], width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess, let pixelBuffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let dstBase = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else {
            return nil
        }
        let dstBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let srcBytesPerRow = width * 4
        rgba.withUnsafeBytes { raw in
            guard let srcBase = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                let srcRow = srcBase.advanced(by: y * srcBytesPerRow)
                let dstRow = dstBase.advanced(by: y * dstBytesPerRow)
                var x = 0
                while x < srcBytesPerRow {
                    dstRow[x] = srcRow[x + 2]     // B
                    dstRow[x + 1] = srcRow[x + 1] // G
                    dstRow[x + 2] = srcRow[x]     // R
                    dstRow[x + 3] = srcRow[x + 3] // A
                    x += 4
                }
            }
        }
        return pixelBuffer
    }
}
