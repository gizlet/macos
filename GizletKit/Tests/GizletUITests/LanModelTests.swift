import Darwin
import Foundation
import GizletCore
@testable import GizletUI
import Testing

/// Minimal Unix-socket mock daemon for `LanModel` serialization and launch-token tests.
private final class MockLanDaemon: @unchecked Sendable {
    let dir: URL
    let socketPath: String
    private let listenFd: Int32
    private let lock = NSLock()
    private var signedIn = false
    private var tokenSeq = 0
    private var ops: [String] = []
    private var delayFirstAuthSync = false
    let authSyncEntered = DispatchSemaphore(value: 0)
    let authSyncRelease = DispatchSemaphore(value: 0)

    init(delayFirstAuthSync: Bool = false) throws {
        self.delayFirstAuthSync = delayFirstAuthSync
        dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        socketPath = dir.appendingPathComponent("l.sock").path
        listenFd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        precondition(listenFd >= 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        precondition(bytes.count < MemoryLayout.size(ofValue: addr.sun_path))
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(listenFd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        precondition(res == 0)
        precondition(Darwin.listen(listenFd, 8) == 0)

        let fd = listenFd
        DispatchQueue.global().async { [weak self] in
            while let self {
                let conn = Darwin.accept(fd, nil, nil)
                if conn < 0 { break }
                self.handle(conn)
            }
        }
    }

    private func handle(_ conn: Int32) {
        defer { Darwin.close(conn) }
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.read(conn, &buf, buf.count)
        guard n > 0 else { return }
        let req = String(decoding: buf[0..<n], as: UTF8.self)
        var reply = ""
        if req.contains("\"auth_sync\"") {
            var shouldDelay = false
            lock.lock()
            ops.append("auth_sync")
            if delayFirstAuthSync {
                delayFirstAuthSync = false
                shouldDelay = true
            }
            lock.unlock()
            if shouldDelay {
                authSyncEntered.signal()
                _ = authSyncRelease.wait(timeout: .now() + 5)
            }
            lock.lock()
            signedIn = true
            reply = #"{"ok":true,"signed_in":true,"dashboard_port":7780,"mode":"idle","state":"idle","peers":[]}"# + "\n"
            lock.unlock()
        } else if req.contains("\"auth_clear\"") {
            lock.lock()
            ops.append("auth_clear")
            signedIn = false
            reply = #"{"ok":true,"signed_in":false,"dashboard_port":7780,"mode":"idle","state":"idle","peers":[]}"# + "\n"
            lock.unlock()
        } else if req.contains("\"dashboard_token\"") {
            lock.lock()
            ops.append("dashboard_token")
            tokenSeq += 1
            let tok = "tok-\(tokenSeq)"
            reply = #"{"ok":true,"token":"\#(tok)","port":7780,"url":"http://127.0.0.1:7780/auth/launch?token=\#(tok)"}"# + "\n"
            lock.unlock()
        } else {
            lock.lock()
            ops.append("status")
            let s = signedIn ? "true" : "false"
            reply = #"{"ok":true,"signed_in":\#(s),"dashboard_port":7780,"mode":"idle","state":"idle","peers":[]}"# + "\n"
            lock.unlock()
        }
        _ = reply.utf8.withContiguousStorageIfAvailable { ptr in
            Darwin.write(conn, ptr.baseAddress, ptr.count)
        }
    }

    var isSignedIn: Bool {
        lock.lock(); defer { lock.unlock() }
        return signedIn
    }

    var recordedOps: [String] {
        lock.lock(); defer { lock.unlock() }
        return ops
    }

    func stop() {
        Darwin.close(listenFd)
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("LanModel", .serialized)
struct LanModelTests {
    @MainActor
    @Test("Page.lan is wired cleanly into sidebar and shortcuts")
    func lanPageWired() {
        #expect(Page.device.contains(.lan))
        #expect(Page.shortcuts[6] == .publish)
        #expect(Page.shortcuts[7] == .logs)
        #expect(Page.shortcuts[8] == .lan)
        #expect(Page.lan.title(Localizer(language: .english)) == "Virtual LAN")
        #expect(Page.lan.title(Localizer(language: .chinese)) == "虚拟局域网")
    }

    @MainActor
    @Test("LanModel stays idle during AppModel init without touching SMAppService or sockets")
    func initIsSideEffectFree() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-lan-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = AppModel(root: DataRoot(base: dir), tokens: MemoryTokenStore())
        #expect(!app.lanModel.daemonReachable)
        #expect(app.lanModel.dashboardURL == nil)
        #expect(app.lanModel.status.mode == "idle")
    }

    @MainActor
    @Test("pageOpened mints a fresh one-time launch URL on every visit")
    func pageOpenedMintsFreshURL() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-lan-revisit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let daemon = try MockLanDaemon()
        defer { daemon.stop() }

        let app = AppModel(root: DataRoot(base: dir), tokens: MemoryTokenStore())
        let sock = daemon.socketPath
        app.lanModel.makeClient = { LanClient(socketPath: sock, timeoutSeconds: 3) }
        app.lanModel.readRegistration = { .enabled }

        app.lanModel.pageOpened()
        for _ in 0..<50 where app.lanModel.dashboardURL == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let first = app.lanModel.dashboardURL
        #expect(first != nil)

        app.lanModel.pageOpened()
        #expect(app.lanModel.dashboardURL == nil)
        for _ in 0..<50 where app.lanModel.dashboardURL == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let second = app.lanModel.dashboardURL
        #expect(second != nil)
        #expect(second != first)
    }

    @MainActor
    @Test("mints a dashboard URL automatically when polling detects daemon recovery while page is open")
    func mintsDashboardURLOnRecovery() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-lan-recover-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let daemon = try MockLanDaemon()
        defer { daemon.stop() }

        let app = AppModel(root: DataRoot(base: dir), tokens: MemoryTokenStore())
        app.section = .lan
        app.lanModel.readRegistration = { .requiresApproval }
        app.lanModel.makeClient = { LanClient(socketPath: "/tmp/gizlet-lan-nonexistent-\(UUID().uuidString.prefix(6)).sock", timeoutSeconds: 1) }

        await app.lanModel.refreshOnce()
        #expect(!app.lanModel.daemonReachable)
        #expect(app.lanModel.dashboardURL == nil)

        // User approves background service in System Settings; next poll sees daemon come online.
        let sock = daemon.socketPath
        app.lanModel.readRegistration = { .enabled }
        app.lanModel.makeClient = { LanClient(socketPath: sock, timeoutSeconds: 3) }
        await app.lanModel.refreshOnce()

        #expect(app.lanModel.daemonReachable)
        #expect(app.lanModel.dashboardURL != nil)
    }

    @MainActor
    @Test("serializes delayed auth_sync across sign-out so daemon ends signed out")
    func serializesAuthSyncAcrossSignOut() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-lan-race-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let daemon = try MockLanDaemon(delayFirstAuthSync: true)
        defer { daemon.stop() }

        let host = "lan\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(10)).test"
        setenv("GIZLET_MIRROR", "https://\(host)", 1)
        let app = AppModel(root: DataRoot(base: dir), tokens: MemoryTokenStore("old-session-token"))
        unsetenv("GIZLET_MIRROR")
        app.publishModel.session = PublishSiteProtocol.serve(host) { req in
            if req.path == "/api/v1/me" {
                return (200, #"{"user":{"id":"u_1","name":"Alice","handle":"alice"}}"#)
            }
            return (200, #"{"gizlets":[]}"#)
        }
        let sock = daemon.socketPath
        app.lanModel.makeClient = { LanClient(socketPath: sock, timeoutSeconds: 3) }
        app.lanModel.readRegistration = { .enabled }
        app.publishModel.start()
        #expect(app.publishModel.sessionToken == "old-session-token")

        // Start a refresh while signed in; the mock daemon holds auth_sync in flight.
        let firstRefresh = Task { await app.lanModel.refreshOnce() }
        let entered = await Task.detached { daemon.authSyncEntered.wait(timeout: .now() + 3) == .success }.value
        #expect(entered)

        // Sign out through PublishModel while auth_sync is still in flight; signOut notifies
        // LanModel.accountDidChange(), queueing a reconciling refresh behind the in-flight sync.
        app.publishModel.signOut()
        #expect(app.publishModel.sessionToken == nil)

        // Release the delayed auth_sync and wait for reconciliation to complete.
        daemon.authSyncRelease.signal()
        await firstRefresh.value
        for _ in 0..<50 where daemon.isSignedIn {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(!daemon.isSignedIn)
        #expect(!app.lanModel.status.signedIn)
        #expect(daemon.recordedOps.last == "auth_clear")
    }
}
