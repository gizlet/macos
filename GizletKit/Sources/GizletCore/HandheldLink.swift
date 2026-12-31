import CryptoKit
import Foundation
import Security

// Wi-Fi access to the account's handhelds: a handheld signed in to gizlet.io
// serves its remote API on the local network, over HTTPS with a certificate
// whose public key it reported to gizlet.io. This Mac trusts that key and no
// other, asks the handheld for a nonce, asks gizlet.io to sign a ticket for it
// (which gizlet.io does only for the handheld's own account), and trades the
// ticket for a session. The gizlet.io token never goes to the handheld.

// MARK: The account's devices

/// A device signed in to the account, as `GET /api/v1/me/devices` lists it.
public struct AccountDevice: Decodable, Equatable, Identifiable, Sendable {
    /// What a handheld reported about Wi-Fi access: its LAN key, its name on
    /// the network, its addresses and whether the switch is on.
    public struct LAN: Decodable, Equatable, Sendable {
        /// The SHA-256 of its certificate's public key (DER SubjectPublicKeyInfo), 64 lowercase hex.
        public var key: String
        /// Its hostname, without `.local`.
        public var host: String
        public var addresses: [String]
        public var access: Bool

        public init(key: String, host: String, addresses: [String] = [], access: Bool = true) {
            self.key = key
            self.host = host
            self.addresses = addresses
            self.access = access
        }

        enum CodingKeys: String, CodingKey { case key, host, addresses, access }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            key = try container.decode(String.self, forKey: .key).lowercased()
            guard LANKey.isValid(key) else {
                throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "not a LAN key")
            }
            host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
            addresses = try container.decodeIfPresent([String].self, forKey: .addresses) ?? []
            access = try container.decodeIfPresent(Bool.self, forKey: .access) ?? false
        }
    }

    public static let handheldClientID = "gizlet-os"

    /// The device's session id on gizlet.io.
    public var id: String
    public var clientID: String
    public var name: String?
    public var model: String?
    public var osVersion: String?
    public var lastActiveAt: String?
    /// Nil for a handheld whose Gizlet OS has no Wi-Fi access yet.
    public var lan: LAN?

    enum CodingKeys: String, CodingKey {
        case id, name, model, lan
        case clientID = "client_id"
        case osVersion = "os_version"
        case lastActiveAt = "last_active_at"
    }

    public init(id: String, clientID: String = AccountDevice.handheldClientID, name: String? = nil, model: String? = nil, osVersion: String? = nil,
                lastActiveAt: String? = nil, lan: LAN? = nil) {
        self.id = id
        self.clientID = clientID
        self.name = name
        self.model = model
        self.osVersion = osVersion
        self.lastActiveAt = lastActiveAt
        self.lan = lan
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        clientID = try container.decodeIfPresent(String.self, forKey: .clientID) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        osVersion = try container.decodeIfPresent(String.self, forKey: .osVersion)
        lastActiveAt = try container.decodeIfPresent(String.self, forKey: .lastActiveAt)
        // A LAN entry this version cannot use counts as none.
        lan = try? container.decodeIfPresent(LAN.self, forKey: .lan)
    }

    public var isHandheld: Bool { clientID == Self.handheldClientID }

    /// Its name, else its hostname, else its model.
    public var displayName: String {
        for candidate in [name, lan?.host, model] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespaces).isEmpty { return candidate }
        }
        return "Gizlet"
    }

    public var lastActive: Date? { lastActiveAt.flatMap(parseServerDate) }
}

/// Where a handheld of the account stands, as the Handhelds list shows it.
public enum HandheldStatus: Equatable, Sendable {
    /// Found on this network at the address, with the key gizlet.io recorded.
    case onNetwork(String)
    case notOnNetwork
    /// Wi-Fi Access is off in its settings.
    case accessOff
    /// Its Gizlet OS reports nothing about Wi-Fi access: it needs an update.
    case needsUpdate
    /// Something on this network answers for it with another key.
    case unconfirmed(presented: String)

    /// The status of `device`, given the address it was confirmed at, or the key an answer for it presented instead.
    public static func of(_ device: AccountDevice, found: String?, presented: String? = nil) -> HandheldStatus {
        guard let lan = device.lan else { return .needsUpdate }
        guard lan.access else { return .accessOff }
        if let found { return .onNetwork(found) }
        if let presented, presented != lan.key { return .unconfirmed(presented: presented) }
        return .notOnNetwork
    }

    public var isOnNetwork: Bool { if case .onNetwork = self { true } else { false } }
}

// MARK: The handheld's key

/// A handheld's LAN key: the SHA-256 of its TLS certificate's DER SubjectPublicKeyInfo, in lowercase hex.
public enum LANKey {
    public static func isValid(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The first 16 hex characters, which the handheld's mDNS TXT record `k` carries.
    public static func prefix(_ key: String) -> String { String(key.prefix(16)) }

    /// The key of a DER certificate, or nil when it cannot be read.
    public static func fingerprint(ofCertificate der: Data) -> String? {
        spki(ofCertificate: der).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }

    /// The key of the leaf certificate a TLS server presented.
    public static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        return fingerprint(ofCertificate: SecCertificateCopyData(leaf) as Data)
    }

    /// The DER SubjectPublicKeyInfo of an X.509 certificate: the seventh field of
    /// its TBSCertificate, counting the optional version as the first.
    static func spki(ofCertificate der: Data) -> Data? {
        let bytes = [UInt8](der)
        guard let certificate = element(bytes, at: 0, end: bytes.count), certificate.tag == 0x30,
              let tbs = element(bytes, at: certificate.content, end: certificate.end), tbs.tag == 0x30 else { return nil }
        var offset = tbs.content
        if let version = element(bytes, at: offset, end: tbs.end), version.tag == 0xA0 { offset = version.end }
        // serialNumber, signature, issuer, validity, subject
        for _ in 0..<5 {
            guard let field = element(bytes, at: offset, end: tbs.end) else { return nil }
            offset = field.end
        }
        guard let spki = element(bytes, at: offset, end: tbs.end), spki.tag == 0x30 else { return nil }
        return Data(bytes[spki.start..<spki.end])
    }

    /// One DER element at `offset`: its tag, where it starts, where its content starts and where it ends.
    private static func element(_ bytes: [UInt8], at offset: Int, end: Int) -> (tag: UInt8, start: Int, content: Int, end: Int)? {
        guard offset >= 0, offset + 2 <= end else { return nil }
        var length = Int(bytes[offset + 1])
        var content = offset + 2
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count), content + count <= end else { return nil }
            length = 0
            for index in 0..<count { length = length << 8 | Int(bytes[content + index]) }
            content += count
        }
        guard length >= 0, content + length <= end else { return nil }
        return (bytes[offset], offset, content, content + length)
    }
}

/// Accepts a handheld's TLS certificate only when its key is the one gizlet.io
/// recorded: no certificate authority, no hostname check and no exception.
/// Without an expected key it only notes the key presented and refuses, to
/// learn which handheld answers at an address.
public final class LANPinning: NSObject, URLSessionDelegate, @unchecked Sendable {
    public let expected: String?
    private let lock = NSLock()
    private var lastPresented: String?

    public init(expected: String?) {
        self.expected = expected
    }

    /// The key the server presented last, whether or not it was accepted.
    public var presented: String? { lock.withLock { lastPresented } }

    /// Whether a server presenting `presented` is the one expected.
    public static func accepts(_ presented: String?, expected: String?) -> Bool {
        guard let presented, let expected else { return false }
        return presented == expected
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let key = LANKey.fingerprint(of: trust)
        lock.withLock { lastPresented = key }
        if Self.accepts(key, expected: expected) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// A session to a handheld: nothing cached or kept, no proxy, short timeouts.
    public static func configuration(timeout: TimeInterval = 30) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [:]
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpMaximumConnectionsPerHost = 4
        return configuration
    }
}

// MARK: Errors

public enum HandheldError: Error, Equatable, LocalizedError {
    /// Nothing answered at the address.
    case unreachable
    /// The server presented another key than the one gizlet.io recorded; nothing was sent to it.
    case mismatch(expected: String, presented: String)
    /// The handheld answered with an error.
    case refused(status: Int, code: String, message: String)
    /// gizlet.io would not sign a ticket for this handheld.
    case ticket(code: String, message: String)
    case badAnswer
    /// The local file changed while it was sent.
    case fileChanged

    public var errorDescription: String? {
        switch self {
        case .unreachable: "The handheld cannot be reached on this network"
        case .mismatch: "The handheld's certificate is not the one gizlet.io recorded"
        case .refused(_, _, let message): message
        case .ticket(_, let message): message
        case .badAnswer: "The handheld sent an answer this version cannot read"
        case .fileChanged: "The file changed while it was being sent"
        }
    }

    /// Whether the session is gone, so connecting again may help.
    public var isUnauthorized: Bool { if case .refused(401, _, _) = self { true } else { false } }
}

// MARK: Answers of the handheld

/// `GET /api/info`.
public struct HandheldInfo: Decodable, Equatable, Sendable {
    public struct Place: Decodable, Equatable, Identifiable, Sendable {
        /// `home`, `tf1`, `tf2`, `profile`, `device` or `root`.
        public var id: String
        public var path: String

        public init(id: String, path: String) {
            self.id = id
            self.path = path
        }
    }

    public struct Storage: Decodable, Equatable, Identifiable, Sendable {
        /// `data` (or `system`), `tf1` (`/media/tf1`), or `tf2` (`/media/tf2`).
        public var id: String
        public var path: String
        public var fs: String?
        public var free: UInt64
        public var total: UInt64

        public init(id: String, path: String, fs: String? = nil, free: UInt64, total: UInt64) {
            self.id = id
            self.path = path
            self.fs = fs
            self.free = free
            self.total = total
        }

        /// Whether this volume is the TF1 exFAT user data partition (`/media/tf1`).
        public var isTF1UserData: Bool {
            id == "tf1" || path == "/media/tf1"
        }

        /// Whether this volume is the TF2 external card (`/media/tf2`).
        public var isTF2: Bool {
            id == "tf2" || path == "/media/tf2"
        }

        /// Whether this volume is the ext4 system data partition (`/var/lib/gizlet` or legacy `/data`).
        public var isSystemData: Bool {
            id == "data" || id == "system" || path == "/var/lib/gizlet" || path == "/data"
        }
    }

    /// The battery (`system.battery`) where Gizlet OS reports it; none on older systems and on computers.
    public struct Battery: Decodable, Equatable, Sendable {
        /// 0 to 100.
        public var percent: Int
        public var charging: Bool

        public init(percent: Int, charging: Bool = false) {
            self.percent = percent
            self.charging = charging
        }

        enum CodingKeys: String, CodingKey { case percent, charging }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            percent = min(100, max(0, try container.decode(Int.self, forKey: .percent)))
            charging = try container.decodeIfPresent(Bool.self, forKey: .charging) ?? false
        }
    }

    public struct System: Decodable, Equatable, Sendable {
        public var base: String?
        public var launcher: String?
        public var runtime: String?
        public var runtimeSHA256: String?
        public var channel: String?
        public var os: String?
        public var model: String?
        public var kernel: String?
        public var gizletOS: Bool
        public var storage: [Storage]
        public var battery: Battery?

        enum CodingKeys: String, CodingKey {
            case base, launcher, runtime, channel, os, model, kernel, storage, battery
            case runtimeSHA256 = "runtime_sha256"
            case gizletOS = "gizlet_os"
        }

        public init(base: String? = nil, launcher: String? = nil, runtime: String? = nil, runtimeSHA256: String? = nil, channel: String? = nil, os: String? = nil,
                    model: String? = nil, kernel: String? = nil, gizletOS: Bool = true, storage: [Storage] = [], battery: Battery? = nil) {
            self.base = base
            self.launcher = launcher
            self.runtime = runtime
            self.runtimeSHA256 = runtimeSHA256
            self.channel = channel
            self.os = os
            self.model = model
            self.kernel = kernel
            self.gizletOS = gizletOS
            self.storage = storage
            self.battery = battery
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            base = try container.decodeIfPresent(String.self, forKey: .base)
            launcher = try container.decodeIfPresent(String.self, forKey: .launcher)
            runtime = try container.decodeIfPresent(String.self, forKey: .runtime)
            runtimeSHA256 = try container.decodeIfPresent(String.self, forKey: .runtimeSHA256)
            channel = try container.decodeIfPresent(String.self, forKey: .channel)
            os = try container.decodeIfPresent(String.self, forKey: .os)
            model = try container.decodeIfPresent(String.self, forKey: .model)
            kernel = try container.decodeIfPresent(String.self, forKey: .kernel)
            gizletOS = try container.decodeIfPresent(Bool.self, forKey: .gizletOS) ?? false
            storage = try container.decodeIfPresent([Storage].self, forKey: .storage) ?? []
            // A battery it cannot read is no battery, not a handheld it cannot show.
            battery = (try? container.decodeIfPresent(Battery.self, forKey: .battery)) ?? nil
        }

        /// Whether the handheld reports a separate TF1 user storage volume (`/media/tf1`, `storage-v2`).
        public var hasSeparateTF1Storage: Bool {
            storage.contains(where: \.isTF1UserData)
        }

        /// Whether a release bundle carries a different Runtime image than the handheld is running.
        /// Prefers SHA-256 comparison (for content-addressed `r1-<hex>` IDs) and falls back to
        /// comparing the legacy release tag on older handhelds that omit `runtime_sha256`.
        public func needsRuntimeUpdate(bundleTag: String, bundleRuntimeSHA256: String) -> Bool {
            if let sha = runtimeSHA256?.trimmingCharacters(in: .whitespacesAndNewlines), !sha.isEmpty {
                return sha.caseInsensitiveCompare(bundleRuntimeSHA256) != .orderedSame
            }
            return runtime != bundleTag
        }
    }

    public var device: String
    public var places: [Place]
    /// Where packages go on their way to being installed.
    public var uploads: String
    public var system: System?

    public init(device: String, places: [Place] = [], uploads: String = "/data/device/remote-uploads", system: System? = nil) {
        self.device = device
        self.places = places
        self.uploads = uploads
        self.system = system
    }

    enum CodingKeys: String, CodingKey { case device, places, uploads, system }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        device = try container.decodeIfPresent(String.self, forKey: .device) ?? ""
        places = try container.decodeIfPresent([Place].self, forKey: .places) ?? []
        uploads = try container.decodeIfPresent(String.self, forKey: .uploads) ?? "/data/device/remote-uploads"
        system = try? container.decodeIfPresent(System.self, forKey: .system)
    }
}

/// A game, app or service installed on the handheld (`GET /api/apps`).
public struct HandheldProgram: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    /// `game`, `app` or `service`.
    public var kind: String
    public var color: String?
    public var size: UInt64?
    /// The Store repository it came from.
    public var source: String?
    public var running: Bool?
    /// The systemd unit name for a service, when reported by `/api/apps`.
    public var unit: String?
    /// Installed hosted asset slot names when reported by the handheld (`installed_assets`).
    public var installedAssets: [String]?

    public init(id: String, name: String, version: String, kind: String = "app", color: String? = nil, size: UInt64? = nil, source: String? = nil,
                running: Bool? = nil, unit: String? = nil, installedAssets: [String]? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.kind = kind
        self.color = color
        self.size = size
        self.source = source
        self.running = running
        self.unit = unit
        self.installedAssets = installedAssets
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version, kind, color, size, source, running, unit
        case installedAssets = "installed_assets"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "app"
        color = try container.decodeIfPresent(String.self, forKey: .color)
        size = try container.decodeIfPresent(UInt64.self, forKey: .size)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        running = try container.decodeIfPresent(Bool.self, forKey: .running)
        unit = try container.decodeIfPresent(String.self, forKey: .unit)
        installedAssets = try? container.decodeIfPresent([String].self, forKey: .installedAssets)
    }

    public var isService: Bool { kind == "service" }
}

/// A folder on the handheld (`GET /api/list`).
public struct HandheldListing: Decodable, Equatable, Sendable {
    public struct Entry: Decodable, Equatable, Identifiable, Sendable {
        public var id: String { name }
        public var name: String
        public var dir: Bool
        public var size: UInt64?
        public var items: UInt32?
        public var modified: String?
        public var link: String?
        public var special: Bool

        public init(name: String, dir: Bool, size: UInt64? = nil, items: UInt32? = nil, modified: String? = nil, link: String? = nil, special: Bool = false) {
            self.name = name
            self.dir = dir
            self.size = size
            self.items = items
            self.modified = modified
            self.link = link
            self.special = special
        }

        enum CodingKeys: String, CodingKey { case name, dir, size, items, modified, link, special }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            dir = try container.decodeIfPresent(Bool.self, forKey: .dir) ?? false
            size = try container.decodeIfPresent(UInt64.self, forKey: .size)
            items = try container.decodeIfPresent(UInt32.self, forKey: .items)
            modified = try container.decodeIfPresent(String.self, forKey: .modified)
            link = try container.decodeIfPresent(String.self, forKey: .link)
            special = try container.decodeIfPresent(Bool.self, forKey: .special) ?? false
        }

        public var modifiedDate: Date? { modified.flatMap(parseServerDate) }
    }

    public var path: String
    public var entries: [Entry]
    public var free: UInt64?
    public var total: UInt64?
    public var readonly: Bool

    public init(path: String, entries: [Entry], free: UInt64? = nil, total: UInt64? = nil, readonly: Bool = false) {
        self.path = path
        self.entries = entries
        self.free = free
        self.total = total
        self.readonly = readonly
    }

    enum CodingKeys: String, CodingKey { case path, entries, free, total, readonly }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? "/"
        entries = try container.decodeIfPresent([Entry].self, forKey: .entries) ?? []
        free = try container.decodeIfPresent(UInt64.self, forKey: .free)
        total = try container.decodeIfPresent(UInt64.self, forKey: .total)
        readonly = try container.decodeIfPresent(Bool.self, forKey: .readonly) ?? false
    }

    /// Folders first, then by name as Finder sorts.
    public var sorted: [Entry] {
        entries.sorted { a, b in
            if a.dir != b.dir { return a.dir }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

/// Where a package sent to a handheld came from in the Store, as its `device/store/origins.json`
/// keeps it: `POST /api/install`'s `origin`. Every install overwrites the record; it only says where
/// the installed copy came from, so the handheld's updates and channel ask that Store entry.
public struct HandheldOrigin: Encodable, Equatable, Sendable {
    public var repo: String
    public var repositoryID: UInt64?
    public var version: String
    public var tag: String
    public var sha256: String
    public var channel: StoreChannel
    public var category: String?
    public var assets: [ManifestAsset]?

    enum CodingKeys: String, CodingKey {
        case repo, version, tag, sha256, channel, category, assets
        case repositoryID = "repository_id"
    }

    public init(repo: String, repositoryID: UInt64?, version: String, tag: String? = nil, sha256: String,
                channel: StoreChannel, category: String? = nil, assets: [ManifestAsset]? = nil) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.version = version
        self.tag = tag ?? "v\(version)"
        self.sha256 = sha256
        self.channel = channel
        self.category = category
        self.assets = assets?.isEmpty == true ? nil : assets
    }

    /// The release a cached handheld package was downloaded as, recording only hosted assets actually installed.
    public init(_ package: CachedHandheldPackage, includedOptionalAssets: Set<String> = []) {
        let split = package.hostedAssets
            .filter { $0.required || includedOptionalAssets.contains($0.name) }
            .map(\.manifestAsset)
        self.init(repo: package.repo, repositoryID: package.repositoryID, version: package.version,
                  sha256: package.sha256, channel: package.channel, assets: split.isEmpty ? nil : split)
    }
}

/// A companion `.gzla` asset pack to upload alongside a Schema 4 `.gzl` into the same remote job folder.
public struct HandheldAssetUpload: Equatable, Sendable {
    /// Canonical `<id>-assets-<name>.gzla` filename on the handheld.
    public var fileName: String
    /// Local `.gzla` file on this Mac.
    public var url: URL

    public init(fileName: String, url: URL) {
        self.fileName = fileName
        self.url = url
    }
}

/// What a handheld's `device/store/origins.json` says of its Store installs: where each came
/// from and the channel it is updated on. The Apps tab offers updates and marks development
/// releases from it; a handheld with no Store installs has no file.
public enum HandheldOrigins {
    /// Its path under the handheld's `device` place.
    public static let file = "store/origins.json"

    public struct Record: Equatable, Sendable {
        public var repo: String?
        public var repositoryID: UInt64?
        /// `dev` when the record says so; anything else, or none, is stable.
        public var channel: StoreChannel
        /// Hosted `.gzla` asset packs recorded as installed in `origins.json`, if present.
        public var assets: [ManifestAsset]?

        public init(repo: String? = nil, repositoryID: UInt64? = nil, channel: StoreChannel = .stable,
                    assets: [ManifestAsset]? = nil) {
            self.repo = repo
            self.repositoryID = repositoryID
            self.channel = channel
            self.assets = assets?.isEmpty == true ? nil : assets
        }
    }

    /// The records by app ID; none when the file cannot be read.
    public static func read(_ data: Data) -> [String: Record] { parse(data) ?? [:] }

    /// The largest file read.
    public static let limit = 4 << 20

    /// The records from downloading the file. A handheld without one (404) has recorded no Store
    /// install yet; a read that failed or a file it cannot understand is an error, so a check that
    /// needs a program's channel does not guess it from its version.
    public static func records(_ download: Result<Data, Error>) throws -> [String: Record] {
        switch download {
        case .success(let data):
            guard data.count <= limit, let records = parse(data) else { throw HandheldError.badAnswer }
            return records
        case .failure(HandheldError.refused(status: 404, _, _)):
            return [:]
        case .failure(let error):
            throw error
        }
    }

    private static func parse(_ data: Data) -> [String: Record]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var records: [String: Record] = [:]
        for (id, value) in root {
            guard let record = value as? [String: Any] else { continue }
            let repositoryID = (record["repository_id"] as? NSNumber).flatMap { $0.int64Value > 0 ? UInt64($0.int64Value) : nil }
            let assets: [ManifestAsset]? = (record["assets"] as? [Any]).flatMap { raw in
                guard let bytes = try? JSONSerialization.data(withJSONObject: raw),
                      let decoded = try? JSONDecoder().decode([ManifestAsset].self, from: bytes),
                      !decoded.isEmpty else { return nil }
                return decoded
            }
            records[id] = Record(repo: record["repo"] as? String, repositoryID: repositoryID,
                                 channel: record["channel"] as? String == "dev" ? .dev : .stable,
                                 assets: assets)
        }
        return records
    }

    /// The channel a program installed from the Store is updated on: its record's, else dev for a
    /// development version, else stable. None for a program installed from a file.
    public static func channel(of program: HandheldProgram, in records: [String: Record]) -> StoreChannel? {
        guard let repo = program.source, !repo.isEmpty else { return nil }
        if let record = records[program.id] { return record.channel }
        return GizletVersion.isPrerelease(program.version) ? .dev : .stable
    }

    /// Whether the copy an update was found for is still the one installed, from the same Store
    /// entry and on the channel the update is for. An update replaces only that copy; an explicit
    /// install replaces whatever has the app ID. `repositoryID` is the repository the update was
    /// found in: a copy recorded from another one (a renamed repository whose old name was taken
    /// again) is not that copy, though its name, version and channel match.
    public static func isStill(_ program: HandheldProgram, on channel: StoreChannel, repositoryID: UInt64? = nil,
                               in programs: [HandheldProgram], records: [String: Record]) -> Bool {
        guard let current = programs.first(where: { sameCopy($0, program) }) else { return false }
        if let repositoryID, let recorded = records[current.id]?.repositoryID, recorded != repositoryID { return false }
        return Self.channel(of: current, in: records) == channel
    }

    /// Whether the copy `update` was found for is still the one installed (`isStill`).
    public static func isStill(_ update: HandheldUpdate, in programs: [HandheldProgram], records: [String: Record]) -> Bool {
        isStill(update.program, on: update.channel, repositoryID: update.repositoryID, in: programs, records: records)
    }

    /// Whether two listings of a program are the same installed copy: the same version from the
    /// same Store entry (whether it runs, or its size, do not matter).
    public static func sameCopy(_ a: HandheldProgram, _ b: HandheldProgram) -> Bool {
        a.id == b.id && a.version == b.version && a.source == b.source
    }

    /// The updates still for copies installed now: one whose copy was updated, replaced or
    /// uninstalled since it was found goes, whatever the Store said.
    public static func keep(_ updates: [String: HandheldUpdate], for programs: [HandheldProgram]) -> [String: HandheldUpdate] {
        updates.filter { _, update in programs.contains { sameCopy($0, update.program) } }
    }

    /// What the Store answered that the Apps tab offers, by app ID: a newer version of a program
    /// installed from the Store, on the channel it was asked for. Going back to an older version
    /// (after a channel was switched) is not offered here. `records` are the origins the Store was
    /// asked with: each update keeps the repository its copy was recorded from.
    public static func updates(_ statuses: [StoreUpdateStatus], for programs: [HandheldProgram],
                               records: [String: Record] = [:]) -> [String: HandheldUpdate] {
        var found: [String: HandheldUpdate] = [:]
        for status in statuses where status.hasUpdate && !status.isDowngrade {
            guard let version = status.version,
                  let program = programs.first(where: { $0.id == status.appID && $0.source?.isEmpty == false }),
                  GizletVersion.compare(version, program.version) > 0 else { continue }
            found[program.id] = HandheldUpdate(status: status, program: program,
                                               repositoryID: records[program.id]?.repositoryID ?? status.repositoryID)
        }
        return found
    }
}

/// An update the Store has for a program on a handheld, with the installed copy it was found for:
/// it replaces only that copy.
public struct HandheldUpdate: Equatable, Sendable {
    public var status: StoreUpdateStatus
    public var program: HandheldProgram
    /// The repository the copy was installed from, as recorded on the handheld, else the one the
    /// Store answered for; nil when neither is known.
    public var repositoryID: UInt64?

    public init(status: StoreUpdateStatus, program: HandheldProgram, repositoryID: UInt64? = nil) {
        self.status = status
        self.program = program
        self.repositoryID = repositoryID
    }

    public var version: String { status.version ?? "" }
    public var channel: StoreChannel { status.channel ?? .stable }

    /// Whether a package downloaded for this update is the app it was found for, from the same
    /// repository: a renamed repository's old name taken by another since the check downloads
    /// that one's package, which an update does not install.
    public func fits(_ package: CachedHandheldPackage) -> Bool {
        guard package.id == program.id else { return false }
        guard let repositoryID, let packageRepositoryID = package.repositoryID, packageRepositoryID != 0 else { return true }
        return packageRepositoryID == repositoryID
    }
}

/// What installing a package did (`POST /api/install`).
public struct HandheldInstalled: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var updated: Bool
    /// The handheld recorded the Store origin sent with the install. Gizlet OS before it took
    /// one installs the package as a file and does not say so.
    public var originRecorded: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, version, updated
        case originRecorded = "origin_recorded"
    }

    public init(id: String, name: String, version: String, updated: Bool, originRecorded: Bool = false) {
        self.id = id
        self.name = name
        self.version = version
        self.updated = updated
        self.originRecorded = originRecorded
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
        updated = try container.decodeIfPresent(Bool.self, forKey: .updated) ?? false
        originRecorded = try container.decodeIfPresent(Bool.self, forKey: .originRecorded) ?? false
    }
}

/// A path on the handheld: `/` and the names below it.
public enum HandheldPath {
    public static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    public static func parent(_ path: String) -> String {
        let parts = components(path)
        return parts.isEmpty ? "/" : "/" + parts.dropLast().joined(separator: "/")
    }

    public static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }
}

// MARK: The connection

/// One handheld of the account at one address, over HTTPS pinned to its key.
/// The first request connects: the handheld's nonce, a ticket gizlet.io signs
/// for it, and a session in exchange, kept only in memory. A request the
/// handheld refuses with 401 connects again once.
public actor HandheldLink {
    /// The steps of connecting, as the connecting page shows them.
    public enum Step: Int, Sendable { case found = 0, ticket, session }

    public nonisolated let deviceID: String
    public nonisolated let key: String
    public nonisolated let base: URL
    private let session: URLSession
    private let ownsSession: Bool
    private let pinning: LANPinning?
    /// Asks gizlet.io for a ticket for a nonce.
    private let ticket: @Sendable (String) async throws -> String
    /// `X-Gizlet-Client`: the handheld matches the parts of an upload to it.
    private let clientTag = String(UInt64.random(in: 1...UInt64.max), radix: 16)
    private var token: String?
    private var connecting: Task<Void, Error>?
    /// Set by `disconnect()`: nothing is asked of gizlet.io or the handheld any more.
    private var closed = false

    /// The size of each part of an upload; the handheld takes at most 8 MiB.
    public static let chunk: UInt64 = 8 << 20

    public init(deviceID: String, key: String, base: URL, session: URLSession? = nil, ticket: @escaping @Sendable (String) async throws -> String) {
        self.deviceID = deviceID
        self.key = key
        self.base = base
        self.ticket = ticket
        if let session {
            self.session = session
            ownsSession = false
            pinning = nil
        } else {
            let pinning = LANPinning(expected: key)
            self.pinning = pinning
            self.session = URLSession(configuration: LANPinning.configuration(), delegate: pinning, delegateQueue: nil)
            ownsSession = true
        }
    }

    deinit {
        if ownsSession { session.invalidateAndCancel() }
    }

    /// `https://<address>`, an IPv6 address in brackets (with zone `%` escaped as `%25`); `host:port` stays as it is.
    public static func baseURL(_ address: String) -> URL? {
        let isIPv6 = address.filter { $0 == ":" }.count >= 2 && !address.hasPrefix("[")
        let escaped = isIPv6 ? address.replacingOccurrences(of: "%", with: "%25") : address
        let host = isIPv6 ? "[\(escaped)]" : escaped
        return URL(string: "https://\(host)")
    }

    public var isConnected: Bool { token != nil }

    /// Connects now, reporting each step: a nonce, a ticket for it, and the session.
    public func connect(progress: (@Sendable (Step) -> Void)? = nil) async throws {
        guard !closed else { throw CancellationError() }
        if let connecting {
            try await connecting.value
            return
        }
        let task = Task { try await self.handshake(progress: progress) }
        connecting = task
        defer { connecting = nil }
        try await task.value
    }

    private func handshake(progress: (@Sendable (Step) -> Void)?) async throws {
        token = nil
        let nonce = try await challenge()
        progress?(.ticket)
        guard !closed else { throw CancellationError() }
        let signed = try await ticket(nonce)
        guard !closed else { throw CancellationError() }
        progress?(.session)
        struct Answer: Decodable { var token: String }
        let answer: Answer = try await json("POST", "/lan/v1/session", body: ["ticket": signed], authorized: false)
        guard !answer.token.isEmpty else { throw HandheldError.badAnswer }
        guard !closed else {
            // Closed while the session was being made: it is ended at once.
            token = answer.token
            _ = try? await perform("DELETE", "/lan/v1/session", retry: false, ending: true)
            token = nil
            throw CancellationError()
        }
        token = answer.token
    }

    /// A new nonce of the handheld, valid for two minutes and once.
    public func challenge() async throws -> String {
        struct Answer: Decodable { var nonce: String }
        let answer: Answer = try await json("GET", "/lan/v1/challenge", authorized: false)
        guard !answer.nonce.isEmpty else { throw HandheldError.badAnswer }
        return answer.nonce
    }

    /// Ends this Mac's session on the handheld and closes the link: a connection
    /// under way stops, and every later request fails without asking gizlet.io
    /// for a ticket or the handheld for anything.
    public func disconnect() async {
        closed = true
        connecting?.cancel()
        guard token != nil else { return }
        _ = try? await perform("DELETE", "/lan/v1/session", retry: false, ending: true)
        token = nil
    }

    public var isClosed: Bool { closed }

    // MARK: The remote API

    public func info() async throws -> HandheldInfo {
        try await json("GET", "/api/info")
    }

    public func programs() async throws -> [HandheldProgram] {
        struct Answer: Decodable { var programs: [HandheldProgram] }
        let answer: Answer = try await json("GET", "/api/apps")
        return answer.programs
    }

    public func uninstall(_ id: String) async throws {
        _ = try await perform("POST", "/api/apps/\(try segment(id))/uninstall")
    }

    public func start(_ id: String) async throws {
        _ = try await perform("POST", "/api/apps/\(try segment(id))/start")
    }

    public func list(_ path: String) async throws -> HandheldListing {
        try await json("GET", "/api/list", query: [URLQueryItem(name: "path", value: path)])
    }

    public func makeFolder(_ path: String) async throws {
        _ = try await perform("POST", "/api/mkdir", body: try JSONEncoder().encode(["path": path]))
    }

    /// Ensures POSIX directory `remotePath` and any missing parent segments exist on the handheld.
    /// Segments already present in `knownDirs` are skipped; on `409 exists`, verifies via `list(_:)`
    /// that the existing path is a directory and rethrows if a regular file occupies that path.
    @discardableResult
    public func ensureDirectory(_ remotePath: String, knownDirs: Set<String> = []) async throws -> Set<String> {
        var known = knownDirs
        let parts = HandheldPath.components(remotePath)
        guard !parts.isEmpty else {
            known.insert("/")
            return known
        }
        let normalized = "/" + parts.joined(separator: "/")
        if known.contains(normalized) { return known }

        var current = ""
        for part in parts {
            current += "/" + part
            if known.contains(current) { continue }
            do {
                try await makeFolder(current)
                known.insert(current)
            } catch let error as HandheldError where isExistsConflict(error) {
                do {
                    _ = try await list(current)
                    known.insert(current)
                } catch let listError as HandheldError where !listError.isUnauthorized && listError != .unreachable {
                    throw error
                }
            }
        }
        return known
    }

    private func isExistsConflict(_ error: HandheldError) -> Bool {
        if case .refused(let status, let code, _) = error {
            return status == 409 && code == "exists"
        }
        return false
    }

    public func delete(_ paths: [String]) async throws {
        _ = try await perform("POST", "/api/delete", body: try JSONEncoder().encode(["paths": paths]))
    }

    /// Downloads a file from the handheld into `destination`, replacing what is there.
    public func download(_ path: String, to destination: URL,
                         progress: (@Sendable (UInt64, UInt64?) -> Void)? = nil) async throws {
        try await save("/api/file", query: [URLQueryItem(name: "path", value: path)], to: destination, progress: progress)
    }

    /// Reads a small file from the handheld into memory. One longer than `limit` bytes is refused
    /// (`HandheldError.badAnswer`) as soon as it says so or its bytes go past the limit, never
    /// received or kept whole.
    public func read(_ path: String, limit: Int) async throws -> Data {
        try await read("/api/file", query: [URLQueryItem(name: "path", value: path)], limit: limit)
    }

    /// Reads the last `lines` lines of this boot's log (all units, `session`, or one unit), as text.
    public func logs(unit: String = HandheldLogs.allUnit, lines: Int = HandheldLogs.defaultLines) async throws -> String {
        let clamped = min(max(lines, 1), 20_000)
        let (data, _) = try await perform("GET", "/api/logs", query: [
            URLQueryItem(name: "unit", value: HandheldLogs.normalizeUnit(unit)),
            URLQueryItem(name: "download", value: "1"),
            URLQueryItem(name: "lines", value: String(clamped)),
        ], timeout: 60)
        return String(decoding: data, as: UTF8.self)
    }

    /// Saves this boot's log (all units, `session`, or one unit), as text, into `destination`.
    public func saveLog(unit: String = HandheldLogs.allUnit, to destination: URL) async throws {
        try await save("/api/logs", query: [
            URLQueryItem(name: "unit", value: HandheldLogs.normalizeUnit(unit)),
            URLQueryItem(name: "download", value: "1"),
        ], to: destination, timeout: 120)
    }

    /// Sends a file to `remotePath` on the handheld in parts, and returns where it went.
    public func upload(_ file: URL, to remotePath: String, replace: Bool = false,
                       progress: @escaping @Sendable (UInt64, UInt64) -> Void = { _, _ in }) async throws -> String {
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64 ?? 0
        struct Start: Encodable { var path: String; var size: UInt64; var replace: Bool; var token: String }
        struct Started: Decodable { var id: String; var path: String?; var offset: UInt64?; var done: Bool? }
        struct Moved: Decodable { var offset: UInt64; var done: Bool? }
        let started: Started = try await json("POST", "/api/uploads",
                                              body: Start(path: remotePath, size: size, replace: replace, token: UUID().uuidString.lowercased()))
        let id = try segment(started.id)
        var offset = started.offset ?? 0
        var done = started.done ?? (size == 0)
        let highWater = MonotonicProgress(initial: done ? size : offset)
        progress(done ? size : offset, size)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        do {
            while !done {
                try Task.checkCancellation()
                guard offset < size else { throw HandheldError.badAnswer }
                let length = min(Self.chunk, size - offset)
                try handle.seek(toOffset: offset)
                let data = try handle.read(upToCount: Int(length)) ?? Data()
                guard UInt64(data.count) == length else { throw HandheldError.fileChanged }
                let chunkStart = offset
                let (body, _) = try await perform(
                    "PUT", "/api/uploads/\(id)", body: data, contentType: "application/octet-stream",
                    headers: ["Content-Range": "bytes \(offset)-\(offset + length - 1)/\(size)"],
                    accepting: [409], timeout: 180,
                    uploadProgress: { sent in
                        let candidate = min(chunkStart &+ UInt64(max(0, sent)), size)
                        if let advanced = highWater.advance(to: candidate) {
                            progress(advanced, size)
                        }
                    }
                )
                guard let moved = try? JSONDecoder().decode(Moved.self, from: body), moved.offset <= size else { throw HandheldError.badAnswer }
                offset = moved.offset
                done = moved.done ?? false
                let confirmed = done ? size : offset
                if let advanced = highWater.advance(to: confirmed) {
                    progress(advanced, size)
                } else if done {
                    progress(size, size)
                }
            }
        } catch {
            _ = try? await perform("DELETE", "/api/uploads/\(id)", retry: false)
            throw error
        }
        return started.path ?? remotePath
    }

    /// The phase of a remote install or system update: transferring file(s) vs. installing/applying on the handheld.
    public enum InstallStage: Sendable, Equatable {
        case uploading
        case installing
    }

    /// Uploads a `.gzl` (and any companion `.gzla` asset packs for Schema 4) into a folder of its
    /// own under `uploads` and installs it. It replaces whatever the handheld has installed with
    /// its app ID, from another repository or a file too, and every profile keeps its saves. With
    /// `origin`, the Store release it was downloaded as, the handheld records where it came from,
    /// over any earlier record, so its Store updates it from there.
    ///
    /// `check` runs once the package and all companion assets are on the handheld, right before it
    /// is installed: when it throws, the folder is deleted and nothing is installed, as an update
    /// does whose app changed on the handheld while it was uploading.
    public func install(_ package: URL, uploads: String, origin: HandheldOrigin? = nil, assets: [HandheldAssetUpload] = [],
                        check: (@Sendable () async throws -> Void)? = nil,
                        stage: (@Sendable (InstallStage) -> Void)? = nil,
                        progress: @escaping @Sendable (UInt64, UInt64) -> Void = { _, _ in }) async throws -> HandheldInstalled {
        let name = package.pathExtension.lowercased() == "gzl" ? package.lastPathComponent : package.deletingPathExtension().lastPathComponent + ".gzl"
        let folder = HandheldPath.join(uploads, Self.randomName())
        let packageSize = (try? FileManager.default.attributesOfItem(atPath: package.path)[.size] as? UInt64) ?? 0
        let assetSizes = assets.map { (try? FileManager.default.attributesOfItem(atPath: $0.url.path)[.size] as? UInt64) ?? 0 }
        let combinedTotal = packageSize + assetSizes.reduce(UInt64(0), +)
        var uploadedBase: UInt64 = 0
        stage?(.uploading)
        let path: String
        do {
            if assets.isEmpty {
                path = try await upload(package, to: HandheldPath.join(folder, name), progress: progress)
            } else {
                let codeBase = uploadedBase
                path = try await upload(package, to: HandheldPath.join(folder, name)) { done, _ in
                    progress(codeBase + done, combinedTotal)
                }
                uploadedBase += packageSize
                for (asset, assetSize) in zip(assets, assetSizes) {
                    let assetBase = uploadedBase
                    _ = try await upload(asset.url, to: HandheldPath.join(folder, asset.fileName)) { done, _ in
                        progress(assetBase + done, combinedTotal)
                    }
                    uploadedBase += assetSize
                }
            }
        } catch {
            try? await delete([folder])
            throw error
        }
        if let check {
            do {
                try await check()
            } catch {
                try? await delete([folder])
                throw error
            }
        }
        stage?(.installing)
        do {
            return try await json("POST", "/api/install", body: InstallRequest(path: path, origin: origin), timeout: 300)
        } catch {
            // Best-effort cleanup in case an older handheld OS did not remove companion `.gzla` files on error.
            if !assets.isEmpty { try? await delete([folder]) }
            throw error
        }
    }

    private struct InstallRequest: Encodable {
        var path: String
        var origin: HandheldOrigin?
    }

    /// What a system update file does: the Runtime image, or the Launcher.
    public enum SystemPart: String, Sendable { case runtime, launcher }

    /// Uploads a Runtime image (`.sqfs`) or a signed Launcher (`.gizlet`) and applies it; returns what the handheld said.
    public func updateSystem(_ part: SystemPart, file: URL, uploads: String,
                             stage: (@Sendable (InstallStage) -> Void)? = nil,
                             progress: @escaping @Sendable (UInt64, UInt64) -> Void = { _, _ in }) async throws -> String {
        stage?(.uploading)
        let path = try await upload(file, to: HandheldPath.join(HandheldPath.join(uploads, Self.randomName()), file.lastPathComponent), progress: progress)
        stage?(.installing)
        struct Answer: Decodable { var output: String? }
        let answer: Answer = try await json("POST", "/api/system/\(part.rawValue)", body: ["path": path], timeout: 600)
        return answer.output ?? ""
    }

    public enum Power: String, Sendable {
        case restartLauncher = "restart-launcher"
        case reboot
    }

    public func power(_ what: Power) async throws {
        _ = try await perform("POST", "/api/system/\(what.rawValue)")
    }

    // MARK: Requests

    private static func randomName() -> String {
        String(UInt64.random(in: 1...UInt64.max), radix: 36)
    }

    /// A value for one path segment.
    private func segment(_ value: String) throws -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard !value.isEmpty, value != ".", value != "..", let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw HandheldError.badAnswer
        }
        return encoded
    }

    private func url(_ path: String, query: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw HandheldError.badAnswer }
        components.percentEncodedPath = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw HandheldError.badAnswer }
        return url
    }

    private func sessionToken() async throws -> String {
        if let token { return token }
        guard !closed else { throw CancellationError() }
        try await connect()
        guard let token else { throw HandheldError.refused(status: 401, code: "unauthorized", message: "The handheld did not start a session") }
        return token
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem], contentType: String?, headers: [String: String],
                         authorized: Bool, timeout: TimeInterval) async throws -> URLRequest {
        var request = URLRequest(url: try url(path, query: query))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(clientTag, forHTTPHeaderField: "X-Gizlet-Client")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if authorized { request.setValue("Bearer \(try await sessionToken())", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// Turns a failed connection into what happened: the wrong key, a cancellation or no answer.
    private func failure(_ error: Error) -> Error {
        if let presented = pinning?.presented, presented != key { return HandheldError.mismatch(expected: key, presented: presented) }
        if error is CancellationError { return error }
        if let error = error as? URLError, error.code == .cancelled {
            return Task.isCancelled ? CancellationError() : HandheldError.unreachable
        }
        return HandheldError.unreachable
    }

    private func refusal(_ data: Data, status: Int) -> HandheldError {
        struct Body: Decodable { var code: String?; var message: String? }
        let body = try? JSONDecoder().decode(Body.self, from: data)
        return .refused(status: status, code: body?.code ?? "http_\(status)", message: body?.message ?? "The handheld answered \(status)")
    }

    @discardableResult
    private func perform(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, contentType: String? = nil,
                         headers: [String: String] = [:], authorized: Bool = true, accepting: Set<Int> = [], timeout: TimeInterval = 30,
                         retry: Bool = true, ending: Bool = false,
                         uploadProgress: (@Sendable (Int64) -> Void)? = nil) async throws -> (Data, HTTPURLResponse) {
        guard !closed || ending else { throw CancellationError() }
        let request = try await request(method, path, query: query, contentType: contentType ?? (body == nil ? nil : "application/json"),
                                        headers: headers, authorized: authorized, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            if let body {
                if let uploadProgress {
                    (data, response) = try await session.upload(for: request, from: body, delegate: HandheldUploadProgress(uploadProgress))
                } else {
                    (data, response) = try await session.upload(for: request, from: body)
                }
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch {
            throw failure(error)
        }
        guard let http = response as? HTTPURLResponse else { throw HandheldError.badAnswer }
        if http.statusCode == 401, authorized, retry, !closed {
            token = nil
            return try await perform(method, path, query: query, body: body, contentType: contentType, headers: headers, authorized: true,
                                     accepting: accepting, timeout: timeout, retry: false, uploadProgress: uploadProgress)
        }
        guard (200..<300).contains(http.statusCode) || accepting.contains(http.statusCode) else { throw refusal(data, status: http.statusCode) }
        return (data, http)
    }

    private func json<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], authorized: Bool = true,
                                    timeout: TimeInterval = 30) async throws -> T {
        try decode(await perform(method, path, query: query, authorized: authorized, timeout: timeout).0)
    }

    private func json<T: Decodable, Body: Encodable>(_ method: String, _ path: String, body: Body, authorized: Bool = true,
                                                     timeout: TimeInterval = 30) async throws -> T {
        try decode(await perform(method, path, body: try JSONEncoder().encode(body), authorized: authorized, timeout: timeout).0)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw HandheldError.badAnswer }
        return value
    }

    private func save(_ path: String, query: [URLQueryItem], to destination: URL, timeout: TimeInterval = 60, retry: Bool = true,
                      progress: (@Sendable (UInt64, UInt64?) -> Void)? = nil) async throws {
        guard !closed else { throw CancellationError() }
        let request = try await request("GET", path, query: query, contentType: nil, headers: [:], authorized: true, timeout: timeout)
        let file: URL
        let response: URLResponse
        do {
            if let progress {
                (file, response) = try await session.download(for: request, delegate: HandheldDownloadProgress(progress))
            } else {
                (file, response) = try await session.download(for: request)
            }
        } catch {
            throw failure(error)
        }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw HandheldError.badAnswer }
        if http.statusCode == 401, retry, !closed {
            token = nil
            return try await save(path, query: query, to: destination, timeout: timeout, retry: false, progress: progress)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw refusal((try? Data(contentsOf: file)) ?? Data(), status: http.statusCode)
        }
        if let progress, let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
           let size = attrs[.size] as? UInt64 {
            progress(size, size)
        }
        try Self.replace(destination, with: file)
    }

    private func read(_ path: String, query: [URLQueryItem], limit: Int, retry: Bool = true) async throws -> Data {
        guard !closed else { throw CancellationError() }
        let request = try await request("GET", path, query: query, contentType: nil, headers: [:], authorized: true, timeout: 30)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw failure(error)
        }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw HandheldError.badAnswer }
        if http.statusCode == 401, retry, !closed {
            token = nil
            return try await read(path, query: query, limit: limit, retry: false)
        }
        guard http.expectedContentLength <= Int64(limit) else { throw HandheldError.badAnswer }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < limit else { throw HandheldError.badAnswer }
                data.append(byte)
            }
        } catch let error as HandheldError {
            throw error
        } catch {
            throw failure(error)
        }
        guard (200..<300).contains(http.statusCode) else { throw refusal(data, status: http.statusCode) }
        return data
    }

    /// Puts `file` at `destination`: first beside it, then in its place, so a
    /// file already there stays whole until the new one is ready to take it.
    static func replace(_ destination: URL, with file: URL) throws {
        let fm = FileManager.default
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).download")
        try fm.moveItem(at: file, to: staged)
        do {
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: destination)
            }
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
    }
}

/// Thread-safe monotonic byte high-water mark so 401 retries or 409 offset rewinds never regress upload progress.
private final class MonotonicProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var highWater: UInt64

    init(initial: UInt64) { self.highWater = initial }

    func advance(to candidate: UInt64) -> UInt64? {
        lock.withLock {
            guard candidate > highWater else { return nil }
            highWater = candidate
            return highWater
        }
    }
}

/// Task-level upload delegate reporting body bytes sent without implementing TLS authentication callbacks,
/// so the session's `LANPinning` delegate continues enforcing certificate pinning.
private final class HandheldUploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @Sendable (Int64) -> Void

    init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        report(totalBytesSent)
    }
}

/// Task-level download delegate observing `URLSessionTask.countOfBytesReceived` at full native
/// CFNetwork speed while leaving TLS certificate pinning on the session's `LANPinning` delegate.
private final class HandheldDownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @Sendable (UInt64, UInt64?) -> Void
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?

    init(_ report: @escaping @Sendable (UInt64, UInt64?) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let obs = task.observe(\.countOfBytesReceived, options: [.new]) { [report] task, _ in
            let done = UInt64(max(0, task.countOfBytesReceived))
            guard done > 0 else { return }
            let total: UInt64? = task.countOfBytesExpectedToReceive > 0 ? UInt64(task.countOfBytesExpectedToReceive) : nil
            report(done, total)
        }
        lock.withLock { observation = obs }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let obs = lock.withLock { () -> NSKeyValueObservation? in
            let old = observation
            observation = nil
            return old
        }
        obs?.invalidate()
    }
}

/// Learns which handheld answers at an address: the key its certificate
/// presents, without accepting it or sending anything.
public enum HandheldProbe {
    public enum Answer: Equatable, Sendable {
        /// The expected handheld answered.
        case confirmed
        /// Something answered with another key.
        case other(String)
        case none
    }

    /// Connects to `https://<address>` and checks the key it presents against `expected`;
    /// with `expected` nil, only notes the key (as `.other`).
    public static func check(_ address: String, expected: String?, timeout: TimeInterval = 4) async -> Answer {
        guard let base = HandheldLink.baseURL(address), let url = URL(string: base.absoluteString + "/lan/v1/challenge") else { return .none }
        let pinning = LANPinning(expected: expected)
        let session = URLSession(configuration: LANPinning.configuration(timeout: timeout), delegate: pinning, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        do {
            let (_, response) = try await session.data(for: request)
            if (response as? HTTPURLResponse) != nil, let expected, pinning.presented == expected { return .confirmed }
        } catch {}
        if let presented = pinning.presented { return presented == expected ? .confirmed : .other(presented) }
        return .none
    }
}
