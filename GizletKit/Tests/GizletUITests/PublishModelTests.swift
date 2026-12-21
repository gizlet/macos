import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

/// A gizlet.io for one test's model at its own origin, answering by method and path.
final class PublishSiteProtocol: URLProtocol {
    struct Seen: Sendable {
        var method: String
        var path: String
        var url: URL? = nil
        var headers: [String: String]
        var body: Data
    }

    typealias Handler = @Sendable (Seen) -> (Int, String)

    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var seen: [String: [Seen]] = [:]
    private static let lock = NSLock()

    static func serve(_ host: String, _ handler: @escaping Handler) -> URLSession {
        lock.withLock { handlers[host] = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PublishSiteProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func requests(to host: String) -> [Seen] { lock.withLock { seen[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let request = Seen(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", url: request.url, headers: request.allHTTPHeaderFields ?? [:], body: body)
        let handler = Self.lock.withLock { () -> Handler? in
            Self.seen[host, default: []].append(request)
            return Self.handlers[host]
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        // Answered off the thread URLSession runs every custom protocol on, so an answer held
        // back holds back only its own request; delivered on that thread's run loop.
        let runLoop: CFRunLoop = CFRunLoopGetCurrent()
        let url = self.request.url!
        DispatchQueue.global().async {
            let (status, text) = handler(request)
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                guard !self.stopped else { return }
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data(text.utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            }
            CFRunLoopWakeUp(runLoop)
        }
    }

    /// Set on the same thread the answer is delivered on, so a cancelled request gets none.
    private var stopped = false

    override func stopLoading() { stopped = true }
}

/// What the fake gizlet.io knows, changed as the test goes.
final class FakePublishServer: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    subscript(key: String) -> String? {
        get { lock.withLock { values[key] } }
        set { lock.withLock { values[key] = newValue } }
    }
}

/// Waits until `condition` holds, up to `timeout` seconds.
@MainActor func eventually(_ timeout: TimeInterval = 15, _ what: String = "", _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("Timed out waiting for \(what)")
            throw CancellationError()
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

func state(next: Int, version: String = "0.1.0", stable: String? = nil, previousStable: String? = nil, builds: String = "", slug: String = "rocket-snail") -> String {
    let stableJSON = stable.map { #""\#($0)""# } ?? "null"
    let prevJSON = previousStable.map { #""\#($0)""# } ?? "null"
    return """
    {"kind": "hosted", "can_manage": true, "repo": "gizlet.io/idy/\(slug)", "owner": "idy", "slug": "\(slug)", "id": "io.gizlet.\(slug)", "name": "\(slug == "rocket-snail" ? "Rocket Snail" : slug)",
     "repository_id": 1000000000042, "version": "\(version)", "next_build": \(next), "stable_tag": \(stableJSON), "previous_stable_tag": \(prevJSON), "stable": \(stableJSON), "dev": null, "github": null,
     "short_link": "k3x9", "share_url": "https://gizlet.io/idy/\(slug)", "visibility": "published", "latest_art": [], "builds": [\(builds)]}
    """
}

let notFound = #"{"error": {"code": "not_found", "message": "no"}}"#
let deviceCodeAnswer = #"{"device_code": "dc", "user_code": "WDJB-MJHT", "verification_uri": "https://gizlet.io/device", "expires_in": 600, "interval": 1}"#

/// A gizlet.io holding uploads kept from before, one build of each gizlet in `builds` (by slug):
/// uploading until submitted, checking the first time it is asked after that, then ready.
/// While `server["offline"]` is set, the list of gizlets cannot be read; with `server["fail-<slug>"]`,
/// the first read of that gizlet once its build is checked fails.
func keptUploadsSite(_ server: FakePublishServer, builds: [String: Int]) -> PublishSiteProtocol.Handler {
    { request in
        switch (request.method, request.path) {
        case ("POST", "/api/v1/auth/device/code"): return (200, deviceCodeAnswer)
        case ("POST", "/api/v1/auth/device/token"): return (200, #"{"access_token": "tok-new"}"#)
        case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
        case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"):
            if server["offline"] != nil { return (503, #"{"error": {"code": "unavailable", "message": "down"}}"#) }
            let list = builds.keys.sorted().map { #"{"repo": "gizlet.io/idy/\#($0)", "owner": "idy", "slug": "\#($0)", "id": "io.gizlet.\#($0)", "name": "\#($0)", "hosted": true, "can_manage": true}"# }
            return (200, #"{"gizlets": [\#(list.joined(separator: ", "))]}"#)
        case ("POST", "/api/v1/hosted/inspect"): return (200, snailInspect)
        default: break
        }
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count >= 7, Array(parts.prefix(5)) == ["api", "v1", "gizlets", "gizlet.io", "idy"], let n = builds[parts[5]] else { return (404, notFound) }
        let slug = parts[5], rest = Array(parts.dropFirst(6))
        switch (request.method, rest.first, rest.last) {
        case ("GET", "manage", "manage"):
            let status = server["status-\(slug)"] ?? "uploading"
            if status == "checking", server["fail-\(slug)"] != nil {
                server["fail-\(slug)"] = nil
                return (503, #"{"error": {"code": "unavailable", "message": "down"}}"#)
            }
            if status == "checking" { server["status-\(slug)"] = "ready" }
            return (200, state(next: n + 1, builds: devBuild(n, status: status, role: status == "ready" ? "latest" : "pending"), slug: slug))
        case ("PUT", "builds", _) where rest.contains("blobs"): return (201, "{}")
        case ("POST", "builds", "submit"):
            server["status-\(slug)"] = "checking"
            return (202, #"{"build": \#(n), "tag": "v0.1.0-dev.\#(n)", "status": "checking"}"#)
        default: return (404, notFound)
        }
    }
}

func devBuild(_ n: Int, status: String, role: String, isStable: Bool = false, isPreviousStable: Bool = false) -> String {
    #"{"build": \#(n), "tag": "v0.1.0-dev.\#(n)", "version": "0.1.0-dev.\#(n)", "channel": "dev", "status": "\#(status)", "role": "\#(role)", "is_stable": \#(isStable), "is_previous_stable": \#(isPreviousStable), "promotable": \#(status == "ready" && !isStable), "source": {"kind": "macos"}, "platforms": ["gizlet-os"], "error": \#(status == "failed" ? #""entry is not executable""# : "null")}"#
}

let snailList = #"{"gizlets": [{"repo": "gizlet.io/idy/rocket-snail", "owner": "idy", "slug": "rocket-snail", "id": "io.gizlet.rocket-snail", "name": "Rocket Snail", "version": "0.1.0", "next_build": 4}]}"#
let snailInspect = #"{"id": "io.gizlet.rocket-snail", "name": "Rocket Snail", "version": "0.1.0", "kind": "app", "files": ["store/icon.png"], "packages": [{"target": "aarch64-unknown-linux-gnu", "tier": "lite", "platform": "gizlet-os"}]}"#
let snailKey = "gizlet.io/idy/rocket-snail"

@Suite(.serialized) @MainActor struct PublishModelTests {
    /// A model signed in with `token` (or not), whose gizlet.io is `handler` at an origin of its own.
    func publishModel(_ root: DataRoot, token: String? = "tok", tokens: MemoryTokenStore? = nil, _ handler: @escaping PublishSiteProtocol.Handler) throws -> (AppModel, String) {
        let host = "p\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12)).test"
        setenv("GIZLET_MIRROR", "https://\(host)", 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = AppModel(root: root, tokens: tokens ?? MemoryTokenStore(token))
        model.update { $0.language = .english }
        try #require(model.site.host == host)
        let publish = model.publishModel!
        publish.session = PublishSiteProtocol.serve(host, handler)
        publish.openInBrowser = { _ in }
        publish.notify = { _, _ in }
        publish.pollInterval = 0.1
        return (model, host)
    }

    /// A project folder with its `gizlet.toml`, store icon and a handheld package in `dist/`.
    func project(_ root: DataRoot) throws -> (URL, Data) {
        let folder = root.url.appendingPathComponent("code/rocket-snail", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("store"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("dist"), withIntermediateDirectories: true)
        try Data("id = \"io.gizlet.rocket-snail\"\nname = \"Rocket Snail\"\nversion = \"0.1.0\"\n\n[[packages]]\ntarget = \"aarch64-unknown-linux-gnu\"\n".utf8)
            .write(to: folder.appendingPathComponent("gizlet.toml"))
        try Data("icon".utf8).write(to: folder.appendingPathComponent("store/icon.png"))
        let manifest = #"{"schema": 1, "id": "io.gizlet.rocket-snail", "name": "Rocket Snail", "version": "0.1.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "bin/snail"}"#
        let package = uiTestPackage(manifest: manifest)
        try package.write(to: folder.appendingPathComponent("dist/rocket-snail-os.gzl"))
        return (folder, package)
    }

    @Test func replacingACancelledRowAwaitsTheSharedStateRead() async throws {
        let root = try scratchRoot()
        let gate = FakePublishServer()
        gate["waiting"] = "yes"
        defer { gate["waiting"] = nil }
        let (model, host) = try publishModel(root) { request in
            switch request.path {
            case "/api/v1/me": return (200, #"{"user":{"handle":"idy"}}"#)
            case "/api/v1/me/gizlets": return (200, snailList)
            case "/api/v1/gizlets/\(snailKey)/manage":
                gate["started"] = "yes"
                let deadline = Date().addingTimeInterval(5)
                while gate["waiting"] != nil && Date() < deadline { usleep(5_000) }
                return (200, state(next: 5, stable: "v0.1.0"))
            default: return (404, notFound)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the list") { publish.gizletsLoaded }
        let first = Task { await publish.loadRow(snailKey) }
        try await eventually(5, "the pending row") { gate["started"] != nil }
        await publish.refresh()
        first.cancel()
        let replacement = Task { await publish.loadRow(snailKey) }
        await Task.yield()
        gate["waiting"] = nil
        await replacement.value
        await first.value
        #expect(publish.states[snailKey]?.stableTag == "v0.1.0")
        #expect(publish.stateProblems[snailKey] == nil && publish.scans.isEmpty)
        #expect(PublishSiteProtocol.requests(to: host).filter { $0.path.hasSuffix("/manage") }.count == 1)
    }

    @Test func listsBothSourcesAndOnlyInspectsTheChosenUpload() async throws {
        let root = try scratchRoot()
        let (folder, _) = try project(root)
        try PublishSettings(projects: [snailKey: .init(folder: folder.path)], selected: snailKey).save(to: root)
        let other = "github.com/space/moon-garden"
        let (model, host) = try publishModel(root) { request in
            switch request.path {
            case "/api/v1/me": return (200, #"{"user":{"handle":"idy"}}"#)
            case "/api/v1/me/gizlets":
                return (200, """
                    {"gizlets":[{"repo":"\(snailKey)","name":"Rocket Snail","updated_at":"2026-12-11T07:45:00Z"},
                    {"repo":"\(other)","name":"Moon Garden","updated_at":"2026-12-12T08:00:00.000Z"},
                    {"repo":"github.com/space/not-mine","can_manage":false}]}
                    """)
            case "/api/v1/gizlets/\(snailKey)/manage": return (200, state(next: 50, builds: devBuild(7, status: "ready", role: "latest")))
            case "/api/v1/gizlets/\(other)/manage":
                return (200, state(next: 1, slug: "moon-garden").replacingOccurrences(of: "gizlet.io/idy/moon-garden", with: other))
            case "/api/v1/hosted/inspect": return (200, snailInspect)
            default: return (404, notFound)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the list") { publish.gizletsLoaded }
        #expect(publish.projects(matching: "").map(\.repo) == [other, snailKey])
        #expect(publish.projects(matching: "  rocKeT s  ").map(\.repo) == [snailKey])
        #expect(publish.projects(matching: "SPACE/").map(\.repo) == [other])
        #expect(publish.projects(matching: "missing").isEmpty)
        #expect(publish.states.isEmpty && publish.scans.isEmpty)
        await publish.loadState(snailKey)
        #expect(publish.states[snailKey]?.recentBuild?.build == 7)
        await publish.refresh()
        #expect(publish.scans.isEmpty)
        await publish.prepareUpload(other)
        #expect(publish.scans[other] == .noFolder && publish.scans[snailKey] == nil)
        #expect(!PublishSiteProtocol.requests(to: host).contains { $0.path.hasSuffix("/inspect") })
        await publish.prepareUpload(snailKey)
        try await eventually(5, "the selected folder") { if case .ready = publish.scans[snailKey] { true } else { false } }
        #expect(publish.scans[other] == .noFolder)
        #expect(PublishSiteProtocol.requests(to: host).filter { $0.path.hasSuffix("/inspect") }.count == 1)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("dist/rocket-snail-os.gzl"))
        await publish.prepareUpload(snailKey)
        try await eventually(5, "the missing package on reopening") {
            if case .ready(let scan) = publish.scans[snailKey] { !scan.isComplete } else { false }
        }
        publish.startUpload(snailKey)
        #expect(publish.upload == nil)
        publish.signOut()
        #expect(publish.scans.isEmpty && publish.states.isEmpty && publish.gizlets.isEmpty)
    }

    @Test func signsInWithTheDeviceFlowAndOut() async throws {
        let root = try scratchRoot()
        let (model, host) = try publishModel(root, token: nil) { request in
            switch (request.method, request.path) {
            case ("POST", "/api/v1/auth/device/code"):
                return (200, #"{"device_code": "dc", "user_code": "WDJB-MJHT", "verification_uri": "https://gizlet.io/device", "verification_uri_complete": "https://gizlet.io/device?user_code=WDJB-MJHT", "expires_in": 600, "interval": 1}"#)
            case ("POST", "/api/v1/auth/device/token"):
                return (200, #"{"access_token": "secret-token", "token_type": "Bearer"}"#)
            case ("GET", "/api/v1/me"):
                return request.headers["Authorization"] == "Bearer secret-token"
                    ? (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#) : (401, #"{"error": {"code": "unauthorized", "message": "sign in first"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"):
                return (200, #"{"gizlets": []}"#)
            default:
                return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        let publish = model.publishModel!
        var opened: [URL] = []
        publish.openInBrowser = { opened.append($0) }
        publish.start()
        #expect(publish.account == .signedOut)
        publish.signIn()
        try await eventually(5, "the code") { if case .authorizing = publish.account { true } else { false } }
        #expect(opened.map(\.absoluteString) == ["https://gizlet.io/device?user_code=WDJB-MJHT"])
        try await eventually(10, "signing in") { publish.isSignedIn && publish.gizletsLoaded }
        #expect(publish.accountInfo == GizletAccount(name: "Idy", handle: "idy"))
        #expect(publish.tokens.read() == "secret-token")
        #expect(publish.gizlets.isEmpty)
        #expect(PublishSiteProtocol.requests(to: host).allSatisfy { $0.headers["X-Gizlet-Client"] == "macos" })
        #expect(!launcherLog(root).contains("secret-token"))

        publish.signOut()
        #expect(publish.account == .signedOut)
        #expect(publish.tokens.read() == nil)
    }

    @Test func aRevokedTokenSignsOut() async throws {
        let root = try scratchRoot()
        let (model, _) = try publishModel(root) { _ in (401, #"{"error": {"code": "unauthorized", "message": "sign in first"}}"#) }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "signing out") { publish.account == .signedOut }
        #expect(publish.tokens.read() == nil)
        #expect(publish.signInProblem == "The sign-in has expired; sign in again.")
    }

    /// Signing out while the account is being read leaves it signed out, whatever the answer.
    @Test func signingOutDuringARefreshStaysSignedOut() async throws {
        let root = try scratchRoot()
        let server = FakePublishServer()
        let (model, host) = try publishModel(root) { request in
            if request.path == "/api/v1/me" {
                let deadline = Date().addingTimeInterval(5)
                while server["release"] == nil && Date() < deadline { usleep(5_000) }
                return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            }
            return (200, snailList)
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the account request") { PublishSiteProtocol.requests(to: host).contains { $0.path == "/api/v1/me" } }
        publish.signOut()
        server["release"] = "1"
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(publish.account == .signedOut)
        #expect(publish.gizlets.isEmpty)
        #expect(!PublishSiteProtocol.requests(to: host).contains { $0.path == "/api/v1/me/gizlets" || $0.path == "/api/v1/hosted" })
    }

    /// A build dropped before it was submitted does not make the same files read as uploaded; one submitted does.
    @Test func anAbandonedBuildDoesNotHideTheUpload() async throws {
        let root = try scratchRoot()
        let (folder, _) = try project(root)
        let inspect = try JSONDecoder().decode(HostedInspect.self, from: Data(snailInspect.utf8))
        let expected = try ProjectScanner().scan(folder: folder, gizletToml: try GizletToml.read(in: folder), inspect: inspect)
        try PublishSettings(projects: [snailKey: .init(folder: folder.path, lastBuild: 7, lastFingerprint: expected.fingerprint)]).save(to: root)
        let server = FakePublishServer()
        server["status"] = "uploading"
        let (model, _) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            case ("POST", "/api/v1/hosted/inspect"): return (200, snailInspect)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                let status = server["status"]!
                return (200, state(next: 8, version: server["version"] ?? "0.1.0", builds: devBuild(7, status: status, role: status == "failed" ? "failed" : "pending")))
            default: return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the list") { publish.gizletsLoaded }
        await publish.prepareUpload(snailKey)
        try await eventually(10, "the scan") { if case .ready = publish.scans[snailKey] { true } else { false } }
        guard case .ready(let scan) = publish.scans[snailKey] else { return }
        #expect(scan.fingerprint == expected.fingerprint)
        #expect(publish.unchangedBuild(snailKey, scan) == nil)
        server["status"] = "failed"
        await publish.loadState(snailKey)
        #expect(publish.unchangedBuild(snailKey, scan) == 7)
        // Editing gizlet.toml version changes the fingerprint so a new build can be uploaded.
        try Data("id = \"io.gizlet.rocket-snail\"\nname = \"Rocket Snail\"\nversion = \"0.2.0\"\n\n[[packages]]\ntarget = \"aarch64-unknown-linux-gnu\"\n".utf8)
            .write(to: folder.appendingPathComponent("gizlet.toml"))
        publish.scan(snailKey)
        try await eventually(10, "rescan") {
            if case .ready(let s) = publish.scans[snailKey] { s.fingerprint != expected.fingerprint } else { false }
        }
        guard case .ready(let updatedScan) = publish.scans[snailKey] else { return }
        #expect(publish.unchangedBuild(snailKey, updatedScan) == nil)
    }

    /// An upload kept from another account waits for that account instead of being dropped.
    @Test func anotherAccountsUploadWaits() async throws {
        let root = try scratchRoot()
        let pending = PendingUpload(repo: "gizlet.io/maya/moon-garden", build: 3, tag: "v0.1.0-dev.3", version: "0.1.0-dev.3", partSize: 4,
                                    uploadToken: "gzu_other", expiresAt: "2099-01-01T00:00:00Z", fingerprint: "f", totals: [:], blobs: [])
        try PublishSettings(uploads: [pending.repo: pending]).save(to: root)
        let (model, host) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            default: return (200, state(next: 1))
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the list") { publish.gizletsLoaded }
        #expect(publish.upload == nil)
        #expect(PublishSettings.load(from: root).uploads == [pending.repo: pending])
        #expect(!PublishSiteProtocol.requests(to: host).contains { $0.path.contains("moon-garden") })
    }

    /// An upload whose build expired while the Launcher was closed is dropped, and the same files may be uploaded again.
    @Test func anExpiredUploadIsDroppedAtStart() async throws {
        let root = try scratchRoot()
        let pending = PendingUpload(repo: snailKey, build: 7, tag: "v0.1.0-dev.7", version: "0.1.0-dev.7", partSize: 4, uploadToken: "gzu_old",
                                    expiresAt: "2020-01-01T00:00:00Z", fingerprint: "f", totals: [:], blobs: [])
        try PublishSettings(projects: [snailKey: .init(folder: "/nowhere", lastBuild: 7, lastFingerprint: "f", lastFiles: ["a"])], uploads: [pending.repo: pending]).save(to: root)
        let (model, _) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            default: return (200, state(next: 8))
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the expiry") { publish.banner != nil }
        #expect(publish.banner?.text == "Build #7 was not finished within 24 hours and was dropped. Upload again; build number #7 is not used again.")
        #expect(publish.upload == nil)
        let settings = PublishSettings.load(from: root)
        #expect(settings.uploads.isEmpty)
        #expect(settings.projects[snailKey]?.lastFingerprint == nil)
        #expect(settings.projects[snailKey]?.lastBuild == 7)
    }

    /// An upload of the project's package to `repo` as `build`, opened and not sent yet, as `publish.json` keeps it.
    func keptUpload(_ root: DataRoot, repo: String = snailKey, build: Int) throws -> (PendingUpload, Data) {
        let file = root.url.appendingPathComponent("code/rocket-snail/dist/rocket-snail-os.gzl")
        let package = try Data(contentsOf: file)
        let modified = try #require(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let blob = PendingUpload.Blob(sha256: GizletCore.sha256(of: package), size: UInt64(package.count), parts: 1, file: file.path, platform: "gizlet-os", modified: modified)
        return (PendingUpload(repo: repo, build: build, tag: "v0.1.0-dev.\(build)", version: "0.1.0-dev.\(build)", partSize: 16 << 20, uploadToken: "gzu_kept_\(build)",
                              expiresAt: "2099-01-01T00:00:00Z", fingerprint: "f", totals: ["gizlet-os": UInt64(package.count)], blobs: [blob]), package)
    }

    /// Two gizlets' uploads cut short are both kept, and both go on, one after the other.
    @Test func twoGizletsKeptUploadsBothGoOn() async throws {
        let root = try scratchRoot()
        _ = try project(root)
        let (snail, package) = try keptUpload(root, build: 7)
        let (moon, _) = try keptUpload(root, repo: "gizlet.io/idy/moon-garden", build: 2)
        try PublishSettings(uploads: [snail.repo: snail, moon.repo: moon]).save(to: root)
        let server = FakePublishServer()
        let (model, host) = try publishModel(root, keptUploadsSite(server, builds: ["rocket-snail": 7, "moon-garden": 2]))
        let publish = model.publishModel!
        publish.start()
        try await eventually(30, "both uploads to be checked") {
            publish.upload == nil && publish.banner?.text == "Build #7 is ready: v0.1.0-dev.7."
        }
        let requests = PublishSiteProtocol.requests(to: host)
        let parts = requests.filter { $0.method == "PUT" }
        #expect(parts.map { $0.path.split(separator: "/")[5] } == ["moon-garden", "rocket-snail"])
        #expect(parts.allSatisfy { $0.body == package })
        // One at a time: the second goes on once the first is checked.
        let moonSubmitted = try #require(requests.firstIndex { $0.path.hasSuffix("/moon-garden/builds/2/submit") })
        let snailSent = try #require(requests.firstIndex { $0.method == "PUT" && $0.path.contains("/rocket-snail/") })
        #expect(moonSubmitted < snailSent)
        #expect(requests.contains { $0.path.hasSuffix("/rocket-snail/builds/7/submit") })
        #expect(PublishSettings.load(from: root).uploads.isEmpty)
    }

    /// A failed read of the build being checked, of a gizlet that is not the one shown, is asked
    /// again until the build is ready, and the next gizlet's upload goes on after it.
    @Test func aFailedReadDoesNotStopTheCheck() async throws {
        let root = try scratchRoot()
        _ = try project(root)
        let (moon, _) = try keptUpload(root, repo: "gizlet.io/idy/moon-garden", build: 2)
        let (snail, _) = try keptUpload(root, build: 7)
        try PublishSettings(selected: snailKey, uploads: [moon.repo: moon, snail.repo: snail]).save(to: root)
        let server = FakePublishServer()
        server["fail-moon-garden"] = "1"
        let (model, host) = try publishModel(root, keptUploadsSite(server, builds: ["rocket-snail": 7, "moon-garden": 2]))
        let publish = model.publishModel!
        var notices: [String] = []
        publish.notify = { _, body in notices.append(body) }
        publish.start()
        try await eventually(20, "both builds to be checked") { publish.upload == nil && notices.count == 2 }
        #expect(notices == ["Build #2 is ready: v0.1.0-dev.2.", "Build #7 is ready: v0.1.0-dev.7."])
        #expect(publish.gizlets.first?.repo == snailKey)
        #expect(publish.scans.isEmpty)
        #expect(server["fail-moon-garden"] == nil)
        let requests = PublishSiteProtocol.requests(to: host)
        let submitted = try #require(requests.firstIndex { $0.path.hasSuffix("/moon-garden/builds/2/submit") })
        // The failed read, then checking, then ready.
        #expect(requests.dropFirst(submitted).filter { $0.method == "GET" && $0.path.hasSuffix("/moon-garden/manage") }.count >= 3)
        #expect(PublishSettings.load(from: root).uploads.isEmpty)
    }

    /// Setting stable points the channel immediately (`200 OK`) and rolling back to `previous_stable` works synchronously.
    @Test func setsStableAndRollsBackSynchronously() async throws {
        let root = try scratchRoot()
        let server = FakePublishServer()
        server["stable"] = "v0.1.0-dev.3"
        let (model, host) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                let st = server["stable"]!
                let prev = server["prev"]
                let b4 = devBuild(4, status: "ready", role: st == "v0.1.0-dev.4" ? "stable" : "latest", isStable: st == "v0.1.0-dev.4", isPreviousStable: prev == "v0.1.0-dev.4")
                let b3 = devBuild(3, status: "ready", role: st == "v0.1.0-dev.3" ? "stable" : (prev == "v0.1.0-dev.3" ? "previous_stable" : "spare"),
                                  isStable: st == "v0.1.0-dev.3", isPreviousStable: prev == "v0.1.0-dev.3")
                return (200, state(next: 5, stable: st, previousStable: prev, builds: "\(b4), \(b3)"))
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/stable"):
                let body = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
                let tag = body["tag"] as? String ?? ""
                let old = server["stable"]
                server["prev"] = old
                server["stable"] = tag
                let prevJSON = old.map { #""\#($0)""# } ?? "null"
                return (200, #"{"stable": "\#(tag)", "previous_stable": \#(prevJSON), "version": "\#(tag.dropFirst())", "status": "ready"}"#)
            default: return (404, notFound)
            }
        }
        let publish = model.publishModel!
        var notices: [String] = []
        publish.notify = { _, body in notices.append(body) }
        publish.start()
        try await eventually(5, "the list") { publish.gizletsLoaded }
        await publish.loadState(snailKey)
        #expect(publish.states[snailKey]?.builds.count == 2)
        let build4 = try #require(publish.states[snailKey]?.builds.first { $0.tag == "v0.1.0-dev.4" })
        await publish.publishStable(build4, of: snailKey)
        #expect(notices.last == "Stable channel now points to v0.1.0-dev.4.")
        #expect(publish.states[snailKey]?.stableTag == "v0.1.0-dev.4")
        #expect(publish.states[snailKey]?.previousStableTag == "v0.1.0-dev.3")
        #expect(publish.statusLine == nil)

        // Roll back to previous_stable
        let prevBuild = try #require(publish.states[snailKey]?.builds.first { $0.isPreviousStable })
        #expect(prevBuild.tag == "v0.1.0-dev.3")
        await publish.publishStable(prevBuild, of: snailKey)
        #expect(notices.last == "Rolled stable back to v0.1.0-dev.3.")
        #expect(publish.states[snailKey]?.stableTag == "v0.1.0-dev.3")
        let stablePosts = PublishSiteProtocol.requests(to: host).filter { $0.method == "POST" && $0.path.hasSuffix("/stable") }
        #expect(stablePosts.count == 2)
    }

    /// A legacy upload saved without an `upload_token` is dropped on startup so the user can upload cleanly under the new protocol.
    @Test func aLegacyUploadWithoutUploadTokenIsDropped() async throws {
        let root = try scratchRoot()
        let legacy = PendingUpload(repo: snailKey, build: 7, tag: "v0.1.0-dev.7", version: "0.1.0-dev.7", partSize: 64 << 20, uploadToken: "",
                                   expiresAt: "2099-01-01T00:00:00Z", fingerprint: "f", totals: [:], blobs: [])
        try PublishSettings(uploads: [snailKey: legacy]).save(to: root)
        let (model, _) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            default: return (200, state(next: 8))
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "dropped") { PublishSettings.load(from: root).uploads.isEmpty }
        #expect(publish.upload == nil)
    }

    /// A 401 from an expired per-build `upload_token` drops only that build and keeps the user's account signed in.
    @Test func anExpiredUploadTokenDoesNotSignOutTheAccount() async throws {
        let root = try scratchRoot()
        _ = try project(root)
        let (pending, _) = try keptUpload(root, build: 7)
        try PublishSettings(uploads: [pending.repo: pending]).save(to: root)
        let (model, _) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"): return (200, state(next: 8))
            case ("PUT", let p) where p.contains("/builds/7/blobs/"):
                return (401, #"{"error": {"code": "unauthorized", "message": "upload token expired"}}"#)
            default: return (404, notFound)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(10, "upload dropped") { PublishSettings.load(from: root).uploads.isEmpty && publish.banner != nil }
        #expect(publish.isSignedIn)
        #expect(publish.tokens.read() == "tok")
        #expect(publish.banner?.text == "Build #7 was not finished within 24 hours and was dropped. Upload again; build number #7 is not used again.")
    }

    /// If Step 2 (`PUT .../packages`) fails transiently after Step 1 reserved a build, the reservation and `upload_token`
    /// are persisted in `publish.json` and resuming retries Step 2 on that same build without opening a second one.
    @Test func resumesPackageRegistrationOnSameReservedBuildAfterTransientFailure() async throws {
        let root = try scratchRoot()
        let (folder, _) = try project(root)
        let pkgURL = folder.appendingPathComponent("dist/rocket-snail-os.gzl")
        let expectedPatched = try PatchedZip.open(url: pkgURL, targetVersion: "0.1.0-dev.4")
        let patchedSha = expectedPatched.sha256
        let patchedSize = expectedPatched.size
        let server = FakePublishServer()
        server["state"] = state(next: 4)
        server["failReg"] = "1"
        let (model, host) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            case ("POST", "/api/v1/hosted/inspect"): return (200, snailInspect)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                let current = server["state"]!
                if server["checking"] == "1" { server["checking"] = nil; server["state"] = state(next: 5, builds: devBuild(4, status: "ready", role: "latest")) }
                return (200, current)
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds"):
                return (201, #"{"build": 4, "version": "0.1.0-dev.4", "tag": "v0.1.0-dev.4", "status": "reserved", "part_size": 16777216, "upload_token": "gzu_res4", "missing_art": [], "expires_at": "2099-01-01T00:00:00Z"}"#)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/4/packages"):
                if server["failReg"] != nil {
                    server["failReg"] = nil
                    return (503, #"{"error": {"code": "unavailable", "message": "temporary"}}"#)
                }
                return (200, #"{"build": 4, "status": "uploading", "part_size": 16777216, "missing": [{"sha256": "\#(patchedSha)", "size": \#(patchedSize), "parts": 1}]}"#)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/4/blobs/\(patchedSha)/1"):
                return (201, #"{"sha256": "\#(patchedSha)", "size": \#(patchedSize)}"#)
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/4/submit"):
                server["state"] = state(next: 5, builds: devBuild(4, status: "checking", role: "pending"))
                server["checking"] = "1"
                return (202, #"{"build": 4, "tag": "v0.1.0-dev.4", "version": "0.1.0-dev.4", "status": "checking"}"#)
            default: return (404, notFound)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the list") { publish.gizletsLoaded }
        await publish.prepareUpload(snailKey)
        publish.setFolder(folder, for: snailKey)
        try await eventually(10, "scan") { if case .ready = publish.scans[snailKey] { true } else { false } }

        publish.startUpload(snailKey)
        try await eventually(10, "interrupted at Step 2") { publish.upload?.phase == .interrupted }
        let saved = try #require(PublishSettings.load(from: root).uploads[snailKey])
        #expect(saved.build == 4 && saved.uploadToken == "gzu_res4" && !saved.packagesRegistered)

        publish.resumeUpload()
        try await eventually(20, "build ready after resume") { publish.upload == nil && publish.banner?.text == "Build #4 is ready: v0.1.0-dev.4." }
        let openPosts = PublishSiteProtocol.requests(to: host).filter { $0.method == "POST" && $0.path.hasSuffix("/builds") }
        let regPuts = PublishSiteProtocol.requests(to: host).filter { $0.method == "PUT" && $0.path.hasSuffix("/builds/4/packages") }
        #expect(openPosts.count == 1)
        #expect(regPuts.count == 2)
    }

    /// An upload kept while signed out goes on once the account is signed in again.
    @Test func aKeptUploadGoesOnAfterALaterSignIn() async throws {
        let root = try scratchRoot()
        _ = try project(root)
        let (pending, package) = try keptUpload(root, build: 7)
        try PublishSettings(uploads: [pending.repo: pending]).save(to: root)
        let (model, host) = try publishModel(root, token: nil, keptUploadsSite(FakePublishServer(), builds: ["rocket-snail": 7]))
        let publish = model.publishModel!
        publish.start()
        #expect(publish.account == .signedOut)
        #expect(publish.upload == nil)
        publish.signIn()
        try await eventually(20, "the upload to go on") { PublishSiteProtocol.requests(to: host).contains { $0.path.hasSuffix("/builds/7/submit") } }
        let part = try #require(PublishSiteProtocol.requests(to: host).first { $0.method == "PUT" })
        #expect(part.headers["Authorization"] == "Bearer gzu_kept_7")
        #expect(part.body == package)
        try await eventually(5, "the saved upload to go") { PublishSettings.load(from: root).uploads.isEmpty }
    }

    /// An upload kept from before, which could not go on while the account's gizlets could not be
    /// read, goes on when the network returns.
    @Test func aKeptUploadGoesOnWhenTheNetworkReturns() async throws {
        let root = try scratchRoot()
        _ = try project(root)
        let (pending, _) = try keptUpload(root, build: 7)
        try PublishSettings(uploads: [pending.repo: pending]).save(to: root)
        let server = FakePublishServer()
        server["offline"] = "1"
        let (model, host) = try publishModel(root, keptUploadsSite(server, builds: ["rocket-snail": 7]))
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the list to fail") { publish.listProblem != nil }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(publish.upload == nil)
        #expect(!PublishSiteProtocol.requests(to: host).contains { $0.method == "PUT" })
        #expect(PublishSettings.load(from: root).uploads == [pending.repo: pending])

        server["offline"] = nil
        publish.networkReturned()
        try await eventually(20, "the upload to go on") { PublishSiteProtocol.requests(to: host).contains { $0.path.hasSuffix("/builds/7/submit") } }
        #expect(publish.gizletsLoaded && publish.listProblem == nil)
    }

    /// An answer to Publish Stable, New Version, binding, unbinding or deleting that comes back after
    /// the account changed is dropped: it signs the new account out of nothing, changes nothing
    /// shown, and nothing after it is sent with the new account's token.
    @Test func answersFromBeforeAnAccountSwitchAreDropped() async throws {
        let root = try scratchRoot()
        let server = FakePublishServer()
        let (model, host) = try publishModel(root, token: nil) { request in
            let maya = request.headers["Authorization"] == "Bearer tok-b"
            switch (request.method, request.path) {
            case ("POST", "/api/v1/auth/device/code"): return (200, deviceCodeAnswer)
            case ("POST", "/api/v1/auth/device/token"): return (200, #"{"access_token": "tok-\#(server["next"] ?? "a")"}"#)
            case ("GET", "/api/v1/me"): return (200, maya ? #"{"user": {"name": "Maya", "handle": "maya"}}"# : #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, maya ? #"{"gizlets": []}"# : snailList)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"): return (200, state(next: 5, builds: devBuild(4, status: "ready", role: "latest")))
            default:
                // An action: held until the account has changed, then refused as a revoked token is.
                let deadline = Date().addingTimeInterval(10)
                while server["hold"] != nil && Date() < deadline { usleep(5_000) }
                return (401, #"{"error": {"code": "unauthorized", "message": "sign in first"}}"#)
            }
        }
        let publish = model.publishModel!
        publish.start()
        let build = HostedBuild(build: 4, tag: "v0.1.0-dev.4", version: "0.1.0-dev.4", channel: "dev", status: "ready", role: "latest", promotable: true)
        let actions: [(String, String, @MainActor (PublishModel) async -> Void)] = [
            ("POST", "/rocket-snail/stable", { await $0.publishStable(build, of: snailKey) }),
            ("PUT", "/rocket-snail/github", { await $0.bind("idy/rocket-snail", to: snailKey) }),
            ("DELETE", "/rocket-snail/github", { await $0.unbind(snailKey) }),
            ("DELETE", "/idy/rocket-snail", { _ = await $0.delete(snailKey, confirm: "rocket-snail") }),
        ]
        for (method, path, action) in actions {
            let name = "\(method) \(path)"
            server["next"] = "a"
            publish.signIn()
            try await eventually(10, "signing in as idy") { publish.accountInfo?.handle == "idy" && publish.gizletsLoaded }
            await publish.loadState(snailKey)
            server["hold"] = "1"
            let before = PublishSiteProtocol.requests(to: host).count
            let task = Task { await action(publish) }
            try await eventually(5, name) {
                PublishSiteProtocol.requests(to: host).dropFirst(before).contains { $0.method == method && $0.path.hasSuffix(path) && $0.headers["Authorization"] == "Bearer tok-a" }
            }
            publish.signOut()
            server["next"] = "b"
            publish.signIn()
            try await eventually(10, "signing in as maya") { publish.accountInfo?.handle == "maya" && publish.gizletsLoaded }
            let switched = PublishSiteProtocol.requests(to: host).count
            server["hold"] = nil
            await task.value
            try await Task.sleep(nanoseconds: 150_000_000)
            #expect(publish.accountInfo?.handle == "maya", "\(name)")
            #expect(publish.tokens.read() == "tok-b", "\(name)")
            #expect(publish.banner?.text == "Signed in as Maya.", "\(name)")
            #expect(publish.statusLine == nil && publish.states.isEmpty && publish.scans.isEmpty, "\(name)")
            #expect(!PublishSiteProtocol.requests(to: host).dropFirst(switched).contains { $0.path.contains("rocket-snail") }, "\(name)")
            publish.signOut()
        }
    }

    @Test func uploadsABuildAndSaysWhenItIsReady() async throws {
        let root = try scratchRoot()
        let (folder, _) = try project(root)
        let pkgURL = folder.appendingPathComponent("dist/rocket-snail-os.gzl")
        let expectedPatched = try PatchedZip.open(url: pkgURL, targetVersion: "0.1.0-dev.4")
        let patchedSha = expectedPatched.sha256
        let patchedSize = expectedPatched.size
        let server = FakePublishServer()
        server["state"] = state(next: 4)
        let (model, host) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            case ("POST", "/api/v1/hosted/inspect"): return (200, snailInspect)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                // Checking once asked, ready the next time.
                let current = server["state"]!
                if server["checking"] == "1" { server["checking"] = nil; server["state"] = state(next: 5, builds: devBuild(4, status: "ready", role: "latest")) }
                return (200, current)
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds"):
                server["state"] = state(next: 5, builds: devBuild(4, status: "uploading", role: "pending"))
                return (201, #"{"build": 4, "version": "0.1.0-dev.4", "tag": "v0.1.0-dev.4", "status": "reserved", "part_size": 16777216, "upload_token": "gzu_build4", "missing_art": [], "expires_at": "2099-01-01T00:00:00Z"}"#)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/4/packages"):
                return (200, #"{"build": 4, "status": "uploading", "part_size": 16777216, "missing": [{"sha256": "\#(patchedSha)", "size": \#(patchedSize), "parts": 1}]}"#)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/4/blobs/\(patchedSha)/1"):
                return (201, #"{"sha256": "\#(patchedSha)", "size": \#(patchedSize)}"#)
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/4/submit"):
                server["state"] = state(next: 5, builds: devBuild(4, status: "checking", role: "pending"))
                server["checking"] = "1"
                return (202, #"{"build": 4, "tag": "v0.1.0-dev.4", "version": "0.1.0-dev.4", "status": "checking"}"#)
            default:
                return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        let publish = model.publishModel!
        var notices: [String] = []
        publish.notify = { _, body in notices.append(body) }
        publish.start()
        try await eventually(5, "the gizlets") { publish.gizletsLoaded }
        #expect(publish.scans.isEmpty)
        await publish.prepareUpload(snailKey)
        try await eventually(5, "no folder yet") { publish.scans[snailKey] == .noFolder }

        publish.setFolder(folder, for: snailKey)
        try await eventually(10, "the scan") { if case .ready = publish.scans[snailKey] { true } else { false } }
        guard case .ready(let scan) = publish.scans[snailKey] else { return }
        #expect(scan.isComplete && scan.packages.count == 1 && scan.files.count == 1)
        #expect(PublishSettings.load(from: root).folder(for: snailKey)?.lastPathComponent == "rocket-snail")

        publish.startUpload(snailKey)
        #expect(publish.upload?.phase == .opening)
        #expect(publish.statusLine == "Starting the upload…")
        try await eventually(20, "the build to be ready") { publish.upload == nil && publish.banner?.text == "Build #4 is ready: v0.1.0-dev.4." }
        #expect(notices == ["Build #4 is ready: v0.1.0-dev.4."])
        #expect(publish.banner?.installLink == "https://\(host)/k3x9")
        #expect(publish.statusLine == nil)
        #expect(publish.states[snailKey]?.recentBuild?.tag == "v0.1.0-dev.4")
        #expect(publish.states[snailKey]?.stableTag == nil)
        let requests = PublishSiteProtocol.requests(to: host)
        #expect(!requests.contains { $0.path.hasSuffix("/stable") })
        let opened = try #require(requests.first { $0.method == "POST" && $0.path.hasSuffix("/builds") })
        let openBody = try #require(try JSONSerialization.jsonObject(with: opened.body) as? [String: Any])
        #expect((openBody["gizlet_toml"] as? String)?.hasPrefix("id = \"io.gizlet.rocket-snail\"") == true)
        #expect((openBody["art"] as? [[String: Any]])?.first?["path"] as? String == "store/icon.png")

        let registered = try #require(requests.first { $0.method == "PUT" && $0.path.hasSuffix("/builds/4/packages") })
        #expect(registered.headers["Authorization"] == "Bearer gzu_build4")
        let regBody = try #require(try JSONSerialization.jsonObject(with: registered.body) as? [String: Any])
        #expect((regBody["packages"] as? [[String: Any]])?.first?["sha256"] as? String == patchedSha)

        let blobPut = try #require(requests.first { $0.method == "PUT" && $0.path.contains("/builds/4/blobs/") })
        #expect(blobPut.headers["Authorization"] == "Bearer gzu_build4")
        #expect(GizletCore.sha256(of: blobPut.body) == patchedSha)
        let outURL = root.url.appendingPathComponent("uploaded.gzl")
        try blobPut.body.write(to: outURL)
        let archive = try ZipArchive(url: outURL)
        let uploadedManifest = try JSONDecoder().decode(Manifest.self, from: archive.read(#require(archive.entry(named: "manifest.json")), limit: 1 << 20))
        #expect(uploadedManifest.version == "0.1.0-dev.4")

        let settings = PublishSettings.load(from: root)
        #expect(settings.uploads.isEmpty)
        #expect(settings.projects[snailKey]?.lastBuild == 4)
        // Scanned again with nothing changed, the card says it is the same as build #4.
        #expect(publish.unchangedBuild(snailKey, scan) == 4)
        #expect(publish.storeFilesUnchanged(snailKey, scan))
        #expect(launcherLog(root).contains("Publish: build #4 of gizlet.io/idy/rocket-snail is ready."))
    }

    @Test func anUploadCutShortGoesOnAfterARestart() async throws {
        let root = try scratchRoot()
        let (_, package) = try project(root)
        let file = root.url.appendingPathComponent("code/rocket-snail/dist/rocket-snail-os.gzl")
        let info = try #require(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let sha = GizletCore.sha256(of: package)
        let partSize = UInt64(package.count / 2 + 1)
        let pending = PendingUpload(repo: snailKey, build: 7, tag: "v0.1.0-dev.7", version: "0.1.0-dev.7", partSize: partSize, uploadToken: "gzu_resume7",
                                    expiresAt: "2099-01-01T00:00:00Z", fingerprint: "f", totals: ["gizlet-os": UInt64(package.count)],
                                    blobs: [.init(sha256: sha, size: UInt64(package.count), parts: 2, file: file.path, platform: "gizlet-os", modified: info, done: [1])])
        try PublishSettings(projects: [snailKey: .init(folder: file.deletingLastPathComponent().deletingLastPathComponent().path, lastBuild: 7)], uploads: [pending.repo: pending]).save(to: root)
        let server = FakePublishServer()
        server["state"] = state(next: 8, builds: devBuild(7, status: "uploading", role: "pending"))
        let (model, host) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            case ("POST", "/api/v1/hosted/inspect"): return (200, snailInspect)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                let current = server["state"]!
                if server["checking"] == "1" { server["checking"] = nil; server["state"] = state(next: 8, builds: devBuild(7, status: "failed", role: "failed")) }
                return (200, current)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/7/blobs/\(sha)/2"):
                return (201, "{}")
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/7/submit"):
                server["state"] = state(next: 8, builds: devBuild(7, status: "checking", role: "pending"))
                server["checking"] = "1"
                return (202, #"{"build": 7, "tag": "v0.1.0-dev.7", "status": "checking"}"#)
            default:
                return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(20, "the build to be checked") { publish.upload == nil && publish.banner != nil }
        #expect(publish.banner?.text == "Build #7 did not pass the checks: entry is not executable. Fix it, package again and upload; build number #7 is not used again.")
        let parts = PublishSiteProtocol.requests(to: host).filter { $0.method == "PUT" }
        #expect(parts.map(\.path) == ["/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/7/blobs/\(sha)/2"])
        #expect(parts.first?.headers["Authorization"] == "Bearer gzu_resume7")
        #expect(parts.first?.body == package.subdata(in: Int(partSize)..<package.count))
        #expect(PublishSettings.load(from: root).uploads.isEmpty)
    }

    @Test func createsAGizletAndWritesHostedIntoItsProject() async throws {
        let root = try scratchRoot()
        let (folder, _) = try project(root)
        let server = FakePublishServer()
        let (model, host) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, server["created"] == nil ? #"{"gizlets": []}"# : snailList)
            case ("POST", "/api/v1/hosted/inspect"): return (200, snailInspect)
            case ("POST", "/api/v1/hosted"):
                server["created"] = "1"
                return (201, state(next: 1))
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"): return (200, state(next: 1))
            default: return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the empty list") { publish.gizletsLoaded }
        publish.newGizlet()
        publish.readDraftFolder(folder)
        try await eventually(5, "gizlet.toml") { publish.draft?.inspect != nil }
        #expect(publish.draft?.slug == "rocket-snail")
        #expect(publish.draft?.writeHosted == true)
        await publish.createFromDraft()
        #expect(publish.draft == nil)
        #expect(publish.gizlets.first?.repo == snailKey)
        #expect(publish.scans.isEmpty)
        #expect(try GizletToml.read(in: folder).hasPrefix("id = \"io.gizlet.rocket-snail\"\nname = \"Rocket Snail\"\nversion = \"0.1.0\"\nhosted = \"gizlet.io/idy/rocket-snail\"\n\n[[packages]]"))
        #expect(PublishSettings.load(from: root).folder(for: snailKey)?.path == folder.standardizedFileURL.path)
        #expect(publish.banner?.text == "Created gizlet.io/idy/rocket-snail and wrote hosted into gizlet.toml.")
        let created = try #require(PublishSiteProtocol.requests(to: host).first { $0.method == "POST" && $0.path == "/api/v1/hosted" })
        let body = try #require(try JSONSerialization.jsonObject(with: created.body) as? [String: String])
        #expect(body == ["slug": "rocket-snail", "id": "io.gizlet.rocket-snail", "name": "Rocket Snail", "version": "0.1.0"])
    }

    @Test func anIDTakenSaysToChangeIt() async throws {
        let root = try scratchRoot()
        let (folder, _) = try project(root)
        let (model, _) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, #"{"gizlets": []}"#)
            case ("POST", "/api/v1/hosted/inspect"): return (200, snailInspect)
            case ("POST", "/api/v1/hosted"): return (409, #"{"error": {"code": "id_taken", "message": "taken"}}"#)
            default: return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the empty list") { publish.gizletsLoaded }
        publish.newGizlet()
        publish.readDraftFolder(folder)
        try await eventually(5, "gizlet.toml") { publish.draft?.inspect != nil }
        await publish.createFromDraft()
        #expect(publish.draft?.problem == "io.gizlet.rocket-snail is already another gizlet's id. Change the id in gizlet.toml and try again.")
        #expect(publish.draft?.needsOtherFolder == true)
        #expect(!(try GizletToml.read(in: folder).contains("hosted")))
    }

    @Test func aFolderOfAnotherGizletIsSaidSo() async throws {
        let root = try scratchRoot()
        let (folder, _) = try project(root)
        let (model, _) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Idy", "handle": "idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, snailList)
            case ("POST", "/api/v1/hosted/inspect"): return (200, #"{"id": "io.gizlet.moon-garden", "name": "Moon Garden", "files": [], "packages": []}"#)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"): return (200, state(next: 1))
            default: return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(5, "the list") { publish.gizletsLoaded }
        await publish.prepareUpload(snailKey)
        publish.setFolder(folder, for: snailKey)
        try await eventually(5, "the scan") { publish.scans[snailKey] == .failed(.idMismatch("io.gizlet.moon-garden")) }
    }

    @Test func wordsInEveryLanguage() {
        let error = PublishAPIError(status: 409, code: "exists", message: "x")
        #expect(Localizer(language: .english).publishError(error, slug: "rocket-snail") == "You already have a gizlet named rocket-snail.")
        #expect(Localizer(language: .chinese).publishError(error, slug: "rocket-snail") == "你已经有一个叫 rocket-snail 的 gizlet。")
        #expect(Localizer(language: .japanese).publishError(error, slug: "rocket-snail") == "rocket-snail という gizlet はすでにあります。")
        #expect(Localizer(language: .traditionalChinese).publishError(error, slug: "rocket-snail") == "你已經有一個叫 rocket-snail 的 gizlet。")
        let expired = PublishAPIError(status: 410, code: "build_expired", message: "x")
        #expect(Localizer(language: .chinese).publishError(expired, build: 3) == "build #3 开了 24 小时还没传完，已经作废。重新上传；build 号 #3 不会再用。")
        #expect(Localizer(language: .chinese).publishError(PublishAPIError.offline) == "无法连接 gizlet.io，请检查网络。")
        #expect(Localizer(language: .chinese).platform("gizlet-os") == "质子 OS")
        let failed = HostedBuild(build: 3, tag: "v0.2.0-dev.3", version: "0.2.0-dev.3", channel: "dev", status: "failed", role: "failed",
                                 error: "Windows 包的 entry bin/rocket-snail.exe 不是 Windows 可执行文件")
        #expect(Localizer(language: .chinese).buildFailure(failed) == "build #3 没通过检查：Windows 包的 entry bin/rocket-snail.exe 不是 Windows 可执行文件。修好后重新打包再上传；build 号 #3 不会再用。")
        // Every code the contract names has words of its own, not the fallback.
        for code in ["bad_slug", "bad_id", "bad_version", "unverified", "exists", "id_taken", "too_many_gizlets", "bad_toml", "id_mismatch", "hosted_mismatch",
                     "missing_package", "extra_package", "missing_file", "extra_file", "bad_file", "too_many_builds", "scope", "not_owner", "not_bound",
                     "bad_part", "unknown_blob", "build_expired", "incomplete", "not_promotable", "not_ready", "source_not_mirrored", "packages_not_registered",
                     "packages_already_registered", "infected", "repeat_infringer", "bad_request", "stable_in_progress", "version_not_higher",
                     "browser_required", "github_not_linked", "forbidden", "app_not_installed", "not_found", "repo_taken", "access_denied", "expired_token", "unauthorized"] {
            let text = Localizer(language: .english).publishError(PublishAPIError(status: 400, code: code, message: "raw"))
            #expect(!text.hasPrefix("gizlet.io: "), "\(code)")
        }
    }

    @Test func suggestsASlugFromTheFolder() {
        let inspect = HostedInspect(appID: "io.gizlet.rocket-snail", name: "Rocket Snail")
        #expect(PublishModel.suggestedSlug(folder: URL(fileURLWithPath: "/x/Rocket Snail!"), inspect: inspect) == "rocket-snail")
        #expect(PublishModel.suggestedSlug(folder: URL(fileURLWithPath: "/x/火箭"), inspect: inspect) == "rocket-snail")
        var hosted = inspect
        hosted.hosted = "gizlet.io/idy/snail-two"
        #expect(PublishModel.suggestedSlug(folder: URL(fileURLWithPath: "/x/whatever"), inspect: hosted) == "snail-two")
    }

    @Test func thePublishPageIsInTheSidebar() {
        #expect(Page.device == [.library, .updates, .card, .lan, .logs])
        #expect(Page.developer == [.publish])
        #expect(Page.shortcuts[6] == .publish && Page.shortcuts[7] == .logs)
        #expect(Page(name: "publish") == .publish)
        #expect(Page.publish.title(Localizer(language: .english)) == "My Gizlets")
        #expect(Page.publish.title(Localizer(language: .chinese)) == "我的 Gizlets")
    }

    /// Cancelling sign-in while `/me` is in flight must not keep the token in the keychain.
    @Test func cancellingSignInDuringAccountCheckLeavesNoToken() async throws {
        let root = try scratchRoot()
        let server = FakePublishServer()
        let store = MemoryTokenStore(nil)
        let (model, host) = try publishModel(root, token: nil, tokens: store) { request in
            switch (request.method, request.path) {
            case ("POST", "/api/v1/auth/device/code"):
                return (200, #"{"device_code":"d1","user_code":"AAAA-BBBB","verification_uri":"https://gizlet.io/device","expires_in":900,"interval":0}"#)
            case ("POST", "/api/v1/auth/device/token"):
                return (200, #"{"access_token":"late-tok"}"#)
            case ("GET", "/api/v1/me"):
                while server["release"] == nil { Thread.sleep(forTimeInterval: 0.01) }
                return (200, #"{"user":{"name":"Idy","handle":"idy"}}"#)
            default:
                return (404, #"{"error":{"code":"not_found","message":"no"}}"#)
            }
        }
        let publish = model.publishModel!
        publish.signIn()
        try await eventually(5, "the /me check") { PublishSiteProtocol.requests(to: host).contains { $0.path == "/api/v1/me" } }
        publish.cancelSignIn()
        server["release"] = "1"
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(publish.account == .signedOut)
        #expect(store.read() == nil)
        // Starting a fresh model against the same token store stays signed out.
        let (second, _) = try publishModel(root, token: nil, tokens: store) { _ in (404, "{}") }
        second.publishModel!.start()
        try await eventually(5, "signed out on restart") { second.publishModel!.account == .signedOut }
    }

    /// A legacy stable tag may share a build number with the development upload being checked.
    @Test func aSubmittedBuildIsKeptUntilCheckedAcrossRestart() async throws {
        let root = try scratchRoot()
        let server = FakePublishServer()
        let moonKey = "gizlet.io/idy/moon-garden"
        let submitted = PendingUpload(repo: moonKey, build: 4, tag: "v0.1.0-dev.4", version: "0.1.0-dev.4",
                                      partSize: 64 << 20, expiresAt: "2020-01-01T00:00:00Z", fingerprint: "f",
                                      totals: [:], blobs: [], submitted: true)
        try PublishSettings(selected: snailKey, uploads: [moonKey: submitted]).save(to: root)
        let list = #"{"gizlets":[{"repo":"gizlet.io/idy/rocket-snail","owner":"idy","slug":"rocket-snail","id":"io.gizlet.rocket-snail","name":"Rocket Snail","version":"0.1.0","next_build":1,"share_url":"https://gizlet.io/idy/rocket-snail"},{"repo":"gizlet.io/idy/moon-garden","owner":"idy","slug":"moon-garden","id":"io.gizlet.moon-garden","name":"Moon Garden","version":"0.1.0","next_build":5,"share_url":"https://gizlet.io/idy/moon-garden"}]}"#
        let (model, _) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user":{"name":"Idy","handle":"idy"}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"): return (200, list)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"): return (200, state(next: 1))
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/moon-garden/manage"):
                let status = server["done"] == nil ? "checking" : "ready"
                let stable = devBuild(4, status: "ready", role: "stable", isStable: true)
                    .replacingOccurrences(of: "0.1.0-dev.4", with: "0.1.0")
                let dev = devBuild(4, status: status, role: status == "ready" ? "latest" : "pending")
                return (200, state(next: 5, stable: "v0.1.0", builds: "\(stable), \(dev)", slug: "moon-garden"))
            default: return (404, #"{"error":{"code":"not_found","message":"no"}}"#)
            }
        }
        let publish = model.publishModel!
        var notices: [String] = []
        publish.notify = { (_: String, body: String) in notices.append(body) }
        publish.start()
        try await eventually(10, "watching moon-garden") { publish.states[moonKey]?.builds.count == 2 }
        #expect(publish.upload?.repo == moonKey && publish.upload?.phase == .checking)
        #expect(notices.isEmpty)
        // Still persisted while checking.
        #expect(PublishSettings.load(from: root).uploads[moonKey]?.submitted == true)
        server["done"] = "1"
        try await eventually(10, "moon-garden ready") { publish.upload == nil && notices == ["Build #4 is ready: v0.1.0-dev.4."] }
        #expect(publish.states[moonKey]?.stableTag == "v0.1.0")
        #expect(publish.gizlets.first?.repo == moonKey)
        #expect(PublishSettings.load(from: root).uploads.isEmpty)
    }

    @Test func checksSavesAndRemovesGizletIDOnModel() async throws {
        let root = try scratchRoot()
        let server = FakePublishServer()
        server["link"] = "old-id"
        let (model, host) = try publishModel(root) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"):
                return (200, #"{"user":{"name":"Idy","handle":"idy","link_min_length":4}}"#)
            case ("GET", "/api/v1/me/gizlets"), ("GET", "/api/v1/hosted"):
                return (200, snailList)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                let linkJSON = server["link"].map { #""\#($0)""# } ?? "null"
                return (200, """
                    {"kind":"hosted","can_manage":true,"repo":"gizlet.io/idy/rocket-snail","owner":"idy","slug":"rocket-snail",
                     "id":"io.gizlet.rocket-snail","name":"Rocket Snail","version":"0.1.0","next_build":2,
                     "gizlet_id":\(linkJSON),"short_link":\(linkJSON),"share_url":"https://gizlet.io/idy/rocket-snail","latest_art":[],"builds":[]}
                    """)
            case ("GET", "/api/v1/links/new-id"):
                return (404, #"{"error":{"code":"not_found","message":"no","available":true}}"#)
            case ("PUT", "/api/v1/me/gizlets/gizlet.io/idy/rocket-snail/link"):
                server["link"] = "new-id"
                return (200, #"{"id":"new-id","url":"https://gizlet.io/new-id","repo":"gizlet.io/idy/rocket-snail"}"#)
            case ("DELETE", "/api/v1/me/gizlets/gizlet.io/idy/rocket-snail/link"):
                server["link"] = nil
                return (204, "")
            default:
                return (404, notFound)
            }
        }
        let publish = model.publishModel!
        publish.start()
        try await eventually(10, "the list") { publish.gizletsLoaded }
        await publish.loadState(snailKey)
        #expect(publish.states[snailKey]?.gizletID == "old-id")

        #expect(await publish.checkLink("new-id", for: snailKey) == .available)
        // Local validation blocks too-short IDs before sending a network request.
        let tooShort = await publish.saveLink("ab", for: snailKey)
        #expect(tooShort != nil)
        #expect(await publish.saveLink("new-id", for: snailKey) == nil)
        #expect(publish.states[snailKey]?.gizletID == "new-id")

        #expect(await publish.removeLink(for: snailKey) == nil)
        #expect(publish.states[snailKey]?.gizletID == nil)
        let methods = PublishSiteProtocol.requests(to: host).filter { $0.path.hasSuffix("/link") }.map(\.method)
        #expect(methods == ["PUT", "DELETE"])
    }

    @Test func storeModelHidesRuntimesAndFiltersGamesByPlatform() async throws {
        let root = try scratchRoot()
        let host = "s\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12)).test"
        setenv("GIZLET_MIRROR", "https://\(host)", 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = AppModel(root: root, tokens: MemoryTokenStore(nil))
        let session = PublishSiteProtocol.serve(host) { request in
            switch request.path {
            case "/api/v1/gizlets":
                let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                let category = query.first(where: { $0.name == "category" })?.value
                let platform = query.first(where: { $0.name == "platform" })?.value
                let hero = query.first(where: { $0.name == "hero" })?.value
                if hero == "1" {
                    if query.contains(URLQueryItem(name: "cursor", value: "second")) {
                        return (200, """
                            {"gizlets":[
                              {"repo":"github.com/gizlet/HERO-GAME","id":"io.gizlet.hero","name":"Duplicate","hero":true},
                              {"repo":"gizlet.io/dev/second","id":"io.gizlet.second","name":"Second","kind":"service","hero":true}
                            ]}
                            """)
                    }
                    return (200, """
                        {"gizlets":[
                          {"repo":"github.com/gizlet/rt","id":"io.gizlet.rt","name":"RT","kind":"runtime","category":"app","hero":true},
                          {"repo":"github.com/gizlet/hero-game","id":"io.gizlet.hero","name":"Hero","kind":"app","category":"game","hero":true}
                        ],"next_cursor":"second"}
                        """)
                }
                if category == nil {
                    return (200, """
                        {"gizlets":[
                          {"repo":"github.com/gizlet/rt","id":"io.gizlet.rt","name":"RT","kind":"runtime","category":"app"},
                          {"repo":"github.com/gizlet/top-fallback","id":"io.gizlet.top","name":"Top","kind":"app","category":"game"}
                        ]}
                        """)
                }
                if category == "app" {
                    if platform == "nes" {
                        return (200, """
                            {"gizlets":[
                              {"repo":"github.com/gizlet/nes-app","id":"io.gizlet.nesapp","name":"NES Tracker","kind":"app","category":"app","platform":"nes"}
                            ]}
                            """)
                    }
                    return (200, """
                        {"gizlets":[
                          {"repo":"github.com/gizlet/plain-app","id":"io.gizlet.plain","name":"Plain App","kind":"app","category":"app","platform":null},
                          {"repo":"github.com/gizlet/nes-app","id":"io.gizlet.nesapp","name":"NES Tracker","kind":"app","category":"app","platform":"nes"},
                          {"repo":"github.com/gizlet/installer-port","id":"io.gizlet.installer-port","name":"Port Installer","kind":"app","category":"app","platform":"native","tags":["installer"],"permissions":["apps.read","apps.launch","assets.scan","store.install"]},
                          {"repo":"github.com/gizlet/rt","id":"io.gizlet.rt","name":"RT","kind":"runtime","category":"app"}
                        ]}
                        """)
                }
                if platform == "port" {
                    return (200, """
                        {"gizlets":[
                          {"repo":"github.com/gizlet/port-game","id":"io.gizlet.port","name":"Port","kind":"app","category":"game","platform":"port"}
                        ]}
                        """)
                }
                if platform == "portmaster" {
                    return (200, """
                        {"gizlets":[
                          {"repo":"github.com/gizlet/pm-game","id":"io.gizlet.pm","name":"PM","kind":"app","category":"game","platform":"portmaster"}
                        ]}
                        """)
                }
                return (200, """
                    {"gizlets":[
                      {"repo":"github.com/gizlet/legacy-game","id":"io.gizlet.legacy","name":"Legacy","kind":"app","category":"game","platform":null},
                      {"repo":"github.com/gizlet/port-game","id":"io.gizlet.port","name":"Port","kind":"app","category":"game","platform":"port"},
                      {"repo":"github.com/gizlet/pm-game","id":"io.gizlet.pm","name":"PM","kind":"app","category":"game","platform":"portmaster"},
                      {"repo":"github.com/gizlet/rt","id":"io.gizlet.rt","name":"RT","kind":"runtime","category":"app"}
                    ]}
                    """)
            default:
                return (404, notFound)
            }
        }
        model.storeModel.client = StoreClient(site: model.site, platform: model.platform, session: session)
        await model.storeModel.reload()

        // Runtimes are stripped defensively from hero, sections, and shelves; Discover never calls /v1/featured or passes mark=.
        let requests = PublishSiteProtocol.requests(to: host)
        #expect(!requests.contains { $0.path == "/api/v1/featured" })
        #expect(!requests.contains { req in
            let items = req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
            return items.contains { $0.name == "mark" }
        })
        #expect(model.storeModel.featured?.hero.map(\.repo) == ["github.com/gizlet/hero-game", "gizlet.io/dev/second"])
        #expect(model.storeModel.featured?.sections.map(\.id) == ["games", "apps"])
        #expect(model.storeModel.featured?.sections.first?.gizlets.map(\.repo) == ["github.com/gizlet/legacy-game", "github.com/gizlet/port-game", "github.com/gizlet/pm-game"])
        #expect(model.storeModel.featured?.sections.last?.gizlets.map(\.repo) == ["github.com/gizlet/plain-app", "github.com/gizlet/nes-app"])
        #expect(model.storeModel.shelves[.games]?.map(\.repo) == ["github.com/gizlet/legacy-game", "github.com/gizlet/port-game", "github.com/gizlet/pm-game"])
        #expect(model.storeModel.shelves[.apps]?.map(\.repo) == ["github.com/gizlet/plain-app", "github.com/gizlet/nes-app"])

        // Local fallback maps platform == nil games and apps to "native" independently per shelf.
        #expect(model.storeModel.games(for: .native).map(\.repo) == ["github.com/gizlet/legacy-game"])
        #expect(model.storeModel.games(for: .port).map(\.repo) == ["github.com/gizlet/port-game"])
        #expect(model.storeModel.games(for: .portmaster).map(\.repo) == ["github.com/gizlet/pm-game"])
        #expect(model.storeModel.games(for: .psp).isEmpty)
        #expect(model.storeModel.games(for: .dc).isEmpty)
        #expect(model.storeModel.games(for: .naomi).isEmpty)
        #expect(model.storeModel.games(for: .atomiswave).isEmpty)
        #expect(model.storeModel.apps(for: .native).map(\.repo) == ["github.com/gizlet/plain-app"])
        #expect(model.storeModel.apps(for: .nes).map(\.repo) == ["github.com/gizlet/nes-app"])
        #expect(model.storeModel.apps(for: .port).isEmpty)
        #expect(model.storeModel.apps(for: .portmaster).isEmpty)

        // Independent per-shelf platform selections do not overwrite each other.
        model.storeModel.selectPlatform(.port, on: .games)
        model.storeModel.selectPlatform(.nes, on: .apps)
        #expect(model.storeModel.selectedPlatform(on: .games) == .port)
        #expect(model.storeModel.selectedPlatform(on: .apps) == .nes)
        try await eventually(5, "platform slices loaded") {
            model.storeModel.loadingPlatform(on: .games) == nil
                && model.storeModel.loadingPlatform(on: .apps) == nil
                && model.storeModel.platformItems[.games]?[.port] != nil
                && model.storeModel.platformItems[.apps]?[.nes] != nil
        }
        #expect(model.storeModel.items(on: .games, for: .port).map(\.repo) == ["github.com/gizlet/port-game"])
        #expect(model.storeModel.items(on: .apps, for: .nes).map(\.repo) == ["github.com/gizlet/nes-app"])

        // PortMaster is retired from visible Store filter chips, so selecting it clears to All instead of loading a hidden filter,
        // while legacy portmaster packages remain decoded, listed under All, and keep their PortMaster badge.
        #expect(!StoreGamePlatform.storeFilterCases.contains(.portmaster))
        model.storeModel.selectPlatform(.portmaster, on: .games)
        #expect(model.storeModel.selectedPlatform(on: .games) == nil)
        #expect(model.storeModel.loadingPlatform(on: .games) == nil)
        #expect(model.storeModel.items(on: .games, for: nil).map(\.repo) == ["github.com/gizlet/legacy-game", "github.com/gizlet/port-game", "github.com/gizlet/pm-game"])

        // Type badge shows App for native app, platform name for non-native app, Native Game for native game,
        // Installers for installer subcategory, and PortMaster badge fallback for legacy portmaster packages.
        let l = Localizer(language: .english)
        #expect(l.gizletTypeBadge(kind: "app", category: "app", platform: nil) == "App")
        #expect(l.gizletTypeBadge(kind: "app", category: "app", platform: "native") == "App")
        #expect(l.gizletTypeBadge(kind: "app", category: "app", platform: "native", subcategories: ["installer"]) == "Installers")
        #expect(l.gizletTypeBadge(kind: "app", category: "app", platform: "native", subcategories: ["launcher"]) == "Launchers")
        #expect(l.gizletTypeBadge(kind: "app", category: "app", platform: "port") == "Port")
        #expect(l.gizletTypeBadge(kind: "app", category: "app", platform: "nes") == "NES")
        #expect(l.gizletTypeBadge(kind: "app", category: "game", platform: nil) == "Native Game")
        #expect(l.gizletTypeBadge(kind: "app", category: "game", platform: "port") == "Port")
        #expect(l.gizletTypeBadge(kind: "app", category: "game", platform: "portmaster") == "PortMaster")
        #expect(l.gizletTypeBadge(kind: "service", category: nil, platform: nil) == "Service")
        #expect(l.gizletTypeBadge(kind: "runtime", category: nil, platform: nil) == "Runtime")
        #expect(Localizer(language: .english).gamePlatform(.port) == "Port")
        #expect(Localizer(language: .chinese).gamePlatform(.port) == "移植")
        #expect(Localizer(language: .japanese).gamePlatform(.port) == "移植")
        #expect(Localizer(language: .traditionalChinese).gamePlatform(.port) == "移植")
    }

    @Test func localizesInstallerSubcategoryAndAppPermissionsInAllFourLanguages() throws {
        let expectedInstaller: [(ProfileSettings.Language, String)] = [
            (.english, "Installers"),
            (.chinese, "安装器"),
            (.traditionalChinese, "安裝器"),
            (.japanese, "インストーラー"),
        ]
        let installerSummary = try JSONDecoder().decode(
            StoreSummary.self,
            from: Data("""
                {"repo":"github.com/gizlet/installer-port","id":"io.gizlet.installer-port","name":"Port Installer",
                 "kind":"app","category":"app","platform":"native","tags":["installer"],
                 "permissions":["apps.read","apps.launch","assets.scan","store.install"]}
                """.utf8)
        )
        #expect(installerSummary.isInstaller)
        #expect(installerSummary.declaredPermissions == ["apps.read", "apps.launch", "assets.scan", "store.install"])

        for (language, expectedLabel) in expectedInstaller {
            let l = Localizer(language: language)
            #expect(l.subcategory("installer") == expectedLabel)
            #expect(l.subcategory("INSTALLER") == expectedLabel)
            #expect(installerSummary.kindLabel(l) == expectedLabel)
            #expect(l.gizletTypeBadge(kind: "app", category: "app", platform: "native", subcategories: ["installer"]) == expectedLabel)

            // Every known Gizlet OS permission (especially assets.scan and store.install) has a localized label & description.
            for perm in StoreAppPermission.allCases {
                let label = l.appPermission(perm)
                #expect(!label.isEmpty && label != perm.rawValue, "\(language) missing label for \(perm.rawValue)")
                let desc = l.appPermissionDescription(perm)
                #expect(desc?.isEmpty == false, "\(language) missing description for \(perm.rawValue)")
            }
            #expect(l.appPermission("assets.scan") != "assets.scan")
            #expect(l.appPermission("store.install") != "store.install")
            #expect(l.appPermission("future.unknown") == "future.unknown")
            #expect(l.appPermissionDescription("future.unknown") == nil)
        }

        // Desktop Discover omits installer gizlets and keeps only Games and Apps shelves (no Installers shelf).
        let game = try JSONDecoder().decode(
            StoreSummary.self,
            from: Data(#"{"repo":"github.com/gizlet/g1","id":"io.gizlet.g1","name":"G1","kind":"app","category":"game"}"#.utf8)
        )
        let app = try JSONDecoder().decode(
            StoreSummary.self,
            from: Data(#"{"repo":"github.com/gizlet/a1","id":"io.gizlet.a1","name":"A1","kind":"app","category":"app"}"#.utf8)
        )
        let discover = StoreModel.makeDiscover(
            hero: [installerSummary, game],
            featured: [installerSummary, game, app],
            games: [game],
            apps: [installerSummary, app]
        )
        #expect(discover.hero.map(\.repo) == ["github.com/gizlet/g1"])
        #expect(discover.sections.map(\.id) == ["games", "apps"])
        #expect(discover.sections.flatMap(\.gizlets).map(\.repo) == ["github.com/gizlet/g1", "github.com/gizlet/a1"])
    }

    @Test func discoverFallsBackWhenTheSiteIgnoresHeroFiltering() async throws {
        let host = "\(UUID().uuidString.lowercased()).test"
        let session = PublishSiteProtocol.serve(host) { _ in
            (200, """
                {"gizlets":[
                  {"repo":"github.com/dev/first","id":"dev.first","name":"First","hero":false,"awesome":true},
                  {"repo":"github.com/dev/second","id":"dev.second","name":"Second"},
                  {"repo":"github.com/dev/third","id":"dev.third","name":"Third"},
                  {"repo":"github.com/dev/fourth","id":"dev.fourth","name":"Fourth"}
                ]}
                """)
        }
        let client = StoreClient(api: URL(string: "https://\(host)/api")!, session: session)
        let heroes = try await client.discoverHeroes()
        let top = try await client.browse()
        let discover = StoreModel.makeDiscover(hero: heroes, featured: top, games: [], apps: [])
        #expect(heroes.isEmpty)
        #expect(discover.hero.map(\.name) == ["First", "Second", "Third"])
    }

    @Test func makeDiscoverUsesTopThreeAndOmitsStaffPicks() throws {
        func summary(_ repo: String, id: String, category: String) throws -> StoreSummary {
            try JSONDecoder().decode(
                StoreSummary.self,
                from: Data(#"{"repo":"\#(repo)","id":"\#(id)","name":"\#(id)","kind":"app","category":"\#(category)"}"#.utf8)
            )
        }
        let top = [
            try summary("github.com/gizlet/one", id: "io.gizlet.one", category: "game"),
            try summary("github.com/gizlet/two", id: "io.gizlet.two", category: "app"),
            try summary("github.com/gizlet/three", id: "io.gizlet.three", category: "game"),
            try summary("github.com/gizlet/four", id: "io.gizlet.four", category: "app"),
        ]
        let games = [
            try summary("github.com/gizlet/one", id: "io.gizlet.one", category: "game"),
            try summary("github.com/gizlet/three", id: "io.gizlet.three", category: "game"),
        ]
        let apps = [
            try summary("github.com/gizlet/ONE", id: "io.gizlet.one", category: "app"),
            try summary("github.com/gizlet/two", id: "io.gizlet.two", category: "app"),
            try summary("github.com/gizlet/four", id: "io.gizlet.four", category: "app"),
        ]

        // Explicit hero items keep every curated slide (no 3-item cap) and deduplicate case-insensitively.
        let explicitHero = [
            try summary("github.com/gizlet/h1", id: "io.gizlet.h1", category: "game"),
            try summary("github.com/gizlet/h2", id: "io.gizlet.h2", category: "app"),
            try summary("github.com/gizlet/h3", id: "io.gizlet.h3", category: "game"),
            try summary("github.com/gizlet/h4", id: "io.gizlet.h4", category: "app"),
            try summary("github.com/gizlet/H2", id: "io.gizlet.h2", category: "app"),
        ]
        let curated = StoreModel.makeDiscover(hero: explicitHero, featured: top, games: games, apps: apps)
        #expect(curated.hero.map(\.repo) == ["github.com/gizlet/h1", "github.com/gizlet/h2", "github.com/gizlet/h3", "github.com/gizlet/h4"])

        // When explicit hero is empty, Discover falls back to top 3 deduplicated items from featured (or games + apps).
        let discover = StoreModel.makeDiscover(featured: top, games: games, apps: apps)
        #expect(discover.hero.map(\.repo) == ["github.com/gizlet/one", "github.com/gizlet/two", "github.com/gizlet/three"])
        #expect(discover.sections.map(\.id) == ["games", "apps"])
        #expect(discover.sections[0].gizlets.map(\.repo) == ["github.com/gizlet/one", "github.com/gizlet/three"])
        #expect(discover.sections[1].gizlets.map(\.repo) == ["github.com/gizlet/ONE", "github.com/gizlet/two", "github.com/gizlet/four"])

        // When both hero and top browse are empty, hero falls back to the top 3 deduplicated items from games + apps.
        let fallback = StoreModel.makeDiscover(featured: [], games: games, apps: apps)
        #expect(fallback.hero.map(\.repo) == ["github.com/gizlet/one", "github.com/gizlet/three", "github.com/gizlet/two"])
        #expect(fallback.sections.map(\.id) == ["games", "apps"])
    }

    @Test func promoteMessageIncludesSingleVersionAssetGcNoticeInAllFourLocales() throws {
        let withAssetsJSON = """
            {"kind": "hosted", "can_manage": true, "repo": "gizlet.io/idy/sky", "owner": "idy", "slug": "sky",
             "id": "io.gizlet.sky", "name": "Sky", "version": "0.1.0", "next_build": 5, "stable_tag": "v0.1.0",
             "latest_art": [],
             "latest_reusable_assets": [{"name": "common", "mount": "assets", "file": "io.gizlet.sky-assets-common.gzla", "size": 1024, "sha256": "\(String(repeating: "a", count: 64))"}],
             "builds": [
               {"build": 4, "tag": "v0.1.0-dev.4", "version": "0.1.0-dev.4", "channel": "dev", "status": "ready", "role": "latest",
                "is_stable": false, "is_previous_stable": false, "promotable": true, "platforms": ["macos"], "has_assets": true}
             ]}
            """
        let singleJSON = """
            {"kind": "hosted", "can_manage": true, "repo": "gizlet.io/idy/plain", "owner": "idy", "slug": "plain",
             "id": "io.gizlet.plain", "name": "Plain", "version": "0.1.0", "next_build": 2, "stable_tag": "v0.1.0",
             "latest_art": [], "builds": [
               {"build": 1, "tag": "v0.1.0-dev.1", "version": "0.1.0-dev.1", "channel": "dev", "status": "ready", "role": "latest",
                "is_stable": false, "is_previous_stable": false, "promotable": true, "platforms": ["macos"], "has_assets": false}
             ]}
            """
        let splitState = try JSONDecoder().decode(HostedState.self, from: Data(withAssetsJSON.utf8))
        let plainState = try JSONDecoder().decode(HostedState.self, from: Data(singleJSON.utf8))
        let splitBuild = try #require(splitState.builds.first)
        let plainBuild = try #require(plainState.builds.first)

        for (language, needle) in [
            (ProfileSettings.Language.english, "reclaimed immediately"),
            (.chinese, "立即回收"),
            (.japanese, "即座に回収"),
            (.traditionalChinese, "立即回收"),
        ] {
            let l = Localizer(language: language)
            let splitMsg = l.promoteMessage(for: splitBuild, in: splitState)
            #expect(splitMsg.contains(needle), "\(language): \(splitMsg)")
            #expect(splitMsg.contains(".gzla"), "\(language): \(splitMsg)")
            let plainMsg = l.promoteMessage(for: plainBuild, in: plainState)
            #expect(!plainMsg.contains(".gzla"), "\(language): \(plainMsg)")
            // Also verify "assets" platform label is localized across all 4 languages.
            #expect(!l.platform("assets").isEmpty && l.platform("assets") != "assets")
        }
    }
}

/// A package with `manifest.json`, one entry and its `CHECKSUMS`, stored, as a `.gzl` build writes one.
func uiTestPackage(manifest: String) -> Data {
    let files: [(String, Data)] = [("manifest.json", Data(manifest.utf8)), ("bin/snail", Data("#!/bin/sh\n".utf8))]
    let sums = files.map { "\(GizletCore.sha256(of: $0.1))  \($0.0)\n" }.joined()
    let all = files + [("CHECKSUMS", Data(sums.utf8))]
    var out = Data()
    var directory = Data()
    func u16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]) }
    func u32(_ value: UInt32, _ data: inout Data) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(value >> UInt32(shift) & 0xFF)) } }
    for (name, body) in all {
        let nameData = Data(name.utf8)
        let crc = crc32(body)
        let offset = UInt32(out.count)
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x800, &out); u16(0, &out); u16(0, &out); u16(0, &out)
        u32(crc, &out); u32(UInt32(body.count), &out); u32(UInt32(body.count), &out)
        u16(nameData.count, &out); u16(0, &out); out.append(nameData); out.append(body)
        u32(0x0201_4B50, &directory); u16(0x31E, &directory); u16(20, &directory); u16(0x800, &directory); u16(0, &directory)
        u16(0, &directory); u16(0, &directory); u32(crc, &directory); u32(UInt32(body.count), &directory); u32(UInt32(body.count), &directory)
        u16(nameData.count, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory)
        u32(UInt32(0o100644) << 16, &directory); u32(offset, &directory); directory.append(nameData)
    }
    let directoryOffset = UInt32(out.count)
    out.append(directory)
    u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(all.count, &out); u16(all.count, &out)
    u32(UInt32(directory.count), &out); u32(directoryOffset, &out); u16(0, &out)
    return out
}

/// CRC-32 (IEEE), as zip entries carry it.
func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
    }
    return ~crc
}
