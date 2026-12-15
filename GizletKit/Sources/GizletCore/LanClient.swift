import Darwin
import Foundation
import ServiceManagement

/// One peer connected inside an active Gizlet Virtual LAN (`10.199.0.0/24`).
public struct LanPeer: Codable, Equatable, Sendable {
    public var ip: String
    public var hostname: String
    public var userID: String
    public var lanKey: String?
    public var path: String
    public var rttMs: Int?
    public var isHost: Bool

    enum CodingKeys: String, CodingKey {
        case ip, hostname, path
        case userID = "user_id"
        case lanKey = "lan_key"
        case rttMs = "rtt_ms"
        case isHost = "is_host"
    }

    public init(ip: String, hostname: String = "", userID: String = "", lanKey: String? = nil, path: String = "", rttMs: Int? = nil, isHost: Bool = false) {
        self.ip = ip
        self.hostname = hostname
        self.userID = userID
        self.lanKey = lanKey
        self.path = path
        self.rttMs = rttMs
        self.isHost = isHost
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ip = try c.decodeIfPresent(String.self, forKey: .ip) ?? ""
        hostname = try c.decodeIfPresent(String.self, forKey: .hostname) ?? ""
        userID = try c.decodeIfPresent(String.self, forKey: .userID) ?? ""
        lanKey = try c.decodeIfPresent(String.self, forKey: .lanKey)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        rttMs = try c.decodeIfPresent(Int.self, forKey: .rttMs)
        isHost = try c.decodeIfPresent(Bool.self, forKey: .isHost) ?? false
    }
}

/// Live status snapshot returned by the `gizlet-lan` privileged daemon over Unix IPC.
public struct LanDaemonStatus: Codable, Equatable, Sendable {
    public var signedIn: Bool
    public var dashboardPort: Int
    public var mode: String
    public var state: String
    public var gatewayID: String?
    public var gatewayName: String?
    public var ipv4: String?
    public var shared: Bool
    public var path: String?
    public var rttMs: Int?
    public var peers: [LanPeer]

    enum CodingKeys: String, CodingKey {
        case mode, state, ipv4, shared, path, peers
        case signedIn = "signed_in"
        case dashboardPort = "dashboard_port"
        case gatewayID = "gateway_id"
        case gatewayName = "gateway_name"
        case rttMs = "rtt_ms"
    }

    public init(
        signedIn: Bool = false,
        dashboardPort: Int = 7780,
        mode: String = "idle",
        state: String = "idle",
        gatewayID: String? = nil,
        gatewayName: String? = nil,
        ipv4: String? = nil,
        shared: Bool = false,
        path: String? = nil,
        rttMs: Int? = nil,
        peers: [LanPeer] = []
    ) {
        self.signedIn = signedIn
        self.dashboardPort = dashboardPort
        self.mode = mode
        self.state = state
        self.gatewayID = gatewayID
        self.gatewayName = gatewayName
        self.ipv4 = ipv4
        self.shared = shared
        self.path = path
        self.rttMs = rttMs
        self.peers = peers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signedIn = try c.decodeIfPresent(Bool.self, forKey: .signedIn) ?? false
        dashboardPort = try c.decodeIfPresent(Int.self, forKey: .dashboardPort) ?? 7780
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "idle"
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "idle"
        gatewayID = try c.decodeIfPresent(String.self, forKey: .gatewayID)
        gatewayName = try c.decodeIfPresent(String.self, forKey: .gatewayName)
        ipv4 = try c.decodeIfPresent(String.self, forKey: .ipv4)
        shared = try c.decodeIfPresent(Bool.self, forKey: .shared) ?? false
        path = try c.decodeIfPresent(String.self, forKey: .path)
        rttMs = try c.decodeIfPresent(Int.self, forKey: .rttMs)
        peers = try c.decodeIfPresent([LanPeer].self, forKey: .peers) ?? []
    }

    public var isActive: Bool {
        mode == "host" || (mode == "client" && (state == "connected" || state == "connecting" || state == "reconnecting"))
    }

    /// Maps each peer's `lan_key` to its Virtual LAN IPv4 address (`10.199.0.x`) for Remote Access discovery.
    public var peerAddressesByLanKey: [String: String] {
        var result: [String: String] = [:]
        for peer in peers {
            if let key = peer.lanKey, !key.isEmpty, !peer.ip.isEmpty {
                result[key] = peer.ip
            }
        }
        return result
    }
}

public struct LanDashboardLaunch: Codable, Equatable, Sendable {
    public var token: String
    public var port: Int
    public var url: String

    public init(token: String, port: Int, url: String) {
        self.token = token
        self.port = port
        self.url = url
    }
}

public enum LanClientError: Error, Equatable, Sendable {
    case unavailable(String)
    case protocolError(String)
    case daemonError(String)
}

/// NDJSON Unix domain socket client talking to `gizlet-lan` (`/var/run/gizlet-lan/lan.sock`).
public struct LanClient: Sendable {
    public static let defaultSocketPath = "/var/run/gizlet-lan/lan.sock"
    public let socketPath: String
    public let timeoutSeconds: Int

    public init(socketPath: String = LanClient.defaultSocketPath, timeoutSeconds: Int = 5) {
        self.socketPath = socketPath
        self.timeoutSeconds = timeoutSeconds
    }

    public func status() throws -> LanDaemonStatus {
        try send(["op": "status"], as: LanDaemonStatus.self)
    }

    public func authSync(token: String, apiBase: String, userID: String?, handle: String?) throws -> LanDaemonStatus {
        var payload: [String: Any] = [
            "op": "auth_sync",
            "token": token,
            "api_base": apiBase,
        ]
        if let userID, !userID.isEmpty { payload["user_id"] = userID }
        if let handle, !handle.isEmpty { payload["handle"] = handle }
        return try send(payload, as: LanDaemonStatus.self)
    }

    public func authClear() throws -> LanDaemonStatus {
        try send(["op": "auth_clear"], as: LanDaemonStatus.self)
    }

    public func dashboardToken() throws -> LanDashboardLaunch {
        try send(["op": "dashboard_token"], as: LanDashboardLaunch.self)
    }

    public func stop() throws -> LanDaemonStatus {
        try send(["op": "stop"], as: LanDaemonStatus.self)
    }

    private struct Envelope: Decodable {
        var ok: Bool
        var error: String?
    }

    private func send<T: Decodable>(_ payload: [String: Any], as type: T.Type) throws -> T {
        let reqData = try JSONSerialization.data(withJSONObject: payload, options: [])
        var line = reqData
        line.append(0x0A)
        let responseData = try exchange(line)
        let env = try JSONDecoder().decode(Envelope.self, from: responseData)
        if !env.ok {
            throw LanClientError.daemonError(env.error ?? "daemon rejected request")
        }
        return try JSONDecoder().decode(T.self, from: responseData)
    }

    private func exchange(_ request: Data) throws -> Data {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LanClientError.unavailable("socket() failed: errno \(errno)")
        }
        defer { Darwin.close(fd) }

        var nosig: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            throw LanClientError.protocolError("socket path too long")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (idx, b) in pathBytes.enumerated() { raw[idx] = b }
            raw[pathBytes.count] = 0
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            throw LanClientError.unavailable("connect(\(socketPath)) failed: errno \(errno)")
        }

        try request.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if n <= 0 {
                    throw LanClientError.unavailable("write() failed: errno \(errno)")
                }
                sent += n
            }
        }

        var received = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while received.count < 512 * 1024 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                throw LanClientError.unavailable("read() failed: errno \(errno)")
            }
            if n == 0 { break }
            received.append(contentsOf: buf[0..<n])
            if let nl = received.firstIndex(of: 0x0A) {
                received = received.subdata(in: 0..<nl)
                break
            }
        }
        guard !received.isEmpty else {
            throw LanClientError.protocolError("empty daemon response")
        }
        return received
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
