import Foundation
@testable import GizletCore
import Testing

func publishClient(_ host: String, token: String? = "t0ken", _ handler: @escaping RouteProtocol.Handler) -> PublishClient {
    PublishClient(api: URL(string: "https://\(host)/api")!, token: token, session: RouteProtocol.session(host: host, handler))
}

let snail = StoreRepo("gizlet.io/idy/rocket-snail")!
let ghSnail = StoreRepo("github.com/idy/rocket-snail")!

let stateJSON = """
    {"kind": "hosted", "can_manage": true, "repo": "gizlet.io/idy/rocket-snail", "owner": "idy", "slug": "rocket-snail", "id": "io.gizlet.rocket-snail", "name": "Rocket Snail",
     "repository_id": 1000000000042, "version": "0.2.0", "next_build": 11, "stable_tag": "v0.1.0", "previous_stable_tag": "v0.0.9", "stable": "v0.1.0", "dev": "v0.2.0-dev.10",
     "github": {"repo": "github.com/idy/rocket-snail", "repository_id": 812345678, "private": false, "bound_by": "idy", "bound_at": "2026-12-07T10:00:00Z"},
     "short_link": "k3x9", "share_url": "https://gizlet.io/idy/rocket-snail", "visibility": "published", "visibility_reason": "awaiting editorial approval",
     "latest_art": [{"path": "store/icon.png", "url": "https://gizlet.io/assets/x/icon.png", "sha256": "aaaa", "size": 4}],
     "builds": [
       {"build": 10, "tag": "v0.2.0-dev.10", "version": "0.2.0-dev.10", "channel": "dev", "status": "ready", "role": "latest", "is_stable": false, "is_previous_stable": false, "promotable": true,
        "source": {"kind": "github-actions", "commit": "3f9c2e1d"}, "platforms": ["gizlet-os", "windows", "macos", "web"], "error": null, "created_at": "2026-12-07T10:02:00Z"},
       {"build": 9, "tag": "v0.2.0-dev.9", "version": "0.2.0-dev.9", "channel": "dev", "status": "failed", "role": "failed", "is_stable": false, "is_previous_stable": false, "promotable": false,
        "source": {"kind": "macos"}, "platforms": ["gizlet-os"], "error": "entry bin/rocket-snail.exe is not a Windows executable", "created_at": "2026-12-07T09:00:00Z"},
       {"build": 7, "tag": "v0.1.0", "version": "0.1.0", "channel": "stable", "status": "ready", "role": "stable", "is_stable": true, "is_previous_stable": false, "promotable": false,
        "source": {"kind": "web"}, "platforms": ["gizlet-os", "windows", "macos", "web"], "error": null, "created_at": "2026-12-01T09:00:00Z"}
     ]}
    """

@Suite struct DeviceFlowTests {
    let code = DeviceCode(deviceCode: "dev-code", userCode: "WDJB-MJHT", verificationURI: URL(string: "https://gizlet.io/device")!,
                          verificationURIComplete: URL(string: "https://gizlet.io/device?user_code=WDJB-MJHT")!, expiresIn: 600, interval: 5)

    final class Clock: @unchecked Sendable {
        let lock = NSLock()
        var now = Date(timeIntervalSince1970: 1_000_000)
        var slept: [TimeInterval] = []

        func sleep(_ seconds: TimeInterval) {
            lock.withLock {
                slept.append(seconds)
                now = now.addingTimeInterval(seconds)
            }
        }

        func date() -> Date { lock.withLock { now } }
    }

    @Test func asksForACodeAsTheDesktopClient() async throws {
        let host = testHost()
        let client = publishClient(host, token: nil) { request in
            #expect(request.method == "POST" && request.path == "/api/v1/auth/device/code")
            #expect(request.json["client_id"] as? String == "gizlet-desktop")
            return .json(200, #"{"device_code": "d", "user_code": "WDJB-MJHT", "verification_uri": "https://gizlet.io/device", "verification_uri_complete": "https://gizlet.io/device?user_code=WDJB-MJHT", "expires_in": 600, "interval": 5}"#)
        }
        let answer = try await client.deviceCode()
        #expect(answer.userCode == "WDJB-MJHT")
        #expect(answer.browserURL.absoluteString == "https://gizlet.io/device?user_code=WDJB-MJHT")
        #expect(RouteProtocol.requests(to: host).first?.headers["X-Gizlet-Client"] == "macos")
    }

    @Test func pollsUntilAllowedAndSlowsDownWhenAsked() async throws {
        let host = testHost()
        let answers = Answers([.json(400, #"{"error": "authorization_pending"}"#), .json(400, #"{"error": "slow_down"}"#),
                               .json(400, #"{"error": {"code": "authorization_pending", "message": "wait"}}"#),
                               .json(200, #"{"access_token": "tok-123", "token_type": "Bearer"}"#)])
        let client = publishClient(host, token: nil) { request in
            #expect(request.path == "/api/v1/auth/device/token")
            #expect(request.json["grant_type"] as? String == "urn:ietf:params:oauth:grant-type:device_code")
            #expect(request.json["device_code"] as? String == "dev-code")
            #expect(request.json["client_id"] as? String == "gizlet-desktop")
            return answers.next()
        }
        let clock = Clock()
        let token = try await DeviceFlow.waitForToken(code, client: client, sleep: { clock.sleep($0) }, now: { clock.date() })
        #expect(token == "tok-123")
        #expect(clock.slept == [5, 5, 10, 10])
    }

    @Test func keepsPollingThroughADroppedConnection() async throws {
        let host = testHost()
        let calls = Counter()
        let client = publishClient(host, token: nil) { _ in
            if calls.next() == 1 { throw URLError(.networkConnectionLost) }
            return .json(200, #"{"access_token": "tok"}"#)
        }
        let clock = Clock()
        #expect(try await DeviceFlow.waitForToken(code, client: client, sleep: { clock.sleep($0) }, now: { clock.date() }) == "tok")
    }

    @Test func stopsWhenDeniedOrExpired() async throws {
        for code in ["access_denied", "expired_token"] {
            let client = publishClient(testHost(), token: nil) { _ in .json(400, #"{"error": "\#(code)", "error_description": "no"}"#) }
            let clock = Clock()
            await #expect(throws: PublishAPIError(status: 400, code: code, message: "no")) {
                try await DeviceFlow.waitForToken(self.code, client: client, sleep: { clock.sleep($0) }, now: { clock.date() })
            }
        }
        // The code's own expiry ends it even while the server keeps saying "pending".
        let short = DeviceCode(deviceCode: "d", userCode: "U", verificationURI: URL(string: "https://gizlet.io/device")!, expiresIn: 12, interval: 5)
        let client = publishClient(testHost(), token: nil) { _ in .json(400, #"{"error": "authorization_pending"}"#) }
        let clock = Clock()
        await #expect(throws: PublishAPIError.self) {
            try await DeviceFlow.waitForToken(short, client: client, sleep: { clock.sleep($0) }, now: { clock.date() })
        }
        #expect(clock.slept == [5, 5, 5])
    }

    @Test func memoryTokensNeverTouchTheKeychain() throws {
        let store = MemoryTokenStore()
        #expect(store.read() == nil)
        try store.write("abc")
        #expect(store.read() == "abc")
        store.delete()
        #expect(store.read() == nil)
    }
}

@Suite struct PublishClientTests {
    @Test func readsTheAccount() async throws {
        let host = testHost()
        let client = publishClient(host) { request in
            #expect(request.method == "GET" && request.path == "/api/v1/me")
            #expect(request.headers["Authorization"] == "Bearer t0ken")
            #expect(request.headers["X-Gizlet-Client"] == "macos")
            return .json(200, #"{"user": {"id": "u1", "name": "Idy", "handle": "idy", "image": "https://avatars.example/idy.png", "email": "x@y"}}"#)
        }
        let account = try await client.me()
        #expect(account == GizletAccount(id: "u1", name: "Idy", handle: "idy", image: URL(string: "https://avatars.example/idy.png")))
        #expect(account.displayName == "Idy")
        #expect(GizletAccount(name: " ", handle: "idy").displayName == "idy")
    }

    @Test func inspectsAGizletToml() async throws {
        let host = testHost()
        let client = publishClient(host, token: nil) { request in
            #expect(request.method == "POST" && request.path == "/api/v1/hosted/inspect")
            #expect(request.json["gizlet_toml"] as? String == "id = \"io.gizlet.rocket-snail\"\n")
            #expect(request.headers["Authorization"] == nil)
            return .json(200, """
                {"id": "io.gizlet.rocket-snail", "name": "Rocket Snail", "version": "0.1.0", "kind": "app", "hosted": "gizlet.io/idy/rocket-snail",
                 "files": ["store/icon.png", "store/cover.jpg"],
                 "packages": [{"target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "bin/rocket-snail", "platform": "gizlet-os"},
                              {"target": "x86_64-pc-windows-msvc", "tier": "full", "entry": "rocket-snail.wasm", "platform": "windows"}]}
                """)
        }
        let inspect = try await client.inspect("id = \"io.gizlet.rocket-snail\"\n")
        #expect(inspect.appID == "io.gizlet.rocket-snail" && inspect.hosted == "gizlet.io/idy/rocket-snail")
        #expect(inspect.files == ["store/icon.png", "store/cover.jpg"])
        #expect(inspect.packages.map(\.platform) == ["gizlet-os", "windows"])
    }

    @Test func listsManagedAndCreatesHostedGizlets() async throws {
        let host = testHost()
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me/gizlets"):
                return .json(200, """
                    {"gizlets": [
                      {"repo": "gizlet.io/idy/rocket-snail", "owner": "idy", "slug": "rocket-snail", "id": "io.gizlet.rocket-snail",
                       "name": "Rocket Snail", "icon_url": "https://gizlet.io/assets/x/icon.png", "version": "0.2.0", "next_build": 11,
                       "stable": "v0.1.0", "dev": "v0.2.0-dev.10", "github": "github.com/idy/rocket-snail", "share_url": "https://gizlet.io/idy/rocket-snail",
                       "hosted": true, "can_manage": true},
                      {"repo": "github.com/idy/gh-game", "owner": "idy", "slug": "gh-game", "id": "io.gizlet.gh-game",
                       "name": "GH Game", "stable": "v1.0.0", "hosted": false, "can_manage": true},
                      {"repo": "github.com/other/readonly", "owner": "other", "slug": "readonly", "id": "io.gizlet.ro",
                       "name": "RO", "hosted": false, "can_manage": false}
                    ]}
                    """)
            case ("GET", "/api/v1/hosted"):
                return .json(200, """
                    {"gizlets": [{"repo": "gizlet.io/idy/rocket-snail", "owner": "idy", "slug": "rocket-snail", "id": "io.gizlet.rocket-snail",
                      "name": "Rocket Snail", "icon_url": "https://gizlet.io/assets/x/icon.png", "version": "0.2.0", "next_build": 11,
                      "stable": "v0.1.0", "dev": "v0.2.0-dev.10", "github": "github.com/idy/rocket-snail", "share_url": "https://gizlet.io/idy/rocket-snail"}]}
                    """)
            case ("POST", "/api/v1/hosted"):
                #expect(request.json["slug"] as? String == "rocket-snail")
                #expect(request.json["id"] as? String == "io.gizlet.rocket-snail")
                #expect(request.json["name"] as? String == "Rocket Snail")
                #expect(request.json["version"] as? String == "0.1.0")
                return .json(201, stateJSON)
            default:
                return .error(404, "not_found")
            }
        }
        let managed = try await client.managedGizlets()
        #expect(managed.map(\.repo) == ["gizlet.io/idy/rocket-snail", "github.com/idy/gh-game"])
        #expect(managed[0].isHosted && !managed[1].isHosted)
        let gizlets = try await client.hostedGizlets()
        #expect(gizlets.map(\.repo) == ["gizlet.io/idy/rocket-snail"])
        #expect(gizlets[0].appID == "io.gizlet.rocket-snail" && gizlets[0].nextBuild == 11 && gizlets[0].github == "github.com/idy/rocket-snail")
        let created = try await client.create(.init(slug: "rocket-snail", id: "io.gizlet.rocket-snail", name: "Rocket Snail", version: "0.1.0"))
        #expect(created.repo == "gizlet.io/idy/rocket-snail")

        // Fallback to /v1/hosted when /v1/me/gizlets returns 404.
        let legacyClient = publishClient(testHost()) { request in
            switch request.path {
            case "/api/v1/me/gizlets": return .error(404, "not_found")
            case "/api/v1/hosted": return .json(200, #"{"gizlets": [{"repo": "gizlet.io/idy/rocket-snail", "owner": "idy", "slug": "rocket-snail", "id": "io.gizlet.rocket-snail", "name": "Rocket Snail"}]}"#)
            default: return .error(404, "not_found")
            }
        }
        #expect(try await legacyClient.managedGizlets().map(\.repo) == ["gizlet.io/idy/rocket-snail"])
    }

    @Test func readsTheConsoleStateForHostedAndGitHub() async throws {
        let host = testHost()
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                return .json(200, stateJSON)
            case ("GET", "/api/v1/gizlets/github.com/idy/rocket-snail/manage"):
                return .json(200, """
                    {"kind": "github", "can_manage": true, "repo": "github.com/idy/rocket-snail", "id": "io.gizlet.rocket-snail", "name": "Rocket Snail",
                     "next_build": 3, "stable_tag": "v1.0.0", "previous_stable_tag": null, "latest_art": [],
                     "builds": [
                       {"build": null, "tag": "v1.0.0", "version": "1.0.0", "channel": "stable", "status": "ready", "role": "stable", "is_stable": true, "promotable": false,
                        "source": {"kind": "github"}, "platforms": ["gizlet-os"]}
                     ]}
                    """)
            default:
                return .error(404, "not_found")
            }
        }
        let state = try await client.state(snail)
        #expect(state.isHosted && state.canManage && state.version == "0.2.0" && state.nextBuild == 11 && state.shortLink == "k3x9")
        #expect(state.stableTag == "v0.1.0" && state.previousStableTag == "v0.0.9")
        #expect(state.reusableArtPaths == ["store/icon.png"])
        #expect(state.github?.shortName == "idy/rocket-snail" && state.github?.boundBy == "idy" && state.github?.boundDate != nil)
        #expect(state.devBuilds.map(\.build) == [10, 9])
        #expect(state.stableBuilds.map(\.tag) == ["v0.1.0"])
        #expect(state.latestDev?.build == 10)
        #expect(state.builds[1].isFailed && state.builds[1].error == "entry bin/rocket-snail.exe is not a Windows executable")
        #expect(state.builds[0].source == .init(kind: "github-actions", commit: "3f9c2e1d"))
        #expect(state.builds[0].baseVersion == "0.2.0")

        let ghState = try await client.state(ghSnail)
        #expect(!ghState.isHosted && ghState.canManage && ghState.nextBuild == 3 && ghState.stableTag == "v1.0.0")
        #expect(ghState.builds.first?.build == nil && ghState.builds.first?.source?.kind == "github")
    }

    @Test func opensRegistersUploadsAndSubmitsABuild() async throws {
        let host = testHost()
        let sha = String(repeating: "a", count: 64)
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds"):
                #expect(request.headers["Authorization"] == "Bearer t0ken")
                #expect(request.json["gizlet_toml"] as? String == "toml")
                let art = try #require(request.json["art"] as? [[String: Any]])
                #expect(art.count == 2)
                #expect(art[0]["path"] as? String == "store/icon.png" && art[0]["size"] as? Int == 3)
                #expect(art[1]["path"] as? String == "store/cover.jpg" && art[1]["reuse"] as? Bool == true)
                return .json(201, #"{"build": 9, "version": "0.2.0-dev.9", "tag": "v0.2.0-dev.9", "status": "reserved", "part_size": 4, "upload_token": "gzu_secret", "missing_art": [], "expires_at": "2026-12-08T09:30:00Z"}"#)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/9/packages"):
                #expect(request.headers["Authorization"] == "Bearer gzu_secret")
                let packages = try #require(request.json["packages"] as? [[String: Any]])
                #expect(packages.first?["target"] as? String == "aarch64-unknown-linux-gnu" && packages.first?["tier"] as? String == "lite")
                return .json(200, #"{"build": 9, "status": "uploading", "part_size": 4, "missing": [{"sha256": "\#(sha)", "size": 6, "parts": 2}]}"#)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/9/blobs/\(sha)/1"):
                #expect(request.headers["Authorization"] == "Bearer gzu_secret")
                #expect(request.headers["Content-Type"] == "application/octet-stream")
                #expect(request.headers["Content-Length"] == "4")
                return RouteProtocol.Answer(status: 204)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/9/blobs/\(sha)/2"):
                #expect(request.headers["Authorization"] == "Bearer gzu_secret")
                return .json(201, #"{"sha256": "\#(sha)", "size": 6}"#)
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/9/submit"):
                #expect(request.headers["Authorization"] == "Bearer gzu_secret")
                return .json(202, #"{"build": 9, "tag": "v0.2.0-dev.9", "version": "0.2.0-dev.9", "status": "checking", "status_url": "https://gizlet.io/api/v1/gizlets/gizlet.io/idy/rocket-snail/releases/v0.2.0-dev.9", "share_url": "https://gizlet.io/idy/rocket-snail"}"#)
            default:
                return .error(404, "not_found")
            }
        }
        let opened = try await client.openBuild(snail, gizletToml: "toml", art: [.file(path: "store/icon.png", size: 3, sha256: "b"), .reuse(path: "store/cover.jpg")])
        #expect(opened.build == 9 && opened.partSize == 4 && opened.uploadToken == "gzu_secret")
        let registered = try await client.registerPackages(snail, build: 9, packages: [BuildPackage(target: "aarch64-unknown-linux-gnu", tier: "lite", size: 6, sha256: sha)], uploadToken: opened.uploadToken)
        #expect(registered.missing.first?.parts == 2)
        #expect(try await client.uploadPart(snail, build: 9, sha256: sha, part: 1, data: Data("1234".utf8), uploadToken: opened.uploadToken) == .stored)
        #expect(try await client.uploadPart(snail, build: 9, sha256: sha, part: 2, data: Data("56".utf8), uploadToken: opened.uploadToken) == .whole)
        let submitted = try await client.submit(snail, build: 9, uploadToken: opened.uploadToken)
        #expect(submitted.status == "checking" && submitted.tag == "v0.2.0-dev.9")
        let partRequests = RouteProtocol.requests(to: host).filter { $0.method == "PUT" && $0.path.contains("/blobs/") }
        #expect(partRequests.map(\.body) == [Data("1234".utf8), Data("56".utf8)])
    }

    @Test func setsStableSynchronouslyAndBindsRepositories() async throws {
        let host = testHost()
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/stable"):
                #expect(request.json["tag"] as? String == "v0.2.0-dev.9")
                return .json(200, #"{"stable": "v0.2.0-dev.9", "previous_stable": "v0.1.0", "version": "0.2.0-dev.9", "status": "ready"}"#)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/github"):
                #expect(request.json["repo"] as? String == "idy/rocket-snail")
                return .json(200, #"{"repo": "github.com/idy/rocket-snail", "repository_id": 812345678, "private": true, "bound_by": "idy", "bound_at": "2026-12-07T10:00:00Z"}"#)
            case ("DELETE", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/github"):
                return RouteProtocol.Answer(status: 204)
            case ("GET", "/api/v1/me/github/repos"):
                #expect(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "q", value: "snail")])
                return .json(200, """
                    {"linked": true, "login": "idy", "repos": [
                      {"repo": "idy/rocket-snail", "permission": "admin", "private": false, "bindable": true, "reason": null, "bound_to": null},
                      {"repo": "snail-club/levels", "permission": "admin", "private": true, "bindable": false, "reason": "app_not_installed", "bound_to": null},
                      {"repo": "maya/race", "permission": "admin", "private": false, "bindable": false, "reason": "taken", "bound_to": "gizlet.io/maya/snail-race"}]}
                    """)
            case ("DELETE", "/api/v1/gizlets/gizlet.io/idy/rocket-snail"):
                #expect(request.json["confirm"] as? String == "rocket-snail")
                return RouteProtocol.Answer(status: 204)
            default:
                return .error(404, "not_found")
            }
        }
        let stable = try await client.setStable(snail, tag: "v0.2.0-dev.9")
        #expect(stable == StableRelease(stable: "v0.2.0-dev.9", previousStable: "v0.1.0", version: "0.2.0-dev.9", status: "ready"))
        let bound = try await client.bindGitHub(snail, repo: "idy/rocket-snail")
        #expect(bound.repo == "github.com/idy/rocket-snail" && bound.isPrivate && bound.repositoryID == 812_345_678)
        try await client.unbindGitHub(snail)
        let repos = try await client.githubRepos(matching: " snail ")
        #expect(repos.linked && repos.login == "idy")
        #expect(repos.repos.map(\.bindable) == [true, false, false])
        #expect(repos.repos[1].reason == "app_not_installed" && repos.repos[1].isPrivate)
        #expect(repos.repos[2].boundTo == "gizlet.io/maya/snail-race")
        try await client.delete(snail, confirm: "rocket-snail")
    }

    @Test func readsAnAccountWithoutGitHub() async throws {
        let client = publishClient(testHost()) { _ in .json(200, #"{"linked": false, "repos": []}"#) }
        let repos = try await client.githubRepos()
        #expect(!repos.linked && repos.repos.isEmpty)
    }

    /// Every error the contract names reaches the caller with its status and code.
    @Test func everyErrorKeepsItsCode() async throws {
        let errors: [(Int, String)] = [
            (400, "bad_slug"), (400, "bad_id"), (400, "bad_version"), (403, "unverified"), (409, "exists"), (409, "id_taken"), (409, "too_many_gizlets"),
            (422, "bad_toml"), (422, "id_mismatch"), (422, "hosted_mismatch"), (422, "missing_package"), (422, "extra_package"), (422, "missing_file"),
            (422, "extra_file"), (422, "bad_file"), (429, "too_many_builds"), (403, "scope"), (403, "not_owner"), (403, "not_bound"),
            (400, "bad_part"), (404, "unknown_blob"), (410, "build_expired"), (409, "not_promotable"), (409, "stable_in_progress"),
            (409, "version_not_higher"), (403, "browser_required"), (403, "github_not_linked"), (403, "forbidden"), (404, "not_found"),
            (409, "repo_taken"), (401, "unauthorized"),
        ]
        for (status, code) in errors {
            let client = publishClient(testHost()) { _ in .error(status, code) }
            await #expect(throws: PublishAPIError(status: status, code: code, message: "\(code) happened")) { try await client.state(snail) }
        }
    }

    @Test func errorsCarryTheirExtraFields() async throws {
        let incomplete = publishClient(testHost()) { _ in .error(409, "incomplete", #", "missing": [{"sha256": "aa", "size": 4, "parts": 1}, {"sha256": "bb", "size": 8, "parts": 2}]"#) }
        await #expect(throws: PublishAPIError(status: 409, code: "incomplete", message: "incomplete happened", missing: ["aa", "bb"])) {
            try await incomplete.submit(snail, build: 9)
        }
        let legacyIncomplete = publishClient(testHost()) { _ in .error(409, "incomplete", #", "missing": ["aa", "bb"]"#) }
        await #expect(throws: PublishAPIError(status: 409, code: "incomplete", message: "incomplete happened", missing: ["aa", "bb"])) {
            try await legacyIncomplete.submit(snail, build: 9)
        }
        let app = publishClient(testHost()) { _ in .error(403, "app_not_installed", #", "install_url": "https://github.com/apps/gizlet/installations/new""#) }
        await #expect(throws: PublishAPIError(status: 403, code: "app_not_installed", message: "app_not_installed happened",
                                              installURL: URL(string: "https://github.com/apps/gizlet/installations/new"))) {
            try await app.bindGitHub(snail, repo: "snail-club/levels")
        }
    }

    @Test func errorsWithoutABodyAndOffline() async throws {
        let plain = publishClient(testHost()) { _ in RouteProtocol.Answer(status: 502, body: Data("Bad Gateway".utf8)) }
        do {
            _ = try await plain.me()
            Issue.record("no error")
        } catch let error as PublishAPIError {
            #expect(error.code == "http_502" && error.isTransient)
        }
        let offline = publishClient(testHost()) { _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: PublishAPIError.offline) { try await offline.me() }
        let unreadable = publishClient(testHost()) { _ in .json(200, "[1, 2]") }
        do {
            _ = try await unreadable.me()
            Issue.record("no error")
        } catch let error as PublishAPIError {
            #expect(error.code == "bad_answer" && !error.isTransient)
        }
    }

    @Test func hostedOnlyActionsRejectGitHubAndAllowedSites() async {
        let client = publishClient(testHost()) { _ in .json(200, "{}") }
        await #expect(throws: PublishAPIError.self) { try await client.bindGitHub(ghSnail, repo: "idy/snail") }
        await #expect(throws: PublishAPIError.self) { try await client.unbindGitHub(ghSnail) }
        await #expect(throws: PublishAPIError.self) { try await client.delete(ghSnail, confirm: "rocket-snail") }
        let plain = PublishClient(api: URL(string: "http://\(testHost())/api")!, session: RouteProtocol.session(host: "unused.test") { _ in .json(200, "{}") })
        await #expect(throws: PublishAPIError.self) { try await plain.me() }
    }

    @Test func requestsGoToTheCurrentSite() async throws {
        let mirrors = try #require(SiteMirrorTable.parse("cn: gizlet.cc"))
        let site = GizletSite.resolve(mirrors: mirrors, preferences: SitePreferences(region: "cn"), location: nil, environment: [:])
        let endpoint = "https://gizlet.cc/api/v1/auth/device/code"
        let device = #"{"device_code":"d","user_code":"ABCD-EFGH","verification_uri":"https://gizlet.cc/device","verification_uri_complete":"https://gizlet.cc/device?user_code=ABCD-EFGH","expires_in":600}"#
        let session = StubProtocol.session([endpoint: .init(status: 200, body: Data(device.utf8))])
        let client = PublishClient(site: site, session: session)
        #expect(client.api.absoluteString == "https://gizlet.cc/api")
        let code = try await client.deviceCode()
        #expect(code.browserURL.absoluteString == "https://gizlet.cc/device?user_code=ABCD-EFGH")
        let request = try #require(StubProtocol.requests.last { $0.url?.absoluteString == endpoint })
        #expect(request.value(forHTTPHeaderField: "X-Gizlet-Download-Redirect") == nil)
    }
}

/// A project folder as `scripts/dev.sh package` leaves it.
func makeProject(_ directory: URL, dist: Bool = true) throws -> URL {
    let folder = directory.appendingPathComponent("rocket-snail", isDirectory: true)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("store"), withIntermediateDirectories: true)
    try Data("id = \"io.gizlet.rocket-snail\"\nname = \"Rocket Snail\"\n".utf8).write(to: folder.appendingPathComponent("gizlet.toml"))
    try Data("icon".utf8).write(to: folder.appendingPathComponent("store/icon.png"))
    try Data("cover".utf8).write(to: folder.appendingPathComponent("store/cover.jpg"))
    if dist { try FileManager.default.createDirectory(at: folder.appendingPathComponent("dist"), withIntermediateDirectories: true) }
    return folder
}

func writePackage(_ folder: URL, _ name: String, target: String, tier: String, version: String = "0.1.0", age: TimeInterval) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try makePackage(manifest: manifestJSON(id: "io.gizlet.rocket-snail", version: version, target: target, tier: tier)).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    return url
}

let snailInspect = HostedInspect(appID: "io.gizlet.rocket-snail", name: "Rocket Snail", version: "0.1.0", files: ["store/icon.png", "store/cover.jpg"], packages: [
    .init(target: "aarch64-unknown-linux-gnu", tier: "lite", platform: "gizlet-os"),
    .init(target: "x86_64-pc-windows-msvc", tier: "full", platform: "windows"),
    .init(target: "aarch64-apple-darwin", tier: "full", platform: "macos"),
    .init(target: "wasm32-unknown-emscripten", tier: "full", platform: "web"),
])

@Suite struct ProjectScanTests {
    @Test func takesTheNewestPackageOfEachTargetAndTier() throws {
        let folder = try makeProject(try temporaryDirectory())
        let dist = folder.appendingPathComponent("dist")
        _ = try writePackage(dist, "old-os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", version: "0.0.9", age: 3600)
        let newOS = try writePackage(dist, "new-os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", version: "0.1.0", age: 10)
        _ = try writePackage(dist, "os-full.gzl", target: "aarch64-unknown-linux-gnu", tier: "full", age: 5)
        let windows = try writePackage(dist, "snail.windows.gzl", target: "x86_64-pc-windows-msvc", tier: "full", age: 60)
        let mac = try writePackage(dist, "snail-mac.gzl", target: "aarch64-apple-darwin", tier: "full", age: 60)
        let web = try writePackage(dist, "web.gzl", target: "wasm32-unknown-emscripten", tier: "full", age: 60)
        try Data("not a zip".utf8).write(to: dist.appendingPathComponent("broken.gzl"))
        // Only the packages folder counts: a package at the root is not looked at when dist/ exists.
        _ = try writePackage(folder, "root.gzl", target: "x86_64-pc-windows-msvc", tier: "full", age: 0)

        let found = ProjectScanner.newestPackages(in: dist)
        #expect(found.count == 5)
        #expect(found.first { $0.target == "aarch64-unknown-linux-gnu" && $0.tier == "lite" }?.url.lastPathComponent == newOS.lastPathComponent)

        let toml = try GizletToml.read(in: folder)
        let scan = try ProjectScanner().scan(folder: folder, gizletToml: toml, inspect: snailInspect)
        #expect(scan.isComplete)
        #expect(scan.packageFolder.lastPathComponent == "dist")
        #expect(scan.packages.map(\.url.lastPathComponent) == [newOS, windows, mac, web].map(\.lastPathComponent))
        #expect(scan.packages.map(\.platform) == ["gizlet-os", "windows", "macos", "web"])
        #expect(scan.packages[0].sha256 == sha256(of: try Data(contentsOf: newOS)))
        #expect(scan.files.map(\.path) == ["store/icon.png", "store/cover.jpg"])
        #expect(scan.files[0].sha256 == sha256(of: Data("icon".utf8)) && scan.files[0].size == 4)
        #expect(scan.buildPackages.count == 4 && scan.buildArt.count == 2)
        #expect(scan.totalBytes == scan.packages.reduce(0) { $0 + $1.size } + 9)
        #expect(scan.file(for: scan.packages[1].sha256)?.lastPathComponent == windows.lastPathComponent)
        #expect(scan.platform(for: scan.files[0].sha256) == "files")
    }

    @Test func reportsMissingPackagesAndFiles() throws {
        let folder = try makeProject(try temporaryDirectory())
        let dist = folder.appendingPathComponent("dist")
        _ = try writePackage(dist, "os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", age: 0)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("store/cover.jpg"))
        var inspect = snailInspect
        inspect.files.append("../outside.png")
        // A link out of the project is not followed: a store file is public once uploaded.
        let secret = folder.deletingLastPathComponent().appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: secret)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("linked"), withDestinationURL: folder.deletingLastPathComponent())
        inspect.files.append("linked/secret.txt")
        let scan = try ProjectScanner().scan(folder: folder, gizletToml: "", inspect: inspect)
        #expect(!scan.isComplete)
        #expect(scan.missingPackages.map(\.platform) == ["windows", "macos", "web"])
        #expect(scan.missingFiles == ["store/cover.jpg", "../outside.png", "linked/secret.txt"])

        // A missing local art path present in the previous ready release is reused instead of reported missing.
        let reusedScan = try ProjectScanner().scan(folder: folder, gizletToml: "", inspect: snailInspect, reusableArt: ["store/cover.jpg"])
        #expect(reusedScan.missingFiles.isEmpty)
        #expect(reusedScan.reusedFiles == ["store/cover.jpg"])
        #expect(reusedScan.buildArt.contains(.reuse(path: "store/cover.jpg")))
    }

    @Test func usesTheProjectFolderWithoutDist() throws {
        let folder = try makeProject(try temporaryDirectory(), dist: false)
        _ = try writePackage(folder, "os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", age: 0)
        #expect(ProjectScanner.packageFolder(in: folder) == folder)
        let inspect = HostedInspect(appID: "io.gizlet.rocket-snail", name: "Rocket Snail", packages: [.init(target: "aarch64-unknown-linux-gnu", tier: "lite", platform: "gizlet-os")])
        let scan = try ProjectScanner().scan(folder: folder, gizletToml: "", inspect: inspect)
        #expect(scan.isComplete && scan.packages.count == 1)
    }

    @Test func fingerprintsChangeOnlyWithWhatIsUploaded() throws {
        let folder = try makeProject(try temporaryDirectory())
        let dist = folder.appendingPathComponent("dist")
        let os = try writePackage(dist, "os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", age: 100)
        let inspect = HostedInspect(appID: "io.gizlet.rocket-snail", name: "Rocket Snail", files: ["store/icon.png"],
                                    packages: [.init(target: "aarch64-unknown-linux-gnu", tier: "lite", platform: "gizlet-os")])
        let scanner = ProjectScanner()
        let first = try scanner.scan(folder: folder, gizletToml: "a", inspect: inspect)
        #expect(try scanner.scan(folder: folder, gizletToml: "a", inspect: inspect).fingerprint == first.fingerprint)
        #expect(try scanner.scan(folder: folder, gizletToml: "b", inspect: inspect).fingerprint != first.fingerprint)
        try FileManager.default.removeItem(at: os)
        _ = try writePackage(dist, "os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", version: "0.1.1", age: 0)
        let repacked = try scanner.scan(folder: folder, gizletToml: "a", inspect: inspect)
        #expect(repacked.fingerprint != first.fingerprint)
        #expect(repacked.files == first.files)
    }

    @Test func aFolderWithoutGizletToml() throws {
        let folder = try temporaryDirectory()
        #expect(throws: PublishProjectError.noGizletToml(folder.path)) { try GizletToml.read(in: folder) }
    }

    @Test func readsAndWritesHostedInChineseDirectoryPaths() throws {
        let root = try temporaryDirectory()
        let folder = root.appendingPathComponent("质子项目", isDirectory: true)
            .appendingPathComponent("裂隙猎人", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(throws: PublishProjectError.noGizletToml(folder.path)) { try GizletToml.read(in: folder) }

        let file = folder.appendingPathComponent(GizletToml.fileName)
        let original = "id = \"io.gizlet.rift-hunter\"\nname = \"裂隙猎人\"\n"
        try Data(original.utf8).write(to: file)
        #expect(try GizletToml.read(in: folder) == original)
        try GizletToml.writeHosted("gizlet.io/idy/rift-hunter", in: folder)
        #expect(try GizletToml.read(in: folder) == original + "hosted = \"gizlet.io/idy/rift-hunter\"\n")
    }
}

@Suite struct HostedLineTests {
    let key = "gizlet.io/idy/rocket-snail"

    @Test func goesAfterTheLastTopLevelKey() {
        let text = """
            id = "io.gizlet.rocket-snail"
            name = "Rocket Snail"
            version = "0.2.0"

            # The packages each build has
            [[packages]]
            target = "aarch64-unknown-linux-gnu"

            """
        #expect(GizletToml.settingHosted(key, in: text) == """
            id = "io.gizlet.rocket-snail"
            name = "Rocket Snail"
            version = "0.2.0"
            hosted = "gizlet.io/idy/rocket-snail"

            # The packages each build has
            [[packages]]
            target = "aarch64-unknown-linux-gnu"

            """)
    }

    @Test func skipsValuesOverSeveralLines() {
        let text = """
            id = "x.y"
            tags = [
              "a", # not [a] table
              ["b", "c"],
            ]
            description = \"\"\"
            [not a table]
            still the string \\\"\"\"
            \"\"\"
            about = '''
            [neither]'''
            inline = { a = 1, b = [1, 2] }
            [store]
            icon = "store/icon.png"
            """
        let result = GizletToml.settingHosted(key, in: text).components(separatedBy: "\n")
        let hosted = result.firstIndex(of: "hosted = \"gizlet.io/idy/rocket-snail\"")
        #expect(hosted == result.firstIndex(of: "[store]").map { $0 - 1 })
        #expect(result.filter { $0.hasPrefix("hosted") }.count == 1)
    }

    @Test func replacesAHostedLineThatIsThere() {
        let text = "id = \"x.y\"\nhosted = \"gizlet.io/idy/old\" # moved\nname = \"Y\"\n[store]\nhosted = \"not top level\"\n"
        #expect(GizletToml.settingHosted(key, in: text) == "id = \"x.y\"\nhosted = \"gizlet.io/idy/rocket-snail\"\nname = \"Y\"\n[store]\nhosted = \"not top level\"\n")
        #expect(GizletToml.settingHosted(key, in: "\"hosted\" = 'x'\n") == "hosted = \"gizlet.io/idy/rocket-snail\"\n")
        // `hostedby` is another key.
        #expect(GizletToml.settingHosted(key, in: "hostedby = 1\n") == "hostedby = 1\nhosted = \"gizlet.io/idy/rocket-snail\"\n")
    }

    @Test func worksWithoutTopLevelKeysOrTables() {
        #expect(GizletToml.settingHosted(key, in: "[store]\nicon = \"x\"\n") == "hosted = \"gizlet.io/idy/rocket-snail\"\n[store]\nicon = \"x\"\n")
        #expect(GizletToml.settingHosted(key, in: "id = \"x.y\"") == "id = \"x.y\"\nhosted = \"gizlet.io/idy/rocket-snail\"")
        #expect(GizletToml.settingHosted(key, in: "") == "hosted = \"gizlet.io/idy/rocket-snail\"\n")
    }

    @Test func keepsWindowsLineEndings() {
        #expect(GizletToml.settingHosted(key, in: "id = \"x.y\"\r\n\r\n[store]\r\n") == "id = \"x.y\"\r\nhosted = \"gizlet.io/idy/rocket-snail\"\r\n\r\n[store]\r\n")
    }

    @Test func writesTheProjectFile() throws {
        let folder = try makeProject(try temporaryDirectory())
        try GizletToml.writeHosted(key, in: folder)
        #expect(try GizletToml.read(in: folder) == "id = \"io.gizlet.rocket-snail\"\nname = \"Rocket Snail\"\nhosted = \"gizlet.io/idy/rocket-snail\"\n")
        try GizletToml.writeHosted(key, in: folder)
        #expect(try GizletToml.read(in: folder).components(separatedBy: "hosted").count == 2)
    }
}

@Suite struct PartUploadTests {
    @Test func splitsInPartSize() {
        #expect(PartPlan.count(size: 10, partSize: 4) == 3)
        #expect(PartPlan.count(size: 8, partSize: 4) == 2)
        #expect(PartPlan.count(size: 1, partSize: 64 << 20) == 1)
        #expect(PartPlan.count(size: 0, partSize: 4) == 1)
        #expect(PartPlan.count(size: 600 << 20, partSize: 64 << 20) == 10)
        #expect(PartPlan.range(part: 1, size: 10, partSize: 4) == 0..<4)
        #expect(PartPlan.range(part: 3, size: 10, partSize: 4) == 8..<10)
        #expect(PartPlan.range(part: 2, size: 8, partSize: 4) == 4..<8)
        #expect(PartPlan.range(part: 4, size: 10, partSize: 4).isEmpty)
        #expect(PartPlan.range(part: 0, size: 10, partSize: 4).isEmpty)
    }

    /// A 10-byte package to upload in 4-byte parts, opened as build 9.
    func pending(_ directory: URL, done: [Int] = []) throws -> (PendingUpload, Data) {
        let data = Data("0123456789".utf8)
        let file = directory.appendingPathComponent("p.gzl")
        try data.write(to: file)
        let info = try #require(ProjectScanner.info(file))
        let blob = PendingUpload.Blob(sha256: sha256(of: data), size: 10, parts: 3, file: file.path, platform: "web", modified: info.modified, done: done)
        return (PendingUpload(repo: snail.key, build: 9, tag: "v0.2.0-dev.9", version: "0.2.0-dev.9", partSize: 4, uploadToken: "gzu_tok",
                              expiresAt: "2026-12-08T09:30:00Z", fingerprint: "f", totals: ["web": 10, "files": 5], blobs: [blob]), data)
    }

    final class Saved: @unchecked Sendable {
        let lock = NSLock()
        var uploads: [PendingUpload] = []
        func add(_ upload: PendingUpload) { lock.withLock { uploads.append(upload) } }
    }

    @Test func sendsOnlyThePartsNotSentAndRetriesAFailedOne() async throws {
        let host = testHost()
        let (upload, _) = try pending(try temporaryDirectory(), done: [1])
        let failures = Counter()
        let client = publishClient(host) { request in
            #expect(request.headers["Authorization"] == "Bearer gzu_tok")
            #expect(request.path.contains("/builds/9/blobs/"))
            if request.path.hasSuffix("/2"), failures.next() == 1 { return .error(503, "unavailable") }
            return request.path.hasSuffix("/3") ? .json(201, "{}") : RouteProtocol.Answer(status: 204)
        }
        let saved = Saved()
        let slept = Saved()
        let uploader = BuildUploader(client: client, maxConcurrency: 1, retryDelays: [0.01], sleep: { _ in slept.add(upload) })
        let finished = try await uploader.sendParts(upload, saved: { saved.add($0) })
        #expect(finished.isUploaded)
        #expect(finished.blobs[0].done == [1, 2, 3])
        #expect(saved.uploads.map(\.blobs[0].done) == [[1, 2], [1, 2, 3]])
        #expect(slept.uploads.count == 1)
        let sent = RouteProtocol.requests(to: host)
        #expect(sent.map { $0.url.lastPathComponent } == ["2", "2", "3"])
        #expect(sent.map(\.body) == [Data("4567".utf8), Data("4567".utf8), Data("89".utf8)])
    }

    @Test func keepsWhatWasSentWhenTheConnectionStaysDown() async throws {
        let (upload, _) = try pending(try temporaryDirectory())
        let client = publishClient(testHost()) { request in
            if request.path.hasSuffix("/1") { return RouteProtocol.Answer(status: 204) }
            throw URLError(.notConnectedToInternet)
        }
        let saved = Saved()
        let uploader = BuildUploader(client: client, maxConcurrency: 1, retryDelays: [0, 0], sleep: { _ in })
        await #expect(throws: PublishAPIError.offline) { try await uploader.sendParts(upload, saved: { saved.add($0) }) }
        #expect(saved.uploads.last?.blobs[0].done == [1])
        #expect(saved.uploads.last.map { $0.remainingBytes } == 6)
        #expect(saved.uploads.last?.fractions()["web"] == 0.4)
        #expect(saved.uploads.last?.fractions()["files"] == 1)
    }

    @Test func doesNotRetryWhatCannotWork() async throws {
        let (upload, _) = try pending(try temporaryDirectory())
        let calls = Counter()
        let client = publishClient(testHost()) { _ in _ = calls.next(); return .error(404, "unknown_blob") }
        let uploader = BuildUploader(client: client, maxConcurrency: 1, retryDelays: [0, 0], sleep: { _ in })
        await #expect(throws: PublishAPIError(status: 404, code: "unknown_blob", message: "unknown_blob happened")) { try await uploader.sendParts(upload) }
        #expect(calls.next() == 2)
    }

    @Test func submitsAndSendsAgainWhatTheServerStillMisses() async throws {
        let host = testHost()
        let (upload, data) = try pending(try temporaryDirectory(), done: [1, 2, 3])
        let submits = Counter()
        let sha = sha256(of: data)
        let client = publishClient(host) { request in
            if request.path.hasSuffix("/submit") {
                return submits.next() == 1
                    ? .error(409, "incomplete", #", "missing": [{"sha256": "\#(sha)", "size": 10, "parts": 3}]"#)
                    : .json(202, #"{"build": 9, "tag": "v0.2.0-dev.9", "status": "checking"}"#)
            }
            return RouteProtocol.Answer(status: request.path.hasSuffix("/3") ? 201 : 204)
        }
        let (finished, submitted) = try await BuildUploader(client: client, maxConcurrency: 1, sleep: { _ in }).finish(upload)
        #expect(submitted.status == "checking")
        #expect(finished.submitted)
        #expect(RouteProtocol.requests(to: host).map { $0.url.lastPathComponent } == ["submit", "1", "2", "3", "submit"])
    }

    @Test func uploadsPatchedZipConcurrentlyWithThreeWorkers() async throws {
        let folder = try makeProject(try temporaryDirectory())
        let dist = folder.appendingPathComponent("dist")
        let pkgURL = try writePackage(dist, "os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", version: "0.1.0", age: 0)
        let inspect = HostedInspect(appID: "io.gizlet.rocket-snail", name: "Rocket Snail", files: ["store/icon.png"],
                                    packages: [.init(target: "aarch64-unknown-linux-gnu", tier: "lite", platform: "gizlet-os")])
        let scan = try ProjectScanner().scan(folder: folder, gizletToml: "t", inspect: inspect)
        let patched = try PatchedZip.open(url: pkgURL, targetVersion: "0.1.0-dev.4")
        let partSize: UInt64 = max(1, (patched.size + 4) / 5)
        let partCount = PartPlan.count(size: patched.size, partSize: partSize)
        let opened = OpenedBuild(build: 4, version: "0.1.0-dev.4", tag: "v0.1.0-dev.4", partSize: partSize, uploadToken: "gzu_par")
        let registered = RegisteredPackages(partSize: partSize, missing: [.init(sha256: patched.sha256, size: patched.size, parts: partCount)])
        let upload = try PendingUpload(opened: opened, registered: registered, repo: snail.key, scan: scan,
                                       patchedPackages: [(package: scan.packages[0], patched: patched)])

        let host = testHost()
        let lock = NSLock()
        var received: [Int: Data] = [:]
        let client = publishClient(host) { request in
            #expect(request.headers["Authorization"] == "Bearer gzu_par")
            if request.method == "PUT", let part = Int(request.url.lastPathComponent) {
                lock.withLock { received[part] = request.body }
                return part == partCount ? .json(201, "{}") : RouteProtocol.Answer(status: 204)
            }
            if request.path.hasSuffix("/submit") {
                return .json(202, #"{"build": 4, "tag": "v0.1.0-dev.4", "status": "checking"}"#)
            }
            return .error(404, "not_found")
        }
        let uploader = BuildUploader(client: client, maxConcurrency: 3, sleep: { _ in })
        let (done, submitted) = try await uploader.finish(upload, preloadedZips: [patched.sha256: patched])
        #expect(done.isUploaded && done.submitted && submitted.tag == "v0.1.0-dev.4")

        var reassembled = Data()
        for p in 1...partCount { reassembled.append(try #require(received[p])) }
        #expect(sha256(of: reassembled) == patched.sha256)
        let outURL = try write(reassembled, to: folder, name: "reassembled.gzl")
        let archive = try ZipArchive(url: outURL)
        let manifest = try JSONDecoder().decode(Manifest.self, from: archive.read(#require(archive.entry(named: "manifest.json")), limit: 1 << 20))
        #expect(manifest.version == "0.1.0-dev.4")
    }

    @Test func refusesAFileChangedSinceTheScan() async throws {
        let directory = try temporaryDirectory()
        let (upload, _) = try pending(directory)
        try Data("0123456789".utf8).write(to: directory.appendingPathComponent("p.gzl"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: directory.appendingPathComponent("p.gzl").path)
        let client = publishClient(testHost()) { _ in RouteProtocol.Answer(status: 204) }
        await #expect(throws: PublishProjectError.fileChanged("p.gzl")) { try await BuildUploader(client: client).sendParts(upload) }
    }

    @Test func opensFromAScan() throws {
        let folder = try makeProject(try temporaryDirectory())
        let dist = folder.appendingPathComponent("dist")
        _ = try writePackage(dist, "os.gzl", target: "aarch64-unknown-linux-gnu", tier: "lite", age: 0)
        let inspect = HostedInspect(appID: "io.gizlet.rocket-snail", name: "Rocket Snail", files: ["store/icon.png"],
                                    packages: [.init(target: "aarch64-unknown-linux-gnu", tier: "lite", platform: "gizlet-os")])
        let scan = try ProjectScanner().scan(folder: folder, gizletToml: "t", inspect: inspect)
        let package = scan.packages[0]
        let patched = try PatchedZip.open(url: package.url, targetVersion: "0.1.0-dev.4")
        let opened = OpenedBuild(build: 4, version: "0.1.0-dev.4", tag: "v0.1.0-dev.4", partSize: 16 << 20, uploadToken: "gzu_scan")
        let registered = RegisteredPackages(partSize: 16 << 20, missing: [.init(sha256: patched.sha256, size: patched.size, parts: 1)])
        let upload = try PendingUpload(opened: opened, registered: registered, repo: snail.key, scan: scan,
                                       patchedPackages: [(package: package, patched: patched)])
        #expect(upload.uploadToken == "gzu_scan")
        #expect(upload.blobs.map(\.platform) == ["gizlet-os"])
        #expect(upload.blobs[0].file == package.url.path)
        #expect(upload.blobs[0].targetVersion == "0.1.0-dev.4")
        #expect(upload.totals == ["gizlet-os": patched.size, "files": 4])
        #expect(upload.fractions() == ["gizlet-os": 0, "files": 1])
        #expect(upload.fingerprint == scan.fingerprint)
        let stranger = RegisteredPackages(partSize: 4, missing: [.init(sha256: "ff", parts: 1)])
        #expect(throws: PublishAPIError.self) {
            try PendingUpload(opened: opened, registered: stranger, repo: snail.key, scan: scan, patchedPackages: [(package: package, patched: patched)])
        }
    }

    /// A store file changed to other bytes of the same size after the scan is refused, not sent under its old hash.
    @Test func aStoreFileChangedAfterTheScanIsRefused() async throws {
        let folder = try makeProject(try temporaryDirectory())
        let icon = folder.appendingPathComponent("store/icon.png")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: icon.path)
        let inspect = HostedInspect(appID: "io.gizlet.rocket-snail", name: "Rocket Snail", files: ["store/icon.png"])
        let scan = try ProjectScanner().scan(folder: folder, gizletToml: "t", inspect: inspect)
        try Data("ICON".utf8).write(to: icon)
        let opened = OpenedBuild(build: 4, version: "0.1.0-dev.4", tag: "v0.1.0-dev.4", partSize: 4, uploadToken: "gzu_file")
        let registered = RegisteredPackages(partSize: 4, missing: [.init(sha256: scan.files[0].sha256, size: 4, parts: 1)])
        let upload = try PendingUpload(opened: opened, registered: registered, repo: snail.key, scan: scan, patchedPackages: [])
        #expect(upload.blobs[0].platform == "files")
        let client = publishClient(testHost()) { _ in RouteProtocol.Answer(status: 201) }
        await #expect(throws: PublishProjectError.fileChanged("icon.png")) { try await BuildUploader(client: client).sendParts(upload) }
    }

    @Test func settingsKeepFoldersAndTheUploadInProgress() throws {
        let root = DataRoot(url: try temporaryDirectory())
        #expect(PublishSettings.load(from: root) == PublishSettings())
        let (upload, _) = try pending(try temporaryDirectory(), done: [2])
        var other = upload
        other.repo = "gizlet.io/idy/moon-garden"
        other.build = 2
        // One upload per hosted gizlet, so two gizlets cut short both go on.
        let settings = PublishSettings(projects: [snail.key: .init(folder: "/Users/x/rocket-snail", lastBuild: 4, lastFingerprint: "abc")],
                                       selected: snail.key, uploads: [snail.key: upload, other.repo: other])
        try settings.save(to: root)
        #expect(PublishSettings.fileURL(in: root).path.hasSuffix("device/settings/publish.json"))
        let loaded = PublishSettings.load(from: root)
        #expect(loaded == settings)
        #expect(loaded.uploads.keys.sorted() == ["gizlet.io/idy/moon-garden", "gizlet.io/idy/rocket-snail"])
        #expect(loaded.uploads[other.repo]?.build == 2 && loaded.uploads[snail.key]?.blobs[0].done == [2])
        #expect(loaded.folder(for: snail.key)?.path == "/Users/x/rocket-snail")
        #expect(loaded.uploads[snail.key]?.isExpired(now: Date(timeIntervalSince1970: 0)) == false)
        #expect(loaded.uploads[snail.key]?.isExpired(now: parseServerDate("2026-12-09T00:00:00Z")!) == true)
        // An upload filed under another key is kept under its own.
        let misfiled = PublishSettings(uploads: ["gizlet.io/idy/elsewhere": other])
        try misfiled.save(to: root)
        #expect(PublishSettings.load(from: root).uploads == [other.repo: other])
        try Data("not json".utf8).write(to: PublishSettings.fileURL(in: root))
        #expect(PublishSettings.load(from: root) == PublishSettings())
    }

    @Test func decodesSchema3ManageMetadataAndManagesGizletIDLinks() async throws {
        let host = testHost()
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"):
                return .json(200, #"{"user": {"name": "Idy", "handle": "idy", "link_min_length": 4}}"#)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                return .json(200, """
                    {"kind": "hosted", "can_manage": true, "repo": "gizlet.io/idy/rocket-snail", "owner": "idy", "slug": "rocket-snail",
                     "id": "io.gizlet.rocket-snail", "name": "Rocket Snail", "gizlet_kind": "app", "category": "game", "platform": "portmaster",
                     "runner": "github.com/gizlet/runtime-frt", "runtimes": ["github.com/gizlet/runtime-mesa"], "args": ["--fullscreen"],
                     "payload": "game.squashfs", "gizlet_id": "snail", "short_url": "https://gizlet.io/snail",
                     "version": "1.0.0", "next_build": 2, "latest_art": [], "builds": []}
                    """)
            case ("GET", "/api/v1/links/free-id"):
                return .json(404, #"{"error": {"code": "not_found", "message": "free-id leads nowhere", "available": true}}"#)
            case ("GET", "/api/v1/links/taken-id"):
                return .json(200, #"{"id": "taken-id", "url": "https://gizlet.io/taken-id", "repo": "github.com/other/game", "current": true}"#)
            case ("GET", "/api/v1/links/snail"):
                return .json(200, #"{"id": "snail", "url": "https://gizlet.io/snail", "repo": "gizlet.io/idy/rocket-snail", "current": true}"#)
            case ("GET", "/api/v1/links/explore"):
                return .json(400, #"{"error": {"code": "reserved", "message": "that id is reserved"}}"#)
            case ("PUT", "/api/v1/me/gizlets/gizlet.io/idy/rocket-snail/link"):
                #expect(request.json["id"] as? String == "free-id")
                return .json(200, #"{"id": "free-id", "url": "https://gizlet.io/free-id", "repo": "gizlet.io/idy/rocket-snail"}"#)
            case ("DELETE", "/api/v1/me/gizlets/gizlet.io/idy/rocket-snail/link"):
                return RouteProtocol.Answer(status: 204)
            default:
                return .error(404, "not_found")
            }
        }
        let me = try await client.me()
        #expect(me.linkMinLength == 4 && me.effectiveLinkMinLength == 4)

        let state = try await client.state(snail)
        #expect(state.gizletKind == "app" && state.category == "game" && state.effectiveGamePlatform == "portmaster")
        #expect(state.runner == "github.com/gizlet/runtime-frt")
        #expect(state.runtimes == ["github.com/gizlet/runtime-mesa"])
        #expect(state.args == ["--fullscreen"] && state.payload == "game.squashfs")
        #expect(state.gizletID == "snail" && state.shortLink == "snail")

        #expect(GizletLinkValidation.problem(for: "ab", minLength: 4) == .tooShort(4))
        #expect(GizletLinkValidation.problem(for: "1bad", minLength: 4) == .format)
        #expect(GizletLinkValidation.problem(for: "good-id", minLength: 4) == nil)

        #expect(try await client.checkLink("free-id", for: snail.key) == .available)
        #expect(try await client.checkLink("taken-id", for: snail.key) == .taken)
        #expect(try await client.checkLink("snail", for: snail.key) == .mine(current: true))
        #expect(try await client.checkLink("explore", for: snail.key) == .reserved)

        let saved = try await client.setLink(snail, id: "Free-ID")
        #expect(saved.id == "free-id" && saved.repo == snail.key)
        try await client.removeLink(snail)

        // Category = "app" also resolves effectiveGamePlatform (defaulting to native or preserving explicit platform); services and runtimes return nil.
        let nesAppState = try JSONDecoder().decode(HostedState.self, from: Data("""
            {"kind": "hosted", "can_manage": true, "repo": "gizlet.io/idy/nes-tracker", "owner": "idy", "slug": "nes-tracker",
             "id": "io.gizlet.nes-tracker", "name": "NES Tracker", "gizlet_kind": "app", "category": "app", "platform": "nes",
             "version": "1.0.0", "next_build": 1, "latest_art": [], "builds": []}
            """.utf8))
        #expect(nesAppState.effectiveGamePlatform == "nes")
        let nativeAppSummary = try JSONDecoder().decode(HostedGizlet.self, from: Data("""
            {"repo": "gizlet.io/idy/plain-app", "id": "io.gizlet.plain", "name": "Plain", "kind": "app", "category": "app", "platform": null}
            """.utf8))
        #expect(nativeAppSummary.effectiveGamePlatform == "native")
        let portGameSummary = try JSONDecoder().decode(HostedGizlet.self, from: Data("""
            {"repo": "gizlet.io/idy/port-game", "id": "io.gizlet.port", "name": "Port", "kind": "app", "category": "game", "platform": "port"}
            """.utf8))
        #expect(portGameSummary.effectiveGamePlatform == "port")
        let serviceSummary = try JSONDecoder().decode(HostedGizlet.self, from: Data("""
            {"repo": "gizlet.io/idy/bg-svc", "id": "io.gizlet.svc", "name": "Svc", "kind": "service", "category": null, "platform": null}
            """.utf8))
        #expect(serviceSummary.effectiveGamePlatform == nil)
        let runtimeSummary = try JSONDecoder().decode(HostedGizlet.self, from: Data("""
            {"repo": "gizlet.io/idy/rt", "id": "io.gizlet.rt", "name": "RT", "kind": "runtime", "category": null, "platform": null}
            """.utf8))
        #expect(runtimeSummary.effectiveGamePlatform == nil)
    }

    @Test func scansAutoReusesAndUploadsSplitAssetBuilds() async throws {
        let dir = try temporaryDirectory()
        let dist = dir.appendingPathComponent("dist", isDirectory: true)
        try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)

        let toml = """
            id = "io.gizlet.rocket-snail"
            name = "Rocket Snail"
            hosted = "gizlet.io/idy/rocket-snail"
            [[assets]]
            name = "common"
            mount = "assets"
            [[assets]]
            name = "audio"
            mount = "audio"
            [[packages]]
            target = "\(hostTarget)"
            tier = "lite"
            assets = ["common", "audio"]
            """
        try Data(toml.utf8).write(to: dir.appendingPathComponent("gizlet.toml"))

        let commonLocal = makeAssetPack(id: "io.gizlet.rocket-snail", name: "common", mount: "assets",
                                        files: [ZipFile(name: "bg.png", data: Data("local-bg".utf8))])
        let audioLocal = makeAssetPack(id: "io.gizlet.rocket-snail", name: "audio", mount: "audio",
                                       files: [ZipFile(name: "bgm.ogg", data: Data("ogg-bytes".utf8))])
        let commonURL = try write(commonLocal, to: dist, name: "io.gizlet.rocket-snail-assets-common.gzla")
        let audioURL = try write(audioLocal, to: dist, name: "io.gizlet.rocket-snail-assets-audio.gzla")
        let codeBytes = makePackage(manifest: manifestJSON(id: "io.gizlet.rocket-snail", name: "Rocket Snail", version: "0.1.0"))
        let codeURL = try write(codeBytes, to: dist, name: "rocket-snail.gzl")

        let prevCommonSHA = String(repeating: "e", count: 64)
        let prevCommon = HostedState.ReusableAsset(name: "common", mount: "assets", file: "io.gizlet.rocket-snail-assets-common.gzla",
                                                   size: 9000, sha256: prevCommonSHA)

        let inspect = HostedInspect(
            appID: "io.gizlet.rocket-snail", name: "Rocket Snail", version: "0.1.0", hosted: "gizlet.io/idy/rocket-snail",
            files: [],
            assets: [
                HostedInspect.Asset(name: "common", mount: "assets", file: "io.gizlet.rocket-snail-assets-common.gzla"),
                HostedInspect.Asset(name: "audio", mount: "audio", file: "io.gizlet.rocket-snail-assets-audio.gzla"),
            ],
            packages: [HostedInspect.Package(target: hostTarget, tier: "lite", platform: "macos", assets: ["common", "audio"])]
        )

        let scanner = ProjectScanner()
        var scan = try scanner.scan(folder: dir, gizletToml: toml, inspect: inspect, reusableAssets: [prevCommon])
        #expect(scan.isComplete)
        // `common` matches `latest_reusable_assets` (same name & mount) so it auto-defaults to reuse (0 B),
        // while `audio` has no previous reusable asset so its local `.gzla` is staged for upload.
        #expect(scan.reusedAssets == [prevCommon])
        #expect(scan.assets.map(\.name) == ["audio"])
        #expect(scan.discoveredAssets["common"]?.url.resolvingSymlinksInPath() == commonURL.resolvingSymlinksInPath())
        #expect(scan.totalBytes == UInt64(codeBytes.count) + UInt64(audioLocal.count))
        #expect(scan.buildAssets == [
            BuildAsset.reuse(name: "common"),
            BuildAsset.file(name: "audio", size: UInt64(audioLocal.count), sha256: sha256(of: audioLocal)),
        ])

        // Toggling reuse off switches to the local `.gzla`, and toggling back restores 0 B reuse.
        let fpReuse = scan.fingerprint
        scan.setAssetReuse("common", reuse: false)
        #expect(scan.reusedAssets.isEmpty && Set(scan.assets.map(\.name)) == ["common", "audio"])
        #expect(scan.fingerprint != fpReuse)
        scan.setAssetReuse("common", reuse: true)
        #expect(scan.reusedAssets == [prevCommon] && scan.assets.map(\.name) == ["audio"])
        #expect(scan.fingerprint == fpReuse)

        // End-to-end Stage 1 -> Stage 2 -> Stage 3 (with 409 incomplete retry for `.gzla`) -> Stage 4.
        let host = testHost()
        let audioSHA = sha256(of: audioLocal)
        final class Store: @unchecked Sendable {
            let lock = NSLock()
            var uploaded: [String: Data] = [:]
            var submitCount = 0
        }
        let store = Store()
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/manage"):
                return .json(200, """
                    {"kind": "hosted", "can_manage": true, "repo": "gizlet.io/idy/rocket-snail", "owner": "idy", "slug": "rocket-snail",
                     "id": "io.gizlet.rocket-snail", "name": "Rocket Snail", "version": "0.1.0", "next_build": 5, "latest_art": [],
                     "latest_reusable_assets": [{"name": "common", "mount": "assets", "file": "io.gizlet.rocket-snail-assets-common.gzla", "size": 9000, "sha256": "\(prevCommonSHA)"}],
                     "builds": [{"build": 4, "tag": "v0.1.0-dev.4", "version": "0.1.0-dev.4", "channel": "dev", "status": "ready", "role": "latest",
                                 "is_stable": false, "is_previous_stable": false, "promotable": true, "platforms": ["macos"], "has_assets": true}]}
                    """)
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds"):
                let reqAssets = request.json["assets"] as? [[String: Any]] ?? []
                #expect(reqAssets.count == 2)
                #expect(reqAssets[0]["name"] as? String == "common" && reqAssets[0]["reuse"] as? Bool == true)
                #expect(reqAssets[1]["name"] as? String == "audio" && reqAssets[1]["sha256"] as? String == audioSHA)
                return .json(201, """
                    {"build": 5, "tag": "v0.1.0-dev.5", "version": "0.1.0-dev.5", "status": "reserved", "part_size": 16777216,
                     "upload_token": "tok_5",
                     "resolved_assets": [
                       {"name": "common", "mount": "assets", "file": "io.gizlet.rocket-snail-assets-common.gzla", "size": 9000, "sha256": "\(prevCommonSHA)", "reused": true},
                       {"name": "audio", "mount": "audio", "file": "io.gizlet.rocket-snail-assets-audio.gzla", "size": \(audioLocal.count), "sha256": "\(audioSHA)", "reused": false}
                     ],
                     "missing_art": [],
                     "missing_assets": [{"sha256": "\(audioSHA)", "size": \(audioLocal.count), "parts": 1}]}
                    """)
            case ("PUT", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/5/packages"):
                let pkgs = request.json["packages"] as? [[String: Any]] ?? []
                let pkgSHA = pkgs.first?["sha256"] as? String ?? ""
                let pkgSize = pkgs.first?["size"] as? Int ?? 0
                return .json(200, """
                    {"build": 5, "status": "uploading", "part_size": 16777216,
                     "missing": [
                       {"sha256": "\(pkgSHA)", "size": \(pkgSize), "parts": 1},
                       {"sha256": "\(audioSHA)", "size": \(audioLocal.count), "parts": 1}
                     ]}
                    """)
            case ("PUT", let path) where path.hasPrefix("/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/5/blobs/"):
                let parts = path.split(separator: "/")
                let blobSHA = String(parts[parts.count - 2])
                store.lock.withLock { store.uploaded[blobSHA] = request.body }
                return .json(200, #"{"part": 1, "received": \#(request.body.count), "complete": true}"#)
            case ("POST", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/builds/5/submit"):
                let n = store.lock.withLock { store.submitCount += 1; return store.submitCount }
                if n == 1 {
                    return .error(409, "incomplete", #", "missing": ["\#(audioSHA)"]"#)
                }
                return .json(200, #"{"build": 5, "tag": "v0.1.0-dev.5", "status": "checking"}"#)
            default:
                return .error(404, "not_found")
            }
        }

        let state = try await client.state(snail)
        #expect(state.latestReusableAssets == [prevCommon])
        #expect(state.builds.first?.hasAssets == true)

        let opened = try await client.openBuild(snail, gizletToml: toml, art: [], assets: scan.buildAssets)
        #expect(opened.resolvedAssets.count == 2 && opened.missingAssets.map(\.sha256) == [audioSHA])

        // Persist reservation before Stage 2, round-trip through JSON (simulating restart), then complete Stage 2..4!
        let reserved = PendingUpload(reserving: opened, repo: snail.key, scan: scan)
        let restored = try JSONDecoder().decode(PendingUpload.self, from: try JSONEncoder().encode(reserved))
        #expect(restored.reservedAssets.map { URL(fileURLWithPath: $0.file).resolvingSymlinksInPath().path } == [audioURL.resolvingSymlinksInPath().path])
        #expect(restored.resolvedAssets == opened.resolvedAssets)

        let pkg = restored.reservedPackages[0]
        let subset = restored.resolvedManifestAssets(for: pkg.assetNames)
        #expect(subset.map(\.name) == ["common", "audio"])
        let patched = try PatchedZip.open(url: codeURL, targetVersion: restored.version, resolvedAssets: subset)
        let registered = try await client.registerPackages(
            snail, build: restored.build,
            packages: [BuildPackage(target: pkg.target, tier: pkg.tier, size: patched.size, sha256: patched.sha256)],
            uploadToken: restored.uploadToken
        )
        let pending = try restored.completingRegistration(registered, patchedPackages: [(package: pkg, patched: patched)])
        #expect(pending.totals["assets"] == UInt64(audioLocal.count))
        #expect(pending.blobs.first(where: { $0.platform == "macos" })?.resolvedAssets == subset)

        // Persist finalized pending upload and upload from disk WITHOUT preloadedZips (proving resume re-stamps Schema 4!).
        let resumed = try JSONDecoder().decode(PendingUpload.self, from: try JSONEncoder().encode(pending))
        let uploader = BuildUploader(client: client, sleep: { _ in })
        let (done, submitted) = try await uploader.finish(resumed)
        #expect(done.submitted && submitted.tag == "v0.1.0-dev.5")
        #expect(store.lock.withLock { store.submitCount } == 2)

        // Verify the uploaded `.gzl` has schema 4 + both resolved assets stamped cleanly, and `audio.gzla` was uploaded intact.
        let uploadedCode = try #require(store.lock.withLock { store.uploaded[patched.sha256] })
        let uploadedCodeURL = try write(uploadedCode, to: dir, name: "uploaded.gzl")
        let uploadedManifest = try AppLibrary.readManifest(of: uploadedCodeURL)
        #expect(uploadedManifest.effectiveSchema == 4)
        #expect(uploadedManifest.version == "0.1.0-dev.5")
        #expect(uploadedManifest.splitAssets == subset)
        #expect(store.lock.withLock { store.uploaded[audioSHA] } == audioLocal)
        // Reused `common` was NEVER uploaded (0 B)!
        #expect(store.lock.withLock { store.uploaded[prevCommonSHA] } == nil)
    }

    @Test func schemaFiveProjectScanSkipsDownloadFalseSlotsAndExcludesThemFromBuildAssets() throws {
        let dir = try temporaryDirectory()
        let folder = try makeProject(dir)
        let dist = folder.appendingPathComponent("dist", isDirectory: true)
        try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)

        let code = makePackage(manifest: manifestJSON(id: "io.gizlet.local-pub", name: "Local Pub", version: "0.1.0", target: "aarch64-apple-darwin", tier: "full"))
        _ = try write(code, to: dist, name: "local-pub.gzl")

        let hostedGzla = makeAssetPack(id: "io.gizlet.local-pub", name: "dlc", mount: "dlc",
                                       files: [ZipFile(name: "extra.bin", data: Data("extra".utf8))])
        _ = try write(hostedGzla, to: dist, name: "io.gizlet.local-pub-assets-dlc.gzla")

        let inspect = HostedInspect(
            appID: "io.gizlet.local-pub",
            name: "Local Pub",
            version: "0.1.0",
            files: [],
            assets: [
                HostedInspect.Asset(name: "rom", kind: .file, mount: "rom/game.gba", download: false, required: true, title: "GBA ROM"),
                HostedInspect.Asset(name: "dlc", kind: .dir, mount: "dlc", download: true, required: false, title: "Bonus DLC",
                                    file: "io.gizlet.local-pub-assets-dlc.gzla"),
            ],
            packages: [
                HostedInspect.Package(target: "aarch64-apple-darwin", tier: "full", platform: "macos",
                                      assets: ["rom", "dlc"], schema: 5)
            ]
        )

        let scanner = ProjectScanner()
        let scan = try scanner.scan(folder: folder, gizletToml: "id = \"io.gizlet.local-pub\"\n", inspect: inspect)
        #expect(scan.isComplete)
        #expect(scan.missingAssets.isEmpty)
        #expect(scan.assets.map(\.name) == ["dlc"])
        #expect(scan.buildAssets.count == 1)
        if case .file(let name, _, _) = scan.buildAssets[0] {
            #expect(name == "dlc")
        } else {
            Issue.record("expected only hosted asset in buildAssets")
        }

        // Verify ResolvedBuildAsset decodes unhosted slot cleanly without size/sha256/file!
        let serverResolvedJSON = """
            [
              {"name":"rom","kind":"file","mount":"rom/game.gba","download":false,"required":true,"title":"GBA ROM"},
              {"name":"dlc","kind":"dir","mount":"dlc","download":true,"required":false,"title":"Bonus DLC","file":"io.gizlet.local-pub-assets-dlc.gzla","size":\(hostedGzla.count),"sha256":"\(sha256(of: hostedGzla))","reused":false}
            ]
            """
        let resolved = try JSONDecoder().decode([ResolvedBuildAsset].self, from: Data(serverResolvedJSON.utf8))
        #expect(resolved.count == 2)
        #expect(!resolved[0].download && resolved[0].size == nil && resolved[0].sha256 == nil)
        #expect(resolved[0].manifestAsset.download == false && resolved[0].manifestAsset.size == nil)
        #expect(resolved[1].download && resolved[1].required == false && resolved[1].size == UInt64(hostedGzla.count))
    }

    @Test func decodesInstallerSubcategoriesAndPermissionsAcrossPublishModels() throws {
        let inspectJSON = """
            {"id":"io.gizlet.installer-port","name":"Port Installer","version":"0.1.0",
             "kind":"app","category":"app","platform":"native",
             "subcategories":["installer"],"permissions":["apps.read","apps.launch","assets.scan","store.install"],
             "files":["store/icon.png"],"packages":[]}
            """
        let inspect = try JSONDecoder().decode(HostedInspect.self, from: Data(inspectJSON.utf8))
        #expect(inspect.isInstaller)
        #expect(inspect.effectiveSubcategories == ["installer"])
        #expect(inspect.declaredPermissions == ["apps.read", "apps.launch", "assets.scan", "store.install"])

        let gizletJSON = """
            {"repo":"github.com/gizlet/installer-port","id":"io.gizlet.installer-port","name":"Port Installer",
             "kind":"app","category":"app","platform":"native",
             "tags":["installer"],"permissions":["assets.scan","store.install"]}
            """
        let gizlet = try JSONDecoder().decode(HostedGizlet.self, from: Data(gizletJSON.utf8))
        #expect(gizlet.isInstaller)
        #expect(gizlet.effectiveSubcategories == ["installer"])
        #expect(gizlet.declaredPermissions == ["assets.scan", "store.install"])

        let stateJSON = """
            {"kind":"github","can_manage":true,"repo":"github.com/gizlet/installer-port","owner":"gizlet","slug":"installer-port",
             "id":"io.gizlet.installer-port","name":"Port Installer","gizlet_kind":"app","category":"app","platform":"native",
             "subcategories":["installer"],"permissions":["apps.read","apps.launch","assets.scan","store.install"],
             "version":"0.1.0","next_build":1,"latest_art":[],"builds":[]}
            """
        let state = try JSONDecoder().decode(HostedState.self, from: Data(stateJSON.utf8))
        #expect(state.isInstaller)
        #expect(!state.isLauncher)
        #expect(state.effectiveSubcategories == ["installer"])
        #expect(state.declaredPermissions == ["apps.read", "apps.launch", "assets.scan", "store.install"])
    }
}
