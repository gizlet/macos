import Darwin
import Foundation
import GizletCore
import Testing

/// A scripted `gizlet-lan serve`: answers each request line with `answer`, keeps every
/// connection open until the client closes it, and counts connections.
private final class ScriptedDaemon: @unchecked Sendable {
    let dir: URL
    let socketPath: String
    private let listenFd: Int32
    private let lock = NSLock()
    private var lines: [[String: Any]] = []
    private var accepted = 0
    private var open: [Int32] = []
    private let answer: @Sendable ([String: Any]) -> String

    init(answer: @escaping @Sendable ([String: Any]) -> String) throws {
        self.answer = answer
        dir = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent("gl-\(UUID().uuidString.prefix(8))", isDirectory: true)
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
                self.lock.withLock {
                    self.accepted += 1
                    self.open.append(conn)
                }
                Thread.detachNewThread { self.serve(conn) }
            }
        }
    }

    private func serve(_ conn: Int32) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.subdata(in: pending.startIndex..<newline)
                pending.removeSubrange(pending.startIndex...newline)
                let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
                lock.withLock { lines.append(request) }
                let reply = answer(request) + "\n"
                _ = reply.utf8CString.withUnsafeBufferPointer { Darwin.write(conn, $0.baseAddress, $0.count - 1) }
            }
            let n = Darwin.read(conn, &buffer, buffer.count)
            if n <= 0 { break }
            pending.append(contentsOf: buffer[0..<n])
        }
        Darwin.close(conn)
    }

    var requests: [[String: Any]] { lock.withLock { lines } }
    var connections: Int { lock.withLock { accepted } }

    /// Drops every open connection, as a daemon restart would.
    func dropConnections() {
        let fds = lock.withLock { () -> [Int32] in
            defer { open = [] }
            return open
        }
        for fd in fds { Darwin.shutdown(fd, SHUT_RDWR) }
    }

    func stop() {
        Darwin.close(listenFd)
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("LanClient")
struct LanClientTests {
    @Test("decodes GizletAccount id alongside existing fields")
    func accountDecodesOptionalID() throws {
        let withID = Data(#"{"user":{"id":"u_42","name":"Alice","handle":"alice"}}"#.utf8)
        let a = try JSONDecoder().decode(GizletAccount.self, from: withID)
        #expect(a.id == "u_42")
        #expect(a.handle == "alice")

        let withoutID = Data(#"{"user":{"name":"Bob","handle":"bob"}}"#.utf8)
        let b = try JSONDecoder().decode(GizletAccount.self, from: withoutID)
        #expect(b.id == nil)
        #expect(b.name == "Bob")
    }

    @Test("reads the daemon's host entries and the port a port_in_use failure names")
    func decodesHostEntries() throws {
        let json = #"""
        {"ok":true,"hosts":[
          {"gateway_id":"gw_a","net":2,"subnet":"10.199.2.0/24","ipv4":"10.199.2.1","udp_port":51822,"status_port":7781,"state":"running","endpoint_id":"ep1","pid":42},
          {"gateway_id":"gw_b","net":3,"subnet":"10.199.3.0/24","ipv4":"10.199.3.1","udp_port":51823,"status_port":7782,"state":"failed","code":"port_in_use","message":"127.0.0.1:7782 is used by another program"},
          {"gateway_id":"gw_c","net":4,"subnet":"10.199.4.0/24","ipv4":"10.199.4.1","udp_port":51824,"status_port":7783,"state":"failed","code":"port_in_use","message":"UDP 51824: Address already in use (os error 48)"},
          {"gateway_id":"gw_d","net":5,"state":"ended","code":"taken_over"}
        ]}
        """#
        struct Answer: Decodable { var hosts: [LanHost] }
        let hosts = try JSONDecoder().decode(Answer.self, from: Data(json.utf8)).hosts
        #expect(hosts.map(\.gatewayID) == ["gw_a", "gw_b", "gw_c", "gw_d"])
        #expect(hosts[0].isRunning && hosts[0].isLive && hosts[0].statusPort == 7781 && hosts[0].pid == 42)
        #expect(hosts[1].isFinished && hosts[1].busyPort == 7782)
        #expect(hosts[2].busyPort == 51824)
        #expect(hosts[3].subnet == "10.199.5.0/24" && hosts[3].ipv4 == "10.199.5.1" && hosts[3].udpPort == 51825 && hosts[3].statusPort == 7784)
        #expect(hosts[3].state == "ended" && !hosts[3].isLive)
    }

    @Test("reads a status page and maps the owner's handhelds to their addresses")
    func decodesStatusPage() throws {
        let json = #"""
        {"version":"0.2.0","state":"running","gateway_id":"gw_a","gateway_name":"Club","hostname":"Desk","net":2,"subnet":"10.199.2.0/24",
         "ipv4":"10.199.2.1","udp_port":51822,"status_port":7781,"endpoint_id":"ep","mtu":1150,"max_devices":8,"rev":3,"shared":false,
         "tx_bps":10,"rx_bps":20,"broadcast_pps":0,"reachability":{"direct":true},
         "peers":[{"user_id":"u_1","handle":"idy","hostname":"r36s","ipv4":"10.199.2.2","client":"handheld","role":"member","lan_key":"key-1","path":"direct","rtt_ms":12,"tx_bps":1,"rx_bps":2},
                  {"handle":"friend","hostname":"rg35xx","ipv4":"10.199.2.3","client":"handheld","role":"member"}]}
        """#
        let status = try JSONDecoder().decode(LanHostStatus.self, from: Data(json.utf8))
        #expect(status.gatewayName == "Club" && status.net == 2 && status.maxDevices == 8)
        #expect(status.peers.count == 2)
        #expect(status.peers[0].rttMs == 12 && status.peers[1].userID == nil)
        #expect(status.peerAddressesByLanKey == ["key-1": "10.199.2.2"])
    }

    @Test("sends every request over one connection and reports the daemon's refusals with their code")
    func controlKeepsOneConnection() async throws {
        let daemon = try ScriptedDaemon { request in
            switch request["op"] as? String {
            case "status": return #"{"ok":true,"version":"0.2.0","mode":"idle","state":"idle","peers":[]}"#
            case "hosts": return #"{"ok":true,"hosts":[{"gateway_id":"gw_a","net":2,"state":"running","status_port":7781}]}"#
            case "host_start":
                if request["net"] as? Int == 9 { return #"{"ok":false,"error":"10.199.9.0/24 is in use","code":"net_in_use"}"# }
                return #"{"ok":true,"host":{"gateway_id":"gw_b","net":3,"subnet":"10.199.3.0/24","ipv4":"10.199.3.1","udp_port":51823,"status_port":7782,"state":"starting"}}"#
            case "host_stop": return #"{"ok":true,"stopped":true}"#
            default: return #"{"ok":false,"error":"unknown op"}"#
            }
        }
        defer { daemon.stop() }
        let control = LanControl(socketPath: daemon.socketPath)

        #expect(try await control.version() == "0.2.0")
        let (hosts, connection) = try await control.hosts()
        #expect(hosts.map(\.gatewayID) == ["gw_a"])
        let started = try await control.hostStart(LanHostStart(gatewayID: "gw_b", net: 3, token: "secret", apiBase: "https://gizlet.io", hostname: "Desk", takeover: true))
        #expect(started.state == "starting" && started.net == 3)
        await #expect(throws: LanClientError.refused(code: "net_in_use", message: "10.199.9.0/24 is in use")) {
            _ = try await control.hostStart(LanHostStart(gatewayID: "gw_c", net: 9, token: "secret", apiBase: "https://gizlet.io", hostname: nil, takeover: false))
        }
        #expect(try await control.hostStop(gatewayID: "gw_b"))
        #expect(daemon.connections == 1)

        let start = try #require(daemon.requests.first { $0["op"] as? String == "host_start" })
        #expect(start["gateway_id"] as? String == "gw_b")
        #expect(start["net"] as? Int == 3)
        #expect(start["token"] as? String == "secret")
        #expect(start["api_base"] as? String == "https://gizlet.io")
        #expect(start["hostname"] as? String == "Desk")
        #expect(start["takeover"] as? Bool == true)
        #expect(daemon.requests.last { $0["op"] as? String == "host_start" }?["hostname"] == nil)

        // The daemon restarted: the next request fails, and the one after connects again.
        daemon.dropConnections()
        try await Task.sleep(nanoseconds: 50_000_000)
        await #expect(throws: LanClientError.self) { _ = try await control.hosts() }
        let (_, again) = try await control.hosts()
        #expect(again == connection + 1)
        #expect(daemon.connections == 2)
    }

    @Test("says the daemon is unavailable when nothing listens")
    func controlWithoutDaemon() async {
        let control = LanControl(socketPath: "/tmp/gizlet-lan-missing-\(UUID().uuidString.prefix(6)).sock")
        await #expect(throws: LanClientError.self) { _ = try await control.hosts() }
    }

    @Test("knows which daemons are too old to host")
    func outdatedDaemons() {
        #expect(LanControl.isOutdated(nil))
        #expect(LanControl.isOutdated(""))
        #expect(LanControl.isOutdated("0.1.0"))
        #expect(LanControl.isOutdated("0.2.0"))
        #expect(LanControl.isOutdated("0.2.1"))
        #expect(LanControl.isOutdated("0.3.0"))
        #expect(LanControl.isOutdated("0.3.1"))
        #expect(LanControl.isOutdated("0.3.2"))
        #expect(!LanControl.isOutdated("0.3.3"))
        #expect(!LanControl.isOutdated("0.3.4-beta.1"))
        #expect(!LanControl.isOutdated("0.10.0"))
        #expect(!LanControl.isOutdated("1.0"))
    }

    @Test("gives each n its subnet and ports, and picks the smallest free one")
    func subnetNumbers() {
        #expect(LanNets.subnet(1) == "10.199.1.0/24")
        #expect(LanNets.address(7) == "10.199.7.1")
        #expect(LanNets.udpPort(1) == 51821 && LanNets.statusPort(1) == 7780)
        #expect(LanNets.udpPort(255) == 52075 && LanNets.statusPort(255) == 8034)
        #expect(LanNets.net(containing: "10.199.0.2") == 0)
        #expect(LanNets.net(containing: "10.199.42.9") == 42)
        #expect(LanNets.net(containing: "10.198.1.1") == nil)
        #expect(LanNets.net(containing: "192.168.1.1") == nil)

        let free = { (_: Int, _: Int32) in true }
        #expect(LanNets.isFree(1, interfaceAddresses: ["192.168.1.5"], portFree: free))
        #expect(!LanNets.isFree(1, interfaceAddresses: ["10.199.1.7"], portFree: free))
        #expect(!LanNets.isFree(0, interfaceAddresses: [], portFree: free))
        #expect(!LanNets.isFree(2, interfaceAddresses: [], portFree: { port, _ in port != 7781 }))
        #expect(!LanNets.isFree(2, interfaceAddresses: [], portFree: { port, type in !(port == 51822 && type == SOCK_DGRAM) }))

        #expect(LanNets.pick(taken: [], usable: { _ in true }) == 1)
        #expect(LanNets.pick(taken: [1, 2], usable: { _ in true }) == 3)
        #expect(LanNets.pick(taken: [1], usable: { $0 != 2 }) == 3)
        #expect(LanNets.pick(taken: Set(1...255), usable: { _ in true }) == nil)
    }

    @Test("finds this computer's addresses and tells a busy port from a free one")
    func systemProbes() throws {
        #expect(LanNets.interfaceAddresses().contains("127.0.0.1"))

        // Hold a TCP listener on 127.0.0.1 and a UDP socket on every address, then ask.
        let tcp = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(tcp) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(tcp, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        try #require(bound == 0)
        #expect(Darwin.listen(tcp, 1) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(tcp, $0, &length) } }
        let tcpPort = Int(UInt16(bigEndian: addr.sin_port))
        #expect(!LanNets.isPortFree(tcpPort, type: SOCK_STREAM))

        let udp = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        defer { Darwin.close(udp) }
        var any = sockaddr_in()
        any.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        any.sin_family = sa_family_t(AF_INET)
        any.sin_addr = in_addr(s_addr: INADDR_ANY)
        let udpBound = withUnsafePointer(to: &any) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(udp, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        try #require(udpBound == 0)
        length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &any) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(udp, $0, &length) } }
        let udpPort = Int(UInt16(bigEndian: any.sin_port))
        #expect(!LanNets.isPortFree(udpPort, type: SOCK_DGRAM))
    }

    @Test("keeps each LAN's n in one JSON file")
    func netStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-lan-nets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LanNetStore(device: dir.appendingPathComponent("device"))
        #expect(store.load().isEmpty)
        try store.save(["gw_a": 1, "gw_b": 2])
        #expect(store.load() == ["gw_a": 1, "gw_b": 2])
        try Data(#"{"gw_a": 1, "gw_bad": 0, "gw_big": 300}"#.utf8).write(to: store.file)
        #expect(store.load() == ["gw_a": 1])
    }

    @Test("reads the account's LANs, invites and requests, and sends only the settings that change")
    func gatewayModels() throws {
        let json = #"""
        {"gateways":[
          {"id":"gw_a","name":"Club","owner_user_id":"u_1","owner_handle":"idy","owner_name":"Idy","role":"admin","status":"active","join_code":"GW-ABCD-EFGH",
           "accept_applies":true,"max_devices":8,"rev":2,"shared":false,"member_count":3,"pending_count":1,"online":true,"host_seen_at":"2026-12-17T01:02:03Z",
           "created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-02T00:00:00Z"},
          {"id":"gw_b","name":"Friends","owner_user_id":"u_2","owner_handle":null,"owner_name":"Bo","role":"member","status":"active","join_code":null,
           "accept_applies":false,"max_devices":4,"rev":1,"shared":false,"member_count":2,"pending_count":0,"online":false,"host_seen_at":null,
           "created_at":"2026-12-01T00:00:00Z","updated_at":"2026-12-02T00:00:00Z"}],
         "invites":[{"gateway_id":"gw_c","gateway_name":"Party","owner_user_id":"u_3","owner_handle":"cy","owner_name":"Cy","invited_by_handle":"cy","invited_by_name":"Cy","online":true,"created_at":"2026-12-03T00:00:00Z"}],
         "applications":[{"gateway_id":"gw_d","gateway_name":"Den","owner_user_id":"u_4","owner_handle":"di","owner_name":"Di","created_at":"2026-12-04T00:00:00Z"}]}
        """#
        let list = try JSONDecoder().decode(LanGatewayList.self, from: Data(json.utf8))
        #expect(list.gateways.map(\.id) == ["gw_a", "gw_b"])
        #expect(list.gateways[0].isOwner && list.gateways[0].joinCode == "GW-ABCD-EFGH" && list.gateways[0].pendingCount == 1 && list.gateways[0].online)
        #expect(!list.gateways[1].isOwner && list.gateways[1].ownerHandle == nil && list.gateways[1].maxDevices == 4)
        #expect(list.invites.first?.invitedByHandle == "cy")
        #expect(list.applications.first?.ownerHandle == "di")

        let members = try JSONDecoder().decode([LanMember].self, from: Data(#"[{"user_id":"u_5","handle":"eve","name":"Eve","role":"member","status":"pending_admin","invited_by":null}]"#.utf8))
        #expect(members.first?.status == "pending_admin")

        let encoded = try JSONEncoder().encode(LanGatewayChange(maxDevices: 12))
        #expect(try JSONSerialization.jsonObject(with: encoded) as? [String: Int] == ["max_devices": 12])
        let reset = try JSONEncoder().encode(LanGatewayChange(acceptApplies: false, resetJoinCode: true))
        let object = try #require(try JSONSerialization.jsonObject(with: reset) as? [String: Bool])
        #expect(object == ["accept_applies": false, "reset_join_code": true])
    }
}
