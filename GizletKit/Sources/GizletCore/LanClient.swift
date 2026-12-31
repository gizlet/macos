import Darwin
import Foundation
import ServiceManagement

/// One LAN this computer hosts, as the `gizlet-lan` daemon lists it: one `gizlet-lan host`
/// process serving `10.199.n.0/24` with the computer at `10.199.n.1`.
public struct LanHost: Codable, Equatable, Sendable, Identifiable {
    public var gatewayID: String
    /// n of the subnet `10.199.n.0/24`.
    public var net: Int
    public var subnet: String
    /// The computer's address on the LAN, `10.199.n.1`.
    public var ipv4: String
    public var udpPort: Int
    /// Port of the LAN's status page on `127.0.0.1`.
    public var statusPort: Int
    /// `starting`, `running`, `stopping`, `failed` or `ended`.
    public var state: String
    /// Why it `failed` (`host_conflict`, `port_in_use`, `tun_failed`, `unauthorized`, `not_found`,
    /// `network`, ...) or `ended` (`taken_over`, `gateway_deleted`, `unauthorized`).
    public var code: String?
    public var message: String?
    public var endpointID: String?
    public var pid: Int?

    public var id: String { gatewayID }

    enum CodingKeys: String, CodingKey {
        case net, subnet, ipv4, state, code, message, pid
        case gatewayID = "gateway_id"
        case udpPort = "udp_port"
        case statusPort = "status_port"
        case endpointID = "endpoint_id"
    }

    public init(gatewayID: String, net: Int, state: String, code: String? = nil, message: String? = nil, endpointID: String? = nil, pid: Int? = nil) {
        self.gatewayID = gatewayID
        self.net = net
        subnet = LanNets.subnet(net)
        ipv4 = LanNets.address(net)
        udpPort = LanNets.udpPort(net)
        statusPort = LanNets.statusPort(net)
        self.state = state
        self.code = code
        self.message = message
        self.endpointID = endpointID
        self.pid = pid
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gatewayID = try c.decode(String.self, forKey: .gatewayID)
        net = try c.decodeIfPresent(Int.self, forKey: .net) ?? 0
        subnet = try c.decodeIfPresent(String.self, forKey: .subnet) ?? LanNets.subnet(net)
        ipv4 = try c.decodeIfPresent(String.self, forKey: .ipv4) ?? LanNets.address(net)
        udpPort = try c.decodeIfPresent(Int.self, forKey: .udpPort) ?? LanNets.udpPort(net)
        statusPort = try c.decodeIfPresent(Int.self, forKey: .statusPort) ?? LanNets.statusPort(net)
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "failed"
        code = try c.decodeIfPresent(String.self, forKey: .code)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        endpointID = try c.decodeIfPresent(String.self, forKey: .endpointID)
        pid = try c.decodeIfPresent(Int.self, forKey: .pid)
    }

    /// Starting, running or stopping: the process is there.
    public var isLive: Bool { state == "starting" || state == "running" || state == "stopping" }
    public var isRunning: Bool { state == "running" }
    public var isFinished: Bool { state == "failed" || state == "ended" }

    /// The port a `port_in_use` failure names (`127.0.0.1:7780 is used…` or `UDP 51821: …`), else the UDP port.
    public var busyPort: Int {
        guard let message else { return udpPort }
        for marker in ["127.0.0.1:", "UDP "] {
            if let range = message.range(of: marker) {
                let digits = message[range.upperBound...].prefix { $0.isNumber }
                if let port = Int(digits) { return port }
            }
        }
        return udpPort
    }
}

/// A device online in a hosted LAN, from the LAN's status page. The computer itself is not one.
public struct LanPeer: Codable, Equatable, Sendable {
    public var userID: String?
    public var handle: String
    public var hostname: String
    public var ipv4: String
    /// `handheld`, `desktop`, ...
    public var client: String
    public var role: String
    /// Set only for the LAN owner's own handhelds: the key Remote Access looks them up by.
    public var lanKey: String?
    public var path: String?
    public var rttMs: Int?
    public var txBps: UInt64
    public var rxBps: UInt64

    enum CodingKeys: String, CodingKey {
        case handle, hostname, ipv4, client, role, path
        case userID = "user_id"
        case lanKey = "lan_key"
        case rttMs = "rtt_ms"
        case txBps = "tx_bps"
        case rxBps = "rx_bps"
    }

    public init(userID: String? = nil, handle: String = "", hostname: String = "", ipv4: String, client: String = "", role: String = "member",
                lanKey: String? = nil, path: String? = nil, rttMs: Int? = nil, txBps: UInt64 = 0, rxBps: UInt64 = 0) {
        self.userID = userID
        self.handle = handle
        self.hostname = hostname
        self.ipv4 = ipv4
        self.client = client
        self.role = role
        self.lanKey = lanKey
        self.path = path
        self.rttMs = rttMs
        self.txBps = txBps
        self.rxBps = rxBps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = try c.decodeIfPresent(String.self, forKey: .userID)
        handle = try c.decodeIfPresent(String.self, forKey: .handle) ?? ""
        hostname = try c.decodeIfPresent(String.self, forKey: .hostname) ?? ""
        ipv4 = try c.decodeIfPresent(String.self, forKey: .ipv4) ?? ""
        client = try c.decodeIfPresent(String.self, forKey: .client) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "member"
        lanKey = try c.decodeIfPresent(String.self, forKey: .lanKey)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        rttMs = try c.decodeIfPresent(Int.self, forKey: .rttMs)
        txBps = try c.decodeIfPresent(UInt64.self, forKey: .txBps) ?? 0
        rxBps = try c.decodeIfPresent(UInt64.self, forKey: .rxBps) ?? 0
    }
}

/// What a hosted LAN's status page (`GET http://127.0.0.1:<status_port>/api/status`) reports.
public struct LanHostStatus: Codable, Equatable, Sendable {
    /// `running` or `ended`.
    public var state: String
    public var ended: String?
    public var gatewayID: String
    public var gatewayName: String
    public var hostname: String
    public var net: Int
    public var subnet: String
    public var ipv4: String
    public var maxDevices: Int
    public var txBps: UInt64
    public var rxBps: UInt64
    public var peers: [LanPeer]

    enum CodingKeys: String, CodingKey {
        case state, ended, hostname, net, subnet, ipv4, peers
        case gatewayID = "gateway_id"
        case gatewayName = "gateway_name"
        case maxDevices = "max_devices"
        case txBps = "tx_bps"
        case rxBps = "rx_bps"
    }

    public init(state: String = "running", ended: String? = nil, gatewayID: String, gatewayName: String = "", hostname: String = "", net: Int,
                maxDevices: Int = 8, txBps: UInt64 = 0, rxBps: UInt64 = 0, peers: [LanPeer] = []) {
        self.state = state
        self.ended = ended
        self.gatewayID = gatewayID
        self.gatewayName = gatewayName
        self.hostname = hostname
        self.net = net
        subnet = LanNets.subnet(net)
        ipv4 = LanNets.address(net)
        self.maxDevices = maxDevices
        self.txBps = txBps
        self.rxBps = rxBps
        self.peers = peers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "running"
        ended = try c.decodeIfPresent(String.self, forKey: .ended)
        gatewayID = try c.decodeIfPresent(String.self, forKey: .gatewayID) ?? ""
        gatewayName = try c.decodeIfPresent(String.self, forKey: .gatewayName) ?? ""
        hostname = try c.decodeIfPresent(String.self, forKey: .hostname) ?? ""
        net = try c.decodeIfPresent(Int.self, forKey: .net) ?? 0
        subnet = try c.decodeIfPresent(String.self, forKey: .subnet) ?? LanNets.subnet(net)
        ipv4 = try c.decodeIfPresent(String.self, forKey: .ipv4) ?? LanNets.address(net)
        maxDevices = try c.decodeIfPresent(Int.self, forKey: .maxDevices) ?? 0
        txBps = try c.decodeIfPresent(UInt64.self, forKey: .txBps) ?? 0
        rxBps = try c.decodeIfPresent(UInt64.self, forKey: .rxBps) ?? 0
        peers = try c.decodeIfPresent([LanPeer].self, forKey: .peers) ?? []
    }

    /// Each of the owner's handhelds online in this LAN: its `lan_key` and its address (`10.199.n.x`), for Remote Access.
    public var peerAddressesByLanKey: [String: String] {
        var result: [String: String] = [:]
        for peer in peers {
            if let key = peer.lanKey, !key.isEmpty, !peer.ipv4.isEmpty {
                result[key] = peer.ipv4
            }
        }
        return result
    }

    /// Reads one LAN's status page. The page answers on `127.0.0.1` only and needs no sign-in.
    public static func fetch(port: Int, session: URLSession = LanHostStatus.session) async throws -> LanHostStatus {
        guard (1...65535).contains(port), let url = URL(string: "http://127.0.0.1:\(port)/api/status") else {
            throw LanClientError.protocolError("bad status page port \(port)")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw LanClientError.protocolError("status page answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try JSONDecoder().decode(LanHostStatus.self, from: data)
    }

    /// No cache, no cookies and no proxy: the status pages are local.
    public static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 5
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
}

public enum LanClientError: Error, Equatable, Sendable, LocalizedError {
    /// The daemon can't be reached: not enabled, not running, or the connection dropped.
    case unavailable(String)
    /// The daemon (or a status page) answered something this version can't read.
    case protocolError(String)
    /// The daemon did not answer in time. The connection, and the hosts it owns, stay.
    case timedOut
    /// The daemon refused the request, with its `code` (`net_in_use`, `already_hosting`, `busy`, `bad_request`, `spawn_failed`).
    case refused(code: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let text), .protocolError(let text): text
        case .refused(_, let message): message
        case .timedOut: "the background service did not answer in time"
        }
    }
}

/// What `host_start` asks the daemon to run.
public struct LanHostStart: Equatable, Sendable {
    public var gatewayID: String
    public var net: Int
    public var token: String
    public var apiBase: String
    public var hostname: String?
    public var takeover: Bool

    public init(gatewayID: String, net: Int, token: String, apiBase: String, hostname: String?, takeover: Bool) {
        self.gatewayID = gatewayID
        self.net = net
        self.token = token
        self.apiBase = apiBase
        self.hostname = hostname
        self.takeover = takeover
    }
}

/// The Launcher's connection to the `gizlet-lan` daemon (`/var/run/gizlet-lan/lan.sock`), speaking
/// line-delimited JSON. A host started over it belongs to it: the daemon stops the host when the
/// connection closes, so it stays open while the Launcher runs, and a Launcher that quits or
/// crashes never leaves a LAN hosted. Requests go one at a time on its own queue.
public final class LanControl: @unchecked Sendable {
    public static let defaultSocketPath = "/var/run/gizlet-lan/lan.sock"
    public let socketPath: String

    /// How long each request waits for its answer, in seconds.
    public struct Timeouts: Sendable {
        public var status = 5
        public var hosts = 5
        /// The daemon waits up to 8 s for an earlier host of the LAN to let go of its subnet.
        public var start = 20
        public var stop = 10

        public init() {}
    }

    /// Set before the first request.
    public var timeouts = Timeouts()

    private let queue = DispatchQueue(label: "io.gizlet.lan.control")
    // Touched only on `queue`.
    private var fd: Int32 = -1
    private var pending = Data()
    /// Answers still to come for requests that timed out; they are read and dropped first.
    private var staleReplies = 0
    private var connections = 0

    public init(socketPath: String = LanControl.defaultSocketPath) {
        self.socketPath = socketPath
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    /// The oldest daemon this Launcher hosts with (concurrent dual-stack STUN probing, public
    /// address-family mismatch diagnosis, and structured status-page alerts). An older daemon left
    /// running across a Launcher update is restarted before hosting.
    public static let minimumDaemonVersion = "0.3.3"

    /// Whether a daemon of `version` is older than `minimumDaemonVersion`.
    public static func isOutdated(_ version: String?) -> Bool {
        func parts(_ text: String) -> [Int] {
            text.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        guard let version, !version.isEmpty else { return true }
        let have = parts(version), need = parts(minimumDaemonVersion)
        for index in 0..<max(have.count, need.count) {
            let a = index < have.count ? have[index] : 0, b = index < need.count ? need[index] : 0
            if a != b { return a < b }
        }
        return false
    }

    /// The daemon's version, from its `status`.
    public func version() async throws -> String? {
        struct Answer: Decodable { var version: String? }
        let (answer, _): (Answer, Int) = try await request(["op": "status"], timeout: timeouts.status)
        return answer.version
    }

    /// The hosts the daemon runs. `connection` counts the connections made so far: when it
    /// changes, the earlier one dropped and the daemon stopped what it hosted.
    public func hosts() async throws -> (hosts: [LanHost], connection: Int) {
        struct Answer: Decodable { var hosts: [LanHost] }
        let (answer, connection): (Answer, Int) = try await request(["op": "hosts"], timeout: timeouts.hosts)
        return (answer.hosts, connection)
    }

    /// Starts hosting one LAN. It is `starting` when this returns; `hosts()` tells when it runs or why it failed.
    public func hostStart(_ start: LanHostStart) async throws -> LanHost {
        struct Answer: Decodable { var host: LanHost }
        var payload: [String: Any] = [
            "op": "host_start",
            "gateway_id": start.gatewayID,
            "net": start.net,
            "token": start.token,
            "api_base": start.apiBase,
            "takeover": start.takeover,
        ]
        if let hostname = start.hostname, !hostname.isEmpty { payload["hostname"] = hostname }
        let (answer, _): (Answer, Int) = try await request(payload, timeout: timeouts.start)
        return answer.host
    }

    /// Stops hosting one LAN, and forgets a failed or ended one. Whether anything was there to stop.
    @discardableResult
    public func hostStop(gatewayID: String) async throws -> Bool {
        struct Answer: Decodable { var stopped: Bool? }
        let (answer, _): (Answer, Int) = try await request(["op": "host_stop", "gateway_id": gatewayID], timeout: timeouts.stop)
        return answer.stopped ?? false
    }

    /// Closes the connection once the requests before it are answered; the daemon stops every
    /// host this connection owns. The next request connects again.
    public func disconnect() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.closeSocket()
                continuation.resume()
            }
        }
    }

    private struct Envelope: Decodable {
        var ok: Bool
        var error: String?
        var code: String?
    }

    private func request<T: Decodable>(_ payload: [String: Any], timeout: Int) async throws -> (T, Int) {
        var line = try JSONSerialization.data(withJSONObject: payload, options: [])
        line.append(0x0A)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let data = try self.exchange(line, timeout: timeout)
                    let envelope: Envelope
                    do {
                        envelope = try JSONDecoder().decode(Envelope.self, from: data)
                    } catch {
                        throw LanClientError.protocolError("the background service sent an answer this version cannot read")
                    }
                    guard envelope.ok else {
                        throw LanClientError.refused(code: envelope.code ?? "error", message: envelope.error ?? "the background service refused the request")
                    }
                    do {
                        continuation.resume(returning: (try JSONDecoder().decode(T.self, from: data), self.connections))
                    } catch {
                        throw LanClientError.protocolError("the background service sent an answer this version cannot read")
                    }
                } catch let error as LanClientError {
                    continuation.resume(throwing: error)
                } catch {
                    continuation.resume(throwing: LanClientError.unavailable(error.localizedDescription))
                }
            }
        }
    }

    private enum ReadProblem: Error { case timedOut }

    /// Sends one line and reads the one line that answers it. On `queue` only.
    private func exchange(_ line: Data, timeout: Int) throws -> Data {
        if fd < 0 { try openSocket() }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        do {
            while staleReplies > 0 {
                _ = try readLine()
                staleReplies -= 1
            }
        } catch ReadProblem.timedOut {
            throw LanClientError.timedOut
        }
        try writeAll(line)
        do {
            return try readLine()
        } catch ReadProblem.timedOut {
            // Keep the connection, and the hosts it owns; its late answer is dropped next time.
            staleReplies += 1
            throw LanClientError.timedOut
        }
    }

    private func openSocket() throws {
        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { throw LanClientError.unavailable("socket() failed: errno \(errno)") }
        var on: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(sock)
            throw LanClientError.protocolError("socket path too long")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in pathBytes.enumerated() { raw[index] = byte }
            raw[pathBytes.count] = 0
        }
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(sock)
            throw LanClientError.unavailable("connect(\(socketPath)) failed: errno \(code)")
        }
        fd = sock
        pending.removeAll()
        staleReplies = 0
        connections += 1
    }

    private func closeSocket() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
        pending.removeAll()
        staleReplies = 0
    }

    private func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if n < 0, errno == EINTR { continue }
                if n <= 0 {
                    let code = errno
                    closeSocket()
                    throw LanClientError.unavailable("the connection to the background service dropped (errno \(code))")
                }
                sent += n
            }
        }
    }

    private func readLine() throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            if let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.subdata(in: pending.startIndex..<newline)
                pending.removeSubrange(pending.startIndex...newline)
                return line
            }
            guard pending.count < 4 * 1024 * 1024 else {
                closeSocket()
                throw LanClientError.protocolError("the background service sent too long an answer")
            }
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                pending.append(contentsOf: buffer[0..<n])
            } else if n == 0 {
                closeSocket()
                throw LanClientError.unavailable("the background service closed the connection")
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                throw ReadProblem.timedOut
            } else {
                let code = errno
                closeSocket()
                throw LanClientError.unavailable("read() failed: errno \(code)")
            }
        }
    }
}

/// Subnet numbers. Each LAN this computer hosts gets its own n: subnet `10.199.n.0/24`, the
/// computer at `10.199.n.1`, UDP `51820+n` and its status page on `127.0.0.1:7779+n`. n is 1–255
/// (`10.199.0.0/24` is the handhelds' USB link). The Launcher picks n and keeps it per LAN in
/// `<device>/lan-nets.json`.
public enum LanNets {
    public static let range = 1...255

    public static func subnet(_ n: Int) -> String { "10.199.\(n).0/24" }
    public static func address(_ n: Int) -> String { "10.199.\(n).1" }
    public static func udpPort(_ n: Int) -> Int { 51820 + n }
    public static func statusPort(_ n: Int) -> Int { 7779 + n }

    /// The n of the `10.199.n.0/24` an IPv4 address falls in, if any.
    public static func net(containing address: String) -> Int? {
        let parts = address.split(separator: ".")
        guard parts.count == 4, parts[0] == "10", parts[1] == "199", let n = Int(parts[2]), (0...255).contains(n) else { return nil }
        return n
    }

    /// The smallest n that is not `taken` and `usable` says can be used.
    public static func pick(taken: Set<Int>, usable: (Int) -> Bool) -> Int? {
        range.first { !taken.contains($0) && usable($0) }
    }

    /// Whether n can be hosted now: no network interface has an address in `10.199.n.0/24`
    /// and nothing listens on its UDP or status page port.
    public static func isFree(_ n: Int, interfaceAddresses: [String], portFree: (Int, Int32) -> Bool) -> Bool {
        guard range.contains(n) else { return false }
        if interfaceAddresses.contains(where: { net(containing: $0) == n }) { return false }
        return portFree(udpPort(n), SOCK_DGRAM) && portFree(statusPort(n), SOCK_STREAM)
    }

    /// The IPv4 addresses of this computer's network interfaces.
    public static func interfaceAddresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            if let sa = entry.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) {
                var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                    var addr = sin.pointee.sin_addr
                    _ = inet_ntop(AF_INET, &addr, &text, socklen_t(INET_ADDRSTRLEN))
                }
                result.append(String(cString: text))
            }
            cursor = entry.pointee.ifa_next
        }
        return result
    }

    /// Whether `port` can be bound: UDP on every IPv4 and IPv6 address, TCP on `127.0.0.1`.
    public static func isPortFree(_ port: Int, type: Int32) -> Bool {
        guard (1...65535).contains(port) else { return false }
        if type == SOCK_STREAM {
            return canBind(family: AF_INET, type: SOCK_STREAM, port: port, loopback: true)
        }
        return canBind(family: AF_INET, type: SOCK_DGRAM, port: port, loopback: false)
            && canBind(family: AF_INET6, type: SOCK_DGRAM, port: port, loopback: false)
    }

    private static func canBind(family: Int32, type: Int32, port: Int, loopback: Bool) -> Bool {
        let sock = Darwin.socket(family, type, 0)
        guard sock >= 0 else { return family == AF_INET6 }
        defer { Darwin.close(sock) }
        var on: Int32 = 1
        if type == SOCK_STREAM {
            // As the status page binds: a closed connection still in TIME_WAIT does not count.
            _ = setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        if family == AF_INET6 {
            _ = setsockopt(sock, IPPROTO_IPV6, IPV6_V6ONLY, &on, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = in_port_t(UInt16(port).bigEndian)
            addr.sin6_addr = loopback ? in6addr_loopback : in6addr_any
            return withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            } == 0
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: loopback ? UInt32(0x7F00_0001).bigEndian : INADDR_ANY)
        return withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }
}

/// The n each LAN got on this computer, kept in one small JSON file: `{"gw_…": 1, …}`.
public struct LanNetStore: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public init(device: URL) {
        self.init(file: device.appendingPathComponent("lan-nets.json"))
    }

    public func load() -> [String: Int] {
        guard let data = try? Data(contentsOf: file),
              let nets = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
        return nets.filter { LanNets.range.contains($0.value) }
    }

    public func save(_ nets: [String: Int]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(nets).write(to: file, options: .atomic)
    }
}

/// Registration status of the bundled `io.gizlet.lan` `SMAppService` LaunchDaemon.
public enum LanDaemonRegistration: Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

public enum LanServiceControl {
    public static let plistName = "io.gizlet.lan.plist"

    public static func status() -> LanDaemonRegistration {
        let svc = SMAppService.daemon(plistName: plistName)
        switch svc.status {
        case .notRegistered: return .notRegistered
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return .notFound
        }
    }

    public static func register() throws {
        try SMAppService.daemon(plistName: plistName).register()
    }

    public static func unregister() throws {
        try SMAppService.daemon(plistName: plistName).unregister()
    }

    public static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
