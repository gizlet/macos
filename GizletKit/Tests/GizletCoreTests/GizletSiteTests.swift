import Darwin
import Foundation
@testable import GizletCore
import Testing

/// Isolated URLProtocol stub for GizletSiteTests so parallel test suites sharing StubProtocol are unaffected.
private final class SiteStubProtocol: URLProtocol {
    struct Response {
        var status: Int
        var body: Data
        var delayNs: UInt64 = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedResponses: [String: Response] = [:]
    nonisolated(unsafe) private static var storedRequests: [URLRequest] = []

    static var responses: [String: Response] {
        get { lock.withLock { storedResponses } }
        set { lock.withLock { storedResponses = newValue } }
    }

    static var requests: [URLRequest] {
        get { lock.withLock { storedRequests } }
        set { lock.withLock { storedRequests = newValue } }
    }

    static func session(_ responses: [String: Response]) -> URLSession {
        lock.withLock {
            storedResponses = responses
            storedRequests = []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SiteStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var cancelled = false

    override func startLoading() {
        let key = request.url!.absoluteString
        let stub = Self.lock.withLock { () -> Response? in
            Self.storedRequests.append(request)
            return Self.storedResponses[key]
        }
        guard let stub else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let deliver = { [weak self] in
            guard let self, !self.cancelled else { return }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: stub.body)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if stub.delayNs > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(stub.delayNs)), execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {
        cancelled = true
    }
}

@Suite(.serialized) struct GizletSiteTests {
    @Test func parsesDoHTXTWithConcatenatedSegmentsAndSeparators() throws {
        let json = """
            {"Status":0,"TC":false,"Answer":[
                {"name":"sites.gizlet.io.","type":16,"data":"\\"cn: giz\\" \\"let.cc, JP: jp.gizlet.io; kr: kr.gizlet.io\\nus: \\""}
            ]}
            """
        let table = try #require(SiteMirrorTable.parseDoHResponse(Data(json.utf8)))
        #expect(table.discovered)
        #expect(table.host(for: "cn") == "gizlet.cc")
        #expect(table.host(for: "CN") == "gizlet.cc")
        #expect(table.host(for: "jp") == "jp.gizlet.io")
        #expect(table.host(for: "kr") == "kr.gizlet.io")
        #expect(table.host(for: "us") == "gizlet.io")
        #expect(table.host(for: "hk") == "gizlet.io")
        #expect(table.host(for: nil) == "gizlet.io")
        #expect(table.isOfficial("gizlet.io"))
        #expect(table.isOfficial("GIZLET.CC"))
        #expect(table.isOfficial("jp.gizlet.io"))
        #expect(!table.isOfficial("evil.example"))
        #expect(table.hosts == ["gizlet.io", "gizlet.cc", "jp.gizlet.io", "kr.gizlet.io"])

        // Unquoted TXT presentation text is also accepted.
        let unquoted = #"{"Status":0,"Answer":[{"name":"SITES.GIZLET.IO","type":16,"data":"cn: gizlet.cc"}]}"#
        #expect(SiteMirrorTable.parseDoHResponse(Data(unquoted.utf8))?.host(for: "cn") == "gizlet.cc")
    }

    @Test func rejectsInvalidOrAmbiguousDoHResponses() {
        let badResponses = [
            // Non-zero DNS status.
            #"{"Status":3,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: gizlet.cc"}]}"#,
            // Truncated response.
            #"{"Status":0,"TC":true,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: gizlet.cc"}]}"#,
            // Foreign answer name.
            #"{"Status":0,"Answer":[{"name":"other.example.","type":16,"data":"cn: other.example"}]}"#,
            // Wrong RR type (A instead of TXT).
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":1,"data":"cn: gizlet.cc"}]}"#,
            // Multiple TXT answers.
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: gizlet.cc"},{"name":"sites.gizlet.io.","type":16,"data":"jp: jp.gizlet.io"}]}"#,
            // Duplicate country code (case-insensitive).
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: gizlet.cc, CN: other.example"}]}"#,
            // Invalid domain syntax (userinfo, IPv4, path, leading hyphen, single-label).
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: user@mirror.example"}]}"#,
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: 127.0.0.1"}]}"#,
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: mirror.example/api"}]}"#,
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: -mirror.example"}]}"#,
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: localhost"}]}"#,
            // Invalid 2-letter code.
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"chn: gizlet.cc"}]}"#,
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"c1: gizlet.cc"}]}"#,
            // Malformed quoted segments.
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"\"cn: gizlet.cc"}]}"#,
            #"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"\"cn: gizlet.cc\" trailing"}]}"#,
        ]
        for json in badResponses {
            #expect(SiteMirrorTable.parseDoHResponse(Data(json.utf8)) == nil, "Should reject: \(json)")
        }
    }

    @Test func embeddedRirTableIsValidSortedAndMatchesKnownRegions() {
        let table = RirGeoIp.embedded
        #expect(RirGeoIp.snapshotDate >= 20_260_101)
        #expect(table.v4Start.count > 50_000)
        #expect(table.v6Start.count > 10_000)

        for i in 0..<table.v4Start.count {
            #expect(table.v4Start[i] <= table.v4End[i])
            if i > 0 { #expect(table.v4End[i - 1] < table.v4Start[i]) }
        }
        for i in 0..<table.v6Start.count {
            #expect(table.v6Start[i] <= table.v6End[i])
            if i > 0 { #expect(table.v6End[i - 1] < table.v6Start[i]) }
        }
        for code in table.countries {
            #expect(code.utf8.count == 2 && code.utf8.allSatisfy { (97...122).contains($0) })
        }

        let cases: [(String, String?)] = [
            ("114.114.114.114", "cn"),
            ("223.5.5.5", "cn"),
            ("2400:3200::1", "cn"),
            ("202.12.27.33", "jp"),
            ("1.0.16.1", "jp"),
            ("1.34.0.1", "tw"),
            ("168.95.1.1", "tw"),
            ("202.45.84.58", "hk"),
            ("8.8.8.8", "us"),
            ("2001:4860:4860::8888", "us"),
            ("193.99.144.80", "de"),
            ("::ffff:114.114.114.114", "cn"),
            ("127.0.0.1", nil),
            ("10.0.0.1", nil),
            ("172.16.0.1", nil),
            ("192.168.1.1", nil),
            ("192.0.2.1", nil),
            ("::1", nil),
            ("fe80::1", nil),
        ]
        for (ip, expected) in cases {
            #expect(RirGeoIp.lookup(ip) == expected, "ip=\(ip)")
        }

        #expect(RirGeoIp.decodeTable(Data()) == nil)
        #expect(RirGeoIp.decodeTable(Data("not-zlib".utf8)) == nil)
    }

    @Test func stunRoundTripsRfc5389AndFiltersPublicIPs() throws {
        let txid: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
        let resp4 = StunClient.buildBindingResponse(txid: txid, ip: "114.114.114.114", port: 54321)
        let parsed4 = try #require(StunClient.parseBindingResponse(resp4, expectedTxid: txid))
        #expect(parsed4.ip == "114.114.114.114")
        #expect(parsed4.port == 54321)

        let resp6 = StunClient.buildBindingResponse(txid: txid, ip: "2400:3200::1", port: 42310)
        let parsed6 = try #require(StunClient.parseBindingResponse(resp6, expectedTxid: txid))
        #expect(parsed6.ip == "2400:3200::1")
        #expect(parsed6.port == 42310)

        // Mismatched txid and truncated packets are rejected.
        #expect(StunClient.parseBindingResponse(resp4, expectedTxid: [UInt8](repeating: 9, count: 12)) == nil)
        #expect(StunClient.parseBindingResponse(resp4.prefix(19), expectedTxid: txid) == nil)

        // MAPPED-ADDRESS fallback when XOR-MAPPED-ADDRESS is absent.
        var mapped: [UInt8] = [
            0x01, 0x01, 0x00, 0x0c,
            0x21, 0x12, 0xa4, 0x42,
        ]
        mapped.append(contentsOf: txid)
        mapped.append(contentsOf: [
            0x00, 0x01, 0x00, 0x08,
            0x00, 0x01, 0x87, 0x07, // port 34567
            202, 12, 27, 33,
        ])
        let parsedMapped = try #require(StunClient.parseBindingResponse(Data(mapped), expectedTxid: txid))
        #expect(parsedMapped.ip == "202.12.27.33")
        #expect(parsedMapped.port == 34567)

        #expect(StunClient.isUsablePublicIP("114.114.114.114"))
        #expect(StunClient.isUsablePublicIP("2400:3200::1"))
        #expect(!StunClient.isUsablePublicIP("127.0.0.1"))
        #expect(!StunClient.isUsablePublicIP("10.0.0.1"))
        #expect(!StunClient.isUsablePublicIP("100.64.0.1"))
        #expect(!StunClient.isUsablePublicIP("192.168.1.1"))
        #expect(!StunClient.isUsablePublicIP("fe80::1"))
        #expect(!StunClient.isUsablePublicIP("fc00::1"))

        #expect(
            StunClient.parseServerList("127.0.0.1:3478, [::1]:3478, stun.miwifi.com:3478, bad, :3478, a:0")
                == ["127.0.0.1:3478", "[::1]:3478", "stun.miwifi.com:3478"]
        )
        #expect(StunClient.parseServerList("none").isEmpty)

        let v4a = StunClient.SocketTarget(family: AF_INET, host: "198.51.100.1", port: 3478)
        let v4b = StunClient.SocketTarget(family: AF_INET, host: "198.51.100.2", port: 3478)
        let v4c = StunClient.SocketTarget(family: AF_INET, host: "198.51.100.3", port: 3478)
        let v6a = StunClient.SocketTarget(family: AF_INET6, host: "2001:db8::1", port: 3478)
        #expect(StunClient.selectProbeTargets([v4a, v4b, v6a]) == [v4a, v6a])
        #expect(StunClient.selectProbeTargets([v6a, v4a, v4b]) == [v4a, v6a])
        #expect(StunClient.selectProbeTargets([v4a, v4b, v4c]) == [v4a, v4b])
    }

    @Test func racesMockStunServersAndMapsDiscoveredIPViaRirTable() async throws {
        func bindLoopbackUDP() throws -> (Int32, UInt16) {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            #expect(fd >= 0)
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            addr.sin_port = 0
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            #expect(bound == 0)
            var actual = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &actual) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(fd, $0, &len)
                }
            }
            return (fd, UInt16(bigEndian: actual.sin_port))
        }

        let (fastFD, fastPort) = try bindLoopbackUDP()
        let (slowFD, slowPort) = try bindLoopbackUDP()
        defer {
            close(fastFD)
            close(slowFD)
        }

        func serveOnce(fd: Int32, ip: String, port: UInt16, delayMs: Int) {
            DispatchQueue.global().async {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&pfd, 1, 3000) > 0 else { return }
                var buf = [UInt8](repeating: 0, count: 64)
                var from = sockaddr_storage()
                var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let n = withUnsafeMutablePointer(to: &from) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, &buf, buf.count, 0, sa, &fromLen)
                    }
                }
                guard n >= 20 else { return }
                if delayMs > 0 { usleep(useconds_t(delayMs * 1000)) }
                let resp = StunClient.buildBindingResponse(txid: Array(buf[8..<20]), ip: ip, port: port)
                _ = resp.withUnsafeBytes { raw in
                    withUnsafePointer(to: &from) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            sendto(fd, raw.baseAddress, raw.count, 0, sa, fromLen)
                        }
                    }
                }
            }
        }

        serveOnce(fd: fastFD, ip: "202.12.27.33", port: 51234, delayMs: 0)
        serveOnce(fd: slowFD, ip: "114.114.114.114", port: 50000, delayMs: 700)

        let started = Date()
        let root = DataRoot(url: try temporaryDirectory())
        let resolver = SiteResolver(
            root: root,
            environment: [StunClient.stunServersEnvKey: "127.0.0.1:\(slowPort),127.0.0.1:\(fastPort)"],
            session: SiteStubProtocol.session([:])
        )
        let address = await resolver.detectAddress()
        #expect(address == SiteAddress(ip: "202.12.27.33", region: "jp"))
        #expect(Date().timeIntervalSince(started) < 0.6)

        // A stalled DNS resolver on one server must NOT delay returning the winner or exceed the timeout.
        let (winFD, winPort) = try bindLoopbackUDP()
        defer { close(winFD) }
        serveOnce(fd: winFD, ip: "114.114.114.114", port: 50001, delayMs: 0)
        let dnsStart = Date()
        let winnerDespiteStalledDNS = await StunClient.probeServers(
            ["stalled.invalid:3478", "fast.test:\(winPort)"],
            timeout: 2.0,
            isPreferred: { RirGeoIp.lookup($0) != nil },
            resolve: { host, port in
                if host == "stalled.invalid" {
                    Thread.sleep(forTimeInterval: 5.0)
                    return []
                }
                return [StunClient.SocketTarget(family: AF_INET, host: "127.0.0.1", port: port)]
            }
        )
        #expect(winnerDespiteStalledDNS?.ip == "114.114.114.114")
        #expect(Date().timeIntervalSince(dnsStart) < 0.6)

        // When all DNS resolvers stall, probeServers returns nil promptly at the timeout deadline.
        let timeoutStart = Date()
        let timedOut = await StunClient.probeServers(
            ["stalled-only.invalid:3478"],
            timeout: 0.25,
            isPreferred: { _ in true },
            resolve: { _, _ in
                Thread.sleep(forTimeInterval: 5.0)
                return []
            }
        )
        #expect(timedOut == nil)
        #expect(Date().timeIntervalSince(timeoutStart) < 0.8)

        // Dual-target parallel race: an unresponsive first target never starves a working second target.
        let (silentFD, silentPort) = try bindLoopbackUDP()
        let (secondFD, secondPort) = try bindLoopbackUDP()
        defer {
            close(silentFD)
            close(secondFD)
        }
        serveOnce(fd: secondFD, ip: "202.12.27.33", port: 51235, delayMs: 0)
        let dualStart = Date()
        let dualWinner = await StunClient.probeServers(
            ["dualstack.test:3478"],
            timeout: 2.0,
            isPreferred: { RirGeoIp.lookup($0) != nil },
            resolve: { _, _ in
                [
                    StunClient.SocketTarget(family: AF_INET, host: "127.0.0.1", port: silentPort),
                    StunClient.SocketTarget(family: AF_INET, host: "127.0.0.1", port: secondPort),
                ]
            }
        )
        #expect(dualWinner?.ip == "202.12.27.33")
        #expect(Date().timeIntervalSince(dualStart) < 0.6)
    }

    @Test func racesIPDoHResolversInParallelWithoutWaitingForSlowPeer() async throws {
        #expect(GizletSite.dohResolvers.map(\.absoluteString) == [
            "https://223.5.5.5/resolve?name=sites.gizlet.io&type=TXT",
            "https://1.1.1.1/dns-query?name=sites.gizlet.io&type=TXT",
        ])
        let dohAli = GizletSite.dohResolvers[0].absoluteString
        let dohCF = GizletSite.dohResolvers[1].absoluteString

        let session = SiteStubProtocol.session([
            dohAli: .init(status: 200, body: Data(#"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: slow.example"}]}"#.utf8), delayNs: 2_000_000_000),
            dohCF: .init(status: 200, body: Data(#"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: gizlet.cc"}]}"#.utf8)),
        ])
        let root = DataRoot(url: try temporaryDirectory())
        let resolver = SiteResolver(root: root, environment: [:], session: session)
        let started = Date()
        let table = try #require(await resolver.discoverMirrors())
        #expect(table.host(for: "cn") == "gizlet.cc")
        #expect(Date().timeIntervalSince(started) < 1.0)
    }

    @Test func parsesAndAppliesMirrorOverrideEnvVar() async throws {
        let valid: [(String, String)] = [
            ("https://gizlet.cc", "https://gizlet.cc"),
            (" HTTPS://GIZLET.CC/ ", "https://gizlet.cc"),
            ("http://127.0.0.1:8787/", "http://127.0.0.1:8787"),
            ("http://localhost:8787", "http://localhost:8787"),
            ("http://[::1]:8787/", "http://[::1]:8787"),
            ("https://staging.gizlet.test:8443/", "https://staging.gizlet.test:8443"),
        ]
        for (input, expected) in valid {
            #expect(GizletSite.parseMirrorOverride(input)?.absoluteString == expected, "Input: \(input)")
        }

        let invalid = [
            "", "   ", "gizlet.cc", "ftp://gizlet.cc",
            "https://gizlet.cc/api", "https://gizlet.cc//", "https://gizlet.cc/a/",
            "https://gizlet.cc?x=1", "https://gizlet.cc?", "https://gizlet.cc#frag", "https://gizlet.cc#",
            "https://user@gizlet.cc", "https://user:pass@gizlet.cc", "https://@gizlet.cc",
            "http://localhost:", "http://localhost:0", "http://localhost:70000", "http://localhost:abc",
            "https://", "http://999.999.999.999", "http://[not-ipv6]:8787", "https://bad host.test",
        ]
        for input in invalid {
            #expect(GizletSite.parseMirrorOverride(input) == nil, "Should reject: \(input)")
        }

        // Valid GIZLET_MIRROR skips DoH and IP lookup completely.
        let root = DataRoot(url: try temporaryDirectory())
        let session = SiteStubProtocol.session([:])
        let resolver = SiteResolver(
            root: root,
            environment: ["GIZLET_MIRROR": "http://127.0.0.1:8787/"],
            session: session,
            networkKey: { 1 },
            addressDetector: {
                Issue.record("GIZLET_MIRROR must skip STUN lookup")
                return SiteAddress()
            }
        )
        #expect(!resolver.needsInitialDetection())
        let site = await resolver.refresh(force: true)
        #expect(site.isOverride)
        #expect(site.origin.absoluteString == "http://127.0.0.1:8787")
        #expect(site.displaySite == "http://127.0.0.1:8787")
        #expect(site.storeAPI.absoluteString == "http://127.0.0.1:8787/api")
        #expect(site.updateFeedURL.absoluteString == "http://127.0.0.1:8787/assets/macos/latest.json")
        #expect(site.updateReleasesURL.absoluteString == "http://127.0.0.1:8787/assets/macos/releases/")
        #expect(site.osReleaseLatestURL.absoluteString == "http://127.0.0.1:8787/api/v1/os/releases/latest")
        #expect(SiteStubProtocol.requests.isEmpty)

        // HTTP allowance is restricted to the exact override origin.
        #expect(site.allows(URL(string: "http://127.0.0.1:8787/assets/a.gzl")!))
        #expect(site.allows(URL(string: "https://github.com/org/repo/releases/download/v1/a.gzl")!))
        #expect(!site.allows(URL(string: "http://127.0.0.1:9999/assets/a.gzl")!))
        #expect(!site.allows(URL(string: "http://localhost:8787/assets/a.gzl")!))
        #expect(!site.allows(URL(string: "http://evil.test/a.gzl")!))

        // Invalid GIZLET_MIRROR is ignored and falls back to normal resolution.
        let ignored = GizletSite.resolve(mirrors: .empty, preferences: SitePreferences(), location: nil,
                                         environment: ["GIZLET_MIRROR": "https://gizlet.cc/api"])
        #expect(!ignored.isOverride)
        #expect(ignored.origin.absoluteString == "https://gizlet.io")
        #expect(ignored.displaySite == "gizlet.io")
    }

    @Test func rewritesOfficialAssetURLsOnly() throws {
        let mirrors = try #require(SiteMirrorTable.parse("cn: gizlet.cc, jp: jp.gizlet.io"))
        let cnSite = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "cn"), location: nil, environment: [:])

        #expect(cnSite.assetURL(for: URL(string: "https://gizlet.io/assets/icons/a.png?v=1")!).absoluteString == "https://gizlet.cc/assets/icons/a.png?v=1")
        #expect(cnSite.assetURL(for: URL(string: "https://jp.gizlet.io/assets/pkgs/a.gzl")!).absoluteString == "https://gizlet.cc/assets/pkgs/a.gzl")
        #expect(cnSite.assetURL(for: URL(string: "https://gizlet.io/gizlets/demo")!).absoluteString == "https://gizlet.io/gizlets/demo")
        #expect(cnSite.assetURL(for: URL(string: "https://github.com/assets/demo.png")!).absoluteString == "https://github.com/assets/demo.png")
        #expect(cnSite.assetURL(for: URL(string: "https://gizlet.io:8443/assets/a.png")!).absoluteString == "https://gizlet.io:8443/assets/a.png")

        let httpOverride = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(), location: nil,
                                              environment: ["GIZLET_MIRROR": "http://[::1]:8787"])
        #expect(httpOverride.assetURL(for: URL(string: "https://gizlet.cc/assets/pkgs/a.gzl")!).absoluteString == "http://[::1]:8787/assets/pkgs/a.gzl")
    }

    @Test func cachesMirrorsAndLocationWithTTLOfflineFallbackAndNetworkChanges() async throws {
        let root = DataRoot(url: try temporaryDirectory())
        let dohAli = GizletSite.dohResolvers[0].absoluteString
        let dohCF = GizletSite.dohResolvers[1].absoluteString

        // 223.5.5.5 fails -> 1.1.1.1 wins the parallel DoH race; STUN returns CN.
        let session = SiteStubProtocol.session([
            dohAli: .init(status: 500, body: Data()),
            dohCF: .init(status: 200, body: Data(#"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"\"cn: gizlet.cc, jp: jp.gizlet.io\""}]}"#.utf8)),
        ])

        final class Clock: @unchecked Sendable {
            var now: Date
            var networkKey: UInt64
            var address: SiteAddress
            init(now: Date, networkKey: UInt64, address: SiteAddress) {
                self.now = now
                self.networkKey = networkKey
                self.address = address
            }
        }
        // Whole seconds: a file's modification date set to it reads back exactly, never a moment later.
        let state = Clock(
            now: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
            networkKey: 100,
            address: SiteAddress()
        )
        let makeResolver = {
            SiteResolver(
                root: root,
                environment: [:],
                session: session,
                networkKey: { state.networkKey },
                now: { state.now },
                addressDetector: { state.address }
            )
        }

        // Cold start with no prior region and failed STUN cleanly defaults to gizlet.io.
        #expect(makeResolver().needsInitialDetection())
        let coldFail = await makeResolver().refresh(force: false)
        #expect(coldFail.host == "gizlet.io")
        #expect(coldFail.effectiveRegion == nil)
        #expect(coldFail.location?.complete == false)

        // Once STUN succeeds after retry interval, resolves to cn -> gizlet.cc.
        state.now = state.now.addingTimeInterval(35)
        state.address = SiteAddress(ip: "114.114.114.114", region: "cn")
        let first = await makeResolver().refresh(force: false)
        #expect(first.host == "gizlet.cc")
        #expect(first.effectiveRegion == "cn")
        #expect(first.location?.complete == true)
        try FileManager.default.setAttributes([.modificationDate: state.now], ofItemAtPath: SiteMirrorTable.fileURL(in: root).path)
        #expect(!makeResolver().needsInitialDetection())
        #expect(!makeResolver().needsRefresh())
        let dohRequest = SiteStubProtocol.requests.first { $0.url?.absoluteString == dohCF }
        #expect(dohRequest?.value(forHTTPHeaderField: "Accept") == "application/dns-json")

        // Within 1 hour on the same network: reuses disk cache with zero network requests.
        SiteStubProtocol.requests = []
        state.now = state.now.addingTimeInterval(30 * 60)
        let cached = await makeResolver().refresh(force: false)
        #expect(cached.host == "gizlet.cc")
        #expect(SiteStubProtocol.requests.isEmpty)

        // Switching network keeps the last known region in synchronous cached() before refresh runs,
        // then re-detects region while reusing fresh mirrors.txt.
        state.networkKey = 200
        #expect(makeResolver().cached().host == "gizlet.cc")
        #expect(makeResolver().needsInitialDetection())
        state.address = SiteAddress(ip: "202.12.27.33", region: "jp")
        let switched = await makeResolver().refresh(force: false)
        #expect(switched.host == "jp.gizlet.io")
        #expect(switched.effectiveRegion == "jp")

        // Offline / refresh failure after expiry keeps the last good mirrors.txt and region, marking incomplete (30s retry).
        state.now = state.now.addingTimeInterval(61 * 60)
        var responses = SiteStubProtocol.responses
        responses[dohCF] = .init(status: 503, body: Data())
        SiteStubProtocol.responses = responses
        state.address = SiteAddress()
        let offline = await makeResolver().refresh(force: false)
        #expect(offline.mirrors.host(for: "cn") == "gizlet.cc")
        #expect(offline.mirrors.host(for: "jp") == "jp.gizlet.io")
        #expect(offline.effectiveRegion == "jp")
        #expect(offline.location?.complete == false)

        // Within 30s retry backoff, does not hit network again; after 30s, retries.
        SiteStubProtocol.requests = []
        state.now = state.now.addingTimeInterval(15)
        _ = await makeResolver().refresh(force: false)
        #expect(SiteStubProtocol.requests.isEmpty)

        state.now = state.now.addingTimeInterval(20)
        responses[dohCF] = .init(status: 200, body: Data(#"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: cn2.gizlet.io"}]}"#.utf8))
        SiteStubProtocol.responses = responses
        state.address = SiteAddress(ip: "114.114.114.114", region: "cn")
        let retried = await makeResolver().refresh(force: false)
        #expect(retried.host == "cn2.gizlet.io")
        #expect(retried.location?.complete == true)

        // Switching network while STUN fails or returns an unclassified IP keeps the previous region (complete: false)
        // instead of flapping to gizlet.io, then switches once the new network classifies.
        state.networkKey = 300
        state.address = SiteAddress(ip: "192.0.2.50", region: nil)
        let offlineSwitch = await makeResolver().refresh(force: false)
        #expect(offlineSwitch.host == "cn2.gizlet.io")
        #expect(offlineSwitch.effectiveRegion == "cn")
        #expect(offlineSwitch.location?.complete == false)

        state.now = state.now.addingTimeInterval(35)
        state.address = SiteAddress(ip: "202.12.27.33", region: "jp")
        let backOnline = await makeResolver().refresh(force: false)
        #expect(backOnline.host == "gizlet.io")
        #expect(backOnline.effectiveRegion == "jp")
        #expect(backOnline.location?.complete == true)

        // Oversized mirrors.txt (>32 KiB) is ignored.
        let oversized = Data(repeating: UInt8(ascii: " "), count: GizletSite.maxMirrorsBytes + 1)
        try writeAtomically(oversized, to: SiteMirrorTable.fileURL(in: root))
        #expect(SiteMirrorTable.read(from: root) == nil)
    }

    @Test func ignoresLegacyStoreMirrorAndUnknownFieldsWithoutMigration() throws {
        let root = DataRoot(url: try temporaryDirectory())
        // Legacy files from older versions must NOT be migrated or read.
        try writeAtomically(Data("legacy.mirror.example\n".utf8), to: root.device.appendingPathComponent("store/mirror"))
        try writeAtomically(Data("ota.mirror.example\n".utf8), to: root.settings.appendingPathComponent("ota-mirror"))
        let loaded = SitePreferences.load(from: root)
        #expect(loaded == SitePreferences(region: nil, mirror: nil))
        #expect(!FileManager.default.fileExists(atPath: SitePreferences.fileURL(in: root).path))

        // Unknown fields (e.g. legacy store_mirror) in site.json are ignored.
        let json = #"{"region":"CN","mirror":"GIZLET.CC","store_mirror":"custom.example","unknown":42}"#
        try writeAtomically(Data(json.utf8), to: SitePreferences.fileURL(in: root))
        let parsed = SitePreferences.load(from: root)
        #expect(parsed == SitePreferences(region: "cn", mirror: "gizlet.cc"))

        // Effective resolution: pinned official mirror wins over region; unlisted pinned mirror falls back to region/default.
        let mirrors = try #require(SiteMirrorTable.parse("cn: gizlet.cc, jp: jp.gizlet.io"))
        let pinned = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "jp", mirror: "gizlet.cc"), location: nil, environment: [:])
        #expect(pinned.host == "gizlet.cc")

        let unlisted = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "jp", mirror: "unlisted.example"), location: nil, environment: [:])
        #expect(unlisted.host == "jp.gizlet.io")

        let defaultFallback = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "us", mirror: "unlisted.example"), location: nil, environment: [:])
        #expect(defaultFallback.host == "gizlet.io")
    }
}
