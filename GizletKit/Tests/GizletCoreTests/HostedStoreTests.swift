import Foundation
@testable import GizletCore
import Testing

@Suite struct StoreRepoTests {
    @Test func parsesBothHosts() throws {
        let github = try #require(StoreRepo("github.com/gizlet/os"))
        #expect(github.host == .github && github.owner == "gizlet" && github.name == "os" && !github.isHosted)
        #expect(github.shortName == "gizlet/os")
        let hosted = try #require(StoreRepo("gizlet.io/idy/rocket-snail"))
        #expect(hosted.isHosted && hosted.owner == "idy" && hosted.name == "rocket-snail")
        #expect(hosted.key == "gizlet.io/idy/rocket-snail")
        #expect(hosted.shortName == "gizlet.io/idy/rocket-snail")
        #expect(StoreRepo("gizlet.io/a.b/c_d-e.f")?.name == "c_d-e.f")
    }

    @Test func refusesWhatIsNotAKey() {
        for key in ["gizlet.cc/idy/snail", "https://gizlet.io/idy/snail", "gizlet.io/idy", "gizlet.io/idy/snail/x", "gizlet.io//snail",
                    "gizlet.io/idy/..", "gizlet.io/./snail", "github.com/idy/sn ail", "github.com/idy/snäil", "gizlet.io/idy/snail?x", "",
                    "gizlet.io/idy/" + String(repeating: "a", count: 101)] {
            #expect(StoreRepo(key) == nil, "\(key)")
        }
    }

    @Test func hostedKeysAreLowerCase() {
        #expect(StoreRepo(hosted: "Idy", slug: "Rocket-Snail")?.key == "gizlet.io/idy/rocket-snail")
        #expect(StoreRepo(hosted: "idy", slug: "no/slash") == nil)
    }

    @Test func slugsFollowGitHubNames() {
        for good in ["rocket-snail", "Rocket_Snail.2", "a", String(repeating: "x", count: 100), ".hidden"] { #expect(StoreRepo.isValidSlug(good), "\(good)") }
        for bad in ["", ".", "..", "with space", "slash/y", "ü", String(repeating: "x", count: 101)] { #expect(!StoreRepo.isValidSlug(bad), "\(bad)") }
    }

    @Test func shortNamesForDisplay() {
        #expect(StoreRepo.shortName(of: "github.com/idy/snail") == "idy/snail")
        #expect(StoreRepo.shortName(of: "gizlet.io/idy/snail") == "gizlet.io/idy/snail")
        #expect(StoreRepo.shortName(of: "something else") == "something else")
    }
}

@Suite struct HostedStoreTests {
    @Test func pagesAndInstallsOfHostedGizletsUseTheirKey() async throws {
        let host = testHost()
        let package = makePackage()
        let sha = sha256(of: package)
        let session = RouteProtocol.session(host: host) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail"):
                return .json(200, #"{"repo": "gizlet.io/idy/rocket-snail", "id": "dev.example.hello", "name": "Hello", "owner": "Idy"}"#)
            case ("GET", "/api/v1/gizlets/gizlet.io/idy/rocket-snail/install"):
                return .json(200, """
                    {"repo": "gizlet.io/idy/rocket-snail", "repository_id": 1000000000042, "id": "dev.example.hello", "name": "Hello", "kind": "app",
                     "version": "0.1.0-dev.1", "tag": "v0.1.0-dev.1",
                     "package": {"file": "x.gzl", "target": "\(hostTarget)", "tier": "lite", "size": \(package.count), "sha256": "\(sha)", "url": "https://\(host)/assets/x.gzl"}}
                    """)
            case ("GET", "/assets/x.gzl"):
                return RouteProtocol.Answer(status: 200, body: package)
            case ("POST", "/api/v1/updates"):
                return .json(200, #"{"gizlets": []}"#)
            default:
                return .error(404, "not_found")
            }
        }
        let client = StoreClient(api: URL(string: "https://\(host)/api")!, session: session)
        let detail = try await client.detail("gizlet.io/idy/rocket-snail")
        #expect(detail.summary.repo == "gizlet.io/idy/rocket-snail")

        let store = StoreInstaller(library: AppLibrary(root: DataRoot(url: try temporaryDirectory())), client: client, downloader: Downloader(session: session))
        _ = try await store.install(repo: "gizlet.io/idy/rocket-snail", channel: .dev, isRunning: { _ in false }, progress: { _, _ in })
        let origin = try #require(store.origins()["dev.example.hello"])
        #expect(origin.repo == "gizlet.io/idy/rocket-snail")
        #expect(origin.repositoryID == 1_000_000_000_042)
        #expect(origin.channel == .dev)

        _ = try await store.updates()
        let update = try #require(RouteProtocol.requests(to: host).last { $0.path == "/api/v1/updates" })
        let installed = try #require((update.json["installed"] as? [[String: Any]])?.first)
        #expect(installed["repo"] as? String == "gizlet.io/idy/rocket-snail")
        #expect(installed["repository_id"] as? UInt64 == 1_000_000_000_042)
    }

    @Test func listsAskForHostedGizlets() async throws {
        let host = testHost()
        let session = RouteProtocol.session(host: host) { request in
            request.path == "/api/v1/featured" ? .json(200, #"{"hero": [], "sections": []}"#) : .json(200, #"{"gizlets": []}"#)
        }
        let client = StoreClient(api: URL(string: "https://\(host)/api")!, session: session)
        _ = try await client.featured()
        _ = try await client.browse(category: "game")
        _ = try await client.search("snail")
        let lists = RouteProtocol.requests(to: host)
        #expect(lists.count == 3)
        for list in lists {
            let query = URLComponents(url: list.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "hosted", value: "1")), "\(list.url)")
        }
    }

    @Test func refusesKeysOfOtherHosts() async {
        let client = StoreClient(api: URL(string: "https://\(testHost())/api")!, session: RouteProtocol.session(host: "unused.test") { _ in .json(200, "{}") })
        await #expect(throws: StoreAPIError.self) { try await client.detail("gitlab.com/idy/snail") }
    }
}
