import Darwin
import Foundation
import Network

// Zero-config USB reverse network sharing client for Gizlet OS handhelds.
//
// When a handheld enters USB Device mode (CDC-NCM), it binds TCP port 4438
// strictly to `usb0`, advertises `_gizlet-usb._tcp` over mDNS, and assigns
// `fe80::2/64` on `usb0` with a locally-administered MAC prefixed `02:67:7a`
// ("gz"). This Mac initiates an outbound TCP connection to port 4438 and
// forwards outbound TCP, UDP and DNS requests from the handheld's `tun0`
// stack using normal user-space sockets (no admin privileges, no OS NAT).

// MARK: - Wire protocol

public enum UsbRelayProto {
    public static let port: UInt16 = 4438
    public static let serviceType = "_gizlet-usb._tcp"
    public static let protocolVersion: UInt8 = 1
    public static let headerLength = 8
    public static let maxPayload = 65_535
    public static let maxChunk = 16_384
    public static let initialWindow: UInt32 = 262_144
    public static let windowUpdateThreshold: UInt32 = 65_536
    public static let macPrefix: [UInt8] = [0x02, 0x67, 0x7A]
    public static let defaultIPv6LL = "fe80::2"

    public static let typeHello: UInt8 = 0x00
    public static let typeTcpOpen: UInt8 = 0x01
    public static let typeTcpOpenAck: UInt8 = 0x02
    public static let typeTcpData: UInt8 = 0x03
    public static let typeTcpWindow: UInt8 = 0x04
    public static let typeTcpClose: UInt8 = 0x05
    public static let typeHelloAck: UInt8 = 0x0F
    public static let typeUdpDgram: UInt8 = 0x10
    public static let typeDnsQuery: UInt8 = 0x11
    public static let typeDnsReply: UInt8 = 0x12
    public static let typePing: UInt8 = 0x20
    public static let typePong: UInt8 = 0x21
    public static let typePolicyUpdate: UInt8 = 0x22

    public static let flagFin: UInt8 = 0x01
    public static let flagRst: UInt8 = 0x02

    public static let ackOk: UInt8 = 0
    public static let ackErr: UInt8 = 1
    public static let ackBlocked: UInt8 = 2

    public static let atypeV4: UInt8 = 1
    public static let atypeV6: UInt8 = 4

    public struct Frame: Equatable, Sendable {
        public var type: UInt8
        public var flags: UInt8
        public var streamID: UInt32
        public var payload: Data

        public init(type: UInt8, flags: UInt8 = 0, streamID: UInt32 = 0, payload: Data = Data()) {
            self.type = type
            self.flags = flags
            self.streamID = streamID
            self.payload = payload
        }

        public func encode() -> Data {
            precondition(payload.count <= maxPayload, "USB relay payload exceeds 65535 bytes")
            var out = Data(capacity: headerLength + payload.count)
            out.append(type)
            out.append(flags)
            var sid = streamID.bigEndian
            withUnsafeBytes(of: &sid) { out.append(contentsOf: $0) }
            var len = UInt16(payload.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(payload)
            return out
        }

        public static func hello(_ msg: Hello) throws -> Frame {
            Frame(type: typeHello, payload: try JSONEncoder().encode(msg))
        }

        public static func helloAck(_ msg: HelloAck) throws -> Frame {
            Frame(type: typeHelloAck, payload: try JSONEncoder().encode(msg))
        }

        public static func policyUpdate(shareInternet: Bool, gamepadMode: Bool? = nil) throws -> Frame {
            Frame(
                type: typePolicyUpdate,
                payload: try JSONEncoder().encode(PolicyUpdate(shareInternet: shareInternet, gamepadMode: gamepadMode))
            )
        }

        public static func tcpOpenAck(streamID: UInt32, status: UInt8) -> Frame {
            Frame(type: typeTcpOpenAck, streamID: streamID, payload: Data([status]))
        }

        public static func tcpData(streamID: UInt32, data: Data, fin: Bool = false) -> Frame {
            Frame(type: typeTcpData, flags: fin ? flagFin : 0, streamID: streamID, payload: data)
        }

        public static func tcpWindow(streamID: UInt32, credit: UInt32) -> Frame {
            var be = credit.bigEndian
            let data = withUnsafeBytes(of: &be) { Data($0) }
            return Frame(type: typeTcpWindow, streamID: streamID, payload: data)
        }

        public static func tcpClose(streamID: UInt32, rst: Bool = false) -> Frame {
            Frame(type: typeTcpClose, flags: rst ? flagRst : flagFin, streamID: streamID)
        }

        public static func udpDgram(streamID: UInt32, address: TargetAddress, data: Data) -> Frame {
            var payload = address.encode()
            payload.append(data)
            return Frame(type: typeUdpDgram, streamID: streamID, payload: payload)
        }

        public static func dnsReply(streamID: UInt32, rawPacket: Data) -> Frame {
            Frame(type: typeDnsReply, streamID: streamID, payload: rawPacket)
        }

        public static func ping(_ seq: UInt32) -> Frame {
            Frame(type: typePing, streamID: seq)
        }

        public static func pong(_ seq: UInt32) -> Frame {
            Frame(type: typePong, streamID: seq)
        }
    }

    /// Incrementally decodes arbitrarily fragmented TCP chunks into complete frames.
    public struct FrameDecoder: Sendable {
        private var buffer = Data()

        public init() {}

        public mutating func append(_ chunk: Data) -> [Frame] {
            if !chunk.isEmpty { buffer.append(chunk) }
            var frames: [Frame] = []
            while buffer.count >= headerLength {
                let start = buffer.startIndex
                let len = Int(UInt16(buffer[start + 6]) << 8 | UInt16(buffer[start + 7]))
                let total = headerLength + len
                guard buffer.count >= total else { break }
                let type = buffer[start]
                let flags = buffer[start + 1]
                let sid = (UInt32(buffer[start + 2]) << 24)
                    | (UInt32(buffer[start + 3]) << 16)
                    | (UInt32(buffer[start + 4]) << 8)
                    | UInt32(buffer[start + 5])
                let payload = Data(buffer[(start + headerLength)..<(start + total)])
                buffer.removeFirst(total)
                frames.append(Frame(type: type, flags: flags, streamID: sid, payload: payload))
            }
            return frames
        }
    }

    public struct Hello: Codable, Equatable, Sendable {
        public var v: UInt8
        public var host: String
        public var os: String
        public var shareInternet: Bool

        enum CodingKeys: String, CodingKey {
            case v, host, os
            case shareInternet = "share_internet"
        }

        public init(v: UInt8 = protocolVersion, host: String, os: String = "macos", shareInternet: Bool) {
            self.v = v
            self.host = host
            self.os = os
            self.shareInternet = shareInternet
        }
    }

    public struct HelloAck: Codable, Equatable, Sendable {
        public var v: UInt8
        public var hostname: String
        public var model: String
        public var signedIn: Bool
        public var keyPrefix: String
        public var ipv4: String?
        public var ipv6LL: String?
        public var gamepadAvailable: Bool
        public var gamepadActive: Bool

        enum CodingKeys: String, CodingKey {
            case v, hostname, model, ipv4
            case signedIn = "signed_in"
            case keyPrefix = "key_prefix"
            case ipv6LL = "ipv6_ll"
            case gamepadAvailable = "gamepad_available"
            case gamepadActive = "gamepad_active"
        }

        public init(v: UInt8 = protocolVersion, hostname: String, model: String, signedIn: Bool,
                    keyPrefix: String, ipv4: String?, ipv6LL: String?,
                    gamepadAvailable: Bool = false, gamepadActive: Bool = false) {
            self.v = v
            self.hostname = hostname
            self.model = model
            self.signedIn = signedIn
            self.keyPrefix = keyPrefix
            self.ipv4 = ipv4
            self.ipv6LL = ipv6LL
            self.gamepadAvailable = gamepadAvailable
            self.gamepadActive = gamepadActive
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            v = try c.decode(UInt8.self, forKey: .v)
            hostname = try c.decode(String.self, forKey: .hostname)
            model = try c.decode(String.self, forKey: .model)
            signedIn = try c.decode(Bool.self, forKey: .signedIn)
            keyPrefix = try c.decodeIfPresent(String.self, forKey: .keyPrefix) ?? ""
            ipv4 = try c.decodeIfPresent(String.self, forKey: .ipv4)
            ipv6LL = try c.decodeIfPresent(String.self, forKey: .ipv6LL)
            gamepadAvailable = try c.decodeIfPresent(Bool.self, forKey: .gamepadAvailable) ?? false
            gamepadActive = try c.decodeIfPresent(Bool.self, forKey: .gamepadActive) ?? false
        }
    }

    public struct PolicyUpdate: Codable, Equatable, Sendable {
        public var shareInternet: Bool
        public var gamepadMode: Bool?

        enum CodingKeys: String, CodingKey {
            case shareInternet = "share_internet"
            case gamepadMode = "gamepad_mode"
        }

        public init(shareInternet: Bool, gamepadMode: Bool? = nil) {
            self.shareInternet = shareInternet
            self.gamepadMode = gamepadMode
        }
    }

    public struct TargetAddress: Equatable, Hashable, Sendable {
        public enum Host: Equatable, Hashable, Sendable {
            case ipv4(UInt8, UInt8, UInt8, UInt8)
            case ipv6([UInt8])
        }

        public var host: Host
        public var port: UInt16

        public init(host: Host, port: UInt16) {
            self.host = host
            self.port = port
        }

        public var hostString: String {
            switch host {
            case let .ipv4(a, b, c, d):
                return "\(a).\(b).\(c).\(d)"
            case let .ipv6(bytes):
                guard bytes.count == 16 else { return "::" }
                var addr = in6_addr()
                _ = bytes.withUnsafeBytes { raw in
                    memcpy(&addr, raw.baseAddress!, 16)
                }
                var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                if inet_ntop(AF_INET6, &addr, &buf, socklen_t(buf.count)) != nil {
                    return String(cString: buf)
                }
                return "::"
            }
        }

        /// Blocks loopback, unspecified, link-local, and any address assigned to a local
        /// interface on this Mac so the handheld cannot reach host-local services.
        public var isBlocked: Bool {
            isBlocked(localAddresses: [])
        }

        public func isBlocked(localAddresses: Set<Host>) -> Bool {
            switch host {
            case let .ipv4(a, b, _, _):
                return Self.isBlockedV4(a, b) || localAddresses.contains(host)
            case let .ipv6(bytes):
                guard bytes.count == 16 else { return true }
                // Unspecified ::
                if bytes.allSatisfy({ $0 == 0 }) { return true }
                // Loopback ::1
                if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
                // Link-local fe80::/10
                if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return true }
                // IPv4-mapped ::ffff:a.b.c.d
                if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
                    let mapped = Host.ipv4(bytes[12], bytes[13], bytes[14], bytes[15])
                    return Self.isBlockedV4(bytes[12], bytes[13]) || localAddresses.contains(mapped) || localAddresses.contains(host)
                }
                return localAddresses.contains(host)
            }
        }

        private static func isBlockedV4(_ a: UInt8, _ b: UInt8) -> Bool {
            a == 0 || a == 127 || (a == 169 && b == 254)
        }

        public func encode() -> Data {
            var out = Data()
            switch host {
            case let .ipv4(a, b, c, d):
                out.append(atypeV4)
                out.append(contentsOf: [a, b, c, d])
            case let .ipv6(bytes):
                out.append(atypeV6)
                out.append(contentsOf: bytes.prefix(16))
                if bytes.count < 16 {
                    out.append(contentsOf: repeatElement(UInt8(0), count: 16 - bytes.count))
                }
            }
            out.append(UInt8(port >> 8))
            out.append(UInt8(port & 0xFF))
            return out
        }

        public static func decode(from data: Data) -> (TargetAddress, Data)? {
            guard !data.isEmpty else { return nil }
            let start = data.startIndex
            switch data[start] {
            case atypeV4:
                guard data.count >= 7 else { return nil }
                let host = Host.ipv4(data[start + 1], data[start + 2], data[start + 3], data[start + 4])
                let port = UInt16(data[start + 5]) << 8 | UInt16(data[start + 6])
                return (TargetAddress(host: host, port: port), Data(data[(start + 7)...]))
            case atypeV6:
                guard data.count >= 19 else { return nil }
                let bytes = Array(data[(start + 1)..<(start + 17)])
                let port = UInt16(data[start + 17]) << 8 | UInt16(data[start + 18])
                return (TargetAddress(host: .ipv6(bytes), port: port), Data(data[(start + 19)...]))
            default:
                return nil
            }
        }
    }
}

// MARK: - DNS resolution (A/AAAA via OS resolver, other qtypes via upstream UDP)

public enum UsbRelayDNS {
    public struct Question: Equatable, Sendable {
        public var id: UInt16
        public var flags: UInt16
        public var name: String
        public var qtype: UInt16
        public var qclass: UInt16
        public var questionBytes: Data
    }

    /// Parses the first question of a raw RFC 1035 DNS query packet.
    public static func parseQuestion(_ packet: Data) -> Question? {
        guard packet.count >= 12 else { return nil }
        let bytes = [UInt8](packet)
        let id = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        let flags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        let qdcount = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        guard qdcount >= 1 else { return nil }

        var offset = 12
        var labels: [String] = []
        while offset < bytes.count {
            let len = Int(bytes[offset])
            if len == 0 {
                offset += 1
                break
            }
            // Queries should not use pointers in QNAME, but reject malformed high bits.
            guard (len & 0xC0) == 0, offset + 1 + len <= bytes.count else { return nil }
            let labelData = bytes[(offset + 1)..<(offset + 1 + len)]
            guard let label = String(bytes: labelData, encoding: .utf8) else { return nil }
            labels.append(label)
            offset += 1 + len
        }
        guard offset + 4 <= bytes.count else { return nil }
        let qtype = UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        let qclass = UInt16(bytes[offset + 2]) << 8 | UInt16(bytes[offset + 3])
        let questionEnd = offset + 4
        return Question(
            id: id,
            flags: flags,
            name: labels.joined(separator: "."),
            qtype: qtype,
            qclass: qclass,
            questionBytes: Data(bytes[12..<questionEnd])
        )
    }

    /// Builds a minimal RFC 1035 error reply (e.g. NXDOMAIN=3, SERVFAIL=2, REFUSED=5).
    public static func errorReply(for query: Data, rcode: UInt8) -> Data {
        if let q = parseQuestion(query) {
            return buildReply(question: q, rcode: rcode, records: [])
        }
        guard query.count >= 2 else { return Data() }
        var out = Data(count: 12)
        out[0] = query[query.startIndex]
        out[1] = query[query.startIndex + 1]
        out[2] = 0x81 // QR=1, RD=1
        out[3] = 0x80 | (rcode & 0x0F) // RA=1, RCODE
        return out
    }

    /// Builds an RFC 1035 response containing A (4-byte) or AAAA (16-byte) RDATA records.
    public static func buildReply(question: Question, rcode: UInt8, records: [(type: UInt16, ttl: UInt32, rdata: Data)]) -> Data {
        var out = Data(capacity: 12 + question.questionBytes.count + records.count * 28)
        let rd = question.flags & 0x0100
        let respFlags: UInt16 = 0x8000 | rd | 0x0080 | UInt16(rcode & 0x0F)
        appendU16(&out, question.id)
        appendU16(&out, respFlags)
        appendU16(&out, 1) // QDCOUNT
        appendU16(&out, UInt16(records.count)) // ANCOUNT
        appendU16(&out, 0) // NSCOUNT
        appendU16(&out, 0) // ARCOUNT
        out.append(question.questionBytes)
        for rr in records {
            appendU16(&out, 0xC00C) // Name pointer to QNAME at offset 12
            appendU16(&out, rr.type)
            appendU16(&out, 1) // IN
            appendU32(&out, rr.ttl)
            appendU16(&out, UInt16(rr.rdata.count))
            out.append(rr.rdata)
        }
        return out
    }

    /// Resolves a raw RFC 1035 query: A/AAAA via OS `getaddrinfo`, all other
    /// qtypes (TXT for `sites.gizlet.io`, SRV, CNAME, etc.) via upstream UDP DNS.
    public static func resolve(_ query: Data) -> Data {
        guard let q = parseQuestion(query) else {
            return errorReply(for: query, rcode: 1) // FORMERR
        }
        if q.qclass == 1 && (q.qtype == 1 || q.qtype == 28) && !q.name.isEmpty {
            return resolveHost(q)
        }
        if let forwarded = forwardUDP(query) {
            return forwarded
        }
        return buildReply(question: q, rcode: 2, records: []) // SERVFAIL
    }

    private static func resolveHost(_ q: Question) -> Data {
        // Resolve with AF_UNSPEC so an IPv4-only hostname queried for AAAA (or vice
        // versa) returns NOERROR with zero answers instead of a false NXDOMAIN.
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(q.name, nil, &hints, &res)
        defer { if let res { freeaddrinfo(res) } }

        if rc != 0 {
            let rcode: UInt8
            if rc == EAI_NODATA {
                rcode = 0
            } else if rc == EAI_NONAME {
                rcode = 3
            } else {
                rcode = 2
            }
            return buildReply(question: q, rcode: rcode, records: [])
        }

        var records: [(type: UInt16, ttl: UInt32, rdata: Data)] = []
        var seen = Set<Data>()
        var cursor = res
        while let info = cursor {
            if q.qtype == 1, info.pointee.ai_family == AF_INET, let sa = info.pointee.ai_addr {
                let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var addr = sin.sin_addr.s_addr
                let rdata = withUnsafeBytes(of: &addr) { Data($0) }
                if seen.insert(rdata).inserted {
                    records.append((1, 60, rdata))
                }
            } else if q.qtype == 28, info.pointee.ai_family == AF_INET6, let sa = info.pointee.ai_addr {
                let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                var addr = sin6.sin6_addr
                let rdata = withUnsafeBytes(of: &addr) { Data($0) }
                if seen.insert(rdata).inserted {
                    records.append((28, 60, rdata))
                }
            }
            cursor = info.pointee.ai_next
            if records.count >= 16 { break }
        }
        return buildReply(question: q, rcode: 0, records: records)
    }

    /// Reads upstream DNS IPv4/IPv6 servers from `/etc/resolv.conf`, appending public fallbacks.
    static func upstreamServers(resolvConfPath: String = "/etc/resolv.conf") -> [String] {
        var servers: [String] = []
        if let content = try? String(contentsOfFile: resolvConfPath, encoding: .utf8) {
            for line in content.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("nameserver") else { continue }
                let parts = trimmed.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2 {
                    let ip = String(parts[1])
                    if !servers.contains(ip) { servers.append(ip) }
                }
            }
        }
        for fallback in ["1.1.1.1", "8.8.8.8"] where !servers.contains(fallback) {
            servers.append(fallback)
        }
        return servers
    }

    private static func forwardUDP(_ query: Data) -> Data? {
        for server in upstreamServers().prefix(3) {
            if let reply = queryUDPServer(server: server, port: 53, query: query, timeoutMs: 2500) {
                return reply
            }
        }
        return nil
    }

    private static func queryUDPServer(server: String, port: UInt16, query: Data, timeoutMs: Int32) -> Data? {
        var addr4 = sockaddr_in()
        var addr6 = sockaddr_in6()
        let isV4 = inet_pton(AF_INET, server, &addr4.sin_addr) == 1
        let isV6 = !isV4 && inet_pton(AF_INET6, server, &addr6.sin6_addr) == 1
        guard isV4 || isV6 else { return nil }

        let fd = Darwin.socket(isV4 ? AF_INET : AF_INET6, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var tv = timeval(tv_sec: Int(timeoutMs / 1000), tv_usec: Int32((timeoutMs % 1000) * 1000))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let sent: Int = query.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            if isV4 {
                addr4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr4.sin_family = sa_family_t(AF_INET)
                addr4.sin_port = port.bigEndian
                return withUnsafePointer(to: &addr4) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            } else {
                addr6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                addr6.sin6_family = sa_family_t(AF_INET6)
                addr6.sin6_port = port.bigEndian
                return withUnsafePointer(to: &addr6) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
            }
        }
        guard sent == query.count else { return nil }

        var buf = [UInt8](repeating: 0, count: 4096)
        let n = recv(fd, &buf, buf.count, 0)
        guard n >= 12 else { return nil }
        return Data(buf[0..<n])
    }

    private static func appendU16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v >> 8))
        data.append(UInt8(v & 0xFF))
    }

    private static func appendU32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8((v >> 24) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8(v & 0xFF))
    }
}

// MARK: - USB Gadget interface detection (02:67:7a OUI)

public struct UsbGadgetInterface: Equatable, Hashable, Sendable {
    public var name: String
    public var mac: String

    public init(name: String, mac: String) {
        self.name = name
        self.mac = mac
    }
}

public enum UsbInterfaceScanner {
    /// Scans active network interfaces for CDC-NCM gadget NICs carrying
    /// Gizlet's locally-administered OUI (`02:67:7a`).
    public static func scan() -> [UsbGadgetInterface] {
        var listPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&listPtr) == 0, let first = listPtr else { return [] }
        defer { freeifaddrs(first) }

        var found: [UsbGadgetInterface] = []
        var seen = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  Int32(addr.pointee.sa_family) == AF_LINK,
                  let namePtr = current.pointee.ifa_name else { continue }
            let name = String(cString: namePtr)
            let dl = addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { $0.pointee }
            let alen = Int(dl.sdl_alen)
            guard alen == 6 else { continue }
            let nlen = Int(dl.sdl_nlen)
            let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
            let raw = UnsafeRawPointer(addr)
            let macBytes = (0..<6).map { raw.load(fromByteOffset: dataOffset + nlen + $0, as: UInt8.self) }
            guard Array(macBytes.prefix(3)) == UsbRelayProto.macPrefix else { continue }
            guard seen.insert(name).inserted else { continue }
            let mac = macBytes.map { String(format: "%02x", $0) }.joined(separator: ":")
            found.append(UsbGadgetInterface(name: name, mac: mac))
        }
        return found.sorted { $0.name < $1.name }
    }

    /// Returns all IPv4 and IPv6 unicast addresses currently assigned to this Mac's interfaces.
    public static func localIPAddresses() -> Set<UsbRelayProto.TargetAddress.Host> {
        var listPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&listPtr) == 0, let first = listPtr else { return [] }
        defer { freeifaddrs(first) }

        var hosts = Set<UsbRelayProto.TargetAddress.Host>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr else { continue }
            switch Int32(addr.pointee.sa_family) {
            case AF_INET:
                let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let ip = sin.sin_addr.s_addr
                hosts.insert(.ipv4(UInt8(ip & 0xFF), UInt8((ip >> 8) & 0xFF), UInt8((ip >> 16) & 0xFF), UInt8((ip >> 24) & 0xFF)))
            case AF_INET6:
                var sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: &sin6.sin6_addr) { Array($0) }
                if bytes.count == 16 {
                    hosts.insert(.ipv6(bytes))
                }
            default:
                break
            }
        }
        return hosts
    }
}

// MARK: - USB HID Gamepad SDL mapping

public enum GizletUsbGamepad {
    public static let vendorID: UInt16 = 0x1D6B
    public static let productID: UInt16 = 0x0104
    public static let bcdDevice: UInt16 = 0x0200

    /// Matches the composite CDC-NCM + USB HID Gamepad exposed by Gizlet OS.
    public static func isMatch(vendor: UInt16, product: UInt16, version: UInt16, name: String) -> Bool {
        guard vendor == vendorID, product == productID else { return false }
        return version == bcdDevice || name.lowercased().hasPrefix("gizlet")
    }

    /// Standard SDL 2/3 controller mapping string matching Gizlet OS's 13-byte HID Gamepad report descriptor.
    public static func sdlMappingLine(guid: String, name: String, platform: String = "Mac OS X") -> String {
        let cleanName = name
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let label = cleanName.isEmpty ? "Gizlet Handheld" : cleanName
        return "\(guid),\(label),a:b0,b:b1,x:b2,y:b3,leftshoulder:b4,rightshoulder:b5,back:b8,start:b9,leftstick:b10,rightstick:b11,guide:b12,dpup:h0.1,dpright:h0.2,dpdown:h0.4,dpleft:h0.8,leftx:a0,lefty:a1,lefttrigger:a2,rightx:a3,righty:a4,righttrigger:a5,platform:\(platform),"
    }
}

// MARK: - Discovered USB handheld snapshot

public struct UsbHandheld: Equatable, Identifiable, Sendable {
    public var id: String
    public var hostname: String
    public var model: String
    public var signedIn: Bool
    public var keyPrefix: String?
    public var ipv4: String?
    public var ipv6LL: String?
    public var interfaceName: String?
    public var sharingInternet: Bool
    public var connected: Bool
    public var gamepadAvailable: Bool
    public var gamepadActive: Bool

    public init(id: String, hostname: String, model: String, signedIn: Bool, keyPrefix: String?,
                ipv4: String?, ipv6LL: String?, interfaceName: String?, sharingInternet: Bool, connected: Bool,
                gamepadAvailable: Bool = false, gamepadActive: Bool = false) {
        self.id = id
        self.hostname = hostname
        self.model = model
        self.signedIn = signedIn
        self.keyPrefix = keyPrefix
        self.ipv4 = ipv4
        self.ipv6LL = ipv6LL
        self.interfaceName = interfaceName
        self.sharingInternet = sharingInternet
        self.connected = connected
        self.gamepadAvailable = gamepadAvailable
        self.gamepadActive = gamepadActive
    }

    public var displayName: String {
        if !hostname.isEmpty { return hostname }
        if !model.isEmpty { return model }
        return "Gizlet USB"
    }

    /// Best HTTPS address for `HandheldLink`: prefers IPv4LL (`169.254.x.y`),
    /// falling back to scoped IPv6LL (`fe80::2%enX`).
    public var preferredAddress: String? {
        if let ipv4, !ipv4.isEmpty { return ipv4 }
        if let ipv6LL, !ipv6LL.isEmpty, let interfaceName, !interfaceName.isEmpty {
            return "\(ipv6LL)%\(interfaceName)"
        }
        return nil
    }
}

// MARK: - Relay session (single handheld TCP connection)

public final class UsbRelaySession: @unchecked Sendable {
    public enum Event: Sendable {
        case handshake(UsbRelayProto.HelloAck)
        case closed(String?)
    }

    private final class TcpStreamState {
        let id: UInt32
        let connection: NWConnection
        var opened = false
        var sendCredit: UInt32 = UsbRelayProto.initialWindow
        var reading = false
        var upstreamEof = false
        var downstreamEof = false
        var consumedSinceCredit: UInt32 = 0
        var connectTimer: DispatchWorkItem?

        init(id: UInt32, connection: NWConnection) {
            self.id = id
            self.connection = connection
        }
    }

    private final class UdpStreamState {
        let id: UInt32
        let fd: Int32
        let isV6: Bool
        let source: DispatchSourceRead
        var lastActivity: Date

        init(id: UInt32, fd: Int32, isV6: Bool, source: DispatchSourceRead) {
            self.id = id
            self.fd = fd
            self.isV6 = isV6
            self.source = source
            self.lastActivity = Date()
        }
    }

    private struct RelayConnectError: Error {
        let message: String
    }

    private final class FdCloser: @unchecked Sendable {
        private let lock = NSLock()
        private let fd: Int32
        private var remaining: Int

        init(fd: Int32, sources: Int) {
            self.fd = fd
            self.remaining = sources
        }

        func sourceCancelled() {
            let shouldClose: Bool = lock.withLock {
                remaining -= 1
                return remaining == 0
            }
            if shouldClose {
                Darwin.close(fd)
            }
        }
    }

    /// Non-blocking POSIX TCP socket for the handheld USB relay link.
    ///
    /// Uses `Darwin.socket`/`connect` with explicit `sin6_scope_id` and
    /// `IPV6_BOUND_IF` instead of `NWConnection` so Apple's `Network.framework`
    /// per-process `nw_association` cache cannot collapse `fe80::2%<iface>:4438`
    /// across different USB gadget interfaces or pin new devices to a stale
    /// unplugged interface path.
    private final class RelaySocket: @unchecked Sendable {
        private static let maxPendingWriteBytes = 16 * 1024 * 1024
        private static let maxReadsPerEvent = 16

        private let fd: Int32
        private let readSource: DispatchSourceRead
        private let writeSource: DispatchSourceWrite
        private let onReady: () -> Void
        private let onData: (Data) -> Void
        private let onError: (String?) -> Void

        private let lock = NSLock()
        private var closed = false
        private var readSourceSuspended = true
        private var writeSourceSuspended = true

        // Mutated strictly on the session's serial queue.
        private var connected: Bool
        private var writeBuffers: [Data] = []
        private var writeHeadIndex = 0
        private var writeOffset = 0
        private var pendingWriteBytes = 0

        private var isClosed: Bool { lock.withLock { closed } }
        private var hasPendingWrites: Bool { writeHeadIndex < writeBuffers.count }

        private init(
            fd: Int32,
            connected: Bool,
            queue: DispatchQueue,
            onReady: @escaping () -> Void,
            onData: @escaping (Data) -> Void,
            onError: @escaping (String?) -> Void
        ) {
            self.fd = fd
            self.connected = connected
            self.onReady = onReady
            self.onData = onData
            self.onError = onError

            let closer = FdCloser(fd: fd, sources: 2)
            let rs = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let ws = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
            rs.setCancelHandler { closer.sourceCancelled() }
            ws.setCancelHandler { closer.sourceCancelled() }
            self.readSource = rs
            self.writeSource = ws

            rs.setEventHandler { [weak self] in self?.handleReadReady() }
            ws.setEventHandler { [weak self] in self?.handleWriteReady() }
        }

        deinit {
            close()
        }

        static func open(
            endpoint: NWEndpoint,
            queue: DispatchQueue,
            onReady: @escaping () -> Void,
            onData: @escaping (Data) -> Void,
            onError: @escaping (String?) -> Void
        ) -> Result<RelaySocket, RelayConnectError> {
            let family: Int32
            let boundIfIndex: UInt32
            var storage = sockaddr_storage()
            let saLen: socklen_t

            switch endpoint {
            case .hostPort(host: .ipv4(let v4), port: let port):
                let bytes = v4.rawValue
                guard bytes.count == 4 else {
                    return .failure(RelayConnectError(message: "invalid IPv4 endpoint"))
                }
                family = AF_INET
                boundIfIndex = 0
                var sa = sockaddr_in()
                sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                sa.sin_family = sa_family_t(AF_INET)
                sa.sin_port = port.rawValue.bigEndian
                bytes.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(&sa.sin_addr, base, 4)
                    }
                }
                saLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                withUnsafeBytes(of: &sa) { raw in
                    withUnsafeMutableBytes(of: &storage) { dst in
                        dst.copyMemory(from: raw)
                    }
                }
            case .hostPort(host: .ipv6(let v6), port: let port):
                let bytes = v6.rawValue
                guard bytes.count == 16 else {
                    return .failure(RelayConnectError(message: "invalid IPv6 endpoint"))
                }
                let ifIdx: UInt32 = v6.interface.flatMap { $0.index > 0 ? UInt32($0.index) : nil } ?? 0
                if v6.isLinkLocal && ifIdx == 0 {
                    return .failure(RelayConnectError(message: "link-local IPv6 endpoint missing interface scope"))
                }
                family = AF_INET6
                boundIfIndex = ifIdx
                var sa = sockaddr_in6()
                sa.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                sa.sin6_family = sa_family_t(AF_INET6)
                sa.sin6_port = port.rawValue.bigEndian
                sa.sin6_scope_id = ifIdx
                bytes.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(&sa.sin6_addr, base, 16)
                    }
                }
                saLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
                withUnsafeBytes(of: &sa) { raw in
                    withUnsafeMutableBytes(of: &storage) { dst in
                        dst.copyMemory(from: raw)
                    }
                }
            default:
                return .failure(RelayConnectError(message: "unsupported USB relay endpoint"))
            }

            let fd = Darwin.socket(family, SOCK_STREAM, 0)
            guard fd >= 0 else {
                return .failure(RelayConnectError(message: String(cString: strerror(errno))))
            }

            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

            if family == AF_INET6 && boundIfIndex != 0 {
                var ifIdx = boundIfIndex
                if setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &ifIdx, socklen_t(MemoryLayout<UInt32>.size)) != 0 {
                    let err = errno
                    Darwin.close(fd)
                    return .failure(RelayConnectError(message: String(cString: strerror(err))))
                }
            }

            let flags = fcntl(fd, F_GETFL, 0)
            if flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0 {
                let err = errno
                Darwin.close(fd)
                return .failure(RelayConnectError(message: String(cString: strerror(err))))
            }

            let rc = withUnsafePointer(to: &storage) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.connect(fd, sa, saLen)
                }
            }
            let connectedImmediately: Bool
            if rc == 0 {
                connectedImmediately = true
            } else {
                let err = errno
                if err == EINPROGRESS || err == EINTR {
                    connectedImmediately = false
                } else {
                    Darwin.close(fd)
                    return .failure(RelayConnectError(message: String(cString: strerror(err))))
                }
            }

            return .success(RelaySocket(
                fd: fd,
                connected: connectedImmediately,
                queue: queue,
                onReady: onReady,
                onData: onData,
                onError: onError
            ))
        }

        func activate() {
            guard !isClosed else { return }
            if connected {
                resumeReadSourceIfNeeded()
                onReady()
            } else {
                resumeWriteSourceIfNeeded()
            }
        }

        func send(_ data: Data) {
            guard !isClosed, !data.isEmpty else { return }
            if pendingWriteBytes + data.count > Self.maxPendingWriteBytes {
                onError("relay write buffer overflow")
                return
            }
            writeBuffers.append(data)
            pendingWriteBytes += data.count
            if connected {
                flushWrites()
            }
        }

        func close() {
            let shouldCancel: Bool = lock.withLock {
                if closed { return false }
                closed = true
                if readSourceSuspended {
                    readSourceSuspended = false
                    readSource.resume()
                }
                if writeSourceSuspended {
                    writeSourceSuspended = false
                    writeSource.resume()
                }
                return true
            }
            guard shouldCancel else { return }
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            readSource.cancel()
            writeSource.cancel()
        }

        private func resumeReadSourceIfNeeded() {
            lock.withLock {
                guard !closed, readSourceSuspended else { return }
                readSourceSuspended = false
                readSource.resume()
            }
        }

        private func resumeWriteSourceIfNeeded() {
            lock.withLock {
                guard !closed, writeSourceSuspended else { return }
                writeSourceSuspended = false
                writeSource.resume()
            }
        }

        private func suspendWriteSourceIfNeeded() {
            lock.withLock {
                guard !closed, !writeSourceSuspended else { return }
                writeSourceSuspended = true
                writeSource.suspend()
            }
        }

        private func handleWriteReady() {
            guard !isClosed else { return }
            if !connected {
                var soErr: Int32 = 0
                var errLen = socklen_t(MemoryLayout<Int32>.size)
                let grc = getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &errLen)
                if grc != 0 || soErr != 0 {
                    let code = grc != 0 ? errno : soErr
                    onError(String(cString: strerror(code)))
                    return
                }
                connected = true
                resumeReadSourceIfNeeded()
                onReady()
                if !isClosed && !hasPendingWrites {
                    suspendWriteSourceIfNeeded()
                }
                return
            }
            flushWrites()
        }

        private func flushWrites() {
            guard !isClosed, connected else { return }
            while writeHeadIndex < writeBuffers.count {
                let buf = writeBuffers[writeHeadIndex]
                let remaining = buf.count - writeOffset
                if remaining <= 0 {
                    writeHeadIndex += 1
                    writeOffset = 0
                    continue
                }
                let sent: Int = buf.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return 0 }
                    return Darwin.send(fd, base.advanced(by: writeOffset), remaining, 0)
                }
                if sent > 0 {
                    writeOffset += sent
                    pendingWriteBytes -= sent
                    if writeOffset == buf.count {
                        writeHeadIndex += 1
                        writeOffset = 0
                    }
                } else if sent < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        if writeHeadIndex >= 32 {
                            writeBuffers.removeFirst(writeHeadIndex)
                            writeHeadIndex = 0
                        }
                        resumeWriteSourceIfNeeded()
                        return
                    }
                    onError(String(cString: strerror(err)))
                    return
                } else {
                    onError("relay socket closed during write")
                    return
                }
            }
            writeBuffers.removeAll(keepingCapacity: true)
            writeHeadIndex = 0
            writeOffset = 0
            pendingWriteBytes = 0
            suspendWriteSourceIfNeeded()
        }

        private func handleReadReady() {
            var buf = [UInt8](repeating: 0, count: 65_536)
            for _ in 0..<Self.maxReadsPerEvent {
                guard !isClosed else { return }
                let n = Darwin.recv(fd, &buf, buf.count, 0)
                if n > 0 {
                    onData(Data(buf[0..<n]))
                } else if n == 0 {
                    onError(nil)
                    return
                } else {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EAGAIN || err == EWOULDBLOCK { break }
                    onError(String(cString: strerror(err)))
                    return
                }
            }
        }
    }

    private let queue: DispatchQueue
    private let dnsQueue = DispatchQueue(label: "io.gizlet.macos.usb-relay.dns", attributes: .concurrent)
    private let endpoint: NWEndpoint
    private let hostName: String
    private let onEvent: @Sendable (Event) -> Void
    /// Internal test hook only: allows end-to-end loopback echo tests while
    /// keeping loopback/link-local blocking unconditionally enforced in production.
    var allowLoopbackForTests = false

    private var relaySocket: RelaySocket?
    private var decoder = UsbRelayProto.FrameDecoder()
    private var shareInternet: Bool
    private var closed = false
    private var handshakeReceived = false
    private var lastSeen = Date()
    private var pingSeq: UInt32 = 1
    private var timer: DispatchSourceTimer?
    private var tcpStreams: [UInt32: TcpStreamState] = [:]
    private var udpStreams: [UInt32: UdpStreamState] = [:]

    public init(endpoint: NWEndpoint, hostName: String, shareInternet: Bool,
                onEvent: @escaping @Sendable (Event) -> Void) {
        self.queue = DispatchQueue(label: "io.gizlet.macos.usb-relay.session.\(UUID().uuidString.prefix(8))")
        self.endpoint = endpoint
        self.hostName = hostName
        self.shareInternet = shareInternet
        self.onEvent = onEvent
    }

    deinit {
        timer?.cancel()
        closeAllForwardedStreams()
        relaySocket?.close()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.closed, self.relaySocket == nil else { return }
            let result = RelaySocket.open(
                endpoint: self.endpoint,
                queue: self.queue,
                onReady: { [weak self] in
                    self?.handleRelayReady()
                },
                onData: { [weak self] data in
                    self?.handleRelayData(data)
                },
                onError: { [weak self] reason in
                    self?.finish(reason: reason)
                }
            )
            switch result {
            case .success(let socket):
                self.relaySocket = socket
                socket.activate()
            case .failure(let error):
                self.finish(reason: error.message)
                return
            }

            // Guard against half-open connect hangs.
            self.queue.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, !self.closed, !self.handshakeReceived else { return }
                self.finish(reason: "handshake timeout")
            }
        }
    }

    private func handleRelayReady() {
        guard !closed else { return }
        lastSeen = Date()
        sendHello()
        startHeartbeat()
    }

    private func handleRelayData(_ data: Data) {
        guard !closed, !data.isEmpty else { return }
        lastSeen = Date()
        let frames = decoder.append(data)
        for frame in frames {
            guard !closed else { break }
            handleFrame(frame)
        }
    }

    public func setShareInternet(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            guard self.shareInternet != enabled else { return }
            self.shareInternet = enabled
            if !enabled {
                self.closeAllForwardedStreams()
            }
            if self.handshakeReceived, let frame = try? UsbRelayProto.Frame.policyUpdate(shareInternet: enabled) {
                self.sendFrame(frame)
            }
        }
    }

    public func setGamepadMode(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, !self.closed, self.handshakeReceived else { return }
            if let frame = try? UsbRelayProto.Frame.policyUpdate(shareInternet: self.shareInternet, gamepadMode: enabled) {
                self.sendFrame(frame)
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.finish(reason: nil)
        }
    }

    private func sendHello() {
        let hello = UsbRelayProto.Hello(host: hostName, os: "macos", shareInternet: shareInternet)
        if let frame = try? UsbRelayProto.Frame.hello(hello) {
            sendFrame(frame)
        }
    }

    private func startHeartbeat() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in
            guard let self, !self.closed else { return }
            if Date().timeIntervalSince(self.lastSeen) > 20 {
                self.finish(reason: "heartbeat timeout")
                return
            }
            self.cleanupIdleUdpStreams()
            self.sendFrame(.ping(self.pingSeq))
            self.pingSeq &+= 1
        }
        t.resume()
        timer = t
    }

    private func sendFrame(_ frame: UsbRelayProto.Frame) {
        guard !closed, let socket = relaySocket else { return }
        socket.send(frame.encode())
    }

    private func handleFrame(_ frame: UsbRelayProto.Frame) {
        switch frame.type {
        case UsbRelayProto.typeHelloAck:
            if let ack = try? JSONDecoder().decode(UsbRelayProto.HelloAck.self, from: frame.payload),
               ack.v == UsbRelayProto.protocolVersion {
                handshakeReceived = true
                onEvent(.handshake(ack))
            }
        case UsbRelayProto.typePing:
            sendFrame(.pong(frame.streamID))
        case UsbRelayProto.typePong:
            break
        case UsbRelayProto.typeTcpOpen:
            handleTcpOpen(streamID: frame.streamID, payload: frame.payload)
        case UsbRelayProto.typeTcpData:
            handleTcpData(streamID: frame.streamID, flags: frame.flags, payload: frame.payload)
        case UsbRelayProto.typeTcpWindow:
            handleTcpWindow(streamID: frame.streamID, payload: frame.payload)
        case UsbRelayProto.typeTcpClose:
            handleTcpClose(streamID: frame.streamID, flags: frame.flags)
        case UsbRelayProto.typeUdpDgram:
            handleUdpDgram(streamID: frame.streamID, payload: frame.payload)
        case UsbRelayProto.typeDnsQuery:
            handleDnsQuery(streamID: frame.streamID, payload: frame.payload)
        default:
            break
        }
    }

    // MARK: TCP forwarding

    private func handleTcpOpen(streamID: UInt32, payload: Data) {
        guard shareInternet else {
            sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackBlocked))
            return
        }
        guard let (target, _) = UsbRelayProto.TargetAddress.decode(from: payload) else {
            sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackErr))
            return
        }
        guard (allowLoopbackForTests || !target.isBlocked(localAddresses: UsbInterfaceScanner.localIPAddresses())),
              let nwPort = NWEndpoint.Port(rawValue: target.port) else {
            sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackBlocked))
            return
        }
        closeTcpStream(streamID: streamID)

        let nwHost: NWEndpoint.Host
        switch target.host {
        case let .ipv4(a, b, c, d):
            guard let v4 = IPv4Address(Data([a, b, c, d])) else {
                sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackErr))
                return
            }
            nwHost = .ipv4(v4)
        case let .ipv6(bytes):
            guard let v6 = IPv6Address(Data(bytes)) else {
                sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackErr))
                return
            }
            nwHost = .ipv6(v6)
        }

        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        let upstream = NWConnection(host: nwHost, port: nwPort, using: params)
        let state = TcpStreamState(id: streamID, connection: upstream)
        tcpStreams[streamID] = state

        let timeoutWork = DispatchWorkItem { [weak self, weak state] in
            guard let self, let state, self.tcpStreams[streamID] === state, !state.opened else { return }
            self.sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackErr))
            self.closeTcpStream(streamID: streamID)
        }
        state.connectTimer = timeoutWork
        queue.asyncAfter(deadline: .now() + 10, execute: timeoutWork)

        upstream.stateUpdateHandler = { [weak self, weak state] nwState in
            guard let self, let state, self.tcpStreams[streamID] === state else { return }
            switch nwState {
            case .ready:
                guard !state.opened else { return }
                state.connectTimer?.cancel()
                state.connectTimer = nil
                guard self.shareInternet else {
                    self.sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackBlocked))
                    self.closeTcpStream(streamID: streamID)
                    return
                }
                state.opened = true
                self.sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackOk))
                self.pumpTcpRead(state)
            case .failed:
                state.connectTimer?.cancel()
                if !state.opened {
                    self.sendFrame(.tcpOpenAck(streamID: streamID, status: UsbRelayProto.ackErr))
                } else {
                    self.sendFrame(.tcpClose(streamID: streamID, rst: true))
                }
                self.closeTcpStream(streamID: streamID)
            case .cancelled:
                state.connectTimer?.cancel()
            default:
                break
            }
        }
        upstream.start(queue: queue)
    }

    private func pumpTcpRead(_ state: TcpStreamState) {
        guard !closed, tcpStreams[state.id] === state, state.opened, !state.reading, !state.upstreamEof, state.sendCredit > 0 else { return }
        let maxLen = Int(min(UInt32(UsbRelayProto.maxChunk), state.sendCredit))
        state.reading = true
        state.connection.receive(minimumIncompleteLength: 1, maximumLength: maxLen) { [weak self, weak state] data, _, isComplete, error in
            guard let self, let state, !self.closed, self.tcpStreams[state.id] === state else { return }
            state.reading = false
            if let data, !data.isEmpty {
                let len = UInt32(data.count)
                state.sendCredit = state.sendCredit > len ? state.sendCredit - len : 0
                let eof = isComplete && error == nil
                self.sendFrame(.tcpData(streamID: state.id, data: data, fin: eof))
                if eof {
                    state.upstreamEof = true
                    if state.downstreamEof {
                        self.closeTcpStream(streamID: state.id)
                    }
                    return
                }
            } else if isComplete && error == nil {
                state.upstreamEof = true
                self.sendFrame(.tcpClose(streamID: state.id, rst: false))
                if state.downstreamEof {
                    self.closeTcpStream(streamID: state.id)
                }
                return
            }
            if error != nil {
                self.sendFrame(.tcpClose(streamID: state.id, rst: true))
                self.closeTcpStream(streamID: state.id)
                return
            }
            self.pumpTcpRead(state)
        }
    }

    private func handleTcpData(streamID: UInt32, flags: UInt8, payload: Data) {
        guard let state = tcpStreams[streamID], !state.downstreamEof else { return }
        let fin = (flags & UsbRelayProto.flagFin) != 0
        guard !payload.isEmpty || fin else { return }
        if fin { state.downstreamEof = true }
        let content: Data? = payload.isEmpty ? nil : payload
        state.connection.send(content: content, contentContext: fin ? .finalMessage : .defaultMessage,
                              isComplete: fin, completion: .contentProcessed { [weak self, weak state] error in
            guard let self, let state, !self.closed, self.tcpStreams[streamID] === state else { return }
            if error != nil {
                self.sendFrame(.tcpClose(streamID: streamID, rst: true))
                self.closeTcpStream(streamID: streamID)
                return
            }
            state.consumedSinceCredit &+= UInt32(payload.count)
            if state.consumedSinceCredit >= UsbRelayProto.windowUpdateThreshold {
                let credit = state.consumedSinceCredit
                state.consumedSinceCredit = 0
                self.sendFrame(.tcpWindow(streamID: streamID, credit: credit))
            }
            if state.downstreamEof && state.upstreamEof {
                self.closeTcpStream(streamID: streamID)
            }
        })
    }

    private func handleTcpClose(streamID: UInt32, flags: UInt8) {
        guard let state = tcpStreams[streamID] else { return }
        if (flags & UsbRelayProto.flagRst) != 0 || state.upstreamEof {
            closeTcpStream(streamID: streamID)
            return
        }
        guard !state.downstreamEof else { return }
        state.downstreamEof = true
        state.connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                              completion: .contentProcessed { [weak self, weak state] _ in
            guard let self, let state, !self.closed, self.tcpStreams[streamID] === state else { return }
            if state.upstreamEof {
                self.closeTcpStream(streamID: streamID)
            }
        })
    }

    private func handleTcpWindow(streamID: UInt32, payload: Data) {
        guard let state = tcpStreams[streamID], payload.count >= 4 else { return }
        let s = payload.startIndex
        let credit = (UInt32(payload[s]) << 24) | (UInt32(payload[s + 1]) << 16)
            | (UInt32(payload[s + 2]) << 8) | UInt32(payload[s + 3])
        state.sendCredit = state.sendCredit.addingReportingOverflow(credit).overflow ? UInt32.max : state.sendCredit + credit
        pumpTcpRead(state)
    }

    private func closeTcpStream(streamID: UInt32) {
        guard let state = tcpStreams.removeValue(forKey: streamID) else { return }
        state.connectTimer?.cancel()
        state.connectTimer = nil
        state.connection.stateUpdateHandler = nil
        state.connection.cancel()
    }

    // MARK: UDP forwarding

    private func handleUdpDgram(streamID: UInt32, payload: Data) {
        guard shareInternet else { return }
        guard let (target, dgram) = UsbRelayProto.TargetAddress.decode(from: payload),
              (allowLoopbackForTests || !target.isBlocked(localAddresses: UsbInterfaceScanner.localIPAddresses())) else { return }
        let isV6: Bool
        switch target.host {
        case .ipv4: isV6 = false
        case .ipv6: isV6 = true
        }

        let state: UdpStreamState
        if let existing = udpStreams[streamID], existing.isV6 == isV6 {
            state = existing
            state.lastActivity = Date()
        } else {
            closeUdpStream(streamID: streamID)
            guard let created = openUdpStream(streamID: streamID, isV6: isV6) else { return }
            udpStreams[streamID] = created
            state = created
        }

        dgram.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            switch target.host {
            case let .ipv4(a, b, c, d):
                var sa = sockaddr_in()
                sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                sa.sin_family = sa_family_t(AF_INET)
                sa.sin_port = target.port.bigEndian
                sa.sin_addr.s_addr = in_addr_t(UInt32(a) | (UInt32(b) << 8) | (UInt32(c) << 16) | (UInt32(d) << 24))
                _ = withUnsafePointer(to: &sa) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                        sendto(state.fd, base, raw.count, 0, p, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            case let .ipv6(bytes):
                var sa = sockaddr_in6()
                sa.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                sa.sin6_family = sa_family_t(AF_INET6)
                sa.sin6_port = target.port.bigEndian
                _ = bytes.withUnsafeBytes { memcpy(&sa.sin6_addr, $0.baseAddress!, min(16, $0.count)) }
                _ = withUnsafePointer(to: &sa) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                        sendto(state.fd, base, raw.count, 0, p, socklen_t(MemoryLayout<sockaddr_in6>.size))
                    }
                }
            }
        }
    }

    private func openUdpStream(streamID: UInt32, isV6: Bool) -> UdpStreamState? {
        let fd = Darwin.socket(isV6 ? AF_INET6 : AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let state = UdpStreamState(id: streamID, fd: fd, isV6: isV6, source: source)
        source.setEventHandler { [weak self, weak state] in
            guard let self, let state, !self.closed, self.udpStreams[streamID] === state else { return }
            var buf = [UInt8](repeating: 0, count: 65_000)
            while true {
                var storage = sockaddr_storage()
                var slen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let n = withUnsafeMutablePointer(to: &storage) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, &buf, buf.count, 0, sa, &slen)
                    }
                }
                if n < 0 { break }
                state.lastActivity = Date()
                guard let remote = Self.decodeSockaddr(&storage) else { continue }
                let data = Data(buf[0..<n])
                let maxPayload = UsbRelayProto.maxPayload - 19
                if data.count <= maxPayload {
                    self.sendFrame(.udpDgram(streamID: streamID, address: remote, data: data))
                }
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        return state
    }

    private static func decodeSockaddr(_ storage: inout sockaddr_storage) -> UsbRelayProto.TargetAddress? {
        switch Int32(storage.ss_family) {
        case AF_INET:
            let sin = withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee } }
            let ip = sin.sin_addr.s_addr
            let a = UInt8(ip & 0xFF)
            let b = UInt8((ip >> 8) & 0xFF)
            let c = UInt8((ip >> 16) & 0xFF)
            let d = UInt8((ip >> 24) & 0xFF)
            return UsbRelayProto.TargetAddress(host: .ipv4(a, b, c, d), port: UInt16(bigEndian: sin.sin_port))
        case AF_INET6:
            var sin6 = withUnsafePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee } }
            let bytes = withUnsafeBytes(of: &sin6.sin6_addr) { Array($0) }
            return UsbRelayProto.TargetAddress(host: .ipv6(bytes), port: UInt16(bigEndian: sin6.sin6_port))
        default:
            return nil
        }
    }

    private func closeUdpStream(streamID: UInt32) {
        guard let state = udpStreams.removeValue(forKey: streamID) else { return }
        state.source.cancel()
    }

    private func cleanupIdleUdpStreams() {
        let now = Date()
        for (id, state) in udpStreams where now.timeIntervalSince(state.lastActivity) > 60 {
            closeUdpStream(streamID: id)
        }
    }

    // MARK: DNS forwarding

    private func handleDnsQuery(streamID: UInt32, payload: Data) {
        guard shareInternet else {
            let reply = UsbRelayDNS.errorReply(for: payload, rcode: 5) // REFUSED
            if !reply.isEmpty { sendFrame(.dnsReply(streamID: streamID, rawPacket: reply)) }
            return
        }
        dnsQueue.async { [weak self] in
            let reply = UsbRelayDNS.resolve(payload)
            guard !reply.isEmpty else { return }
            self?.queue.async { [weak self] in
                guard let self, !self.closed else { return }
                self.sendFrame(.dnsReply(streamID: streamID, rawPacket: reply))
            }
        }
    }

    private func closeAllForwardedStreams() {
        for id in Array(tcpStreams.keys) { closeTcpStream(streamID: id) }
        for id in Array(udpStreams.keys) { closeUdpStream(streamID: id) }
    }

    private func finish(reason: String?) {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        timer = nil
        closeAllForwardedStreams()
        relaySocket?.close()
        relaySocket = nil
        onEvent(.closed(reason))
    }
}

// MARK: - USB Handheld Monitor (Bonjour + 02:67:7a interface fallback)

/// Watches for Gizlet handhelds plugged in over USB (CDC-NCM) exclusively on
/// verified `02:67:7a` USB gadget interfaces (`fe80::2%<iface>:4438`), keeping
/// one live `UsbRelaySession` per attached handheld. Non-USB LAN peers are
/// never connected automatically.
public final class UsbHandheldMonitor: @unchecked Sendable {
    private struct Entry {
        var id: String
        var endpoint: NWEndpoint
        var interfaceName: String
        var mac: String
        var interfaceIndex: Int
        var session: UsbRelaySession?
        var sessionID: UUID?
        var ack: UsbRelayProto.HelloAck?
        var nextRetry: Date = .distantPast
    }

    private let queue = DispatchQueue(label: "io.gizlet.macos.usb-monitor")
    private let hostName: String
    private let onChange: @Sendable ([UsbHandheld]) -> Void

    private var running = false
    private var shareInternet: Bool
    private var pathMonitor: NWPathMonitor?
    private var scanTimer: DispatchSourceTimer?
    private var entries: [String: Entry] = [:]

    public init(hostName: String, shareInternet: Bool = true, onChange: @escaping @Sendable ([UsbHandheld]) -> Void) {
        self.hostName = hostName
        self.shareInternet = shareInternet
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.running else { return }
            self.running = true

            let pm = NWPathMonitor()
            pm.pathUpdateHandler = { [weak self] _ in
                self?.reconcile()
            }
            pm.start(queue: self.queue)
            self.pathMonitor = pm

            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 2)
            t.setEventHandler { [weak self] in self?.reconcile() }
            t.resume()
            self.scanTimer = t
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self, self.running else { return }
            self.running = false
            self.pathMonitor?.cancel()
            self.pathMonitor = nil
            self.scanTimer?.cancel()
            self.scanTimer = nil
            for entry in self.entries.values { entry.session?.stop() }
            self.entries.removeAll()
            self.emit()
        }
    }

    public func setShareInternet(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.shareInternet = enabled
            for entry in self.entries.values {
                entry.session?.setShareInternet(enabled)
            }
            self.emit()
        }
    }

    public func setGamepadMode(id: String, enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.entries[id]?.session?.setGamepadMode(enabled)
        }
    }

    private func reconcile() {
        guard running else { return }
        let ifaces = UsbInterfaceScanner.scan()
        var desired: [String: (endpoint: NWEndpoint, iface: String, mac: String, index: Int)] = [:]

        // Connect strictly to verified 02:67:7a CDC-NCM USB gadget interfaces
        // via deterministic link-local fe80::2%<iface>:4438.
        for iface in ifaces {
            if let v6 = IPv6Address("\(UsbRelayProto.defaultIPv6LL)%\(iface.name)"),
               let nwIface = v6.interface, nwIface.index > 0,
               let port = NWEndpoint.Port(rawValue: UsbRelayProto.port) {
                let id = "if:\(iface.name)"
                desired[id] = (.hostPort(host: .ipv6(v6), port: port), iface.name, iface.mac, nwIface.index)
            }
        }

        // Tear down entries that disappeared.
        var changed = false
        for id in Array(entries.keys) where desired[id] == nil {
            entries[id]?.session?.stop()
            entries.removeValue(forKey: id)
            changed = true
        }

        let now = Date()
        for (id, target) in desired {
            var entry: Entry
            if var existing = entries[id] {
                // If macOS reused the interface name for a freshly plugged handheld
                // (different MAC or kernel interface index), replace the old session
                // immediately instead of waiting for heartbeat timeout.
                if existing.mac != target.mac || existing.interfaceIndex != target.index {
                    existing.session?.stop()
                    existing.session = nil
                    existing.sessionID = nil
                    existing.ack = nil
                    existing.nextRetry = .distantPast
                    changed = true
                }
                existing.endpoint = target.endpoint
                existing.interfaceName = target.iface
                existing.mac = target.mac
                existing.interfaceIndex = target.index
                entry = existing
            } else {
                entry = Entry(
                    id: id,
                    endpoint: target.endpoint,
                    interfaceName: target.iface,
                    mac: target.mac,
                    interfaceIndex: target.index
                )
            }

            if entry.session == nil, now >= entry.nextRetry {
                let sid = UUID()
                let session = UsbRelaySession(
                    endpoint: target.endpoint,
                    hostName: hostName,
                    shareInternet: shareInternet
                ) { [weak self] event in
                    self?.handleSessionEvent(id: id, sessionID: sid, event: event)
                }
                entry.session = session
                entry.sessionID = sid
                entries[id] = entry
                session.start()
            } else {
                entries[id] = entry
            }
        }
        if changed { emit() }
    }

    private func handleSessionEvent(id: String, sessionID: UUID, event: UsbRelaySession.Event) {
        queue.async { [weak self] in
            guard let self, self.running, var entry = self.entries[id], entry.sessionID == sessionID else { return }
            switch event {
            case .handshake(let ack):
                entry.ack = ack
                self.entries[id] = entry
                self.emit()
            case .closed:
                entry.session = nil
                entry.sessionID = nil
                entry.ack = nil
                entry.nextRetry = Date().addingTimeInterval(2)
                self.entries[id] = entry
                self.emit()
            }
        }
    }

    private func emit() {
        let list: [UsbHandheld] = entries.values.compactMap { entry in
            guard let ack = entry.ack else { return nil }
            let prefix = ack.keyPrefix.isEmpty ? nil : ack.keyPrefix.lowercased()
            return UsbHandheld(
                id: entry.id,
                hostname: ack.hostname,
                model: ack.model,
                signedIn: ack.signedIn,
                keyPrefix: prefix,
                ipv4: ack.ipv4,
                ipv6LL: ack.ipv6LL,
                interfaceName: entry.interfaceName,
                sharingInternet: shareInternet,
                connected: true,
                gamepadAvailable: ack.gamepadAvailable,
                gamepadActive: ack.gamepadActive
            )
        }
        .sorted { $0.id < $1.id }
        onChange(list)
    }
}
