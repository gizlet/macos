import CoreMedia
import Darwin
import Foundation
import GizletCore

public struct BridgeLaunchRequest: Codable, Sendable {
    public var appId: String
    public var profileId: String?
    public var headless: Bool?
    public var timeScale: Double?
    public var targetFps: Int?
    public var stepMode: Bool?
    public var windowSize: String?

    enum CodingKeys: String, CodingKey {
        case appId = "app_id"
        case profileId = "profile_id"
        case headless
        case timeScale = "time_scale"
        case targetFps = "target_fps"
        case stepMode = "step_mode"
        case windowSize = "window_size"
    }
}

public struct BridgeStopRequest: Codable, Sendable {
    public var appId: String?
    public var sessionId: String?
    public var graceS: Double?

    enum CodingKeys: String, CodingKey {
        case appId = "app_id"
        case sessionId = "session_id"
        case graceS = "grace_s"
    }
}

public struct BridgeCaptureStartRequest: Codable, Sendable {
    public var appId: String?
    public var outputDir: String
    public var codec: String?
    public var fps: Int?
    public var bitrate: Int?
    public var audio: Bool?
    public var muteLocalAudio: Bool?

    enum CodingKeys: String, CodingKey {
        case appId = "app_id"
        case outputDir = "output_dir"
        case codec
        case fps
        case bitrate
        case audio
        case muteLocalAudio = "mute_local_audio"
    }
}

public struct BridgeCaptureStopRequest: Codable, Sendable {
    public var appId: String?

    enum CodingKeys: String, CodingKey {
        case appId = "app_id"
    }
}

public struct BridgeSessionInfo: Codable, Sendable {
    public var sessionId: String
    public var appId: String
    public var pid: Int32
    public var profileId: String
    public var mode: String
    public var vpadPath: String
    public var capturing: Bool
    public var recording: Bool
    public var frameSeq: UInt64

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case appId = "app_id"
        case pid
        case profileId = "profile_id"
        case mode
        case vpadPath = "vpad_path"
        case capturing
        case recording
        case frameSeq = "frame_seq"
    }
}

public struct BridgeInstalledAppInfo: Codable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var usesGameHost: Bool
    public var running: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case version
        case usesGameHost = "uses_game_host"
        case running
    }
}

public struct BridgeAppsResponse: Codable, Sendable {
    public var installed: [BridgeInstalledAppInfo]
    public var sessions: [BridgeSessionInfo]
    public var running: [RunningApps.Record]
}

public enum BridgeError: Error, LocalizedError {
    case badRequest(String)
    case notFound(String)
    case conflict(String)
    case internalError(String)

    public var statusCode: Int {
        switch self {
        case .badRequest: 400
        case .notFound: 404
        case .conflict: 409
        case .internalError: 500
        }
    }

    public var errorDescription: String? {
        switch self {
        case .badRequest(let msg), .notFound(let msg), .conflict(let msg), .internalError(let msg):
            msg
        }
    }
}

/// Manages background-launched Gizlet app sessions, their virtual gamepad
/// channels, video capture / headless readers, multi-subscriber `FrameHub`,
/// process-exclusive audio taps, and 60fps MP4 + `inputs.jsonl` recordings.
public final class BridgeController: @unchecked Sendable {
    public final class ManagedSession: @unchecked Sendable {
        public let sessionId: String
        public let appId: String
        public let profileId: String
        public let pid: Int32
        public let processStarted: UInt64
        public let mode: String
        public let vpad: VirtualPadChannel
        public let frameHub = FrameHub()

        private enum RecordingSlot {
            case idle
            case starting(outputDir: String)
            case active(recorder: MediaRecorder, audioTap: ProcessAudioTap?, outputDir: String)
            case tornDown
        }

        private let lock = NSLock()
        var windowCapture: WindowCapture?
        var headlessReader: HeadlessFrameReader?
        private var recordingSlot: RecordingSlot = .idle

        init(
            sessionId: String,
            appId: String,
            profileId: String,
            pid: Int32,
            processStarted: UInt64 = 0,
            mode: String,
            vpad: VirtualPadChannel
        ) {
            self.sessionId = sessionId
            self.appId = appId
            self.profileId = profileId
            self.pid = pid
            self.processStarted = processStarted
            self.mode = mode
            self.vpad = vpad
        }

        private var activeRecorderLocked: MediaRecorder? {
            if case .active(let recorder, _, _) = recordingSlot { return recorder }
            return nil
        }

        func handleFrame(_ frame: CapturedVideoFrame) {
            frameHub.publish(frame)
            lock.lock()
            let rec = activeRecorderLocked
            lock.unlock()
            rec?.appendVideo(frame)
        }

        func handleAudio(_ sampleBuffer: CMSampleBuffer) {
            lock.lock()
            let rec = activeRecorderLocked
            lock.unlock()
            rec?.appendAudio(sampleBuffer)
        }

        func handleInputChange(seq: UInt64, snapshot: VirtualPadSnapshot, event: String) {
            let frameSeq = frameHub.currentFrameSeq
            lock.lock()
            let rec = activeRecorderLocked
            lock.unlock()
            rec?.recordInput(inputSeq: seq, frameSeq: frameSeq, snapshot: snapshot, event: event)
        }

        var isCapturing: Bool {
            lock.lock()
            defer { lock.unlock() }
            return windowCapture != nil || headlessReader != nil
        }

        var isRecording: Bool {
            lock.lock()
            defer { lock.unlock() }
            if case .active = recordingSlot { return true }
            return false
        }

        @discardableResult
        func setWindowCapture(_ capture: WindowCapture?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if case .tornDown = recordingSlot { return false }
            windowCapture = capture
            return true
        }

        @discardableResult
        func setHeadlessReader(_ reader: HeadlessFrameReader?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if case .tornDown = recordingSlot { return false }
            headlessReader = reader
            return true
        }

        /// Atomically reserves the session's recording slot before any recording
        /// files are created or truncated.
        func reserveRecording(outputDir: String) throws {
            lock.lock()
            defer { lock.unlock() }
            switch recordingSlot {
            case .idle:
                recordingSlot = .starting(outputDir: outputDir)
            case .starting, .active:
                throw BridgeError.conflict("capture is already active for \(appId)")
            case .tornDown:
                throw BridgeError.notFound("session for \(appId) has ended")
            }
        }

        /// Cancels a `.starting` reservation if setup fails before activation.
        func cancelRecordingReservation() {
            lock.lock()
            defer { lock.unlock() }
            if case .starting = recordingSlot {
                recordingSlot = .idle
            }
        }

        /// Promotes a `.starting` reservation into an active recorder.
        func activateRecorder(_ rec: MediaRecorder, audioTap tap: ProcessAudioTap?, outputDir: String) throws {
            lock.lock()
            defer { lock.unlock() }
            guard case .starting(let reservedDir) = recordingSlot, reservedDir == outputDir else {
                throw BridgeError.conflict("capture reservation was superseded or session ended for \(appId)")
            }
            recordingSlot = .active(recorder: rec, audioTap: tap, outputDir: outputDir)
        }

        func detachRecorder() -> (MediaRecorder?, ProcessAudioTap?, String?) {
            lock.lock()
            defer { lock.unlock() }
            switch recordingSlot {
            case .active(let rec, let tap, let dir):
                recordingSlot = .idle
                return (rec, tap, dir)
            case .idle, .starting, .tornDown:
                return (nil, nil, nil)
            }
        }

        func takeSources() -> (WindowCapture?, HeadlessFrameReader?, MediaRecorder?, ProcessAudioTap?, String?) {
            lock.lock()
            defer { lock.unlock() }
            let capture = windowCapture
            let reader = headlessReader
            windowCapture = nil
            headlessReader = nil
            let rec: MediaRecorder?
            let tap: ProcessAudioTap?
            let dir: String?
            switch recordingSlot {
            case .active(let r, let t, let d):
                rec = r
                tap = t
                dir = d
            case .starting:
                // Pending startCapture() owns releasing its outputDir once its
                // setup finishes/cancels after seeing `.tornDown`.
                rec = nil
                tap = nil
                dir = nil
            case .idle, .tornDown:
                rec = nil
                tap = nil
                dir = nil
            }
            recordingSlot = .tornDown
            return (capture, reader, rec, tap, dir)
        }

        func info() -> BridgeSessionInfo {
            BridgeSessionInfo(
                sessionId: sessionId,
                appId: appId,
                pid: pid,
                profileId: profileId,
                mode: mode,
                vpadPath: vpad.path.path,
                capturing: isCapturing,
                recording: isRecording,
                frameSeq: frameHub.currentFrameSeq
            )
        }
    }

    public let root: DataRoot
    public let library: AppLibrary
    public let profiles: Profiles
    public let runningApps: RunningApps
    public let assetStore: LocalAssetStore
    public let runtimeDirectory: URL
    public let explicitGameHost: URL?

    private let lock = NSLock()
    private var sessionsByApp: [String: ManagedSession] = [:]
    private var latestAppId: String?
    private var activeOutputDirectories = Set<String>()

    public init(root: DataRoot, runtimeDirectory: URL, gameHost: URL? = nil) {
        self.root = root
        self.library = AppLibrary(root: root)
        self.profiles = Profiles(root: root)
        self.runningApps = RunningApps(root: root)
        self.assetStore = LocalAssetStore(root: root)
        self.runtimeDirectory = runtimeDirectory
        self.explicitGameHost = gameHost
    }

    public func health() -> [String: Any] {
        pruneDeadSessions()
        lock.lock()
        let count = sessionsByApp.count
        let activeApps = Array(sessionsByApp.keys).sorted()
        lock.unlock()
        return [
            "ok": true,
            "bridge": "GizletBridge",
            "version": "1.0.0",
            "data_root": root.url.path,
            "active_sessions": count,
            "active_apps": activeApps,
            "process_tap_supported": {
                if #available(macOS 14.2, *) { return true }
                return false
            }(),
        ]
    }

    public func listApps() -> BridgeAppsResponse {
        pruneDeadSessions()
        let running = runningApps.running
        let runningIDs = Set(running.map(\.id))
        let installed = library.list().map { app in
            BridgeInstalledAppInfo(
                id: app.id,
                name: app.manifest.name,
                version: app.manifest.version,
                usesGameHost: app.usesGameHost,
                running: runningIDs.contains(app.id)
            )
        }
        lock.lock()
        let sessions = sessionsByApp.values.map { $0.info() }.sorted { $0.appId < $1.appId }
        lock.unlock()
        return BridgeAppsResponse(installed: installed, sessions: sessions, running: running)
    }

    public func launch(_ request: BridgeLaunchRequest) async throws -> BridgeSessionInfo {
        pruneDeadSessions()
        let profile: Profile
        if let profileId = request.profileId, !profileId.isEmpty {
            guard let found = profiles.list().first(where: { $0.id == profileId }) else {
                throw BridgeError.notFound("profile \(profileId) not found")
            }
            profile = found
        } else {
            profile = try profiles.current()
        }

        let profileStore = ProfileStore(directory: profiles.directory(profile.id))
        let settings = profileStore.loadSettings()
        let langTag = AppLaunch.languageTag(for: settings.language)

        let sessionId = UUID().uuidString.lowercased()
        let vpadURL = runtimeDirectory.appendingPathComponent("vpad-\(sessionId).bin")
        let targetFPS = max(1, min(120, request.targetFps ?? 60))

        var baseExtraEnv: [String: String] = [
            "GIZLET_BACKGROUND_MODE": "1",
        ]
        if let scale = request.timeScale, scale.isFinite, scale > 0 {
            baseExtraEnv["GIZLET_TIME_SCALE"] = String(scale)
        }
        if let fps = request.targetFps, fps > 0 {
            baseExtraEnv["GIZLET_TARGET_FPS"] = String(fps)
        }
        if request.stepMode == true {
            baseExtraEnv["GIZLET_STEP_MODE"] = "1"
        }
        if let win = request.windowSize, !win.isEmpty {
            baseExtraEnv["GIZLET_WINDOW"] = win
        }

        var launchedPID: Int32 = 0
        var createdVpad: VirtualPadChannel?
        var resolvedAppId = request.appId
        var resolvedUsesGameHost = false
        var useHeadless = false
        var headlessReadFD: Int32 = -1

        do {
            try runningApps.launch(request.appId, profile: profile.id) {
                // Resolve the installed package and prepare its asset mounts INSIDE
                // the coordinated launch lock so a rejected request never mutates
                // an already-running or update-reserved app package.
                guard let app = library.app(request.appId) else {
                    throw BridgeError.notFound("app \(request.appId) is not installed")
                }
                resolvedAppId = app.id
                resolvedUsesGameHost = app.usesGameHost
                let headless = app.usesGameHost && (request.headless ?? false)
                useHeadless = headless

                let vpad = try VirtualPadChannel(path: vpadURL)
                createdVpad = vpad

                var extraEnv = baseExtraEnv
                extraEnv["GIZLET_VIRTUAL_INPUT"] = vpad.path.path

                var pipeFDs: [Int32] = [-1, -1]
                if headless {
                    extraEnv["GIZLET_HEADLESS"] = "1"
                    extraEnv["GIZLET_FRAME_OUT"] = "-"
                    guard Darwin.pipe(&pipeFDs) == 0 else {
                        throw BridgeError.internalError("pipe() failed: \(String(cString: strerror(errno)))")
                    }
                    _ = fcntl(pipeFDs[0], F_SETFD, FD_CLOEXEC)
                    _ = fcntl(pipeFDs[1], F_SETFD, FD_CLOEXEC)
                }

                let plan: PreparedAppLaunch
                do {
                    plan = try AppLaunch.prepare(
                        app: app,
                        profile: profile,
                        library: library,
                        profileStore: profileStore,
                        assetStore: assetStore,
                        languageTag: langTag,
                        includeInputConfig: false,
                        extraEnvironment: extraEnv,
                        gameHostURL: { try self.resolveGameHost() }
                    )
                } catch {
                    if headless {
                        Darwin.close(pipeFDs[0])
                        Darwin.close(pipeFDs[1])
                    }
                    throw error
                }

                do {
                    launchedPID = try ProcessGroup.spawn(
                        plan.executable,
                        arguments: plan.arguments,
                        environment: plan.environment,
                        directory: plan.directory,
                        stdout: headless ? pipeFDs[1] : nil
                    )
                } catch {
                    if headless {
                        Darwin.close(pipeFDs[0])
                        Darwin.close(pipeFDs[1])
                    }
                    throw error
                }

                if headless {
                    // Parent no longer needs the write end.
                    Darwin.close(pipeFDs[1])
                    headlessReadFD = pipeFDs[0]
                }
                return launchedPID
            }
        } catch let bridgeErr as BridgeError {
            if launchedPID > 0 {
                _ = kill(-launchedPID, SIGTERM)
                runningApps.ended(resolvedAppId, pid: launchedPID)
            }
            if headlessReadFD >= 0 {
                Darwin.close(headlessReadFD)
            }
            createdVpad?.close()
            throw bridgeErr
        } catch let refusal as RunningApps.Refusal {
            if headlessReadFD >= 0 {
                Darwin.close(headlessReadFD)
            }
            createdVpad?.close()
            throw BridgeError.conflict(refusal.localizedDescription)
        } catch {
            if launchedPID > 0 {
                _ = kill(-launchedPID, SIGTERM)
                runningApps.ended(resolvedAppId, pid: launchedPID)
            }
            if headlessReadFD >= 0 {
                Darwin.close(headlessReadFD)
            }
            createdVpad?.close()
            throw BridgeError.internalError(error.localizedDescription)
        }

        guard let vpad = createdVpad else {
            if launchedPID > 0 {
                _ = kill(-launchedPID, SIGTERM)
                runningApps.ended(resolvedAppId, pid: launchedPID)
            }
            if headlessReadFD >= 0 {
                Darwin.close(headlessReadFD)
            }
            throw BridgeError.internalError("virtual gamepad channel was not initialized")
        }

        let mode = useHeadless ? "headless" : (resolvedUsesGameHost ? "hosted_window" : "native_window")
        let recordedStarted = runningApps.running
            .first(where: { $0.id == resolvedAppId && $0.pid == launchedPID })?.started ?? 0
        let session = ManagedSession(
            sessionId: sessionId,
            appId: resolvedAppId,
            profileId: profile.id,
            pid: launchedPID,
            processStarted: recordedStarted,
            mode: mode,
            vpad: vpad
        )
        vpad.setObserver { [weak session] seq, snapshot, event in
            session?.handleInputChange(seq: seq, snapshot: snapshot, event: event)
        }

        lock.withLock {
            sessionsByApp[resolvedAppId] = session
            latestAppId = resolvedAppId
        }

        if useHeadless {
            let reader = HeadlessFrameReader(fd: headlessReadFD)
            session.setHeadlessReader(reader)
            reader.start(
                onFrame: { [weak session] frame in
                    session?.handleFrame(frame)
                },
                onEOF: { [weak self] in
                    self?.pruneDeadSessions()
                }
            )
        } else {
            let capture = WindowCapture(targetPID: launchedPID, targetFPS: targetFPS)
            do {
                try await capture.start(
                    timeout: 6.0,
                    onFrame: { [weak session] frame in
                        session?.handleFrame(frame)
                    },
                    onError: { _ in }
                )
                if !session.setWindowCapture(capture) {
                    await capture.stop()
                }
            } catch {
                // Keep the session running (virtual input still works even if
                // Screen Recording permission has not been granted yet); surface
                // the error cleanly when capture/stream is requested, or log it.
                fputs("GizletBridge: window capture warning for \(resolvedAppId) (pid \(launchedPID)): \(error.localizedDescription)\n", stderr)
            }
        }

        try? profileStore.markPlayed(resolvedAppId)
        return session.info()
    }

    public func stop(_ request: BridgeStopRequest) async throws -> [String: Any] {
        pruneDeadSessions()
        let session = try resolveSession(appId: request.appId, sessionId: request.sessionId)
        let summary = await teardownSession(session, grace: request.graceS ?? 3.0)
        var payload: [String: Any] = [
            "stopped": true,
            "app_id": session.appId,
            "session_id": session.sessionId,
            "pid": session.pid,
        ]
        if let summary,
           let encoded = try? JSONEncoder().encode(summary),
           let obj = try? JSONSerialization.jsonObject(with: encoded) {
            payload["recording"] = obj
        }
        return payload
    }

    public func stopAll() async {
        let all: [ManagedSession] = lock.withLock { Array(sessionsByApp.values) }
        for session in all {
            _ = await teardownSession(session, grace: 2.0)
        }
    }

    public func startCapture(_ request: BridgeCaptureStartRequest) async throws -> [String: Any] {
        pruneDeadSessions()
        let session = try resolveSession(appId: request.appId, sessionId: nil)
        let trimmedDir = request.outputDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDir.isEmpty else {
            throw BridgeError.badRequest("output_dir is required")
        }
        let canonicalOutputURL = URL(fileURLWithPath: trimmedDir, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let canonicalOutputPath = canonicalOutputURL.path

        let codec = MediaRecorder.Codec(rawValue: (request.codec ?? "h264").lowercased()) ?? .h264
        let fps = max(1, min(120, request.fps ?? 60))
        let bitrate = max(1_000_000, request.bitrate ?? 12_000_000)
        let wantAudio = (request.audio ?? true) && session.mode != "headless"
        let muteLocal = request.muteLocalAudio ?? true

        // Atomically reserve both the session's recording slot and the canonical
        // output directory BEFORE touching any files on disk.
        try reserveOutputDirectory(canonicalOutputPath)
        do {
            try session.reserveRecording(outputDir: canonicalOutputPath)
        } catch {
            releaseOutputDirectory(canonicalOutputPath)
            throw error
        }

        var audioTap: ProcessAudioTap?
        var recorder: MediaRecorder?
        do {
            // If window capture wasn't attached at launch (e.g. slow window init), retry now.
            if session.mode != "headless" && !session.isCapturing {
                let capture = WindowCapture(targetPID: session.pid, targetFPS: fps)
                try await capture.start(
                    timeout: 3.0,
                    onFrame: { [weak session] frame in session?.handleFrame(frame) }
                )
                if !session.setWindowCapture(capture) {
                    await capture.stop()
                    throw BridgeError.notFound("session for \(session.appId) has ended")
                }
            }

            let createdRecorder = try MediaRecorder(
                appId: session.appId,
                outputDirectory: canonicalOutputURL,
                codec: codec,
                fps: fps,
                bitrate: bitrate,
                recordAudio: wantAudio
            )
            recorder = createdRecorder

            var audioSource = ProcessAudioTap.SourceKind.none
            if wantAudio {
                let tap = ProcessAudioTap(targetPID: session.pid, muteLocalAudio: muteLocal)
                audioSource = await tap.start { [weak session] sampleBuffer in
                    session?.handleAudio(sampleBuffer)
                }
                createdRecorder.setAudioSourceName(audioSource.rawValue)
                audioTap = tap
            } else {
                createdRecorder.setAudioSourceName("none")
            }

            try session.activateRecorder(createdRecorder, audioTap: audioTap, outputDir: canonicalOutputPath)

            return [
                "recording": true,
                "app_id": session.appId,
                "video_path": createdRecorder.videoURL.path,
                "inputs_path": createdRecorder.inputsURL.path,
                "codec": codec.rawValue,
                "fps": fps,
                "audio_source": audioSource.rawValue,
                "mute_local_audio": muteLocal,
            ]
        } catch {
            session.cancelRecordingReservation()
            await audioTap?.stop()
            _ = try? await recorder?.finish()
            releaseOutputDirectory(canonicalOutputPath)
            throw error
        }
    }

    public func stopCapture(_ request: BridgeCaptureStopRequest) async throws -> RecordingSummary {
        let session = try resolveSession(appId: request.appId, sessionId: nil)
        let (recorder, audioTap, outputDir) = session.detachRecorder()
        defer {
            if let outputDir {
                releaseOutputDirectory(outputDir)
            }
        }
        await audioTap?.stop()
        guard let recorder else {
            throw BridgeError.conflict("no active capture for \(session.appId)")
        }
        return try await recorder.finish()
    }

    public func setInputState(json: [String: Any]) throws -> [String: Any] {
        let session = try resolveSession(appId: json["app_id"] as? String, sessionId: json["session_id"] as? String)
        let buttons = parseButtonField(json["buttons"])
        let presses = parseButtonField(json["presses"])
        let sticks = parseSticks(json["sticks"])
        let triggers = parseTriggers(json["triggers"])
        let ttlMs = try parseBoundedDurationMs(
            json["ttl_ms"],
            field: "ttl_ms",
            min: 0,
            max: Self.maxDurationMs,
            defaultValue: 0
        )

        let snapshot = VirtualPadSnapshot(
            buttons: buttons,
            presses: presses,
            leftStick: sticks.left,
            rightStick: sticks.right,
            triggers: triggers,
            ttlMs: ttlMs
        )
        let result = try session.vpad.setState(snapshot)
        return [
            "ok": true,
            "app_id": session.appId,
            "seq": result.seq,
            "buttons": GizletButton.names(from: result.effective.buttons),
            "button_mask": result.effective.buttons,
        ]
    }

    public func triggerInputAction(json: [String: Any]) throws -> [String: Any] {
        let session = try resolveSession(appId: json["app_id"] as? String, sessionId: json["session_id"] as? String)
        let buttons = parseButtonField(json["buttons"])
        let sticks = parseOptionalSticks(json["sticks"])
        let triggers = parseOptionalTriggers(json["triggers"])
        let holdMs = try parseBoundedDurationMs(
            json["hold_ms"],
            field: "hold_ms",
            min: 1,
            max: Self.maxDurationMs,
            defaultValue: 100
        )
        let releaseAfter = (json["release_after"] as? Bool) ?? true

        let result = try session.vpad.triggerAction(
            buttons: buttons,
            leftStick: sticks.left,
            rightStick: sticks.right,
            triggers: triggers,
            holdMs: holdMs,
            releaseAfter: releaseAfter
        )
        return [
            "ok": true,
            "app_id": session.appId,
            "seq": result.seq,
            "hold_ms": holdMs,
            "buttons": GizletButton.names(from: result.effective.buttons),
            "button_mask": result.effective.buttons,
        ]
    }

    public func sessionForStream(appId: String?) throws -> ManagedSession {
        pruneDeadSessions()
        return try resolveSession(appId: appId, sessionId: nil)
    }

    /// Registers an externally managed session (used by unit tests).
    func registerSessionForTesting(_ session: ManagedSession) {
        session.vpad.setObserver { [weak session] seq, snapshot, event in
            session?.handleInputChange(seq: seq, snapshot: snapshot, event: event)
        }
        lock.lock()
        sessionsByApp[session.appId] = session
        latestAppId = session.appId
        lock.unlock()
    }

    private func resolveSession(appId: String?, sessionId: String?) throws -> ManagedSession {
        lock.lock()
        defer { lock.unlock() }
        if let sessionId, !sessionId.isEmpty {
            if let match = sessionsByApp.values.first(where: { $0.sessionId == sessionId }) {
                return match
            }
            throw BridgeError.notFound("no active bridge session \(sessionId)")
        }
        if let appId, !appId.isEmpty {
            if let match = sessionsByApp[appId] {
                return match
            }
            throw BridgeError.notFound("no active bridge session for \(appId)")
        }
        if let latest = latestAppId, let match = sessionsByApp[latest] {
            return match
        }
        if sessionsByApp.count == 1, let only = sessionsByApp.values.first {
            return only
        }
        throw BridgeError.notFound("no active bridge session")
    }

    private func teardownSession(_ session: ManagedSession, grace: TimeInterval) async -> RecordingSummary? {
        lock.withLock {
            sessionsByApp.removeValue(forKey: session.appId)
            if latestAppId == session.appId {
                latestAppId = sessionsByApp.keys.sorted().first
            }
        }

        let (capture, reader, recorder, audioTap, outputDir) = session.takeSources()
        defer {
            if let outputDir {
                releaseOutputDirectory(outputDir)
            }
        }
        await audioTap?.stop()
        await capture?.stop()
        reader?.stop()
        let summary = try? await recorder?.finish()
        session.frameHub.clear()
        session.vpad.close()
        if session.pid > 0, runningApps.stop(session.appId, pid: session.pid, started: session.processStarted, grace: grace) {
            await waitForProcessGroupExit(pgid: session.pid, grace: grace)
            runningApps.ended(session.appId, pid: session.pid, started: session.processStarted)
        }
        return summary
    }

    private func waitForProcessGroupExit(pgid: Int32, grace: TimeInterval) async {
        guard pgid > 0 else { return }
        let clampedGrace = max(0.1, min(10.0, grace))
        let deadline = Date().addingTimeInterval(clampedGrace)
        while Date() < deadline {
            if kill(-pgid, 0) != 0 && errno == ESRCH {
                return
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        _ = kill(-pgid, SIGKILL)
        let killDeadline = Date().addingTimeInterval(0.5)
        while Date() < killDeadline {
            if kill(-pgid, 0) != 0 && errno == ESRCH {
                return
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func pruneDeadSessions() {
        lock.lock()
        let dead = sessionsByApp.values.filter {
            $0.pid > 0 && !runningApps.isRunning($0.appId, pid: $0.pid, started: $0.processStarted)
        }
        for s in dead {
            sessionsByApp.removeValue(forKey: s.appId)
            if latestAppId == s.appId { latestAppId = sessionsByApp.keys.sorted().first }
        }
        lock.unlock()
        for session in dead {
            Task {
                let (capture, reader, recorder, audioTap, outputDir) = session.takeSources()
                defer {
                    if let outputDir {
                        self.releaseOutputDirectory(outputDir)
                    }
                }
                await audioTap?.stop()
                await capture?.stop()
                reader?.stop()
                _ = try? await recorder?.finish()
                session.frameHub.clear()
                session.vpad.close()
            }
        }
    }

    private static let maxDurationMs: Int64 = 86_400_000 // 24 hours

    private func reserveOutputDirectory(_ canonicalPath: String) throws {
        try lock.withLock {
            guard !activeOutputDirectories.contains(canonicalPath) else {
                throw BridgeError.conflict("output directory \(canonicalPath) is already in use by an active capture")
            }
            activeOutputDirectories.insert(canonicalPath)
        }
    }

    private func releaseOutputDirectory(_ canonicalPath: String) {
        _ = lock.withLock {
            activeOutputDirectories.remove(canonicalPath)
        }
    }

    private func parseBoundedDurationMs(
        _ raw: Any?,
        field: String,
        min minValue: Int64,
        max maxValue: Int64,
        defaultValue: UInt32
    ) throws -> UInt32 {
        guard let raw, !(raw is NSNull) else {
            return defaultValue
        }
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            throw BridgeError.badRequest("\(field) must be an integer in \(minValue)...\(maxValue)")
        }
        let d = num.doubleValue
        guard d.isFinite, d.rounded(.towardZero) == d, d >= Double(minValue), d <= Double(maxValue) else {
            throw BridgeError.badRequest("\(field) must be an integer in \(minValue)...\(maxValue)")
        }
        let i = Int64(d)
        guard i >= minValue, i <= maxValue, let u32 = UInt32(exactly: i) else {
            throw BridgeError.badRequest("\(field) must be an integer in \(minValue)...\(maxValue)")
        }
        return u32
    }

    private func resolveGameHost() throws -> URL {
        var searched: [String] = []
        if let explicitGameHost {
            searched.append(explicitGameHost.path)
            if FileManager.default.isExecutableFile(atPath: explicitGameHost.path) {
                return explicitGameHost
            }
        }
        if let envPath = ProcessInfo.processInfo.environment["GIZLET_GAME_HOST"], !envPath.isEmpty {
            searched.append(envPath)
            if FileManager.default.isExecutableFile(atPath: envPath) {
                return URL(fileURLWithPath: envPath)
            }
        }
        if let exe = Bundle.main.executableURL {
            let sibling = exe.deletingLastPathComponent().appendingPathComponent("gizlet-game-host")
            searched.append(sibling.path)
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        let standardCandidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("build/game-host/gizlet-game-host"),
            URL(fileURLWithPath: "/Applications/Gizlet.app/Contents/MacOS/gizlet-game-host"),
        ]
        for url in standardCandidates {
            searched.append(url.path)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        throw BridgeError.internalError("gizlet-game-host not found; searched: \(searched.joined(separator: ", "))")
    }

    private func parseButtonField(_ raw: Any?) -> UInt32 {
        if let num = raw as? NSNumber {
            return num.uint32Value & 0xFFFF
        }
        if let names = raw as? [String] {
            return GizletButton.mask(from: names)
        }
        return 0
    }

    private func parsePair(_ raw: Any?) -> (Float, Float)? {
        guard let arr = raw as? [NSNumber], arr.count >= 2 else { return nil }
        return (arr[0].floatValue, arr[1].floatValue)
    }

    private func parseSticks(_ raw: Any?) -> (left: (Float, Float), right: (Float, Float)) {
        let opt = parseOptionalSticks(raw)
        return (opt.left ?? (0, 0), opt.right ?? (0, 0))
    }

    private func parseOptionalSticks(_ raw: Any?) -> (left: (Float, Float)?, right: (Float, Float)?) {
        if let dict = raw as? [String: Any] {
            return (parsePair(dict["left"]), parsePair(dict["right"]))
        }
        if let arr = raw as? [Any], arr.count >= 2 {
            return (parsePair(arr[0]), parsePair(arr[1]))
        }
        return (nil, nil)
    }

    private func parseTriggers(_ raw: Any?) -> (Float, Float) {
        parseOptionalTriggers(raw) ?? (0, 0)
    }

    private func parseOptionalTriggers(_ raw: Any?) -> (Float, Float)? {
        if let pair = parsePair(raw) { return pair }
        if let dict = raw as? [String: Any] {
            let l2 = (dict["l2"] as? NSNumber)?.floatValue ?? 0
            let r2 = (dict["r2"] as? NSNumber)?.floatValue ?? 0
            return (l2, r2)
        }
        return nil
    }
}
