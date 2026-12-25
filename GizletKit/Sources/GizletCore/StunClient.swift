import Darwin
import Foundation

public struct StunProbeResult: Equatable, Sendable {
    public let ip: String
    public let port: UInt16
    public let server: String

    public init(ip: String, port: UInt16, server: String) {
        self.ip = ip
        self.port = port
        self.server = server
    }
}

/// Lightweight RFC 5389 UDP STUN client matching gizlet/os `launcher/src/stun.rs`.
/// Races public mainland-China and global STUN servers in parallel and returns the first
/// usable public endpoint whose IP maps to a region in `RirGeoIp`.
public enum StunClient {
    public static let stunServersEnvKey = "GIZLET_STUN_SERVERS"

    /// Default public STUN servers raced in parallel (four mainland-China plus Cloudflare).
    public static let defaultServers: [String] = [
        "stun.miwifi.com:3478",
        "stun.chat.bilibili.com:3478",
        "stun.hitv.com:3478",
        "stun.qq.com:3478",
        "stun.cloudflare.com:3478",
    ]

    private static let maxServers = 8
    private static let bindingRequest: UInt16 = 0x0001
    private static let bindingSuccessResponse: UInt16 = 0x0101
    private static let magicCookie: UInt32 = 0x2112_A442
    private static let attrMappedAddress: UInt16 = 0x0001
    private static let attrXorMappedAddress: UInt16 = 0x0020
    private static let familyIPv4: UInt8 = 0x01
    private static let familyIPv6: UInt8 = 0x02
    private static let retransmitInterval: TimeInterval = 0.5

    internal struct SocketTarget: Equatable, Sendable {
        let family: Int32
        let host: String
        let port: UInt16
    }

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func cancel() {
            lock.withLock { cancelled = true }
        }
    }

    public static func configuredServers(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        if let raw = environment[stunServersEnvKey] {
            return parseServerList(raw)
        }
        return defaultServers
    }

    public static func parseServerList(_ raw: String) -> [String] {
        var out: [String] = []
        for part in raw.split(separator: ",") {
            if out.count >= maxServers { break }
            let item = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty else { continue }
            if splitHostPort(item) != nil, !out.contains(item) {
                out.append(item)
            }
        }
        return out
    }

    private final class RaceState: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<StunProbeResult?, Never>?
        private var remaining: Int
        private var fallback: StunProbeResult?
        private var finished = false
        private var timer: DispatchSourceTimer?

        init(total: Int) {
            self.remaining = total
        }

        func install(continuation: CheckedContinuation<StunProbeResult?, Never>, timeout: TimeInterval, cancelFlag: CancelFlag) {
            lock.lock()
            if finished {
                let result = fallback
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            self.continuation = continuation
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { [weak self] in
                cancelFlag.cancel()
                self?.finishWithFallback()
            }
            self.timer = timer
            lock.unlock()
            timer.resume()
        }

        func submit(_ result: StunProbeResult?, preferred: Bool, cancelFlag: CancelFlag) {
            var toResume: CheckedContinuation<StunProbeResult?, Never>?
            var value: StunProbeResult?
            lock.lock()
            if !finished {
                if let result {
                    if preferred {
                        finished = true
                        cancelFlag.cancel()
                        timer?.cancel()
                        timer = nil
                        toResume = continuation
                        continuation = nil
                        value = result
                    } else if fallback == nil {
                        fallback = result
                    }
                }
            }
            lock.unlock()
            toResume?.resume(returning: value)
        }

        func workerFinished() {
            var toResume: CheckedContinuation<StunProbeResult?, Never>?
            var value: StunProbeResult?
            lock.lock()
            remaining -= 1
            if !finished && remaining <= 0 {
                finished = true
                timer?.cancel()
                timer = nil
                toResume = continuation
                continuation = nil
                value = fallback
            }
            lock.unlock()
            toResume?.resume(returning: value)
        }

        func finishWithFallback() {
            var toResume: CheckedContinuation<StunProbeResult?, Never>?
            var value: StunProbeResult?
            lock.lock()
            if !finished {
                finished = true
                timer?.cancel()
                timer = nil
                toResume = continuation
                continuation = nil
                value = fallback
            }
            lock.unlock()
            toResume?.resume(returning: value)
        }

        func cancel() {
            var toResume: CheckedContinuation<StunProbeResult?, Never>?
            lock.lock()
            if !finished {
                finished = true
                fallback = nil
                timer?.cancel()
                timer = nil
                toResume = continuation
                continuation = nil
            }
            lock.unlock()
            toResume?.resume(returning: nil)
        }
    }

    /// Races configured STUN servers in parallel and returns the first response whose IP satisfies
    /// `isPreferred`, or falls back to the first usable public endpoint if none satisfies it.
    public static func probe(
        timeout: TimeInterval,
        servers: [String]? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isPreferred: @escaping @Sendable (String) -> Bool
    ) async -> StunProbeResult? {
        let list = servers ?? configuredServers(environment: environment)
        return await probeServers(list, timeout: timeout, isPreferred: isPreferred)
    }

    public static func probeServers(
        _ servers: [String],
        timeout: TimeInterval,
        isPreferred: @escaping @Sendable (String) -> Bool
    ) async -> StunProbeResult? {
        await probeServers(
            servers,
            timeout: timeout,
            isPreferred: isPreferred,
            resolve: { Self.resolveHost($0, port: $1) }
        )
    }

    internal static func probeServers(
        _ servers: [String],
        timeout: TimeInterval,
        isPreferred: @escaping @Sendable (String) -> Bool,
        resolve: @escaping @Sendable (String, UInt16) -> [SocketTarget]
    ) async -> StunProbeResult? {
        let capped = Array(servers.prefix(maxServers))
        guard !capped.isEmpty, timeout > 0 else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        let cancelFlag = CancelFlag()
        let state = RaceState(total: capped.count)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.install(continuation: continuation, timeout: timeout, cancelFlag: cancelFlag)
                for server in capped {
                    DispatchQueue.global(qos: .userInitiated).async {
                        probeOne(
                            server: server,
                            deadline: deadline,
                            cancelFlag: cancelFlag,
                            isPreferred: isPreferred,
                            resolve: resolve,
                            state: state
                        )
                        state.workerFinished()
                    }
                }
            }
        } onCancel: {
            cancelFlag.cancel()
            state.cancel()
        }
    }

    private static func probeOne(
        server: String,
        deadline: Date,
        cancelFlag: CancelFlag,
        isPreferred: @escaping @Sendable (String) -> Bool,
        resolve: @escaping @Sendable (String, UInt16) -> [SocketTarget],
        state: RaceState
    ) {
        guard !cancelFlag.isCancelled, Date() < deadline else { return }
        guard let (host, port) = splitHostPort(server) else { return }

        let targets = selectProbeTargets(resolve(host, port))
        guard !targets.isEmpty, !cancelFlag.isCancelled, Date() < deadline else { return }
        if targets.count == 1 {
            if let (ip, mappedPort) = queryTarget(targets[0], deadline: deadline, cancelFlag: cancelFlag) {
                state.submit(StunProbeResult(ip: ip, port: mappedPort, server: server), preferred: isPreferred(ip), cancelFlag: cancelFlag)
            }
            return
        }

        // Race IPv4 and IPv6 targets in parallel so a blackholed IPv4 path cannot starve IPv6.
        let group = DispatchGroup()
        let targetCancel = CancelFlag()
        for target in targets {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                if let (ip, mappedPort) = queryTarget(target, deadline: deadline, cancelFlag: cancelFlag, secondaryCancel: targetCancel) {
                    let preferred = isPreferred(ip)
                    if preferred { targetCancel.cancel() }
                    state.submit(StunProbeResult(ip: ip, port: mappedPort, server: server), preferred: preferred, cancelFlag: cancelFlag)
                }
            }
        }
        let remaining = max(0, deadline.timeIntervalSinceNow)
        _ = group.wait(timeout: .now() + remaining)
        targetCancel.cancel()
    }

    private static func resolveHost(_ host: String, port: UInt16) -> [SocketTarget] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP

        var result: UnsafeMutablePointer<addrinfo>?
        let status = host.withCString { hostC in
            String(port).withCString { portC in
                getaddrinfo(hostC, portC, &hints, &result)
            }
        }
        guard status == 0, let head = result else { return [] }
        defer { freeaddrinfo(head) }

        var targets: [SocketTarget] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let info = cursor {
            defer { cursor = info.pointee.ai_next }
            let family = info.pointee.ai_family
            guard family == AF_INET || family == AF_INET6, let addr = info.pointee.ai_addr else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, info.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                targets.append(SocketTarget(family: family, host: String(cString: buf), port: port))
            }
        }
        return targets
    }

    /// Limits resolved STUN targets to at most two addresses while preserving both IPv4 and IPv6
    /// when available (preferring IPv4 first, then IPv6).
    internal static func selectProbeTargets(_ targets: [SocketTarget]) -> [SocketTarget] {
        var v4: [SocketTarget] = []
        var v6: [SocketTarget] = []
        for target in targets {
            if target.family == AF_INET {
                if !v4.contains(target) { v4.append(target) }
            } else if target.family == AF_INET6 {
                if !v6.contains(target) { v6.append(target) }
            }
        }
        if let a4 = v4.first, let a6 = v6.first {
            return [a4, a6]
        }
        if !v4.isEmpty {
            return Array(v4.prefix(2))
        }
        if !v6.isEmpty {
            return Array(v6.prefix(2))
        }
        return []
    }

    private static func queryTarget(
        _ target: SocketTarget,
        deadline: Date,
        cancelFlag: CancelFlag,
        secondaryCancel: CancelFlag? = nil
    ) -> (String, UInt16)? {
        let isStopped = { cancelFlag.isCancelled || (secondaryCancel?.isCancelled ?? false) }
        let fd = socket(target.family, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var nosig: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))

        guard connectSocket(fd, target: target) else { return nil }

        var txid = [UInt8](repeating: 0, count: 12)
        arc4random_buf(&txid, txid.count)
        let req = buildBindingRequest(txid: txid)
        var recvBuf = [UInt8](repeating: 0, count: 512)

        for _ in 0..<3 {
            let now = Date()
            if isStopped() || now >= deadline { break }

            let sent = req.withUnsafeBytes { raw in
                Darwin.send(fd, raw.baseAddress, raw.count, 0)
            }
            if sent < 0 {
                if isHardSocketError(errno) { return nil }
                continue
            }

            let stepEnd = min(now.addingTimeInterval(retransmitInterval), deadline)
            while true {
                if isStopped() { return nil }
                let remaining = stepEnd.timeIntervalSinceNow
                if remaining <= 0 { break }

                let sliceMs = Int32(max(1, min(50, Int(remaining * 1000))))
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, sliceMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if ready == 0 {
                    continue
                }
                if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                    return nil
                }
                let n = recvBuf.withUnsafeMutableBytes { raw in
                    Darwin.recv(fd, raw.baseAddress, raw.count, 0)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                    return nil
                }
                if let parsed = parseBindingResponse(Data(recvBuf[0..<n]), expectedTxid: txid),
                   isUsablePublicIP(parsed.ip),
                   parsed.port != 0 {
                    return parsed
                }
            }
        }
        return nil
    }

    private static func connectSocket(_ fd: Int32, target: SocketTarget) -> Bool {
        if target.family == AF_INET {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = target.port.bigEndian
            guard target.host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else { return false }
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
        } else if target.family == AF_INET6 {
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = target.port.bigEndian
            guard target.host.withCString({ inet_pton(AF_INET6, $0, &addr.sin6_addr) }) == 1 else { return false }
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0
                }
            }
        }
        return false
    }

    private static func isHardSocketError(_ err: Int32) -> Bool {
        err == ECONNREFUSED || err == EACCES || err == EPERM || err == EADDRNOTAVAIL || err == ENETUNREACH || err == EHOSTUNREACH
    }

    internal static func buildBindingRequest(txid: [UInt8]) -> [UInt8] {
        precondition(txid.count == 12)
        var pkt = [UInt8](repeating: 0, count: 20)
        pkt[0] = UInt8(bindingRequest >> 8)
        pkt[1] = UInt8(bindingRequest & 0xff)
        pkt[2] = 0
        pkt[3] = 0
        pkt[4] = UInt8((magicCookie >> 24) & 0xff)
        pkt[5] = UInt8((magicCookie >> 16) & 0xff)
        pkt[6] = UInt8((magicCookie >> 8) & 0xff)
        pkt[7] = UInt8(magicCookie & 0xff)
        for i in 0..<12 { pkt[8 + i] = txid[i] }
        return pkt
    }

    internal static func buildBindingResponse(txid: [UInt8], ip: String, port: UInt16) -> Data {
        precondition(txid.count == 12)
        var attr: [UInt8] = []
        let xport = port ^ UInt16(magicCookie >> 16)

        var v4 = in_addr()
        if ip.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            let ipBE = UInt32(bigEndian: v4.s_addr)
            let xip = ipBE ^ magicCookie
            attr = [
                UInt8(attrXorMappedAddress >> 8), UInt8(attrXorMappedAddress & 0xff),
                0, 8,
                0, familyIPv4,
                UInt8(xport >> 8), UInt8(xport & 0xff),
                UInt8((xip >> 24) & 0xff), UInt8((xip >> 16) & 0xff),
                UInt8((xip >> 8) & 0xff), UInt8(xip & 0xff),
            ]
        } else {
            var v6 = in6_addr()
            precondition(ip.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1)
            var octets = withUnsafeBytes(of: &v6) { Array($0) }
            let cookieBytes: [UInt8] = [
                UInt8((magicCookie >> 24) & 0xff), UInt8((magicCookie >> 16) & 0xff),
                UInt8((magicCookie >> 8) & 0xff), UInt8(magicCookie & 0xff),
            ]
            for i in 0..<4 { octets[i] ^= cookieBytes[i] }
            for i in 0..<12 { octets[4 + i] ^= txid[i] }
            attr = [
                UInt8(attrXorMappedAddress >> 8), UInt8(attrXorMappedAddress & 0xff),
                0, 20,
                0, familyIPv6,
                UInt8(xport >> 8), UInt8(xport & 0xff),
            ] + octets
        }

        let attrLen = UInt16(attr.count)
        var pkt: [UInt8] = [
            UInt8(bindingSuccessResponse >> 8), UInt8(bindingSuccessResponse & 0xff),
            UInt8(attrLen >> 8), UInt8(attrLen & 0xff),
            UInt8((magicCookie >> 24) & 0xff), UInt8((magicCookie >> 16) & 0xff),
            UInt8((magicCookie >> 8) & 0xff), UInt8(magicCookie & 0xff),
        ]
        pkt.append(contentsOf: txid)
        pkt.append(contentsOf: attr)
        return Data(pkt)
    }

    internal static func parseBindingResponse(_ data: Data, expectedTxid: [UInt8]) -> (ip: String, port: UInt16)? {
        let pkt = [UInt8](data)
        guard pkt.count >= 20, expectedTxid.count == 12 else { return nil }
        let msgType = (UInt16(pkt[0]) << 8) | UInt16(pkt[1])
        guard msgType == bindingSuccessResponse else { return nil }
        let msgLen = Int((UInt16(pkt[2]) << 8) | UInt16(pkt[3]))
        guard msgLen % 4 == 0, 20 + msgLen <= pkt.count else { return nil }
        let cookie = (UInt32(pkt[4]) << 24) | (UInt32(pkt[5]) << 16) | (UInt32(pkt[6]) << 8) | UInt32(pkt[7])
        guard cookie == magicCookie else { return nil }
        guard Array(pkt[8..<20]) == expectedTxid else { return nil }

        var pos = 20
        let end = 20 + msgLen
        var fallback: (String, UInt16)?

        while pos + 4 <= end {
            let attrType = (UInt16(pkt[pos]) << 8) | UInt16(pkt[pos + 1])
            let attrLen = Int((UInt16(pkt[pos + 2]) << 8) | UInt16(pkt[pos + 3]))
            pos += 4
            guard pos + attrLen <= end else { return nil }
            let val = Array(pkt[pos..<(pos + attrLen)])
            if attrType == attrXorMappedAddress {
                if let addr = parseAddressAttr(val, xorTxid: expectedTxid) {
                    return addr
                }
            } else if attrType == attrMappedAddress, fallback == nil {
                fallback = parseAddressAttr(val, xorTxid: nil)
            }
            let padded = (attrLen + 3) & ~3
            guard pos <= end - padded else { return nil }
            pos += padded
        }

        return fallback
    }

    private static func parseAddressAttr(_ val: [UInt8], xorTxid: [UInt8]?) -> (String, UInt16)? {
        guard val.count >= 4 else { return nil }
        let family = val[1]
        let rawPort = (UInt16(val[2]) << 8) | UInt16(val[3])
        let port = xorTxid != nil ? (rawPort ^ UInt16(magicCookie >> 16)) : rawPort
        guard port != 0 else { return nil }

        if family == familyIPv4 {
            guard val.count == 8 else { return nil }
            let rawIp = (UInt32(val[4]) << 24) | (UInt32(val[5]) << 16) | (UInt32(val[6]) << 8) | UInt32(val[7])
            let hostIp = xorTxid != nil ? (rawIp ^ magicCookie) : rawIp
            var addr = in_addr(s_addr: hostIp.bigEndian)
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
            return (String(cString: buf), port)
        }

        if family == familyIPv6 {
            guard val.count == 20 else { return nil }
            var octets = Array(val[4..<20])
            if let txid = xorTxid {
                let cookieBytes: [UInt8] = [
                    UInt8((magicCookie >> 24) & 0xff), UInt8((magicCookie >> 16) & 0xff),
                    UInt8((magicCookie >> 8) & 0xff), UInt8(magicCookie & 0xff),
                ]
                for i in 0..<4 { octets[i] ^= cookieBytes[i] }
                for i in 0..<12 { octets[4 + i] ^= txid[i] }
            }
            // Unwrap IPv4-mapped IPv6 (::ffff:a.b.c.d) to canonical IPv4 string.
            if octets[0..<10].allSatisfy({ $0 == 0 }) && octets[10] == 0xff && octets[11] == 0xff {
                let ip = (UInt32(octets[12]) << 24) | (UInt32(octets[13]) << 16) | (UInt32(octets[14]) << 8) | UInt32(octets[15])
                var v4 = in_addr(s_addr: ip.bigEndian)
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &v4, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
                return (String(cString: buf), port)
            }
            var addr = in6_addr()
            withUnsafeMutableBytes(of: &addr) { dst in
                dst.copyBytes(from: octets)
            }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &addr, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
            return (String(cString: buf), port)
        }

        return nil
    }

    internal static func isUsablePublicIP(_ ip: String) -> Bool {
        var v4 = in_addr()
        if ip.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            let raw = UInt32(bigEndian: v4.s_addr)
            let o0 = UInt8((raw >> 24) & 0xff)
            let o1 = UInt8((raw >> 16) & 0xff)
            let isUnspecified = o0 == 0
            let isLoopback = o0 == 127
            let isPrivate = o0 == 10 || (o0 == 172 && (16...31).contains(o1)) || (o0 == 192 && o1 == 168)
            let isLinkLocal = o0 == 169 && o1 == 254
            let isCgnat = o0 == 100 && (64...127).contains(o1)
            let isMulticastOrReserved = o0 >= 224
            return !(isUnspecified || isLoopback || isPrivate || isLinkLocal || isCgnat || isMulticastOrReserved)
        }

        var v6 = in6_addr()
        if ip.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            let o = withUnsafeBytes(of: &v6) { Array($0) }
            // Unwrap IPv4-mapped IPv6
            if o[0..<10].allSatisfy({ $0 == 0 }) && o[10] == 0xff && o[11] == 0xff {
                let raw = (UInt32(o[12]) << 24) | (UInt32(o[13]) << 16) | (UInt32(o[14]) << 8) | UInt32(o[15])
                var mapped = in_addr(s_addr: raw.bigEndian)
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &mapped, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    return isUsablePublicIP(String(cString: buf))
                }
                return false
            }
            let isUnspecified = o.allSatisfy { $0 == 0 }
            let isLoopback = o[0..<15].allSatisfy({ $0 == 0 }) && o[15] == 1
            let isMulticast = o[0] == 0xff
            let seg0 = (UInt16(o[0]) << 8) | UInt16(o[1])
            let isLinkLocal = (seg0 & 0xffc0) == 0xfe80
            let isULA = (seg0 & 0xfe00) == 0xfc00
            return !(isUnspecified || isLoopback || isMulticast || isLinkLocal || isULA)
        }

        return false
    }

    private static func splitHostPort(_ input: String) -> (String, UInt16)? {
        guard !input.isEmpty, input.utf8.count <= 260,
              input.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7f })
        else { return nil }

        let host: String
        let portStr: Substring
        if input.hasPrefix("[") {
            guard let close = input.firstIndex(of: "]") else { return nil }
            let inner = String(input[input.index(after: input.startIndex)..<close])
            var v6 = in6_addr()
            guard inner.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 else { return nil }
            let afterClose = input[input.index(after: close)...]
            guard afterClose.hasPrefix(":") else { return nil }
            host = inner
            portStr = afterClose.dropFirst()
        } else {
            guard let colon = input.lastIndex(of: ":") else { return nil }
            let h = input[..<colon]
            guard !h.isEmpty, !h.contains(":") else { return nil }
            host = String(h)
            portStr = input[input.index(after: colon)...]
        }

        guard !portStr.isEmpty, portStr.utf8.count <= 5,
              portStr.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = UInt16(portStr), port != 0
        else { return nil }
        return (host, port)
    }
}
