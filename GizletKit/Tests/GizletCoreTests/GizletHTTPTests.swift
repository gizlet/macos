import Foundation
@testable import GizletCore
import Testing

@Suite struct GizletHTTPTests {
    @Test func formatsStandardizedMacOSUserAgent() {
        let ua1 = GizletHTTP.formatUserAgent(
            version: "0.5.0",
            osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 3, patchVersion: 0),
            target: "aarch64-apple-darwin"
        )
        #expect(ua1 == "GizletLauncher/0.5.0 (macOS 15.3; aarch64-apple-darwin)")

        let ua2 = GizletHTTP.formatUserAgent(
            version: "v1.2.3-dev.1",
            osVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 7, patchVersion: 2),
            target: "x86_64-apple-darwin"
        )
        #expect(ua2 == "GizletLauncher/1.2.3-dev.1 (macOS 14.7.2; x86_64-apple-darwin)")
    }

    @Test func sanitizesInvalidInputsAndFallbacks() {
        let ua = GizletHTTP.formatUserAgent(
            version: "  ;\r\n",
            osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0),
            target: ";;;"
        )
        #expect(ua == "GizletLauncher/0.0.0 (macOS 15.0; apple-darwin)")

        let nilVer = GizletHTTP.formatUserAgent(
            version: nil,
            osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0),
            target: "aarch64-apple-darwin"
        )
        #expect(nilVer == "GizletLauncher/0.0.0 (macOS 15.1; aarch64-apple-darwin)")
    }

    @Test func sharedSessionConfigurationSetsStandardHeaders() {
        let headers = GizletHTTP.session.configuration.httpAdditionalHeaders as? [String: String]
        #expect(headers?["X-Gizlet-Client"] == "macos")
        let ua = headers?["User-Agent"] ?? ""
        #expect(ua.hasPrefix("GizletLauncher/"))
        #expect(ua.contains("(macOS "))
        #expect(ua.contains(Platform.current.primaryTarget))
    }

    @Test func storeClientSendsGizletHTTPHeaders() async throws {
        let host = testHost()
        let baseSession = RouteProtocol.session(host: host) { _ in
            .json(200, #"{"gizlets":[]}"#)
        }
        let config = GizletHTTP.configuration(base: baseSession.configuration)
        let session = URLSession(configuration: config)
        let origin = URL(string: "https://\(host)")!
        let site = GizletSite(origin: origin, isOverride: true, mirrors: .empty, preferences: SitePreferences(), location: nil)
        let client = StoreClient(site: site, session: session)
        let items = try await client.browse()
        #expect(items.isEmpty)

        let req = try #require(RouteProtocol.requests(to: host).first)
        #expect(req.headers["User-Agent"] == GizletHTTP.userAgent)
        #expect(req.headers["X-Gizlet-Client"] == "macos")
    }
}
