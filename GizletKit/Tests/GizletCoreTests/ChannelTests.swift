import Darwin
import Foundation
@testable import GizletCore
import Testing

@Suite struct GizletVersionTests {
    @Test func ordersByTheStoresRule() {
        // Each version ranks above the one before it: the SemVer 2.0.0 example, core
        // cases, and the development releases CI publishes.
        let ordered = [
            "0.2.2", "0.2.3-dev.9", "0.2.3-dev.44", "0.2.3",
            "0.9.9", "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
            "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0-rc.2", "1.0.0-rc.10", "1.0.0", "1.0.0.1", "1.0.1", "1.2.0", "1.10.0",
        ]
        for (i, a) in ordered.enumerated() {
            for (j, b) in ordered.enumerated() {
                #expect(GizletVersion.compare(a, b) == (i < j ? -1 : i > j ? 1 : 0), "\(a) vs \(b)")
            }
        }
    }

    @Test func prefixesBuildMetadataAndOddParts() {
        #expect(GizletVersion.compare("v1.2.3", "1.2.3") == 0)
        #expect(GizletVersion.compare("1.2.3+build.5", "1.2.3+build.9") == 0)
        #expect(GizletVersion.compare("1.2", "1.2.0") == 0)
        #expect(GizletVersion.compare("1.2.3.0", "1.2.3") == 0)
        #expect(GizletVersion.compare("1.2.3.4", "1.2.3") == 1)
        // Alphanumeric identifiers compare as text, hyphens included.
        #expect(GizletVersion.compare("1.0.0-rc-2", "1.0.0-rc-10") == 1)
        #expect(GizletVersion.compare("1.0.0-x-y.1", "1.0.0-x-y") == 1)
        // Core parts are read as parseInt reads them: leading digits, else 0.
        #expect(GizletVersion.compare("1.x.0", "1.0.0") == 0)
        #expect(GizletVersion.compare("1.2abc", "1.2") == 0)
        #expect(GizletVersion.compare("01.0.0", "1.0.0") == 0)
        // Equal numbers written differently fall back to text order.
        #expect(GizletVersion.compare("1.0.0-01", "1.0.0-1") == -1)
        // Numbers longer than any integer type still compare by value.
        #expect(GizletVersion.compare("1.0.0-dev.123456789012345678901234567890", "1.0.0-dev.9") == 1)
        #expect(GizletVersion.compare("99999999999999999999999.0", "99999999999999999999998.9") == 1)
    }

    @Test func prereleasesAreTheDevelopmentChannel() {
        #expect(GizletVersion.isPrerelease("0.4.58-dev.212"))
        #expect(GizletVersion.isPrerelease("v1.0.0-rc.1+build.2"))
        #expect(!GizletVersion.isPrerelease("0.4.58"))
        #expect(!GizletVersion.isPrerelease("1.0.0+build-7"))
    }
}

/// `StoreOrigin` as the Launcher before channels declared it, to read records the way it did.
private struct PreviousStoreOrigin: Codable, Equatable {
    var repo: String
    var repositoryID: UInt64?
    var version: String
    var tag: String
    var sha256: String

    enum CodingKeys: String, CodingKey {
        case repo, version, tag, sha256
        case repositoryID = "repository_id"
    }
}

/// The raw origin record on an installed app's folder.
private func originRecord(_ directory: URL) throws -> Data {
    let count = getxattr(directory.path, "io.gizlet.store-origin", nil, 0, 0, XATTR_NOFOLLOW)
    try #require(count > 0)
    var data = Data(count: count)
    _ = data.withUnsafeMutableBytes { getxattr(directory.path, "io.gizlet.store-origin", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
    return data
}

private func setOriginRecord(_ data: Data, on directory: URL) throws {
    try #require(data.withUnsafeBytes { setxattr(directory.path, "io.gizlet.store-origin", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) } == 0)
}

private func object(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// The JSON body a request sent.
private func body(of request: URLRequest) throws -> [String: Any] {
    var data = request.httpBody ?? Data()
    if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 65536)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
    }
    return try object(data)
}

private func query(_ request: URLRequest?) -> [String: String] {
    let items = request?.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
}

@Suite(.serialized) struct ChannelTests {
    let api = URL(string: "https://channels.test")!

    /// Serves `install` for `repo`: an app `id` at `version`, whatever channel is asked.
    func offer(_ repo: String, id: String = "dev.example.hello", version: String) -> [String: StubProtocol.Response] {
        let package = makePackage(manifest: manifestJSON(id: id, version: version))
        let url = "https://dl.test/channels/\(repo.replacingOccurrences(of: "/", with: "_"))-\(version).gzl"
        let body = """
            {"repo": "\(repo)", "repository_id": 7, "id": "\(id)", "name": "Hello", "kind": "app", "version": "\(version)", "tag": "v\(version)",
             "package": {"file": "x.gzl", "target": "\(hostTarget)", "tier": "lite", "size": \(package.count), "sha256": "\(sha256(of: package))", "url": "\(url)"}}
            """
        return [url: .init(status: 200, body: package), "\(api.absoluteString)/v1/gizlets/\(repo)/install": .init(status: 200, body: Data(body.utf8))]
    }

    /// An `/v1/updates` answer offering `version` of the hello app.
    /// `channel` nil answers as a Store that does not echo the channel asked for.
    func update(installed: String, version: String, channel: StoreChannel?, downgrade: Bool = false) -> [String: StubProtocol.Response] {
        let package = makePackage(manifest: manifestJSON(version: version))
        let url = "https://dl.test/channels/update-\(version).gzl"
        let echo = channel.map { #""channel": "\#($0.rawValue)", "# } ?? ""
        let answer = """
            {"gizlets": [{"repo": "github.com/dev/hello", "repository_id": 7, "id": "dev.example.hello", "installed": "\(installed)",
              \(echo)"status": "update", "version": "\(version)", "tag": "v\(version)", "kind": "app"\(downgrade ? #", "downgrade": true"# : ""),
              "package": {"file": "x.gzl", "target": "\(hostTarget)", "tier": "lite", "size": \(package.count), "sha256": "\(sha256(of: package))", "url": "\(url)"}}]}
            """
        return [url: .init(status: 200, body: package), "\(api.absoluteString)/v1/updates": .init(status: 200, body: Data(answer.utf8))]
    }

    func installer(_ directory: URL, _ stubs: [String: StubProtocol.Response]) -> StoreInstaller {
        let session = StubProtocol.session(stubs)
        return StoreInstaller(library: AppLibrary(root: DataRoot(url: directory)), client: StoreClient(api: api, session: session),
                              downloader: Downloader(session: session))
    }

    func lastRequest(_ path: String) -> URLRequest? {
        StubProtocol.requests.last { $0.url?.host == api.host && $0.url?.path == path }
    }

    // MARK: Requests

    @Test func installAsksForTheChannelAndRecordsIt() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.1.0-dev.3"))
        let app = try await store.install(repo: "github.com/dev/hello", channel: .dev, isRunning: { _ in false }, progress: { _, _ in })
        #expect(query(lastRequest("/v1/gizlets/github.com/dev/hello/install"))["channel"] == "dev")
        #expect(store.origin(for: app.id)?.channel == .dev)
        #expect(app.manifest.version == "1.1.0-dev.3")

        let other = try temporaryDirectory("installAsksForStable")
        let stable = installer(other, offer("github.com/dev/hello", version: "1.0.0"))
        let installed = try await stable.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        #expect(query(lastRequest("/v1/gizlets/github.com/dev/hello/install"))["channel"] == "stable")
        #expect(stable.origin(for: installed.id)?.channel == .stable)
    }

    @Test func updateChecksSendEachAppsChannel() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.0.0").merging(
            offer("github.com/dev/other", id: "dev.example.other", version: "2.0.0-dev.1")) { $1 }.merging([
            "\(api.absoluteString)/v1/updates": .init(status: 200, body: Data(#"{"gizlets": []}"#.utf8)),
        ]) { $1 })
        try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        try await store.install(repo: "github.com/dev/other", channel: .dev, isRunning: { _ in false }, progress: { _, _ in })
        _ = try await store.updates()
        let request = try #require(lastRequest("/v1/updates"))
        let installed = try #require(try body(of: request)["installed"] as? [[String: Any]])
        let channels = Dictionary(uniqueKeysWithValues: installed.map { ($0["id"] as? String ?? "", $0["channel"] as? String) })
        #expect(channels == ["dev.example.hello": "stable", "dev.example.other": "dev"])
    }

    @Test func listsAskForDevelopmentReleasesToo() async throws {
        let card = #"{"repo":"github.com/dev/snail","id":"dev.example.snail","name":"Snail","version":"0.1.0-dev.12","channels":{"stable":null,"dev":{"version":"0.1.0-dev.12","tag":"v0.1.0-dev.12","published_at":"2026-12-05T06:21:29.502Z"}}}"#
        let session = StubProtocol.session([
            "\(api.absoluteString)/v1/featured": .init(status: 200, body: Data(#"{"hero": [\#(card)], "sections": []}"#.utf8)),
            "\(api.absoluteString)/v1/gizlets": .init(status: 200, body: Data(#"{"gizlets": [\#(card)]}"#.utf8)),
        ])
        let client = StoreClient(api: api, session: session)
        let featured = try await client.featured()
        #expect(query(lastRequest("/v1/featured"))["channel"] == "dev")
        _ = try await client.browse()
        #expect(query(lastRequest("/v1/gizlets"))["mark"] == nil)
        #expect(query(lastRequest("/v1/gizlets"))["category"] == nil)
        #expect(query(lastRequest("/v1/gizlets"))["channel"] == "dev")
        #expect(query(lastRequest("/v1/gizlets"))["hosted"] == "1")
        #expect(query(lastRequest("/v1/gizlets"))["limit"] == "48")
        #expect(query(lastRequest("/v1/gizlets"))["sort"] == nil)
        _ = try await client.browse(mark: "scanned")
        #expect(query(lastRequest("/v1/gizlets"))["mark"] == "scanned")
        _ = try await client.browse(category: "game")
        #expect(query(lastRequest("/v1/gizlets"))["channel"] == "dev")
        #expect(query(lastRequest("/v1/gizlets"))["mark"] == nil)
        let found = try await client.search("snail")
        #expect(query(lastRequest("/v1/gizlets"))["channel"] == "dev")
        #expect(query(lastRequest("/v1/gizlets"))["q"] == "snail")
        for summary in [featured.hero.first, found.first] {
            #expect(summary?.isDevOnly == true)
            #expect(summary?.installChannel == .dev)
            #expect(summary?.channels?.version(on: .dev) == "0.1.0-dev.12")
            #expect(summary?.channels?.version(on: .stable) == nil)
        }
    }

    @Test func browseAndSearchKeepStoreOrderUnlessSortIsExplicit() async throws {
        let page = #"{"gizlets":[{"repo":"github.com/dev/z","id":"dev.example.z","name":"Z","fame":8},{"repo":"github.com/dev/a","id":"dev.example.a","name":"A","fame":1}]}"#
        let session = StubProtocol.session(["\(api.absoluteString)/v1/gizlets": .init(status: 200, body: Data(page.utf8))])
        let client = StoreClient(api: api, session: session)
        let games = try await client.browse(category: "game")
        #expect(games.map(\.appID) == ["dev.example.z", "dev.example.a"])
        #expect(query(lastRequest("/v1/gizlets"))["sort"] == nil)
        #expect(query(lastRequest("/v1/gizlets"))["category"] == "game")
        let results = try await client.search("  game  ")
        #expect(results.map(\.appID) == games.map(\.appID))
        #expect(query(lastRequest("/v1/gizlets"))["sort"] == nil)
        #expect(query(lastRequest("/v1/gizlets"))["q"] == "game")
        for sort in ["default", "updated", "score", "fame"] {
            _ = try await client.browse(sort: sort)
            #expect(query(lastRequest("/v1/gizlets"))["sort"] == sort)
        }
    }

    @Test func readsEachChannelsRelease() throws {
        // A newer development release beside the stable one; then a gizlet whose
        // development releases are all older; then a Store from before channels.
        let both = try JSONDecoder().decode(StoreDetail.self, from: Data(#"{"repo":"github.com/dev/fink","id":"dev.example.fink","name":"Fink","version":"0.2.2","channels":{"stable":{"version":"0.2.2","tag":"v0.2.2","published_at":"x"},"dev":{"version":"0.2.3-dev.41","tag":"v0.2.3-dev.41","published_at":"y"}}}"#.utf8))
        #expect(!both.summary.isDevOnly)
        #expect(both.summary.installChannel == .stable)
        #expect(both.summary.channels?.version(on: .stable) == "0.2.2")
        #expect(both.summary.channels?.version(on: .dev) == "0.2.3-dev.41")
        let stableOnly = try JSONDecoder().decode(StoreSummary.self, from: Data(#"{"repo":"github.com/gizlet/channels-test","id":"io.gizlet.channels-test","name":"Channels Test","channels":{"stable":{"version":"0.1.0","tag":"v0.1.0","published_at":"x"},"dev":null}}"#.utf8))
        #expect(!stableOnly.isDevOnly)
        #expect(stableOnly.channels?.version(on: .dev) == "0.1.0")
        let before = try JSONDecoder().decode(StoreSummary.self, from: Data(#"{"repo":"github.com/dev/old","id":"dev.example.old","name":"Old"}"#.utf8))
        #expect(before.channels == nil)
        #expect(!before.isDevOnly)
        #expect(before.installChannel == .stable)
    }

    @Test func aGizletWithOnlyDevelopmentReleasesInstallsOnDev() async throws {
        let directory = try temporaryDirectory()
        let repo = "github.com/dev/hello"
        let detail = #"{"repo":"github.com/dev/hello","id":"dev.example.hello","name":"Hello","version":"0.1.0-dev.12","channels":{"stable":null,"dev":{"version":"0.1.0-dev.12","tag":"v0.1.0-dev.12","published_at":"x"}}}"#
        let store = installer(directory, offer(repo, version: "0.1.0-dev.12").merging([
            "\(api.absoluteString)/v1/gizlets/\(repo)": .init(status: 200, body: Data(detail.utf8)),
        ]) { $1 })
        let page = try await store.client.detail(repo)
        let app = try await store.install(repo: repo, channel: page.summary.installChannel, isRunning: { _ in false }, progress: { _, _ in })
        #expect(query(lastRequest("/v1/gizlets/\(repo)/install"))["channel"] == "dev")
        #expect(store.origin(for: app.id)?.channel == .dev)
    }

    // MARK: Switching and downgrades

    @Test func switchingBackToStableInstallsTheOlderStableRelease() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.1.0-dev.3"))
        let app = try await store.install(repo: "github.com/dev/hello", channel: .dev, isRunning: { _ in false }, progress: { _, _ in })
        let switched = try store.setChannel(.stable, for: app.id)
        #expect(switched.channel == .stable)
        // The package stays until the stable release is installed.
        #expect(store.library.app(app.id)?.manifest.version == "1.1.0-dev.3")

        StubProtocol.responses.merge(update(installed: "1.1.0-dev.3", version: "1.0.0", channel: .stable, downgrade: true)) { $1 }
        let offered = try #require(try await store.updates().first)
        #expect(offered.hasUpdate)
        #expect(offered.isDowngrade)
        #expect(offered.channel == .stable)
        let installed = try await store.upgrade(offered, isRunning: { _ in false }, progress: { _, _ in })
        #expect(installed.manifest.version == "1.0.0")
        #expect(store.origin(for: app.id)?.channel == .stable)
        #expect(store.origin(for: app.id)?.version == "1.0.0")
    }

    @Test func switchingToDevOffersTheNewerDevelopmentRelease() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.0.0"))
        let app = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        try store.setChannel(.dev, for: app.id)
        StubProtocol.responses.merge(update(installed: "1.0.0", version: "1.1.0-dev.4", channel: .dev)) { $1 }
        let offered = try #require(try await store.updates().first)
        #expect(!offered.isDowngrade)
        try await store.upgrade(offered, isRunning: { _ in false }, progress: { _, _ in })
        #expect(store.library.app(app.id)?.manifest.version == "1.1.0-dev.4")
        #expect(store.origin(for: app.id)?.channel == .dev)
    }

    @Test func refusesAnUpdateFoundBeforeTheChannelChanged() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.0.0"))
        let app = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        StubProtocol.responses.merge(update(installed: "1.0.0", version: "1.0.1", channel: .stable)) { $1 }
        let offered = try #require(try await store.updates().first)
        try store.setChannel(.dev, for: app.id)
        await #expect(throws: StoreInstallError.changedWhileWaiting(app.id)) {
            try await store.upgrade(offered, isRunning: { _ in false }, progress: { _, _ in })
        }
        #expect(store.library.app(app.id)?.manifest.version == "1.0.0")
    }

    /// An update found for one repository's copy never undoes an install from elsewhere made since,
    /// even one with the same version and channel.
    @Test func refusesAnUpdateForACopySinceReplacedFromElsewhere() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.0.0").merging(offer("github.com/other/hello", version: "1.0.0")) { $1 })
        let app = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        StubProtocol.responses.merge(update(installed: "1.0.0", version: "1.0.1", channel: .stable)) { $1 }
        let offered = try #require(try await store.updates().first)
        try await store.install(repo: "github.com/other/hello", isRunning: { _ in false }, progress: { _, _ in })
        await #expect(throws: StoreInstallError.changedWhileWaiting(app.id)) {
            try await store.upgrade(offered, isRunning: { _ in false }, progress: { _, _ in })
        }
        #expect(store.library.app(app.id)?.manifest.version == "1.0.0")
        #expect(store.origin(for: app.id)?.repo == "github.com/other/hello")
    }

    @Test func refusesAStaleUpdateEvenWhenTheStoreDidNotEchoTheChannel() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.0.0"))
        let app = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        StubProtocol.responses.merge(update(installed: "1.0.0", version: "1.0.1", channel: nil)) { $1 }
        let offered = try #require(try await store.updates().first)
        // The answer carries the channel it was asked for.
        #expect(offered.channel == .stable)
        try store.setChannel(.dev, for: app.id)
        await #expect(throws: StoreInstallError.changedWhileWaiting(app.id)) {
            try await store.upgrade(offered, isRunning: { _ in false }, progress: { _, _ in })
        }
        #expect(store.library.app(app.id)?.manifest.version == "1.0.0")
        #expect(store.origin(for: app.id)?.channel == .dev)
    }

    @Test func anOlderUpdateIsADowngradeEvenUnflagged() throws {
        let status = try JSONDecoder().decode(StoreUpdateStatus.self, from: Data(#"{"repo":"github.com/dev/hello","id":"dev.example.hello","installed":"0.2.3-dev.44","status":"update","version":"0.2.2"}"#.utf8))
        #expect(status.isDowngrade)
        #expect(status.channel == nil)
        let newer = try JSONDecoder().decode(StoreUpdateStatus.self, from: Data(#"{"repo":"github.com/dev/hello","id":"dev.example.hello","installed":"0.2.2","status":"update","version":"0.2.3-dev.44","channel":"dev"}"#.utf8))
        #expect(!newer.isDowngrade)
        #expect(newer.channel == .dev)
    }

    // MARK: The origin record

    @Test func olderLaunchersReadARecordWithAChannel() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.1.0-dev.3"))
        let app = try await store.install(repo: "github.com/dev/hello", channel: .dev, isRunning: { _ in false }, progress: { _, _ in })
        let record = try originRecord(app.directory)
        #expect(try object(record)["channel"] as? String == "dev")
        let previous = try JSONDecoder().decode(PreviousStoreOrigin.self, from: record)
        #expect(previous.repo == "github.com/dev/hello")
        #expect(previous.repositoryID == 7)
        #expect(previous.version == "1.1.0-dev.3")
        #expect(previous.tag == "v1.1.0-dev.3")
    }

    @Test func originsFileWithChannelAndUnknownFieldsReadsInBothVersions() throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [:])
        let dev = try store.library.install(write(makePackage(), to: directory, name: "a.gzl"))
        let plain = try store.library.install(write(makePackage(manifest: manifestJSON(id: "dev.example.plain")), to: directory, name: "b.gzl"))
        let future = try store.library.install(write(makePackage(manifest: manifestJSON(id: "dev.example.future")), to: directory, name: "c.gzl"))
        for app in [dev, plain, future] {
            try #require(removexattr(app.directory.path, "io.gizlet.store-origin", XATTR_NOFOLLOW) == 0)
        }
        let file = store.library.root.store.appendingPathComponent("origins.json")
        try writeAtomically(Data("""
            {"dev.example.hello": {"repo": "github.com/dev/hello", "repository_id": 7, "version": "1.0.0", "tag": "v1.0.0", "sha256": "ab",
                                   "channel": "dev", "pinned": {"until": "2027-01-01"}},
             "dev.example.plain": {"repo": "github.com/dev/plain", "version": "1.0.0", "tag": "v1.0.0", "sha256": "cd"},
             "dev.example.future": {"repo": "github.com/dev/future", "version": "1.0.0", "tag": "v1.0.0", "sha256": "ef", "channel": "nightly"}}
            """.utf8), to: file)

        // The previous release decodes the whole file with its own struct.
        let previous = try JSONDecoder().decode([String: PreviousStoreOrigin].self, from: Data(contentsOf: file))
        #expect(previous["dev.example.hello"] == PreviousStoreOrigin(repo: "github.com/dev/hello", repositoryID: 7, version: "1.0.0", tag: "v1.0.0", sha256: "ab"))
        #expect(previous.count == 3)

        #expect(store.origin(for: dev.id)?.channel == .dev)
        #expect(store.origin(for: plain.id)?.channel == .stable)
        #expect(store.origin(for: future.id)?.channel == .stable)
        #expect(store.origins().count == 3)
    }

    @Test func recordWithoutAChannelIsStable() throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [:])
        let app = try store.library.install(write(makePackage(), to: directory))
        try setOriginRecord(Data(#"{"repo":"github.com/dev/hello","repository_id":7,"version":"1.0.0","tag":"v1.0.0","sha256":"ab"}"#.utf8), on: app.directory)
        #expect(store.origin(for: app.id)?.channel == .stable)
        #expect(store.origin(for: app.id)?.repositoryID == 7)
    }

    @Test func rewritingTheRecordKeepsFieldsItDoesNotKnow() async throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, offer("github.com/dev/hello", version: "1.0.0"))
        let app = try await store.install(repo: "github.com/dev/hello", isRunning: { _ in false }, progress: { _, _ in })
        var fields = try object(originRecord(app.directory))
        fields["pinned"] = ["until": "2027-01-01"]
        fields["note"] = "from a newer Launcher"
        try setOriginRecord(JSONSerialization.data(withJSONObject: fields), on: app.directory)

        try store.setChannel(.dev, for: app.id)
        var record = try object(originRecord(app.directory))
        #expect(record["channel"] as? String == "dev")
        #expect(record["note"] as? String == "from a newer Launcher")
        #expect((record["pinned"] as? [String: String]) == ["until": "2027-01-01"])

        // An update replaces the package and the known fields, and keeps the rest.
        StubProtocol.responses.merge(update(installed: "1.0.0", version: "1.1.0-dev.1", channel: .dev)) { $1 }
        let offered = try #require(try await store.updates().first)
        let updated = try await store.upgrade(offered, isRunning: { _ in false }, progress: { _, _ in })
        record = try object(originRecord(updated.directory))
        #expect(record["version"] as? String == "1.1.0-dev.1")
        #expect(record["channel"] as? String == "dev")
        #expect(record["note"] as? String == "from a newer Launcher")
        #expect(try JSONDecoder().decode(PreviousStoreOrigin.self, from: originRecord(updated.directory)).version == "1.1.0-dev.1")
    }

    @Test func switchingALegacyOriginKeepsItsFields() throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [:])
        let app = try store.library.install(write(makePackage(), to: directory))
        try #require(removexattr(app.directory.path, "io.gizlet.store-origin", XATTR_NOFOLLOW) == 0)
        let file = store.library.root.store.appendingPathComponent("origins.json")
        let legacy = Data(#"{"dev.example.hello": {"repo": "github.com/dev/hello", "repository_id": 7, "version": "1.0.0", "tag": "v1.0.0", "sha256": "ab", "note": "kept"}}"#.utf8)
        try writeAtomically(legacy, to: file)

        try store.setChannel(.dev, for: app.id)
        let record = try object(originRecord(app.directory))
        #expect(record["channel"] as? String == "dev")
        #expect(record["note"] as? String == "kept")
        #expect(record["repository_id"] as? Int == 7)
        #expect(store.origin(for: app.id)?.channel == .dev)
        #expect(try Data(contentsOf: file) == legacy)
    }

    @Test func onlyStoreAppsHaveAChannel() throws {
        let directory = try temporaryDirectory()
        let store = installer(directory, [:])
        let app = try store.installFile(write(makePackage(), to: directory), isRunning: { _ in false })
        #expect(throws: StoreInstallError.notFromStore(id: app.id)) { try store.setChannel(.dev, for: app.id) }
        #expect(throws: PackageError.notInstalled("dev.example.missing")) { try store.setChannel(.dev, for: "dev.example.missing") }
    }
}
