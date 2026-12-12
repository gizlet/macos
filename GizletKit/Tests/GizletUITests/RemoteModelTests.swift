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
}
