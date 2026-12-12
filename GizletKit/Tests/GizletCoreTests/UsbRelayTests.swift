import Darwin
import Foundation
@testable import GizletCore
import Network
import Testing

struct UsbRelayTests {
    @Test func frameRoundTripAndFragmentedDecode() throws {
        let hello = UsbRelayProto.Hello(host: "Yan's Mac", os: "macos", shareInternet: true)
        let f1 = try UsbRelayProto.Frame.hello(hello)
        let f2 = UsbRelayProto.Frame.tcpData(streamID: 42, data: Data("hello usb".utf8), fin: true)
        let f3 = UsbRelayProto.Frame.ping(9)

        var wire = Data()
        wire.append(f1.encode())
        wire.append(f2.encode())
        wire.append(f3.encode())

        var decoder = UsbRelayProto.FrameDecoder()
        var decoded: [UsbRelayProto.Frame] = []
        // Feed byte-by-byte to stress framing boundaries.
        for byte in wire {
            decoded.append(contentsOf: decoder.append(Data([byte])))
        }
        #expect(decoded == [f1, f2, f3])
        let decodedHello = try JSONDecoder().decode(UsbRelayProto.Hello.self, from: decoded[0].payload)
        #expect(decodedHello == hello)
    }

    @Test func targetAddressEncodeDecodeAndSecurityBlocking() throws {
        let pubV4 = UsbRelayProto.TargetAddress(host: .ipv4(1, 1, 1, 1), port: 443)
        let (decV4, remV4) = try #require(UsbRelayProto.TargetAddress.decode(from: pubV4.encode() + Data([0xAA, 0xBB])))
        #expect(decV4 == pubV4)
        #expect(remV4 == Data([0xAA, 0xBB]))
        #expect(!pubV4.isBlocked)

        // Loopback, unspecified, and link-local must be blocked.
        #expect(UsbRelayProto.TargetAddress(host: .ipv4(127, 0, 0, 1), port: 80).isBlocked)
        #expect(UsbRelayProto.TargetAddress(host: .ipv4(127, 5, 6, 7), port: 443).isBlocked)
        #expect(UsbRelayProto.TargetAddress(host: .ipv4(0, 0, 0, 0), port: 53).isBlocked)
        #expect(UsbRelayProto.TargetAddress(host: .ipv4(169, 254, 1, 2), port: 443).isBlocked)

        let v6Loopback = UsbRelayProto.TargetAddress(host: .ipv6([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]), port: 80)
        let v6LinkLocal = UsbRelayProto.TargetAddress(host: .ipv6([0xFE, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]), port: 443)
        let v6MappedLoopback = UsbRelayProto.TargetAddress(host: .ipv6([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 127, 0, 0, 1]), port: 80)
        let v6Public = UsbRelayProto.TargetAddress(host: .ipv6([0x26, 0x06, 0x47, 0x00, 0x47, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0x11, 0x11]), port: 443)
        #expect(v6Loopback.isBlocked)
        #expect(v6LinkLocal.isBlocked)
        #expect(v6MappedLoopback.isBlocked)
        #expect(!v6Public.isBlocked)

        let (decV6, remV6) = try #require(UsbRelayProto.TargetAddress.decode(from: v6Public.encode()))
        #expect(decV6 == v6Public)
        #expect(remV6.isEmpty)

        // Locally assigned host interface addresses (and IPv4-mapped forms) must also be blocked.
        let hostLan: UsbRelayProto.TargetAddress.Host = .ipv4(192, 168, 1, 50)
        let locals: Set<UsbRelayProto.TargetAddress.Host> = [hostLan]
        #expect(UsbRelayProto.TargetAddress(host: hostLan, port: 8080).isBlocked(localAddresses: locals))
        let mappedHostLan = UsbRelayProto.TargetAddress(host: .ipv6([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 192, 168, 1, 50]), port: 8080)
        #expect(mappedHostLan.isBlocked(localAddresses: locals))
        #expect(!pubV4.isBlocked(localAddresses: locals))
    }

    @Test func dnsQueryParsingAndSynthesis() throws {
        // RFC 1035 query for "localhost" type A (1), class IN (1), ID 0x1234, RD=1.
        let query = Data([
            0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x09, 0x6c, 0x6f, 0x63, 0x61, 0x6c, 0x68, 0x6f, 0x73, 0x74, 0x00,
            0x00, 0x01, 0x00, 0x01,
        ])
        let q = try #require(UsbRelayDNS.parseQuestion(query))
        #expect(q.id == 0x1234)
        #expect(q.name == "localhost")
        #expect(q.qtype == 1)
        #expect(q.qclass == 1)

        let reply = UsbRelayDNS.resolve(query)
        #expect(reply.count >= 12 + q.questionBytes.count + 16)
        #expect(reply[0] == 0x12 && reply[1] == 0x34)
        #expect((reply[2] & 0x80) == 0x80) // QR=1
        #expect((reply[3] & 0x0F) == 0) // NOERROR
        let ancount = UInt16(reply[6]) << 8 | UInt16(reply[7])
        #expect(ancount >= 1)

        let refused = UsbRelayDNS.errorReply(for: query, rcode: 5)
        #expect((refused[3] & 0x0F) == 5)
    }

    @Test func baseURLEscapesScopedIPv6Zone() {
        #expect(HandheldLink.baseURL("169.254.10.2")?.absoluteString == "https://169.254.10.2")
        #expect(HandheldLink.baseURL("fe80::2%en7")?.absoluteString == "https://[fe80::2%25en7]")
    }

    @Test func endToEndRelaySessionBlocksLoopbackAndForwardsTcpAndPolicy() async throws {
        // Start a mock handheld relay server on 127.0.0.1:0.
        let (relayPort, serverResult) = try startMockHandheldRelay(blockedPort: 8080)

        let ackBox = Box<UsbRelayProto.HelloAck?>(nil)
        let session = UsbRelaySession(
            endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: relayPort)!),
            hostName: "Test Mac",
            shareInternet: true
        ) { event in
            if case .handshake(let ack) = event {
                ackBox.value = ack
            }
        }
        session.start()
        defer { session.stop() }

        let outcome = try await serverResult.value
        #expect(outcome.hello.host == "Test Mac")
        #expect(outcome.hello.shareInternet == true)
        #expect(outcome.blockedStatus == UsbRelayProto.ackBlocked)
        #expect(outcome.pongStreamID == 77)
        #expect(ackBox.value?.hostname == "r36-test")
    }

    @Test func endToEndRelaySessionForwardsEchoWhenAllowedForTest() async throws {
        let echoPort = try startEchoServer()
        let (relayPort, serverResult) = try startEchoRelayCheck(echoPort: echoPort)

        let session = UsbRelaySession(
            endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: relayPort)!),
            hostName: "Test Mac",
            shareInternet: true
        ) { _ in }
        session.allowLoopbackForTests = true
        session.start()
        defer { session.stop() }

        let echoed = try await serverResult.value
        #expect(echoed == Data("ping-over-usb-relay".utf8))
    }

    // MARK: Test helpers

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T
        init(_ value: T) { storage = value }
        var value: T {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }

    private struct MockRelayOutcome: Sendable {
        var hello: UsbRelayProto.Hello
        var blockedStatus: UInt8
        var pongStreamID: UInt32
    }

    private func startEchoServer() throws -> UInt16 {
        let fd = try bindLoopbackTCP()
        let port = boundPort(fd)
        DispatchQueue.global().async {
            defer { Darwin.close(fd) }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { Darwin.close(client) }
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = recv(client, &buf, buf.count, 0)
                if n <= 0 { break }
                _ = send(client, &buf, n, 0)
            }
        }
        return port
    }

    private func startMockHandheldRelay(blockedPort: UInt16) throws -> (UInt16, Task<MockRelayOutcome, Error>) {
        let fd = try bindLoopbackTCP()
        let port = boundPort(fd)
        let task = Task.detached { () throws -> MockRelayOutcome in
            defer { Darwin.close(fd) }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { throw NSError(domain: "test", code: 1) }
            defer { Darwin.close(client) }

            var queue: [UsbRelayProto.Frame] = []
            var decoder = UsbRelayProto.FrameDecoder()
            func nextFrame() throws -> UsbRelayProto.Frame {
                if !queue.isEmpty { return queue.removeFirst() }
                while true {
                    var buf = [UInt8](repeating: 0, count: 4096)
                    let n = recv(client, &buf, buf.count, 0)
                    guard n > 0 else { throw NSError(domain: "test", code: 2) }
                    queue.append(contentsOf: decoder.append(Data(buf[0..<n])))
                    if !queue.isEmpty { return queue.removeFirst() }
                }
            }
            func writeFrame(_ f: UsbRelayProto.Frame) throws {
                let d = f.encode()
                try d.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    let sent = send(client, base, raw.count, 0)
                    guard sent == raw.count else { throw NSError(domain: "test", code: 3) }
                }
            }

            let helloFrame = try nextFrame()
            #expect(helloFrame.type == UsbRelayProto.typeHello)
            let hello = try JSONDecoder().decode(UsbRelayProto.Hello.self, from: helloFrame.payload)

            let ack = UsbRelayProto.HelloAck(
                hostname: "r36-test", model: "R36MAX2", signedIn: false,
                keyPrefix: "", ipv4: "169.254.1.2", ipv6LL: "fe80::2"
            )
            try writeFrame(try .helloAck(ack))

            // Attempt TCP_OPEN to 127.0.0.1:blockedPort -> must receive ACK_BLOCKED.
            let target = UsbRelayProto.TargetAddress(host: .ipv4(127, 0, 0, 1), port: blockedPort)
            try writeFrame(UsbRelayProto.Frame(type: UsbRelayProto.typeTcpOpen, streamID: 1, payload: target.encode()))
            var blockedStatus: UInt8 = 255
            while true {
                let f = try nextFrame()
                if f.type == UsbRelayProto.typeTcpOpenAck && f.streamID == 1 {
                    blockedStatus = f.payload.first ?? 255
                    break
                }
            }

            // Verify PING -> PONG round-trip.
            try writeFrame(.ping(77))
            var pongID: UInt32 = 0
            while true {
                let f = try nextFrame()
                if f.type == UsbRelayProto.typePong {
                    pongID = f.streamID
                    break
                }
            }
            return MockRelayOutcome(hello: hello, blockedStatus: blockedStatus, pongStreamID: pongID)
        }
        return (port, task)
    }

    private func startEchoRelayCheck(echoPort: UInt16) throws -> (UInt16, Task<Data, Error>) {
        let fd = try bindLoopbackTCP()
        let port = boundPort(fd)
        let task = Task.detached { () throws -> Data in
            defer { Darwin.close(fd) }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { throw NSError(domain: "test", code: 10) }
            defer { Darwin.close(client) }

            var queue: [UsbRelayProto.Frame] = []
            var decoder = UsbRelayProto.FrameDecoder()
            func nextFrame() throws -> UsbRelayProto.Frame {
                if !queue.isEmpty { return queue.removeFirst() }
                while true {
                    var buf = [UInt8](repeating: 0, count: 4096)
                    let n = recv(client, &buf, buf.count, 0)
                    guard n > 0 else { throw NSError(domain: "test", code: 11) }
                    queue.append(contentsOf: decoder.append(Data(buf[0..<n])))
                    if !queue.isEmpty { return queue.removeFirst() }
                }
            }
            func writeFrame(_ f: UsbRelayProto.Frame) throws {
                let d = f.encode()
                try d.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    let sent = send(client, base, raw.count, 0)
                    guard sent == raw.count else { throw NSError(domain: "test", code: 12) }
                }
            }

            _ = try nextFrame() // HELLO
            try writeFrame(try .helloAck(UsbRelayProto.HelloAck(
                hostname: "r36-echo", model: "R36S", signedIn: false, keyPrefix: "", ipv4: nil, ipv6LL: "fe80::2"
            )))

            let target = UsbRelayProto.TargetAddress(host: .ipv4(127, 0, 0, 1), port: echoPort)
            try writeFrame(UsbRelayProto.Frame(type: UsbRelayProto.typeTcpOpen, streamID: 5, payload: target.encode()))
            while true {
                let f = try nextFrame()
                if f.type == UsbRelayProto.typeTcpOpenAck && f.streamID == 5 {
                    #expect(f.payload.first == UsbRelayProto.ackOk)
                    break
                }
            }

            let payload = Data("ping-over-usb-relay".utf8)
            try writeFrame(.tcpData(streamID: 5, data: payload, fin: false))
            var received = Data()
            while received.count < payload.count {
                let f = try nextFrame()
                if f.type == UsbRelayProto.typeTcpData && f.streamID == 5 {
                    received.append(f.payload)
                }
            }
            try writeFrame(.tcpClose(streamID: 5))
            return received
        }
        return (port, task)
    }

    private func bindLoopbackTCP() throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "socket", code: Int(errno)) }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        sa.sin_port = 0
        sa.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &sa) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "bind", code: Int(errno))
        }
        return fd
    }

    private func boundPort(_ fd: Int32) -> UInt16 {
        var sa = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &sa) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        return UInt16(bigEndian: sa.sin_port)
    }
}
