import Darwin
import Foundation
@testable import GizletCore
import Testing

@Suite(.serialized) struct StoreTests {
    let api = URL(string: "https://store.test")!

    func offer(repo: String, repositoryID: UInt64, package: Data, version: String = "1.0.0") -> StubProtocol.Response {
        let sha = sha256(of: package)
        let url = "https://dl.test/\(repo.replacingOccurrences(of: "/", with: "_"))-\(version).gzl"
        StubProtocol.responses[url] = .init(status: 200, body: package)
        let body = """
            {"repo": "\(repo)", "repository_id": \(repositoryID), "id": "dev.example.hello", "name": "Hello", "kind": "app",
             "version": "\(version)", "tag": "v\(version)",
             "package": {"file": "x.gzl", "target": "\(hostTarget)", "tier": "lite", "size": \(package.count), "sha256": "\(sha)", "url": "\(url)"}}
            """
        return .init(status: 200, body: Data(body.utf8))
    }

    func installer(_ directory: URL, _ stubs: [String: StubProtocol.Response]) -> StoreInstaller {
        let session = StubProtocol.session(stubs)
        return StoreInstaller(library: AppLibrary(root: DataRoot(url: directory)), client: StoreClient(api: api, session: session),
                              downloader: Downloader(session: session))
    }

    @Test func installsFromTheStoreAndRecordsTheOrigin() async throws {
        let directory = try temporaryDirectory()
        let stubs = ["https://store.test/v1/gizlets/github.com/dev/hello/install": offer(repo: "github.com/dev/hello", repositoryID: 7, package: makePackage())]
        let store = installer(directory, stubs)
        let app = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        #expect(app.id == "dev.example.hello")
        #expect(store.origins()["dev.example.hello"]?.repositoryID == 7)
        #expect(store.origins()["dev.example.hello"]?.repo == "github.com/dev/hello")
    }

    @Test func canCancelBeforeInstallingTheVerifiedDownload() async throws {
        let directory = try temporaryDirectory()
        let stubs = ["https://store.test/v1/gizlets/github.com/dev/hello/install": offer(repo: "github.com/dev/hello", repositoryID: 7, package: makePackage())]
        let store = installer(directory, stubs)
        await #expect(throws: CancellationError.self) {
            try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false },
                                    beginInstall: { throw CancellationError() }, progress: { _, _ in })
        }
        #expect(store.library.app("dev.example.hello") == nil)
        #expect(store.origins().isEmpty)
    }

    @Test func discoverFollowsHeroCursorsWithoutChangingOrdinaryBrowse() async throws {
        let host = testHost()
        let first = (1...50).map { n in
            #"{"repo":"github.com/dev/item-\#(n)","id":"dev.item-\#(n)","name":"Item \#(n)","hero":true,"awesome":false}"#
        }.joined(separator: ",")
        let pages = Answers([
            .json(200, #"{"gizlets":[\#(first)],"next_cursor":"a+/=&"}"#),
            .json(200, #"{"gizlets":[{"repo":"github.com/dev/rt","id":"dev.rt","name":"RT","kind":"runtime","hero":true}],"next_cursor":"b"}"#),
            .json(200, """
                {"gizlets":[
                    {"repo":"github.com/dev/not-marked","id":"dev.no","name":"No","hero":false,"awesome":true},
                    {"repo":"github.com/dev/legacy","id":"dev.legacy","name":"Legacy"},
                    {"repo":"gizlet.io/dev/final","id":"dev.final","name":"Last","kind":"service","hero":true}
                ],"next_cursor":"a+/=&"}
                """),
            .error(500, "unexpected_repeat"),
        ])
        let session = RouteProtocol.session(host: host) { request in
            if request.url.query?.contains("hero=1") == true { return pages.next() }
            return .json(200, #"{"gizlets":[{"repo":"github.com/dev/top","id":"dev.top","name":"Top"}],"next_cursor":"unused"}"#)
        }
        let client = StoreClient(api: URL(string: "https://\(host)/api")!, session: session)
        let slides = try await client.discoverHeroes()
        #expect(slides.map(\.name) == (1...50).map { "Item \($0)" } + ["Last"])
        let top = try await client.browse()
        #expect(top.map(\.name) == ["Top"])
        let urls = RouteProtocol.requests(to: host).map(\.url)
        #expect(urls.count == 4)
        let queries = urls.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
        for query in queries.prefix(3) {
            #expect(query.contains(URLQueryItem(name: "hero", value: "1")))
            #expect(query.contains(URLQueryItem(name: "hosted", value: "1")))
            #expect(query.contains(URLQueryItem(name: "channel", value: "dev")))
            #expect(!query.contains { ["mark", "sort", "kind", "category"].contains($0.name) })
        }
        #expect(queries.compactMap { $0.first { $0.name == "cursor" }?.value } == ["a+/=&", "b"])
        #expect(urls.contains { $0.query?.contains("%2B") == true })
        #expect(queries.last?.contains(URLQueryItem(name: "kind", value: "app")) == true)
    }

    @Test func discoverKeepsEarlierHeroesOnFailureAndPropagatesCancellation() async throws {
        let host = testHost()
        let pages = Answers([
            .json(200, #"{"gizlets":[{"repo":"github.com/dev/first","id":"dev.first","name":"First","hero":true}],"next_cursor":"more"}"#),
            .error(503, "offline"),
        ])
        let session = RouteProtocol.session(host: host) { _ in pages.next() }
        let client = StoreClient(api: URL(string: "https://\(host)/api")!, session: session)
        let slides = try await client.discoverHeroes()
        #expect(slides.map(\.name) == ["First"])
        let empty = try await client.discoverHeroes()
        #expect(empty.isEmpty)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.discoverHeroes()
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(RouteProtocol.requests(to: host).count == 3)
    }

    @Test func rewritesStoreArtworkAndPackageURLsToCurrentSite() async throws {
        let mirrors = try #require(SiteMirrorTable.parse("cn: gizlet.cc"))
        let site = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "cn"), location: nil, environment: [:])
        let package = makePackage()
        let sha = sha256(of: package)
        let session = StubProtocol.session([
            "https://gizlet.cc/api/v1/featured": .init(status: 200, body: Data("""
                {"hero":[{"repo":"github.com/dev/hello","id":"dev.example.hello","name":"Hello",
                  "icon_url":"https://gizlet.io/assets/icons/hello.png",
                  "cover_url":"https://gizlet.io/assets/covers/hello.jpg",
                  "share_url":"https://gizlet.io/gizlets/hello"}],
                 "sections":[]}
                """.utf8)),
            "https://gizlet.cc/api/v1/gizlets/github.com/dev/hello": .init(status: 200, body: Data("""
                {"repo":"github.com/dev/hello","id":"dev.example.hello","name":"Hello",
                 "icon_url":"https://gizlet.io/assets/icons/hello.png",
                 "screenshots":["https://gizlet.io/assets/shots/1.png","https://cdn.example/assets/2.png"],
                 "packages":[{"file":"x.gzl","target":"\(hostTarget)","tier":"lite","size":\(package.count),"sha256":"\(sha)","url":"https://gizlet.io/assets/pkgs/x.gzl"}]}
                """.utf8)),
            "https://gizlet.cc/api/v1/gizlets/github.com/dev/hello/install": .init(status: 200, body: Data("""
                {"repo":"github.com/dev/hello","repository_id":7,"id":"dev.example.hello","name":"Hello","kind":"app",
                 "version":"1.0.0","tag":"v1.0.0",
                 "package":{"file":"x.gzl","target":"\(hostTarget)","tier":"lite","size":\(package.count),"sha256":"\(sha)","url":"https://gizlet.io/assets/pkgs/x.gzl"}}
                """.utf8)),
            "https://gizlet.cc/assets/pkgs/x.gzl": .init(status: 200, body: package),
        ])

        let client = StoreClient(site: site, session: session)
        let featured = try await client.featured()
        #expect(featured.hero.first?.iconURL?.absoluteString == "https://gizlet.cc/assets/icons/hello.png")
        #expect(featured.hero.first?.coverURL?.absoluteString == "https://gizlet.cc/assets/covers/hello.jpg")
        #expect(featured.hero.first?.shareURL?.absoluteString == "https://gizlet.io/gizlets/hello")

        let detail = try await client.detail("github.com/dev/hello")
        #expect(detail.screenshots.map(\.absoluteString) == ["https://gizlet.cc/assets/shots/1.png", "https://cdn.example/assets/2.png"])
        #expect(detail.packages.first?.url?.absoluteString == "https://gizlet.cc/assets/pkgs/x.gzl")

        let directory = try temporaryDirectory()
        let store = StoreInstaller(library: AppLibrary(root: DataRoot(url: directory)), client: client, downloader: Downloader(session: session))
        let installed = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        #expect(installed.id == "dev.example.hello")
    }

    @Test func allowsPlainHTTPDownloadOnlyForMatchingMirrorOverrideOrigin() async throws {
        let package = makePackage()
        let sha = sha256(of: package)
        let directory = try temporaryDirectory()

        // Without GIZLET_MIRROR, even http://localhost is rejected.
        let localhostInstallURL = "https://gizlet.io/api/v1/gizlets/github.com/dev/local/install"
        let localhostSession = StubProtocol.session([
            localhostInstallURL: .init(status: 200, body: Data("""
                {"repo":"github.com/dev/local","repository_id":1,"id":"dev.example.hello","name":"Hello","kind":"app",
                 "version":"1.0.0","tag":"v1.0.0",
                 "package":{"file":"x.gzl","target":"\(hostTarget)","tier":"lite","size":\(package.count),"sha256":"\(sha)","url":"http://localhost:8787/assets/x.gzl"}}
                """.utf8)),
        ])
        let defaultInstaller = StoreInstaller(
            library: AppLibrary(root: DataRoot(url: directory)),
            client: StoreClient(site: .default, session: localhostSession),
            downloader: Downloader(session: localhostSession)
        )
        await #expect(throws: StoreInstallError.badPackage) {
            try await defaultInstaller.install(repo: "github.com/dev/local", isRunning: { _ in false }, progress: { _, _ in })
        }

        // With GIZLET_MIRROR=http://127.0.0.1:8787, matching HTTP origin succeeds (including rewritten gizlet.io assets),
        // while a different HTTP port is still rejected.
        let overrideSite = GizletSite.resolve(mirrors: .empty, preferences: SitePreferences(), location: nil,
                                              environment: ["GIZLET_MIRROR": "http://127.0.0.1:8787/"])
        let overrideSession = StubProtocol.session([
            "http://127.0.0.1:8787/api/v1/gizlets/github.com/dev/ok/install": .init(status: 200, body: Data("""
                {"repo":"github.com/dev/ok","repository_id":2,"id":"dev.example.hello","name":"Hello","kind":"app",
                 "version":"1.0.0","tag":"v1.0.0",
                 "package":{"file":"x.gzl","target":"\(hostTarget)","tier":"lite","size":\(package.count),"sha256":"\(sha)","url":"https://gizlet.io/assets/x.gzl"}}
                """.utf8)),
            "http://127.0.0.1:8787/assets/x.gzl": .init(status: 200, body: package),
            "http://127.0.0.1:8787/api/v1/gizlets/github.com/dev/badport/install": .init(status: 200, body: Data("""
                {"repo":"github.com/dev/badport","repository_id":3,"id":"dev.example.other","name":"Other","kind":"app",
                 "version":"1.0.0","tag":"v1.0.0",
                 "package":{"file":"x.gzl","target":"\(hostTarget)","tier":"lite","size":\(package.count),"sha256":"\(sha)","url":"http://127.0.0.1:9999/assets/x.gzl"}}
                """.utf8)),
        ])
        let overrideInstaller = StoreInstaller(
            library: AppLibrary(root: DataRoot(url: directory)),
            client: StoreClient(site: overrideSite, session: overrideSession),
            downloader: Downloader(session: overrideSession)
        )
        let installed = try await overrideInstaller.install(repo: "github.com/dev/ok", isRunning: { _ in false }, progress: { _, _ in })
        #expect(installed.id == "dev.example.hello")
        await #expect(throws: StoreInstallError.badPackage) {
            try await overrideInstaller.install(repo: "github.com/dev/badport", isRunning: { _ in false }, progress: { _, _ in })
        }
    }

    @Test func anotherRepositoryReplacesAnInstalledAppAndItsRecord() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [
            "https://store.test/v1/gizlets/github.com/dev/hello/install": offer(repo: "github.com/dev/hello", repositoryID: 7, package: makePackage()),
            "https://store.test/v1/gizlets/github.com/other/hello/install": offer(repo: "github.com/other/hello", repositoryID: 9, package: makePackage(manifest: manifestJSON(version: "9.0.0"))),
        ])
        try await store.install(repo: "github.com/dev/hello", channel: .dev, isRunning: { _ in false }, progress: { _, _ in })
        let saves = ProfileStore(directory: store.library.root.profiles.appendingPathComponent("p1")).saveDirectory(for: "dev.example.hello")
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
        try Data("level 9".utf8).write(to: saves.appendingPathComponent("save.dat"))
        let replaced = try await store.install(repo: "github.com/other/hello", isRunning: { _ in false }, progress: { _, _ in })
        #expect(replaced.manifest.version == "9.0.0")
        let origin = try #require(store.origin(for: "dev.example.hello"))
        #expect((origin.repo, origin.repositoryID, origin.channel) == ("github.com/other/hello", 9, .stable))
        #expect(try Data(contentsOf: saves.appendingPathComponent("save.dat")) == Data("level 9".utf8))
        // The first repository takes it back the same way.
        try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        #expect(store.origin(for: "dev.example.hello")?.repo == "github.com/dev/hello")
        #expect(store.library.app("dev.example.hello")?.manifest.version == "1.0.0")
    }

    @Test func rejectedOriginDoesNotReplaceInstalledPackage() throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [:])
        let id = "dev.example.hello"
        let firstPackage = try write(makePackage(), to: directory, name: "first.gzl")
        let firstOrigin = StoreOrigin(repo: "github.com/dev/hello", repositoryID: 7, version: "1.0.0",
                                      tag: "v1.0.0", sha256: try sha256(of: firstPackage))
        _ = try store.library.install(firstPackage, expectedID: id, origin: firstOrigin, isRunning: { _ in false })
        let replacement = try write(makePackage(manifest: manifestJSON(version: "2.0.0")), to: directory, name: "replacement.gzl")
        var invalidOrigin = firstOrigin
        invalidOrigin.tag = String(repeating: "a", count: 65_537)
        #expect(throws: PackageError.invalid("the app source record is too large")) {
            try store.library.install(replacement, expectedID: id, origin: invalidOrigin, isRunning: { _ in false })
        }
        let reopened = installer(directory, [:])
        #expect(reopened.library.app(id)?.manifest.version == "1.0.0")
        #expect(reopened.origin(for: id) == firstOrigin)
    }

    @Test func localReplacementIgnoresLegacyStoreOrigin() throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [:])
        let firstPackage = try write(makePackage(), to: directory, name: "first.gzl")
        let first = try store.library.install(firstPackage)
        let legacyOrigin = StoreOrigin(repo: "github.com/dev/hello", repositoryID: 7, version: "1.0.0",
                                       tag: "v1.0.0", sha256: try sha256(of: firstPackage))
        let legacyFile = store.library.root.store.appendingPathComponent("origins.json")
        try writeAtomically(JSONEncoder().encode([first.id: legacyOrigin]), to: legacyFile)
        try #require(removexattr(first.directory.path, "io.gizlet.store-origin", XATTR_NOFOLLOW) == 0)
        #expect(store.origin(for: first.id) == legacyOrigin)
        let replacement = try write(makePackage(manifest: manifestJSON(version: "2.0.0")), to: directory, name: "replacement.gzl")
        try store.installFile(replacement, isRunning: { _ in false })
        let reopened = installer(directory, [:])
        #expect(reopened.library.app(first.id)?.manifest.version == "2.0.0")
        #expect(reopened.origin(for: first.id) == nil)
        #expect(FileManager.default.fileExists(atPath: legacyFile.path))
    }

    @Test func aRepositoryReplacedAtTheSamePathReplacesTheApp() async throws {
        let directory = try temporaryDirectory()
        let key = "https://store.test/v1/gizlets/github.com/dev/hello/install"
        let store = installer(directory, [key: offer(repo: "github.com/dev/hello", repositoryID: 7, package: makePackage())])
        try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        StubProtocol.responses[key] = offer(repo: "github.com/dev/hello", repositoryID: 8, package: makePackage(manifest: manifestJSON(version: "2.0.0")))
        let replaced = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        #expect(replaced.manifest.version == "2.0.0")
        #expect(store.origin(for: "dev.example.hello")?.repositoryID == 8)
    }

    @Test func aFileInstalledWhileDownloadingIsReplacedByTheStoreInstall() async throws {
        let directory = try temporaryDirectory()
        let response = offer(repo: "github.com/dev/late", repositoryID: 5, package: makePackage(manifest: manifestJSON(version: "2.0.0")))
        let store = installer(directory, ["https://store.test/v1/gizlets/github.com/dev/late/install": response])
        let local = try write(makePackage(manifest: manifestJSON(version: "1.5.0")), to: directory, name: "local.gzl")
        // While the Store package downloads, the user installs the same app from a file.
        let packageURL = try #require(String(decoding: response.body, as: UTF8.self).range(of: #"https://dl\.test/[^"]+"#, options: .regularExpression))
        StubProtocol.onLoad[String(String(decoding: response.body, as: UTF8.self)[packageURL])] = {
            _ = try? store.installFile(local, isRunning: { _ in false })
        }
        let installed = try await store.install(repo: "github.com/dev/late", isRunning: { _ in false }, progress: { _, _ in })
        #expect(installed.manifest.version == "2.0.0")
        #expect(store.origins()["dev.example.hello"]?.repo == "github.com/dev/late")
    }

    @Test func refusesADamagedDownload() async throws {
        let directory = try temporaryDirectory()
        var response = offer(repo: "github.com/dev/broken", repositoryID: 3, package: makePackage())
        let text = String(decoding: response.body, as: UTF8.self)
        let sha = try #require(text.range(of: #"[0-9a-f]{64}"#, options: .regularExpression))
        response.body = Data(text.replacingCharacters(in: sha, with: String(repeating: "a", count: 64)).utf8)
        let store = installer(directory, ["https://store.test/v1/gizlets/github.com/dev/broken/install": response])
        await #expect(throws: DownloadError.checksumMismatch) {
            try await store.install(repo: "github.com/dev/broken", isRunning: { _ in false }, progress: { _, _ in })
        }
        #expect(store.library.list().isEmpty)
    }

    @Test func resumesAPartialDownload() async throws {
        let directory = try temporaryDirectory()
        let body = Data((0..<300_000).map { UInt8($0 % 251) })
        let session = StubProtocol.session(["https://dl.test/big": .init(status: 200, body: body)])
        let destination = directory.appendingPathComponent("big")
        try body.prefix(100_000).write(to: destination.appendingPathExtension("part"))
        StubProtocol.requests.removeAll()
        try await Downloader(session: session).download(URL(string: "https://dl.test/big")!, to: destination, size: UInt64(body.count), sha256: sha256(of: body))
        #expect(try Data(contentsOf: destination) == body)
        #expect(StubProtocol.requests.last { $0.url?.absoluteString == "https://dl.test/big" }?.value(forHTTPHeaderField: "Range") == "bytes=100000-")
    }

    @Test func asksForUpdatesOfStoreAppsOnly() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [
            "https://store.test/v1/gizlets/github.com/dev/hello/install": offer(repo: "github.com/dev/hello", repositoryID: 7, package: makePackage()),
            "https://store.test/v1/updates": .init(status: 200, body: Data(#"{"gizlets": [{"repo": "github.com/dev/hello", "repository_id": 7, "id": "dev.example.hello", "installed": "1.0.0", "status": "current"}]}"#.utf8)),
        ])
        #expect(try await store.updates().isEmpty)
        try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        let updates = try await store.updates()
        #expect(updates.map(\.status) == ["current"])
        let request = try #require(StubProtocol.requests.last { $0.url?.path == "/v1/updates" })
        let body = try JSONSerialization.jsonObject(with: request.httpBodyStream.map { stream in
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            return data
        } ?? request.httpBody ?? Data()) as? [String: Any]
        #expect(body?["target"] as? String == hostTarget)
    }

    @Test func asksForUpdatesInBatchesOf200() async throws {
        // Answers each app in the request as current, whatever the batch.
        final class Echo: URLProtocol {
            nonisolated(unsafe) static var batches: [Int] = []
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                var body = Data()
                if let stream = request.httpBodyStream {
                    stream.open()
                    var buffer = [UInt8](repeating: 0, count: 65536)
                    while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(buffer, count: n) }
                    stream.close()
                }
                let sent = (try? JSONSerialization.jsonObject(with: request.httpBody ?? body) as? [String: Any])?["installed"] as? [[String: Any]] ?? []
                Echo.batches.append(sent.count)
                let answers = sent.map { #"{"repo": "\#($0["repo"] as! String)", "id": "\#($0["id"] as! String)", "installed": "1.0.0", "status": "current"}"# }
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(#"{"gizlets": [\#(answers.joined(separator: ","))]}"#.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Echo.self]
        let client = StoreClient(api: api, platform: Platform(targets: ["aarch64-apple-darwin"]), session: URLSession(configuration: configuration))
        let installed = (0..<450).map { StoreClient.InstalledItem(repo: "github.com/dev/app\($0)", repositoryID: UInt64($0), id: "dev.example.app\($0)", version: "1.0.0") }
        let statuses = try await client.updates(installed)
        #expect(Echo.batches == [200, 200, 50])
        #expect(Set(statuses.map(\.appID)).count == 450)
    }

    @Test func reportsStoreErrors() async throws {
        let session = StubProtocol.session([
            "https://store.test/v1/gizlets/github.com/dev/linux/install": .init(status: 404, body: Data(#"{"error": {"code": "no_compatible_package", "message": "No package for this Mac"}}"#.utf8)),
        ])
        let client = StoreClient(api: api, platform: Platform(targets: ["aarch64-apple-darwin"]), session: session)
        await #expect(throws: StoreAPIError(status: 404, code: "no_compatible_package", message: "No package for this Mac")) {
            try await client.offer("github.com/dev/linux")
        }
        await #expect(throws: StoreAPIError.self) { try await client.detail("github.com/../etc") }
    }

    @Test func decodesTheLiveDetailShape() throws {
        let json = #"{"repo":"github.com/gizlet/little-prince","id":"io.gizlet.littleprince","name":"The Little Prince","names":{"zh-CN":"小王子"},"kind":"app","category":"game","targets":["aarch64-unknown-linux-gnu","aarch64-apple-darwin"],"tiers":["lite"],"screenshots":["https://dl.gizlet.io/a.png"],"controls":[{"button":"a","action":"Jump","actions":{"zh-CN":"跳跃"}}],"packages":[{"file":"a.gzl","target":"aarch64-apple-darwin","tier":"lite","size":1,"sha256":null,"url":null}],"about_urls":{"en":"https://dl.gizlet.io/about.md"}}"#
        let detail = try JSONDecoder().decode(StoreDetail.self, from: Data(json.utf8))
        #expect(detail.summary.name(for: "zh-CN") == "小王子")
        #expect(detail.summary.runs(on: Platform(targets: ["aarch64-apple-darwin"])))
        #expect(!detail.summary.runs(on: Platform(targets: ["x86_64-apple-darwin"])))
        #expect(detail.package(for: Platform(targets: ["aarch64-apple-darwin"]))?.file == "a.gzl")
        #expect(detail.controls.first?.action(for: "zh-CN") == "跳跃")
    }

    @Test func rewritesAndDecodesRuntimeDependenciesOnOffersAndUpdates() async throws {
        let mirrors = try #require(SiteMirrorTable.parse("cn: gizlet.cc"))
        let site = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "cn"), location: nil, environment: [:])
        let sha = String(repeating: "a", count: 64)
        let rtSha = String(repeating: "b", count: 64)
        let session = StubProtocol.session([
            "https://gizlet.cc/api/v1/gizlets/gizlet.io/idy/game/install": .init(status: 200, body: Data("""
                {"repo":"gizlet.io/idy/game","repository_id":null,"id":"io.gizlet.game","name":"Game","kind":"app",
                 "version":"1.0.0","tag":"v1.0.0",
                 "package":{"file":"g.gzl","target":"\(hostTarget)","tier":"lite","size":10,"sha256":"\(sha)","url":"https://gizlet.io/assets/g.gzl"},
                 "runtimes":[{"repo":"github.com/gizlet/rt","repository_id":12,"id":"io.gizlet.rt","version":"2.0.0","tag":"v2.0.0",
                              "url":"https://gizlet.io/assets/rt.gzl","sha256":"\(rtSha)","size":20,"channel":"stable"}]}
                """.utf8)),
            "https://gizlet.cc/api/v1/updates": .init(status: 200, body: Data("""
                {"gizlets":[{"repo":"gizlet.io/idy/game","repository_id":null,"id":"io.gizlet.game","installed":"0.9.0",
                             "status":"update","version":"1.0.0","tag":"v1.0.0","platform":"r36s",
                             "package":{"file":"g.gzl","target":"\(hostTarget)","tier":"lite","size":10,"sha256":"\(sha)","url":"https://gizlet.io/assets/g.gzl"},
                             "runtimes":[{"repo":"gizlet.io/idy/rt2","repository_id":null,"id":"io.gizlet.rt2","version":"1.1.0",
                                          "url":"https://gizlet.io/assets/rt2.gzl","sha256":"\(rtSha)","size":30,"channel":"dev"}]}]}
                """.utf8)),
        ])
        let client = StoreClient(site: site, platform: Platform(targets: [hostTarget]), session: session)
        let offer = try await client.offer("gizlet.io/idy/game")
        #expect(offer.repositoryID == nil)
        #expect(offer.runtimes.count == 1)
        #expect(offer.runtimes[0].url?.absoluteString == "https://gizlet.cc/assets/rt.gzl")

        let statuses = try await client.updates([StoreClient.InstalledItem(repo: "gizlet.io/idy/game", repositoryID: nil, id: "io.gizlet.game", version: "0.9.0")])
        #expect(statuses.count == 1)
        #expect(statuses[0].platform == "r36s")
        #expect(statuses[0].runtimes.count == 1)
        #expect(statuses[0].runtimes[0].repositoryID == nil)
        #expect(statuses[0].runtimes[0].channel == .dev)
        #expect(statuses[0].runtimes[0].url?.absoluteString == "https://gizlet.cc/assets/rt2.gzl")
    }

    @Test func filtersGamesAndAppsByPlatformAndDefaultsNullAppPlatformToNative() async throws {
        #expect(StoreGamePlatform.allCases == [.native, .port, .portmaster, .nes, .snes, .gb, .gba, .pce, .wswan, .psp, .dc, .naomi, .atomiswave])
        #expect(StoreGamePlatform.storeFilterCases == [.native, .port, .nes, .snes, .gb, .gba, .pce, .wswan, .psp, .dc, .naomi, .atomiswave])
        #expect(!StoreGamePlatform.portmaster.isShownInStoreFilter)
        #expect(StoreGamePlatform.port.isShownInStoreFilter)
        let session = StubProtocol.session([
            "https://store.test/v1/gizlets": .init(status: 200, body: Data("""
                {"gizlets":[
                  {"repo":"github.com/dev/legacy-game","id":"dev.example.legacy","name":"Legacy","kind":"app","category":"game","platform":null},
                  {"repo":"github.com/dev/port-game","id":"dev.example.port","name":"Port","kind":"app","category":"game","platform":"port"},
                  {"repo":"github.com/dev/pm-game","id":"dev.example.pm","name":"PM","kind":"app","category":"game","platform":"portmaster"},
                  {"repo":"github.com/dev/plain-app","id":"dev.example.app","name":"App","kind":"app","category":"app","platform":null},
                  {"repo":"github.com/dev/nes-app","id":"dev.example.nesapp","name":"NES Tracker","kind":"app","category":"app","platform":"nes"},
                  {"repo":"github.com/dev/svc","id":"dev.example.svc","name":"Svc","kind":"service","category":null,"platform":null},
                  {"repo":"github.com/dev/rt","id":"dev.example.rt","name":"RT","kind":"runtime","category":"app","platform":null}
                ]}
                """.utf8)),
        ])
        let client = StoreClient(api: api, session: session)
        let items = try await client.browse(category: "app", platform: "nes")
        let reqURL = try #require(StubProtocol.requests.last { $0.url?.path == "/v1/gizlets" }?.url)
        let queryItems = URLComponents(url: reqURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(queryItems.contains(URLQueryItem(name: "category", value: "app")))
        #expect(queryItems.contains(URLQueryItem(name: "platform", value: "nes")))

        #expect(items[0].effectiveGamePlatform == "native")
        #expect(items[0].gamePlatform == .native)
        #expect(items[1].effectiveGamePlatform == "port")
        #expect(items[1].gamePlatform == .port)
        #expect(items[2].effectiveGamePlatform == "portmaster")
        #expect(items[2].gamePlatform == .portmaster)
        #expect(items[3].effectiveGamePlatform == "native")
        #expect(items[3].gamePlatform == .native)
        #expect(items[4].effectiveGamePlatform == "nes")
        #expect(items[4].gamePlatform == .nes)
        #expect(items[5].effectiveGamePlatform == nil)
        #expect(items[6].isRuntime && items[6].effectiveGamePlatform == nil)
    }

    @Test func sendsSplitCapabilityAndRewritesSplitAssetURLs() async throws {
        let mirrors = try #require(SiteMirrorTable.parse("cn: gizlet.cc"))
        let site = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "cn"), location: nil, environment: [:])
        let sha = String(repeating: "a", count: 64)
        let assetSha = String(repeating: "b", count: 64)
        let session = StubProtocol.session([
            "https://gizlet.cc/api/v1/featured": .init(status: 200, body: Data(#"{"hero": [], "sections": []}"#.utf8)),
            "https://gizlet.cc/api/v1/gizlets": .init(status: 200, body: Data(#"{"gizlets": []}"#.utf8)),
            "https://gizlet.cc/api/v1/gizlets/gizlet.io/idy/sky/install": .init(status: 200, body: Data("""
                {"repo":"gizlet.io/idy/sky","repository_id":null,"id":"io.gizlet.sky","name":"Sky","kind":"app",
                 "version":"1.0.0","tag":"v1.0.0",
                 "package":{"file":"sky.gzl","target":"\(hostTarget)","tier":"lite","size":100,"sha256":"\(sha)","url":"https://gizlet.io/assets/sky.gzl",
                            "assets":[{"name":"common","mount":"assets","file":"io.gizlet.sky-assets-common.gzla","size":500,"sha256":"\(assetSha)","url":"https://gizlet.io/assets/common.gzla"}]}}
                """.utf8)),
            "https://gizlet.cc/api/v1/updates": .init(status: 200, body: Data("""
                {"gizlets":[
                  {"repo":"gizlet.io/idy/sky","repository_id":null,"id":"io.gizlet.sky","installed":"0.9.0",
                   "status":"update","version":"1.0.0","tag":"v1.0.0",
                   "package":{"file":"sky.gzl","target":"\(hostTarget)","tier":"lite","size":100,"sha256":"\(sha)","url":"https://gizlet.io/assets/sky.gzl",
                              "assets":[{"name":"common","mount":"assets","file":"io.gizlet.sky-assets-common.gzla","size":500,"sha256":"\(assetSha)","url":"https://gizlet.io/assets/common.gzla"}]}},
                  {"repo":"gizlet.io/idy/newer","repository_id":null,"id":"io.gizlet.newer","installed":"0.1.0",
                   "status":"launcher_upgrade_required"}
                ]}
                """.utf8)),
        ])
        let client = StoreClient(site: site, platform: Platform(targets: [hostTarget]), session: session)
        _ = try await client.featured()
        _ = try await client.browse()
        let offer = try await client.offer("gizlet.io/idy/sky")
        #expect(offer.package.splitAssets.count == 1)
        #expect(offer.package.splitAssets[0].url?.absoluteString == "https://gizlet.cc/assets/common.gzla")
        #expect(offer.package.totalSize == 600)

        let statuses = try await client.updates([
            StoreClient.InstalledItem(repo: "gizlet.io/idy/sky", repositoryID: nil, id: "io.gizlet.sky", version: "0.9.0"),
            StoreClient.InstalledItem(repo: "gizlet.io/idy/newer", repositoryID: nil, id: "io.gizlet.newer", version: "0.1.0"),
        ])
        #expect(statuses[0].hasUpdate)
        #expect(statuses[0].package?.splitAssets.first?.url?.absoluteString == "https://gizlet.cc/assets/common.gzla")
        #expect(!statuses[1].hasUpdate && statuses[1].status == "launcher_upgrade_required")

        for path in ["/api/v1/featured", "/api/v1/gizlets", "/api/v1/gizlets/gizlet.io/idy/sky/install"] {
            let req = try #require(StubProtocol.requests.last { $0.url?.path == path })
            let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "split", value: "2")), "missing split=2 on \(path)")
        }
        let updateReq = try #require(StubProtocol.requests.last { $0.url?.path == "/api/v1/updates" })
        var bodyData = updateReq.httpBody ?? Data()
        if bodyData.isEmpty, let stream = updateReq.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                bodyData.append(buf, count: n)
            }
        }
        let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["split"] as? Int == 2)
    }

    @Test func storeInstallerInstallsSplitAppReusesAssetsAndFallsBackOnTamper() async throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)

        let assetBytes = makeAssetPack(id: "io.gizlet.sky", name: "common", mount: "assets",
                                       files: [ZipFile(name: "map.bin", data: Data("map-data-v1".utf8))])
        let assetMeta = manifestAsset(for: assetBytes, name: "common", mount: "assets")
        let v1Code = makePackage(manifest: splitManifestJSON(id: "io.gizlet.sky", name: "Sky", version: "1.0.0", assets: [assetMeta]))
        let v2Code = makePackage(manifest: splitManifestJSON(id: "io.gizlet.sky", name: "Sky", version: "1.1.0", assets: [assetMeta]),
                                 files: [ZipFile(name: "bin/hello", data: Data("#!/bin/sh\necho v2\n".utf8), mode: 0o100755)])
        let v3Code = makePackage(manifest: splitManifestJSON(id: "io.gizlet.sky", name: "Sky", version: "1.2.0", assets: [assetMeta]),
                                 files: [ZipFile(name: "bin/hello", data: Data("#!/bin/sh\necho v3\n".utf8), mode: 0o100755)])

        let assetURL = "https://dl.store.test/sky-assets-common.gzla"
        let v1URL = "https://dl.store.test/sky-1.0.0.gzl"
        let v2URL = "https://dl.store.test/sky-1.1.0.gzl"
        let v3URL = "https://dl.store.test/sky-1.2.0.gzl"
        func offerJSON(repo: String, version: String, code: Data, codeURL: String) -> Data {
            Data("""
                {"repo":"\(repo)","repository_id":null,"id":"io.gizlet.sky","name":"Sky","kind":"app",
                 "version":"\(version)","tag":"v\(version)",
                 "package":{"file":"sky.gzl","target":"\(hostTarget)","tier":"lite","size":\(code.count),"sha256":"\(sha256(of: code))","url":"\(codeURL)",
                            "assets":[{"name":"common","mount":"assets","file":"io.gizlet.sky-assets-common.gzla","size":\(assetMeta.size!),"sha256":"\(assetMeta.sha256!)","url":"\(assetURL)"}]}}
                """.utf8)
        }

        let site = GizletSite(origin: URL(string: "https://store.test")!, isOverride: true, mirrors: .empty, preferences: SitePreferences(), location: nil)
        let session = StubProtocol.session([
            "https://store.test/api/v1/gizlets/gizlet.io/alice/sky/install": .init(status: 200, body: offerJSON(repo: "gizlet.io/alice/sky", version: "1.0.0", code: v1Code, codeURL: v1URL)),
            "https://store.test/api/v1/gizlets/gizlet.io/bob/sky-fork/install": .init(status: 200, body: offerJSON(repo: "gizlet.io/bob/sky-fork", version: "1.1.0", code: v2Code, codeURL: v2URL)),
            v1URL: .init(status: 200, body: v1Code),
            v2URL: .init(status: 200, body: v2Code),
            v3URL: .init(status: 200, body: v3Code),
            assetURL: .init(status: 200, body: assetBytes),
        ])
        let client = StoreClient(site: site, platform: Platform(targets: [hostTarget]), session: session)
        let installer = StoreInstaller(library: library, client: client, downloader: Downloader(session: session))

        // 1. Fresh install downloads code + .gzla and records StoreOrigin.assets in xattr.
        let beforeAssetReqs = StubProtocol.requests.filter { $0.url?.absoluteString == assetURL }.count
        let app1 = try await installer.install(repo: "gizlet.io/alice/sky", isRunning: { _ in false }, progress: { _, _ in })
        #expect(app1.manifest.version == "1.0.0")
        #expect(installer.origin(for: "io.gizlet.sky")?.assets == [assetMeta])
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetURL }.count == beforeAssetReqs + 1)

        // 2. Cross-repo same-ID replace (同 ID 替换) with identical asset reuses locally (0 B .gzla download!).
        let app2 = try await installer.install(repo: "gizlet.io/bob/sky-fork", isRunning: { _ in false }, progress: { _, _ in })
        #expect(app2.manifest.version == "1.1.0")
        #expect(installer.origin(for: "io.gizlet.sky")?.repo == "gizlet.io/bob/sky-fork")
        #expect(installer.origin(for: "io.gizlet.sky")?.assets == [assetMeta])
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetURL }.count == beforeAssetReqs + 1)

        // 3. If the installed asset is tampered BETWEEN pre-check and commit (beginInstall hook), StoreInstaller catches
        //    PackageError.assetReuseInvalid, downloads the .gzla automatically, and succeeds seamlessly!
        StubProtocol.responses["https://store.test/api/v1/gizlets/gizlet.io/bob/sky-fork/install"] =
            .init(status: 200, body: offerJSON(repo: "gizlet.io/bob/sky-fork", version: "1.2.0", code: v3Code, codeURL: v3URL))
        let mapFile = app2.directory.appendingPathComponent("assets/map.bin")
        let app3 = try await installer.install(repo: "gizlet.io/bob/sky-fork", isRunning: { _ in false }, beginInstall: {
            try Data("corrupted-mid-download".utf8).write(to: mapFile)
        }, progress: { _, _ in })
        #expect(app3.manifest.version == "1.2.0")
        #expect(try Data(contentsOf: app3.directory.appendingPathComponent("assets/map.bin")) == Data("map-data-v1".utf8))
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetURL }.count == beforeAssetReqs + 2)
    }

    @Test("Schema 5 DLC lifecycle: preserves installed optional DLC on hot update, skips unchecked DLC, preserves local data, and prompts base update on GC'd DLC")
    func schemaFiveDLCLifecycleHotUpdatePreservationAndGCBaseGamePrompt() async throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("root", isDirectory: true))
        let library = AppLibrary(root: root)
        let localStore = LocalAssetStore(root: root)

        let basePack = makeAssetPack(id: "io.gizlet.s5", name: "base", mount: "assets/base",
                                     files: [ZipFile(name: "core.dat", data: Data("core-v1".utf8))])
        let voicePack = makeAssetPack(id: "io.gizlet.s5", name: "voice", mount: "assets/voice",
                                      files: [ZipFile(name: "v1.ogg", data: Data("voice-v1".utf8))])
        let musicPack = makeAssetPack(id: "io.gizlet.s5", name: "music", mount: "assets/music",
                                      files: [ZipFile(name: "m1.ogg", data: Data("music-v1".utf8))])
        let voicePackV2 = makeAssetPack(id: "io.gizlet.s5", name: "voice", mount: "assets/voice",
                                        files: [ZipFile(name: "v2.ogg", data: Data("voice-v2".utf8))])

        let baseSlot = ManifestAsset(name: "base", mount: "assets/base", kind: .dir, download: true, required: true,
                                     size: UInt64(basePack.count), sha256: sha256(of: basePack))
        let voiceSlot = ManifestAsset(name: "voice", mount: "assets/voice", kind: .dir, download: true, required: false,
                                      title: "Voice", size: UInt64(voicePack.count), sha256: sha256(of: voicePack))
        let musicSlot = ManifestAsset(name: "music", mount: "assets/music", kind: .dir, download: true, required: false,
                                      title: "Music", size: UInt64(musicPack.count), sha256: sha256(of: musicPack))
        let localRomSlot = ManifestAsset(name: "rom", mount: "roms/game.gba", kind: .file, download: false, required: false)

        let v1Code = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.s5", name: "Schema5 Game", version: "1.0.0",
                                        assets: [baseSlot, voiceSlot, localRomSlot]),
            files: [ZipFile(name: "bin/hello", data: Data("#!/bin/sh\necho v1\n".utf8), mode: 0o100755)]
        )
        let v2Code = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.s5", name: "Schema5 Game", version: "1.1.0",
                                        assets: [baseSlot, voiceSlot, musicSlot, localRomSlot]),
            files: [ZipFile(name: "bin/hello", data: Data("#!/bin/sh\necho v2\n".utf8), mode: 0o100755)]
        )

        // Pre-populate out-of-pkg_dir local asset index & user-assets to confirm zero auto-scan & preservation on hot update.
        let romFile = dir.appendingPathComponent("game.gba")
        try Data("ROMDATA".utf8).write(to: romFile)
        var seedIndex = AssetIndex()
        seedIndex.volumes["path:\(dir.path)"] = AssetIndex.Volume(
            label: "Test",
            root: dir.path,
            scannedAt: 1000,
            matches: [
                "io.gizlet.s5": [
                    "rom": [AssetMatch(path: romFile.path, ruleIndex: 0)]
                ]
            ]
        )
        try localStore.saveIndex(seedIndex)
        let userFile = root.userAssetDirectory(for: "io.gizlet.s5", slot: "custom").appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: userFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: userFile)

        let baseURL = "https://dl.store.test/s5-base.gzla"
        let voiceURL = "https://dl.store.test/s5-voice.gzla"
        let musicURL = "https://dl.store.test/s5-music.gzla"
        let v1URL = "https://dl.store.test/s5-1.0.0.gzl"
        let v2URL = "https://dl.store.test/s5-1.1.0.gzl"

        func offerBody(version: String, code: Data, codeURL: String, includeMusic: Bool, voice: Data = voicePack) -> Data {
            var assets = [
                #"{"name":"base","mount":"assets/base","kind":"dir","download":true,"required":true,"file":"io.gizlet.s5-assets-base.gzla","size":\#(basePack.count),"sha256":"\#(sha256(of: basePack))","url":"\#(baseURL)"}"#,
                #"{"name":"voice","mount":"assets/voice","kind":"dir","download":true,"required":false,"title":"Voice","file":"io.gizlet.s5-assets-voice.gzla","size":\#(voice.count),"sha256":"\#(sha256(of: voice))","url":"\#(voiceURL)"}"#,
                #"{"name":"rom","mount":"roms/game.gba","kind":"file","download":false,"required":false}"#,
            ]
            if includeMusic {
                assets.append(#"{"name":"music","mount":"assets/music","kind":"dir","download":true,"required":false,"title":"Music","file":"io.gizlet.s5-assets-music.gzla","size":\#(musicPack.count),"sha256":"\#(sha256(of: musicPack))","url":"\#(musicURL)"}"#)
            }
            return Data("""
                {"repo":"gizlet.io/alice/s5","repository_id":null,"id":"io.gizlet.s5","name":"Schema5 Game","kind":"app",
                 "version":"\(version)","tag":"v\(version)",
                 "package":{"file":"s5.gzl","target":"\(hostTarget)","tier":"lite","size":\(code.count),"sha256":"\(sha256(of: code))","url":"\(codeURL)",
                            "assets":[\(assets.joined(separator: ","))]}}
                """.utf8)
        }

        let installEndpoint = "https://store.test/api/v1/gizlets/gizlet.io/alice/s5/install"
        let releaseV1Endpoint = "https://store.test/api/v1/gizlets/gizlet.io/alice/s5/releases/v1.0.0"
        let releaseV1Body = Data("""
            {"repo":"gizlet.io/alice/s5","id":"io.gizlet.s5","version":"1.0.0","tag":"v1.0.0",
             "packages":[{"file":"s5.gzl","target":"\(hostTarget)","tier":"lite","size":\(v1Code.count),"sha256":"\(sha256(of: v1Code))","url":"\(v1URL)",
                          "assets":[{"name":"base","mount":"assets/base","kind":"dir","download":true,"required":true,"file":"io.gizlet.s5-assets-base.gzla","size":\(basePack.count),"sha256":"\(sha256(of: basePack))","url":"\(baseURL)"},
                                    {"name":"voice","mount":"assets/voice","kind":"dir","download":true,"required":false,"file":"io.gizlet.s5-assets-voice.gzla","size":\(voicePack.count),"sha256":"\(sha256(of: voicePack))","url":"\(voiceURL)"}]}]}
            """.utf8)

        let site = GizletSite(origin: URL(string: "https://store.test")!, isOverride: true, mirrors: .empty, preferences: SitePreferences(), location: nil)
        let session = StubProtocol.session([
            installEndpoint: .init(status: 200, body: offerBody(version: "1.0.0", code: v1Code, codeURL: v1URL, includeMusic: false)),
            releaseV1Endpoint: .init(status: 200, body: releaseV1Body),
            v1URL: .init(status: 200, body: v1Code),
            v2URL: .init(status: 200, body: v2Code),
            baseURL: .init(status: 200, body: basePack),
            voiceURL: .init(status: 200, body: voicePack),
            musicURL: .init(status: 200, body: musicPack),
        ])
        let client = StoreClient(site: site, platform: Platform(targets: [hostTarget]), session: session)
        let installer = StoreInstaller(library: library, client: client, downloader: Downloader(session: session))

        let beforeVoice = StubProtocol.requests.filter { $0.url?.absoluteString == voiceURL }.count
        let beforeMusic = StubProtocol.requests.filter { $0.url?.absoluteString == musicURL }.count

        // 1. Fresh install downloads ONLY required hosted slot (`base`), skips optional `voice` and local `rom`.
        //    Also auto-binds `rom` from cache with 0 manual scans!
        let app1 = try await installer.install(repo: "gizlet.io/alice/s5", localAssetStore: localStore,
                                               isRunning: { _ in false }, progress: { _, _ in })
        #expect(app1.manifest.version == "1.0.0")
        #expect(library.installedHostedAssets(of: "io.gizlet.s5") == ["base"])
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == voiceURL }.count == beforeVoice)
        #expect(localStore.manualScanCount == 0)
        #expect(localStore.loadBindings().binding(appID: "io.gizlet.s5", slot: "rom")?.path == romFile.path)

        // 2. Single-DLC download installs `voice`.
        try await installer.installDLC(appID: "io.gizlet.s5", slotName: "voice", isRunning: { _ in false })
        #expect(library.installedHostedAssets(of: "io.gizlet.s5") == ["base", "voice"])
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == voiceURL }.count == beforeVoice + 1)

        // 3. Hot update to 1.1.0 preserves installed `voice` (0 B re-download!), does NOT auto-download unchecked `music`,
        //    and preserves out-of-pkg_dir `asset-index.json`, `asset-bindings.json`, and `user-assets/`.
        StubProtocol.responses[installEndpoint] = .init(status: 200, body: offerBody(version: "1.1.0", code: v2Code, codeURL: v2URL, includeMusic: true))
        let app2 = try await installer.install(repo: "gizlet.io/alice/s5", localAssetStore: localStore,
                                               isRunning: { _ in false }, progress: { _, _ in })
        #expect(app2.manifest.version == "1.1.0")
        #expect(library.installedHostedAssets(of: "io.gizlet.s5") == ["base", "voice"])
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == voiceURL }.count == beforeVoice + 1)
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == musicURL }.count == beforeMusic)
        #expect(localStore.loadBindings().binding(appID: "io.gizlet.s5", slot: "rom")?.path == romFile.path)
        #expect(FileManager.default.fileExists(atPath: userFile.path))

        // 4. Uninstall optional DLC `voice`, then simulate Store GC'ing old v1.1.0 voice hash (newer release replaced it).
        try installer.removeDLC(appID: "io.gizlet.s5", slotName: "voice", isRunning: { _ in false })
        #expect(library.installedHostedAssets(of: "io.gizlet.s5") == ["base"])
        StubProtocol.responses[releaseV1Endpoint] = .init(status: 404, body: Data(#"{"error":{"code":"not_found","message":"gc"}}"#.utf8))
        StubProtocol.responses[installEndpoint] = .init(status: 200, body: offerBody(version: "2.0.0", code: v2Code, codeURL: v2URL, includeMusic: true, voice: voicePackV2))
        await #expect(throws: StoreInstallError.updateBaseGameForDLC(appName: "Schema5 Game", slotName: "voice")) {
            try await installer.installDLC(appID: "io.gizlet.s5", slotName: "voice", isRunning: { _ in false })
        }
    }

    @Test func decodesInstallerSubcategoryAndPermissionsInStoreAndManifest() async throws {
        #expect(StoreAppPermission.allCases.map(\.rawValue) == [
            "apps.read", "apps.launch", "status.read", "system.open", "device.control",
            "fs.external", "saves.manage", "packages.manage", "assets.scan", "store.install",
        ])

        let detailJSON = """
            {"repo":"github.com/gizlet/installer-port","id":"io.gizlet.installer-port","name":"Port Installer",
             "kind":"app","category":"app","platform":"native","tags":["installer"],
             "permissions":["apps.read","apps.launch","assets.scan","store.install","assets.scan"],
             "owner":"gizlet","screenshots":[],"controls":[],"packages":[],"about_urls":{}}
            """
        let detail = try JSONDecoder().decode(StoreDetail.self, from: Data(detailJSON.utf8))
        #expect(detail.summary.isInstaller)
        #expect(!detail.summary.isLauncher)
        #expect(detail.summary.effectiveSubcategories == ["installer"])
        #expect(detail.summary.declaredPermissions == ["apps.read", "apps.launch", "assets.scan", "store.install"])

        let explicitSubcatJSON = """
            {"repo":"github.com/gizlet/installer-nes","id":"io.gizlet.installer-nes","name":"NES Installer",
             "kind":"app","category":"app","subcategories":["Installer"],"permissions":["assets.scan","store.install"]}
            """
        let explicitSubcat = try JSONDecoder().decode(StoreSummary.self, from: Data(explicitSubcatJSON.utf8))
        #expect(explicitSubcat.isInstaller)
        #expect(explicitSubcat.effectiveSubcategories == ["installer"])
        #expect(explicitSubcat.declaredPermissions == ["assets.scan", "store.install"])

        // discoverHeroes omits installer items defensively even when marked hero=true.
        let session = StubProtocol.session([
            "https://store.test/v1/gizlets": .init(status: 200, body: Data("""
                {"gizlets":[
                  {"repo":"github.com/gizlet/installer-port","id":"io.gizlet.installer-port","name":"Port Installer",
                   "kind":"app","category":"app","tags":["installer"],"hero":true},
                  {"repo":"github.com/gizlet/real-game","id":"io.gizlet.real-game","name":"Real Game",
                   "kind":"app","category":"game","hero":true}
                ]}
                """.utf8)),
        ])
        let client = StoreClient(api: api, session: session)
        let heroes = try await client.discoverHeroes()
        #expect(heroes.map(\.repo) == ["github.com/gizlet/real-game"])

        // Manifest parses permissions cleanly (including assets.scan, store.install, and unknown future IDs).
        let manifestData = Data("""
            {"schema":3,"kind":"app","id":"io.gizlet.installer-port","name":"Port Installer","version":"0.1.0",
             "target":"aarch64-unknown-linux-gnu","tier":"lite","entry":"bin/installer",
             "permissions":["apps.read","apps.launch","assets.scan","store.install","future.perm"]}
            """.utf8)
        let manifest = try Manifest.parse(manifestData)
        #expect(manifest.declaredPermissions == ["apps.read", "apps.launch", "assets.scan", "store.install", "future.perm"])
    }

    @Test func syncsPlatformCatalogWithETagAndFiltersLocalAssetsFromStoreListings() async throws {
        // 1. Built-in fallback covers all 36 platforms, resolves aliases, disables portmaster, and persists cleanly.
        let builtIn = StorePlatformCatalog.builtIn
        #expect(builtIn.platforms.count == 36)
        #expect(builtIn.canonicalID(for: "FC") == "nes")
        #expect(builtIn.canonicalID(for: "PS1") == "psx")
        #expect(builtIn.canonicalID(for: "MegaDrive") == "md")
        #expect(builtIn.resolve("portmaster")?.enabled == false)
        #expect(!builtIn.filterable.contains { $0.id == "portmaster" })

        // 2. StoreClient.platforms handles 200 + ETag, 304 Not Modified, and 404 Unsupported.
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-macos-platforms-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let root = DataRoot(url: rootURL)

        let platBody = Data("""
            {"platforms":[
              {"id":"native","name":"Gizlet","names":{"zh-CN":"原生"},"color":"#16a2a0","aliases":[],"folder_hints":[],"sort_order":10,"enabled":true,"system":true},
              {"id":"coleco","name":"ColecoVision","names":{"zh-CN":"科莱科"},"color":"#336699","aliases":["colecovision"],"folder_hints":["coleco"],"sort_order":410,"enabled":true,"system":false}
            ]}
            """.utf8)
        let session = StubProtocol.session([
            "https://store.test/v1/platforms": .init(status: 200, body: platBody, headers: ["ETag": "W/\"plat-1\""]),
            "https://store.test/v1/gizlets": .init(status: 200, body: Data("""
                {"gizlets":[
                  {"repo":"github.com/gizlet/self-port","id":"io.gizlet.self-port","name":"Self Port","kind":"app","category":"game","platform":"port","hero":true,"requires_local_assets":false},
                  {"repo":"github.com/gizlet/rom-shell","id":"io.gizlet.rom-shell","name":"ROM Shell","kind":"app","category":"game","platform":"nes","hero":true,"requires_local_assets":true},
                  {"repo":"github.com/gizlet/nes-homebrew","id":"io.gizlet.nes-hb","name":"Micro Mages","kind":"app","category":"game","platform":"nes","requires_local_assets":false}
                ]}
                """.utf8)),
            "https://store.test/v1/featured": .init(status: 200, body: Data("""
                {"hero":[
                  {"repo":"github.com/gizlet/self-port","id":"io.gizlet.self-port","name":"Self Port","kind":"app","category":"game","platform":"port","requires_local_assets":false},
                  {"repo":"github.com/gizlet/rom-shell","id":"io.gizlet.rom-shell","name":"ROM Shell","kind":"app","category":"game","platform":"nes","requires_local_assets":true}
                ],"sections":[
                  {"id":"games","title":"Games","gizlets":[
                    {"repo":"github.com/gizlet/nes-homebrew","id":"io.gizlet.nes-hb","name":"Micro Mages","kind":"app","category":"game","platform":"nes","requires_local_assets":false},
                    {"repo":"github.com/gizlet/rom-shell","id":"io.gizlet.rom-shell","name":"ROM Shell","kind":"app","category":"game","platform":"nes","requires_local_assets":true}
                  ]}
                ]}
                """.utf8)),
        ])
        let client = StoreClient(api: api, session: session)

        let first = try await client.platforms()
        guard case .updated(let catalog) = first else {
            Issue.record("expected .updated catalog")
            return
        }
        #expect(catalog.etag == "W/\"plat-1\"")
        #expect(catalog.displayName(for: "colecovision", language: "zh-CN") == "科莱科")
        #expect(catalog.displayName(for: "coleco", language: "en") == "ColecoVision")
        try catalog.save(to: root)
        let reloaded = StorePlatformCatalog.load(from: root)
        #expect(reloaded.etag == "W/\"plat-1\"")
        #expect(reloaded.canonicalID(for: "colecovision") == "coleco")

        StubProtocol.responses["https://store.test/v1/platforms"] = .init(status: 304, body: Data(), headers: ["ETag": "W/\"plat-1\""])
        let second = try await client.platforms(ifNoneMatch: reloaded.etag)
        #expect(second == .notModified)
        let lastReq = try #require(StubProtocol.requests.last { $0.url?.path == "/v1/platforms" })
        #expect(lastReq.value(forHTTPHeaderField: "If-None-Match") == "W/\"plat-1\"")

        StubProtocol.responses["https://store.test/v1/platforms"] = .init(status: 404, body: Data())
        let third = try await client.platforms(ifNoneMatch: reloaded.etag)
        #expect(third == .unsupported)

        // 3. browse, discoverHeroes, and featured hide requires_local_assets=true while keeping self-contained port & retro apps.
        let browsed = try await client.browse(category: "game")
        #expect(browsed.map(\.repo) == ["github.com/gizlet/self-port", "github.com/gizlet/nes-homebrew"])
        let heroes = try await client.discoverHeroes()
        #expect(heroes.map(\.repo) == ["github.com/gizlet/self-port"])
        let feat = try await client.featured()
        #expect(feat.hero.map(\.repo) == ["github.com/gizlet/self-port"])
        #expect(feat.sections.first?.gizlets.map(\.repo) == ["github.com/gizlet/nes-homebrew"])
    }

    @Test func storeDetailDecodesMP4VideosAndFallsBackGracefully() throws {
        let json = """
        {
          "repo": "github.com/gizlet/overeaten",
          "id": "io.gizlet.overeaten",
          "name": "Overeaten",
          "video_url": "https://dl.gizway.com/assets/github.com/gizlet/overeaten/~videos/clip1.mp4",
          "videos": [
            {
              "id": "v1",
              "url": "https://dl.gizway.com/assets/github.com/gizlet/overeaten/~videos/clip1.mp4",
              "content_type": "video/mp4",
              "size": 2481920,
              "title": "Gameplay Highlight",
              "source": "deep_ai",
              "duration_ms": 14000,
              "width": 640,
              "height": 480,
              "sort_order": 0
            },
            {
              "id": "v2",
              "url": "https://dl.gizway.com/assets/github.com/gizlet/overeaten/~videos/legacy.webm",
              "content_type": "video/webm",
              "sort_order": 1
            }
          ]
        }
        """
        let detail = try JSONDecoder().decode(StoreDetail.self, from: Data(json.utf8))
        #expect(detail.videoURL?.absoluteString == "https://dl.gizway.com/assets/github.com/gizlet/overeaten/~videos/clip1.mp4")
        #expect(detail.videos.count == 2)
        #expect(detail.mp4Videos.count == 1)
        #expect(detail.mp4Videos[0].id == "v1")
        #expect(detail.mp4Videos[0].title == "Gameplay Highlight")
        #expect(detail.mp4Videos[0].durationMS == 14000)

        let fallbackJson = """
        {
          "repo": "github.com/gizlet/demo",
          "id": "io.gizlet.demo",
          "name": "Demo",
          "video_url": "https://gizlet.io/assets/github.com/gizlet/demo/~videos/main.mp4"
        }
        """
        let fallback = try JSONDecoder().decode(StoreDetail.self, from: Data(fallbackJson.utf8))
        #expect(fallback.mp4Videos.count == 1)
        #expect(fallback.mp4Videos[0].url.absoluteString == "https://gizlet.io/assets/github.com/gizlet/demo/~videos/main.mp4")

        let legacyJson = #"{"repo":"github.com/gizlet/old","id":"io.gizlet.old","name":"Old"}"#
        let legacy = try JSONDecoder().decode(StoreDetail.self, from: Data(legacyJson.utf8))
        #expect(legacy.videoURL == nil)
        #expect(legacy.mp4Videos.isEmpty)
    }
}
