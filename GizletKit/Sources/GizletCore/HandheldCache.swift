import Foundation

/// One cached companion `.gzla` asset pack stored by content hash under `device/store/handheld/assets/<sha256>.gzla`.
public struct CachedHandheldAsset: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var kind: AssetKind
    public var mount: String
    public var download: Bool
    public var required: Bool
    public var title: String?
    public var titles: [String: String]?
    public var file: String
    public var size: UInt64
    public var sha256: String
    /// Rewritten Store URL for on-demand re-download (e.g. optional DLC or `reuse_invalid` recovery).
    public var url: URL?

    public init(name: String, kind: AssetKind = .dir, mount: String = "", download: Bool = true, required: Bool = true,
                title: String? = nil, titles: [String: String]? = nil,
                file: String, size: UInt64, sha256: String, url: URL? = nil) {
        self.name = name
        self.kind = kind
        self.mount = mount
        self.download = download
        self.required = required
        self.title = title
        self.titles = titles
        self.file = file
        self.size = size
        self.sha256 = sha256
        self.url = url
    }

    enum CodingKeys: String, CodingKey {
        case name, kind, mount, download, required, title, titles, file, size, sha256, url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decodeIfPresent(AssetKind.self, forKey: .kind) ?? .dir
        mount = try container.decodeIfPresent(String.self, forKey: .mount) ?? ""
        download = try container.decodeIfPresent(Bool.self, forKey: .download) ?? true
        required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? true
        title = try container.decodeIfPresent(String.self, forKey: .title)
        titles = try container.decodeIfPresent([String: String].self, forKey: .titles)
        file = try container.decode(String.self, forKey: .file)
        size = try container.decode(UInt64.self, forKey: .size)
        sha256 = try container.decode(String.self, forKey: .sha256)
        url = try container.decodeIfPresent(URL.self, forKey: .url)
    }

    public func displayTitle(for language: String) -> String {
        localized(titles ?? [:], language) ?? title ?? name
    }

    public var manifestAsset: ManifestAsset {
        ManifestAsset(name: name, mount: mount, kind: kind, download: download, required: required,
                      title: title, titles: titles, size: size, sha256: sha256)
    }
}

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
    /// Companion `.gzla` asset packs for a Schema 4 split package (stored by SHA-256 under `assets/`).
    public var assets: [CachedHandheldAsset]?
    /// The package file, beside its record; not part of the record.
    public var url: URL?

    enum CodingKeys: String, CodingKey {
        case id, version, kind, size, sha256, repo, channel, runtimes, assets
        case repositoryID = "repository_id"
    }

    public init(id: String, version: String, kind: String, size: UInt64, sha256: String, repo: String, repositoryID: UInt64?,
                channel: StoreChannel, runtimes: [StoreRuntimePackage]? = nil, assets: [CachedHandheldAsset]? = nil, url: URL? = nil) {
        self.id = id
        self.version = version
        self.kind = kind
        self.size = size
        self.sha256 = sha256
        self.repo = repo
        self.repositoryID = repositoryID
        self.channel = channel
        self.runtimes = runtimes
        self.assets = assets?.isEmpty == true ? nil : assets
        self.url = url
    }

    public var packageKind: PackageKind { PackageKind(rawValue: kind) ?? .app }
    public var file: String { url?.lastPathComponent ?? "" }
    public var store: StoreReference { StoreReference(repo: repo, repositoryID: repositoryID, channel: channel) }
    public var splitAssets: [CachedHandheldAsset] { assets ?? [] }
    public var hostedAssets: [CachedHandheldAsset] { splitAssets.filter(\.download) }
    public var requiredHostedAssets: [CachedHandheldAsset] { hostedAssets.filter(\.required) }
    public var optionalHostedAssets: [CachedHandheldAsset] { hostedAssets.filter { !$0.required } }
    public var totalSize: UInt64 { size + requiredHostedAssets.reduce(0) { $0 + $1.size } }
    public func totalSize(includingOptional selectedOptional: Set<String>) -> UInt64 {
        size + hostedAssets.filter { $0.required || selectedOptional.contains($0.name) }.reduce(0) { $0 + $1.size }
    }
}

/// Lifecycle stage of an active Store or handheld package download.
public enum StoreDownloadStage: String, Equatable, Sendable {
    case preparing
    case downloading
    case verifying
    case prefetchingRuntimes
    case installing
    case cancelling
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

    /// Content-addressed store for shared `.gzla` asset packs (`<sha256>.gzla`), reused across
    /// versions and platforms without re-downloading unchanged assets.
    public var assetsDirectory: URL { directory.appendingPathComponent("assets", isDirectory: true) }

    /// Path of the cached `.gzla` blob with content hash `sha256`.
    public func assetURL(sha256: String) -> URL {
        assetsDirectory.appendingPathComponent("\(sha256).gzla")
    }

    /// Returns the cached `.gzla` URL if it is present as a regular file with `asset.size`.
    public func cachedAssetURL(for asset: CachedHandheldAsset) -> URL? {
        guard isSHA256Hex(asset.sha256) else { return nil }
        let url = assetURL(sha256: asset.sha256)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              attributes[.size] as? UInt64 == asset.size else { return nil }
        return url
    }

    /// Every complete cached package, by ID.
    public func all() -> [String: CachedHandheldPackage] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var found: [String: CachedHandheldPackage] = [:]
        for id in ids where isValidAppID(id) {
            if let package = package(id) { found[id] = package }
        }
        return found
    }

    /// The cached package of `id`: a record whose file (and every declared `.gzla`) is there with its size.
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
            for asset in package.requiredHostedAssets where cachedAssetURL(for: asset) == nil {
                return nil
            }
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
        pruneAssets(protecting: protecting)
    }

    /// Removes every cached package whose ID is not in `keeping`, except package files in `protecting`.
    public func prune(keeping: Set<String>, protecting: Set<URL> = []) {
        for id in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where isValidAppID(id) && !keeping.contains(id) {
            removeFiles(in: directory.appendingPathComponent(id), keeping: [], protecting: protecting)
        }
        pruneAssets(protecting: protecting)
    }

    /// Removes the versions of `id` other than `current`, except package files in `protecting`.
    public func removeOlderVersions(of id: String, keeping current: CachedHandheldPackage, protecting: Set<URL> = []) {
        guard isValidAppID(id), current.id == id, !current.file.isEmpty else { return }
        removeFiles(in: folder(id), keeping: [current.file, current.file + ".json"], protecting: protecting)
        pruneAssets(protecting: protecting)
    }

    /// Removes cached `.gzla` files not referenced by any remaining `.gzl.json` record or in `protecting`.
    private func pruneAssets(protecting: Set<URL>) {
        HandheldDownloads.shared.ifIdle(assetsDirectory) {
            let fm = FileManager.default
            var keptFiles = Set<String>()
            for id in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where isValidAppID(id) {
                let dir = folder(id)
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".gzl.json") {
                    guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                          let record = try? JSONDecoder().decode(CachedHandheldPackage.self, from: data) else { continue }
                    for asset in record.splitAssets {
                        keptFiles.insert("\(asset.sha256).gzla")
                    }
                }
            }
            removeFilesNow(in: assetsDirectory, keeping: keptFiles, protecting: protecting)
        }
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
                       skipAssetSHAs: Set<String> = [], includeOptionalAssets: Set<String> = [],
                       phase: (@Sendable (StoreDownloadStage) -> Void)? = nil,
                       verifyProgress: (@Sendable (Double) -> Void)? = nil,
                       progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }) async throws -> CachedHandheldPackage {
        let client = StoreClient(site: site, platform: target.platform, session: session)
        let offer: StoreOffer
        do {
            offer = try await client.offer(repo, channel: channel)
        } catch let error as StoreAPIError where ["no_compatible_package", "not_found"].contains(error.code) {
            throw HandheldCacheError.noHandheldPackage
        }
        return try await download(offer, channel: channel, site: site, session: session,
                                  skipAssetSHAs: skipAssetSHAs, includeOptionalAssets: includeOptionalAssets,
                                  phase: phase, verifyProgress: verifyProgress, progress: progress)
    }

    /// Downloads release `tag`'s handheld package, as `update` does for the newest on `channel`:
    /// the row of a build the Publish page shows, which may be a spare or an earlier stable one.
    /// `channel` is the one it is installed on, and its updates come from.
    public func download(repo: String, tag: String, channel: StoreChannel, site: GizletSite, session: URLSession = GizletHTTP.session,
                         includeOptionalAssets: Set<String> = [],
                         progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }) async throws -> CachedHandheldPackage {
        let client = StoreClient(site: site, platform: CardTarget.r36.platform, session: session)
        let current = try await Self.offerIfAny { try await client.offer(repo, channel: channel) }
        if let current, current.tag == tag {
            return try await download(current, channel: channel, site: site, session: session,
                                      includeOptionalAssets: includeOptionalAssets, progress: progress)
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
        return try await download(pinned, channel: channel, site: site, session: session,
                                  includeOptionalAssets: includeOptionalAssets, progress: progress)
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
                  skipAssetSHAs: Set<String> = [], includeOptionalAssets: Set<String> = [],
                  phase: (@Sendable (StoreDownloadStage) -> Void)? = nil,
                  verifyProgress: (@Sendable (Double) -> Void)? = nil,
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
            storeAssets: package.splitAssets,
            skipAssetSHAs: skipAssetSHAs,
            includeOptionalAssets: includeOptionalAssets,
            target: .r36, site: site, session: session,
            phase: phase, verifyProgress: verifyProgress, progress: progress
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
                storeAssets: [],
                target: target, site: site, session: session, progress: progress
            )
        }
        return try await update(repo: runtime.repo, channel: channel, site: site, session: session, progress: progress)
    }

    /// Downloads (or returns the verified cached copy of) a single `.gzla` asset pack by content hash.
    /// Used both during split-package caching and for on-demand recovery after `reuse_invalid`.
    @discardableResult
    public func downloadAsset(name: String, mount: String, size: UInt64, sha256: String, rawURL: URL, expectedID: String,
                              site: GizletSite, session: URLSession = GizletHTTP.session,
                              progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }) async throws -> URL {
        let url = site.assetURL(for: rawURL)
        guard isValidAppID(expectedID), isValidAssetName(name), isValidAssetMount(mount),
              isSHA256Hex(sha256), size > 0, size <= Manifest.maxAssetPackBytes, site.allows(url) else {
            throw StoreInstallError.badPackage
        }
        let destination = assetURL(sha256: sha256)
        let manifestAsset = ManifestAsset(name: name, mount: mount, size: size, sha256: sha256)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path),
           attributes[.type] as? FileAttributeType == .typeRegular,
           attributes[.size] as? UInt64 == size,
           (try? GizletCore.sha256(of: destination)) == sha256,
           (try? HandheldAssetPack.inspect(destination, expected: manifestAsset, appID: expectedID)) != nil {
            return destination
        }
        HandheldDownloads.shared.begin(assetsDirectory)
        defer { HandheldDownloads.shared.end(assetsDirectory) }
        try FileManager.default.ensureDirectory(assetsDirectory)
        try await Downloader(session: session).download(url, to: destination, size: size, sha256: sha256,
                                                        limit: Manifest.maxAssetPackBytes, progress: progress)
        do {
            _ = try HandheldAssetPack.inspect(destination, expected: manifestAsset, appID: expectedID)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination
    }

    private func fetchAndRecord(
        id: String, version: String, kind: String, fileName name: String,
        rawURL: URL, sha256: String, size: UInt64, repo: String, repositoryID: UInt64?,
        channel: StoreChannel, runtimes: [StoreRuntimePackage]?, storeAssets: [StoreAsset],
        skipAssetSHAs: Set<String> = [], includeOptionalAssets: Set<String> = [], target: CardTarget,
        site: GizletSite, session: URLSession,
        phase: (@Sendable (StoreDownloadStage) -> Void)? = nil,
        verifyProgress: (@Sendable (Double) -> Void)? = nil,
        progress: @escaping @Sendable (UInt64, UInt64?) -> Void
    ) async throws -> CachedHandheldPackage {
        let url = site.assetURL(for: rawURL)
        guard isSHA256Hex(sha256), size > 0, size <= Self.packageLimit, site.allows(url) else { throw StoreInstallError.badPackage }

        // Validate and resolve hosted companion `.gzla` asset descriptors (local `download == false` slots are never downloaded or copied across devices).
        var cachedAssets: [CachedHandheldAsset] = []
        if !storeAssets.isEmpty {
            guard storeAssets.count <= Manifest.maxAssets, kind != PackageKind.runtime.rawValue else {
                throw StoreInstallError.badPackage
            }
            var seenNames = Set<String>()
            for asset in storeAssets {
                guard isValidAssetName(asset.name), seenNames.insert(asset.name).inserted,
                      isValidAssetMount(asset.mount) else {
                    throw StoreInstallError.badPackage
                }
                guard asset.download else { continue }
                guard let assetRawURL = asset.url, let assetSHA = asset.sha256, let assetSize = asset.size else {
                    throw StoreInstallError.notReady
                }
                let assetRemoteURL = site.assetURL(for: assetRawURL)
                let assetFile = (asset.file?.isEmpty == false ? asset.file! : assetPackFileName(id: id, name: asset.name))
                guard CardPlan.isInboxName(assetFile),
                      isSHA256Hex(assetSHA), assetSize > 0, assetSize <= Manifest.maxAssetPackBytes,
                      site.allows(assetRemoteURL) else {
                    throw StoreInstallError.badPackage
                }
                cachedAssets.append(CachedHandheldAsset(name: asset.name, kind: asset.kind, mount: asset.mount,
                                                        download: true, required: asset.required,
                                                        title: asset.title, titles: asset.titles,
                                                        file: assetFile, size: assetSize, sha256: assetSHA, url: assetRemoteURL))
            }
        }
        let normalizedAssets: [CachedHandheldAsset]? = cachedAssets.isEmpty ? nil : cachedAssets
        let wantedToDownload = cachedAssets.filter { $0.required || includeOptionalAssets.contains($0.name) }

        // The cached files are trusted only while they still hash to their record: one damaged
        // without its size changing is downloaded again, under the same name.
        if let cached = self.package(id), cached.sha256 == sha256, cached.channel == channel,
           cached.repo.lowercased() == repo.lowercased(), cached.runtimes == runtimes,
           cached.assets == normalizedAssets,
           let cachedURL = cached.url, (try? GizletCore.sha256(of: cachedURL)) == sha256 {
            let assetsIntact = wantedToDownload.allSatisfy { asset in
                if skipAssetSHAs.contains(asset.sha256) { return true }
                guard let local = cachedAssetURL(for: asset) else { return false }
                return (try? GizletCore.sha256(of: local)) == asset.sha256
            }
            if assetsIntact { return cached }
        }

        let folder = folder(id)
        // Cleanup leaves the folders alone from before they are created until the record is written.
        HandheldDownloads.shared.begin(folder)
        if !cachedAssets.isEmpty { HandheldDownloads.shared.begin(assetsDirectory) }
        defer {
            if !cachedAssets.isEmpty { HandheldDownloads.shared.end(assetsDirectory) }
            HandheldDownloads.shared.end(folder)
        }
        try FileManager.default.ensureDirectory(folder)
        if !cachedAssets.isEmpty { try FileManager.default.ensureDirectory(assetsDirectory) }

        // Determine which required (or explicitly requested optional) `.gzla` blobs are missing on host.
        var missingAssets: [CachedHandheldAsset] = []
        for asset in wantedToDownload {
            if skipAssetSHAs.contains(asset.sha256) { continue }
            let local = assetURL(sha256: asset.sha256)
            let ok = (try? FileManager.default.attributesOfItem(atPath: local.path)[.size] as? UInt64) == asset.size
                && (try? GizletCore.sha256(of: local)) == asset.sha256
            if !ok { missingAssets.append(asset) }
        }

        let totalBytes = size + missingAssets.reduce(UInt64(0)) { $0 + $1.size }
        var completedBytes: UInt64 = 0
        phase?(.downloading)
        progress(0, totalBytes)

        let file = folder.appendingPathComponent(name)
        let codeBase = completedBytes
        try await Downloader(session: session).download(url, to: file, size: size, sha256: sha256, limit: Self.packageLimit) { partDone, _ in
            progress(codeBase + partDone, totalBytes)
        }
        completedBytes += size

        for asset in missingAssets {
            guard let remoteURL = asset.url else { throw StoreInstallError.notReady }
            let dest = assetURL(sha256: asset.sha256)
            let assetBase = completedBytes
            try await Downloader(session: session).download(remoteURL, to: dest, size: asset.size, sha256: asset.sha256,
                                                            limit: Manifest.maxAssetPackBytes) { partDone, _ in
                progress(assetBase + partDone, totalBytes)
            }
            completedBytes += asset.size
        }

        phase?(.verifying)
        verifyProgress?(0)
        do {
            let localAssetSizes = cachedAssets.compactMap { asset -> UInt64? in
                guard !skipAssetSHAs.contains(asset.sha256), cachedAssetURL(for: asset) != nil else { return nil }
                return max(asset.size, 1)
            }
            let codeWeight = Double(max(size, 1))
            let totalVerifyWeight = codeWeight + localAssetSizes.reduce(0.0) { $0 + Double($1) }
            let inspectedCode = try HandheldPackage.inspect(file, for: target, expectedID: id) { p in
                verifyProgress?(min(1, p * codeWeight / totalVerifyWeight))
            }
            let manifestHosted = inspectedCode.manifest.hostedAssets
            guard manifestHosted.count == cachedAssets.count,
                  zip(manifestHosted, cachedAssets).allSatisfy({ $0.matchesHostedPack($1.manifestAsset) && $0.required == $1.required }) else {
                throw HandheldCacheError.badOffer("manifest assets do not match Store offer")
            }
            if !cachedAssets.isEmpty {
                var inspectedAssets: [String: HandheldAssetPack] = [:]
                var verifyOffset = codeWeight
                for asset in cachedAssets {
                    if skipAssetSHAs.contains(asset.sha256) { continue }
                    if let local = cachedAssetURL(for: asset) {
                        let assetWeight = Double(max(asset.size, 1))
                        let baseOffset = verifyOffset
                        inspectedAssets[asset.name] = try HandheldAssetPack.inspect(local, expected: asset.manifestAsset, appID: id) { p in
                            verifyProgress?(min(1, (baseOffset + p * assetWeight) / totalVerifyWeight))
                        }
                        verifyOffset += assetWeight
                    } else if asset.required || includeOptionalAssets.contains(asset.name) {
                        throw StoreInstallError.badPackage
                    }
                }
                try HandheldAssetPack.validateSplitBundle(code: inspectedCode, assets: inspectedAssets)
            }
            verifyProgress?(1.0)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        var record = CachedHandheldPackage(id: id, version: version, kind: kind, size: size, sha256: sha256,
                                           repo: repo, repositoryID: repositoryID, channel: channel,
                                           runtimes: runtimes, assets: normalizedAssets)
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
