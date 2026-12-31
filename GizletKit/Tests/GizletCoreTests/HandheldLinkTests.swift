import Foundation
@testable import GizletCore
import Network
import Testing

/// Two self-signed P-256 certificates of the same key, v1 and v3 (with a subjectAltName),
/// and one of another key; their keys as `openssl x509 -pubkey | openssl pkey -pubin -outform DER | shasum -a 256` gives them.
private let certificateV1 = "MIIBHDCBwgIJALgRm2of45wQMAoGCCqGSM49BAMCMBYxFDASBgNVBAMMC2dpemxldC1hMWIyMB4XDTI2MTIxMDA2MTQyMloXDTM2MTIwNzA2MTQyMlowFjEUMBIGA1UEAwwLZ2l6bGV0LWExYjIwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAASKCHwukz9dEN5QTYH23Moaui/XsoQOCxAX2YP8X1/ncxksUnozrd5SsrQRXlp4Jh2Mk3l/58S2lgn1q5atUVhVMAoGCCqGSM49BAMCA0kAMEYCIQCeiqygH1On+khrQ/RyqCGkIJufc90dOdlp3f7JNaJwagIhAK3ZOe7gycnZ/uPRxCCgQMd7F4LUG8QL5K7eAgOXK244"
private let certificateV3 = "MIIBfzCCASSgAwIBAgIUDLi6a+Lu9Lyv8rNWLEmkhgrhPoAwCgYIKoZIzj0EAwIwFjEUMBIGA1UEAwwLZ2l6bGV0LWExYjIwHhcNMjYxMjEwMDYzNjU0WhcNMzYxMjA3MDYzNjU0WjAWMRQwEgYDVQQDDAtnaXpsZXQtYTFiMjBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABIoIfC6TP10Q3lBNgfbcyhq6L9eyhA4LEBfZg/xfX+dzGSxSejOt3lKytBFeWngmHYyTeX/nxLaWCfWrlq1RWFWjUDBOMB0GA1UdDgQWBBS/Rdg86HXRE9+8mgeISpZJUSDBUDAPBgNVHRMBAf8EBTADAQH/MBwGA1UdEQQVMBOCEWdpemxldC1hMWIyLmxvY2FsMAoGCCqGSM49BAMCA0kAMEYCIQD3jd48KS9RRPUpQg1/hfN2kbN8YPNsrhzs37WsIFsAcAIhALymiHwHZTeaht3fpZGiPctEfMLRjO9vpEEIgIpO7HUO"
private let certificateOther = "MIIBDzCBtgIJANlqKmvySmPIMAoGCCqGSM49BAMCMBAxDjAMBgNVBAMMBW90aGVyMB4XDTI2MTIxMDA2MTQyMloXDTM2MTIwNzA2MTQyMlowEDEOMAwGA1UEAwwFb3RoZXIwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATJAhZuGb9r9gWoss8OOhkOfbGnpmpVU2B4X3rRYvMzNOZltFs4hwbTawDAwNLH3FJlGo0JlOOcmb8A3thjkudXMAoGCCqGSM49BAMCA0gAMEUCIELBDcOkQyRXlT6Yai0S4WzrU7qw1cYojNBwiFRiJ1GPAiEA4s0mF1ClDICz7i/0i+tbFd/nMmRcN/I/v7+qubX/W/g="
private let keyA = "90a7836c2862e0f4ac8e7a9c39e9b1315d8bbcc5792da172b95b6dd394cc4c93"
private let keyOther = "41957f3c07e9db6957dda684a00ec9076f1d4f2a6c9dadbb9c74d9768b031be1"

@Suite struct LANKeyTests {
    @Test func theKeyIsTheHashOfTheSubjectPublicKeyInfo() throws {
        #expect(LANKey.fingerprint(ofCertificate: try #require(Data(base64Encoded: certificateV1))) == keyA)
        #expect(LANKey.fingerprint(ofCertificate: try #require(Data(base64Encoded: certificateV3))) == keyA)
        #expect(LANKey.fingerprint(ofCertificate: try #require(Data(base64Encoded: certificateOther))) == keyOther)
    }

    @Test func aDamagedCertificateHasNoKey() throws {
        let der = try #require(Data(base64Encoded: certificateV3))
        #expect(LANKey.fingerprint(ofCertificate: der.prefix(40)) == nil)
        #expect(LANKey.fingerprint(ofCertificate: Data()) == nil)
        #expect(LANKey.fingerprint(ofCertificate: Data([0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF])) == nil)
    }

    @Test func theSystemReadsTheSameKeyFromATrust() throws {
        let der = try #require(Data(base64Encoded: certificateV3))
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "gizlet-a1b2.local" as CFString), &trust) == errSecSuccess)
        #expect(LANKey.fingerprint(of: try #require(trust)) == keyA)
    }

    @Test func onlyTheRecordedKeyIsAccepted() {
        #expect(LANPinning.accepts(keyA, expected: keyA))
        #expect(!LANPinning.accepts(keyOther, expected: keyA))
        #expect(!LANPinning.accepts(nil, expected: keyA))
        #expect(!LANPinning.accepts(keyA, expected: nil))
    }

    @Test func keysAreSixtyFourLowercaseHex() {
        #expect(LANKey.isValid(keyA))
        #expect(!LANKey.isValid(keyA.uppercased()))
        #expect(!LANKey.isValid(String(keyA.dropLast())))
        #expect(!LANKey.isValid(String(keyA.dropLast()) + "g"))
        #expect(LANKey.prefix(keyA) == "90a7836c2862e0f4")
    }
}

@Suite struct AccountDeviceTests {
    let list = """
        {"devices": [
          {"id": "s1", "client_id": "gizlet-os", "name": "gizlet-a1b2", "model": "R36S", "os_version": "0.6.0", "last_active_at": "2026-12-10T02:00:00Z",
           "lan": {"key": "\(keyA)", "host": "gizlet-a1b2", "addresses": ["10.0.8.23"], "access": true}},
          {"id": "s2", "client_id": "gizlet-os", "name": "yan-max2", "model": "R36MAX2", "os_version": "0.6.0",
           "lan": {"key": "\(keyOther)", "host": "yan-max2", "addresses": [], "access": false}},
          {"id": "s3", "client_id": "gizlet-os", "name": "gizlet-77c0", "model": "R36S", "os_version": "0.5.12", "lan": null},
          {"id": "s4", "client_id": "gizlet-os", "name": "odd", "lan": {"key": "NOT-A-KEY", "host": "odd", "access": true}},
          {"id": "s5", "client_id": "gizlet-desktop", "name": "Yan's MacBook Pro"}
        ]}
        """

    @Test func readsTheDevicesAndTheirWiFiAccess() throws {
        struct Answer: Decodable { var devices: [AccountDevice] }
        let devices = try JSONDecoder().decode(Answer.self, from: Data(list.utf8)).devices
        #expect(devices.filter(\.isHandheld).map(\.id) == ["s1", "s2", "s3", "s4"])
        #expect(devices[0].lan == AccountDevice.LAN(key: keyA, host: "gizlet-a1b2", addresses: ["10.0.8.23"], access: true))
        #expect(devices[0].lastActive == parseServerDate("2026-12-10T02:00:00Z"))
        #expect(devices[2].lan == nil)
        // A key this version cannot use counts as no Wi-Fi access reported.
        #expect(devices[3].lan == nil)
        #expect(devices[4].displayName == "Yan's MacBook Pro")
    }

    @Test func theFourStatesAndAnImpostor() {
        let lan = AccountDevice.LAN(key: keyA, host: "gizlet-a1b2", addresses: ["10.0.8.23"])
        let on = AccountDevice(id: "a", lan: lan)
        #expect(HandheldStatus.of(on, found: "10.0.8.23") == .onNetwork("10.0.8.23"))
        #expect(HandheldStatus.of(on, found: nil) == .notOnNetwork)
        #expect(HandheldStatus.of(on, found: nil, presented: keyOther) == .unconfirmed(presented: keyOther))
        #expect(HandheldStatus.of(on, found: nil, presented: keyA) == .notOnNetwork)
        var off = lan
        off.access = false
        #expect(HandheldStatus.of(AccountDevice(id: "b", lan: off), found: "10.0.8.23") == .accessOff)
        #expect(HandheldStatus.of(AccountDevice(id: "c", lan: nil), found: "10.0.8.23") == .needsUpdate)
    }

    @Test func listsDevicesAndAsksForATicket() async throws {
        let host = testHost()
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("GET", "/api/v1/me/devices"): return .json(200, list)
            case ("POST", "/api/v1/me/devices/s1/lan-ticket"): return .json(200, #"{"ticket": "eyJ.t.s", "expires_in": 120}"#)
            default: return .error(404, "not_found")
            }
        }
        #expect(try await client.devices().count == 5)
        #expect(try await client.lanTicket(device: "s1", nonce: "nonce-1234567890abcdef", name: "Yan's MacBook Pro") == "eyJ.t.s")
        let ticket = try #require(RouteProtocol.requests(to: host).last)
        #expect(ticket.headers["Authorization"] == "Bearer t0ken")
        #expect(ticket.json["nonce"] as? String == "nonce-1234567890abcdef")
        #expect(ticket.json["name"] as? String == "Yan's MacBook Pro")
        await #expect(throws: PublishAPIError.self) { try await client.lanTicket(device: "../me", nonce: "n", name: nil) }
    }

    @Test func removesADeviceFromTheAccount() async throws {
        let host = testHost()
        let client = publishClient(host) { request in
            switch (request.method, request.path) {
            case ("DELETE", "/api/v1/me/devices/s1"): return RouteProtocol.Answer(status: 204)
            default: return .error(404, "not_found")
            }
        }
        try await client.removeDevice(id: "s1")
        let deleted = try #require(RouteProtocol.requests(to: host).last)
        #expect(deleted.method == "DELETE")
        #expect(deleted.path == "/api/v1/me/devices/s1")
        #expect(deleted.headers["Authorization"] == "Bearer t0ken")

        do {
            try await client.removeDevice(id: "missing")
            Issue.record("expected 404 PublishAPIError")
        } catch let error as PublishAPIError {
            #expect(error.status == 404)
            #expect(error.code == "not_found")
        }
        await #expect(throws: PublishAPIError.self) { try await client.removeDevice(id: "../me") }
    }
}

/// A handheld answering the LAN protocol and the parts of the remote API the tests use.
final class FakeLANHandheld: @unchecked Sendable {
    private let lock = NSLock()
    private var nonces: Set<String> = []
    private var sessions: Set<String> = []
    private var counter = 0
    private var uploadCounter = 0
    private var uploadPaths: [String: String] = [:]
    var uploads: [String: Data] = [:]
    var offsets: [String: UInt64] = [:]
    /// Moves the next part's offset back once, as when an answer was lost.
    var conflictOnce = false
    var log: [String] = []
    /// What each `POST /api/install` asked, as JSON.
    var installs: [[String: Any]] = []
    /// Files `GET /api/file` serves, by path.
    var files: [String: Data] = [:]
    /// Existing directories for `/api/mkdir` and `/api/list`.
    var dirs: Set<String> = ["/", "/home"]
    var mkdirCalls: [String] = []
    var listCalls: [String] = []

    func expireSessions() { lock.withLock { sessions = [] } }
    var challenges: Int { lock.withLock { log.filter { $0 == "challenge" }.count } }
    func hasLogged(_ entry: String) -> Bool { lock.withLock { log.contains(entry) } }

    func handle(_ request: RouteProtocol.Seen) -> RouteProtocol.Answer {
        lock.withLock {
            switch (request.method, request.path) {
            case ("GET", "/lan/v1/challenge"):
                counter += 1
                let nonce = "nonce-\(counter)-abcdefghijkl"
                nonces.insert(nonce)
                log.append("challenge")
                return .json(200, #"{"nonce": "\#(nonce)"}"#)
            case ("POST", "/lan/v1/session"):
                // The fake gizlet.io below signs "ticket(<nonce>)".
                guard let ticket = request.json["ticket"] as? String, ticket.hasPrefix("ticket("), ticket.hasSuffix(")") else { return .json(401, #"{"code": "ticket", "message": "bad ticket"}"#) }
                let nonce = String(ticket.dropFirst(7).dropLast())
                guard nonces.remove(nonce) != nil else { return .json(401, #"{"code": "nonce", "message": "nonce spent"}"#) }
                counter += 1
                let token = "tok\(counter)"
                sessions.insert(token)
                log.append("session")
                return .json(200, #"{"token": "\#(token)", "expires_in": 43200}"#)
            case ("DELETE", "/lan/v1/session"):
                if let token = bearer(request) { sessions.remove(token) }
                return RouteProtocol.Answer(status: 204)
            default:
                break
            }
            guard let token = bearer(request), sessions.contains(token) else { return .json(401, #"{"code": "unauthorized", "message": "sign in"}"#) }
            log.append("\(request.method) \(request.path)")
            switch (request.method, request.path) {
            case ("GET", "/api/info"):
                return .json(200, #"{"device": "gizlet-a1b2", "places": [{"id": "home", "path": "/home"}], "uploads": "/data/device/remote-uploads", "system": {"launcher": "v0.6.0", "runtime": "v0.6.0", "model": "R36S", "gizlet_os": true, "storage": [{"id": "data", "path": "/data", "fs": "ext4", "free": 1000, "total": 2000}]}}"#)
            case ("GET", "/api/apps"):
                return .json(200, ##"{"programs": [{"id": "io.gizlet.lights-on", "name": "Lights On", "version": "0.3.2", "kind": "game", "color": "#3b82f6", "size": 10, "source": "github.com/gizlet/lights-on"}]}"##)
            case ("POST", "/api/uploads"):
                let path = request.json["path"] as? String ?? ""
                uploadCounter += 1
                let uid = "u\(uploadCounter)"
                uploadPaths[uid] = path
                uploads[path] = Data()
                offsets[path] = 0
                return .json(201, #"{"id": "\#(uid)", "path": "\#(path)", "offset": 0}"#)
            case ("PUT", let reqPath) where reqPath.hasPrefix("/api/uploads/"):
                let uid = String(reqPath.dropFirst("/api/uploads/".count))
                guard let path = uploadPaths[uid], let range = request.headers["Content-Range"] else { return .json(400, #"{"code": "invalid", "message": "no range"}"#) }
                let numbers = range.dropFirst("bytes ".count).split(whereSeparator: { $0 == "-" || $0 == "/" }).compactMap { UInt64($0) }
                let (start, total) = (numbers[0], numbers[2])
                if conflictOnce {
                    conflictOnce = false
                    return .json(409, #"{"code": "offset", "message": "elsewhere", "offset": \#(offsets[path]!)}"#)
                }
                guard start == offsets[path] else { return .json(409, #"{"code": "offset", "message": "elsewhere", "offset": \#(offsets[path]!)}"#) }
                uploads[path]!.append(request.body)
                offsets[path]! += UInt64(request.body.count)
                return offsets[path] == total ? .json(200, #"{"offset": \#(total), "done": true}"#) : .json(200, #"{"offset": \#(offsets[path]!)}"#)
            case ("POST", "/api/mkdir"):
                let path = request.json["path"] as? String ?? ""
                mkdirCalls.append(path)
                if dirs.contains(path) || files[path] != nil {
                    return .json(409, #"{"code": "exists", "message": "already exists"}"#)
                }
                dirs.insert(path)
                return .json(200, "{}")
            case ("GET", "/api/list"):
                let path = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value ?? ""
                listCalls.append(path)
                if dirs.contains(path) {
                    return .json(200, #"{"path": "\#(path)", "entries": []}"#)
                }
                return .json(400, #"{"code": "not_dir", "message": "not a directory"}"#)
            case ("POST", "/api/delete"):
                return .json(200, #"{"deleted": 1}"#)
            case ("POST", "/api/install"):
                let asked = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
                installs.append(asked)
                // As Gizlet OS does since it takes one: the origin sent is recorded with the install.
                let recorded = asked["origin"] is [String: Any] ? #", "origin_recorded": true"# : ""
                return .json(200, #"{"id": "io.gizlet.lights-on", "name": "Lights On", "version": "0.3.3", "kind": "game", "updated": true\#(recorded)}"#)
            case ("POST", let reqPath) where reqPath.hasPrefix("/api/system/"):
                return .json(200, #"{"output": "Applied update."}"#)
            case ("GET", "/api/file"):
                let path = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value ?? ""
                guard let data = files[path] else { return .json(404, #"{"code": "not_found", "message": "no such file"}"#) }
                return RouteProtocol.Answer(status: 200, body: data)
            case ("GET", "/api/logs"):
                let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let unit = items.first { $0.name == "unit" }?.value ?? ""
                let lines = items.first { $0.name == "lines" }?.value ?? ""
                let download = items.first { $0.name == "download" }?.value ?? ""
                log.append("logs:unit=\(unit),download=\(download),lines=\(lines)")
                let text = unit == HandheldLogs.sessionUnit ? "[launcher] boot\n[app] tick\n" : "Dec 25 log line 1\nDec 25 log line 2\n"
                return RouteProtocol.Answer(status: 200, body: Data(text.utf8))
            default:
                return .json(404, #"{"code": "not_found", "message": "no such request"}"#)
            }
        }
    }

    private func bearer(_ request: RouteProtocol.Seen) -> String? {
        guard let value = request.headers["Authorization"], value.hasPrefix("Bearer ") else { return nil }
        return String(value.dropFirst(7))
    }
}

@Suite struct HandheldLinkTests {
    func link(_ handheld: FakeLANHandheld, tickets: Tickets = Tickets()) -> (HandheldLink, String) {
        let host = testHost()
        let session = RouteProtocol.session(host: host, handheld.handle)
        let link = HandheldLink(deviceID: "s1", key: keyA, base: URL(string: "https://\(host)")!, session: session) { nonce in
            tickets.add(nonce)
            return "ticket(\(nonce))"
        }
        return (link, host)
    }

    final class Tickets: @unchecked Sendable {
        private let lock = NSLock()
        private var nonces: [String] = []
        func add(_ nonce: String) { lock.withLock { nonces.append(nonce) } }
        var all: [String] { lock.withLock { nonces } }
    }

    @Test func tradesATicketForTheNonceForASession() async throws {
        let handheld = FakeLANHandheld()
        let tickets = Tickets()
        let (link, host) = link(handheld, tickets: tickets)
        var steps: [HandheldLink.Step] = []
        let lock = NSLock()
        try await link.connect { step in lock.withLock { steps.append(step) } }
        #expect(lock.withLock { steps } == [.ticket, .session])
        #expect(tickets.all == ["nonce-1-abcdefghijkl"])
        let info = try await link.info()
        #expect(info.device == "gizlet-a1b2")
        #expect(info.system?.launcher == "v0.6.0")
        #expect(info.system?.storage.first?.free == 1000)
        let requests = RouteProtocol.requests(to: host)
        // Asking for the nonce and trading the ticket carry no session; everything after carries the one it got.
        #expect(requests[0].headers["Authorization"] == nil)
        #expect(requests[1].headers["Authorization"] == nil)
        #expect(requests[2].headers["Authorization"] == "Bearer tok2")
        #expect(Set(requests.compactMap { $0.headers["X-Gizlet-Client"] }).count == 1)
    }

    @Test func connectsOnTheFirstRequestAndAgainOnceTheSessionIsGone() async throws {
        let handheld = FakeLANHandheld()
        let (link, _) = link(handheld)
        #expect(try await link.programs().map(\.id) == ["io.gizlet.lights-on"])
        #expect(handheld.challenges == 1)
        handheld.expireSessions()
        #expect(try await link.programs().first?.source == "github.com/gizlet/lights-on")
        #expect(handheld.challenges == 2)
    }

    @Test func aRefusedTicketIsTheHandheldsAnswer() async throws {
        let handheld = FakeLANHandheld()
        let host = testHost()
        let link = HandheldLink(deviceID: "s1", key: keyA, base: URL(string: "https://\(host)")!, session: RouteProtocol.session(host: host, handheld.handle)) { _ in "forged" }
        await #expect(throws: HandheldError.refused(status: 401, code: "ticket", message: "bad ticket")) { try await link.info() }
    }

    @Test func gizletIoRefusingATicketStopsTheConnection() async throws {
        let handheld = FakeLANHandheld()
        let host = testHost()
        let link = HandheldLink(deviceID: "s1", key: keyA, base: URL(string: "https://\(host)")!, session: RouteProtocol.session(host: host, handheld.handle)) { _ in
            throw PublishAPIError(status: 404, code: "not_found", message: "no such device")
        }
        await #expect(throws: PublishAPIError.self) { try await link.connect() }
        #expect(await !link.isConnected)
    }

    @Test func nothingAnsweringIsUnreachable() async throws {
        let host = testHost()
        let link = HandheldLink(deviceID: "s1", key: keyA, base: URL(string: "https://\(host)")!,
                                session: RouteProtocol.session(host: host) { _ in throw URLError(.cannotConnectToHost) }) { _ in "t" }
        await #expect(throws: HandheldError.unreachable) { try await link.connect() }
    }

    @Test func installsAPackageSentInPartsIntoAFolderOfItsOwn() async throws {
        let handheld = FakeLANHandheld()
        handheld.conflictOnce = true
        let (link, _) = link(handheld)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("handheld-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("lights-on.gzl")
        let size = Int(HandheldLink.chunk) + 4321
        let content = Data((0..<size).map { UInt8($0 % 251) })
        try content.write(to: file)
        let seen = Tickets()
        let installed = try await link.install(file, uploads: "/data/device/remote-uploads") { done, total in seen.add("\(done)/\(total)") }
        #expect(installed == HandheldInstalled(id: "io.gizlet.lights-on", name: "Lights On", version: "0.3.3", updated: true))
        let (path, data) = try #require(handheld.uploads.first)
        #expect(path.hasPrefix("/data/device/remote-uploads/"))
        #expect(path.hasSuffix("/lights-on.gzl"))
        #expect(HandheldPath.components(path).count == 5)
        #expect(data == content)
        #expect(seen.all.last == "\(size)/\(size)")
        let puts = handheld.log.filter { $0 == "PUT /api/uploads/u1" }
        // Two parts, and the first once more after the handheld said it was elsewhere.
        #expect(puts.count == 3)
        #expect(handheld.log.last == "POST /api/install")
        // A file goes in as a file: no origin is sent.
        #expect(handheld.installs.last?.keys.sorted() == ["path"])
    }

    @Test func aStorePackageIsSentWithItsOrigin() async throws {
        let handheld = FakeLANHandheld()
        let (link, _) = link(handheld)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("handheld-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("lights-on.gzl")
        try Data("package".utf8).write(to: file)
        let package = CachedHandheldPackage(id: "io.gizlet.lights-on", version: "0.3.3", kind: "app", size: 7, sha256: String(repeating: "c", count: 64),
                                            repo: "gizlet.io/idy/lights-on", repositoryID: 1_000_000_000_042, channel: .dev)
        let installed = try await link.install(file, uploads: "/data/device/remote-uploads", origin: HandheldOrigin(package))
        #expect(installed.originRecorded)
        let origin = try #require(handheld.installs.last?["origin"] as? [String: Any])
        #expect(origin["repo"] as? String == "gizlet.io/idy/lights-on")
        #expect((origin["repository_id"] as? NSNumber)?.uint64Value == 1_000_000_000_042)
        #expect(origin["version"] as? String == "0.3.3")
        #expect(origin["tag"] as? String == "v0.3.3")
        #expect(origin["sha256"] as? String == String(repeating: "c", count: 64))
        #expect(origin["channel"] as? String == "dev")
    }

    @Test func uploadsCompanionAssetsIntoSameJobFolderAndSendsOriginAssets() async throws {
        let handheld = FakeLANHandheld()
        let (link, _) = link(handheld)
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let codeFile = folder.appendingPathComponent("sky.gzl")
        let assetFile = folder.appendingPathComponent("io.gizlet.sky-assets-common.gzla")
        let codeBytes = Data("code-bytes".utf8)
        let assetBytes = Data("companion-asset-bytes".utf8)
        try codeBytes.write(to: codeFile)
        try assetBytes.write(to: assetFile)

        let assetRecord = CachedHandheldAsset(name: "common", mount: "assets", file: "io.gizlet.sky-assets-common.gzla",
                                              size: UInt64(assetBytes.count), sha256: sha256(of: assetBytes))
        let package = CachedHandheldPackage(id: "io.gizlet.sky", version: "1.0.0", kind: "app",
                                            size: UInt64(codeBytes.count), sha256: sha256(of: codeBytes),
                                            repo: "gizlet.io/alice/sky", repositoryID: nil, channel: .dev,
                                            assets: [assetRecord])
        let seen = Tickets()
        let installed = try await link.install(
            codeFile, uploads: "/data/device/remote-uploads", origin: HandheldOrigin(package),
            assets: [HandheldAssetUpload(fileName: "io.gizlet.sky-assets-common.gzla", url: assetFile)],
            progress: { done, total in seen.add("\(done)/\(total)") }
        )
        #expect(installed.originRecorded)
        #expect(handheld.uploads.count == 2)
        let codeRemote = try #require(handheld.uploads.first { $0.key.hasSuffix("/sky.gzl") })
        let assetRemote = try #require(handheld.uploads.first { $0.key.hasSuffix("/io.gizlet.sky-assets-common.gzla") })
        // Both files land in the exact same job folder under `/data/device/remote-uploads/<job>/`.
        #expect(HandheldPath.parent(codeRemote.key) == HandheldPath.parent(assetRemote.key))
        #expect(codeRemote.value == codeBytes && assetRemote.value == assetBytes)
        let expectedTotal = codeBytes.count + assetBytes.count
        #expect(seen.all.last == "\(expectedTotal)/\(expectedTotal)")

        let origin = try #require(handheld.installs.last?["origin"] as? [String: Any])
        let originAssets = try #require(origin["assets"] as? [[String: Any]])
        #expect(originAssets.count == 1)
        #expect(originAssets[0]["name"] as? String == "common")
        #expect(originAssets[0]["mount"] as? String == "assets")
        #expect(originAssets[0]["sha256"] as? String == sha256(of: assetBytes))
        #expect((originAssets[0]["size"] as? NSNumber)?.uint64Value == UInt64(assetBytes.count))

        // If `check` fails after uploading, the entire job folder is cleaned up.
        struct Aborted: Error {}
        await #expect(throws: Aborted.self) {
            _ = try await link.install(
                codeFile, uploads: "/data/device/remote-uploads", origin: HandheldOrigin(package),
                assets: [HandheldAssetUpload(fileName: "io.gizlet.sky-assets-common.gzla", url: assetFile)],
                check: { throw Aborted() }
            )
        }
        #expect(handheld.log.contains("POST /api/delete"))
    }

    @Test func installAndSystemUpdateReportInstallingStageBeforeApplyRequest() async throws {
        let handheld = FakeLANHandheld()
        let (link, _) = link(handheld)
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let package = folder.appendingPathComponent("demo.gzl")
        let packageBytes = Data("gzl-bytes".utf8)
        try packageBytes.write(to: package)

        let installEvents = Tickets()
        _ = try await link.install(
            package, uploads: "/data/device/remote-uploads",
            stage: { stage in
                let prefix = stage == .uploading ? "stage:uploading" : "stage:installing"
                let applyStarted = handheld.hasLogged("POST /api/install")
                installEvents.add("\(prefix):apply=\(applyStarted)")
            },
            progress: { done, total in installEvents.add("bytes:\(done)/\(total)") }
        )
        #expect(installEvents.all.first == "stage:uploading:apply=false")
        let lastBytesIndex = try #require(installEvents.all.lastIndex(of: "bytes:\(packageBytes.count)/\(packageBytes.count)"))
        let installingIndex = try #require(installEvents.all.firstIndex(of: "stage:installing:apply=false"))
        #expect(lastBytesIndex < installingIndex)
        #expect(handheld.log.last == "POST /api/install")

        let launcher = folder.appendingPathComponent("launcher.gizlet")
        let launcherBytes = Data("launcher-bytes".utf8)
        try launcherBytes.write(to: launcher)

        let systemEvents = Tickets()
        let output = try await link.updateSystem(
            .launcher, file: launcher, uploads: "/data/device/remote-uploads",
            stage: { stage in
                let prefix = stage == .uploading ? "stage:uploading" : "stage:installing"
                let applyStarted = handheld.hasLogged("POST /api/system/launcher")
                systemEvents.add("\(prefix):apply=\(applyStarted)")
            },
            progress: { done, total in systemEvents.add("bytes:\(done)/\(total)") }
        )
        #expect(output == "Applied update.")
        #expect(systemEvents.all.first == "stage:uploading:apply=false")
        let sysLastBytes = try #require(systemEvents.all.lastIndex(of: "bytes:\(launcherBytes.count)/\(launcherBytes.count)"))
        let sysInstalling = try #require(systemEvents.all.firstIndex(of: "stage:installing:apply=false"))
        #expect(sysLastBytes < sysInstalling)
        #expect(handheld.log.last == "POST /api/system/launcher")
    }

    /// A small file read into memory; one past the limit is refused, not kept.
    @Test func readsASmallFileAndRefusesOnePastTheLimit() async throws {
        let handheld = FakeLANHandheld()
        let origins = Data(#"{"io.gizlet.lights-on": {"repo": "github.com/gizlet/lights-on", "channel": "dev"}}"#.utf8)
        handheld.files["/data/device/store/origins.json"] = origins
        handheld.files["/data/device/big.json"] = Data(repeating: 0x20, count: 4097)
        let (link, _) = link(handheld)
        #expect(try await link.read("/data/device/store/origins.json", limit: 4096) == origins)
        #expect(try await link.read("/data/device/store/origins.json", limit: origins.count) == origins)
        await #expect(throws: HandheldError.badAnswer) { try await link.read("/data/device/big.json", limit: 4096) }
        await #expect(throws: HandheldError.refused(status: 404, code: "not_found", message: "no such file")) {
            try await link.read("/data/device/none.json", limit: 4096)
        }
    }

    @Test func aDisconnectedLinkAsksNothingMore() async throws {
        let handheld = FakeLANHandheld()
        let tickets = Tickets()
        let (link, host) = link(handheld, tickets: tickets)
        _ = try await link.info()
        await link.disconnect()
        #expect(RouteProtocol.requests(to: host).last?.method == "DELETE")
        #expect(RouteProtocol.requests(to: host).last?.path == "/lan/v1/session")
        let sent = RouteProtocol.requests(to: host).count
        await #expect(throws: CancellationError.self) { try await link.info() }
        await #expect(throws: CancellationError.self) { try await link.connect() }
        #expect(RouteProtocol.requests(to: host).count == sent)
        #expect(tickets.all.count == 1)
    }

    @Test func aDownloadReplacesAFileOnlyOnceItIsWhole() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("replace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("save.txt")
        try Data("old".utf8).write(to: destination)
        let downloaded = folder.appendingPathComponent("download.tmp")
        try Data("new".utf8).write(to: downloaded)
        try HandheldLink.replace(destination, with: downloaded)
        #expect(try Data(contentsOf: destination) == Data("new".utf8))
        // A download that cannot be put beside it leaves the file there as it was.
        #expect(throws: (any Error).self) { try HandheldLink.replace(destination, with: folder.appendingPathComponent("missing.tmp")) }
        #expect(try Data(contentsOf: destination) == Data("new".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["save.txt"])
        // A new file goes in as it is.
        let fresh = folder.appendingPathComponent("fresh.tmp")
        try Data("fresh".utf8).write(to: fresh)
        try HandheldLink.replace(folder.appendingPathComponent("other.txt"), with: fresh)
        #expect(try Data(contentsOf: folder.appendingPathComponent("other.txt")) == Data("fresh".utf8))
    }

    @Test func ensureDirectoryCreatesMissingSegmentsChecksExistingDirsAndRejectsFileConflicts() async throws {
        let handheld = FakeLANHandheld()
        handheld.dirs.insert("/home/existing")
        handheld.files["/home/file.txt"] = Data("hello".utf8)
        let (link, _) = link(handheld)

        let seeded: Set<String> = ["/", "/home"]
        let updated = try await link.ensureDirectory("/home/existing/sub/leaf", knownDirs: seeded)
        #expect(handheld.mkdirCalls == ["/home/existing", "/home/existing/sub", "/home/existing/sub/leaf"])
        #expect(handheld.listCalls == ["/home/existing"])
        #expect(updated.contains("/home/existing/sub/leaf"))

        // Subsequent call using cached knownDirs performs zero RPCs.
        handheld.mkdirCalls.removeAll()
        handheld.listCalls.removeAll()
        _ = try await link.ensureDirectory("/home/existing/sub/leaf", knownDirs: updated)
        #expect(handheld.mkdirCalls.isEmpty)
        #expect(handheld.listCalls.isEmpty)

        // Regular file occupying a segment path must fail with 409 exists.
        await #expect(throws: HandheldError.refused(status: 409, code: "exists", message: "already exists")) {
            _ = try await link.ensureDirectory("/home/file.txt/sub", knownDirs: seeded)
        }
    }

    @Test func downloadReportsProgressAndSavesFile() async throws {
        let handheld = FakeLANHandheld()
        let payload = Data(repeating: 0x5A, count: 65_536)
        handheld.files["/home/save.bin"] = payload
        let (link, _) = link(handheld)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let dest = folder.appendingPathComponent("save.bin")

        let seen = Tickets()
        try await link.download("/home/save.bin", to: dest) { done, total in
            seen.add("\(done)/\(total.map(String.init) ?? "nil")")
        }
        #expect(try Data(contentsOf: dest) == payload)
        #expect(!seen.all.isEmpty)
    }

    @Test func addressesBecomeHTTPSURLs() {
        #expect(HandheldLink.baseURL("10.0.8.23")?.absoluteString == "https://10.0.8.23")
        #expect(HandheldLink.baseURL("2001:db8::23")?.absoluteString == "https://[2001:db8::23]")
        #expect(HandheldLink.baseURL("gizlet-a1b2.local")?.absoluteString == "https://gizlet-a1b2.local")
    }

    @Test func pathsOnTheHandheld() {
        #expect(HandheldPath.join("/", "home") == "/home")
        #expect(HandheldPath.join("/home", "a b") == "/home/a b")
        #expect(HandheldPath.parent("/home/a b") == "/home")
        #expect(HandheldPath.parent("/home") == "/")
        #expect(HandheldPath.parent("/") == "/")
    }

    @Test func bonjourAddressesAsText() throws {
        let v4 = NWEndpoint.hostPort(host: .ipv4(try #require(IPv4Address("10.0.8.23"))), port: 443)
        #expect(HandheldBrowser.address(of: v4) == "10.0.8.23")
        let global = NWEndpoint.hostPort(host: .ipv6(try #require(IPv6Address("2001:db8::23"))), port: 443)
        #expect(HandheldBrowser.address(of: global) == "2001:db8::23")
        let linkLocal = NWEndpoint.hostPort(host: .ipv6(try #require(IPv6Address("fe80::1"))), port: 443)
        #expect(HandheldBrowser.address(of: linkLocal) == nil)
        #expect(HandheldBrowser.address(of: nil) == nil)
    }
}

/// The test-only key of `certificateV3`, for a TLS server of its own.
private let keyPEM = """
    -----BEGIN EC PRIVATE KEY-----
    MHcCAQEEILPivwhilBZcqKXrDGYzu8lWv3xjOEhtVFpysxpCpW3xoAoGCCqGSM49
    AwEHoUQDQgAEigh8LpM/XRDeUE2B9tzKGrov17KEDgsQF9mD/F9f53MZLFJ6M63e
    UrK0EV5aeCYdjJN5f+fEtpYJ9auWrVFYVQ==
    -----END EC PRIVATE KEY-----

    """

/// A real TLS handshake with `openssl s_server` presenting `certificateV3`: the
/// recorded key is accepted, any other refused with nothing sent.
@Suite(.serialized) struct LANPinningTLSTests {
    func server() throws -> (Process, Int, URL)? {
        let openssl = URL(fileURLWithPath: "/usr/bin/openssl")
        guard FileManager.default.isExecutableFile(atPath: openssl.path) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lan-tls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let der = try #require(Data(base64Encoded: certificateV3))
        let pem = "-----BEGIN CERTIFICATE-----\n" + der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----\n"
        try Data(pem.utf8).write(to: folder.appendingPathComponent("cert.pem"))
        try Data(keyPEM.utf8).write(to: folder.appendingPathComponent("key.pem"))
        let port = Int.random(in: 40_000..<60_000)
        let process = Process()
        process.executableURL = openssl
        process.arguments = ["s_server", "-accept", "\(port)", "-cert", folder.appendingPathComponent("cert.pem").path,
                             "-key", folder.appendingPathComponent("key.pem").path, "-www", "-quiet"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, port, folder)
    }

    @Test func onlyTheRecordedKeyGetsARequest() async throws {
        guard let (process, port, folder) = try server() else { return }
        defer {
            process.terminate()
            try? FileManager.default.removeItem(at: folder)
        }
        var answer = HandheldProbe.Answer.none
        for _ in 0..<50 {
            answer = await HandheldProbe.check("127.0.0.1:\(port)", expected: keyA, timeout: 2)
            if answer != .none { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(answer == .confirmed)
        #expect(await HandheldProbe.check("127.0.0.1:\(port)", expected: keyOther, timeout: 2) == .other(keyA))
        #expect(await HandheldProbe.check("127.0.0.1:\(port)", expected: nil, timeout: 2) == .other(keyA))

        // A connection pinned to another key fails as a mismatch, before any request reaches the server.
        let link = HandheldLink(deviceID: "s1", key: keyOther, base: try #require(URL(string: "https://127.0.0.1:\(port)"))) { _ in
            Issue.record("asked gizlet.io for a ticket for an impostor")
            return "t"
        }
        await #expect(throws: HandheldError.mismatch(expected: keyOther, presented: keyA)) { try await link.connect() }
    }

    @Test func runtimeUpdateDecisionPrefersRuntimeSHA256AndFallsBackToLegacyTag() throws {
        let shaA = String(repeating: "a", count: 64)
        let shaB = String(repeating: "b", count: 64)

        let modern = try JSONDecoder().decode(
            HandheldInfo.System.self,
            from: Data(#"{"launcher": "v0.13.0", "runtime": "r1-7a9c4e12", "runtime_sha256": "\#(shaA)", "gizlet_os": true, "storage": []}"#.utf8)
        )
        #expect(modern.runtime == "r1-7a9c4e12")
        #expect(modern.runtimeSHA256 == shaA)
        #expect(!modern.needsRuntimeUpdate(bundleTag: "v0.13.1", bundleRuntimeSHA256: shaA))
        #expect(!modern.needsRuntimeUpdate(bundleTag: "v0.13.1", bundleRuntimeSHA256: shaA.uppercased()))
        #expect(modern.needsRuntimeUpdate(bundleTag: "v0.13.1", bundleRuntimeSHA256: shaB))

        let legacy = try JSONDecoder().decode(
            HandheldInfo.System.self,
            from: Data(#"{"launcher": "v0.12.2", "runtime": "v0.12.2", "gizlet_os": true, "storage": []}"#.utf8)
        )
        #expect(legacy.runtimeSHA256 == nil)
        #expect(!legacy.needsRuntimeUpdate(bundleTag: "v0.12.2", bundleRuntimeSHA256: shaB))
        #expect(legacy.needsRuntimeUpdate(bundleTag: "v0.13.0", bundleRuntimeSHA256: shaA))
    }

    @Test func handheldLogsHelpersAndUnitRequests() async throws {
        #expect(HandheldLogs.normalizeUnit(nil) == "*")
        #expect(HandheldLogs.normalizeUnit("  ") == "*")
        #expect(HandheldLogs.normalizeUnit("session") == "session")
        #expect(HandheldLogs.serviceUnit(for: HandheldProgram(id: "io.gizlet.tailscale", name: "Tailscale", version: "1.0", kind: "service"))
                == "gizlet-service-io.gizlet.tailscale.service")
        #expect(HandheldLogs.serviceUnit(for: HandheldProgram(id: "io.gizlet.tailscale", name: "Tailscale", version: "1.0", kind: "service", unit: "custom.service"))
                == "custom.service")
        #expect(HandheldLogs.suggestedFilename(deviceName: "R36S", unit: "*") == "R36S-journal.txt")
        #expect(HandheldLogs.suggestedFilename(deviceName: "R36S", unit: "session") == "R36S-session.txt")

        #expect(HandheldLogs.afterCheckpoint(nil, current: "a\r\nb\r\n") == "a\nb")
        #expect(HandheldLogs.afterCheckpoint("a\nb\n", current: "a\nb\n") == "")
        #expect(HandheldLogs.afterCheckpoint("a\nb\n", current: "a\nb\nc\nd\n") == "c\nd")
        #expect(HandheldLogs.afterCheckpoint("a\nb\nc\n", current: "b\nc\nd\ne\n") == "d\ne")
        #expect(HandheldLogs.afterCheckpoint("x\nx\n", current: "x\nx\nx\n") == "x")
        #expect(HandheldLogs.afterCheckpoint("line 1\nline 2\nline 3\n", current: "boot 2\n") == "boot 2")
        #expect(HandheldLogs.afterCheckpoint("old 1\nold 2\n", current: "new 1\nnew 2\n") == "new 1\nnew 2")

        let handheld = FakeLANHandheld()
        let host = testHost()
        let session = RouteProtocol.session(host: host, handheld.handle)
        let link = HandheldLink(deviceID: "s1", key: keyA, base: URL(string: "https://\(host)")!, session: session) { nonce in "ticket(\(nonce))" }

        let sessionLog = try await link.logs(unit: HandheldLogs.sessionUnit, lines: 250)
        #expect(sessionLog == "[launcher] boot\n[app] tick\n")
        #expect(handheld.hasLogged("logs:unit=session,download=1,lines=250"))

        let allLog = try await link.logs()
        #expect(allLog.contains("Dec 25 log line 2"))
        #expect(handheld.hasLogged("logs:unit=*,download=1,lines=500"))

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("handheld-log-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await link.saveLog(unit: HandheldLogs.sessionUnit, to: temp)
        #expect(try String(contentsOf: temp, encoding: .utf8) == "[launcher] boot\n[app] tick\n")
        #expect(handheld.hasLogged("logs:unit=session,download=1,lines="))
    }
}
