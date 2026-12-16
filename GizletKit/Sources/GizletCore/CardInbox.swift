import Foundation

// MARK: What is on the card

/// A package's `manifest.json` on the card, read leniently: a card may hold
/// packages from Store versions this one does not know.
public struct CardManifest: Decodable, Equatable, Sendable {
    public var schema: Int?
    public var id: String?
    public var name: String?
    public var names: [String: String]?
    public var version: String?
    public var color: String?
    public var kind: String?
    public var target: String?
    public var tier: String?
    public var runner: String?
    public var runtimes: [String]?
    public var platform: String?
    public var payload: String?
    public var rootfs: String?
    public var assets: [ManifestAsset]?

    public func name(for language: String) -> String? { localized(names ?? [:], language) ?? name }

    /// Runtime dependencies declared on the manifest, runner first, deduplicated.
    public var runtimeDependencies: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in ([runner].compactMap { $0 } + (runtimes ?? [])) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

/// An installed app, service or runtime, from `device/packages/<kind>s/<id>/manifest.json`.
public struct CardPackage: Decodable, Equatable, Sendable, Identifiable {
    public var kind: PackageKind
    public var id: String
    public var manifest: CardManifest?
    /// What its folder takes on the card, as gizlet-card 0.2.0 and later say;
    /// what uninstalling it, or replacing it with another version, frees.
    public var bytes: UInt64?
    /// Origin returned inline by gizlet-card 0.4.0+ for runtimes.
    public var origin: CardOrigin?
    /// App IDs that depend on this runtime, returned by gizlet-card 0.4.0+.
    public var dependents: [String]?
    /// Sorted names of hosted `.gzla` asset slots installed on disk, returned by gizlet-card 0.6.0+.
    public var installedAssets: [String]?

    public init(kind: PackageKind, id: String, manifest: CardManifest?, bytes: UInt64? = nil,
                origin: CardOrigin? = nil, dependents: [String]? = nil, installedAssets: [String]? = nil) {
        self.kind = kind
        self.id = id
        self.manifest = manifest
        self.bytes = bytes
        self.origin = origin
        self.dependents = dependents
        self.installedAssets = installedAssets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = PackageKind(rawValue: (try? container.decode(String.self, forKey: .kind)) ?? "") ?? .app
        id = try container.decode(String.self, forKey: .id)
        manifest = try? container.decodeIfPresent(CardManifest.self, forKey: .manifest)
        bytes = try? container.decodeIfPresent(UInt64.self, forKey: .bytes)
        origin = try? container.decodeIfPresent(CardOrigin.self, forKey: .origin)
        dependents = try? container.decodeIfPresent([String].self, forKey: .dependents)
        installedAssets = try? container.decodeIfPresent([String].self, forKey: .installedAssets)
    }

    enum CodingKeys: String, CodingKey {
        case kind, id, manifest, bytes, origin, dependents
        case installedAssets = "installed_assets"
    }

    public var version: String { manifest?.version ?? "" }
    public func name(for language: String) -> String { manifest?.name(for: language) ?? id }
}

/// Where the handheld recorded a Store package came from, in `device/store/origins.json`.
public struct CardOrigin: Decodable, Equatable, Sendable {
    public var repo: String
    public var category: String?
    public var repositoryID: UInt64?
    public var version: String?
    public var tag: String?
    public var sha256: String?
    public var channel: StoreChannel
    public var assets: [ManifestAsset]?

    enum CodingKeys: String, CodingKey {
        case repo, category, version, tag, sha256, channel, assets
        case repositoryID = "repository_id"
    }

    public init(repo: String, category: String? = nil, repositoryID: UInt64? = nil, version: String? = nil,
                channel: StoreChannel = .stable, assets: [ManifestAsset]? = nil) {
        self.repo = repo
        self.category = category
        self.repositoryID = repositoryID
        self.version = version
        self.channel = channel
        self.assets = assets?.isEmpty == true ? nil : assets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        category = try? container.decodeIfPresent(String.self, forKey: .category)
        repositoryID = try? container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        version = try? container.decodeIfPresent(String.self, forKey: .version)
        tag = try? container.decodeIfPresent(String.self, forKey: .tag)
        sha256 = try? container.decodeIfPresent(String.self, forKey: .sha256)
        channel = (try? container.decodeIfPresent(StoreChannel.self, forKey: .channel)) ?? .stable
        let decodedAssets = try? container.decodeIfPresent([ManifestAsset].self, forKey: .assets)
        assets = decodedAssets?.isEmpty == true ? nil : decodedAssets
    }

    /// `owner/repo` for display; a hosted gizlet keeps its whole key, `gizlet.io/<owner>/<slug>`.
    public var shortRepo: String { StoreRepo.shortName(of: repo) }
}

/// `device/info.json`, which the handheld rewrites at every boot and change.
public struct CardDeviceInfo: Decodable, Equatable, Sendable {
    public var schema: Int?
    public var updated: String?
    public var model: String?
    public var targets: [String]?
    public var tier: String?
    public var base: String?
    public var launcher: String?
    public var runtime: String?
    public var systemChannel: String?
    public var inbox: Int?
    /// True where apps and services no longer run as root; absent on older systems.
    public var unprivileged: Bool?

    enum CodingKeys: String, CodingKey {
        case schema, updated, model, targets, tier, base, launcher, runtime, inbox, unprivileged
        case systemChannel = "system_channel"
    }

    public init(model: String? = nil, targets: [String]? = nil, tier: String? = nil, base: String? = nil, inbox: Int? = nil,
                unprivileged: Bool? = nil) {
        self.model = model
        self.targets = targets
        self.tier = tier
        self.base = base
        self.inbox = inbox
        self.unprivileged = unprivileged
    }
}

/// One entry of `device/inbox/`.
public struct CardInboxEntry: Decodable, Equatable, Sendable {
    public var name: String
    public var bytes: UInt64
    /// For a `.gzl` whose zip directory gizlet-card could read (0.1.1, the
    /// bundled one, and later): the sum of its entries' uncompressed sizes,
    /// and how many entries it has, files and directories.
    public var unpackedBytes: UInt64?
    public var unpackedEntries: UInt64?

    enum CodingKeys: String, CodingKey {
        case name, bytes
        case unpackedBytes = "unpacked_bytes"
        case unpackedEntries = "unpacked_entries"
    }

    public init(name: String, bytes: UInt64, unpackedBytes: UInt64? = nil, unpackedEntries: UInt64? = nil) {
        self.name = name
        self.bytes = bytes
        self.unpackedBytes = unpackedBytes
        self.unpackedEntries = unpackedEntries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        bytes = try container.decode(UInt64.self, forKey: .bytes)
        // Sizes this version cannot read leave the entry as an older gizlet-card lists it.
        unpackedBytes = try? container.decodeIfPresent(UInt64.self, forKey: .unpackedBytes)
        unpackedEntries = try? container.decodeIfPresent(UInt64.self, forKey: .unpackedEntries)
    }

    /// What the package takes once unpacked, counted as `HandheldPackage.inspect`
    /// counts it: whole 4 KiB blocks for its files, a block for each directory
    /// and one for its folder. From the sum alone, every entry may round up by
    /// a block, so this is never less than that count. Nil when gizlet-card did
    /// not say; sizes past any real package saturate rather than overflow.
    public var unpackedEstimate: UInt64? {
        guard let unpackedBytes, let unpackedEntries else { return nil }
        let bytes = min(unpackedBytes, 1 << 52), entries = min(unpackedEntries, 1 << 32)
        return roundUpToBlock(bytes) + 4096 * (entries + 1)
    }
}

/// A profile on the card, from `profiles/<id>/profile.ini`.
public struct CardProfile: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The folder the file browser shows: the profile's `/home` on the handheld.
    public var home: String { "profiles/\(id)/home" }
}

/// `info`: everything the card page shows about the data partition.
public struct CardContents: Decodable, Equatable, Sendable {
    public var freeBytes: UInt64
    public var packages: [CardPackage]
    public var origins: [String: CardOrigin]
    public var info: CardDeviceInfo?
    /// `plan.json`, when one is there; `planUnreadable` when it is there but this version cannot read it.
    public var plan: InboxPlan?
    public var planUnreadable = false
    public var results: InboxResults?
    public var inbox: [CardInboxEntry]
    public var profiles: [CardProfile]
    /// The profile the handheld starts with next, whose Home an app installed
    /// with `favorite` is starred on (gizlet-card 0.2.0 and later); nil without one.
    public var bootProfile: String?

    enum CodingKeys: String, CodingKey {
        case packages, origins, info, plan, results, inbox, profiles
        case freeBytes = "free_bytes"
        case bootProfile = "boot_profile"
    }

    public init(freeBytes: UInt64, packages: [CardPackage] = [], origins: [String: CardOrigin] = [:], info: CardDeviceInfo? = nil,
                plan: InboxPlan? = nil, results: InboxResults? = nil, inbox: [CardInboxEntry] = [], profiles: [CardProfile] = [],
                bootProfile: String? = nil) {
        self.freeBytes = freeBytes
        self.packages = packages
        self.origins = origins
        self.info = info
        self.plan = plan
        self.results = results
        self.inbox = inbox
        self.profiles = profiles
        self.bootProfile = bootProfile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        freeBytes = try container.decode(UInt64.self, forKey: .freeBytes)
        packages = (try? container.decodeIfPresent(LossyList<CardPackage>.self, forKey: .packages))?.items ?? []
        // One record this version cannot read does not hide the others.
        origins = (try? container.decodeIfPresent(LossyMap<CardOrigin>.self, forKey: .origins))?.items ?? [:]
        info = try? container.decodeIfPresent(CardDeviceInfo.self, forKey: .info)
        if container.contains(.plan), (try? container.decodeNil(forKey: .plan)) == false {
            let plan = try? container.decode(InboxPlan.self, forKey: .plan)
            self.plan = plan.flatMap { InboxPlan.supportedSchemas.contains($0.schema) ? $0 : nil }
            planUnreadable = self.plan == nil
        }
        results = try? container.decodeIfPresent(InboxResults.self, forKey: .results)
        inbox = (try? container.decodeIfPresent([CardInboxEntry].self, forKey: .inbox)) ?? []
        profiles = ((try? container.decodeIfPresent([CardProfile].self, forKey: .profiles)) ?? []).filter { Profiles.isValidID($0.id) }
        bootProfile = (try? container.decodeIfPresent(String.self, forKey: .bootProfile)).flatMap { $0 }
    }

    /// What each installed package takes, by ID, where the card says.
    public var installedBytes: [String: UInt64] {
        Dictionary(packages.compactMap { package in package.bytes.map { (package.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The installed package with this ID, app, service or runtime.
    public func package(_ id: String) -> CardPackage? { packages.first { $0.id == id } }

    /// Apps and services intended for the user (excludes shared runtimes).
    public var userPackages: [CardPackage] { packages.filter { $0.kind != .runtime } }

    /// Shared runtimes installed on the card.
    public var runtimePackages: [CardPackage] { packages.filter { $0.kind == .runtime } }

    /// Origin recorded for `id`, whether in `origins.json` or inline on a runtime package.
    public func origin(for id: String) -> CardOrigin? { origins[id] ?? package(id)?.origin }

    /// Whether putting a package of `kind` with `id` on the card needs the user
    /// to confirm a root service: every service does, unless that very service
    /// is installed already. An installed app with the same ID does not count.
    public func needsServiceConfirmation(id: String, kind: PackageKind) -> Bool {
        kind == .service && !packages.contains { $0.id == id && $0.kind == .service }
    }
}

private struct LossyList<Element: Decodable>: Decodable {
    var items: [Element] = []

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            if let item = try? container.decode(Element.self) {
                items.append(item)
            } else {
                _ = try? container.decode(Skip.self)
            }
        }
    }

    private struct Skip: Decodable {}
}

private struct LossyMap<Value: Decodable>: Decodable {
    var items: [String: Value] = [:]

    struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        for key in container.allKeys {
            if let value = try? container.decode(Value.self, forKey: key) { items[key.stringValue] = value }
        }
    }
}

// MARK: plan.json

/// `device/inbox/plan.json`: the changes the handheld makes at its next boot.
/// Uses `schema: 1` for plain installs, `schema: 2` when any `install` carries split assets,
/// and `schema: 3` when any change uses `asset_add` or `asset_remove`.
public struct InboxPlan: Codable, Equatable, Sendable {
    public static let schema = 1
    public static let splitSchema = 2
    public static let assetSlotsSchema = 3
    public static let supportedSchemas: Set<Int> = [1, 2, 3]

    public var schema: Int
    public var id: String
    public var from: String?
    public var created: String?
    public var changes: [PlanChange]

    public init(id: String, from: String, created: String, changes: [PlanChange]) {
        if changes.contains(where: { $0.op == "asset_add" || $0.op == "asset_remove" }) {
            schema = Self.assetSlotsSchema
        } else if changes.contains(where: { !($0.assets?.isEmpty ?? true) }) {
            schema = Self.splitSchema
        } else {
            schema = Self.schema
        }
        self.id = id
        self.from = from
        self.created = created
        self.changes = changes
    }

    /// `YYYYMMDDTHHMMSSZ-` and four random lowercase hex digits, new for every write.
    public static func newID(at date: Date = Date(), random: UInt16 = UInt16.random(in: 0...UInt16.max)) -> String {
        "\(compactTime(date))-\(String(format: "%04x", random))"
    }

    static func compactTime(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d%02d%02dT%02d%02d%02dZ", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    public static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}

/// One companion `.gzla` asset pack inside a `plan.json` `install` change (Inbox schema 2).
public struct PlanAsset: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var mount: String
    public var size: UInt64
    public var sha256: String
    public var file: String?
    public var reuse: Bool?

    public init(name: String, mount: String = "", size: UInt64, sha256: String, file: String? = nil, reuse: Bool? = nil) {
        self.name = name
        self.mount = mount
        self.size = size
        self.sha256 = sha256
        self.file = file
        self.reuse = reuse == true ? true : nil
    }

    enum CodingKeys: String, CodingKey {
        case name, mount, size, sha256, file, reuse
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        mount = try container.decodeIfPresent(String.self, forKey: .mount) ?? ""
        size = try container.decode(UInt64.self, forKey: .size)
        sha256 = try container.decode(String.self, forKey: .sha256)
        file = try container.decodeIfPresent(String.self, forKey: .file)
        let r = try container.decodeIfPresent(Bool.self, forKey: .reuse)
        reuse = r == true ? true : nil
    }
}

/// One change of a plan: `uninstall`, `install`, `asset_add`, `asset_remove`, or `system`.
public struct PlanChange: Codable, Equatable, Sendable {
    public var op: String
    public var id: String?
    public var kind: String?
    public var file: String?
    public var version: String?
    public var size: UInt64?
    public var sha256: String?
    public var repo: String?
    public var repositoryID: UInt64?
    public var channel: String?
    public var favorite: Bool?
    public var tag: String?
    public var dir: String?
    public var assets: [PlanAsset]?
    /// Asset slot name for `asset_add` and `asset_remove` (Inbox schema 3).
    public var name: String?
    /// Asset mount path for `asset_add` (Inbox schema 3).
    public var mount: String?

    enum CodingKeys: String, CodingKey {
        case op, id, kind, file, version, size, sha256, repo, channel, favorite, tag, dir, assets, name, mount
        case repositoryID = "repository_id"
    }

    public static func uninstall(_ id: String, kind: PackageKind) -> PlanChange {
        PlanChange(op: "uninstall", id: id, kind: kind.rawValue)
    }

    public static func assetAdd(id: String, name: String, mount: String = "", size: UInt64, sha256: String, file: String) -> PlanChange {
        PlanChange(op: "asset_add", id: id, file: file, size: size, sha256: sha256, name: name, mount: mount)
    }

    public static func assetRemove(id: String, name: String) -> PlanChange {
        PlanChange(op: "asset_remove", id: id, name: name)
    }

    public static func system(tag: String) -> PlanChange {
        PlanChange(op: "system", tag: tag, dir: SystemStage.directoryName(tag))
    }
}

// MARK: results.json

/// `device/inbox/results.json`: how the handheld carried out the latest plan.
public struct InboxResults: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable {
        public var op: String
        public var id: String?
        public var version: String?
        public var tag: String?
        public var status: String
        public var code: String?
        public var message: String?
        public var at: String?
    }

    public var schema: Int?
    public var plan: String
    public var from: String?
    public var started: String?
    public var finished: String?
    public var results: [Result]

    public init(plan: String, finished: String?, results: [Result]) {
        self.plan = plan
        self.finished = finished
        self.results = results
    }

    public var done: [Result] { results.filter { $0.status == "done" } }
    public var rejected: [Result] { results.filter { $0.status == "rejected" } }
    public var deferred: [Result] { results.filter { $0.status == "deferred" } }

    /// When the handheld finished, or started when it has not finished yet.
    public var date: Date? {
        let formatter = ISO8601DateFormatter()
        return (finished ?? started).flatMap(formatter.date(from:))
    }

    /// Whether the handheld finished or turned down a change of `plan`, so its file is gone.
    public func settled(_ change: PlanChange, in plan: InboxPlan) -> Bool {
        guard self.plan == plan.id else { return false }
        return results.contains { result in
            result.op == change.op && (result.status == "done" || result.status == "rejected")
                && (change.op == "system" ? result.tag == change.tag : result.id == change.id)
        }
    }
}

extension InboxResults.Result {
    public init(op: String, id: String? = nil, version: String? = nil, tag: String? = nil, status: String, code: String? = nil, message: String? = nil) {
        self.op = op
        self.id = id
        self.version = version
        self.tag = tag
        self.status = status
        self.code = code
        self.message = message
    }
}

// MARK: Changes

/// One companion `.gzla` asset pack belonging to a `StagedPackage`.
public struct StagedAsset: Equatable, Hashable, Sendable {
    public var name: String
    public var mount: String
    /// Its `.gzla` filename in `device/inbox/` (or canonical `<id>-assets-<name>.gzla`).
    public var file: String
    public var size: UInt64
    public var sha256: String
    /// What its files take once unpacked, in 4 KiB blocks.
    public var unpackedBytes: UInt64
    /// Whether `unpackedBytes` came from inspecting the archive (vs. a compressed-size fallback).
    public var unpackedKnown: Bool
    /// Local `.gzla` file on this Mac; nil when already in `device/inbox/` or reusing on-card.
    public var source: URL?
    /// Reuse the already-installed verified copy on the card (0 B transfer).
    public var reuse: Bool
    /// Store download URL for on-demand fallback if on-card reuse verification fails (`reuse_invalid`).
    public var downloadURL: URL?

    public init(name: String, mount: String = "", file: String, size: UInt64, sha256: String, unpackedBytes: UInt64,
                unpackedKnown: Bool = true, source: URL?, reuse: Bool = false, downloadURL: URL? = nil) {
        self.name = name
        self.mount = mount
        self.file = file
        self.size = size
        self.sha256 = sha256
        self.unpackedBytes = unpackedBytes
        self.unpackedKnown = unpackedKnown
        self.source = source
        self.reuse = reuse
        self.downloadURL = downloadURL
    }

    public var manifestAsset: ManifestAsset {
        ManifestAsset(name: name, mount: mount, size: size, sha256: sha256)
    }

    /// Its entry in `plan.json`: omits `file` when reusing on-card with no staged inbox file.
    public var planAsset: PlanAsset {
        PlanAsset(name: name, mount: mount, size: size, sha256: sha256,
                  file: reuse ? nil : file,
                  reuse: reuse ? true : nil)
    }
}

/// A package the card will install: a file from the handheld cache or a local
/// `.gzl`, or one already in the inbox from an earlier write (`source` nil).
public struct StagedPackage: Equatable, Sendable {
    public var id: String
    public var version: String
    public var kind: PackageKind
    /// Its name in `device/inbox/`.
    public var file: String
    public var size: UInt64
    public var sha256: String
    /// What it takes once unpacked, in 4 KiB blocks (code + all declared assets).
    public var unpackedBytes: UInt64
    public var source: URL?
    public var store: StoreReference?
    public var favorite: Bool
    /// Its name from its manifest, when this Mac read it; not part of the plan.
    public var name: String?
    /// The capabilities its manifest declares, when this Mac read it; not part of the plan.
    public var capabilities: [String]?
    /// Shared runtime specs this package depends on, when this Mac read it; not part of the plan.
    public var runtimeDependencies: [String]
    /// Companion `.gzla` asset packs for a Schema 4 split package.
    public var assets: [StagedAsset]

    public init(id: String, version: String, kind: PackageKind, file: String, size: UInt64, sha256: String, unpackedBytes: UInt64,
                source: URL?, store: StoreReference?, favorite: Bool, name: String? = nil, capabilities: [String]? = nil,
                runtimeDependencies: [String] = [], assets: [StagedAsset] = []) {
        self.id = id
        self.version = version
        self.kind = kind
        self.file = file
        self.size = size
        self.sha256 = sha256
        self.unpackedBytes = unpackedBytes
        self.source = source
        self.store = store
        self.favorite = favorite
        self.name = name
        self.capabilities = capabilities
        self.runtimeDependencies = runtimeDependencies
        self.assets = assets
    }

    public var isSplit: Bool { !assets.isEmpty }
    public var totalTransferSize: UInt64 { size + assets.filter { !$0.reuse }.reduce(0) { $0 + $1.size } }
    public var totalPackageSize: UInt64 { size + assets.reduce(0) { $0 + $1.size } }

    public var change: PlanChange {
        PlanChange(op: "install", id: id, kind: kind.rawValue, file: file, version: version, size: size, sha256: sha256,
                   repo: store?.repo, repositoryID: store?.repositoryID, channel: store?.channel.rawValue,
                   favorite: favorite ? true : nil,
                   assets: assets.isEmpty ? nil : assets.map(\.planAsset))
    }
}

/// The Store repository a package comes from; a local file has none.
public struct StoreReference: Equatable, Hashable, Sendable {
    public var repo: String
    public var repositoryID: UInt64?
    public var channel: StoreChannel

    public init(repo: String, repositoryID: UInt64? = nil, channel: StoreChannel) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.channel = channel
    }
}

/// An offline system update: the release's signed manifest with its Runtime
/// and Launcher, staged as `system-<tag>/`.
public struct SystemStage: Equatable, Sendable {
    public var tag: String
    /// The folder on this Mac laid out as `<site>/assets/releases/<tag>/`; nil when it is already in the inbox.
    public var source: URL?
    public var bytes: UInt64

    public init(tag: String, source: URL?, bytes: UInt64) {
        self.tag = tag
        self.source = source
        self.bytes = bytes
    }

    public var directory: String { Self.directoryName(tag) }
    public static func directoryName(_ tag: String) -> String { "system-\(tag)" }
}

/// One pending change on the card page.
public enum CardChange: Equatable, Sendable {
    case uninstall(id: String, kind: PackageKind)
    case install(StagedPackage)
    case assetAdd(appID: String, asset: StagedAsset)
    case assetRemove(appID: String, name: String)
    case system(SystemStage)

    /// What the change is keyed by: the package ID, per-asset key, or `system`.
    public var key: String {
        switch self {
        case .uninstall(let id, _): id
        case .install(let package): package.id
        case .assetAdd(let appID, let asset): Self.assetKey(appID: appID, name: asset.name)
        case .assetRemove(let appID, let name): Self.assetKey(appID: appID, name: name)
        case .system: Self.systemKey
        }
    }

    public static let systemKey = "\u{0}system"

    public static func assetKey(appID: String, name: String) -> String {
        "\(appID)\u{0}asset:\(name)"
    }

    /// What a plan says of it. Two changes saying the same are the same change,
    /// whether it is copied from this Mac or already in the inbox.
    public var planChange: PlanChange {
        switch self {
        case .uninstall(let id, let kind): .uninstall(id, kind: kind)
        case .install(let package): package.change
        case .assetAdd(let appID, let asset):
            .assetAdd(id: appID, name: asset.name, mount: asset.mount, size: asset.size, sha256: asset.sha256, file: asset.file)
        case .assetRemove(let appID, let name):
            .assetRemove(id: appID, name: name)
        case .system(let system): .system(tag: system.tag)
        }
    }

    /// An app's install, update or uninstall.
    public var isApp: Bool {
        switch self {
        case .uninstall(_, let kind): kind == .app
        case .install(let package): package.kind == .app
        case .assetAdd, .assetRemove, .system: false
        }
    }

    /// A shared runtime's install, update or uninstall.
    public var isRuntime: Bool {
        switch self {
        case .uninstall(_, let kind): kind == .runtime
        case .install(let package): package.kind == .runtime
        case .assetAdd, .assetRemove, .system: false
        }
    }

    /// Whether this Mac carries it out itself, as it writes the card: an app,
    /// runtime, or asset DLC change, on a card whose packages it installs (`CardWrite.appsDirect`).
    public func isDirect(appsDirect: Bool) -> Bool {
        guard appsDirect else { return false }
        switch self {
        case .uninstall(_, let kind): return kind != .service
        case .install(let package): return package.kind != .service
        case .assetAdd, .assetRemove: return true
        case .system: return false
        }
    }
}

/// What `stage` needs: the plan, and every file and folder it names, each
/// copied from this Mac or, without a source, kept as the inbox has it.
public struct StagePlan: Equatable, Sendable {
    public var plan: InboxPlan?
    public var files: [CardStageFile]
    public var dirs: [CardStageDirectory]
}

public enum CardPlanError: Error, Equatable, LocalizedError {
    case twoSystemUpdates
    case duplicate(String)
    case badName(String)
    /// A file or folder a change copies from this Mac is gone or changed; nothing was written.
    case sourceChanged(String)

    public var errorDescription: String? {
        switch self {
        case .twoSystemUpdates: "Only one system update can be written at a time"
        case .duplicate(let id): "\(id) has two changes"
        case .badName(let name): "\(name) is not a safe inbox name"
        case .sourceChanged(let name): "\(name) is no longer on this Mac as it was checked; nothing was written"
        }
    }
}

public enum CardPlan {
    /// Orders the changes as every desktop writes them, all uninstalls, then all
    /// installs, then at most one system update, and lists the files and folders
    /// the plan names: copied from this Mac, or, for a change already waiting on
    /// the card, kept as the inbox has it. No changes give a nil plan, which
    /// removes `plan.json`.
    public static func build(_ changes: [CardChange], id: String, from: String, created: Date) throws -> StagePlan {
        var seen = Set<String>()
        for change in changes where !seen.insert(change.key).inserted {
            throw change.key == CardChange.systemKey ? CardPlanError.twoSystemUpdates : CardPlanError.duplicate(change.key)
        }
        var uninstalls: [PlanChange] = [], runtimeUninstalls: [PlanChange] = []
        var runtimeInstalls: [PlanChange] = [], otherInstalls: [PlanChange] = []
        var assetChanges: [PlanChange] = [], systems: [PlanChange] = []
        var files: [CardStageFile] = [], dirs: [CardStageDirectory] = []
        var seenFiles = Set<String>()
        for change in changes {
            switch change {
            case .uninstall(_, let kind):
                if kind == .runtime {
                    runtimeUninstalls.append(change.planChange)
                } else {
                    uninstalls.append(change.planChange)
                }
            case .install(let package):
                guard isInboxName(package.file) else { throw CardPlanError.badName(package.file) }
                if package.kind == .runtime {
                    runtimeInstalls.append(change.planChange)
                } else {
                    otherInstalls.append(change.planChange)
                }
                if seenFiles.insert(package.file).inserted {
                    files.append(CardStageFile(name: package.file, src: package.source?.path, size: package.size, sha256: package.sha256))
                }
                for asset in package.assets {
                    guard let assetFile = asset.planAsset.file else { continue }
                    guard isInboxName(assetFile) else { throw CardPlanError.badName(assetFile) }
                    if seenFiles.insert(assetFile).inserted {
                        files.append(CardStageFile(name: assetFile, src: asset.source?.path, size: asset.size, sha256: asset.sha256))
                    }
                }
            case .assetAdd(_, let asset):
                guard isInboxName(asset.file) else { throw CardPlanError.badName(asset.file) }
                assetChanges.append(change.planChange)
                if seenFiles.insert(asset.file).inserted {
                    files.append(CardStageFile(name: asset.file, src: asset.source?.path, size: asset.size, sha256: asset.sha256))
                }
            case .assetRemove:
                assetChanges.append(change.planChange)
            case .system(let system):
                guard isInboxName(system.directory) else { throw CardPlanError.badName(system.directory) }
                systems.append(change.planChange)
                dirs.append(CardStageDirectory(name: system.directory, src: system.source?.path))
            }
        }
        let ordered = uninstalls + runtimeUninstalls + runtimeInstalls + otherInstalls + assetChanges + systems
        let plan = ordered.isEmpty ? nil : InboxPlan(id: id, from: from, created: InboxPlan.timestamp(created), changes: ordered)
        return StagePlan(plan: plan, files: files, dirs: dirs)
    }

    /// Checks, before anything is written, that every file and folder the
    /// changes copy from this Mac is still there as it was checked: each
    /// package (and non-reused `.gzla` asset pack) with its size and SHA-256,
    /// each system update with its manifest.
    public static func checkSources(_ changes: [CardChange]) throws {
        let fm = FileManager.default
        for change in changes {
            switch change {
            case .install(let package):
                if let source = package.source {
                    let attributes = try? fm.attributesOfItem(atPath: source.path)
                    guard attributes?[.type] as? FileAttributeType == .typeRegular, attributes?[.size] as? UInt64 == package.size,
                          (try? sha256(of: source)) == package.sha256 else { throw CardPlanError.sourceChanged(package.file) }
                }
                for asset in package.assets where !asset.reuse {
                    guard let source = asset.source else { continue }
                    let attributes = try? fm.attributesOfItem(atPath: source.path)
                    guard attributes?[.type] as? FileAttributeType == .typeRegular, attributes?[.size] as? UInt64 == asset.size,
                          (try? sha256(of: source)) == asset.sha256 else { throw CardPlanError.sourceChanged(asset.file) }
                }
            case .assetAdd(_, let asset):
                guard let source = asset.source else { continue }
                let attributes = try? fm.attributesOfItem(atPath: source.path)
                guard attributes?[.type] as? FileAttributeType == .typeRegular, attributes?[.size] as? UInt64 == asset.size,
                      (try? sha256(of: source)) == asset.sha256 else { throw CardPlanError.sourceChanged(asset.file) }
            case .system(let system):
                guard let source = system.source else { continue }
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue,
                      fm.fileExists(atPath: source.appendingPathComponent("manifest.json").path) else { throw CardPlanError.sourceChanged(system.directory) }
            case .uninstall, .assetRemove:
                continue
            }
        }
    }

    /// The files and folders on this Mac the changes copy, which must stay until they are written or dropped.
    public static func sources(of changes: [CardChange]) -> Set<URL> {
        var result = Set<URL>()
        for change in changes {
            switch change {
            case .install(let package):
                if let source = package.source { result.insert(source.standardizedFileURL) }
                for asset in package.assets {
                    if let source = asset.source { result.insert(source.standardizedFileURL) }
                }
            case .assetAdd(_, let asset):
                if let source = asset.source { result.insert(source.standardizedFileURL) }
            case .system(let system):
                if let source = system.source { result.insert(source.standardizedFileURL) }
            case .uninstall, .assetRemove:
                break
            }
        }
        return result
    }

    /// The installs among `changes` of packages that have no row of their own
    /// on the page, as `rows` lists the IDs that have: a local `.gzl`, or a
    /// change waiting on the card, for an app neither installed nor a favorite.
    public static func installsWithoutRow(_ changes: [CardChange], rows: Set<String>) -> [StagedPackage] {
        changes.compactMap { change in
            if case .install(let package) = change, !rows.contains(package.id) { package } else { nil }
        }
    }

    /// A plain name for a file or folder directly inside the inbox, as `gizlet-card stage` takes them.
    public static func isInboxName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 240 && !name.hasPrefix(".") && !["plan.json", "plan.json.new", "results.json"].contains(name)
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.+".contains($0)) }
    }

    /// The changes of a plan on the card that the handheld has not carried out
    /// yet, as pending changes whose files are already in the inbox, kept there
    /// when the plan is written again. Changes it finished or turned down are
    /// gone, with their files.
    ///
    /// A package's unpacked size, which the space check needs, is exact when
    /// the same package (by SHA-256) is checked on this Mac: `unpackedSizes`.
    /// Otherwise it comes from what `info` says of the inbox file
    /// (`CardInboxEntry.unpackedEstimate`); only when it says nothing, for a
    /// file whose zip directory it cannot read, does the compressed size stand
    /// in, and the estimate of what installing it takes is low.
    public static func pending(on contents: CardContents, unpackedSizes: [String: UInt64] = [:]) -> [CardChange] {
        guard let plan = contents.plan else { return [] }
        let entries = Dictionary(contents.inbox.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let present = entries.mapValues(\.bytes)
        return plan.changes.compactMap { change -> CardChange? in
            if contents.results?.settled(change, in: plan) == true { return nil }
            switch change.op {
            case "uninstall":
                guard let id = change.id else { return nil }
                return .uninstall(id: id, kind: PackageKind(rawValue: change.kind ?? "") ?? .app)
            case "install":
                guard let id = change.id, let file = change.file, let size = change.size, let sha256 = change.sha256,
                      let version = change.version, present[file] == size else { return nil }
                var store: StoreReference?
                if let repo = change.repo {
                    store = StoreReference(repo: repo, repositoryID: change.repositoryID, channel: StoreChannel(rawValue: change.channel ?? "") ?? .stable)
                }
                var stagedAssets: [StagedAsset] = []
                if let planAssets = change.assets, !planAssets.isEmpty {
                    for pa in planAssets {
                        let reuse = pa.reuse == true
                        if let assetFile = pa.file {
                            guard present[assetFile] == pa.size else { return nil }
                            let known = unpackedSizes[pa.sha256] != nil || entries[assetFile]?.unpackedEstimate != nil
                            let assetUnpacked = unpackedSizes[pa.sha256] ?? entries[assetFile]?.unpackedEstimate ?? roundUpToBlock(pa.size)
                            stagedAssets.append(StagedAsset(name: pa.name, mount: pa.mount, file: assetFile, size: pa.size,
                                                            sha256: pa.sha256, unpackedBytes: assetUnpacked,
                                                            unpackedKnown: known, source: nil, reuse: reuse))
                        } else if reuse {
                            let known = unpackedSizes[pa.sha256] != nil
                            let assetUnpacked = unpackedSizes[pa.sha256] ?? roundUpToBlock(pa.size)
                            stagedAssets.append(StagedAsset(name: pa.name, mount: pa.mount, file: assetPackFileName(id: id, name: pa.name),
                                                            size: pa.size, sha256: pa.sha256, unpackedBytes: assetUnpacked,
                                                            unpackedKnown: known, source: nil, reuse: true))
                        } else {
                            return nil
                        }
                    }
                }
                let codeUnpacked = unpackedSizes[sha256] ?? entries[file]?.unpackedEstimate ?? roundUpToBlock(size)
                let totalUnpacked = codeUnpacked + stagedAssets.reduce(UInt64(0)) { $0 + $1.unpackedBytes }
                return .install(StagedPackage(id: id, version: version, kind: PackageKind(rawValue: change.kind ?? "") ?? .app, file: file,
                                              size: size, sha256: sha256,
                                              unpackedBytes: totalUnpacked, source: nil,
                                              store: store, favorite: change.favorite ?? false, assets: stagedAssets))
            case "asset_add":
                guard let id = change.id, let name = change.name, let file = change.file,
                      let size = change.size, let sha256 = change.sha256, present[file] == size else { return nil }
                let known = unpackedSizes[sha256] != nil || entries[file]?.unpackedEstimate != nil
                let unpacked = unpackedSizes[sha256] ?? entries[file]?.unpackedEstimate ?? roundUpToBlock(size)
                return .assetAdd(appID: id, asset: StagedAsset(
                    name: name, mount: change.mount ?? "", file: file, size: size, sha256: sha256,
                    unpackedBytes: unpacked, unpackedKnown: known, source: nil, reuse: false
                ))
            case "asset_remove":
                guard let id = change.id, let name = change.name else { return nil }
                return .assetRemove(appID: id, name: name)
            case "system":
                guard let tag = change.tag, let bytes = present[SystemStage.directoryName(tag)] else { return nil }
                return .system(SystemStage(tag: tag, source: nil, bytes: bytes))
            default:
                return nil
            }
        }
    }
}

// MARK: Writing

/// How Write Changes carries out the page's changes (contract §6 and its
/// amendment). Services and the system go into `device/inbox/` as a plan, for
/// the handheld at its next start; apps are uninstalled and then installed on
/// the card at once, one at a time, so the card is ready when it goes back in.
/// App changes an earlier version left in the plan (`carried`) are made the
/// same way, a package of theirs installed from the inbox with no copy on this
/// Mac. They stay in the plan until they are made: a write that stops part-way
/// leaves the ones not made there, for the handheld or the next write, and a
/// card ejected before the last stage is harmless, as the handheld installs
/// the same version again.
///
/// On a card whose apps this Mac does not install (`appsDirect` false), every
/// change goes into the plan, as before 0.2.5.
public struct CardWrite: Equatable, Sendable {
    /// The plan's own changes: services and the system, and apps on a card whose apps go through the inbox.
    public var inbox: [CardChange]
    /// App changes in the card's plan that this write makes, kept in the plan until made.
    public var carried: [CardChange]
    /// The apps to uninstall, by ID.
    public var uninstalls: [String]
    /// The packages to install or update, in order: shared runtimes first,
    /// then apps, from this Mac or from the inbox (`source` nil).
    public var installs: [StagedPackage]
    /// Individual optional DLC packs to add directly on the card (`gizlet-card 0.6.0+`).
    public var assetAdds: [(appID: String, asset: StagedAsset)]
    /// Individual optional DLC packs to remove directly from the card (`gizlet-card 0.6.0+`).
    public var assetRemoves: [(appID: String, name: String)]
    /// The changes the card's plan holds now.
    public var cardPlan: [PlanChange]?
    /// The changes the plan may name, `inbox` and `carried`, in the page's order:
    /// a plan left as it was is written as it was.
    public var planned: [CardChange]

    public static func == (lhs: CardWrite, rhs: CardWrite) -> Bool {
        lhs.inbox == rhs.inbox && lhs.carried == rhs.carried && lhs.uninstalls == rhs.uninstalls
            && lhs.installs == rhs.installs
            && lhs.assetAdds.count == rhs.assetAdds.count
            && zip(lhs.assetAdds, rhs.assetAdds).allSatisfy { $0.appID == $1.appID && $0.asset == $1.asset }
            && lhs.assetRemoves.count == rhs.assetRemoves.count
            && zip(lhs.assetRemoves, rhs.assetRemoves).allSatisfy { $0.appID == $1.appID && $0.name == $1.name }
            && lhs.cardPlan == rhs.cardPlan && lhs.planned == rhs.planned
    }

    /// Whether this Mac installs a card's apps itself (contract §6 and its
    /// amendment): when the card has a valid profile (`boot_profile`), or its
    /// system takes the stars of a card with none (`card-install`, Gizlet OS
    /// 0.5.2 and later). Otherwise its apps go through the inbox, as before,
    /// so the handheld's first start installs them and stars the favorites on
    /// the profile it makes.
    public static func appsDirect(bootProfile: String?, features: Set<String>) -> Bool {
        bootProfile != nil || features.contains(BootInfo.cardInstall)
    }

    /// `changes` are the page's, in the order they are made; `onCard` the
    /// changes the card's plan holds, and `cardPlan` that plan.
    public static func make(_ changes: [CardChange], onCard: [CardChange], cardPlan: InboxPlan?, appsDirect: Bool = true) -> CardWrite {
        let direct = changes.filter { $0.isDirect(appsDirect: appsDirect) }
        let carried = direct.filter { onCard.contains($0) }
        var nonRuntimeUninstalls: [String] = [], runtimeUninstalls: [String] = []
        var runtimeInstalls: [StagedPackage] = [], otherInstalls: [StagedPackage] = []
        var assetAdds: [(appID: String, asset: StagedAsset)] = []
        var assetRemoves: [(appID: String, name: String)] = []
        for change in direct {
            switch change {
            case .uninstall(let id, let kind):
                if kind == .runtime { runtimeUninstalls.append(id) } else { nonRuntimeUninstalls.append(id) }
            case .install(let package):
                if package.kind == .runtime { runtimeInstalls.append(package) } else { otherInstalls.append(package) }
            case .assetAdd(let appID, let asset):
                assetAdds.append((appID, asset))
            case .assetRemove(let appID, let name):
                assetRemoves.append((appID, name))
            case .system:
                break
            }
        }
        return CardWrite(inbox: changes.filter { !$0.isDirect(appsDirect: appsDirect) },
                         carried: carried,
                         uninstalls: nonRuntimeUninstalls + runtimeUninstalls,
                         installs: runtimeInstalls + otherInstalls,
                         assetAdds: assetAdds,
                         assetRemoves: assetRemoves,
                         cardPlan: cardPlan?.changes,
                         planned: changes.filter { !$0.isDirect(appsDirect: appsDirect) || carried.contains($0) })
    }

    /// The plan with the services, the system and the carried changes not yet `made` (by key), with the files and folders it keeps or copies.
    public func plan(made: Set<String>, id: String, from: String, created: Date) throws -> StagePlan {
        try CardPlan.build(planned.filter { !carried.contains($0) || !made.contains($0.key) }, id: id, from: from, created: created)
    }

    /// What the stage before the apps writes: the services and the system,
    /// with every carried change still in the plan. Nil when the card's plan is
    /// that already, so the inbox stays as it is.
    public func firstStage(id: String, from: String, created: Date) throws -> StagePlan? {
        let built = try plan(made: [], id: id, from: from, created: created)
        return built.plan?.changes == cardPlan ? nil : built
    }

    /// What the stage after the apps writes: the plan without the carried
    /// changes `made`, whose packages it lets go. After a write that stopped,
    /// `made` is what was done, and the plan keeps the rest. Nil when it would
    /// not change `current`, the plan the card holds by then. Everything it
    /// names is in the inbox by then, so it keeps each file and folder as the
    /// inbox has it (no `src`): nothing is copied twice, and a source moved
    /// on this Mac meanwhile cannot fail it.
    public func lastStage(made: Set<String>, current: [PlanChange]?, id: String, from: String, created: Date) throws -> StagePlan? {
        var built = try plan(made: made, id: id, from: from, created: created)
        guard built.plan?.changes != current else { return nil }
        built.files = built.files.map { CardStageFile(name: $0.name, src: nil, size: $0.size, sha256: $0.sha256) }
        built.dirs = built.dirs.map { CardStageDirectory(name: $0.name, src: nil) }
        return built
    }

    /// What the first stage deletes from the inbox: entries its plan no longer
    /// names (files of changes undone, leftovers). Nothing when the write does
    /// not stage first, for then nothing is deleted before the apps go in.
    public func freedByFirstStage(_ entries: [CardInboxEntry]) -> UInt64 {
        guard let stage = try? firstStage(id: "space", from: "", created: Date(timeIntervalSince1970: 0)) else { return 0 }
        let named = Set(stage.files.map(\.name) + stage.dirs.map(\.name)).union(["plan.json", "results.json"])
        return entries.filter { !named.contains($0.name) }.reduce(0) { $0 + roundUpToBlock($1.bytes) }
    }
}

// MARK: Space

/// Whether the changes fit on the card, in the order they are carried out.
/// First the inbox gets the files of the services and the system update that
/// are not there yet. Then this Mac uninstalls apps, which frees what they
/// take, and installs apps one at a time, each unpacked beside the version it
/// replaces, which is freed after; the stage after them deletes the inbox
/// packages of the ones installed from there. Last, at its next start, the
/// handheld does the same for services, deleting each package's file once it
/// is in, and then unpacks the system update. On a card whose apps go through
/// the inbox (`appsDirect` false), the handheld does the apps too, as services.
/// What an installed package takes is known from gizlet-card 0.2.0; without
/// it, nothing is counted as freed.
/// What the write's own stage deletes from the inbox (`freed`) counts only
/// when the write stages; leftover inbox files are not freed otherwise.
/// A write that copies nothing from this Mac (it only uninstalls, removes
/// or keeps inbox entries, or installs from the inbox) needs no margin, so
/// it works on a nearly full card.
public struct CardSpace: Equatable, Sendable {
    /// Kept free for the directories and extent blocks the writes add.
    public static let reserve: UInt64 = 16 << 20

    /// What the inbox files that are not on the card yet take.
    public var stageBytes: UInt64
    /// How many more bytes the card would need; 0 when everything fits.
    public var shortfall: UInt64
    public var free: UInt64

    public var fits: Bool { shortfall == 0 }

    /// `installed` is what each installed package takes, by ID (`CardContents.installedBytes`).
    public static func estimate(free: UInt64, changes: [CardChange], inbox: [CardInboxEntry], installed: [String: UInt64] = [:],
                                freed: UInt64 = 0, appsDirect: Bool = true) -> CardSpace {
        let present = Dictionary(inbox.map { ($0.name, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        let direct = changes.filter { $0.isDirect(appsDirect: appsDirect) }
        let handheld = changes.filter { !$0.isDirect(appsDirect: appsDirect) }
        var stage: UInt64 = 0
        var stagedNames = Set<String>()
        for change in handheld {
            switch change {
            case .install(let package):
                if package.source != nil && present[package.file] != package.size && stagedNames.insert(package.file).inserted {
                    stage += roundUpToBlock(package.size)
                }
                for asset in package.assets where !asset.reuse {
                    if asset.source != nil && present[asset.file] != asset.size && stagedNames.insert(asset.file).inserted {
                        stage += roundUpToBlock(asset.size)
                    }
                }
            case .assetAdd(_, let asset):
                if asset.source != nil && present[asset.file] != asset.size && stagedNames.insert(asset.file).inserted {
                    stage += roundUpToBlock(asset.size)
                }
            case .system(let system) where system.source != nil && present[system.directory] == nil:
                stage += system.bytes
            default:
                break
            }
        }
        // The margin covers what writing adds besides the files; nothing from this Mac, none is needed.
        let copiesApps = changes.contains {
            switch $0 {
            case .install(let package):
                return package.kind != .service && (package.source != nil || package.assets.contains { !$0.reuse && $0.source != nil })
            case .assetAdd(_, let asset):
                return asset.source != nil
            default:
                return false
            }
        }
        let margin = stage > 0 || copiesApps ? reserve : 0
        var shortfall = Int64(stage + (stage > 0 ? reserve : 0)) - Int64(free)
        // The stage writes its files and the plan, then deletes what the plan no longer names.
        var available = Int64(free) - Int64(stage) + Int64(freed)
        // This Mac: apps uninstalled, then installed one at a time beside the version each replaces.
        for case .uninstall(let id, _) in direct { available += Int64(installed[id] ?? 0) }
        for case .install(let package) in direct {
            let reusedAssets = package.assets.filter(\.reuse)
            let reused = reusedAssets.reduce(UInt64(0)) { $0 + $1.unpackedBytes }
            let neededUnpacked = package.unpackedBytes > reused ? package.unpackedBytes - reused : 0
            let oldBytes = installed[package.id] ?? 0
            // When any reused asset's unpacked disk size is unknown (e.g. skipped on host), do not
            // credit `oldBytes - reused` as freed space, since the retained asset still occupies disk.
            let freedOld = reusedAssets.allSatisfy(\.unpackedKnown) ? (oldBytes > reused ? oldBytes - reused : 0) : 0
            shortfall = max(shortfall, Int64(neededUnpacked + margin) - available)
            available += Int64(freedOld) - Int64(neededUnpacked)
        }
        for case .assetAdd(_, let asset) in direct {
            shortfall = max(shortfall, Int64(asset.unpackedBytes + margin) - available)
            available -= Int64(asset.unpackedBytes)
        }
        // The stage after the apps deletes the packages of those installed from the inbox.
        for case .install(let package) in direct {
            if package.source == nil {
                available += Int64(present[package.file].map { roundUpToBlock($0) } ?? 0)
            }
            for asset in package.assets where !asset.reuse && asset.source == nil {
                available += Int64(present[asset.file].map { roundUpToBlock($0) } ?? 0)
            }
        }
        for case .assetAdd(_, let asset) in direct where asset.source == nil {
            available += Int64(present[asset.file].map { roundUpToBlock($0) } ?? 0)
        }
        // The handheld, at its next start: uninstalls, then installs, then asset adds, then the system.
        for case .uninstall(let id, _) in handheld { available += Int64(installed[id] ?? 0) }
        for change in handheld {
            switch change {
            case .install(let package):
                let reusedAssets = package.assets.filter(\.reuse)
                let reused = reusedAssets.reduce(UInt64(0)) { $0 + $1.unpackedBytes }
                let neededUnpacked = package.unpackedBytes > reused ? package.unpackedBytes - reused : 0
                let oldBytes = installed[package.id] ?? 0
                let freedOld = reusedAssets.allSatisfy(\.unpackedKnown) ? (oldBytes > reused ? oldBytes - reused : 0) : 0
                let stagedArchiveBytes = roundUpToBlock(package.size)
                    + package.assets.filter { !$0.reuse }.reduce(UInt64(0)) { $0 + roundUpToBlock($1.size) }
                shortfall = max(shortfall, Int64(neededUnpacked + margin) - available)
                available += Int64(stagedArchiveBytes) + Int64(freedOld) - Int64(neededUnpacked)
            case .assetAdd(_, let asset):
                shortfall = max(shortfall, Int64(asset.unpackedBytes + margin) - available)
                available += Int64(roundUpToBlock(asset.size)) - Int64(asset.unpackedBytes)
            case .system(let system):
                shortfall = max(shortfall, Int64(system.bytes + margin) - available)
            default:
                break
            }
        }
        return CardSpace(stageBytes: stage, shortfall: UInt64(max(0, shortfall)), free: free)
    }
}

/// `bytes` rounded up to whole 4 KiB blocks, as the card's ext4 stores them.
public func roundUpToBlock(_ bytes: UInt64, block: UInt64 = 4096) -> UInt64 {
    (bytes + block - 1) / block * block
}
