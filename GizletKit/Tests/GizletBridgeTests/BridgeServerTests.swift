import CoreAudio
import CoreMedia
import CoreVideo
import Darwin
import Foundation
@testable import GizletBridgeCore
import GizletCore
import Testing

@Suite struct BridgeServerTests {
    @Test func computesRFC6455WebSocketAcceptKeyAndEncodesFrames() {
        // Official RFC 6455 §4.2.2 test vector.
        let accept = BridgeServer.webSocketAcceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==")
        #expect(accept == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

        let payload = Data([1, 2, 3, 4])
        let frame = BridgeServer.encodeWebSocketFrame(opcode: 0x02, payload: payload)
        #expect(Array(frame) == [0x82, 0x04, 1, 2, 3, 4])
    }

    @Test func parsesCLIOptionsAndRejectsNonLoopbackListen() throws {
        let defaults = try BridgeCLI.Options.parse([])
        #expect(defaults.bindAddress == .loopback(port: 17777))

        let custom = try BridgeCLI.Options.parse([
            "--listen", "127.0.0.1:18888",
            "--data-root", "/tmp/g",
            "--token", "secret-123",
            "--token-file", "/tmp/bridge.token",
        ])
        #expect(custom.bindAddress == .loopback(port: 18888))
        #expect(custom.dataRoot?.path == "/tmp/g")
        #expect(custom.authToken == "secret-123")
        #expect(custom.tokenFile?.path == "/tmp/bridge.token")

        let sock = try BridgeCLI.Options.parse(["--socket", "/tmp/gizlet-bridge.sock"])
        #expect(sock.bindAddress == .unixSocket(path: "/tmp/gizlet-bridge.sock"))

        #expect(throws: BridgeError.self) {
            _ = try BridgeCLI.Options.parse(["--listen", "0.0.0.0:17777"])
        }
        #expect(throws: BridgeError.self) {
            _ = try BridgeCLI.Options.parse(["--token", "   "])
        }
    }

    @Test func servesHealthAppsInputAndJpegStreamOverLoopback() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-http-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let runtimeDir = dir.appendingPathComponent("run", isDirectory: true)
        let controller = BridgeController(root: root, runtimeDirectory: runtimeDir)

        // Register a mock session with a synthetic frame + real virtual pad file.
        let vpadPath = runtimeDir.appendingPathComponent("mock.vpad")
        let vpad = try VirtualPadChannel(path: vpadPath)
        defer { vpad.close() }
        let session = BridgeController.ManagedSession(
            sessionId: "sess-1",
            appId: "dev.example.mock",
            profileId: "0123456789abcdef",
            pid: 0,
            mode: "headless",
            vpad: vpad
        )
        let rgba = [UInt8](repeating: 200, count: 64 * 48 * 4)
        let pb = try #require(HeadlessFrameReader.makeBGRAPixelBuffer(fromRGBA: rgba, width: 64, height: 48))
        session.handleFrame(CapturedVideoFrame(
            seq: 12,
            timestampMs: 250,
            pts: CMClockGetTime(CMClockGetHostTimeClock()),
            pixelBuffer: pb,
            width: 64,
            height: 48
        ))
        controller.registerSessionForTesting(session)

        let server = BridgeServer(bindAddress: .loopback(port: 0), controller: controller)
        try server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.boundPort)"
        let bearer = "Bearer \(server.authToken)"

        var healthReq = URLRequest(url: URL(string: "\(base)/health")!)
        healthReq.setValue(bearer, forHTTPHeaderField: "Authorization")
        let (healthData, healthResp) = try await URLSession.shared.data(for: healthReq)
        #expect((healthResp as? HTTPURLResponse)?.statusCode == 200)
        let healthObj = try #require(JSONSerialization.jsonObject(with: healthData) as? [String: Any])
        #expect(healthObj["ok"] as? Bool == true)

        // POST /input/state
        var req = URLRequest(url: URL(string: "\(base)/input/state")!)
        req.httpMethod = "POST"
        req.setValue(bearer, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"app_id":"dev.example.mock","buttons":["a","right"],"sticks":{"left":[0.75,-0.5]}}"#.utf8)
        let (inputData, inputResp) = try await URLSession.shared.data(for: req)
        #expect((inputResp as? HTTPURLResponse)?.statusCode == 200)
        let inputObj = try #require(JSONSerialization.jsonObject(with: inputData) as? [String: Any])
        #expect(inputObj["ok"] as? Bool == true)
        #expect((inputObj["button_mask"] as? NSNumber)?.uint32Value == (GizletButton.a.bit | GizletButton.right.bit))

        // GET /stream/frame
        var frameReq = URLRequest(url: URL(string: "\(base)/stream/frame?app_id=dev.example.mock&width=32&height=24")!)
        frameReq.setValue(bearer, forHTTPHeaderField: "Authorization")
        let (jpegData, frameResp) = try await URLSession.shared.data(for: frameReq)
        let httpFrame = try #require(frameResp as? HTTPURLResponse)
        #expect(httpFrame.statusCode == 200)
        #expect(httpFrame.value(forHTTPHeaderField: "X-Gizlet-Frame-Seq") == "12")
        #expect(httpFrame.value(forHTTPHeaderField: "X-Gizlet-Width") == "32")
        #expect(httpFrame.value(forHTTPHeaderField: "X-Gizlet-Height") == "24")
        #expect(jpegData.count > 100 && jpegData[0] == 0xFF && jpegData[1] == 0xD8)
        // GET /stream/frame with oversized width clamps safely instead of trapping on CGFloat->Int conversion
        var hugeReq = URLRequest(url: URL(string: "\(base)/stream/frame?app_id=dev.example.mock&width=9223372036854775807")!)
        hugeReq.setValue(bearer, forHTTPHeaderField: "Authorization")
        let (hugeData, hugeResp) = try await URLSession.shared.data(for: hugeReq)
        let hugeHTTP = try #require(hugeResp as? HTTPURLResponse)
        #expect(hugeHTTP.statusCode == 200)
        #expect(hugeHTTP.value(forHTTPHeaderField: "X-Gizlet-Width") == "4096")
        #expect(hugeData.count > 100 && hugeData[0] == 0xFF && hugeData[1] == 0xD8)
    }

    @Test func echoesNonEmptyMaskedWebSocketPingPayloadInPong() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-ping-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runtimeDir = dir.appendingPathComponent("run", isDirectory: true)
        let controller = BridgeController(
            root: DataRoot(url: dir.appendingPathComponent("data", isDirectory: true)),
            runtimeDirectory: runtimeDir
        )
        let vpad = try VirtualPadChannel(path: runtimeDir.appendingPathComponent("ping.vpad"))
        defer { vpad.close() }
        controller.registerSessionForTesting(BridgeController.ManagedSession(
            sessionId: "ping",
            appId: "dev.example.ping",
            profileId: "p1",
            pid: 0,
            mode: "headless",
            vpad: vpad
        ))

        let server = BridgeServer(bindAddress: .loopback(port: 0), controller: controller, authToken: "ping-token")
        try server.start()
        defer { server.stop() }

        let sock = socket(AF_INET, SOCK_STREAM, 0)
        #expect(sock >= 0)
        defer { Darwin.close(sock) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = server.boundPort.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(connected == 0)

        let upgrade = "GET /stream/video?app_id=dev.example.ping HTTP/1.1\r\n"
            + "Host: 127.0.0.1:\(server.boundPort)\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Authorization: Bearer ping-token\r\n\r\n"
        _ = upgrade.withCString { Darwin.write(sock, $0, strlen($0)) }

        var hs = [UInt8](repeating: 0, count: 512)
        let hn = Darwin.read(sock, &hs, hs.count)
        #expect(hn > 0 && String(decoding: hs[0..<hn], as: UTF8.self).contains("101 Switching Protocols"))

        // Send masked RFC 6455 Ping frame with payload "keepalive"
        let pingText = Array("keepalive".utf8)
        let mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]
        var pingFrame: [UInt8] = [0x89, UInt8(0x80 | pingText.count)] + mask
        for (i, b) in pingText.enumerated() {
            pingFrame.append(b ^ mask[i & 3])
        }
        _ = pingFrame.withUnsafeBytes { Darwin.write(sock, $0.baseAddress!, $0.count) }

        var resp = [UInt8](repeating: 0, count: 64)
        let rn = Darwin.read(sock, &resp, resp.count)
        #expect(rn == 2 + pingText.count)
        #expect(resp[0] == 0x8A) // FIN + Pong opcode
        #expect(resp[1] == UInt8(pingText.count))
        #expect(Array(resp[2..<(2 + pingText.count)]) == pingText)
    }

    @Test func enforcesBearerAuthRejectsBrowserOriginsAndNonJSONPosts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-sec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = BridgeController(
            root: DataRoot(url: dir.appendingPathComponent("data", isDirectory: true)),
            runtimeDirectory: dir.appendingPathComponent("run", isDirectory: true)
        )
        let server = BridgeServer(bindAddress: .loopback(port: 0), controller: controller, authToken: "test-secret-token")
        try server.start()
        defer { server.stop() }
        let port = server.boundPort
        let base = "http://127.0.0.1:\(port)"

        // 1. Missing Authorization -> 401
        let (_, noAuthResp) = try await URLSession.shared.data(from: URL(string: "\(base)/health")!)
        #expect((noAuthResp as? HTTPURLResponse)?.statusCode == 401)

        // 2. Wrong Authorization -> 401
        var badAuth = URLRequest(url: URL(string: "\(base)/health")!)
        badAuth.setValue("Bearer wrong-token", forHTTPHeaderField: "Authorization")
        let (_, badAuthResp) = try await URLSession.shared.data(for: badAuth)
        #expect((badAuthResp as? HTTPURLResponse)?.statusCode == 401)

        // 3. Browser Origin header rejected with 403 even when Bearer token is valid
        let originStatus = try rawHTTPStatus(
            port: port,
            rawRequest: "GET /health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: https://evil.example\r\nAuthorization: Bearer test-secret-token\r\n\r\n"
        )
        #expect(originStatus == 403)

        // 4. WebSocket upgrade with Origin header rejected with 403
        let wsOriginStatus = try rawHTTPStatus(
            port: port,
            rawRequest: "GET /stream/video HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nOrigin: https://evil.example\r\nAuthorization: Bearer test-secret-token\r\n\r\n"
        )
        #expect(wsOriginStatus == 403)

        // 5. WebSocket upgrade without Authorization rejected with 401
        let wsNoAuthStatus = try rawHTTPStatus(
            port: port,
            rawRequest: "GET /stream/video HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
        )
        #expect(wsNoAuthStatus == 401)

        // 6. DNS rebinding Host header rejected with 403
        let rebindStatus = try rawHTTPStatus(
            port: port,
            rawRequest: "GET /health HTTP/1.1\r\nHost: evil.example:\(port)\r\nAuthorization: Bearer test-secret-token\r\n\r\n"
        )
        #expect(rebindStatus == 403)

        // 7. POST with text/plain rejected with 415
        var textPost = URLRequest(url: URL(string: "\(base)/input/state")!)
        textPost.httpMethod = "POST"
        textPost.setValue("Bearer test-secret-token", forHTTPHeaderField: "Authorization")
        textPost.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        textPost.httpBody = Data(#"{"buttons":["a"]}"#.utf8)
        let (_, textResp) = try await URLSession.shared.data(for: textPost)
        #expect((textResp as? HTTPURLResponse)?.statusCode == 415)

        // 8. Malformed empty-key query strings never crash the bridge (before or after auth)
        for query in ["?=", "?=&a=1", "?===", "?&&="] {
            let unauthStatus = try rawHTTPStatus(
                port: port,
                rawRequest: "GET /health\(query) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
            )
            #expect(unauthStatus == 401)
            let authStatus = try rawHTTPStatus(
                port: port,
                rawRequest: "GET /health\(query) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer test-secret-token\r\n\r\n"
            )
            #expect(authStatus == 200)
        }
    }

    @Test func rejectsDuplicateCaptureAndCollidingOutputDirWithoutDeletingFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-rec-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let runtimeDir = dir.appendingPathComponent("run", isDirectory: true)
        let controller = BridgeController(root: root, runtimeDirectory: runtimeDir)

        let vpad1 = try VirtualPadChannel(path: runtimeDir.appendingPathComponent("s1.vpad"))
        defer { vpad1.close() }
        let s1 = BridgeController.ManagedSession(
            sessionId: "s1",
            appId: "dev.example.one",
            profileId: "p1",
            pid: 0,
            mode: "headless",
            vpad: vpad1
        )
        let vpad2 = try VirtualPadChannel(path: runtimeDir.appendingPathComponent("s2.vpad"))
        defer { vpad2.close() }
        let s2 = BridgeController.ManagedSession(
            sessionId: "s2",
            appId: "dev.example.two",
            profileId: "p1",
            pid: 0,
            mode: "headless",
            vpad: vpad2
        )
        controller.registerSessionForTesting(s1)
        controller.registerSessionForTesting(s2)

        let recDir = dir.appendingPathComponent("rec", isDirectory: true)
        _ = try await controller.startCapture(BridgeCaptureStartRequest(
            appId: "dev.example.one",
            outputDir: recDir.path,
            codec: "h264",
            fps: 60,
            bitrate: nil,
            audio: false,
            muteLocalAudio: true
        ))

        // Record an input event so inputs.jsonl has data and an established inode.
        _ = try controller.setInputState(json: ["app_id": "dev.example.one", "buttons": ["a"]])
        let inputsURL = recDir.appendingPathComponent("inputs.jsonl")
        let initialInode = try fileInode(inputsURL)

        // Duplicate /capture/start on the same session & same output_dir must fail with 409 without unlinking inputs.jsonl.
        await #expect(throws: BridgeError.self) {
            _ = try await controller.startCapture(BridgeCaptureStartRequest(
                appId: "dev.example.one",
                outputDir: recDir.path,
                codec: "h264",
                fps: 60,
                bitrate: nil,
                audio: false,
                muteLocalAudio: true
            ))
        }
        #expect(try fileInode(inputsURL) == initialInode)

        // A second session attempting to write into the same output_dir must also fail with 409 without deleting files.
        await #expect(throws: BridgeError.self) {
            _ = try await controller.startCapture(BridgeCaptureStartRequest(
                appId: "dev.example.two",
                outputDir: recDir.path,
                codec: "h264",
                fps: 60,
                bitrate: nil,
                audio: false,
                muteLocalAudio: true
            ))
        }
        #expect(try fileInode(inputsURL) == initialInode)

        _ = try await controller.stopCapture(BridgeCaptureStopRequest(appId: "dev.example.one"))
        let content = try String(contentsOf: inputsURL, encoding: .utf8)
        #expect(content.contains("\"button_mask\":16"))
    }

    @Test func validatesInputDurationsWithoutTrapping() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-dur-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runtimeDir = dir.appendingPathComponent("run", isDirectory: true)
        let controller = BridgeController(
            root: DataRoot(url: dir.appendingPathComponent("data", isDirectory: true)),
            runtimeDirectory: runtimeDir
        )
        let vpad = try VirtualPadChannel(path: runtimeDir.appendingPathComponent("dur.vpad"))
        defer { vpad.close() }
        controller.registerSessionForTesting(BridgeController.ManagedSession(
            sessionId: "dur",
            appId: "dev.example.dur",
            profileId: "p1",
            pid: 0,
            mode: "headless",
            vpad: vpad
        ))

        let server = BridgeServer(bindAddress: .loopback(port: 0), controller: controller, authToken: "dur-token")
        try server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.boundPort)"

        for badBody in [
            #"{"app_id":"dev.example.dur","buttons":["a"],"ttl_ms":4294967296}"#,
            #"{"app_id":"dev.example.dur","buttons":["a"],"ttl_ms":-1}"#,
            #"{"app_id":"dev.example.dur","buttons":["a"],"ttl_ms":true}"#,
            #"{"app_id":"dev.example.dur","buttons":["a"],"ttl_ms":12.5}"#,
        ] {
            var req = URLRequest(url: URL(string: "\(base)/input/state")!)
            req.httpMethod = "POST"
            req.setValue("Bearer dur-token", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(badBody.utf8)
            let (_, resp) = try await URLSession.shared.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 400)
        }

        for badBody in [
            #"{"app_id":"dev.example.dur","buttons":["a"],"hold_ms":4294967296}"#,
            #"{"app_id":"dev.example.dur","buttons":["a"],"hold_ms":0}"#,
            #"{"app_id":"dev.example.dur","buttons":["a"],"hold_ms":-5}"#,
            #"{"app_id":"dev.example.dur","buttons":["a"],"hold_ms":false}"#,
        ] {
            var req = URLRequest(url: URL(string: "\(base)/input/action")!)
            req.httpMethod = "POST"
            req.setValue("Bearer dur-token", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(badBody.utf8)
            let (_, resp) = try await URLSession.shared.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 400)
        }
    }

    @Test func stalledWebSocketClientDoesNotBlockSessionTeardown() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-ws-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runtimeDir = dir.appendingPathComponent("run", isDirectory: true)
        let controller = BridgeController(
            root: DataRoot(url: dir.appendingPathComponent("data", isDirectory: true)),
            runtimeDirectory: runtimeDir
        )
        let vpad = try VirtualPadChannel(path: runtimeDir.appendingPathComponent("ws.vpad"))
        defer { vpad.close() }
        let session = BridgeController.ManagedSession(
            sessionId: "ws",
            appId: "dev.example.ws",
            profileId: "p1",
            pid: 0,
            mode: "headless",
            vpad: vpad
        )
        controller.registerSessionForTesting(session)

        let server = BridgeServer(bindAddress: .loopback(port: 0), controller: controller, authToken: "ws-token")
        try server.start()
        defer { server.stop() }

        // Open a raw WS client with tiny receive buffer and intentionally never read frames.
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        #expect(sock >= 0)
        defer { Darwin.close(sock) }
        var smallRcv: Int32 = 1024
        setsockopt(sock, SOL_SOCKET, SO_RCVBUF, &smallRcv, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = server.boundPort.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(connected == 0)

        let upgrade = "GET /stream/video?app_id=dev.example.ws&fps=60 HTTP/1.1\r\n"
            + "Host: 127.0.0.1:\(server.boundPort)\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
            + "Authorization: Bearer ws-token\r\n\r\n"
        _ = upgrade.withCString { Darwin.write(sock, $0, strlen($0)) }

        // Read handshake response so server enters streaming loop, then stop reading.
        var hs = [UInt8](repeating: 0, count: 512)
        let n = Darwin.read(sock, &hs, hs.count)
        #expect(n > 0)
        #expect(String(decoding: hs[0..<n], as: UTF8.self).contains("101 Switching Protocols"))

        // Pump frames to saturate the stalled client, then verify clear() returns promptly.
        let rgba = [UInt8](repeating: 180, count: 320 * 240 * 4)
        let pb = try #require(HeadlessFrameReader.makeBGRAPixelBuffer(fromRGBA: rgba, width: 320, height: 240))
        for i in 0..<20 {
            session.handleFrame(CapturedVideoFrame(
                seq: UInt64(i),
                timestampMs: UInt64(i * 16),
                pts: CMClockGetTime(CMClockGetHostTimeClock()),
                pixelBuffer: pb,
                width: 320,
                height: 240
            ))
        }
        let start = Date()
        session.frameHub.clear()
        #expect(Date().timeIntervalSince(start) < 0.5)
    }

    @Test func tokenFileLeasePreventsSecondStartupFromClobberingToken() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-lease-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tokenFile = dir.appendingPathComponent("bridge.token")
        let first = try BridgeCLI.TokenFileLease.acquire(for: tokenFile)
        try first.publish("first-secret-token")
        #expect((try String(contentsOf: tokenFile, encoding: .utf8)) == "first-secret-token\n")

        // A second startup targeting the same token file must fail without modifying or removing it.
        var secondRejected = false
        do {
            _ = try BridgeCLI.TokenFileLease.acquire(for: tokenFile)
        } catch BridgeError.conflict {
            secondRejected = true
        }
        #expect(secondRejected)
        #expect(FileManager.default.fileExists(atPath: tokenFile.path))
        #expect((try String(contentsOf: tokenFile, encoding: .utf8)) == "first-secret-token\n")

        // Once the first lease releases, the token file is removed and a new startup can acquire it.
        first.release()
        #expect(!FileManager.default.fileExists(atPath: tokenFile.path))
        let replacement = try BridgeCLI.TokenFileLease.acquire(for: tokenFile)
        try replacement.publish("second-secret-token")
        #expect((try String(contentsOf: tokenFile, encoding: .utf8)) == "second-secret-token\n")
        replacement.release()
        #expect(!FileManager.default.fileExists(atPath: tokenFile.path))
    }

    @Test func coreAudioSampleBufferIsMarkedDataReady() throws {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var fmtDesc: CMAudioFormatDescription?
        let fmtStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &fmtDesc
        )
        #expect(fmtStatus == noErr)
        let unwrappedFmt = try #require(fmtDesc)

        let frames = 128
        var pcm = [Float](repeating: 0.25, count: frames * 2)
        var ts = AudioTimeStamp()
        ts.mFlags = []
        let sb: CMSampleBuffer? = pcm.withUnsafeMutableBytes { raw in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(raw.count),
                    mData: raw.baseAddress
                )
            )
            return ProcessAudioTap.makeAudioSampleBuffer(
                bufferList: &abl,
                inputTime: &ts,
                formatDescription: unwrappedFmt,
                bytesPerFrame: asbd.mBytesPerFrame,
                sampleRate: asbd.mSampleRate
            )
        }
        let sampleBuffer = try #require(sb)
        #expect(CMSampleBufferDataIsReady(sampleBuffer))
        #expect(CMSampleBufferGetNumSamples(sampleBuffer) == frames)
    }

    @Test func launchRefusesReservedAppBeforePreparingAssetMounts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-bridge-reserve-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let runtimeDir = dir.appendingPathComponent("run", isDirectory: true)
        try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)

        let appId = "dev.example.reserved"
        let appDir = root.apps.appendingPathComponent(appId, isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let manifestJSON = """
        {
          "schema": 2,
          "kind": "app",
          "id": "\(appId)",
          "name": "Reserved Test",
          "version": "1.0.0",
          "target": "aarch64-apple-darwin",
          "tier": "full",
          "entry": "run.sh"
        }
        """
        try Data(manifestJSON.utf8).write(to: appDir.appendingPathComponent("manifest.json"))
        let scriptURL = appDir.appendingPathComponent("run.sh")
        try Data("#!/bin/sh\nsleep 10\n".utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let controller = BridgeController(root: root, runtimeDirectory: runtimeDir)
        let profile = try controller.profiles.current()
        let profileStore = ProfileStore(directory: controller.profiles.directory(profile.id))

        // Simulate Gizlet.app reserving the app for an update.
        try controller.runningApps.reserve(appId)
        defer { controller.runningApps.release(appId) }

        var conflicted = false
        do {
            _ = try await controller.launch(BridgeLaunchRequest(appId: appId))
        } catch BridgeError.conflict {
            conflicted = true
        }
        #expect(conflicted)
        // AppLaunch.prepare must NOT have run before the reservation check.
        let sharedDir = root.device.appendingPathComponent("shared", isDirectory: true).appendingPathComponent(appId, isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: sharedDir.path))
        #expect(!FileManager.default.fileExists(atPath: profileStore.saveDirectory(for: appId).path))
    }

    private func fileInode(_ url: URL) throws -> UInt64 {
        var st = stat()
        guard stat(url.path, &st) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        return st.st_ino
    }

    private func rawHTTPStatus(port: UInt16, rawRequest: String) throws -> Int {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(sock) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }
        _ = rawRequest.withCString { Darwin.write(sock, $0, strlen($0)) }
        var buf = [UInt8](repeating: 0, count: 1024)
        let n = Darwin.read(sock, &buf, buf.count)
        guard n > 0 else { return 0 }
        let line = String(decoding: buf[0..<n], as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
        let parts = line.split(separator: " ")
        return parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
    }
}
