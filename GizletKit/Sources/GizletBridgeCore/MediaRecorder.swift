import AVFoundation
import CoreAudio
import CoreMedia
import CoreVideo
import Foundation

public struct RecordingSummary: Codable, Equatable, Sendable {
    public var appId: String
    public var videoPath: String
    public var inputsPath: String
    public var metadataPath: String
    public var codec: String
    public var width: Int
    public var height: Int
    public var fps: Int
    public var videoFrames: UInt64
    public var droppedVideoFrames: UInt64
    public var audioSamples: UInt64
    public var audioSource: String
    public var durationMs: Int64
    public var startedUnixMs: UInt64
    public var stoppedUnixMs: UInt64

    enum CodingKeys: String, CodingKey {
        case appId = "app_id"
        case videoPath = "video_path"
        case inputsPath = "inputs_path"
        case metadataPath = "metadata_path"
        case codec
        case width
        case height
        case fps
        case videoFrames = "video_frames"
        case droppedVideoFrames = "dropped_video_frames"
        case audioSamples = "audio_samples"
        case audioSource = "audio_source"
        case durationMs = "duration_ms"
        case startedUnixMs = "started_unix_ms"
        case stoppedUnixMs = "stopped_unix_ms"
    }
}

public enum RecorderError: Error, LocalizedError {
    case invalidState(String)
    case writerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidState(let msg): msg
        case .writerFailed(let msg): "media recorder failed: \(msg)"
        }
    }
}

/// Records a 60fps H.264/HEVC MP4 video track paired with a process-exclusive
/// AAC audio track (aligned on `CMClockGetHostTimeClock()`) and a synchronized
/// `inputs.jsonl` controller telemetry log.
public final class MediaRecorder: @unchecked Sendable {
    public enum Codec: String, Sendable {
        case h264
        case hevc

        var avCodecType: AVVideoCodecType {
            switch self {
            case .h264: .h264
            case .hevc: .hevc
            }
        }
    }

    public let appId: String
    public let outputDirectory: URL
    public let videoURL: URL
    public let inputsURL: URL
    public let metadataURL: URL
    public let codec: Codec
    public let fps: Int
    public let bitrate: Int
    public let recordAudio: Bool

    private let queue = DispatchQueue(label: "io.gizlet.bridge.recorder")
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?
    private var inputsHandle: FileHandle?
    private var sessionStarted = false
    private var sessionStartPTS: CMTime = .invalid
    private var lastVideoPTS: CMTime = .invalid
    private var videoWidth = 0
    private var videoHeight = 0
    private var videoFrames: UInt64 = 0
    private var droppedVideoFrames: UInt64 = 0
    private var audioSamples: UInt64 = 0
    private var audioSourceName: String = "none"
    private var startedUnixMs: UInt64 = 0
    private var stopped = false
    private var setupError: Error?
    private let jsonEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    public init(
        appId: String,
        outputDirectory: URL,
        codec: Codec = .h264,
        fps: Int = 60,
        bitrate: Int = 12_000_000,
        recordAudio: Bool = true
    ) throws {
        self.appId = appId
        self.outputDirectory = outputDirectory
        self.videoURL = outputDirectory.appendingPathComponent("video.mp4")
        self.inputsURL = outputDirectory.appendingPathComponent("inputs.jsonl")
        self.metadataURL = outputDirectory.appendingPathComponent("recording.json")
        self.codec = codec
        self.fps = max(1, min(120, fps))
        self.bitrate = max(1_000_000, bitrate)
        self.recordAudio = recordAudio
        self.startedUnixMs = VirtualPadChannel.nowUnixMs()

        let fm = FileManager.default
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        for existing in [videoURL, inputsURL, metadataURL] where fm.fileExists(atPath: existing.path) {
            try fm.removeItem(at: existing)
        }
        guard fm.createFile(atPath: inputsURL.path, contents: nil, attributes: [.posixPermissions: 0o644]) else {
            throw RecorderError.writerFailed("cannot create \(inputsURL.path)")
        }
        self.inputsHandle = try FileHandle(forWritingTo: inputsURL)
    }

    public func setAudioSourceName(_ name: String) {
        queue.sync {
            audioSourceName = name
        }
    }

    /// Appends one video frame. Lazily initializes the `AVAssetWriter` on the
    /// first frame so the encoded dimensions match the captured surface exactly.
    public func appendVideo(_ frame: CapturedVideoFrame) {
        queue.async { [self] in
            guard !stopped, setupError == nil else { return }
            if writer == nil {
                guard setupWriter(width: frame.width, height: frame.height) else { return }
            }
            guard let writer, let videoInput, let adaptor = pixelBufferAdaptor else { return }
            guard writer.status == .writing else { return }

            let pts = frame.pts.isValid ? frame.pts : CMClockGetTime(CMClockGetHostTimeClock())
            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStartPTS = pts
                sessionStarted = true
            }
            if lastVideoPTS.isValid && CMTimeCompare(pts, lastVideoPTS) <= 0 {
                // Ensure strictly increasing video timestamps for AVAssetWriter.
                let bumped = CMTimeAdd(lastVideoPTS, CMTime(value: 1, timescale: CMTimeScale(max(fps * 10, 600))))
                if videoInput.isReadyForMoreMediaData {
                    if adaptor.append(frame.pixelBuffer, withPresentationTime: bumped) {
                        lastVideoPTS = bumped
                        videoFrames &+= 1
                    } else {
                        droppedVideoFrames &+= 1
                    }
                } else {
                    droppedVideoFrames &+= 1
                }
                return
            }
            if videoInput.isReadyForMoreMediaData {
                if adaptor.append(frame.pixelBuffer, withPresentationTime: pts) {
                    lastVideoPTS = pts
                    videoFrames &+= 1
                } else {
                    droppedVideoFrames &+= 1
                }
            } else {
                droppedVideoFrames &+= 1
            }
        }
    }

    /// Appends one process-exclusive audio `CMSampleBuffer` aligned to the same
    /// host clock as the video track.
    public func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard recordAudio else { return }
        queue.async { [self] in
            guard !stopped, sessionStarted, let writer, let audioInput else { return }
            guard writer.status == .writing, audioInput.isReadyForMoreMediaData else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if pts.isValid && sessionStartPTS.isValid && CMTimeCompare(pts, sessionStartPTS) < 0 {
                return
            }
            if audioInput.append(sampleBuffer) {
                audioSamples &+= UInt64(max(0, CMSampleBufferGetNumSamples(sampleBuffer)))
            }
        }
    }

    /// Appends one controller telemetry event to `inputs.jsonl`, timestamped
    /// relative to the recording's host-clock video start (`t_ms`).
    public func recordInput(
        inputSeq: UInt64,
        frameSeq: UInt64,
        snapshot: VirtualPadSnapshot,
        event: String
    ) {
        let nowPTS = CMClockGetTime(CMClockGetHostTimeClock())
        let nowUnix = VirtualPadChannel.nowUnixMs()
        queue.async { [self] in
            guard !stopped, let handle = inputsHandle else { return }
            let tMs: Int64
            if sessionStarted && sessionStartPTS.isValid {
                let delta = CMTimeSubtract(nowPTS, sessionStartPTS)
                tMs = Int64((CMTimeGetSeconds(delta) * 1000.0).rounded())
            } else {
                tMs = Int64(nowUnix) - Int64(startedUnixMs)
            }
            let record = InputTelemetryEvent(
                tMs: tMs,
                unixMs: nowUnix,
                frameSeq: frameSeq,
                inputSeq: inputSeq,
                event: event,
                buttons: GizletButton.names(from: snapshot.buttons),
                buttonMask: snapshot.buttons,
                leftStick: [snapshot.leftStick.0, snapshot.leftStick.1],
                rightStick: [snapshot.rightStick.0, snapshot.rightStick.1],
                triggers: [snapshot.triggers.0, snapshot.triggers.1]
            )
            if var line = try? jsonEncoder.encode(record) {
                line.append(0x0A)
                try? handle.write(contentsOf: line)
            }
        }
    }

    /// Finalizes `video.mp4`, `inputs.jsonl`, and `recording.json`.
    public func finish() async throws -> RecordingSummary {
        let state: (AVAssetWriter?, AVAssetWriterInput?, AVAssetWriterInput?, Bool, Error?) = queue.sync {
            if stopped {
                return (nil, nil, nil, false, setupError)
            }
            stopped = true
            try? inputsHandle?.synchronize()
            try? inputsHandle?.close()
            inputsHandle = nil
            return (writer, videoInput, audioInput, sessionStarted, setupError)
        }

        if let setupError = state.4 {
            throw setupError
        }

        if let writer = state.0 {
            if writer.status == .failed {
                throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "AVAssetWriter failed during recording")
            }
            if state.3 && writer.status == .writing {
                state.1?.markAsFinished()
                state.2?.markAsFinished()
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    writer.finishWriting {
                        continuation.resume()
                    }
                }
                if writer.status == .failed {
                    throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "unknown AVAssetWriter error")
                }
            } else {
                writer.cancelWriting()
            }
        }

        let summary: RecordingSummary = queue.sync {
            let stoppedUnixMs = VirtualPadChannel.nowUnixMs()
            let durationMs: Int64
            if sessionStarted && sessionStartPTS.isValid && lastVideoPTS.isValid {
                durationMs = max(0, Int64((CMTimeGetSeconds(CMTimeSubtract(lastVideoPTS, sessionStartPTS)) * 1000.0).rounded()))
            } else {
                durationMs = max(0, Int64(stoppedUnixMs) - Int64(startedUnixMs))
            }
            return RecordingSummary(
                appId: appId,
                videoPath: videoURL.path,
                inputsPath: inputsURL.path,
                metadataPath: metadataURL.path,
                codec: codec.rawValue,
                width: videoWidth,
                height: videoHeight,
                fps: fps,
                videoFrames: videoFrames,
                droppedVideoFrames: droppedVideoFrames,
                audioSamples: audioSamples,
                audioSource: audioSourceName,
                durationMs: durationMs,
                startedUnixMs: startedUnixMs,
                stoppedUnixMs: stoppedUnixMs
            )
        }

        let metaEncoder = JSONEncoder()
        metaEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metaData = try metaEncoder.encode(summary)
        try metaData.write(to: metadataURL, options: .atomic)
        return summary
    }

    /// Must execute on `queue`.
    private func setupWriter(width: Int, height: Int) -> Bool {
        let evenW = max(16, width & ~1)
        let evenH = max(16, height & ~1)
        videoWidth = evenW
        videoHeight = evenH

        let assetWriter: AVAssetWriter
        do {
            assetWriter = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
        } catch {
            setupError = RecorderError.writerFailed("AVAssetWriter init failed: \(error.localizedDescription)")
            return false
        }
        assetWriter.shouldOptimizeForNetworkUse = true

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: evenW,
            AVVideoHeightKey: evenH,
            AVVideoCompressionPropertiesKey: compression,
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let sourceAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: evenW,
            kCVPixelBufferHeightKey as String: evenH,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: sourceAttrs
        )
        guard assetWriter.canAdd(vInput) else {
            setupError = RecorderError.writerFailed("AVAssetWriter rejected video input")
            return false
        }
        assetWriter.add(vInput)

        var aInput: AVAssetWriterInput?
        if recordAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(input) {
                assetWriter.add(input)
                aInput = input
            }
        }

        guard assetWriter.startWriting() else {
            setupError = RecorderError.writerFailed(assetWriter.error?.localizedDescription ?? "AVAssetWriter startWriting failed")
            return false
        }
        self.writer = assetWriter
        self.videoInput = vInput
        self.pixelBufferAdaptor = adaptor
        self.audioInput = aInput
        return true
    }
}
