import CoreImage
import CoreMedia
import CoreVideo
import Foundation

/// One captured video frame (from either `ScreenCaptureKit` or headless `GZFR`).
public struct CapturedVideoFrame: @unchecked Sendable {
    public let seq: UInt64
    public let timestampMs: UInt64
    public let pts: CMTime
    public let pixelBuffer: CVPixelBuffer
    public let width: Int
    public let height: Int

    public init(seq: UInt64, timestampMs: UInt64, pts: CMTime, pixelBuffer: CVPixelBuffer, width: Int, height: Int) {
        self.seq = seq
        self.timestampMs = timestampMs
        self.pts = pts
        self.pixelBuffer = pixelBuffer
        self.width = width
        self.height = height
    }
}

/// One JPEG-encoded frame ready for HTTP (`GET /stream/frame`) or WS (`WS /stream/video`).
public struct EncodedJPEGFrame: Sendable {
    public let seq: UInt64
    public let timestampMs: UInt64
    public let width: Int
    public let height: Int
    public let jpeg: Data

    /// Encodes the 24-byte little-endian binary WebSocket envelope followed by JPEG bytes:
    /// `[seq: u64][timestamp_ms: u64][width: u32][height: u32][jpeg...]`.
    public func webSocketPayload() -> Data {
        var out = Data(capacity: 24 + jpeg.count)
        var seqLE = seq.littleEndian
        var tsLE = timestampMs.littleEndian
        var wLE = UInt32(width).littleEndian
        var hLE = UInt32(height).littleEndian
        withUnsafeBytes(of: &seqLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &tsLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &wLE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &hLE) { out.append(contentsOf: $0) }
        out.append(jpeg)
        return out
    }
}

/// Multi-subscriber real-time video fanout with independent per-subscriber fps
/// throttling, optional downscaling, and hardware JPEG encoding.
public final class FrameHub: @unchecked Sendable {
    private final class Subscriber {
        let id: UUID
        let targetWidth: Int?
        let targetHeight: Int?
        let minIntervalNs: UInt64
        let quality: Double
        let deliver: @Sendable (EncodedJPEGFrame) -> Void
        let onClose: (@Sendable () -> Void)?
        var lastDeliveredNs: UInt64 = 0
        var inFlight = false

        init(
            id: UUID,
            targetWidth: Int?,
            targetHeight: Int?,
            fps: Int,
            quality: Double,
            deliver: @escaping @Sendable (EncodedJPEGFrame) -> Void,
            onClose: (@Sendable () -> Void)? = nil
        ) {
            self.id = id
            self.targetWidth = targetWidth
            self.targetHeight = targetHeight
            let clampedFPS = max(1, min(60, fps))
            self.minIntervalNs = UInt64(1_000_000_000 / clampedFPS)
            self.quality = min(max(quality, 0.1), 1.0)
            self.deliver = deliver
            self.onClose = onClose
        }
    }

    private let lock = NSLock()
    private let encodeQueue = DispatchQueue(label: "io.gizlet.bridge.frame-encode", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var latest: CapturedVideoFrame?
    private var subscribers: [UUID: Subscriber] = [:]
    private var frameCounter: UInt64 = 0

    public init() {}

    public var currentFrameSeq: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return latest?.seq ?? frameCounter
    }

    /// Publishes a newly captured frame to `latest` and fans out to ready subscribers.
    public func publish(_ frame: CapturedVideoFrame) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        var due: [(Subscriber, Int?, Int?, Double)] = []
        lock.lock()
        frameCounter = max(frameCounter, frame.seq)
        latest = frame
        for sub in subscribers.values {
            guard !sub.inFlight else { continue }
            if sub.lastDeliveredNs == 0 || nowNs &- sub.lastDeliveredNs >= sub.minIntervalNs {
                sub.inFlight = true
                sub.lastDeliveredNs = nowNs
                due.append((sub, sub.targetWidth, sub.targetHeight, sub.quality))
            }
        }
        lock.unlock()

        guard !due.isEmpty else { return }

        // Group identical (width, height, quality) requests so multiple subscribers
        // requesting the same stream profile share one JPEG encode pass.
        struct ProfileKey: Hashable {
            let width: Int?
            let height: Int?
            let qualityBucket: Int
        }

        encodeQueue.async { [weak self] in
            guard let self else { return }
            var cache: [ProfileKey: EncodedJPEGFrame] = [:]
            for (sub, w, h, q) in due {
                let key = ProfileKey(width: w, height: h, qualityBucket: Int((q * 100).rounded()))
                let encoded: EncodedJPEGFrame?
                if let cached = cache[key] {
                    encoded = cached
                } else if let fresh = self.encodeJPEG(frame: frame, targetWidth: w, targetHeight: h, quality: q) {
                    cache[key] = fresh
                    encoded = fresh
                } else {
                    encoded = nil
                }
                if let encoded {
                    sub.deliver(encoded)
                }
                self.lock.lock()
                sub.inFlight = false
                self.lock.unlock()
            }
        }
    }

    /// Encodes the latest captured frame on demand for `GET /stream/frame`.
    public func latestJPEG(width: Int? = nil, height: Int? = nil, quality: Double = 0.8) -> EncodedJPEGFrame? {
        lock.lock()
        let frame = latest
        lock.unlock()
        guard let frame else { return nil }
        return encodeJPEG(frame: frame, targetWidth: width, targetHeight: height, quality: quality)
    }

    @discardableResult
    public func subscribe(
        width: Int? = nil,
        height: Int? = nil,
        fps: Int = 15,
        quality: Double = 0.8,
        onClose: (@Sendable () -> Void)? = nil,
        deliver: @escaping @Sendable (EncodedJPEGFrame) -> Void
    ) -> UUID {
        let id = UUID()
        let sub = Subscriber(
            id: id,
            targetWidth: width,
            targetHeight: height,
            fps: fps,
            quality: quality,
            deliver: deliver,
            onClose: onClose
        )
        lock.lock()
        subscribers[id] = sub
        let snapshot = latest
        lock.unlock()

        if let snapshot {
            encodeQueue.async { [weak self] in
                guard let self, let encoded = self.encodeJPEG(frame: snapshot, targetWidth: width, targetHeight: height, quality: quality) else {
                    return
                }
                deliver(encoded)
            }
        }
        return id
    }

    public func unsubscribe(_ id: UUID) {
        lock.lock()
        subscribers.removeValue(forKey: id)
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        latest = nil
        let removed = Array(subscribers.values)
        subscribers.removeAll()
        lock.unlock()
        for sub in removed {
            sub.onClose?()
        }
    }

    private func encodeJPEG(frame: CapturedVideoFrame, targetWidth: Int?, targetHeight: Int?, quality: Double) -> EncodedJPEGFrame? {
        var image = CIImage(cvPixelBuffer: frame.pixelBuffer)
        let srcW = image.extent.width
        let srcH = image.extent.height
        guard srcW > 0, srcH > 0 else { return nil }

        var outW = Int(srcW.rounded())
        var outH = Int(srcH.rounded())

        if let reqW = targetWidth, reqW > 0 {
            let clampedW = reqW.clamped(to: 16...4096)
            let clampedH: Int
            if let reqH = targetHeight, reqH > 0 {
                clampedH = reqH.clamped(to: 16...4096)
            } else {
                let scaledH = (CGFloat(clampedW) * srcH / srcW).rounded()
                clampedH = scaledH.isFinite ? Int(min(max(scaledH, 16), 4096)) : 16
            }
            if clampedW != outW || clampedH != outH {
                let sx = CGFloat(clampedW) / srcW
                let sy = CGFloat(clampedH) / srcH
                image = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                outW = clampedW
                outH = clampedH
            }
        } else if let reqH = targetHeight, reqH > 0 {
            let clampedH = reqH.clamped(to: 16...4096)
            let scaledW = (CGFloat(clampedH) * srcW / srcH).rounded()
            let clampedW = scaledW.isFinite ? Int(min(max(scaledW, 16), 4096)) : 16
            if clampedW != outW || clampedH != outH {
                let sx = CGFloat(clampedW) / srcW
                let sy = CGFloat(clampedH) / srcH
                image = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                outW = clampedW
                outH = clampedH
            }
        }

        let options: [CIImageRepresentationOption: Any] = [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: min(max(quality, 0.1), 1.0),
        ]
        guard let data = ciContext.jpegRepresentation(of: image, colorSpace: colorSpace, options: options) else {
            return nil
        }
        return EncodedJPEGFrame(seq: frame.seq, timestampMs: frame.timestampMs, width: outW, height: outH, jpeg: data)
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
