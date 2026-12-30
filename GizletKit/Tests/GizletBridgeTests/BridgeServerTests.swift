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

        let custom = try BridgeCLI.Options.parse(["--listen", "127.0.0.1:18888", "--data-root", "/tmp/g"])
        #expect(custom.bindAddress == .loopback(port: 18888))
        #expect(custom.dataRoot?.path == "/tmp/g")

        let sock = try BridgeCLI.Options.parse(["--socket", "/tmp/gizlet-bridge.sock"])
        #expect(sock.bindAddress == .unixSocket(path: "/tmp/gizlet-bridge.sock"))

        #expect(throws: BridgeError.self) {
            _ = try BridgeCLI.Options.parse(["--listen", "0.0.0.0:17777"])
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

        let (healthData, healthResp) = try await URLSession.shared.data(from: URL(string: "\(base)/health")!)
        #expect((healthResp as? HTTPURLResponse)?.statusCode == 200)
        let healthObj = try #require(JSONSerialization.jsonObject(with: healthData) as? [String: Any])
        #expect(healthObj["ok"] as? Bool == true)

        // POST /input/state
        var req = URLRequest(url: URL(string: "\(base)/input/state")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"app_id":"dev.example.mock","buttons":["a","right"],"sticks":{"left":[0.75,-0.5]}}"#.utf8)
        let (inputData, inputResp) = try await URLSession.shared.data(for: req)
        #expect((inputResp as? HTTPURLResponse)?.statusCode == 200)
        let inputObj = try #require(JSONSerialization.jsonObject(with: inputData) as? [String: Any])
        #expect(inputObj["ok"] as? Bool == true)
        #expect((inputObj["button_mask"] as? NSNumber)?.uint32Value == (GizletButton.a.bit | GizletButton.right.bit))

        // GET /stream/frame
        let (jpegData, frameResp) = try await URLSession.shared.data(from: URL(string: "\(base)/stream/frame?app_id=dev.example.mock&width=32&height=24")!)
        let httpFrame = try #require(frameResp as? HTTPURLResponse)
        #expect(httpFrame.statusCode == 200)
        #expect(httpFrame.value(forHTTPHeaderField: "X-Gizlet-Frame-Seq") == "12")
        #expect(httpFrame.value(forHTTPHeaderField: "X-Gizlet-Width") == "32")
        #expect(httpFrame.value(forHTTPHeaderField: "X-Gizlet-Height") == "24")
        // JPEG SOI marker 0xFF 0xD8
        #expect(jpegData.count > 100 && jpegData[0] == 0xFF && jpegData[1] == 0xD8)
    }
}
