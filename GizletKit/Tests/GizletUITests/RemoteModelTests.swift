import Foundation
@testable import GizletCore
@testable import GizletUI
import Network
import Testing

private let keyA = String(repeating: "a", count: 64)
private let keyB = String(repeating: "b", count: 64)
private let keyC = String(repeating: "c", count: 64)
private let keyImpostor = String(repeating: "d", count: 64)

private let devicesAnswer = """
    {"devices": [
      {"id": "sa", "client_id": "gizlet-os", "name": "gizlet-a1b2", "model": "R36S", "os_version": "0.6.0",
       "lan": {"key": "\(keyA)", "host": "gizlet-a1b2", "addresses": ["10.0.8.23"], "access": true}},
      {"id": "sb", "client_id": "gizlet-os", "name": "yan-max2", "model": "R36MAX2", "os_version": "0.6.0", "last_active_at": "2026-12-10T01:00:00Z",
       "lan": {"key": "\(keyB)", "host": "yan-max2", "addresses": ["192.168.1.40"], "access": true}},
      {"id": "sc", "client_id": "gizlet-os", "name": "kid-r36s", "model": "R36S", "os_version": "0.6.0",
       "lan": {"key": "\(keyC)", "host": "kid-r36s", "addresses": [], "access": true}},
      {"id": "sd", "client_id": "gizlet-os", "name": "off-r36s", "lan": {"key": "\(keyB.replacingOccurrences(of: "b", with: "e"))", "host": "off", "addresses": [], "access": false}},
      {"id": "se", "client_id": "gizlet-os", "name": "gizlet-77c0", "os_version": "0.5.12"},
      {"id": "mac", "client_id": "gizlet-desktop", "name": "Yan's MacBook Pro"}
    ]}
    """

/// Probes answered from a table: address → key presented.
final class FakeLAN: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: String] = [:]
    private var probes: [String] = []
    private var held: Set<String> = []

    /// Probes of `address` wait until it is let go.
    func hold(_ address: String) { lock.withLock { _ = held.insert(address) } }
    func letGo(_ address: String) { lock.withLock { _ = held.remove(address) } }
    func isHeld(_ address: String) -> Bool { lock.withLock { held.contains(address) } }
    private var waiting: Set<String> = []
    func wait(_ address: String) { lock.withLock { _ = waiting.insert(address) } }
    var waited: Set<String> { lock.withLock { waiting } }

    subscript(address: String) -> String? {
        get { lock.withLock { keys[address] } }
        set { lock.withLock { keys[address] = newValue } }
    }

    var probed: [String] { lock.withLock { probes } }

    func probe(_ address: String, _ expected: String?) -> HandheldProbe.Answer {
        lock.withLock {
            probes.append(address)
            guard let key = keys[address] else { return .none }
            return key == expected ? .confirmed : .other(key)
        }
    }
}

@Suite(.serialized) @MainActor struct RemoteModelTests {
    /// A signed-in model whose gizlet.io answers with `devicesAnswer` and signs tickets, whose
    /// network is `network`, and whose Bonjour results come from the callback it returns.
    /// `updates` is what the Store answers `POST /api/v1/updates` with, whose body goes into `tickets["updates"]`.
    func model(_ network: FakeLAN, tickets: FakePublishServer = FakePublishServer(), updates: String? = nil,
               handheld: PublishSiteProtocol.Handler? = nil) throws
        -> (AppModel, @Sendable ([HandheldBrowser.Service], HandheldBrowser.State) -> Void) {
        let root = try scratchRoot()
        let host = "p\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12)).test"
        setenv("GIZLET_MIRROR", "https://\(host)", 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let model = AppModel(root: root, tokens: MemoryTokenStore("tok"))
        model.update { $0.language = .english }
        let publish = model.publishModel!
        publish.session = PublishSiteProtocol.serve(host) { request in
            if request.path.hasSuffix("/lan-ticket") { tickets["count"] = String(Int(tickets["count"] ?? "0")! + 1) }
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Yan", "handle": "yan"}}"#)
            case ("GET", "/api/v1/hosted"): return (200, #"{"gizlets": []}"#)
            case ("GET", "/api/v1/me/devices"): return (200, devicesAnswer)
            case ("POST", "/api/v1/me/devices/sa/lan-ticket"):
                let nonce = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any])?["nonce"] as? String ?? ""
                return (200, #"{"ticket": "ticket(\#(nonce))", "expires_in": 120}"#)
            case ("POST", "/api/v1/updates") where updates != nil:
                tickets["updates"] = String(decoding: request.body, as: UTF8.self)
                return (200, updates!)
            default: return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        publish.openInBrowser = { _ in }
        publish.notify = { _, _ in }
        let remote = model.remoteModel!
        remote.storeSession = publish.session
        let callback = Callback()
        remote.makeBrowser = { onChange in
            callback.set(onChange)
            return nil
        }
        remote.makeUsbMonitor = { _, _, _ in nil }
        remote.probe = { address, expected in
            if network.isHeld(address) { network.wait(address) }
            while network.isHeld(address) { try? await Task.sleep(nanoseconds: 10_000_000) }
            return network.probe(address, expected)
        }
        remote.resolve = { service in service.name == "kid-r36s" ? "10.0.8.99" : service.name == "stranger" ? "10.0.8.77" : nil }
        // Handhelds answer in memory; with none given, every request is refused at once.
        let lanHost = "h\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12)).test"
        let session = PublishSiteProtocol.serve(lanHost, handheld ?? { _ in (503, #"{"code": "unavailable", "message": "no handheld here"}"#) })
        remote.makeLink = { id, key, _, ticket in HandheldLink(deviceID: id, key: key, base: URL(string: "https://\(lanHost)")!, session: session, ticket: ticket) }
        remote.start()
        publish.start()
        return (model, { callback.call($0, $1) })
    }

    final class Callback: @unchecked Sendable {
        private let lock = NSLock()
        private var onChange: (@Sendable ([HandheldBrowser.Service], HandheldBrowser.State) -> Void)?
        func set(_ value: @escaping @Sendable ([HandheldBrowser.Service], HandheldBrowser.State) -> Void) { lock.withLock { onChange = value } }
        func call(_ services: [HandheldBrowser.Service], _ state: HandheldBrowser.State) { lock.withLock { onChange }?(services, state) }
    }

    func service(_ name: String, key: String) -> HandheldBrowser.Service {
        HandheldBrowser.Service(name: name, keyPrefix: LANKey.prefix(key), endpoint: .service(name: name, type: "_gizlet._tcp", domain: "local.", interface: nil))
    }

    @Test func listsTheAccountsHandheldsWithWhereEachStands() async throws {
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let (model, _) = try model(network)
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && !remote.searching }
        #expect(remote.devices.map(\.id) == ["sa", "sb", "sc", "sd", "se"])
        let statuses = Dictionary(uniqueKeysWithValues: remote.devices.map { ($0.id, remote.status(of: $0)) })
        #expect(statuses["sa"] == .onNetwork("10.0.8.23"))
        #expect(statuses["sb"] == .notOnNetwork)
        #expect(statuses["sc"] == .notOnNetwork)
        #expect(statuses["sd"] == .accessOff)
        #expect(statuses["se"] == .needsUpdate)
        // Only handhelds with Wi-Fi access on are looked for, each at the addresses it reported.
        #expect(Set(network.probed) == ["10.0.8.23", "192.168.1.40"])
    }

    @Test func bonjourFindsOnesWithoutAReportedAddressAndCountsStrangers() async throws {
        let network = FakeLAN()
        network["10.0.8.99"] = keyC
        let (model, browse) = try model(network)
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && !remote.searching }
        browse([service("kid-r36s", key: keyC), service("stranger", key: keyImpostor)], .browsing)
        try await eventually(10, "kid-r36s") { remote.found["sc"] == "10.0.8.99" }
        #expect(remote.others == 1)
        #expect(remote.status(of: try #require(remote.device("sc"))) == .onNetwork("10.0.8.99"))
    }

    @Test func anImpostorWithTheKeyPrefixIsNotTrusted() async throws {
        let network = FakeLAN()
        network["10.0.8.99"] = keyC.prefix(16) + String(repeating: "0", count: 48)
        let (model, browse) = try model(network)
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && !remote.searching }
        browse([service("kid-r36s", key: keyC)], .browsing)
        try await eventually(10, "the impostor") { remote.presented["sc"] != nil }
        #expect(remote.found["sc"] == nil)
        #expect(remote.status(of: try #require(remote.device("sc"))) == .unconfirmed(presented: keyC.prefix(16) + String(repeating: "0", count: 48)))
    }

    @Test func bonjourResultsDuringASearchAreLookedForAfterIt() async throws {
        let network = FakeLAN()
        network["10.0.8.99"] = keyC
        network.hold("192.168.1.40")
        let (model, browse) = try model(network)
        let remote = model.remoteModel!
        try await eventually(10, "the probe of yan-max2") { network.waited.contains("192.168.1.40") }
        #expect(remote.searching)
        browse([service("kid-r36s", key: keyC)], .browsing)
        try await Task.sleep(nanoseconds: 50_000_000)
        network.letGo("192.168.1.40")
        try await eventually(10, "kid-r36s") { remote.found["sc"] == "10.0.8.99" }
        try await eventually(5, "the search to end") { !remote.searching }
    }

    @Test func disconnectingWhileConnectingStopsIt() async throws {
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let tickets = FakePublishServer()
        let gate = DispatchSemaphore(value: 0)
        let (model, _) = try model(network, tickets: tickets) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"):
                gate.wait()
                return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("DELETE", "/lan/v1/session"): return (204, "")
            default: return (200, #"{"device": "gizlet-a1b2", "places": [], "programs": []}"#)
            }
        }
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        #expect(remote.isConnecting("sa"))
        remote.disconnect("sa")
        gate.signal()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(remote.connections["sa"] == nil)
        #expect(tickets["count"] == nil)

        // Opening it again connects afresh.
        remote.open("sa")
        gate.signal()
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }
        #expect(tickets["count"] == "1")
    }

    /// A connected handheld whose first folder listing waits for `gate`; the listings say they are of /a, then /b.
    func connectedWithASlowListing(_ gate: DispatchSemaphore, _ seen: FakePublishServer) async throws -> (AppModel, RemoteModel) {
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let (model, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("DELETE", "/lan/v1/session"): return (204, "")
            case ("GET", "/api/info"): return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "home", "path": "/home"}], "uploads": "/u"}"#)
            case ("GET", "/api/apps"): return (200, #"{"programs": []}"#)
            case ("GET", "/api/list"):
                let n = Int(seen["lists"] ?? "0")!
                seen["lists"] = String(n + 1)
                if n == 0 {
                    gate.wait()
                    return (200, #"{"path": "/a", "entries": [{"name": "same.txt", "dir": false, "size": 1, "modified": "2026-12-10T00:00:00Z"}]}"#)
                }
                return (200, #"{"path": "/b", "entries": [{"name": "same.txt", "dir": false, "size": 2, "modified": "2026-12-10T00:00:00Z"}]}"#)
            case ("POST", "/api/delete"):
                seen["deleted"] = String(decoding: request.body, as: UTF8.self)
                return (200, #"{"deleted": 1}"#)
            default: return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }
        return (model, remote)
    }

    @Test func aSlowListingDoesNotReplaceTheFolderShown() async throws {
        let gate = DispatchSemaphore(value: 0)
        let seen = FakePublishServer()
        let (_, remote) = try await connectedWithASlowListing(gate, seen)
        let first = Task { await remote.list("sa", path: "/a") }
        try await eventually(5, "the first listing asked for") { seen["lists"] == "1" }
        await remote.list("sa", path: "/b")
        #expect(remote.listings["sa"]?.path == "/b")
        gate.signal()
        await first.value
        #expect(remote.listings["sa"]?.path == "/b")
        #expect(remote.folder(of: "sa") == "/b")
        // An entry acts in the folder of the listing it was chosen in, whatever is shown since.
        await remote.delete(["same.txt"], in: "/a", on: "sa")
        let deleted = try JSONSerialization.jsonObject(with: Data(try #require(seen["deleted"]).utf8)) as? [String: [String]]
        #expect(deleted?["paths"] == ["/a/same.txt"])
        #expect(remote.listings["sa"]?.path == "/b")
    }

    @Test func aListingThatArrivesAfterDisconnectingIsDropped() async throws {
        let gate = DispatchSemaphore(value: 0)
        let seen = FakePublishServer()
        let (_, remote) = try await connectedWithASlowListing(gate, seen)
        let first = Task { await remote.list("sa", path: "/a") }
        try await eventually(5, "the listing asked for") { seen["lists"] == "1" }
        remote.disconnect("sa")
        gate.signal()
        await first.value
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(remote.listings["sa"] == nil)
        #expect(remote.folders["sa"] == nil)
        #expect(remote.connections["sa"] == nil)
    }

    @Test func noLocalNetworkPermissionShowsTheBanner() async throws {
        let (model, browse) = try model(FakeLAN())
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && !remote.searching }
        browse([], .denied)
        try await eventually(5, "the banner") { remote.localNetworkDenied }
        browse([], .browsing)
        try await eventually(5, "no banner") { !remote.localNetworkDenied }
    }

    @Test func anAddressTypedInFindsWhicheverHandheldAnswers() async throws {
        let network = FakeLAN()
        network["10.0.9.5"] = keyB
        let (model, _) = try model(network)
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && !remote.searching }
        #expect(await remote.tryAddress("https://10.0.9.5/"))
        #expect(remote.found["sb"] == "10.0.9.5")
        #expect(remote.selected == "sb")
        #expect(model.section == .handhelds)
        #expect(!(await remote.tryAddress("10.0.9.6")))
    }

    @Test func connectsWithATicketAndShowsWhatIsInstalled() async throws {
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let tokens = FakePublishServer()
        let (model, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"):
                let ticket = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any])?["ticket"] as? String
                guard ticket == "ticket(nonce-abcdefghijklmnop)" else { return (401, #"{"code": "ticket", "message": "bad"}"#) }
                tokens["session"] = "lan-token"
                return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("GET", "/api/info"):
                guard request.headers["Authorization"] == "Bearer lan-token" else { return (401, #"{"code": "unauthorized", "message": "no"}"#) }
                return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "home", "path": "/home"}], "uploads": "/data/device/remote-uploads", "system": {"launcher": "v0.6.0", "gizlet_os": true, "storage": []}}"#)
            case ("GET", "/api/apps"):
                guard request.headers["Authorization"] == "Bearer lan-token" else { return (401, #"{"code": "unauthorized", "message": "no"}"#) }
                return (200, #"{"programs": [{"id": "io.gizlet.lights-on", "name": "Lights On", "version": "0.3.2", "kind": "game"}]}"#)
            default: return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        #expect(model.section == .handhelds)
        #expect(remote.selected == "sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }
        #expect(remote.programs["sa"]?.map(\.name) == ["Lights On"])
        #expect(remote.infos["sa"]?.system?.launcher == "v0.6.0")
        #expect(tokens["session"] == "lan-token")

        model.publishModel.signOut()
        #expect(remote.devices.isEmpty)
        #expect(remote.connections.isEmpty)
        #expect(remote.selected == nil)
    }

    /// Connecting reads the channel of each Store install from the handheld and asks the Store for
    /// updates on it; an app installed from a file is not asked about.
    @Test func connectingAsksTheStoreForUpdatesOnEachAppsChannel() async throws {
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let asked = FakePublishServer()
        let updates = #"{"gizlets": [{"repo": "gizlet.io/idy/recettear-rust", "id": "gizlet.io.idy.recettear", "installed": "0.1.1-dev.5", "status": "update", "version": "0.1.1-dev.6", "tag": "v0.1.1-dev.6", "channel": "dev", "package": {"file": "r.gzl", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "size": 10, "sha256": "aa"}}]}"#
        let (model, _) = try model(network, tickets: asked, updates: updates) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("GET", "/api/info"):
                return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "device", "path": "/data/device"}], "uploads": "/u", "system": {"gizlet_os": true, "storage": [], "battery": {"percent": 82, "charging": false}}}"#)
            case ("GET", "/api/apps"):
                return (200, #"{"programs": [{"id": "gizlet.io.idy.recettear", "name": "Recettear", "version": "0.1.1-dev.5", "kind": "game", "source": "gizlet.io/idy/recettear-rust"}, {"id": "io.example.local", "name": "Local", "version": "1.0.0", "kind": "app"}]}"#)
            case ("GET", "/api/file"):
                return (200, #"{"gizlet.io.idy.recettear": {"repo": "gizlet.io/idy/recettear-rust", "repository_id": 1000000000042, "channel": "dev"}}"#)
            default: return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }
        try await eventually(10, "the update") { remote.updates["sa"]?["gizlet.io.idy.recettear"] != nil }
        #expect(remote.updates["sa"]?["gizlet.io.idy.recettear"]?.version == "0.1.1-dev.6")
        #expect(remote.updates["sa"]?["io.example.local"] == nil)
        let program = try #require(remote.programs["sa"]?.first { $0.id == "gizlet.io.idy.recettear" })
        #expect(remote.channel(of: program, on: "sa") == .dev)
        #expect(remote.infos["sa"]?.system?.battery == HandheldInfo.Battery(percent: 82, charging: false))
        // Only the Store install is asked about, on the channel and with the repository id the handheld recorded.
        let body = try #require(asked["updates"])
        #expect(body.contains(#""channel":"dev""#))
        #expect(body.contains(#""repository_id":1000000000042"#))
        #expect(!body.contains("io.example.local"))
    }

    @Test func usbHandheldPrefersUsbAddressAndExposesUnmatchedDevices() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "gizlet.usb.shareInternet") }
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        network["169.254.9.2"] = keyA
        let (model, _) = try model(network)
        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && !remote.searching }
        #expect(remote.found["sa"] == "10.0.8.23")

        let matchedUsb = UsbHandheld(
            id: "if:en7", hostname: "gizlet-a1b2", model: "R36S", signedIn: true,
            keyPrefix: LANKey.prefix(keyA), ipv4: "169.254.9.2", ipv6LL: "fe80::2",
            interfaceName: "en7", sharingInternet: true, connected: true
        )
        let unsignedUsb = UsbHandheld(
            id: "if:en8", hostname: "gizlet-new", model: "R36MAX2", signedIn: false,
            keyPrefix: nil, ipv4: "169.254.10.2", ipv6LL: "fe80::2",
            interfaceName: "en8", sharingInternet: true, connected: true
        )
        remote.usbChanged([matchedUsb, unsignedUsb])

        try await eventually(10, "USB address preferred") { remote.found["sa"] == "169.254.9.2" }
        #expect(remote.usbConnection(for: try #require(remote.device("sa")))?.id == "if:en7")
        #expect(remote.unmatchedUsbHandhelds.map(\.id) == ["if:en8"])

        remote.setShareInternetOverUSB(false)
        #expect(remote.shareInternetOverUSB == false)
        #expect(remote.usbHandhelds.allSatisfy { !$0.sharingInternet })
        remote.setShareInternetOverUSB(true)
        #expect(remote.shareInternetOverUSB == true)
    }

    @Test func theHandheldsPageIsInTheSidebar() {
        #expect(Page(name: "handhelds") == .handhelds)
        #expect(Page.handhelds.title(Localizer(language: .chinese)) == "掌机")
        #expect(!Page.device.contains(.handhelds))
        let l = Localizer(language: .chinese)
        #expect(l.handheldStatus(.onNetwork("10.0.8.23"), lastActive: nil, searching: false) == "在这个网络上 · 10.0.8.23")
        #expect(l.handheldStatus(.accessOff, lastActive: nil, searching: false) == "Wi-Fi 访问已关闭")
        #expect(l.handheldStatus(.needsUpdate, lastActive: nil, searching: false) == "需要更新质子 OS")
    }

    /// Wi-Fi installs (Store, Favorites, and local sideload) upload companion `.gzla` asset packs into
    /// the same remote job folder as the Schema 4 `.gzl` and include `origin.assets` for Store installs.
    @Test func wifiInstallsUploadCompanionAssetsForStoreFavoritesAndLocalSideload() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a valid Schema 4 handheld `.gzl` + companion `.gzla`.
        let assetMetaJSON = #"{"schema": 1, "id": "io.gizlet.sky", "name": "common", "mount": "assets"}"#
        let assetContent: [(String, Data)] = [("asset.json", Data(assetMetaJSON.utf8)), ("bg.png", Data("png-bytes".utf8))]
        let assetSums = assetContent.map { "\(GizletCore.sha256(of: $0.1))  \($0.0)\n" }.joined()
        let assetZip = buildStoredTestZip(assetContent + [("CHECKSUMS", Data(assetSums.utf8))])
        let assetSHA = GizletCore.sha256(of: assetZip)
        let assetMeta = ManifestAsset(name: "common", mount: "assets", size: UInt64(assetZip.count), sha256: assetSHA)

        let manifestStr = #"{"schema": 4, "kind": "app", "id": "io.gizlet.sky", "name": "Sky", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "bin/sky", "assets": [{"name": "common", "mount": "assets", "size": \#(assetMeta.size!), "sha256": "\#(assetSHA)"}]}"#
        let codeContent: [(String, Data)] = [("manifest.json", Data(manifestStr.utf8)), ("bin/sky", Data("#!/bin/sh\necho hi\n".utf8))]
        let codeSums = codeContent.map { "\(GizletCore.sha256(of: $0.1))  \($0.0)\n" }.joined()
        let codeZip = buildStoredTestZip(codeContent + [("CHECKSUMS", Data(codeSums.utf8))])
        let codeSHA = GizletCore.sha256(of: codeZip)

        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var nextUpload = 0
            var uploadPaths: [String: String] = [:]
            var uploaded: [String: Data] = [:]
            var installs: [[String: Any]] = []
        }
        let rec = Recorder()
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let (model, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("GET", "/api/info"):
                return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "device", "path": "/data/device"}], "uploads": "/data/device/remote-uploads", "system": {"gizlet_os": true, "storage": []}}"#)
            case ("GET", "/api/apps"):
                return (200, #"{"programs": []}"#)
            case ("POST", "/api/uploads"):
                let json = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
                let path = json["path"] as? String ?? ""
                let uid = rec.lock.withLock {
                    rec.nextUpload += 1
                    let id = "u\(rec.nextUpload)"
                    rec.uploadPaths[id] = path
                    rec.uploaded[path] = Data()
                    return id
                }
                return (201, #"{"id": "\#(uid)", "path": "\#(path)", "offset": 0}"#)
            case ("PUT", let p) where p.hasPrefix("/api/uploads/"):
                let uid = String(p.dropFirst("/api/uploads/".count))
                let offset = rec.lock.withLock { () -> Int in
                    if let path = rec.uploadPaths[uid] {
                        rec.uploaded[path, default: Data()].append(request.body)
                        return rec.uploaded[path]!.count
                    }
                    return request.body.count
                }
                return (200, #"{"offset": \#(offset), "done": true}"#)
            case ("POST", "/api/install"):
                if let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] {
                    rec.lock.withLock { rec.installs.append(json) }
                }
                return (200, #"{"id": "io.gizlet.sky", "name": "Sky", "version": "1.0.0", "kind": "app", "updated": false, "origin_recorded": true}"#)
            default:
                return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }

        let storeHost = model.site.origin.host!
        let offerJSON = Data("""
            {"repo": "gizlet.io/alice/sky", "repository_id": null, "id": "io.gizlet.sky", "name": "Sky", "kind": "app",
             "version": "1.0.0", "tag": "v1.0.0",
             "package": {"file": "sky.gzl", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "size": \(codeZip.count), "sha256": "\(codeSHA)", "url": "https://\(storeHost)/assets/sky.gzl",
                         "assets": [{"name": "common", "mount": "assets", "file": "io.gizlet.sky-assets-common.gzla", "size": \(assetZip.count), "sha256": "\(assetSHA)", "url": "https://\(storeHost)/assets/common.gzla"}]}}
            """.utf8)
        let binarySession = BinaryStoreProtocol.serve(storeHost) { request in
            switch request.path {
            case "/api/v1/gizlets/gizlet.io/alice/sky/install": return (200, offerJSON)
            case "/assets/sky.gzl": return (200, codeZip)
            case "/assets/common.gzla": return (200, assetZip)
            default: return (404, Data(#"{"error": {"code": "not_found", "message": "no"}}"#.utf8))
            }
        }

        let remote = model.remoteModel!
        defer { model.publishModel.signOut() }
        remote.storeSession = binarySession
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }

        // 1. Store Wi-Fi install (`installStore`) uploads BOTH `.gzl` and `.gzla` into the same job folder + `origin.assets`.
        #expect(await remote.installStore("gizlet.io/alice/sky", channel: .dev, on: "sa"))
        let storeInstall = try #require(rec.lock.withLock { rec.installs.last })
        let storeCodePath = try #require(storeInstall["path"] as? String)
        let storeJobFolder = HandheldPath.parent(storeCodePath)
        let storeCompanionPath = HandheldPath.join(storeJobFolder, "io.gizlet.sky-assets-common.gzla")
        #expect(rec.lock.withLock { rec.uploaded[storeCodePath] } == codeZip)
        #expect(rec.lock.withLock { rec.uploaded[storeCompanionPath] } == assetZip)
        let storeOrigin = try #require(storeInstall["origin"] as? [String: Any])
        let storeOriginAssets = try #require(storeOrigin["assets"] as? [[String: Any]])
        #expect(storeOriginAssets.first?["sha256"] as? String == assetSHA)

        // 2. Favorite Wi-Fi install (`installFavorite`) uploads BOTH cached `.gzl` and cached `.gzla`.
        let favCache = model.handheldModel.cache
        let favDir = favCache.directory.appendingPathComponent("io.gizlet.sky", isDirectory: true)
        try FileManager.default.createDirectory(at: favDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: favCache.assetsDirectory, withIntermediateDirectories: true)
        let favCodeURL = favDir.appendingPathComponent("io.gizlet.sky-1.0.0-aarch64-unknown-linux-gnu-lite.gzl")
        try codeZip.write(to: favCodeURL)
        try assetZip.write(to: favCache.assetURL(sha256: assetSHA))
        let favRecord = CachedHandheldPackage(
            id: "io.gizlet.sky", version: "1.0.0", kind: "app", size: UInt64(codeZip.count), sha256: codeSHA,
            repo: "gizlet.io/alice/sky", repositoryID: nil, channel: .dev,
            assets: [CachedHandheldAsset(name: "common", mount: "assets", file: "io.gizlet.sky-assets-common.gzla",
                                         size: UInt64(assetZip.count), sha256: assetSHA)]
        )
        try writeAtomically(JSONEncoder.sorted.encode(favRecord), to: favDir.appendingPathComponent(favCodeURL.lastPathComponent + ".json"))
        model.setFavorite("io.gizlet.sky", true)
        model.handheldModel.refresh(force: true)
        #expect(model.handheldModel.packages["io.gizlet.sky"]?.url != nil)
        await remote.installFavorite("io.gizlet.sky", on: "sa")
        let favInstall = try #require(rec.lock.withLock { rec.installs.last })
        let favCodePath = try #require(favInstall["path"] as? String)
        let favCompanionPath = HandheldPath.join(HandheldPath.parent(favCodePath), "io.gizlet.sky-assets-common.gzla")
        #expect(rec.lock.withLock { rec.uploaded[favCompanionPath] } == assetZip)

        // 3. Local file Wi-Fi sideload (`install(url, on:)`) discovers and uploads sibling `.gzla`.
        let localCodeURL = dir.appendingPathComponent("sky-local.gzl")
        let localAssetURL = dir.appendingPathComponent("io.gizlet.sky-assets-common.gzla")
        try codeZip.write(to: localCodeURL)
        try assetZip.write(to: localAssetURL)
        await remote.install(localCodeURL, on: "sa")
        let localInstall = try #require(rec.lock.withLock { rec.installs.last })
        let localCodePath = try #require(localInstall["path"] as? String)
        let localCompanionPath = HandheldPath.join(HandheldPath.parent(localCodePath), "io.gizlet.sky-assets-common.gzla")
        #expect(rec.lock.withLock { rec.uploaded[localCompanionPath] } == assetZip)
    }

    @Test("Schema 5 LAN install never copies download=false local slots and only uploads selected optional DLCs")
    func schemaFiveLANInstallSkipsLocalSlotsAndRespectsSelectedOptionalDLCs() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("gizlet-lan-s5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func makePack(name: String, mount: String, payload: String) -> (Data, String) {
            let meta = #"{"schema": 1, "id": "io.gizlet.s5lan", "name": "\#(name)", "mount": "\#(mount)"}"#
            let content: [(String, Data)] = [("asset.json", Data(meta.utf8)), ("data.bin", Data(payload.utf8))]
            let sums = content.map { "\(GizletCore.sha256(of: $0.1))  \($0.0)\n" }.joined()
            let zip = buildStoredTestZip(content + [("CHECKSUMS", Data(sums.utf8))])
            return (zip, GizletCore.sha256(of: zip))
        }
        let (baseZip, baseSHA) = makePack(name: "base", mount: "assets/base", payload: "base-bytes")
        let (voiceZip, voiceSHA) = makePack(name: "voice", mount: "assets/voice", payload: "voice-bytes")

        let manifestStr = #"{"schema": 5, "kind": "app", "id": "io.gizlet.s5lan", "name": "S5 LAN", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "bin/app", "assets": [{"name": "base", "mount": "assets/base", "kind": "dir", "download": true, "required": true, "size": \#(baseZip.count), "sha256": "\#(baseSHA)"}, {"name": "voice", "mount": "assets/voice", "kind": "dir", "download": true, "required": false, "size": \#(voiceZip.count), "sha256": "\#(voiceSHA)"}, {"name": "localrom", "mount": "roms/game.gba", "kind": "file", "download": false, "required": false}]}"#
        let codeContent: [(String, Data)] = [("manifest.json", Data(manifestStr.utf8)), ("bin/app", Data("#!/bin/sh\necho hi\n".utf8))]
        let codeSums = codeContent.map { "\(GizletCore.sha256(of: $0.1))  \($0.0)\n" }.joined()
        let codeZip = buildStoredTestZip(codeContent + [("CHECKSUMS", Data(codeSums.utf8))])
        let codeSHA = GizletCore.sha256(of: codeZip)

        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var nextUpload = 0
            var uploadPaths: [String: String] = [:]
            var uploaded: [String: Data] = [:]
        }
        let rec = Recorder()
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let (model, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("GET", "/api/info"):
                return (200, #"{"device": "gizlet-s5", "places": [{"id": "device", "path": "/data/device"}], "uploads": "/data/device/remote-uploads", "system": {"gizlet_os": true, "storage": []}}"#)
            case ("GET", "/api/apps"):
                return (200, #"{"programs": []}"#)
            case ("POST", "/api/uploads"):
                let json = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
                let path = json["path"] as? String ?? ""
                let uid = rec.lock.withLock {
                    rec.nextUpload += 1
                    let id = "u\(rec.nextUpload)"
                    rec.uploadPaths[id] = path
                    rec.uploaded[path] = Data()
                    return id
                }
                return (201, #"{"id": "\#(uid)", "path": "\#(path)", "offset": 0}"#)
            case ("PUT", let p) where p.hasPrefix("/api/uploads/"):
                let uid = String(p.dropFirst("/api/uploads/".count))
                let offset = rec.lock.withLock { () -> Int in
                    if let path = rec.uploadPaths[uid] {
                        rec.uploaded[path, default: Data()].append(request.body)
                        return rec.uploaded[path]!.count
                    }
                    return request.body.count
                }
                return (200, #"{"offset": \#(offset), "done": true}"#)
            case ("POST", "/api/install"):
                return (200, #"{"id": "io.gizlet.s5lan", "name": "S5 LAN", "version": "1.0.0", "kind": "app", "updated": false, "origin_recorded": true}"#)
            default:
                return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }

        let favCache = model.handheldModel.cache
        let favDir = favCache.directory.appendingPathComponent("io.gizlet.s5lan", isDirectory: true)
        try FileManager.default.createDirectory(at: favDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: favCache.assetsDirectory, withIntermediateDirectories: true)
        let favCodeURL = favDir.appendingPathComponent("io.gizlet.s5lan-1.0.0-aarch64-unknown-linux-gnu-lite.gzl")
        try codeZip.write(to: favCodeURL)
        try baseZip.write(to: favCache.assetURL(sha256: baseSHA))
        try voiceZip.write(to: favCache.assetURL(sha256: voiceSHA))
        let favRecord = CachedHandheldPackage(
            id: "io.gizlet.s5lan", version: "1.0.0", kind: "app", size: UInt64(codeZip.count), sha256: codeSHA,
            repo: "gizlet.io/alice/s5lan", repositoryID: nil, channel: .stable,
            assets: [
                CachedHandheldAsset(name: "base", kind: .dir, mount: "assets/base", download: true, required: true,
                                    file: "io.gizlet.s5lan-assets-base.gzla", size: UInt64(baseZip.count), sha256: baseSHA),
                CachedHandheldAsset(name: "voice", kind: .dir, mount: "assets/voice", download: true, required: false,
                                    file: "io.gizlet.s5lan-assets-voice.gzla", size: UInt64(voiceZip.count), sha256: voiceSHA),
                CachedHandheldAsset(name: "localrom", kind: .file, mount: "roms/game.gba", download: false, required: false,
                                    file: "", size: 0, sha256: ""),
            ]
        )
        try writeAtomically(JSONEncoder.sorted.encode(favRecord), to: favDir.appendingPathComponent(favCodeURL.lastPathComponent + ".json"))
        model.setFavorite("io.gizlet.s5lan", true)
        model.handheldModel.refresh(force: true)

        let remote = model.remoteModel!
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }

        // 1. Default installFavorite uploads ONLY `base` (skips unchecked optional `voice` and never uploads `localrom`).
        await remote.installFavorite("io.gizlet.s5lan", on: "sa")
        let firstUploaded = rec.lock.withLock { Array(rec.uploaded.keys) }
        #expect(firstUploaded.contains { $0.hasSuffix("io.gizlet.s5lan-assets-base.gzla") })
        #expect(!firstUploaded.contains { $0.hasSuffix("io.gizlet.s5lan-assets-voice.gzla") })
        #expect(!firstUploaded.contains { $0.contains("localrom") })

        // 2. Selecting optional `voice` uploads BOTH `base` and `voice`, still never touching `localrom`.
        rec.lock.withLock { rec.uploaded.removeAll() }
        await remote.installFavorite("io.gizlet.s5lan", selectedOptionalAssets: ["voice"], on: "sa")
        let secondUploaded = rec.lock.withLock { Array(rec.uploaded.keys) }
        #expect(secondUploaded.contains { $0.hasSuffix("io.gizlet.s5lan-assets-base.gzla") })
        #expect(secondUploaded.contains { $0.hasSuffix("io.gizlet.s5lan-assets-voice.gzla") })
        #expect(!secondUploaded.contains { $0.contains("localrom") })
    }

    @Test("Regression P1 #3: Wi-Fi update preserves installed optional DLC without downloading unchecked optional DLC or local slots")
    func wifiUpdatePreservesInstalledOptionalDLCWithoutDownloadingUncheckedDLC() async throws {
        func makePack(name: String, mount: String, payload: String) -> (Data, String) {
            let meta = #"{"schema": 1, "id": "io.gizlet.s5upd", "name": "\#(name)", "mount": "\#(mount)"}"#
            let content: [(String, Data)] = [("asset.json", Data(meta.utf8)), ("data.bin", Data(payload.utf8))]
            let sums = content.map { "\(GizletCore.sha256(of: $0.1))  \($0.0)\n" }.joined()
            let zip = buildStoredTestZip(content + [("CHECKSUMS", Data(sums.utf8))])
            return (zip, GizletCore.sha256(of: zip))
        }
        let (baseZip, baseSHA) = makePack(name: "base", mount: "assets/base", payload: "base-v2")
        let (voiceZip, voiceSHA) = makePack(name: "voice", mount: "assets/voice", payload: "voice-v2")
        let (musicZip, musicSHA) = makePack(name: "music", mount: "assets/music", payload: "music-v2")

        let manifestV2 = #"{"schema": 5, "kind": "app", "id": "io.gizlet.s5upd", "name": "S5 Update", "version": "1.1.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "bin/app", "assets": [{"name": "base", "mount": "assets/base", "kind": "dir", "download": true, "required": true, "size": \#(baseZip.count), "sha256": "\#(baseSHA)"}, {"name": "voice", "mount": "assets/voice", "kind": "dir", "download": true, "required": false, "size": \#(voiceZip.count), "sha256": "\#(voiceSHA)"}, {"name": "music", "mount": "assets/music", "kind": "dir", "download": true, "required": false, "size": \#(musicZip.count), "sha256": "\#(musicSHA)"}, {"name": "localrom", "mount": "roms/game.gba", "kind": "file", "download": false, "required": false}]}"#
        let codeContent: [(String, Data)] = [("manifest.json", Data(manifestV2.utf8)), ("bin/app", Data("#!/bin/sh\necho v2\n".utf8))]
        let codeSums = codeContent.map { "\(GizletCore.sha256(of: $0.1))  \($0.0)\n" }.joined()
        let codeZip = buildStoredTestZip(codeContent + [("CHECKSUMS", Data(codeSums.utf8))])
        let codeSHA = GizletCore.sha256(of: codeZip)

        final class Recorder: @unchecked Sendable {
            let lock = NSLock()
            var nextUpload = 0
            var uploadPaths: [String: String] = [:]
            var uploaded: [String: Data] = [:]
            var installs: [[String: Any]] = []
            var fetchedStorePaths: [String] = []
        }
        let rec = Recorder()
        let network = FakeLAN()
        network["10.0.8.23"] = keyA

        let updatesJSON = #"{"gizlets": [{"repo": "gizlet.io/alice/s5upd", "id": "io.gizlet.s5upd", "installed": "1.0.0", "status": "update", "version": "1.1.0", "tag": "v1.1.0", "channel": "stable", "package": {"file": "s5upd.gzl", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "size": \#(codeZip.count), "sha256": "\#(codeSHA)"}}]}"#
        let (model, _) = try model(network, updates: updatesJSON) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("GET", "/api/info"):
                return (200, #"{"device": "gizlet-s5", "places": [{"id": "device", "path": "/data/device"}], "uploads": "/data/device/remote-uploads", "system": {"gizlet_os": true, "storage": []}}"#)
            case ("GET", "/api/apps"):
                return (200, #"{"programs": [{"id": "io.gizlet.s5upd", "name": "S5 Update", "version": "1.0.0", "kind": "app", "source": "gizlet.io/alice/s5upd"}]}"#)
            case ("GET", "/api/file"):
                return (200, #"{"io.gizlet.s5upd": {"repo": "gizlet.io/alice/s5upd", "channel": "stable"}}"#)
            case ("GET", "/api/list"):
                // Handheld has required `base` and optional `voice` installed (and NOT `music`).
                return (200, #"{"path": "/data/device/packages/apps/io.gizlet.s5upd/.gizlet/assets", "entries": [{"name": "base.CHECKSUMS", "dir": false, "size": 120}, {"name": "voice.CHECKSUMS", "dir": false, "size": 95}], "readonly": false}"#)
            case ("POST", "/api/uploads"):
                let json = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
                let path = json["path"] as? String ?? ""
                let uid = rec.lock.withLock {
                    rec.nextUpload += 1
                    let id = "u\(rec.nextUpload)"
                    rec.uploadPaths[id] = path
                    rec.uploaded[path] = Data()
                    return id
                }
                return (201, #"{"id": "\#(uid)", "path": "\#(path)", "offset": 0}"#)
            case ("PUT", let p) where p.hasPrefix("/api/uploads/"):
                let uid = String(p.dropFirst("/api/uploads/".count))
                let offset = rec.lock.withLock { () -> Int in
                    if let path = rec.uploadPaths[uid] {
                        rec.uploaded[path, default: Data()].append(request.body)
                        return rec.uploaded[path]!.count
                    }
                    return request.body.count
                }
                return (200, #"{"offset": \#(offset), "done": true}"#)
            case ("POST", "/api/install"):
                if let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] {
                    rec.lock.withLock { rec.installs.append(json) }
                }
                return (200, #"{"id": "io.gizlet.s5upd", "name": "S5 Update", "version": "1.1.0", "kind": "app", "updated": true, "origin_recorded": true}"#)
            default:
                return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }

        let storeHost = model.site.origin.host!
        let offerJSON = Data("""
            {"repo": "gizlet.io/alice/s5upd", "repository_id": null, "id": "io.gizlet.s5upd", "name": "S5 Update", "kind": "app",
             "version": "1.1.0", "tag": "v1.1.0",
             "package": {"file": "s5upd.gzl", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "size": \(codeZip.count), "sha256": "\(codeSHA)", "url": "https://\(storeHost)/assets/s5upd.gzl",
                         "assets": [
                           {"name": "base", "mount": "assets/base", "kind": "dir", "download": true, "required": true, "file": "io.gizlet.s5upd-assets-base.gzla", "size": \(baseZip.count), "sha256": "\(baseSHA)", "url": "https://\(storeHost)/assets/base.gzla"},
                           {"name": "voice", "mount": "assets/voice", "kind": "dir", "download": true, "required": false, "file": "io.gizlet.s5upd-assets-voice.gzla", "size": \(voiceZip.count), "sha256": "\(voiceSHA)", "url": "https://\(storeHost)/assets/voice.gzla"},
                           {"name": "music", "mount": "assets/music", "kind": "dir", "download": true, "required": false, "file": "io.gizlet.s5upd-assets-music.gzla", "size": \(musicZip.count), "sha256": "\(musicSHA)", "url": "https://\(storeHost)/assets/music.gzla"},
                           {"name": "localrom", "mount": "roms/game.gba", "kind": "file", "download": false, "required": false}
                         ]}}
            """.utf8)
        let binarySession = BinaryStoreProtocol.serve(storeHost) { request in
            rec.lock.withLock { rec.fetchedStorePaths.append(request.path) }
            switch request.path {
            case "/api/v1/updates": return (200, Data(updatesJSON.utf8))
            case "/api/v1/gizlets/gizlet.io/alice/s5upd/install": return (200, offerJSON)
            case "/assets/s5upd.gzl": return (200, codeZip)
            case "/assets/base.gzla": return (200, baseZip)
            case "/assets/voice.gzla": return (200, voiceZip)
            case "/assets/music.gzla": return (200, musicZip)
            default: return (404, Data(#"{"error": {"code": "not_found", "message": "no"}}"#.utf8))
            }
        }

        let remote = model.remoteModel!
        defer { model.publishModel.signOut() }
        remote.storeSession = binarySession
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }
        try await eventually(10, "updates") { remote.updates["sa"]?["io.gizlet.s5upd"] != nil }

        let program = try #require(remote.programs["sa"]?.first(where: { $0.id == "io.gizlet.s5upd" }))
        await remote.update(program, on: "sa")

        let uploadedPaths = rec.lock.withLock { Array(rec.uploaded.keys) }
        #expect(uploadedPaths.contains { $0.hasSuffix("io.gizlet.s5upd-assets-base.gzla") })
        #expect(uploadedPaths.contains { $0.hasSuffix("io.gizlet.s5upd-assets-voice.gzla") })
        #expect(!uploadedPaths.contains { $0.hasSuffix("io.gizlet.s5upd-assets-music.gzla") })
        #expect(!uploadedPaths.contains { $0.contains("localrom") })
        #expect(!rec.lock.withLock { rec.fetchedStorePaths }.contains("/assets/music.gzla"))

        // Verify POST /api/install `origin.assets` records ONLY installed hosted packs (`base`, `voice`).
        let installReq = try #require(rec.lock.withLock { rec.installs.last })
        let origin = try #require(installReq["origin"] as? [String: Any])
        let originAssets = try #require(origin["assets"] as? [[String: Any]])
        #expect(originAssets.compactMap { $0["name"] as? String } == ["base", "voice"])
    }

    @Test func removingADeviceDropsItLocallyClosesItsSessionAndReturnsToTheList() async throws {
        let root = try scratchRoot()
        let host = "p\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(12)).test"
        setenv("GIZLET_MIRROR", "https://\(host)", 1)
        defer { unsetenv("GIZLET_MIRROR") }
        let removedLock = NSLock()
        var removedIDs: [String] = []
        var deleteStatus = 204
        let model = AppModel(root: root, tokens: MemoryTokenStore("tok"))
        model.update { $0.language = .english }
        let publish = model.publishModel!
        publish.session = PublishSiteProtocol.serve(host) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me"): return (200, #"{"user": {"name": "Yan", "handle": "yan"}}"#)
            case ("GET", "/api/v1/hosted"): return (200, #"{"gizlets": []}"#)
            case ("GET", "/api/v1/me/devices"):
                let ids = removedLock.withLock { Set(removedIDs) }
                let items = [
                    ("sa", !ids.contains("sa"), #"{"id": "sa", "client_id": "gizlet-os", "name": "gizlet-a1b2", "model": "R36S", "os_version": "0.6.0", "lan": {"key": "\#(keyA)", "host": "gizlet-a1b2", "addresses": ["10.0.8.23"], "access": true}}"#),
                    ("sb", !ids.contains("sb"), #"{"id": "sb", "client_id": "gizlet-os", "name": "yan-max2", "model": "R36MAX2", "os_version": "0.6.0"}"#),
                ].filter(\.1).map(\.2).joined(separator: ",")
                return (200, #"{"devices": [\#(items)]}"#)
            case ("DELETE", "/api/v1/me/devices/sa"):
                let status = removedLock.withLock { () -> Int in
                    if deleteStatus == 204 { removedIDs.append("sa") }
                    return deleteStatus
                }
                return status == 204 ? (204, "") : (status, #"{"error": {"code": "server", "message": "boom"}}"#)
            case ("DELETE", "/api/v1/me/devices/sb"):
                return (404, #"{"error": {"code": "not_found", "message": "no such device"}}"#)
            default: return (404, #"{"error": {"code": "not_found", "message": "no"}}"#)
            }
        }
        publish.openInBrowser = { _ in }
        publish.notify = { _, _ in }
        let remote = model.remoteModel!
        remote.makeBrowser = { _ in nil }
        remote.makeUsbMonitor = { _, _, _ in nil }
        remote.probe = { _, _ in .none }
        remote.start()
        publish.start()
        try await eventually(10, "the list") { remote.loaded && !remote.searching }
        #expect(remote.devices.map(\.id) == ["sa", "sb"])

        // A server failure keeps the device listed and selected with an error note.
        remote.selected = "sa"
        removedLock.withLock { deleteStatus = 500 }
        #expect(!(await remote.removeDevice("sa")))
        #expect(remote.selected == "sa")
        #expect(remote.devices.map(\.id) == ["sa", "sb"])
        #expect(remote.notes["sa"]?.kind == .failure)

        // Success removes the device immediately, returns to the list, and refreshes from server.
        removedLock.withLock { deleteStatus = 204 }
        #expect(await remote.removeDevice("sa"))
        #expect(remote.selected == nil)
        #expect(remote.devices.map(\.id) == ["sb"])
        #expect(remote.listNote?.kind == .success)
        #expect(remote.notes["sa"] == nil)
        try await eventually(10, "refresh finished") { !remote.searching }
        #expect(remote.devices.map(\.id) == ["sb"])

        // A 404 (already removed on gizlet.io) also clears the device locally.
        remote.selected = "sb"
        #expect(await remote.removeDevice("sb"))
        #expect(remote.selected == nil)
        #expect(remote.devices.isEmpty)
    }

    @Test func remoteInstallAndSystemUpdateSwitchToIndeterminateInstallingStageWhileHandheldApplies() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let gzl = dir.appendingPathComponent("wiliwili.gzl")
        try Data(repeating: 0x42, count: 4096).write(to: gzl)
        let launcher = dir.appendingPathComponent("launcher.gizlet")
        try Data(repeating: 0x55, count: 2048).write(to: launcher)

        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let state = FakePublishServer()
        let installGate = DispatchSemaphore(value: 0)
        let systemGate = DispatchSemaphore(value: 0)

        let (appModel, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("DELETE", "/lan/v1/session"): return (204, "")
            case ("GET", "/api/info"):
                return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "device", "path": "/data/device"}], "uploads": "/data/device/remote-uploads", "system": {"launcher": "v0.34.0", "gizlet_os": true, "storage": []}}"#)
            case ("GET", "/api/apps"): return (200, #"{"programs": []}"#)
            case ("POST", "/api/uploads"):
                let path = ((try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any])?["path"] as? String ?? "/u/f"
                return (201, #"{"id": "u1", "path": "\#(path)", "offset": 0}"#)
            case ("PUT", let path) where path.hasPrefix("/api/uploads/"):
                return (200, #"{"offset": \#(request.body.count), "done": true}"#)
            case ("POST", "/api/install"):
                state["installEntered"] = "1"
                installGate.wait()
                return (200, #"{"id": "io.example.wiliwili", "name": "wiliwili", "version": "1.0.0", "kind": "app", "updated": false}"#)
            case ("POST", "/api/system/launcher"):
                state["systemEntered"] = "1"
                systemGate.wait()
                return (200, #"{"output": "Launcher updated."}"#)
            default:
                return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }
        let remote = appModel.remoteModel!
        try await eventually(10, "the list") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }

        let installTask = Task { await remote.install(gzl, on: "sa") }
        try await eventually(10, "POST /api/install entered") { state["installEntered"] == "1" }
        try await eventually(10, "transfer switched to installing stage") {
            remote.transfers["sa"] == RemoteModel.Transfer(title: "Installing wiliwili.gzl on the handheld…", fraction: nil)
        }
        installGate.signal()
        await installTask.value
        #expect(remote.transfers["sa"] == nil)
        #expect(remote.notes["sa"]?.kind == .success)

        let systemTask = Task { await remote.updateSystem(from: launcher, on: "sa") }
        try await eventually(10, "POST /api/system/launcher entered") { state["systemEntered"] == "1" }
        try await eventually(10, "transfer switched to applying stage") {
            remote.transfers["sa"] == RemoteModel.Transfer(title: "Applying launcher.gizlet on the handheld…", fraction: nil)
        }
        systemGate.signal()
        await systemTask.value
        #expect(remote.transfers["sa"] == nil)
        #expect(remote.notes["sa"]?.kind == .success)
    }

    @Test func silentInfoPollingUpdatesBatteryAndStorageWithoutSurfacingTransientErrors() async throws {
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let state = FakePublishServer()
        state["battery"] = "80"
        state["charging"] = "false"
        state["free"] = "5000"
        let (model, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("DELETE", "/lan/v1/session"): return (204, "")
            case ("GET", "/api/apps"): return (200, #"{"programs": []}"#)
            case ("GET", "/api/info"):
                if state["failInfo"] == "1" {
                    return (503, #"{"code": "unavailable", "message": "busy"}"#)
                }
                let battery = state["battery"] ?? "80"
                let charging = state["charging"] ?? "false"
                let free = state["free"] ?? "5000"
                return (200, #"{"device": "gizlet-a1b2", "places": [], "uploads": "/u", "system": {"gizlet_os": true, "storage": [{"id": "data", "path": "/data", "fs": "ext4", "free": \#(free), "total": 8000}], "battery": {"percent": \#(battery), "charging": \#(charging)}}}"#)
            default:
                return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }
        let remote = model.remoteModel!
        try await eventually(10, "found") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }
        #expect(remote.infos["sa"]?.system?.battery == HandheldInfo.Battery(percent: 80, charging: false))
        #expect(remote.infos["sa"]?.system?.storage.first?.free == 5000)

        state["battery"] = "87"
        state["charging"] = "true"
        state["free"] = "4200"
        await remote.refreshInfoSilently("sa")
        #expect(remote.infos["sa"]?.system?.battery == HandheldInfo.Battery(percent: 87, charging: true))
        #expect(remote.infos["sa"]?.system?.storage.first?.free == 4200)
        #expect(remote.notes["sa"] == nil)

        // Transient failure during background polling keeps the connection and previous info intact.
        state["failInfo"] = "1"
        await remote.refreshInfoSilently("sa")
        #expect(remote.connections["sa"] == .connected)
        #expect(remote.infos["sa"]?.system?.battery == HandheldInfo.Battery(percent: 87, charging: true))
        #expect(remote.notes["sa"] == nil)
    }

    @Test func handheldLogsSupportClearCheckpointAndSourceSwitching() async throws {
        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let state = FakePublishServer()
        state["journal"] = "line 1\nline 2\n"
        state["session"] = "[launcher] ready\n"
        let (model, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("DELETE", "/lan/v1/session"): return (204, "")
            case ("GET", "/api/info"): return (200, #"{"device": "gizlet-a1b2", "places": [], "uploads": "/u"}"#)
            case ("GET", "/api/apps"): return (200, #"{"programs": []}"#)
            case ("GET", "/api/logs"):
                let unit = request.url
                    .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "unit" }?.value }
                    ?? "*"
                state["lastUnit"] = unit
                return (200, unit == HandheldLogs.sessionUnit ? (state["session"] ?? "") : (state["journal"] ?? ""))
            default:
                return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }
        let remote = model.remoteModel!
        try await eventually(10, "found") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }

        await remote.loadLogs(on: "sa")
        #expect(state["lastUnit"] == "*")
        #expect(remote.handheldLogState(for: "sa").text == "line 1\nline 2")

        // Clearing hides old lines; refreshing without new entries stays empty.
        remote.clearLogs(on: "sa")
        #expect(remote.handheldLogState(for: "sa").text == "")
        await remote.loadLogs(on: "sa")
        #expect(remote.handheldLogState(for: "sa").text == "")

        // New lines emitted after clear appear alone on refresh.
        state["journal"] = "line 1\nline 2\nline 3\nline 4\n"
        await remote.loadLogs(on: "sa")
        #expect(remote.handheldLogState(for: "sa").text == "line 3\nline 4")

        // Switching source to `session` resets the checkpoint and loads launcher/app console output.
        remote.setLogUnit(HandheldLogs.sessionUnit, for: "sa")
        try await eventually(10, "session logs loaded") {
            remote.handheldLogState(for: "sa").text == "[launcher] ready"
        }
        #expect(state["lastUnit"] == "session")
        #expect(remote.handheldLogState(for: "sa").clearedSnapshot == nil)
    }

    @Test func recursiveFolderUploadCreatesEmptyDirsSkipsJunkAndResolvesConflictsInBatch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-upload-\(UUID().uuidString)", isDirectory: true)
        let pack = dir.appendingPathComponent("Games", isDirectory: true)
        try FileManager.default.createDirectory(at: pack.appendingPathComponent("Saves"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pack.appendingPathComponent("EmptyDir"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = pack.appendingPathComponent("a.bin")
        let fileB = pack.appendingPathComponent("b.bin")
        let fileC = pack.appendingPathComponent("Saves/c.sav")
        let junk = pack.appendingPathComponent(".DS_Store")
        try Data("new-a".utf8).write(to: fileA)
        try Data("new-b".utf8).write(to: fileB)
        try Data("new-c".utf8).write(to: fileC)
        try Data("junk".utf8).write(to: junk)

        final class UploadMockState: @unchecked Sendable {
            private let lock = NSLock()
            var existingFiles: [String: Data] = [
                "/media/tf1/Games/a.bin": Data("old-a".utf8),
                "/media/tf1/Games/b.bin": Data("old-b".utf8),
            ]
            var createdDirs: Set<String> = ["/", "/media", "/media/tf1"]
            var uploadTargets: [String: String] = [:]
            var uploadBuffers: [String: Data] = [:]
            var uploadCounter = 0

            func withLock<T>(_ body: (UploadMockState) -> T) -> T {
                lock.withLock { body(self) }
            }
        }
        let mock = UploadMockState()

        let network = FakeLAN()
        network["10.0.8.23"] = keyA

        let (appModel, _) = try model(network) { request in
            mock.withLock { s in
                switch (request.method, request.path) {
                case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
                case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
                case ("DELETE", "/lan/v1/session"): return (204, "")
                case ("GET", "/api/info"):
                    return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "tf1", "path": "/media/tf1"}], "uploads": "/data/device/remote-uploads", "system": {"launcher": "v0.40.0", "gizlet_os": true, "storage": []}}"#)
                case ("GET", "/api/apps"): return (200, #"{"programs": []}"#)
                case ("GET", "/api/list"):
                    let path = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value } ?? "/media/tf1"
                    return (200, #"{"path": "\#(path)", "entries": []}"#)
                case ("POST", "/api/mkdir"):
                    let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                    let path = json?["path"] as? String ?? ""
                    if s.createdDirs.contains(path) || s.existingFiles[path] != nil {
                        return (409, #"{"code": "exists", "message": "already exists"}"#)
                    }
                    s.createdDirs.insert(path)
                    return (200, "{}")
                case ("POST", "/api/uploads"):
                    let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                    let path = json?["path"] as? String ?? ""
                    let replace = json?["replace"] as? Bool ?? false
                    if s.existingFiles[path] != nil && !replace {
                        return (409, #"{"code": "exists", "message": "already exists"}"#)
                    }
                    s.uploadCounter += 1
                    let uid = "u\(s.uploadCounter)"
                    s.uploadTargets[uid] = path
                    s.uploadBuffers[uid] = Data()
                    return (201, #"{"id": "\#(uid)", "path": "\#(path)", "offset": 0}"#)
                case ("PUT", let p) where p.hasPrefix("/api/uploads/"):
                    let uid = String(p.dropFirst("/api/uploads/".count))
                    guard let target = s.uploadTargets[uid] else { return (404, #"{"code": "not_found"}"#) }
                    s.uploadBuffers[uid, default: Data()].append(request.body)
                    let data = s.uploadBuffers[uid]!
                    s.existingFiles[target] = data
                    return (200, #"{"offset": \#(data.count), "done": true}"#)
                default:
                    return (404, #"{"code": "not_found", "message": "no"}"#)
                }
            }
        }

        let remote = appModel.remoteModel!
        try await eventually(10, "found") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }

        // First conflict (`a.bin`) returns `.skip`; second (`b.bin`) returns `.replaceAll`.
        var promptedPaths: [String] = []
        remote.resolveConflict = { prompt in
            promptedPaths.append(prompt.remotePath)
            if prompt.fileName == "a.bin" { return .skip }
            return .replaceAll
        }

        await remote.upload([pack], into: "/media/tf1", on: "sa")

        #expect(remote.transfers["sa"] == nil)
        #expect(promptedPaths == ["/media/tf1/Games/a.bin", "/media/tf1/Games/b.bin"])
        let finalFiles = mock.withLock { $0.existingFiles }
        let finalDirs = mock.withLock { $0.createdDirs }
        #expect(finalFiles["/media/tf1/Games/a.bin"] == Data("old-a".utf8))
        #expect(finalFiles["/media/tf1/Games/b.bin"] == Data("new-b".utf8))
        #expect(finalFiles["/media/tf1/Games/Saves/c.sav"] == Data("new-c".utf8))
        #expect(finalFiles["/media/tf1/Games/.DS_Store"] == nil)
        #expect(finalDirs.contains("/media/tf1/Games/EmptyDir"))
        #expect(remote.notes["sa"]?.kind == .success)

        // Now test `.skipAll`: should prompt only ONCE for the first conflict and skip the remaining conflict silently.
        promptedPaths.removeAll()
        remote.resolveConflict = { prompt in
            promptedPaths.append(prompt.remotePath)
            return .skipAll
        }
        await remote.upload([pack], into: "/media/tf1", on: "sa")
        #expect(promptedPaths.count == 1)
    }

    @Test func cancellingAtConflictPromptAfterPartialWritesRefreshesListingAndFreeSpace() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-cancel-refresh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = dir.appendingPathComponent("01-fresh.bin")
        let second = dir.appendingPathComponent("02-exists.bin")
        try Data("fresh-bytes".utf8).write(to: first)
        try Data("conflict-bytes".utf8).write(to: second)

        final class MockState: @unchecked Sendable {
            private let lock = NSLock()
            var existing: Set<String> = ["/media/tf1/02-exists.bin"]
            var uploadTargets: [String: String] = [:]
            var uploadCounter = 0
            var freeBytes: UInt64 = 10_000
            var listCalls = 0

            func withLock<T>(_ body: (MockState) -> T) -> T { lock.withLock { body(self) } }
        }
        let mock = MockState()

        let network = FakeLAN()
        network["10.0.8.23"] = keyA

        let (appModel, _) = try model(network) { request in
            mock.withLock { s in
                switch (request.method, request.path) {
                case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
                case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
                case ("DELETE", "/lan/v1/session"): return (204, "")
                case ("GET", "/api/info"):
                    return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "tf1", "path": "/media/tf1"}], "uploads": "/data/device/remote-uploads", "system": {"launcher": "v0.40.0", "gizlet_os": true, "storage": [{"id": "tf1", "path": "/media/tf1", "fs": "exfat", "free": \#(s.freeBytes), "total": 20000}]}}"#)
                case ("GET", "/api/apps"): return (200, #"{"programs": []}"#)
                case ("GET", "/api/list"):
                    s.listCalls += 1
                    let entriesJSON = s.existing.sorted().map { path -> String in
                        let name = (path as NSString).lastPathComponent
                        return #"{"name": "\#(name)", "dir": false, "size": 11}"#
                    }.joined(separator: ",")
                    return (200, #"{"path": "/media/tf1", "free": \#(s.freeBytes), "entries": [\#(entriesJSON)]}"#)
                case ("POST", "/api/uploads"):
                    let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                    let path = json?["path"] as? String ?? ""
                    if s.existing.contains(path) {
                        return (409, #"{"code": "exists", "message": "already exists"}"#)
                    }
                    s.uploadCounter += 1
                    let uid = "u\(s.uploadCounter)"
                    s.uploadTargets[uid] = path
                    return (201, #"{"id": "\#(uid)", "path": "\#(path)", "offset": 0}"#)
                case ("PUT", let p) where p.hasPrefix("/api/uploads/"):
                    let uid = String(p.dropFirst("/api/uploads/".count))
                    guard let target = s.uploadTargets[uid] else { return (404, #"{"code": "not_found"}"#) }
                    s.existing.insert(target)
                    s.freeBytes = 9_000
                    return (200, #"{"offset": \#(request.body.count), "done": true}"#)
                default:
                    return (404, #"{"code": "not_found", "message": "no"}"#)
                }
            }
        }

        let remote = appModel.remoteModel!
        try await eventually(10, "found") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }
        await remote.list("sa", path: "/media/tf1")
        #expect(remote.listings["sa"]?.entries.map(\.name) == ["02-exists.bin"])

        remote.resolveConflict = { _ in .cancel }
        await remote.upload([first, second], into: "/media/tf1", on: "sa")

        try await eventually(10, "listing refreshed after conflict cancel") {
            remote.listings["sa"]?.entries.map(\.name).sorted() == ["01-fresh.bin", "02-exists.bin"]
                && remote.infos["sa"]?.system?.storage.first?.free == 9_000
        }
    }

    @Test func cancellingUploadPropagatesCancellationDuringFolderScan() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-cancel-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        final class ScanProbe: @unchecked Sendable {
            private let lock = NSLock()
            private var _started = false
            private var _sawCancel = false
            var started: Bool { lock.withLock { _started } }
            var sawCancel: Bool { lock.withLock { _sawCancel } }
            func markStarted() { lock.withLock { _started = true } }
            func markSawCancel() { lock.withLock { _sawCancel = true } }
        }
        let probe = ScanProbe()

        let network = FakeLAN()
        network["10.0.8.23"] = keyA
        let (appModel, _) = try model(network) { request in
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"): return (200, #"{"nonce": "nonce-abcdefghijklmnop"}"#)
            case ("POST", "/lan/v1/session"): return (200, #"{"token": "lan-token", "expires_in": 43200}"#)
            case ("DELETE", "/lan/v1/session"): return (204, "")
            case ("GET", "/api/info"):
                return (200, #"{"device": "gizlet-a1b2", "places": [{"id": "tf1", "path": "/media/tf1"}], "uploads": "/data/device/remote-uploads", "system": {"launcher": "v0.40.0", "gizlet_os": true, "storage": []}}"#)
            case ("GET", "/api/apps"): return (200, #"{"programs": []}"#)
            default:
                return (404, #"{"code": "not_found", "message": "no"}"#)
            }
        }
        let remote = appModel.remoteModel!
        remote.scanLocalFiles = { urls in
            probe.markStarted()
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if Task.isCancelled {
                    probe.markSawCancel()
                    throw CancellationError()
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
            return try HostTransferPlan.build(from: urls)
        }
        try await eventually(10, "found") { remote.loaded && remote.found["sa"] != nil }
        remote.open("sa")
        try await eventually(10, "connected") { remote.connections["sa"] == .connected }

        let uploadTask = Task { await remote.upload([dir], into: "/media/tf1", on: "sa") }
        try await eventually(10, "detached scan started") { probe.started && remote.isBusy("sa", "upload") }
        remote.cancelTransfer("sa")
        await uploadTask.value
        #expect(probe.sawCancel)
        #expect(!remote.isBusy("sa", "upload"))
        #expect(remote.transfers["sa"] == nil)
    }
}

private final class BinaryStoreProtocol: URLProtocol {
    struct Seen: Sendable { var method: String; var path: String }
    typealias Handler = @Sendable (Seen) -> (Int, Data)
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    private static let lock = NSLock()

    static func serve(_ host: String, _ handler: @escaping Handler) -> URLSession {
        lock.withLock { handlers[host] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BinaryStoreProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        let seen = Seen(method: request.httpMethod ?? "GET", path: request.url?.path ?? "")
        let handler = Self.lock.withLock { Self.handlers[host] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (status, data) = handler(seen)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func buildStoredTestZip(_ files: [(String, Data)]) -> Data {
    var out = Data(), central = Data()
    func u16(_ value: Int, _ data: inout Data) { data.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]) }
    func u32(_ value: UInt32, _ data: inout Data) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(value >> UInt32(shift) & 0xFF)) } }
    for (name, body) in files {
        let nameData = Data(name.utf8)
        let crc = crc32(body)
        let offset = UInt32(out.count)
        let mode: UInt32 = name.hasPrefix("bin/") ? 0o100755 : 0o100644
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x800, &out); u16(0, &out); u16(0, &out); u16(0, &out)
        u32(crc, &out); u32(UInt32(body.count), &out); u32(UInt32(body.count), &out)
        u16(nameData.count, &out); u16(0, &out); out.append(nameData); out.append(body)
        u32(0x0201_4B50, &central); u16(0x31E, &central); u16(20, &central); u16(0x800, &central); u16(0, &central)
        u16(0, &central); u16(0, &central); u32(crc, &central); u32(UInt32(body.count), &central); u32(UInt32(body.count), &central)
        u16(nameData.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central)
        u32(mode << 16, &central); u32(offset, &central); central.append(nameData)
    }
    let centralOffset = UInt32(out.count)
    out.append(central)
    u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
    u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(0, &out)
    return out
}
