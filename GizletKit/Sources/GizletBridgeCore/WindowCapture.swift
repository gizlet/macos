import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ScreenCaptureKit

public enum CaptureError: Error, LocalizedError {
    case windowNotFound(pid: Int32)
    case permissionDenied(String)
    case streamFailed(String)

    public var errorDescription: String? {
        switch self {
        case .windowNotFound(let pid): "no capturable window found for process group \(pid)"
        case .permissionDenied(let detail): "Screen Recording permission required: \(detail)"
        case .streamFailed(let detail): "window capture failed: \(detail)"
        }
    }
}

/// Captures a single target process's window (by PID or PGID) via
/// `ScreenCaptureKit` using `SCContentFilter(desktopIndependentWindow:)`,
/// immune to occlusion by foreground user windows, mouse cursor, and system
/// notifications.
public final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let targetPID: Int32
    public let targetFPS: Int
    private let lock = NSLock()
    private let videoQueue = DispatchQueue(label: "io.gizlet.bridge.sck-video", qos: .userInteractive)
    private var stream: SCStream?
    private var frameSeq: UInt64 = 0
    private var startHostTimeNs: UInt64 = 0
    private var onFrame: (@Sendable (CapturedVideoFrame) -> Void)?
    private var onError: (@Sendable (Error) -> Void)?
    public private(set) var windowID: CGWindowID = 0
    public private(set) var pixelSize: (width: Int, height: Int) = (0, 0)

    public init(targetPID: Int32, targetFPS: Int = 60) {
        self.targetPID = targetPID
        self.targetFPS = max(1, min(120, targetFPS))
        super.init()
    }

    /// Waits up to `timeout` seconds for the target process (or a child in its
    /// process group) to create a normal-layer window, then starts 60fps capture.
    public func start(
        timeout: TimeInterval = 5.0,
        onFrame: @escaping @Sendable (CapturedVideoFrame) -> Void,
        onError: (@Sendable (Error) -> Void)? = nil
    ) async throws {
        lock.withLock {
            self.onFrame = onFrame
            self.onError = onError
            self.frameSeq = 0
            self.startHostTimeNs = DispatchTime.now().uptimeNanoseconds
        }

        let window = try await waitForWindow(timeout: timeout)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let evenW = max(64, Int((window.frame.width * scale).rounded())) & ~1
        let evenH = max(64, Int((window.frame.height * scale).rounded())) & ~1

        let config = SCStreamConfiguration()
        config.width = evenW
        config.height = evenH
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.capturesAudio = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(targetFPS))
        config.queueDepth = 8
        config.shouldBeOpaque = true
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        try await stream.startCapture()

        lock.withLock {
            self.stream = stream
            self.windowID = window.windowID
            self.pixelSize = (evenW, evenH)
        }
    }

    public func stop() async {
        let active: SCStream? = lock.withLock {
            let current = stream
            stream = nil
            onFrame = nil
            onError = nil
            return current
        }
        if let active {
            try? await active.stopCapture()
        }
    }

    private func waitForWindow(timeout: TimeInterval) async throws -> SCWindow {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let content: SCShareableContent
            do {
                content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            } catch {
                throw CaptureError.permissionDenied(error.localizedDescription)
            }
            let candidates = content.windows.filter { window in
                guard let app = window.owningApplication else { return false }
                let pid = app.processID
                let matchesProcess = pid == targetPID || getpgid(pid) == targetPID
                return matchesProcess && window.windowLayer == 0 && window.frame.width >= 64 && window.frame.height >= 64
            }
            if let best = candidates.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }) {
                return best
            }
            if Date() >= deadline {
                throw CaptureError.windowNotFound(pid: targetPID)
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        let attachments = sampleBuffer.sampleAttachments
        if let first = attachments.first,
           let rawStatus = first[.init(rawValue: SCStreamFrameInfo.status.rawValue as CFString)] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus),
           status != .complete {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        lock.lock()
        let seq = frameSeq
        frameSeq &+= 1
        let elapsedMs = (DispatchTime.now().uptimeNanoseconds &- startHostTimeNs) / 1_000_000
        let handler = onFrame
        lock.unlock()

        handler?(CapturedVideoFrame(
            seq: seq,
            timestampMs: elapsedMs,
            pts: pts.isValid ? pts : CMClockGetTime(CMClockGetHostTimeClock()),
            pixelBuffer: pixelBuffer,
            width: width,
            height: height
        ))
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        let handler = onError
        lock.unlock()
        handler?(error)
    }
}
