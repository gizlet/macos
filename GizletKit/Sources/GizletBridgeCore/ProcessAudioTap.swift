import CoreAudio
import CoreMedia
import Darwin
import Foundation
import ScreenCaptureKit

/// Captures process-exclusive audio for a launched game process (or any child
/// in its process group).
///
/// Prefers macOS 14.2+ Core Audio Process Tap (`AudioHardwareCreateProcessTap`)
/// so system notifications and user music are never mixed into the recording,
/// and supports `muteLocalAudio = true` (`CATapMuteBehavior.mutedWhenTapped`)
/// so background AI runs remain silent on the host speakers while recording
/// full-volume audio. Falls back to a ScreenCaptureKit application-scoped audio
/// stream (`SCContentFilter(display:including:exceptingWindows:)`) if Process
/// Tap is unavailable.
public final class ProcessAudioTap: NSObject, SCStreamOutput, @unchecked Sendable {
    public enum SourceKind: String, Sendable {
        case coreAudioProcessTap = "coreaudio_process_tap"
        case screenCaptureKitAppAudio = "sck_app_audio"
        case none
    }

    public let targetPID: Int32
    public let muteLocalAudio: Bool

    private struct CoreAudioResources {
        var listener: AudioObjectPropertyListenerBlock?
        var ioProcID: AudioDeviceIOProcID?
        var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
        var tapID: AudioObjectID = kAudioObjectUnknown
    }

    private let lock = NSLock()
    private let audioQueue = DispatchQueue(label: "io.gizlet.bridge.audio-tap", qos: .userInteractive)
    private var onSample: (@Sendable (CMSampleBuffer) -> Void)?
    private var stopped = false
    private var attaching = false
    public private(set) var activeSource: SourceKind = .none

    // Core Audio Process Tap state
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var formatDescription: CMAudioFormatDescription?
    private var processListListener: AudioObjectPropertyListenerBlock?

    // ScreenCaptureKit fallback stream
    private var fallbackStream: SCStream?

    public init(targetPID: Int32, muteLocalAudio: Bool = true) {
        self.targetPID = targetPID
        self.muteLocalAudio = muteLocalAudio
        super.init()
    }

    deinit {
        let resources = lock.withLock { detachCoreAudioLocked() }
        Self.destroyCoreAudioResources(resources, queue: audioQueue)
    }

    /// Starts process-exclusive audio capture and returns the active backend kind.
    @discardableResult
    public func start(onSample: @escaping @Sendable (CMSampleBuffer) -> Void) async -> SourceKind {
        lock.withLock {
            self.onSample = onSample
            self.stopped = false
        }

        if #available(macOS 14.2, *) {
            if startCoreAudioTapIfProcessReady() {
                return .coreAudioProcessTap
            }
            // The game may open its Core Audio output slightly after launch;
            // install a process-object listener so the tap attaches immediately.
            if installLateAttachListener() {
                lock.withLock {
                    activeSource = .coreAudioProcessTap
                }
                return .coreAudioProcessTap
            }
        }

        if await startScreenCaptureKitAppAudioFallback() {
            return .screenCaptureKitAppAudio
        }

        lock.withLock {
            activeSource = .none
        }
        return .none
    }

    public func stop() async {
        // Detach Core Audio handles under lock, then stop/destroy them OUTSIDE
        // the lock so an in-flight audio IO callback needing `lock` cannot deadlock
        // with `AudioDeviceStop`.
        let (resources, stream): (CoreAudioResources, SCStream?) = lock.withLock {
            stopped = true
            onSample = nil
            let res = detachCoreAudioLocked()
            let current = fallbackStream
            fallbackStream = nil
            return (res, current)
        }
        Self.destroyCoreAudioResources(resources, queue: audioQueue)
        if let stream {
            try? await stream.stopCapture()
        }
    }

    @available(macOS 14.2, *)
    private func startCoreAudioTapIfProcessReady() -> Bool {
        let objects = matchingAudioProcessObjects()
        guard !objects.isEmpty else { return false }
        return attachCoreAudioTap(processObjects: objects)
    }

    @available(macOS 14.2, *)
    private func installLateAttachListener() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.lock.lock()
            let alreadyAttached = self.tapID != kAudioObjectUnknown || self.stopped
            self.lock.unlock()
            guard !alreadyAttached else { return }
            let objs = self.matchingAudioProcessObjects()
            guard !objs.isEmpty else { return }
            _ = self.attachCoreAudioTap(processObjects: objs)
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            audioQueue,
            block
        )
        guard status == noErr else { return false }
        let shouldRemove: Bool = lock.withLock {
            if stopped || processListListener != nil {
                return true
            }
            processListListener = block
            return false
        }
        if shouldRemove {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                audioQueue,
                block
            )
            return false
        }
        return true
    }

    @available(macOS 14.2, *)
    private func attachCoreAudioTap(processObjects: [AudioObjectID]) -> Bool {
        let beginResult: (shouldProceed: Bool, alreadyActive: Bool) = lock.withLock {
            if tapID != kAudioObjectUnknown { return (false, true) }
            if stopped || attaching { return (false, false) }
            attaching = true
            return (true, false)
        }
        guard beginResult.shouldProceed else { return beginResult.alreadyActive }
        defer {
            lock.withLock { attaching = false }
        }

        let description = CATapDescription(stereoMixdownOfProcesses: processObjects)
        description.name = "GizletBridge-\(targetPID)"
        description.isPrivate = true
        description.muteBehavior = muteLocalAudio ? .mutedWhenTapped : .unmuted

        var createdTap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &createdTap) == noErr,
              createdTap != kAudioObjectUnknown
        else {
            return false
        }

        // Query tap's stream ASBD so we wrap exact PCM format in CMSampleBuffer.
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fmtAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(createdTap, &fmtAddress, 0, nil, &asbdSize, &asbd) == noErr else {
            AudioHardwareDestroyProcessTap(createdTap)
            return false
        }

        var fmtDesc: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &fmtDesc
        ) == noErr, let fmtDesc else {
            AudioHardwareDestroyProcessTap(createdTap)
            return false
        }

        let aggUID = "io.gizlet.bridge.tap.\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "GizletBridgeTap-\(targetPID)",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]
        var createdAgg = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &createdAgg) == noErr,
              createdAgg != kAudioObjectUnknown
        else {
            AudioHardwareDestroyProcessTap(createdTap)
            return false
        }

        let bytesPerFrame = max(UInt32(1), asbd.mBytesPerFrame)
        let sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000.0
        var createdProc: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&createdProc, createdAgg, audioQueue) { [weak self] _, inInputData, inInputTime, _, _ in
            guard let self else { return }
            self.handleCoreAudioBuffer(
                bufferList: inInputData,
                inputTime: inInputTime,
                formatDescription: fmtDesc,
                bytesPerFrame: bytesPerFrame,
                sampleRate: sampleRate
            )
        }
        guard createStatus == noErr, let proc = createdProc else {
            AudioHardwareDestroyAggregateDevice(createdAgg)
            AudioHardwareDestroyProcessTap(createdTap)
            return false
        }
        guard AudioDeviceStart(createdAgg, proc) == noErr else {
            AudioDeviceDestroyIOProcID(createdAgg, proc)
            AudioHardwareDestroyAggregateDevice(createdAgg)
            AudioHardwareDestroyProcessTap(createdTap)
            return false
        }

        let committed: Bool = lock.withLock {
            guard !stopped, tapID == kAudioObjectUnknown else { return false }
            tapID = createdTap
            aggregateDeviceID = createdAgg
            ioProcID = proc
            formatDescription = fmtDesc
            activeSource = .coreAudioProcessTap
            return true
        }
        if !committed {
            Self.destroyCoreAudioResources(
                CoreAudioResources(listener: nil, ioProcID: proc, aggregateDeviceID: createdAgg, tapID: createdTap),
                queue: audioQueue
            )
            return false
        }
        return true
    }

    private func handleCoreAudioBuffer(
        bufferList: UnsafePointer<AudioBufferList>,
        inputTime: UnsafePointer<AudioTimeStamp>,
        formatDescription: CMAudioFormatDescription,
        bytesPerFrame: UInt32,
        sampleRate: Double
    ) {
        guard let sb = Self.makeAudioSampleBuffer(
            bufferList: bufferList,
            inputTime: inputTime,
            formatDescription: formatDescription,
            bytesPerFrame: bytesPerFrame,
            sampleRate: sampleRate
        ) else { return }

        lock.lock()
        let handler = onSample
        lock.unlock()
        handler?(sb)
    }

    /// Converts a Core Audio `AudioBufferList` callback payload into a ready
    /// `CMSampleBuffer` suitable for `AVAssetWriterInput.append(_:)`.
    static func makeAudioSampleBuffer(
        bufferList: UnsafePointer<AudioBufferList>,
        inputTime: UnsafePointer<AudioTimeStamp>,
        formatDescription: CMAudioFormatDescription,
        bytesPerFrame: UInt32,
        sampleRate: Double
    ) -> CMSampleBuffer? {
        let firstBuffer = bufferList.pointee.mBuffers
        let frameCount = CMItemCount(firstBuffer.mDataByteSize / max(UInt32(1), bytesPerFrame))
        guard frameCount > 0 else { return nil }

        let pts: CMTime
        if (inputTime.pointee.mFlags.rawValue & AudioTimeStampFlags.hostTimeValid.rawValue) != 0 {
            pts = CMClockMakeHostTimeFromSystemUnits(inputTime.pointee.mHostTime)
        } else {
            pts = CMClockGetTime(CMClockGetHostTimeClock())
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate.rounded())),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let createErr = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createErr == noErr, let sb = sampleBuffer else { return nil }
        let fillErr = CMSampleBufferSetDataBufferFromAudioBufferList(
            sb,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            bufferList: bufferList
        )
        guard fillErr == noErr else { return nil }
        guard CMSampleBufferSetDataReady(sb) == noErr else { return nil }
        return sb
    }

    private func matchingAudioProcessObjects() -> [AudioObjectID] {
        var result: [AudioObjectID] = []

        // 1. Direct PID lookup.
        var pid = targetPID
        var directObj = AudioObjectID(kAudioObjectUnknown)
        var directSize = UInt32(MemoryLayout<AudioObjectID>.size)
        var translateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &translateAddr,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &directSize,
            &directObj
        ) == noErr, directObj != kAudioObjectUnknown {
            result.append(directObj)
        }

        // 2. Scan all audio process objects to include children in the same process group.
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var listBytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &listBytes
        ) == noErr, listBytes > 0 else {
            return result
        }
        let count = Int(listBytes) / MemoryLayout<AudioObjectID>.size
        var allObjects = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &listBytes,
            &allObjects
        ) == noErr else {
            return result
        }
        var pidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for obj in allObjects where obj != kAudioObjectUnknown && !result.contains(obj) {
            var procPID: pid_t = 0
            var size = UInt32(MemoryLayout<pid_t>.size)
            if AudioObjectGetPropertyData(obj, &pidAddr, 0, nil, &size, &procPID) == noErr,
               procPID == targetPID || getpgid(procPID) == targetPID {
                result.append(obj)
            }
        }
        return result
    }

    /// Must hold `lock`. Detaches Core Audio resources so they can be stopped
    /// and destroyed outside `lock`.
    private func detachCoreAudioLocked() -> CoreAudioResources {
        let resources = CoreAudioResources(
            listener: processListListener,
            ioProcID: ioProcID,
            aggregateDeviceID: aggregateDeviceID,
            tapID: tapID
        )
        processListListener = nil
        ioProcID = nil
        aggregateDeviceID = kAudioObjectUnknown
        tapID = kAudioObjectUnknown
        formatDescription = nil
        return resources
    }

    private static func destroyCoreAudioResources(_ resources: CoreAudioResources, queue: DispatchQueue) {
        if let listener = resources.listener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                queue,
                listener
            )
        }
        if let proc = resources.ioProcID, resources.aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(resources.aggregateDeviceID, proc)
            AudioDeviceDestroyIOProcID(resources.aggregateDeviceID, proc)
        }
        if resources.aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(resources.aggregateDeviceID)
        }
        if #available(macOS 14.2, *), resources.tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(resources.tapID)
        }
    }

    private func startScreenCaptureKitAppAudioFallback() async -> Bool {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              let display = content.displays.first
        else {
            return false
        }
        let matchingApps = content.applications.filter { app in
            app.processID == targetPID || getpgid(app.processID) == targetPID
        }
        guard !matchingApps.isEmpty else { return false }

        let filter = SCContentFilter(display: display, including: matchingApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        // Minimal video overhead; video comes from WindowCapture's independent window filter.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            try await stream.startCapture()
        } catch {
            return false
        }

        lock.withLock {
            fallbackStream = stream
            activeSource = .screenCaptureKitAppAudio
        }
        return true
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        lock.lock()
        let handler = onSample
        lock.unlock()
        handler?(sampleBuffer)
    }
}
