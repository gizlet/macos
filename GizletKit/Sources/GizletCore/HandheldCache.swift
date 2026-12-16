import Foundation

/// A handheld package kept on this Mac to put on cards offline:
/// `device/store/handheld/<id>/<id>-<version>-<target>-<tier>.gzl`, with
/// `<file>.json` holding the fields of its `install` change.
public struct CachedHandheldPackage: Codable, Equatable, Sendable {
    public var id: String
    public var version: String
    public var kind: String
    public var size: UInt64
    public var sha256: String
    public var repo: String
    public var repositoryID: UInt64?
    public var channel: StoreChannel
    /// Runtime dependencies from the Store offer when downloaded.
    public var runtimes: [StoreRuntimePackage]?
    /// The package file, beside its record; not part of the record.
    public var url: URL?

    enum CodingKeys: String, CodingKey {
        case id, version, kind, size, sha256, repo, channel, runtimes
        case repositoryID = "repository_id"
    }

    public init(id: String, version: String, kind: String, size: UInt64, sha256: String, repo: String, repositoryID: UInt64?,
                channel: StoreChannel, runtimes: [StoreRuntimePackage]? = nil, url: URL? = nil) {
        self.id = id
        self.version = version
        self.kind = kind
        self.size = size
        self.sha256 = sha256
        self.repo = repo
        self.repositoryID = repositoryID
        self.channel = channel
        self.runtimes = runtimes
        self.url = url
    }

    public var packageKind: PackageKind { PackageKind(rawValue: kind) ?? .app }
    public var file: String { url?.lastPathComponent ?? "" }
    public var store: StoreReference { StoreReference(repo: repo, repositoryID: repositoryID, channel: channel) }
}

public enum HandheldCacheError: Error, Equatable, LocalizedError {
    case noHandheldPackage
    case badOffer(String)

    public var errorDescription: String? {
        switch self {
        case .noHandheldPackage: "There is no handheld package"
        case .badOffer(let detail): "The Gizlet Store offered a handheld package this version cannot use: \(detail)"
        }
    }
}

/// The newest handheld package of each favorite gizlet, downloaded in the
/// background so it can be written to a card offline. One version per gizlet.
public struct HandheldCache: Sendable {
    /// The most a handheld package may be, as for Store installs.
    public static let packageLimit: UInt64 = 1 << 30

    public let directory: URL

    public init(root: DataRoot) {
        directory = root.store.appendingPathComponent("handheld", isDirectory: true)
    }

    public init(directory: URL) {
        self.directory = directory
    }

    func folder(_ id: String) -> URL { directory.appendingPathComponent(id, isDirectory: true) }

    /// Every complete cached package, by ID.
    public func all() -> [String: CachedHandheldPackage] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var found: [String: CachedHandheldPackage] = [:]
        for id in ids where isValidAppID(id) {
            if let package = package(id) { found[id] = package }
        }
        return found
    }

    /// The cached package of `id`: a record whose file is there with its size.
    public func package(_ id: String) -> CachedHandheldPackage? {
        guard isValidAppID(id) else { return nil }
        let folder = folder(id)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let candidates = names.filter { $0.hasSuffix(".gzl.json") }.compactMap { name -> CachedHandheldPackage? in
            let record = folder.appendingPathComponent(name)
            let file = folder.appendingPathComponent(String(name.dropLast(".json".count)))
            guard let data = try? Data(contentsOf: record), var package = try? JSONDecoder().decode(CachedHandheldPackage.self, from: data),
                  package.id == id, isSHA256Hex(package.sha256),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular, attributes[.size] as? UInt64 == package.size else { return nil }
            package.url = file
            return package
        }
        return candidates.max { GizletVersion.compare($0.version, $1.version) < 0 }
    }

    /// Removes the cached package of `id`, except package files in
    /// `protecting` (with their records): a pending card change copies them.
    public func remove(_ id: String, protecting: Set<URL> = []) {
        guard isValidAppID(id) else { return }
        removeFiles(in: folder(id), keeping: [], protecting: protecting)
    }

    /// Removes every cached package whose ID is not in `keeping`, except package files in `protecting`.
    public func prune(keeping: Set<String>, protecting: Set<URL> = []) {
        for id in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !keeping.contains(id) {
            removeFiles(in: directory.appendingPathComponent(id), keeping: [], protecting: protecting)
        }
    }

    /// Removes the versions of `id` other than `current`, except package files in `protecting`.
    public func removeOlderVersions(of id: String, keeping current: CachedHandheldPackage, protecting: Set<URL> = []) {
        guard isValidAppID(id), current.id == id, !current.file.isEmpty else { return }
        removeFiles(in: folder(id), keeping: [current.file, current.file + ".json"], protecting: protecting)
    }

    /// Removes everything in `folder` but the names in `keeping` and the
    /// protected package files with their records; then the folder, if empty.
    /// A folder a download is writing in is left alone until it ends: its
    /// `.part` file, and the package about to be renamed into place and recorded.
    private func removeFiles(in folder: URL, keeping: Set<String>, protecting: Set<URL>) {
        HandheldDownloads.shared.ifIdle(folder) { removeFilesNow(in: folder, keeping: keeping, protecting: protecting) }
    }

    private func removeFilesNow(in folder: URL, keeping: Set<String>, protecting: Set<URL>) {
        let fm = FileManager.default
        let protected = Set(protecting.map { $0.standardizedFileURL.path })
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where !keeping.contains(name) {
            let file = folder.appendingPathComponent(name)
            let package = name.hasSuffix(".json") ? folder.appendingPathComponent(String(name.dropLast(".json".count))) : file
            if protected.contains(package.standardizedFileURL.path) { continue }
            try? fm.removeItem(at: file)
        }
        if ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty { try? fm.removeItem(at: folder) }
    }

    /// Asks the Store for `repo`'s newest handheld package on `channel`, for
    /// `aarch64-unknown-linux-gnu` and then `-musl`, `lite`, and downloads it
    /// unless it is cached already, its file still matching the SHA-256 of its
    /// record. It must match the Store's size and SHA-256
    /// and pass the handheld's checks. Older versions stay until
    /// `removeOlderVersions`, which spares the files pending card changes copy.
    public func update(repo: String, channel: StoreChannel, site: GizletSite, target: CardTarget = .r36, session: URLSession = GizletHTTP.session,
                       progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }) async throws -> CachedHandheldPackage {
        let client = StoreClient(site: site, platform: target.platform, session: session)
        let offer: StoreOffer
        do {
            offer = try await client.offer(repo, channel: channel)
        } catch let error as StoreAPIError where ["no_compatible_package", "not_found"].contains(error.code) {
            throw HandheldCacheError.noHandheldPackage
        }
        return try await download(offer, channel: channel, site: site, session: session, progress: progress)
    }

    /// Downloads release `tag`'s handheld package, as `update` does for the newest on `channel`:
    /// the row of a build the Publish page shows, which may be a spare or an earlier stable one.
    /// `channel` is the one it is installed on, and its updates come from.
    public func download(repo: String, tag: String, channel: StoreChannel, site: GizletSite, session: URLSession = GizletHTTP.session,
                         progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }) async throws -> CachedHandheldPackage {
        let client = StoreClient(site: site, platform: CardTarget.r36.platform, session: session)
        let current = try await Self.offerIfAny { try await client.offer(repo, channel: channel) }
        if let current, current.tag == tag {
            return try await download(current, channel: channel, site: site, session: session, progress: progress)
        }
        let release = try await client.release(repo, tag: tag)
        guard release.status == "ready" else { throw StoreInstallError.notReady }
        // The app's ID, kind and repository come from what the Store installs, even when the
        // channel's newest release has no handheld package and only this one does.
        var base = current
        if base == nil {
            // The targets the shown release has too, when the row's release shares none with the newest.
            let shown = (try? await client.detail(repo))?.summary.targets ?? []
            base = try await Self.anyOffer(repo, targets: release.packages.map(\.target) + shown, site: site, session: session)
        }
        guard let base, let pinned = Self.offer(base, as: release, for: .r36) else { throw HandheldCacheError.noHandheldPackage }
        return try await download(pinned, channel: channel, site: site, session: session, progress: progress)
    }

    /// `make`'s offer, or none when the Store has no package or release for it.
    private static func offerIfAny(_ make: () async throws -> StoreOffer) async throws -> StoreOffer? {
        do {
            return try await make()
        } catch let error as StoreAPIError where ["no_compatible_package", "not_found"].contains(error.code) {
            return nil
        }
    }

    /// What the Store installs of the gizlet, on either channel, for any of `targets`. Only its ID,
    /// kind and repository are used.
    private static func anyOffer(_ repo: String, targets all: [String], site: GizletSite, session: URLSession) async throws -> StoreOffer? {
        var targets: [String] = []
        for target in all where !target.isEmpty && !targets.contains(target) { targets.append(target) }
        guard !targets.isEmpty else { return nil }
        let client = StoreClient(site: site, platform: Platform(targets: targets, tier: "full"), session: session)
        for channel in StoreChannel.allCases {
            if let offer = try await offerIfAny({ try await client.offer(repo, channel: channel) }) { return offer }
        }
        return nil
    }

    /// `offer` (what the Store installs on a channel: the app's ID, kind and repository) for
    /// another of its releases: its version, tag and the `lite` package `target` runs. None when
    /// the release has no such package.
    static func offer(_ offer: StoreOffer, as release: StoreRelease, for target: CardTarget) -> StoreOffer? {
        let runs = release.packages.filter { $0.tier == "lite" && target.runs(target: $0.target, tier: $0.tier) }
        guard let package = runs.first(where: { $0.target == offer.package.target }) ?? runs.first else { return nil }
        var pinned = offer
        pinned.version = release.version
        pinned.tag = release.tag
        pinned.package = package
        return pinned
    }

    func download(_ offer: StoreOffer, channel: StoreChannel, site: GizletSite, session: URLSession,
                  progress: @escaping @Sendable (UInt64, UInt64?) -> Void) async throws -> CachedHandheldPackage {
        let package = offer.package
        guard isValidAppID(offer.appID) else { throw HandheldCacheError.badOffer("id \(offer.appID)") }
        guard offer.kind == "app" || offer.kind == "service" || offer.kind == "runtime" else {
            throw HandheldCacheError.badOffer("kind \(offer.kind)")
        }
        guard CardTarget.r36.runs(target: package.target, tier: package.tier), package.tier == "lite" else {
            throw HandheldCacheError.badOffer("\(package.target) \(package.tier)")
        }
        guard let rawURL = package.url, let sha256 = package.sha256, let size = package.size else { throw StoreInstallError.notReady }
        let name = HandheldPackage.fileName(id: offer.appID, version: offer.version, target: package.target, tier: package.tier)
        guard CardPlan.isInboxName(name) else { throw HandheldCacheError.badOffer("version \(offer.version)") }
        return try await fetchAndRecord(
            id: offer.appID, version: offer.version, kind: offer.kind, fileName: name,
            rawURL: rawURL, sha256: sha256, size: size, repo: offer.repo,
            repositoryID: offer.repositoryID, channel: channel,
            runtimes: offer.runtimes.isEmpty ? nil : offer.runtimes,
            target: .r36, site: site, session: session, progress: progress
        )
    }

    /// Downloads a `StoreRuntimePackage` directly from its offer metadata when ready,
    /// falling back to querying `/install` on its repository otherwise.
    public func downloadRuntime(_ runtime: StoreRuntimePackage, target: CardTarget = .r36, site: GizletSite,
                                session: URLSession = GizletHTTP.session,
                                progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }) async throws -> CachedHandheldPackage {
        let channel = runtime.channel ?? .stable
        if let rawURL = runtime.url, let sha256 = runtime.sha256, let size = runtime.size {
            guard isValidAppID(runtime.id) else { throw HandheldCacheError.badOffer("id \(runtime.id)") }
            let assetName = rawURL.lastPathComponent
            let candidate = assetName.hasSuffix(".gzl") && CardPlan.isInboxName(assetName)
                ? assetName
                : HandheldPackage.fileName(id: runtime.id, version: runtime.version,
                                           target: target.targets.first ?? "aarch64-unknown-linux-gnu", tier: target.tier)
            guard CardPlan.isInboxName(candidate) else { throw HandheldCacheError.badOffer("version \(runtime.version)") }
            return try await fetchAndRecord(
                id: runtime.id, version: runtime.version, kind: PackageKind.runtime.rawValue, fileName: candidate,
                rawURL: rawURL, sha256: sha256, size: size, repo: runtime.repo,
                repositoryID: runtime.repositoryID, channel: channel, runtimes: nil,
                target: target, site: site, session: session, progress: progress
            )
        }
        return try await update(repo: runtime.repo, channel: channel, site: site, session: session, progress: progress)
    }

    private func fetchAndRecord(
        id: String, version: String, kind: String, fileName name: String,
        rawURL: URL, sha256: String, size: UInt64, repo: String, repositoryID: UInt64?,
        channel: StoreChannel, runtimes: [StoreRuntimePackage]?, target: CardTarget,
        site: GizletSite, session: URLSession, progress: @escaping @Sendable (UInt64, UInt64?) -> Void
    ) async throws -> CachedHandheldPackage {
        let url = site.assetURL(for: rawURL)
        guard isSHA256Hex(sha256), size > 0, size <= Self.packageLimit, site.allows(url) else { throw StoreInstallError.badPackage }
        // The cached file is trusted only while it still hashes to its record: one damaged
        // without its size changing is downloaded again, under the same name.
        if let cached = self.package(id), cached.sha256 == sha256, cached.channel == channel,
           cached.repo.lowercased() == repo.lowercased(), cached.runtimes == runtimes,
           let cachedURL = cached.url, (try? GizletCore.sha256(of: cachedURL)) == sha256 {
            return cached
        }
        let folder = folder(id)
        // Cleanup leaves the folder alone from before it is created until the record is written.
        HandheldDownloads.shared.begin(folder)
        defer { HandheldDownloads.shared.end(folder) }
        try FileManager.default.ensureDirectory(folder)
        let file = folder.appendingPathComponent(name)
        try await Downloader(session: session).download(url, to: file, size: size, sha256: sha256, limit: Self.packageLimit, progress: progress)
        do {
            _ = try HandheldPackage.inspect(file, for: target, expectedID: id)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        var record = CachedHandheldPackage(id: id, version: version, kind: kind, size: size, sha256: sha256,
                                           repo: repo, repositoryID: repositoryID, channel: channel, runtimes: runtimes)
        try writeAtomically(JSONEncoder.sorted.encode(record), to: folder.appendingPathComponent(name + ".json"))
        record.url = file
        return record
    }
}

/// The cache folders handheld packages are downloading into now, across every
/// `HandheldCache` of this process. Cleanup holds the same lock while it works
/// in a folder, so a download never starts halfway through it, and skips a
/// folder a download is writing in.
final class HandheldDownloads: @unchecked Sendable {
    static let shared = HandheldDownloads()
    private let lock = NSLock()
    private var active: [String: Int] = [:]

    func begin(_ folder: URL) {
        lock.withLock { active[key(folder), default: 0] += 1 }
    }

    func end(_ folder: URL) {
        lock.withLock {
            let key = key(folder)
            if let count = active[key], count > 1 { active[key] = count - 1 } else { active[key] = nil }
        }
    }

    func isActive(_ folder: URL) -> Bool { lock.withLock { active[key(folder)] != nil } }

    /// Runs `body` unless a download is writing in `folder`; none starts meanwhile.
    func ifIdle(_ folder: URL, _ body: () -> Void) {
        lock.withLock { if active[key(folder)] == nil { body() } }
    }

    private func key(_ folder: URL) -> String { folder.standardizedFileURL.path }
}

// MARK: Favorites

/// What the Launcher keeps of a starred Store gizlet so it shows without the
/// Store: its repository, names, color, the channel a new install follows, and
/// its icon. Device-wide in `device/store/favorites.json` and
/// `device/store/favorites/<id>.icon`; each profile's stars stay in its own settings.
public struct FavoriteGizlet: Codable, Equatable, Sendable {
    public var repo: String
    public var name: String
    public var names: [String: String]?
    public var color: String?
    public var category: String?
    public var channel: StoreChannel
    /// Whether the Store listed a `lite` handheld package for it when it was starred.
    public var handheld: Bool?
    /// The targets and tiers of its release when it was starred.
    public var targets: [String]?
    public var tiers: [String]?

    public init(repo: String, name: String, names: [String: String]? = nil, color: String? = nil, category: String? = nil,
                channel: StoreChannel = .stable, handheld: Bool? = nil, targets: [String]? = nil, tiers: [String]? = nil) {
        self.repo = repo
        self.name = name
        self.names = names
        self.color = color
        self.category = category
        self.channel = channel
        self.handheld = handheld
        self.targets = targets
        self.tiers = tiers
    }

    public init(_ summary: StoreSummary, channel: StoreChannel) {
        self.init(repo: summary.repo, name: summary.name, names: summary.names, color: summary.color, category: summary.category,
                  channel: channel, handheld: summary.hasHandheldPackage, targets: summary.targets, tiers: summary.tiers)
    }

    /// Whether it has handheld packages only for `full`-tier devices, which the R36 is not.
    public var needsFullTier: Bool {
        handheld == false && (targets ?? []).contains { CardTarget.r36.targets.contains($0) } && (tiers ?? []).contains("full")
    }

    public func name(for language: String) -> String { localized(names ?? [:], language) ?? name }
}

extension StoreSummary {
    /// Whether its release lists a package an R36 handheld runs.
    public var hasHandheldPackage: Bool {
        let tiers = tiers ?? ["lite"]
        return (targets ?? []).contains { target in tiers.contains { CardTarget.r36.runs(target: target, tier: $0) } }
    }
}

public struct FavoriteGizlets: Sendable {
    public static let iconLimit = 512 << 10
    let file: URL
    let icons: URL

    public init(root: DataRoot) {
        file = root.store.appendingPathComponent("favorites.json")
        icons = root.store.appendingPathComponent("favorites", isDirectory: true)
    }

    public func all() -> [String: FavoriteGizlet] {
        guard let data = try? Data(contentsOf: file),
              let all = try? JSONDecoder().decode([String: FavoriteGizlet].self, from: data) else { return [:] }
        return all.filter { isValidAppID($0.key) }
    }

    public func save(_ gizlet: FavoriteGizlet, for id: String) throws {
        guard isValidAppID(id) else { return }
        var all = all()
        all[id] = gizlet
        try writeAtomically(JSONEncoder.sorted.encode(all), to: file)
    }

    /// Before a Store gizlet is uninstalled from this Mac, whichever profile
    /// uninstalls it: while any profile stars it (`starred`), keeps the
    /// repository and channel of its install, which then go with it, so its
    /// handheld package can still be downloaded and updated for cards. A
    /// record kept from the Store keeps its other fields; a new one takes the
    /// install's names, color and icon. Returns whether a record is kept.
    @discardableResult
    public func keepStoreRecord(of app: InstalledApp, origin: StoreOrigin, starred: Set<String>) throws -> Bool {
        guard isValidAppID(app.id), starred.contains(app.id) else { return false }
        var record = all()[app.id]
            ?? FavoriteGizlet(repo: origin.repo, name: app.manifest.name, names: app.manifest.names, color: app.manifest.color)
        record.repo = origin.repo
        record.channel = origin.channel
        try save(record, for: app.id)
        if savedIcon(app.id) == nil, let icon = app.icon, let data = try? Data(contentsOf: icon) { try? saveIcon(data, for: app.id) }
        return true
    }

    public func remove(_ id: String) {
        var all = all()
        guard all.removeValue(forKey: id) != nil else { return }
        try? writeAtomically(JSONEncoder.sorted.encode(all), to: file)
        try? FileManager.default.removeItem(at: icon(id))
    }

    public func icon(_ id: String) -> URL { icons.appendingPathComponent("\(id).icon") }

    /// The saved icon, when there is one.
    public func savedIcon(_ id: String) -> URL? {
        let url = icon(id)
        return isValidAppID(id) && FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Keeps a copy of the gizlet's icon, at most 512 KiB.
    public func saveIcon(_ data: Data, for id: String) throws {
        guard isValidAppID(id), !data.isEmpty, data.count <= Self.iconLimit else { return }
        try writeAtomically(data, to: icon(id))
    }
}
