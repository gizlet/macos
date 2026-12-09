import Foundation
@testable import GizletCore
import Testing

/// Isolated URLProtocol stub for GizletSiteTests so parallel test suites sharing StubProtocol are unaffected.
private final class SiteStubProtocol: URLProtocol {
    struct Response {
        var status: Int
        var body: Data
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
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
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

    @Test func mapsIpipLocationsAndAliasesToISOCodes() {
        let cases: [(String, String)] = [
            (#"["中国","北京","北京","","联通"]"#, "cn"),
            (#"["中国大陆","上海"]"#, "cn"),
            (#"["中国香港","香港"]"#, "hk"),
            (#"["中国","香港"]"#, "hk"),
            (#"["中国","香港特别行政区"]"#, "hk"),
            (#"["中国","澳门"]"#, "mo"),
            (#"["中国澳门","澳门"]"#, "mo"),
            (#"["台湾"]"#, "tw"),
            (#"["中国","台湾省"]"#, "tw"),
            (#"["日本","东京"]"#, "jp"),
            (#"["美国","加利福尼亚"]"#, "us"),
            (#"["波黑"]"#, "ba"),
            (#"["刚果(金)"]"#, "cd"),
            (#"["刚果民主共和国"]"#, "cd"),
            (#"["刚果(布)"]"#, "cg"),
            (#"["多米尼加"]"#, "do"),
            (#"["马其顿"]"#, "mk"),
            (#"["巴勒斯坦"]"#, "ps"),
            (#"["China"]"#, "cn"),
            (#"["United States"]"#, "us"),
        ]
        for (location, expected) in cases {
            let json = #"{"ret":"ok","data":{"ip":"2001:db8::42","location":\#(location)}}"#
            let address = GizletSite.parseIpipResponse(Data(json.utf8))
            #expect(address?.ip == "2001:db8::42", "IP for \(location)")
            #expect(address?.region == expected, "Region for \(location)")
        }

        // Non-ok status fails; invalid IP keeps region if valid; control chars reject country.
        #expect(GizletSite.parseIpipResponse(Data(#"{"ret":"err","data":{"ip":"192.0.2.1","location":["中国"]}}"#.utf8)) == nil)
        let badCountry = GizletSite.parseIpipResponse(Data(#"{"ret":"ok","data":{"ip":"203.0.113.42","location":["\u0007中国"]}}"#.utf8))
        #expect(badCountry?.ip == "203.0.113.42")
        #expect(badCountry?.region == nil)
    }

    @Test func parsesMyIpLaResponses() {
        let complete = GizletSite.parseMyIpResponse(Data(#"{"ip":"198.51.100.7","location":{"country_code":"JP"}}"#.utf8))
        #expect(complete == SiteAddress(ip: "198.51.100.7", region: "jp"))

        let badIP = GizletSite.parseMyIpResponse(Data(#"{"ip":"not an IP","location":{"country_code":"CN"}}"#.utf8))
        #expect(badIP == SiteAddress(ip: nil, region: "cn"))

        let badCode = GizletSite.parseMyIpResponse(Data(#"{"ip":"203.0.113.42","location":{"country_code":"invalid","country_name":"China"}}"#.utf8))
        #expect(badCode == SiteAddress(ip: "203.0.113.42", region: nil))
    }

    @Test func racesAddressLookupsAndFallsBackToPartial() async {
        // First complete answer wins without waiting for a slow peer.
        let started = Date()
        let winner = await GizletSite.raceAddresses(
            {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return SiteAddress(ip: "192.0.2.1", region: "cn")
            },
            {
                SiteAddress(ip: "192.0.2.2", region: "jp")
            }
        )
        #expect(winner == SiteAddress(ip: "192.0.2.2", region: "jp"))
        #expect(Date().timeIntervalSince(started) < 2)

        // Keeps a partial result when the other lookup fails.
        let partial = await GizletSite.raceAddresses(
            { SiteAddress(ip: "203.0.113.42", region: nil) },
            { nil }
        )
        #expect(partial == SiteAddress(ip: "203.0.113.42", region: nil))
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
            networkKey: { 1 }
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
        let dohPub = GizletSite.dohResolvers[0].absoluteString
        let dohCF = GizletSite.dohResolvers[1].absoluteString
        let ipip = GizletSite.ipipURL.absoluteString
        let myip = GizletSite.myipURL.absoluteString

        // doh.pub fails -> falls back to cloudflare-dns.com; myip returns CN.
        let session = SiteStubProtocol.session([
            dohPub: .init(status: 500, body: Data()),
            dohCF: .init(status: 200, body: Data(#"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"\"cn: gizlet.cc, jp: jp.gizlet.io\""}]}"#.utf8)),
            ipip: .init(status: 500, body: Data()),
            myip: .init(status: 200, body: Data(#"{"ip":"192.0.2.10","location":{"country_code":"CN"}}"#.utf8)),
        ])

        final class Clock: @unchecked Sendable {
            var now: Date
            var networkKey: UInt64
            init(now: Date, networkKey: UInt64) { self.now = now; self.networkKey = networkKey }
        }
        // Whole seconds: a file's modification date set to it reads back exactly, never a moment later.
        let state = Clock(now: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), networkKey: 100)
        let makeResolver = {
            SiteResolver(root: root, environment: [:], session: session, networkKey: { state.networkKey }, now: { state.now })
        }

        // First launch needs initial detection.
        #expect(makeResolver().needsInitialDetection())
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

        // Switching network invalidates site-location.json and re-detects region while reusing fresh mirrors.txt.
        state.networkKey = 200
        #expect(makeResolver().needsInitialDetection())
        var responses = SiteStubProtocol.responses
        responses[myip] = .init(status: 200, body: Data(#"{"ip":"198.51.100.20","location":{"country_code":"JP"}}"#.utf8))
        SiteStubProtocol.responses = responses
        let switched = await makeResolver().refresh(force: false)
        #expect(switched.host == "jp.gizlet.io")
        #expect(switched.effectiveRegion == "jp")

        // Offline / refresh failure after expiry keeps the last good mirrors.txt and marks location incomplete (30s retry).
        state.now = state.now.addingTimeInterval(61 * 60)
        responses[dohCF] = .init(status: 503, body: Data())
        responses[myip] = .init(status: 503, body: Data())
        SiteStubProtocol.responses = responses
        let offline = await makeResolver().refresh(force: false)
        #expect(offline.mirrors.host(for: "cn") == "gizlet.cc")
        #expect(offline.mirrors.host(for: "jp") == "jp.gizlet.io")
        #expect(offline.location?.complete == false)

        // Within 30s retry backoff, does not hit network again; after 30s, retries.
        SiteStubProtocol.requests = []
        state.now = state.now.addingTimeInterval(15)
        _ = await makeResolver().refresh(force: false)
        #expect(SiteStubProtocol.requests.isEmpty)

        state.now = state.now.addingTimeInterval(20)
        responses[dohCF] = .init(status: 200, body: Data(#"{"Status":0,"Answer":[{"name":"sites.gizlet.io.","type":16,"data":"cn: cn2.gizlet.io"}]}"#.utf8))
        responses[myip] = .init(status: 200, body: Data(#"{"ip":"192.0.2.30","location":{"country_code":"CN"}}"#.utf8))
        SiteStubProtocol.responses = responses
        let retried = await makeResolver().refresh(force: false)
        #expect(retried.host == "cn2.gizlet.io")
        #expect(retried.location?.complete == true)

        // Switching network while offline keeps the previous region (complete: false) instead of
        // flapping to the default host, then switches once the new network answers.
        state.networkKey = 300
        responses[myip] = .init(status: 503, body: Data())
        responses[ipip] = .init(status: 503, body: Data())
        SiteStubProtocol.responses = responses
        let offlineSwitch = await makeResolver().refresh(force: false)
        #expect(offlineSwitch.host == "cn2.gizlet.io")
        #expect(offlineSwitch.effectiveRegion == "cn")
        #expect(offlineSwitch.location?.complete == false)

        state.now = state.now.addingTimeInterval(35)
        responses[myip] = .init(status: 200, body: Data(#"{"ip":"198.51.100.99","location":{"country_code":"JP"}}"#.utf8))
        SiteStubProtocol.responses = responses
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
