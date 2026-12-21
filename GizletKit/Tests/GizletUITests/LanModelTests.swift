import Darwin
import Foundation
import GizletCore
@testable import GizletUI
import Testing

/// A fake `gizlet-lan serve` 0.3.0: hosts kept in memory, each owned by the connection that
/// started it and stopped when that connection closes, as the real daemon does.
final class FakeLanDaemon: @unchecked Sendable {
    let dir: URL
    let socketPath: String
    private let listenFd: Int32
    private let lock = NSLock()
    private var entries: [String: [String: Any]] = [:]
    private var owners: [String: Int] = [:]
    private var seen: [[String: Any]] = []
    private var accepted = 0
    private var _version = "0.3.0"
    private var _holdStarts: DispatchSemaphore?
    private var _holdHosts: DispatchSemaphore?
    private var _holdStops: DispatchSemaphore?
    /// Signalled once a held `host_start` has arrived.
    let startArrived = DispatchSemaphore(value: 0)

    /// While set, each `host_start` waits for a signal on it before it is answered.
    var holdStarts: DispatchSemaphore? {
        get { lock.withLock { _holdStarts } }
        set { lock.withLock { _holdStarts = newValue } }
    }

    /// While set, each `hosts` waits for a signal on it before it is answered.
    var holdHosts: DispatchSemaphore? {
        get { lock.withLock { _holdHosts } }
        set { lock.withLock { _holdHosts = newValue } }
    }

    /// While set, each `host_stop` waits for a signal on it before it is answered.
    var holdStops: DispatchSemaphore? {
        get { lock.withLock { _holdStops } }
        set { lock.withLock { _holdStops = newValue } }
    }

    init() throws {
        dir = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent("gm-\(UUID().uuidString.prefix(8))", isDirectory: true)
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
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        precondition(bound == 0)
        precondition(Darwin.listen(listenFd, 8) == 0)
        let fd = listenFd
        Thread.detachNewThread { [weak self] in
            while true {
                let conn = Darwin.accept(fd, nil, nil)
                guard conn >= 0, let self else { break }
                let id = self.lock.withLock { () -> Int in
                    self.accepted += 1
                    return self.accepted
                }
                Thread.detachNewThread { self.serve(conn, id: id) }
            }
        }
    }

    /// What `status` reports; below 0.2.0 it also stops knowing `hosts`, as 0.1.x did.
    var version: String {
        get { lock.withLock { _version } }
        set { lock.withLock { _version = newValue } }
    }

    private func serve(_ conn: Int32, id: Int) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.subdata(in: pending.startIndex..<newline)
                pending.removeSubrange(pending.startIndex...newline)
                let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
                if request["op"] as? String == "host_start", let gate = holdStarts {
                    startArrived.signal()
                    _ = gate.wait(timeout: .now() + 10)
                }
                if request["op"] as? String == "hosts", let gate = holdHosts {
                    _ = gate.wait(timeout: .now() + 10)
                }
                if request["op"] as? String == "host_stop", let gate = holdStops {
                    _ = gate.wait(timeout: .now() + 10)
                }
                var reply = answer(request, connection: id)
                reply.append(0x0A)
                _ = reply.withUnsafeBytes { Darwin.write(conn, $0.baseAddress, $0.count) }
            }
            let n = Darwin.read(conn, &buffer, buffer.count)
            if n <= 0 { break }
            pending.append(contentsOf: buffer[0..<n])
        }
        Darwin.close(conn)
        lock.withLock {
            for (gateway, owner) in owners where owner == id {
                entries[gateway] = nil
                owners[gateway] = nil
            }
        }
    }

    private func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    private func answer(_ request: [String: Any], connection: Int) -> Data {
        lock.lock()
        defer { lock.unlock() }
        seen.append(request)
        let legacyProtocol = _version.hasPrefix("0.1.")
        switch request["op"] as? String {
        case "status":
            return json(["ok": true, "version": _version, "signed_in": false, "mode": "idle", "state": "idle", "peers": []])
        case "hosts" where !legacyProtocol:
            return json(["ok": true, "hosts": entries.keys.sorted().compactMap { entries[$0] }])
        case "host_start" where !legacyProtocol:
            let gateway = request["gateway_id"] as? String ?? ""
            let net = request["net"] as? Int ?? 0
            if let live = entries[gateway], ["starting", "running", "stopping"].contains(live["state"] as? String ?? "") {
                return json(["ok": false, "error": "already hosting", "code": "already_hosting"])
            }
            if entries.values.contains(where: { $0["net"] as? Int == net && $0["gateway_id"] as? String != gateway }) {
                return json(["ok": false, "error": "10.199.\(net).0/24 is in use", "code": "net_in_use"])
            }
            let entry: [String: Any] = ["gateway_id": gateway, "net": net, "subnet": "10.199.\(net).0/24", "ipv4": "10.199.\(net).1",
                                        "udp_port": 51820 + net, "status_port": 7779 + net, "state": "starting"]
            entries[gateway] = entry
            owners[gateway] = connection
            return json(["ok": true, "host": entry])
        case "host_stop" where !legacyProtocol:
            let gateway = request["gateway_id"] as? String ?? ""
            let stopped = entries.removeValue(forKey: gateway) != nil
            owners[gateway] = nil
            return json(["ok": true, "stopped": stopped])
        default:
            return json(["ok": false, "error": "bad request: unknown variant `\(request["op"] as? String ?? "")`"])
        }
    }

    /// Moves a host along, as its process would: `running`, `failed` with a code, `ended`.
    func set(_ gateway: String, state: String, code: String? = nil) {
        lock.withLock {
            guard var entry = entries[gateway] else { return }
            entry["state"] = state
            entry["code"] = code
            entries[gateway] = entry
        }
    }

    func requests(_ op: String) -> [[String: Any]] { lock.withLock { seen.filter { $0["op"] as? String == op } } }
    var live: [String] { lock.withLock { entries.keys.sorted() } }
    var connections: Int { lock.withLock { accepted } }

    func stop() {
        Darwin.close(listenFd)
        try? FileManager.default.removeItem(at: dir)
    }
}

let gatewaysJSON = #"""
{"gateways":[
  {"id":"gw_a","name":"Club","owner_user_id":"u_1","owner_handle":"idy","owner_name":"Idy","role":"admin","join_code":"GW-AAAA-AAAA","accept_applies":true,"max_devices":8,"member_count":2,"pending_count":1,"online":false},
  {"id":"gw_b","name":"Arcade","owner_user_id":"u_1","owner_handle":"idy","owner_name":"Idy","role":"admin","join_code":"GW-BBBB-BBBB","accept_applies":true,"max_devices":8,"member_count":1,"pending_count":0,"online":true},
  {"id":"gw_c","name":"Friends","owner_user_id":"u_2","owner_handle":"bo","owner_name":"Bo","role":"member","accept_applies":false,"max_devices":4,"member_count":3,"pending_count":0,"online":true}],
 "invites":[{"gateway_id":"gw_d","gateway_name":"Party","owner_user_id":"u_3","owner_handle":"cy","owner_name":"Cy","invited_by_handle":"cy","online":false}],
 "applications":[{"gateway_id":"gw_e","gateway_name":"Den","owner_user_id":"u_4","owner_handle":"di","owner_name":"Di"}]}
"""#

@MainActor
func waitUntil(_ timeout: Double = 5, _ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("timed out waiting")
            return
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

/// An app signed in to a fake gizlet.io, whose LAN page talks to `daemon`.
@MainActor
func makeApp(_ dir: URL, daemon: FakeLanDaemon, gateways: @escaping @Sendable () -> String = { gatewaysJSON },
             site: @escaping PublishSiteProtocol.Handler = { _ in (404, #"{"error":{"code":"not_found","message":"no"}}"#) }) -> (AppModel, String) {
    let host = "lan\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(10)).test"
    setenv("GIZLET_MIRROR", "https://\(host)", 1)
    let app = AppModel(root: DataRoot(url: dir), tokens: MemoryTokenStore("tok-1"))
    unsetenv("GIZLET_MIRROR")
    app.publishModel.session = PublishSiteProtocol.serve(host) { request in
        switch (request.method, request.path) {
        case ("GET", "/api/v1/me"): return (200, #"{"user":{"id":"u_1","name":"Idy","handle":"idy"}}"#)
        case ("GET", "/api/v1/me/gateways"): return (200, gateways())
        case ("GET", "/api/v1/gateways/gw_a/members"):
            return (200, #"{"gateway_id":"gw_a","rev":1,"members":[{"user_id":"u_1","handle":"idy","name":"Idy","role":"admin","status":"active"},{"user_id":"u_9","handle":"eve","name":"Eve","role":"member","status":"pending_admin"}]}"#)
        default: return site(request)
        }
    }
    let lan = app.lanModel!
    lan.control = LanControl(socketPath: daemon.socketPath)
    lan.readRegistration = { .enabled }
    lan.registerService = {}
    lan.unregisterService = {}
    lan.interfaceAddresses = { ["127.0.0.1", "192.168.1.20"] }
    lan.portFree = { _, _ in true }
    lan.computerName = { "Test Mac" }
    lan.fetchStatus = { port in
        LanHostStatus(gatewayID: "gw", net: port - 7779, peers: [LanPeer(userID: "u_1", handle: "idy", hostname: "r36s", ipv4: "10.199.\(port - 7779).2", client: "handheld", lanKey: "key-\(port)")])
    }
    app.publishModel.start()
    lan.accountDidChange()
    return (app, host)
}

func tempDir(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-lan-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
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
        let dir = try tempDir("init")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = AppModel(root: DataRoot(url: dir), tokens: MemoryTokenStore())
        #expect(!app.lanModel.daemonReachable)
        #expect(app.lanModel.hosts.isEmpty)
        #expect(app.lanModel.gateways.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: app.root.device.appendingPathComponent("lan-nets.json").path))
    }

    @MainActor
    @Test("reads the account's LANs, invites, requests and who asks to join")
    func readsTheList() async throws {
        let dir = try tempDir("list")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!

        await lan.reloadList()
        #expect(lan.listLoaded)
        #expect(lan.ownedGateways.map(\.id) == ["gw_a", "gw_b"])
        #expect(lan.joinedGateways.map(\.id) == ["gw_c"])
        #expect(lan.invites.map(\.gatewayID) == ["gw_d"])
        #expect(lan.applications.map(\.gatewayID) == ["gw_e"])
        #expect(lan.waitingApplicants.map(\.member.handle) == ["eve"])
        #expect(lan.isHostedElsewhere(try #require(lan.gateway("gw_b"))))
        #expect(!lan.isHostedElsewhere(try #require(lan.gateway("gw_a"))))
    }

    @MainActor
    @Test("hosts each LAN on its own subnet, asks before taking one over, and stops them all on sign-out")
    func hostsSeveralLANs() async throws {
        let dir = try tempDir("host")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, host) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        // Something else on this computer already uses 10.199.1.0/24.
        lan.interfaceAddresses = { ["127.0.0.1", "10.199.1.1"] }

        await lan.reloadList()
        await lan.refreshDaemon()
        #expect(lan.daemonReachable)

        let club = try #require(lan.gateway("gw_a"))
        lan.setHosting(club, on: true)
        #expect(lan.isOn("gw_a"))
        try await waitUntil { lan.switching.isEmpty }
        let start = try #require(daemon.requests("host_start").first)
        #expect(start["gateway_id"] as? String == "gw_a")
        #expect(start["net"] as? Int == 2)
        #expect(start["token"] as? String == "tok-1")
        #expect(start["api_base"] as? String == "https://\(host)")
        #expect(start["hostname"] as? String == "Test Mac")
        #expect(start["takeover"] as? Bool == false)
        #expect(LanNetStore(device: app.root.device).load() == ["gw_a": 2])
        #expect(lan.storedNet("gw_a") == 2)

        daemon.set("gw_a", state: "running")
        await lan.refreshDaemon()
        #expect(lan.isOn("gw_a"))
        #expect(lan.hostingCount == 1)
        #expect(lan.devicesOnline == 1)
        let page = try #require(lan.statusPageURL("gw_a"))
        #expect(page.host == "127.0.0.1" && page.port == 7781)
        #expect(page.query?.contains("lang=") == true && page.query?.contains("theme=") == true)

        // Arcade is hosted on another computer: the page asks first, and only then takes it over.
        let arcade = try #require(lan.gateway("gw_b"))
        lan.setHosting(arcade, on: true)
        #expect(lan.takeover?.id == "gw_b")
        #expect(daemon.requests("host_start").count == 1)
        lan.confirmTakeover()
        #expect(lan.takeover == nil)
        try await waitUntil { lan.switching.isEmpty }
        let second = try #require(daemon.requests("host_start").last)
        #expect(second["gateway_id"] as? String == "gw_b")
        #expect(second["net"] as? Int == 3)
        #expect(second["takeover"] as? Bool == true)
        #expect(daemon.live == ["gw_a", "gw_b"])

        // Turning one off stops only it.
        lan.setHosting(club, on: false)
        #expect(!lan.isOn("gw_a"))
        try await waitUntil { lan.switching.isEmpty }
        #expect(daemon.live == ["gw_b"])
        await lan.refreshDaemon()
        #expect(!lan.isOn("gw_a") && lan.isOn("gw_b"))

        // Turned on again, Club keeps its subnet.
        lan.setHosting(club, on: true)
        try await waitUntil { lan.switching.isEmpty }
        #expect(daemon.requests("host_start").last?["net"] as? Int == 2)

        // One connection carried it all; signing out stops everything this computer hosts.
        #expect(daemon.connections == 1)
        app.publishModel.signOut()
        try await waitUntil { daemon.live.isEmpty }
        #expect(Set(daemon.requests("host_stop").compactMap { $0["gateway_id"] as? String }) == ["gw_a", "gw_b"])
        #expect(lan.gateways.isEmpty)
    }

    @MainActor
    @Test("a host that finds the LAN hosted elsewhere asks to take it over, and keeps its subnet")
    func conflictAsksToTakeOver() async throws {
        let dir = try tempDir("conflict")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        await lan.reloadList()
        await lan.refreshDaemon()

        let club = try #require(lan.gateway("gw_a"))
        lan.setHosting(club, on: true)
        try await waitUntil { lan.switching.isEmpty }
        daemon.set("gw_a", state: "failed", code: "host_conflict")
        await lan.refreshDaemon()
        #expect(lan.takeover?.id == "gw_a")
        #expect(!lan.isOn("gw_a"))
        #expect(lan.problem("gw_a")?.text == app.l.lanFailConflict)

        lan.confirmTakeover()
        try await waitUntil { lan.switching.isEmpty }
        let retry = try #require(daemon.requests("host_start").last)
        #expect(retry["takeover"] as? Bool == true)
        #expect(retry["net"] as? Int == daemon.requests("host_start").first?["net"] as? Int)

        // Taken over from yet another computer later: the row says so, and nothing asks.
        daemon.set("gw_a", state: "ended", code: "taken_over")
        await lan.refreshDaemon()
        #expect(lan.takeover == nil)
        #expect(lan.problem("gw_a")?.text == app.l.lanEndedTakenOver)
        #expect(lan.problem("gw_a")?.ended == true)
    }

    @MainActor
    @Test("taking over goes ahead though the alert cleared the LAN before its button acted")
    func takeoverConfirmedFromTheAlert() async throws {
        let dir = try tempDir("alert")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        await lan.reloadList()
        await lan.refreshDaemon()

        let arcade = try #require(lan.gateway("gw_b"))
        lan.setHosting(arcade, on: true)
        let shown = try #require(lan.takeover)
        // What SwiftUI does: the binding goes false first, then the button runs with the alert's LAN.
        lan.takeover = nil
        lan.confirmTakeover(shown)
        try await waitUntil { lan.switching.isEmpty }
        let start = try #require(daemon.requests("host_start").first)
        #expect(start["gateway_id"] as? String == "gw_b")
        #expect(start["takeover"] as? Bool == true)
    }

    @MainActor
    @Test("LANs switched on at the same moment get subnets of their own")
    func concurrentStartsGetTheirOwnSubnets() async throws {
        let dir = try tempDir("together")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        // A slow look at the computer, so both starts probe before either keeps its number.
        lan.interfaceAddresses = {
            Thread.sleep(forTimeInterval: 0.3)
            return ["127.0.0.1"]
        }
        await lan.reloadList()
        await lan.refreshDaemon()

        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        lan.confirmTakeover(try #require(lan.gateway("gw_b")))
        try await waitUntil { lan.switching.isEmpty }
        let nets = daemon.requests("host_start").compactMap { $0["net"] as? Int }
        #expect(nets.count == 2)
        #expect(Set(nets).count == 2)
        #expect(Set(LanNetStore(device: app.root.device).load().values) == Set(nets))
    }

    @MainActor
    @Test("a change waits out a list read already on its way and shows what it did")
    func aChangeIsNotUndoneByAnOlderRead() async throws {
        let dir = try tempDir("reread")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let reads = Counter()
        let hold = DispatchSemaphore(value: 0)
        let (app, _) = makeApp(dir, daemon: daemon, gateways: {
            // The first read is slow and from before the reset; later ones see the new code.
            if reads.next() == 1 {
                _ = hold.wait(timeout: .now() + 10)
                return gatewaysJSON
            }
            return gatewaysJSON.replacingOccurrences(of: "GW-AAAA-AAAA", with: "GW-NEWW-CODE")
        }) { request in
            request.method == "PATCH" ? (200, #"{"id":"gw_a","name":"Club","role":"admin","join_code":"GW-NEWW-CODE"}"#) : (404, #"{"error":{"code":"not_found","message":"no"}}"#)
        }
        let lan = app.lanModel!

        let poll = Task { await lan.reloadList() }
        try await Task.sleep(nanoseconds: 150_000_000)
        let reset = Task { await lan.resetJoinCode("gw_a") }
        try await Task.sleep(nanoseconds: 150_000_000)
        hold.signal()
        await poll.value
        await reset.value
        #expect(lan.gateway("gw_a")?.joinCode == "GW-NEWW-CODE")
        #expect(reads.value >= 2)
    }

    @MainActor
    @Test("a start still on its way when signing out never reaches the daemon")
    func signingOutDropsAStartOnItsWay() async throws {
        let dir = try tempDir("pending")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        await lan.reloadList()
        await lan.refreshDaemon()
        let naming = DispatchSemaphore(value: 0)
        lan.computerName = {
            _ = naming.wait(timeout: .now() + 10)
            return "Test Mac"
        }

        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        try await Task.sleep(nanoseconds: 100_000_000)
        app.publishModel.signOut()
        naming.signal()
        try await waitUntil { lan.switching.isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(daemon.requests("host_start").isEmpty)
        #expect(daemon.live.isEmpty)
        #expect(lan.hosts.isEmpty)
    }

    @MainActor
    @Test("a start the daemon answers after signing out is stopped at once")
    func signingOutStopsAStartAnsweredLate() async throws {
        let dir = try tempDir("late")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        await lan.reloadList()
        await lan.refreshDaemon()
        let gate = DispatchSemaphore(value: 0)
        daemon.holdStarts = gate

        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        let arrived = await Task.detached { daemon.startArrived.wait(timeout: .now() + 5) == .success }.value
        #expect(arrived)
        app.publishModel.signOut()
        daemon.holdStarts = nil
        gate.signal()
        try await waitUntil { lan.switching.isEmpty && daemon.live.isEmpty }
        let stops = daemon.requests("host_stop").map { $0["gateway_id"] as? String }
        #expect(!stops.isEmpty && stops.allSatisfy { $0 == "gw_a" })
        #expect(lan.hosts["gw_a"] == nil)
    }

    @MainActor
    @Test("quitting waits for hosted LANs no longer than its deadline, whatever the daemon does")
    func quittingKeepsItsDeadline() async throws {
        let dir = try tempDir("quit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        await lan.reloadList()
        await lan.refreshDaemon()
        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        try await waitUntil { lan.switching.isEmpty }
        lan.setHosting(try #require(lan.gateway("gw_b")), on: true)
        #expect(lan.takeover?.id == "gw_b")
        lan.confirmTakeover()
        try await waitUntil { lan.switching.isEmpty }
        #expect(lan.isHostingAny)

        // The daemon takes the stops and never answers them.
        let gate = DispatchSemaphore(value: 0)
        daemon.holdStops = gate
        let started = Date()
        await lan.stopAllHosting(waitingUpTo: 1)
        #expect(Date().timeIntervalSince(started) < 2.5)
        daemon.holdStops = nil
        gate.signal()
        gate.signal()

        // Answered, the stops go through.
        try await waitUntil(10) { daemon.live.isEmpty }
    }

    @MainActor
    @Test("a daemon too busy to answer keeps the LANs hosted here, and signing out still stops them")
    func signingOutAfterAPollTimedOut() async throws {
        let dir = try tempDir("timeout")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        lan.control.timeouts.hosts = 1
        lan.control.timeouts.stop = 1
        await lan.reloadList()
        await lan.refreshDaemon()
        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        try await waitUntil { lan.switching.isEmpty }
        daemon.set("gw_a", state: "running")
        await lan.refreshDaemon()
        #expect(lan.isOn("gw_a"))

        let gate = DispatchSemaphore(value: 0)
        daemon.holdHosts = gate
        await lan.refreshDaemon()
        #expect(lan.daemonReachable)
        #expect(lan.isOn("gw_a"))
        #expect(lan.hosts["gw_a"]?.isRunning == true)

        app.publishModel.signOut()
        daemon.holdHosts = nil
        gate.signal()
        try await waitUntil(10) { daemon.live.isEmpty }
        #expect(daemon.live.isEmpty)
    }

    @MainActor
    @Test("a refusal meant for an earlier account does not sign out the next one")
    func staleRefusalKeepsTheNextAccount() async throws {
        let dir = try tempDir("stale")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let creating = DispatchSemaphore(value: 0)
        let (app, _) = makeApp(dir, daemon: daemon) { request in
            switch (request.method, request.path) {
            case ("POST", "/api/v1/gateways"):
                _ = creating.wait(timeout: .now() + 10)
                return (401, #"{"error":{"code":"unauthorized","message":"sign in first"}}"#)
            case ("POST", "/api/v1/auth/device/code"):
                return (200, #"{"device_code": "dc", "user_code": "WDJB-MJHT", "verification_uri": "https://gizlet.io/device", "verification_uri_complete": "https://gizlet.io/device?user_code=WDJB-MJHT", "expires_in": 600, "interval": 1}"#)
            case ("POST", "/api/v1/auth/device/token"):
                return (200, #"{"access_token": "tok-2", "token_type": "Bearer"}"#)
            default:
                return (404, #"{"error":{"code":"not_found","message":"no"}}"#)
            }
        }
        let publish = app.publishModel!
        publish.openInBrowser = { _ in }
        let lan = app.lanModel!

        let created = Task { await lan.createLAN(named: "Club") }
        try await Task.sleep(nanoseconds: 100_000_000)
        publish.signOut()
        publish.signIn()
        try await waitUntil(10) { publish.sessionToken == "tok-2" && publish.isSignedIn }
        creating.signal()
        #expect(await created.value == nil)
        #expect(publish.sessionToken == "tok-2")
        #expect(publish.isSignedIn)
        #expect(lan.note == nil)
    }

    @MainActor
    @Test("restarts a background service older than 0.3.0 before hosting, and never sends it host_start")
    func restartsAnOutdatedDaemon() async throws {
        let dir = try tempDir("outdated")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        daemon.version = "0.1.0"
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        await lan.reloadList()

        await lan.refreshDaemon()
        #expect(lan.daemonOutdated)
        #expect(!lan.daemonReachable)
        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        try await waitUntil { lan.switching.isEmpty }
        #expect(daemon.requests("host_start").isEmpty)
        #expect(lan.rowProblems["gw_a"] == app.l.lanServiceOutdated)

        // On the page, it restarts the service with the Launcher's copy.
        let calls = Calls()
        lan.unregisterService = { calls.add("unregister") }
        lan.registerService = {
            calls.add("register")
            daemon.version = "0.3.0"
        }
        app.section = .lan
        await lan.refreshDaemon()
        try await waitUntil(8) { lan.daemonReachable && !lan.serviceBusy }
        #expect(calls.all == ["unregister", "register"])
        #expect(!lan.daemonOutdated)
    }

    @MainActor
    @Test("restarts a 0.2.x background service that already supports hosts before hosting")
    func restartsAnOutdated02Daemon() async throws {
        let dir = try tempDir("outdated-02")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        daemon.version = "0.2.0"
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        await lan.reloadList()

        await lan.refreshDaemon()
        #expect(lan.daemonOutdated)
        #expect(!lan.daemonReachable)
        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        try await waitUntil { lan.switching.isEmpty }
        #expect(daemon.requests("host_start").isEmpty)
        #expect(lan.rowProblems["gw_a"] == app.l.lanServiceOutdated)

        let calls = Calls()
        lan.unregisterService = { calls.add("unregister") }
        lan.registerService = {
            calls.add("register")
            daemon.version = "0.3.0"
        }
        app.section = .lan
        await lan.refreshDaemon()
        try await waitUntil(8) { lan.daemonReachable && !lan.serviceBusy }
        #expect(calls.all == ["unregister", "register"])
        #expect(!lan.daemonOutdated)
    }

    @MainActor
    @Test("reuses a LAN's subnet while it is free and moves it when it is not")
    func allocatesSubnets() async throws {
        let dir = try tempDir("nets")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        try LanNetStore(device: app.root.device).save(["gw_x": 1, "gw_a": 4])
        lan.pageOpened()

        #expect(try await lan.allocateNet(for: "gw_a") == 4)
        // Another program took UDP 51824: the LAN moves to the smallest free subnet.
        lan.portFree = { port, _ in port != 51824 }
        #expect(try await lan.allocateNet(for: "gw_a") == 2)
        #expect(LanNetStore(device: app.root.device).load() == ["gw_x": 1, "gw_a": 2])
        // A new LAN skips the ones stored, an interface's subnet and the ones asked to avoid.
        lan.portFree = { _, _ in true }
        lan.interfaceAddresses = { ["10.199.3.9"] }
        #expect(try await lan.allocateNet(for: "gw_new", avoiding: [5]) == 4)
        lan.portFree = { _, _ in false }
        await #expect(throws: (any Error).self) { _ = try await lan.allocateNet(for: "gw_full") }
    }

    @MainActor
    @Test("asks to join with a join code and says what came of it")
    func requestsToJoin() async throws {
        let dir = try tempDir("join")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, host) = makeApp(dir, daemon: daemon) { request in
            guard request.method == "POST", request.path == "/api/v1/gateways/apply" else { return (404, #"{"error":{"code":"not_found","message":"no"}}"#) }
            let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: String] ?? [:]
            switch body["join_code"] {
            case "GW-GOOD-CODE": return (201, #"{"gateway_id":"gw_z","gateway_name":"Zone","status":"pending_admin"}"#)
            case "GW-OPEN-CODE": return (200, #"{"gateway_id":"gw_y","gateway_name":"Yard","status":"active"}"#)
            case "GW-SHUT-CODE": return (403, #"{"error":{"code":"applies_closed","message":"closed"}}"#)
            default: return (404, #"{"error":{"code":"not_found","message":"no such join code"}}"#)
            }
        }
        let lan = app.lanModel!

        #expect(await lan.requestToJoin(code: "  GW-GOOD-CODE "))
        #expect(lan.note?.kind == .success && lan.note?.text == app.l.lanApplied("Zone"))
        #expect(await lan.requestToJoin(code: "GW-OPEN-CODE"))
        #expect(lan.note?.text == app.l.lanJoined("Yard"))
        #expect(!(await lan.requestToJoin(code: "GW-SHUT-CODE")))
        #expect(lan.note?.text == app.l.lanErrAppliesClosed)
        #expect(!(await lan.requestToJoin(code: "GW-NOPE-NOPE")))
        #expect(lan.note?.kind == .failure && lan.note?.text == app.l.lanErrJoinNotFound)
        let sent = PublishSiteProtocol.requests(to: host).filter { $0.path == "/api/v1/gateways/apply" }
        #expect(sent.first?.headers["Authorization"] == "Bearer tok-1")
    }

    @MainActor
    @Test("manages members with the same calls the website makes")
    func managesMembers() async throws {
        let dir = try tempDir("members")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, host) = makeApp(dir, daemon: daemon) { request in
            switch (request.method, request.path) {
            case ("POST", "/api/v1/gateways/gw_a/invite"):
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: String] ?? [:]
                return body["handle"] == "nobody" ? (404, #"{"error":{"code":"user_not_found","message":"no"}}"#) : (201, #"{"ok":true}"#)
            case ("POST", "/api/v1/gateways/gw_a/members/u_9/approve"): return (200, #"{"ok":true}"#)
            case ("DELETE", "/api/v1/gateways/gw_c/members/u_1"): return (200, #"{"action":"removed","rev":4}"#)
            case ("PATCH", "/api/v1/gateways/gw_a"): return (200, #"{"id":"gw_a","name":"Club 2","role":"admin","max_devices":12}"#)
            case ("POST", "/api/v1/gateways"): return (201, #"{"id":"gw_n","name":"New","role":"admin"}"#)
            case ("DELETE", "/api/v1/gateways/gw_b"): return (204, "")
            default: return (404, #"{"error":{"code":"not_found","message":"no"}}"#)
            }
        }
        let lan = app.lanModel!
        try await waitUntil { app.publishModel.accountInfo?.id == "u_1" }
        await lan.reloadList()

        let club = try #require(lan.gateway("gw_a"))
        lan.openMembers(club)
        try await waitUntil { lan.membersLoaded }
        #expect(lan.members.map(\.userID) == ["u_1", "u_9"])
        #expect(await lan.invite(handle: "@bo", to: "gw_a") == nil)
        #expect(await lan.invite(handle: "nobody", to: "gw_a") == app.l.lanErrUserNotFound)
        await lan.approve(try #require(lan.members.last), in: "gw_a")
        #expect(await lan.saveSettings(club, name: "Club 2", maxDevices: 12) == nil)
        #expect(await lan.saveSettings(club, name: "Club", maxDevices: 300) == app.l.lanBadMaxDevices)
        #expect(await lan.createLAN(named: "  New ") == nil)
        #expect(await lan.createLAN(named: "   ") == app.l.lanBadName)
        await lan.leave(try #require(lan.gateway("gw_c")))
        try LanNetStore(device: app.root.device).save(["gw_b": 3])
        await lan.deleteLAN(try #require(lan.gateway("gw_b")))
        #expect(LanNetStore(device: app.root.device).load().isEmpty)

        let seen = PublishSiteProtocol.requests(to: host).map { "\($0.method) \($0.path)" }
        #expect(seen.contains("POST /api/v1/gateways/gw_a/invite"))
        #expect(seen.contains("POST /api/v1/gateways/gw_a/members/u_9/approve"))
        #expect(seen.contains("PATCH /api/v1/gateways/gw_a"))
        #expect(seen.contains("POST /api/v1/gateways"))
        #expect(seen.contains("DELETE /api/v1/gateways/gw_c/members/u_1"))
        #expect(seen.contains("DELETE /api/v1/gateways/gw_b"))
        // Leaving names the status the page showed, for gizlet.io to check with the removal.
        let left = try #require(PublishSiteProtocol.requests(to: host).first { $0.method == "DELETE" && $0.path == "/api/v1/gateways/gw_c/members/u_1" })
        #expect(left.url?.query == "status=active")
        let invite = try #require(PublishSiteProtocol.requests(to: host).first { $0.path == "/api/v1/gateways/gw_a/invite" })
        #expect((try JSONSerialization.jsonObject(with: invite.body) as? [String: String]) == ["handle": "bo"])
        let patch = try #require(PublishSiteProtocol.requests(to: host).first { $0.method == "PATCH" })
        let change = try #require(try JSONSerialization.jsonObject(with: patch.body) as? [String: Any])
        #expect(change.count == 2 && change["name"] as? String == "Club 2" && change["max_devices"] as? Int == 12)
    }

    @MainActor
    @Test("a removal that changed meanwhile removes nobody and shows it as it is now")
    func removalThatChangedMeanwhile() async throws {
        let dir = try tempDir("changed")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        // Eve was approved on the website after the sheet read her request: gizlet.io, given the status
        // the row shows, rejects nobody.
        let (app, host) = makeApp(dir, daemon: daemon) { request in
            switch (request.method, request.path) {
            case ("DELETE", "/api/v1/gateways/gw_a/members/u_9"):
                return (409, #"{"error":{"code":"status_changed","message":"this membership is active now; nothing was removed","status":"active"}}"#)
            default: return (404, #"{"error":{"code":"not_found","message":"no"}}"#)
            }
        }
        let lan = app.lanModel!
        try await waitUntil { app.publishModel.accountInfo?.id == "u_1" }
        await lan.reloadList()
        lan.openMembers(try #require(lan.gateway("gw_a")))
        try await waitUntil { lan.membersLoaded }
        let eve = try #require(lan.members.first { $0.userID == "u_9" })
        let readsBefore = PublishSiteProtocol.requests(to: host).filter { $0.path == "/api/v1/gateways/gw_a/members" }.count

        await lan.remove(eve, from: "gw_a")

        #expect(lan.note?.text == app.l.lanErrChanged)
        let removal = try #require(PublishSiteProtocol.requests(to: host).first { $0.method == "DELETE" })
        #expect(removal.url?.query == "status=pending_admin")
        // The list and the sheet read the members again, to show her as she is now.
        #expect(PublishSiteProtocol.requests(to: host).filter { $0.path == "/api/v1/gateways/gw_a/members" }.count > readsBefore)
    }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ call: String) { lock.withLock { list.append(call) } }
    var all: [String] { lock.withLock { list } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}
