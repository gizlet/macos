import Foundation
@testable import GizletCore
import Testing

@Suite struct SignatureTests {
    @Test func verifiesTheGizletOSReleaseManifest() throws {
        let manifest = try fixture("os-v0.4.4-manifest.json")
        let signature = String(decoding: try fixture("os-v0.4.4-manifest.json.sig"), as: UTF8.self)
        let verifier = try SSHSignatureVerifier(key: TrustedKeys.osRelease, namespace: TrustedKeys.osReleaseNamespace)
        try verifier.verify(manifest, armored: signature)
        var tampered = manifest
        tampered[tampered.startIndex + 30] ^= 1
        #expect(throws: SignatureError.invalid) { try verifier.verify(tampered, armored: signature) }
        let otherNamespace = try SSHSignatureVerifier(key: TrustedKeys.osRelease, namespace: TrustedKeys.launcherUpdateNamespace)
        #expect(throws: SignatureError.wrongNamespace) { try otherNamespace.verify(manifest, armored: signature) }
        let otherKey = try SSHSignatureVerifier(key: TrustedKeys.launcherUpdate, namespace: TrustedKeys.osReleaseNamespace)
        #expect(throws: SignatureError.untrustedSigner) { try otherKey.verify(manifest, armored: signature) }
    }

    /// An OS release manifest like the R36S's, with the image digest a release now signs.
    static func osManifest(tag: String = "v0.4.6", sha256: String? = String(repeating: "c", count: 64), bytes: UInt64 = 1234) -> Data {
        let digest = sha256.map { #", "sha256": "\#($0)", "bytes": \#(bytes)"# } ?? ""
        return Data(#"{"schema_version": 1, "tag": "\#(tag)", "boards": {"gameconsole": {"r36s": {"image": {"path": "boards/gameconsole/r36s/gizlet-os-r36s.img.gz", "checksum": "boards/gameconsole/r36s/SHA256SUMS"\#(digest)}}}}}"#.utf8)
    }

    @Test func readsTheSignedImageDigest() throws {
        let manifest = Self.osManifest()
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let feed = try OSReleaseFeed(key: key)
        let release = try feed.parse(manifest: manifest, signature: signature, base: URL(string: "https://gizlet.io/assets/releases/v0.4.6/")!)
        #expect(release.image.absoluteString == "https://gizlet.io/assets/releases/v0.4.6/boards/gameconsole/r36s/gizlet-os-r36s.img.gz")
        #expect(release.sha256 == String(repeating: "c", count: 64))
        #expect(release.bytes == 1234)
        // Another version's folder.
        #expect(throws: FlashError.self) { try feed.parse(manifest: manifest, signature: signature, base: URL(string: "https://gizlet.io/assets/releases/v0.4.5/")!) }
        // A manifest that does not sign the image's digest: SHA256SUMS alone is not trusted.
        let unsigned = Self.osManifest(sha256: nil)
        let (otherKey, otherSignature) = try sshSign(unsigned, namespace: TrustedKeys.osReleaseNamespace)
        #expect(throws: FlashError.self) { try OSReleaseFeed(key: otherKey).parse(manifest: unsigned, signature: otherSignature, base: URL(string: "https://gizlet.io/assets/releases/v0.4.6/")!) }
    }

    @Test func refusesAReleaseWithoutASignedImageDigest() throws {
        // v0.4.4 signs its manifest but lists the image's checksum only in SHA256SUMS.
        #expect(throws: FlashError.self) {
            try OSReleaseFeed().parse(manifest: try fixture("os-v0.4.4-manifest.json"),
                                      signature: String(decoding: try fixture("os-v0.4.4-manifest.json.sig"), as: UTF8.self),
                                      base: URL(string: "https://gizlet.io/assets/releases/v0.4.4/")!)
        }
    }

    @Test func discoversMultipleBoardsFromOneSignedManifest() throws {
        let entry = #"{"image":{"path":"system.img","sha256":"\#(String(repeating: "c", count: 64))","bytes":512}}"#
        let manifest = Data(#"{"schema_version":1,"tag":"v1.0.0","boards":{"gameconsole":{"r36s":\#(entry)},"vendor":{"another":\#(entry),"../unsafe":\#(entry)}}}"#.utf8)
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let images = try OSReleaseFeed(key: key).images(manifest: manifest, signature: signature, base: URL(string: "https://os.test/v1.0.0/")!)
        #expect(Set(images.keys.map(\.id)) == ["gameconsole/r36s", "vendor/another"])
    }

    @Test func discoversTheLatestReleaseThroughTheAPI() async throws {
        let manifest = Self.osManifest()
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let api = "https://os.test/api/v1/os/releases/latest"
        let assets = "https://os.test/assets/releases/v0.4.6/manifest.json"
        let session = StubProtocol.session([
            assets: .init(status: 200, body: manifest),
            assets + ".sig": .init(status: 200, body: Data(signature.utf8)),
            api: .init(status: 200, body: Data(#"{"tag": "v0.4.6", "manifest_url": "\#(assets)", "signature_url": "\#(assets).sig"}"#.utf8)),
        ])
        let feed = try OSReleaseFeed(latestURL: URL(string: api)!, key: key, session: session)
        let release = try await feed.latest()
        #expect(release.image.absoluteString == "https://os.test/assets/releases/v0.4.6/boards/gameconsole/r36s/gizlet-os-r36s.img.gz")

        // Canonical gizlet.io manifest_url/signature_url from a mirror API are accepted and fetched from the mirror.
        let canonical = "https://gizlet.io/assets/releases/v0.4.6/manifest.json"
        StubProtocol.responses[api] = .init(status: 200, body: Data(#"{"tag": "v0.4.6", "manifest_url": "\#(canonical)", "signature_url": "\#(canonical).sig"}"#.utf8))
        let mirrored = try await feed.latest()
        #expect(mirrored.image.absoluteString == "https://os.test/assets/releases/v0.4.6/boards/gameconsole/r36s/gizlet-os-r36s.img.gz")

        // Foreign host or wrong path are rejected.
        for bad in [
            "https://evil.test/assets/releases/v0.4.6/manifest.json",
            "https://os.test/other/v0.4.6/manifest.json",
            "https://gizlet.io/assets/releases/v0.4.5/manifest.json",
            "http://gizlet.io/assets/releases/v0.4.6/manifest.json",
        ] {
            StubProtocol.responses[api] = .init(status: 200, body: Data(#"{"tag": "v0.4.6", "manifest_url": "\#(bad)", "signature_url": "\#(bad).sig"}"#.utf8))
            await #expect(throws: FlashError.self) { try await feed.latest() }
        }
    }

    @Test func optsIntoRedirectsForSignedOSAssetsAndResumedImages() async throws {
        let api = "https://gizlet.cc/api/v1/os/releases/latest"
        let base = "https://gizlet.cc/assets/releases/v0.4.6/"
        let origin = "https://gizlet.io/assets/releases/v0.4.6/manifest.json"
        let image = base + "boards/gameconsole/r36s/gizlet-os-r36s.img.gz"
        let bytes = Data("Gizlet image".utf8)
        let manifest = Self.osManifest(sha256: sha256(of: bytes), bytes: UInt64(bytes.count))
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let session = StubProtocol.session([
            api: .init(status: 200, body: Data(#"{"tag":"v0.4.6","manifest_url":"\#(origin)","signature_url":"\#(origin).sig"}"#.utf8)),
            base + "manifest.json": .init(status: 200, body: manifest),
            base + "manifest.json.sig": .init(status: 200, body: Data(signature.utf8)),
            image: .init(status: 200, body: bytes),
        ])
        let feed = try OSReleaseFeed(latestURL: URL(string: api)!, key: key, session: session)
        let release = try await feed.latest()
        let file = try temporaryDirectory().appendingPathComponent(release.fileName)
        try bytes.prefix(3).write(to: file.appendingPathExtension("part"))
        try await Downloader(session: session).download(release.image, to: file, size: release.bytes, sha256: release.sha256)
        #expect(try Data(contentsOf: file) == bytes)

        let header = "X-Gizlet-Download-Redirect"
        let latest = try #require(StubProtocol.requests.last { $0.url?.absoluteString == api })
        #expect(latest.value(forHTTPHeaderField: header) == nil)
        for url in [base + "manifest.json", base + "manifest.json.sig", image] {
            let request = try #require(StubProtocol.requests.last { $0.url?.absoluteString == url })
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: header) == "1")
            #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
            if url == image { #expect(request.value(forHTTPHeaderField: "Range") == "bytes=3-") }
        }
    }

    @Test func followsSignedCDNRedirectsForOSReleaseAndResumedImage() async throws {
        final class SignedRedirectProtocol: URLProtocol {
            nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (status: Int, headers: [String: String], body: Data))?
            nonisolated(unsafe) static var seen: [URLRequest] = []
            static let lock = NSLock()

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let responseData = Self.lock.withLock { () -> (status: Int, headers: [String: String], body: Data)? in
                    Self.seen.append(request)
                    return Self.handler?(request)
                }
                guard let responseData, let url = request.url else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                let httpResponse = HTTPURLResponse(url: url, statusCode: responseData.status, httpVersion: "HTTP/1.1", headerFields: responseData.headers)!
                if responseData.status == 307, let location = responseData.headers["Location"], let nextURL = URL(string: location) {
                    var redirected = request
                    redirected.url = nextURL
                    client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: httpResponse)
                    return
                }
                client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: responseData.body)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let api = "https://gizlet.cc/api/v1/os/releases/latest"
        let base = "https://gizlet.cc/assets/releases/v0.4.6/"
        let origin = "https://gizlet.io/assets/releases/v0.4.6/manifest.json"
        let image = base + "boards/gameconsole/r36s/gizlet-os-r36s.img.gz"
        let bytes = Data("Gizlet signed CDN image".utf8)
        let manifest = Self.osManifest(sha256: sha256(of: bytes), bytes: UInt64(bytes.count))
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let tokenQuery = "token=1797242700-rand-0-0123456789abcdef"
        let cdnBase = "https://dl.gizway.com/assets/releases/v0.4.6/"
        let cdnManifest = cdnBase + "manifest.json?" + tokenQuery
        let cdnSignature = cdnBase + "manifest.json.sig?t=1797242700&sign=AbC_123"
        let cdnImage = cdnBase + "boards/gameconsole/r36s/gizlet-os-r36s.img.gz?" + tokenQuery

        SignedRedirectProtocol.lock.withLock {
            SignedRedirectProtocol.seen = []
            SignedRedirectProtocol.handler = { request in
                let url = request.url?.absoluteString ?? ""
                switch url {
                case api:
                    return (200, [:], Data(#"{"tag":"v0.4.6","manifest_url":"\#(origin)","signature_url":"\#(origin).sig"}"#.utf8))
                case base + "manifest.json":
                    return (307, ["Location": cdnManifest, "Cache-Control": "private, no-store"], Data())
                case base + "manifest.json.sig":
                    return (307, ["Location": cdnSignature, "Cache-Control": "private, no-store"], Data())
                case image:
                    return (307, ["Location": cdnImage, "Cache-Control": "private, no-store"], Data())
                case cdnManifest:
                    return (200, [:], manifest)
                case cdnSignature:
                    return (200, [:], Data(signature.utf8))
                case cdnImage:
                    if request.value(forHTTPHeaderField: "Range") == "bytes=4-" {
                        let tail = bytes.subdata(in: 4..<bytes.count)
                        return (206, ["Content-Range": "bytes 4-\(bytes.count - 1)/\(bytes.count)"], tail)
                    }
                    return (200, [:], bytes)
                default:
                    return (404, [:], Data())
                }
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignedRedirectProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            SignedRedirectProtocol.lock.withLock {
                SignedRedirectProtocol.handler = nil
                SignedRedirectProtocol.seen = []
            }
        }

        let feed = try OSReleaseFeed(latestURL: URL(string: api)!, key: key, session: session)
        let release = try await feed.latest()
        let file = try temporaryDirectory().appendingPathComponent(release.fileName)
        try bytes.prefix(4).write(to: file.appendingPathExtension("part"))
        try await Downloader(session: session).download(release.image, to: file, size: release.bytes, sha256: release.sha256)
        #expect(try Data(contentsOf: file) == bytes)

        let seen = SignedRedirectProtocol.lock.withLock { SignedRedirectProtocol.seen }
        let seenURLs = seen.compactMap { $0.url?.absoluteString }
        #expect(seenURLs.contains(cdnManifest))
        #expect(seenURLs.contains(cdnSignature))
        #expect(seenURLs.contains(cdnImage))
        let cdnImageRequest = try #require(seen.last { $0.url?.absoluteString == cdnImage })
        #expect(cdnImageRequest.value(forHTTPHeaderField: "Range") == "bytes=4-")
    }

    @Test func downloadRedirectOptInIsScopedToTheMirrorAndVersionedOSPath() throws {
        let header = "X-Gizlet-Download-Redirect"
        let path = "/assets/releases/v1.2.3/boards/gameconsole/r36s/SHA256SUMS"
        let checksum = URLRequest(gizletDownload: URL(string: "https://gizlet.cc" + path)!)
        #expect(checksum.value(forHTTPHeaderField: header) == "1")
        for address in [
            "https://gizlet.io" + path, "https://dl.gizway.com" + path, "https://gizlet.cc.example.org" + path,
            "http://gizlet.cc" + path, "https://gizlet.cc:8443" + path, "https://user@gizlet.cc" + path,
            "https://gizlet.cc" + path + "?key=value", "https://gizlet.cc/assets/releases/latest/manifest.json",
            "https://gizlet.cc/assets/releases/v1.2.3/", "https://gizlet.cc/assets/releases/v1.2.3/../x",
            "https://gizlet.cc/assets/macos/releases/v1.2.3/Gizlet.zip", "https://gizlet.cc/assets/github.com/u/r/v1.2.3/a.gzl",
        ] {
            let request = URLRequest(gizletDownload: try #require(URL(string: address)))
            #expect(request.value(forHTTPHeaderField: header) == nil, "\(address)")
        }
    }

    @Test func osReleaseFeedAllowsHTTPOnlyWithMatchingMirrorOverride() async throws {
        let manifest = Self.osManifest()
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let api = "http://127.0.0.1:8790/api/v1/os/releases/latest"
        let mirrorManifest = "http://127.0.0.1:8790/assets/releases/v0.4.6/manifest.json"
        let canonicalManifest = "https://gizlet.io/assets/releases/v0.4.6/manifest.json"
        let session = StubProtocol.session([
            mirrorManifest: .init(status: 200, body: manifest),
            mirrorManifest + ".sig": .init(status: 200, body: Data(signature.utf8)),
            api: .init(status: 200, body: Data(#"{"tag": "v0.4.6", "manifest_url": "\#(canonicalManifest)", "signature_url": "\#(canonicalManifest).sig"}"#.utf8)),
        ])

        // Without GIZLET_MIRROR override, plain HTTP latestURL is refused.
        let nonOverrideFeed = try OSReleaseFeed(latestURL: URL(string: api)!, key: key, session: session)
        await #expect(throws: FlashError.self) { try await nonOverrideFeed.latest() }

        // With matching http:// GIZLET_MIRROR override, canonical manifest_url is rewritten to the override origin.
        let overrideSite = GizletSite.resolve(mirrors: .empty, preferences: SitePreferences(), location: nil,
                                              environment: ["GIZLET_MIRROR": "http://127.0.0.1:8790"])
        let overrideFeed = try OSReleaseFeed(site: overrideSite, key: key, session: session)
        let release = try await overrideFeed.latest()
        #expect(release.image.absoluteString == "http://127.0.0.1:8790/assets/releases/v0.4.6/boards/gameconsole/r36s/gizlet-os-r36s.img.gz")

        // IPv6 literal GIZLET_MIRROR override works without double-bracketing the host.
        let ipv6API = "http://[::1]:8790/api/v1/os/releases/latest"
        let ipv6Manifest = "http://[::1]:8790/assets/releases/v0.4.6/manifest.json"
        let ipv6Session = StubProtocol.session([
            ipv6Manifest: .init(status: 200, body: manifest),
            ipv6Manifest + ".sig": .init(status: 200, body: Data(signature.utf8)),
            ipv6API: .init(status: 200, body: Data(#"{"tag": "v0.4.6", "manifest_url": "\#(canonicalManifest)", "signature_url": "\#(canonicalManifest).sig"}"#.utf8)),
        ])
        let ipv6Site = GizletSite.resolve(mirrors: .empty, preferences: SitePreferences(), location: nil,
                                          environment: ["GIZLET_MIRROR": "http://[::1]:8790"])
        let ipv6Feed = try OSReleaseFeed(site: ipv6Site, key: key, session: ipv6Session)
        let ipv6Release = try await ipv6Feed.latest()
        #expect(ipv6Release.image.absoluteString == "http://[::1]:8790/assets/releases/v0.4.6/boards/gameconsole/r36s/gizlet-os-r36s.img.gz")
    }

    @Test func updateFeedFollowsSiteAndRestrictsHTTPToOverride() async throws {
        let mirrors = try #require(SiteMirrorTable.parse("cn: gizlet.cc"))
        let cnSite = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "cn"), location: nil, environment: [:])
        let cnFeed = try UpdateFeed(site: cnSite)
        #expect(cnFeed.url.absoluteString == "https://gizlet.cc/assets/macos/latest.json")
        #expect(cnFeed.releases.absoluteString == "https://gizlet.cc/assets/macos/releases/")

        let plainHTTPFeed = try UpdateFeed(
            url: URL(string: "http://127.0.0.1:8791/assets/macos/latest.json")!,
            releases: URL(string: "http://127.0.0.1:8791/assets/macos/releases/")!
        )
        await #expect(throws: UpdateError.self) { try await plainHTTPFeed.latest() }

        let overrideSite = GizletSite.resolve(mirrors: .empty, preferences: SitePreferences(), location: nil,
                                              environment: ["GIZLET_MIRROR": "http://127.0.0.1:8791"])
        let session = StubProtocol.session([
            "http://127.0.0.1:8791/assets/macos/latest.json": .init(status: 200, body: try fixture("launcher-latest-v0.9.0.json")),
        ])
        let overrideFeed = try UpdateFeed(site: overrideSite, session: session)
        let release = try await overrideFeed.latest()
        #expect(release.version == "0.9.0")
        #expect(overrideFeed.url(of: release.archive, in: release).absoluteString == "http://127.0.0.1:8791/assets/macos/releases/v0.9.0/Gizlet-0.9.0.zip")
    }

    @Test func readsSignedUpdateManifests() throws {
        let manifest = """
            {"schema": 1, "version": "0.2.0", "tag": "v0.2.0", "minimum_macos": "14.0", "notes": {"en": "Faster", "zh-CN": "更快"},
             "archive": {"path": "Gizlet-0.2.0.zip", "sha256": "\(String(repeating: "1", count: 64))", "bytes": 10},
             "dmg": {"path": "Gizlet-0.2.0.dmg", "sha256": "\(String(repeating: "2", count: 64))", "bytes": 20}}
            """
        let (key, signature) = try sshSign(Data(manifest.utf8), namespace: TrustedKeys.launcherUpdateNamespace)
        let feed = try UpdateFeed(key: key)
        let envelope = try JSONEncoder().encode(UpdateEnvelope(schema: 1, manifest: manifest, signature: signature))
        let release = try feed.parse(envelope)
        #expect(release.version == "0.2.0")
        #expect(release.notes(for: "zh-CN") == "更快")
        #expect(feed.url(of: release.archive, in: release).absoluteString == "https://gizlet.io/assets/macos/releases/v0.2.0/Gizlet-0.2.0.zip")
        #expect(try compare(release, running: "0.1.0") == .available(release))
        #expect(try compare(release, running: "0.2.0") == .upToDate(release))
        #expect(try compare(release, running: "0.3.0") == .upToDate(release))
        #expect(throws: UpdateError.incompatible("14.0")) {
            try compare(release, running: "0.1.0", os: OperatingSystemVersion(majorVersion: 13, minorVersion: 6, patchVersion: 0))
        }

        let forged = try JSONEncoder().encode(UpdateEnvelope(schema: 1, manifest: manifest.replacingOccurrences(of: "0.2.0", with: "0.2.1"), signature: signature))
        #expect(throws: UpdateError.self) { try feed.parse(forged) }
        #expect(throws: UpdateError.self) { try UpdateFeed().parse(envelope) }
    }

    @Test func comparesVersions() {
        #expect(ReleaseVersion("1.10.0")! > ReleaseVersion("1.9.9")!)
        #expect(ReleaseVersion("v0.1.0")?.tag == "v0.1.0")
        for bad in ["1.0", "1.0.0.0", "01.0.0", "1.a.0", "", "1.0.0-beta", "1.0.0-dev.1"] {
            #expect(ReleaseVersion(bad) == nil, "\(bad)")
        }
        // OSReleaseVersion orders stable releases above their -dev.N prereleases, matching SemVer.
        let ordered = ["v0.43.5", "v0.43.6-dev.2", "v0.43.6-dev.10", "v0.43.6", "v0.44.0-dev.1"]
            .compactMap(OSReleaseVersion.init)
        #expect(ordered.count == 5)
        for index in 0..<(ordered.count - 1) {
            #expect(ordered[index] < ordered[index + 1])
        }
        #expect(OSReleaseVersion("v0.43.6-dev.10")?.isDev == true)
        #expect(OSReleaseVersion("v0.43.6-dev.10")?.tag == "v0.43.6-dev.10")
        #expect(OSReleaseVersion("v0.43.6")?.isDev == false)
        for bad in ["1.0", "v0.1.0-rc.1", "v0.1.0-dev.", "v0.1.0-dev.01", "v0.1.0-dev.a", ""] {
            #expect(OSReleaseVersion(bad) == nil, "\(bad)")
        }
    }

    @Test func validatesDevChannelManifestsAndSendsCDNRedirectHeader() async throws {
        let devBytes = Data("dev card image".utf8)
        let devTag = "v0.43.6-dev.12"
        let devManifest = Data("""
            {"schema_version":1,"tag":"\(devTag)","channel":"dev",
             "boards":{"rockchip":{"rk3326":{"image":{"path":"soc/rockchip/rk3326/gizlet-os-rk3326.img.gz","sha256":"\(sha256(of: devBytes))","bytes":\(devBytes.count)}}}}}
            """.utf8)
        let (key, devSig) = try sshSign(devManifest, namespace: TrustedKeys.osReleaseNamespace)
        let api = "https://gizlet.cc/api/v1/os/releases/latest"
        let devAPI = api + "?channel=dev"
        let devBase = "https://gizlet.cc/assets/releases/\(devTag)/"
        let devImageURL = devBase + "soc/rockchip/rk3326/gizlet-os-rk3326.img.gz"
        let session = StubProtocol.session([
            devAPI: .init(status: 200, body: Data(#"{"tag":"\#(devTag)","manifest_url":"https://gizlet.io/assets/releases/\#(devTag)/manifest.json","signature_url":"https://gizlet.io/assets/releases/\#(devTag)/manifest.json.sig"}"#.utf8)),
            devBase + "manifest.json": .init(status: 200, body: devManifest),
            devBase + "manifest.json.sig": .init(status: 200, body: Data(devSig.utf8)),
            devImageURL: .init(status: 200, body: devBytes),
        ])
        let feed = try OSReleaseFeed(latestURL: URL(string: api)!, key: key, session: session)
        let loaded = try await feed.latestRelease(channel: .dev)
        let rk = try #require(loaded.images[.rk3326])
        #expect(rk.tag == devTag)
        #expect(rk.image.absoluteString == devImageURL)
        // Download on gizlet.cc sends X-Gizlet-Download-Redirect: 1 for -dev.N tags too.
        let file = try temporaryDirectory().appendingPathComponent(rk.fileName)
        try await Downloader(session: session).download(rk.image, to: file, size: rk.bytes, sha256: rk.sha256)
        #expect(try Data(contentsOf: file) == devBytes)
        for url in [devBase + "manifest.json", devBase + "manifest.json.sig", devImageURL] {
            let req = try #require(StubProtocol.requests.last { $0.url?.absoluteString == url })
            #expect(req.value(forHTTPHeaderField: "X-Gizlet-Download-Redirect") == "1")
        }

        // Stable channel refuses dev manifests; dev rejects unlabelled dev manifests and accepts stable manifests right after a release.
        #expect(throws: FlashError.self) {
            try feed.images(manifest: devManifest, signature: devSig, base: URL(string: devBase)!, channel: .stable)
        }
        let unlabelledDev = Data("""
            {"schema_version":1,"tag":"\(devTag)",
             "boards":{"rockchip":{"rk3326":{"image":{"path":"soc/rockchip/rk3326/gizlet-os-rk3326.img.gz","sha256":"\(sha256(of: devBytes))","bytes":\(devBytes.count)}}}}}
            """.utf8)
        let (k2, s2) = try sshSign(unlabelledDev, namespace: TrustedKeys.osReleaseNamespace)
        #expect(throws: FlashError.self) {
            try OSReleaseFeed(key: k2).images(manifest: unlabelledDev, signature: s2, base: URL(string: devBase)!, channel: .dev)
        }
        // Right after a stable release ships, ?channel=dev returns the stable vX.Y.Z manifest without a channel field.
        let stableManifest = Self.osManifest(tag: "v0.43.6")
        let (k3, s3) = try sshSign(stableManifest, namespace: TrustedKeys.osReleaseNamespace)
        let devStable = try OSReleaseFeed(key: k3).images(manifest: stableManifest, signature: s3, base: URL(string: "https://gizlet.io/assets/releases/v0.43.6/")!, channel: .dev)
        #expect(devStable[.r36s]?.tag == "v0.43.6")
        // Legacy dev manifest without boards returns empty map gracefully on dev, and fails on stable.
        let noBoardsDev = Data(#"{"schema_version":1,"tag":"v0.43.6-dev.1","channel":"dev"}"#.utf8)
        let (k4, s4) = try sshSign(noBoardsDev, namespace: TrustedKeys.osReleaseNamespace)
        let empty = try OSReleaseFeed(key: k4).images(manifest: noBoardsDev, signature: s4, base: URL(string: "https://gizlet.io/assets/releases/v0.43.6-dev.1/")!, channel: .dev)
        #expect(empty.isEmpty)
        #expect(throws: FlashError.self) {
            try OSReleaseFeed(key: k4).images(manifest: noBoardsDev, signature: s4, base: URL(string: "https://gizlet.io/assets/releases/v0.43.6-dev.1/")!, channel: .stable)
        }
    }

    /// latest.json as devops/release.py writes it, signed with the production update key.
    @Test func readsAManifestTheReleaseToolSigned() throws {
        let release = try UpdateFeed().parse(try fixture("launcher-latest-v0.9.0.json"))
        #expect(release.version == "0.9.0")
        #expect(release.minimumMacOS == "14.0")
        #expect(release.archive.path == "Gizlet-0.9.0.zip")
        #expect(release.notes(for: "zh-CN") == "Fixture release.")
    }
}

@Suite struct UpdateInstallerTests {
    @Test func refusesAnAppThatIsNotGizletsRelease() throws {
        let directory = try temporaryDirectory()
        let app = directory.appendingPathComponent("Gizlet.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let release = LauncherRelease(schema: 1, version: "0.2.0", tag: "v0.2.0", commit: nil, minimumMacOS: "14.0", publishedAt: nil, notes: [:],
                                      archive: ReleaseFile(path: "a.zip", sha256: String(repeating: "1", count: 64), bytes: 1),
                                      dmg: ReleaseFile(path: "a.dmg", sha256: String(repeating: "2", count: 64), bytes: 1))
        let installer = UpdateInstaller(feed: try UpdateFeed(), workDirectory: directory)
        try (["CFBundleIdentifier": "io.gizlet.macos", "CFBundleShortVersionString": "0.1.9"] as NSDictionary).write(to: app.appendingPathComponent("Info.plist"))
        #expect(throws: UpdateError.verification("the app is not Gizlet 0.2.0")) { try installer.verify(directory.appendingPathComponent("Gizlet.app"), release: release) }
        try (["CFBundleIdentifier": "io.gizlet.macos", "CFBundleShortVersionString": "0.2.0"] as NSDictionary).write(to: app.appendingPathComponent("Info.plist"))
        #expect(throws: UpdateError.self) { try installer.verify(directory.appendingPathComponent("Gizlet.app"), release: release) }
    }

    @Test func knowsWhereTheAppCannotBeReplaced() {
        #expect(UpdateInstaller.replaceableLocation(of: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1/d/Gizlet.app")) != nil)
        #expect(UpdateInstaller.replaceableLocation(of: URL(fileURLWithPath: "/Volumes/Gizlet/Gizlet.app")) != nil)
        #expect(UpdateInstaller.replaceableLocation(of: URL(fileURLWithPath: "/System/Applications/Calculator.app")) != nil)
    }
}
