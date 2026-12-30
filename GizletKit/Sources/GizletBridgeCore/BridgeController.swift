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
        public let mode: String
        public let vpad: VirtualPadChannel
        public let frameHub = FrameHub()

        private let lock = NSLock()
        var windowCapture: WindowCapture?
        var headlessReader: HeadlessFrameReader?
        var audioTap: ProcessAudioTap?
        var recorder: MediaRecorder?

        init(sessionId: String, appId: String, profileId: String, pid: Int32, mode: String, vpad: VirtualPadChannel) {
            self.sessionId = sessionId
            self.appId = appId
            self.profileId = profileId
            self.pid = pid
            self.mode = mode
            self.vpad = vpad
        }

        func handleFrame(_ frame: CapturedVideoFrame) {
            frameHub.publish(frame)
            lock.lock()
            let rec = recorder
            lock.unlock()
            rec?.appendVideo(frame)
        }

        func handleAudio(_ sampleBuffer: CMSampleBuffer) {
            lock.lock()
            let rec = recorder
            lock.unlock()
            rec?.appendAudio(sampleBuffer)
        }

        func handleInputChange(seq: UInt64, snapshot: VirtualPadSnapshot, event: String) {
            let frameSeq = frameHub.currentFrameSeq
            lock.lock()
            let rec = recorder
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
            return recorder != nil
        }

        func setWindowCapture(_ capture: WindowCapture?) {
            lock.lock()
            windowCapture = capture
            lock.unlock()
        }

        func setHeadlessReader(_ reader: HeadlessFrameReader?) {
            lock.lock()
            headlessReader = reader
            lock.unlock()
        }

        func attachRecorder(_ rec: MediaRecorder, audioTap tap: ProcessAudioTap?) throws {
            lock.lock()
            defer { lock.unlock() }
            guard recorder == nil else {
                throw BridgeError.conflict("capture is already active for \(appId)")
            }
            recorder = rec
            audioTap = tap
        }

        func detachRecorder() -> (MediaRecorder?, ProcessAudioTap?) {
            lock.lock()
            defer { lock.unlock() }
            let pair = (recorder, audioTap)
            recorder = nil
            audioTap = nil
            return pair
        }

        func takeSources() -> (WindowCapture?, HeadlessFrameReader?, MediaRecorder?, ProcessAudioTap?) {
            lock.lock()
            defer { lock.unlock() }
            let all = (windowCapture, headlessReader, recorder, audioTap)
            windowCapture = nil
            headlessReader = nil
            recorder = nil
            audioTap = nil
            return all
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
        guard let app = library.app(request.appId) else {
            throw BridgeError.notFound("app \(request.appId) is not installed")
        }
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
        let vpad = try VirtualPadChannel(path: vpadURL)

        let useHeadless = app.usesGameHost && (request.headless ?? false)
        let targetFPS = max(1, min(120, request.targetFps ?? 60))

        var extraEnv: [String: String] = [
            "GIZLET_VIRTUAL_INPUT": vpad.path.path,
            "GIZLET_BACKGROUND_MODE": "1",
        ]
        if let scale = request.timeScale, scale.isFinite, scale > 0 {
            extraEnv["GIZLET_TIME_SCALE"] = String(scale)
        }
        if let fps = request.targetFps, fps > 0 {
            extraEnv["GIZLET_TARGET_FPS"] = String(fps)
        }
        if request.stepMode == true {
            extraEnv["GIZLET_STEP_MODE"] = "1"
        }
        if let win = request.windowSize, !win.isEmpty {
            extraEnv["GIZLET_WINDOW"] = win
        }

        var pipeFDs: [Int32] = [-1, -1]
        if useHeadless {
            extraEnv["GIZLET_HEADLESS"] = "1"
            extraEnv["GIZLET_FRAME_OUT"] = "-"
            guard Darwin.pipe(&pipeFDs) == 0 else {
                vpad.close()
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
            if useHeadless {
                Darwin.close(pipeFDs[0])
                Darwin.close(pipeFDs[1])
            }
            vpad.close()
            throw BridgeError.internalError(error.localizedDescription)
        }

        var launchedPID: Int32 = 0
        do {
            try runningApps.launch(app.id, profile: profile.id) {
                launchedPID = try ProcessGroup.spawn(
                    plan.executable,
                    arguments: plan.arguments,
                    environment: plan.environment,
                    directory: plan.directory,
                    stdout: useHeadless ? pipeFDs[1] : nil
                )
                return launchedPID
            }
        } catch let refusal as RunningApps.Refusal {
            if useHeadless {
                Darwin.close(pipeFDs[0])
                Darwin.close(pipeFDs[1])
            }
            vpad.close()
            throw BridgeError.conflict(refusal.localizedDescription)
        } catch {
            if useHeadless {
                Darwin.close(pipeFDs[0])
                Darwin.close(pipeFDs[1])
            }
            vpad.close()
            throw BridgeError.internalError(error.localizedDescription)
        }

        if useHeadless {
            // Parent no longer needs the write end.
            Darwin.close(pipeFDs[1])
        }

        let mode = useHeadless ? "headless" : (app.usesGameHost ? "hosted_window" : "native_window")
        let session = ManagedSession(
            sessionId: sessionId,
            appId: app.id,
            profileId: profile.id,
            pid: launchedPID,
            mode: mode,
            vpad: vpad
        )
        vpad.setObserver { [weak session] seq, snapshot, event in
            session?.handleInputChange(seq: seq, snapshot: snapshot, event: event)
        }

        lock.withLock {
            sessionsByApp[app.id] = session
            latestAppId = app.id
        }

        if useHeadless {
            let reader = HeadlessFrameReader(fd: pipeFDs[0])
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
                session.setWindowCapture(capture)
            } catch {
                // Keep the session running (virtual input still works even if
                // Screen Recording permission has not been granted yet); surface
                // the error cleanly when capture/stream is requested, or log it.
                fputs("GizletBridge: window capture warning for \(app.id) (pid \(launchedPID)): \(error.localizedDescription)\n", stderr)
            }
        }

        try? profileStore.markPlayed(app.id)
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
        guard !request.outputDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BridgeError.badRequest("output_dir is required")
        }
        let codec = MediaRecorder.Codec(rawValue: (request.codec ?? "h264").lowercased()) ?? .h264
        let fps = max(1, min(120, request.fps ?? 60))
        let bitrate = max(1_000_000, request.bitrate ?? 12_000_000)
        let wantAudio = (request.audio ?? true) && session.mode != "headless"
        let muteLocal = request.muteLocalAudio ?? true

        // If window capture wasn't attached at launch (e.g. slow window init), retry now.
        if session.mode != "headless" && !session.isCapturing {
            let capture = WindowCapture(targetPID: session.pid, targetFPS: fps)
            try await capture.start(
                timeout: 3.0,
                onFrame: { [weak session] frame in session?.handleFrame(frame) }
            )
            session.setWindowCapture(capture)
        }

        let recorder = try MediaRecorder(
            appId: session.appId,
            outputDirectory: URL(fileURLWithPath: request.outputDir, isDirectory: true),
            codec: codec,
            fps: fps,
            bitrate: bitrate,
            recordAudio: wantAudio
        )

        var audioTap: ProcessAudioTap?
        var audioSource = ProcessAudioTap.SourceKind.none
        if wantAudio {
            let tap = ProcessAudioTap(targetPID: session.pid, muteLocalAudio: muteLocal)
            audioSource = await tap.start { [weak session] sampleBuffer in
                session?.handleAudio(sampleBuffer)
            }
            recorder.setAudioSourceName(audioSource.rawValue)
            audioTap = tap
        } else {
            recorder.setAudioSourceName("none")
        }

        do {
            try session.attachRecorder(recorder, audioTap: audioTap)
        } catch {
            await audioTap?.stop()
            _ = try? await recorder.finish()
            throw error
        }

        return [
            "recording": true,
            "app_id": session.appId,
            "video_path": recorder.videoURL.path,
            "inputs_path": recorder.inputsURL.path,
            "codec": codec.rawValue,
            "fps": fps,
            "audio_source": audioSource.rawValue,
            "mute_local_audio": muteLocal,
        ]
    }

    public func stopCapture(_ request: BridgeCaptureStopRequest) async throws -> RecordingSummary {
        let session = try resolveSession(appId: request.appId, sessionId: nil)
        let (recorder, audioTap) = session.detachRecorder()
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
        let ttlMs = UInt32(max(0, (json["ttl_ms"] as? NSNumber)?.intValue ?? 0))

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
        let holdMs = UInt32(max(1, (json["hold_ms"] as? NSNumber)?.intValue ?? 100))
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

        let (capture, reader, recorder, audioTap) = session.takeSources()
        await audioTap?.stop()
        await capture?.stop()
        reader?.stop()
        let summary = try? await recorder?.finish()
        session.frameHub.clear()
        session.vpad.close()
        runningApps.stop(session.appId, grace: grace)
        await waitForProcessGroupExit(pgid: session.pid, grace: grace)
        runningApps.ended(session.appId, pid: session.pid)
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
        let dead = sessionsByApp.values.filter { !runningApps.isRunning($0.appId) && $0.pid > 0 }
        for s in dead {
            sessionsByApp.removeValue(forKey: s.appId)
            if latestAppId == s.appId { latestAppId = sessionsByApp.keys.sorted().first }
        }
        lock.unlock()
        for session in dead {
            Task {
                let (capture, reader, recorder, audioTap) = session.takeSources()
                await audioTap?.stop()
                await capture?.stop()
                reader?.stop()
                _ = try? await recorder?.finish()
                session.frameHub.clear()
                session.vpad.close()
            }
        }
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
