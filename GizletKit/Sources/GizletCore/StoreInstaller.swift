import Foundation

/// Where an installed app came from, and the channel it is updated from. The
/// channel belongs to the Mac, not a profile; a record without one is `stable`,
/// and Launchers from before channels ignore it.
public struct StoreOrigin: Codable, Equatable, Sendable {
    public var repo: String
    public var repositoryID: UInt64?
    public var version: String
    public var tag: String
    public var sha256: String
    public var channel: StoreChannel
    public var assets: [ManifestAsset]?

    public init(repo: String, repositoryID: UInt64?, version: String, tag: String, sha256: String,
                channel: StoreChannel = .stable, assets: [ManifestAsset]? = nil) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.version = version
        self.tag = tag
        self.sha256 = sha256
        self.channel = channel
        self.assets = assets?.isEmpty == true ? nil : assets
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case repo, version, tag, sha256, channel, assets
        case repositoryID = "repository_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        repositoryID = try container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        version = try container.decode(String.self, forKey: .version)
        tag = try container.decode(String.self, forKey: .tag)
        sha256 = try container.decode(String.self, forKey: .sha256)
        channel = try container.decodeIfPresent(StoreChannel.self, forKey: .channel) ?? .stable
        let decodedAssets = try container.decodeIfPresent([ManifestAsset].self, forKey: .assets)
        assets = decodedAssets?.isEmpty == true ? nil : decodedAssets
    }
}

public enum StoreInstallError: Error, LocalizedError, Equatable {
    /// The app was installed from a file, so the Store follows no channel for it.
    case notFromStore(id: String)
    case changedWhileWaiting(String)
    case notReady
    case badPackage
    /// The installed app is on an older version whose DLC pack was reclaimed by single-version R2 GC;
    /// prompt the user to update the base game first.
    case updateBaseGameForDLC(appName: String, slotName: String)

    public var errorDescription: String? {
        switch self {
        case .notFromStore(let id): "\(id) was installed from a file, so it has no update channel; install it from the Store first"
        case .changedWhileWaiting(let id): "\(id) changed while waiting to update; check for updates again"
        case .notReady: "The package is still being checked; try again in a minute"
        case .badPackage: "The Gizlet Store sent an invalid package"
        case .updateBaseGameForDLC(let appName, let slotName):
            "The expansion pack \(slotName) for this version of \(appName) is no longer available on the Store. Update \(appName) first, then download it again."
        }
    }
}

/// Installs and updates apps from the Store into the shared library. Installing
/// an app whose ID is installed replaces it, wherever the installed copy came
/// from: the same repository, another one, a renamed one or a file. Every
/// profile keeps its saves, and the install overwrites the app's origin record,
/// which only says where the installed copy came from. An update replaces only
/// the copy it was found for.
public final class StoreInstaller: @unchecked Sendable {
    public static let packageLimit: UInt64 = 1 << 30

    public let library: AppLibrary
    public let client: StoreClient
    let downloader: Downloader
    /// Held while what is installed, and where it came from, changes.
    private let commitLock = NSLock()

    public init(library: AppLibrary, client: StoreClient, downloader: Downloader = Downloader()) {
        self.library = library
        self.client = client
        self.downloader = downloader
    }

    var downloads: URL { library.root.store.appendingPathComponent("downloads", isDirectory: true) }

    public func origins() -> [String: StoreOrigin] {
        let legacy = legacyOrigins()
        return Dictionary(uniqueKeysWithValues: library.list().compactMap { app in
            origin(for: app, legacy: legacy).map { (app.id, $0) }
        })
    }

    public func origin(for id: String) -> StoreOrigin? {
        guard let app = library.app(id) else { return nil }
        return origin(for: app)
    }

    private var legacyFile: URL { library.root.store.appendingPathComponent("origins.json") }

    private func legacyOrigins() -> [String: StoreOrigin] {
        guard let data = try? Data(contentsOf: legacyFile) else { return [:] }
        return (try? JSONDecoder().decode([String: StoreOrigin].self, from: data)) ?? [:]
    }

    private func origin(for app: InstalledApp, legacy: [String: StoreOrigin]? = nil) -> StoreOrigin? {
        switch app.originRecord {
        case .legacy: (legacy ?? legacyOrigins())[app.id]
        case .recorded(let origin): origin
        }
    }

    /// The JSON fields of the record `app`'s origin is read from, its own or its
    /// entry in the legacy `origins.json`, to keep those this version does not know.
    private func originFields(for app: InstalledApp) -> [String: Any]? {
        switch app.originRecord {
        case .recorded: return AppOriginRecord.fields(from: app.directory)
        case .legacy:
            guard let data = try? Data(contentsOf: legacyFile) else { return nil }
            return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?[app.id] as? [String: Any]
        }
    }

    /// Installs the app a repository offers for this Mac on `channel`, and records that channel.
    @discardableResult
    public func install(repo: String, channel: StoreChannel = .stable, selectedOptionalAssets: Set<String> = [],
                        localAssetStore: LocalAssetStore? = nil,
                        isRunning: @escaping (String) -> Bool,
                        beginInstall: @Sendable () async throws -> Void = {},
                        progress: @escaping @Sendable (UInt64, UInt64?) -> Void) async throws -> InstalledApp {
        let offer = try await client.offer(repo, channel: channel)
        return try await install(repo: offer.repo, repositoryID: offer.repositoryID, id: offer.appID, kind: offer.kind,
                                 version: offer.version, tag: offer.tag, package: offer.package, channel: channel, replaces: nil,
                                 selectedOptionalAssets: selectedOptionalAssets, localAssetStore: localAssetStore,
                                 isRunning: isRunning, beginInstall: beginInstall, progress: progress)
    }

    /// Installs an update `/v1/updates` offered, which may be older than what is
    /// installed (`downgrade`) after switching back to `stable`. The app keeps its channel
    /// and preserves any optional hosted DLCs already installed without auto-downloading unchecked ones.
    @discardableResult
    public func upgrade(_ update: StoreUpdateStatus, selectedOptionalAssets: Set<String> = [],
                        localAssetStore: LocalAssetStore? = nil,
                        isRunning: @escaping (String) -> Bool,
                        beginInstall: @Sendable () async throws -> Void = {},
                        progress: @escaping @Sendable (UInt64, UInt64?) -> Void) async throws -> InstalledApp {
        guard let package = update.package, let version = update.version, let tag = update.tag else { throw StoreInstallError.badPackage }
        let current = origin(for: update.appID)
        let repositoryID = update.repositoryID ?? current?.repositoryID
        // The update was found for the channel the app had then; after a switch it must be asked for again.
        let channel = update.channel ?? current?.channel ?? .stable
        if let current, current.channel != channel { throw StoreInstallError.changedWhileWaiting(update.appID) }
        return try await install(repo: update.repo, repositoryID: repositoryID, id: update.appID, kind: update.kind ?? "app",
                                 version: version, tag: tag, package: package, channel: channel, replaces: update.installed,
                                 selectedOptionalAssets: selectedOptionalAssets, localAssetStore: localAssetStore,
                                 isRunning: isRunning, beginInstall: beginInstall, progress: progress)
    }

    /// Downloads and installs a single hosted (`download = true`) DLC slot for an already-installed Store app.
    /// If the Store no longer serves the `.gzla` matching the installed app's manifest SHA-256 (e.g. reclaimed by
    /// single-version R2 GC after a newer release landed), throws `StoreInstallError.updateBaseGameForDLC`.
    public func installDLC(
        appID: String,
        slotName: String,
        isRunning: @escaping (String) -> Bool,
        progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }
    ) async throws {
        guard let app = library.app(appID) else { throw PackageError.notInstalled(appID) }
        guard let slot = app.manifest.splitAssets.first(where: { $0.name == slotName }) else {
            throw PackageError.invalid("unknown asset \(slotName)")
        }
        guard slot.download, let expectedSize = slot.size, let expectedSHA = slot.sha256 else {
            throw PackageError.invalid("asset \(slotName) is not downloadable from the Store")
        }
        guard let origin = origin(for: app) else {
            throw StoreInstallError.notFromStore(id: appID)
        }

        // Resolve the Store asset URL from the installed tag first, falling back to the channel's current offer.
        let matchedAsset: StoreAsset? = try await {
            if let release = try? await client.release(origin.repo, tag: origin.tag) {
                if let pkg = release.packages.first(where: { $0.target == app.manifest.target && $0.tier == app.manifest.tier })
                    ?? release.packages.first(where: { $0.target == app.manifest.target }),
                   let found = pkg.splitAssets.first(where: { $0.name == slotName && $0.download }) {
                    return found
                }
            }
            do {
                let offer = try await client.offer(origin.repo, channel: origin.channel)
                return offer.package.splitAssets.first(where: { $0.name == slotName && $0.download })
            } catch let error as StoreAPIError where error.status == 404 || error.status == 410 {
                return nil
            }
        }()

        guard let matchedAsset,
              let rawURL = matchedAsset.url,
              let remoteSHA = matchedAsset.sha256,
              let remoteSize = matchedAsset.size,
              remoteSHA == expectedSHA,
              remoteSize == expectedSize else {
            throw StoreInstallError.updateBaseGameForDLC(appName: app.manifest.name, slotName: slotName)
        }

        let url = client.site.assetURL(for: rawURL)
        guard client.site.allows(url) else { throw StoreInstallError.badPackage }

        let tempFile = downloads.appendingPathComponent("dlc-\(expectedSHA)-\(UUID().uuidString).gzla")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        do {
            try await downloader.download(url, to: tempFile, size: expectedSize, sha256: expectedSHA,
                                          limit: Manifest.maxAssetPackBytes, progress: progress)
        } catch DownloadError.http(let status) where status == 404 || status == 410 {
            throw StoreInstallError.updateBaseGameForDLC(appName: app.manifest.name, slotName: slotName)
        } catch {
            if Task.isCancelled || error is CancellationError {
                try? FileManager.default.removeItem(at: tempFile.appendingPathExtension("part"))
                throw CancellationError()
            }
            throw error
        }

        try commitLock.withLock {
            try library.installAsset(tempFile, name: slotName, for: appID, isRunning: isRunning)
        }
    }

    /// Removes an optional hosted DLC from an already-installed app using its archived `.CHECKSUMS`.
    public func removeDLC(appID: String, slotName: String, isRunning: (String) -> Bool) throws {
        try commitLock.withLock {
            try library.removeAsset(named: slotName, from: appID, isRunning: isRunning)
        }
    }

    /// Sets the channel an installed Store app is updated from, keeping the rest of
    /// its record. What is installed stays until an update from that channel is.
    @discardableResult
    public func setChannel(_ channel: StoreChannel, for id: String) throws -> StoreOrigin {
        try commitLock.withLock {
            guard let app = library.app(id) else { throw PackageError.notInstalled(id) }
            guard var origin = origin(for: app) else { throw StoreInstallError.notFromStore(id: id) }
            guard origin.channel != channel else { return origin }
            origin.channel = channel
            try library.setOrigin(origin, for: id, keeping: originFields(for: app))
            return origin
        }
    }

    private func install(repo: String, repositoryID: UInt64?, id: String, kind: String, version: String, tag: String,
                         package: StorePackage, channel: StoreChannel, replaces: String?,
                         selectedOptionalAssets: Set<String> = [], localAssetStore: LocalAssetStore? = nil,
                         isRunning: @escaping (String) -> Bool,
                         beginInstall: @Sendable () async throws -> Void,
                         progress: @escaping @Sendable (UInt64, UInt64?) -> Void) async throws -> InstalledApp {
        guard isValidAppID(id) else { throw StoreInstallError.badPackage }
        guard kind == "app" else {
            throw PackageError.unsupported(kind == "runtime"
                ? "Shared runtimes run on Gizlet OS handhelds, not on a Mac"
                : "Services run on Gizlet OS handhelds, not on a Mac")
        }
        try commitLock.withLock {
            try checkSource(repo: repo, repositoryID: repositoryID, id: id, replaces: replaces)
        }
        guard let rawURL = package.url, let sha256 = package.sha256, let size = package.size else { throw StoreInstallError.notReady }
        let url = client.site.assetURL(for: rawURL)
        guard isSHA256Hex(sha256), size > 0, size <= Self.packageLimit, client.site.allows(url) else {
            throw StoreInstallError.badPackage
        }

        // Determine which optional hosted DLCs were already installed so hot updates preserve them
        // without ever auto-downloading unchecked optional DLCs.
        let existingHosted = Set(library.installedHostedAssets(of: id))
        let existingBindings = localAssetStore?.loadBindings().apps[id] ?? [:]

        struct ResolvedStoreAsset {
            var manifest: ManifestAsset
            var size: UInt64
            var sha256: String
            var url: URL
        }
        var resolvedAssets: [ResolvedStoreAsset] = []
        var locallyBoundSlots = Set<String>()
        if !package.splitAssets.isEmpty {
            guard package.splitAssets.count <= Manifest.maxAssets else { throw StoreInstallError.badPackage }
            var seenNames = Set<String>()
            for asset in package.splitAssets {
                guard isValidAssetName(asset.name), seenNames.insert(asset.name).inserted,
                      isValidAssetMount(asset.mount) else {
                    throw StoreInstallError.badPackage
                }
                guard asset.download else {
                    // Never download download=false slots.
                    continue
                }
                // Check if this slot already has an active local binding or cache hit (0 disk traversal!).
                let hasLocalBinding: Bool = {
                    if let binding = existingBindings[asset.name], LocalAssetStore.isBindingOnline(binding) {
                        return true
                    }
                    if !existingHosted.contains(asset.name),
                       localAssetStore?.cachedMatch(for: id, slot: asset.name, kind: asset.kind) != nil {
                        return true
                    }
                    return false
                }()
                if hasLocalBinding && !existingHosted.contains(asset.name) {
                    locallyBoundSlots.insert(asset.name)
                    continue
                }
                // Skip optional DLCs unless explicitly selected or already installed before hot update.
                if !asset.required && !selectedOptionalAssets.contains(asset.name) && !existingHosted.contains(asset.name) {
                    continue
                }
                guard let assetRawURL = asset.url, let assetSHA = asset.sha256, let assetSize = asset.size else {
                    throw StoreInstallError.notReady
                }
                let assetURL = client.site.assetURL(for: assetRawURL)
                guard isSHA256Hex(assetSHA), assetSize > 0, assetSize <= Manifest.maxAssetPackBytes,
                      client.site.allows(assetURL) else {
                    throw StoreInstallError.badPackage
                }
                let manifestAsset = ManifestAsset(name: asset.name, mount: asset.mount, kind: asset.kind,
                                                  download: true, required: asset.required, title: asset.title,
                                                  titles: asset.titles, detect: asset.detect,
                                                  size: assetSize, sha256: assetSHA)
                resolvedAssets.append(ResolvedStoreAsset(
                    manifest: manifestAsset,
                    size: assetSize,
                    sha256: assetSHA,
                    url: assetURL
                ))
            }
        }

        // Pre-check which installed assets can be zero-copy cloned (0 B transfer).
        var assetSources: [String: AssetPackSource] = [:]
        var assetsToDownload: [ResolvedStoreAsset] = []
        for asset in resolvedAssets {
            if library.canReuseAsset(id: id, asset: asset.manifest) {
                assetSources[asset.manifest.name] = .reuse
            } else {
                assetsToDownload.append(asset)
            }
        }

        var tempFiles: [URL] = []
        defer {
            for temp in tempFiles { try? FileManager.default.removeItem(at: temp) }
        }

        let totalBytes = size + assetsToDownload.reduce(UInt64(0)) { $0 + $1.size }
        var completedBytes: UInt64 = 0

        func downloadVerified(_ remoteURL: URL, to localFile: URL, expectedSize: UInt64, expectedSHA: String,
                              base: UInt64, total: UInt64) async throws {
            do {
                try await downloader.download(remoteURL, to: localFile, size: expectedSize, sha256: expectedSHA) { partDone, _ in
                    progress(base + partDone, total)
                }
            } catch {
                if Task.isCancelled || error is CancellationError {
                    try? FileManager.default.removeItem(at: localFile.appendingPathExtension("part"))
                    throw CancellationError()
                }
                throw error
            }
        }

        let file = downloads.appendingPathComponent("\(sha256).gzl")
        tempFiles.append(file)
        try await downloadVerified(url, to: file, expectedSize: size, expectedSHA: sha256, base: completedBytes, total: totalBytes)
        completedBytes += size

        for asset in assetsToDownload {
            let assetFile = downloads.appendingPathComponent("\(asset.sha256).gzla")
            if !tempFiles.contains(assetFile) { tempFiles.append(assetFile) }
            try await downloadVerified(asset.url, to: assetFile, expectedSize: asset.size,
                                       expectedSHA: asset.sha256, base: completedBytes, total: totalBytes)
            completedBytes += asset.size
            assetSources[asset.manifest.name] = .archive(assetFile)
        }

        try await beginInstall()
        try Task.checkCancellation()
        let originAssets = resolvedAssets.isEmpty ? nil : resolvedAssets.compactMap(\.manifest.hostedOriginRecord)
        let origin = StoreOrigin(repo: repo, repositoryID: repositoryID, version: version, tag: tag,
                                 sha256: sha256, channel: channel, assets: originAssets)

        // What is installed may have changed while downloading: check again, and
        // replace the package and its origin together. If a pre-checked reusable
        // asset was modified before commit, fall back seamlessly to downloading it.
        var remainingRetries = resolvedAssets.count
        while true {
            do {
                let installed = try commit(file, assets: assetSources, locallyBoundSlots: locallyBoundSlots,
                                           origin: origin, id: id, replaces: replaces, isRunning: isRunning)
                // Consult existing asset-index.json cache ONLY (zero disk traversal!).
                _ = try? localAssetStore?.autoBindFromCache(for: installed.manifest)
                return installed
            } catch PackageError.assetReuseInvalid(let failedName, _) where remainingRetries > 0 {
                remainingRetries -= 1
                guard let asset = resolvedAssets.first(where: { $0.manifest.name == failedName }),
                      case .reuse = assetSources[failedName] else {
                    throw StoreInstallError.badPackage
                }
                try Task.checkCancellation()
                let assetFile = downloads.appendingPathComponent("\(asset.sha256).gzla")
                if !tempFiles.contains(assetFile) { tempFiles.append(assetFile) }
                let fallbackTotal = completedBytes + asset.size
                try await downloadVerified(asset.url, to: assetFile, expectedSize: asset.size,
                                           expectedSHA: asset.sha256, base: completedBytes, total: fallbackTotal)
                completedBytes = fallbackTotal
                assetSources[failedName] = .archive(assetFile)
            }
        }
    }

    private func commit(_ file: URL, assets: [String: AssetPackSource]?, locallyBoundSlots: Set<String> = [],
                        origin: StoreOrigin, id: String, replaces: String?,
                        isRunning: (String) -> Bool) throws -> InstalledApp {
        commitLock.lock()
        defer { commitLock.unlock() }
        try checkSource(repo: origin.repo, repositoryID: origin.repositoryID, id: id, replaces: replaces)
        let current = library.app(id)
        if replaces != nil, let current, self.origin(for: current)?.channel != origin.channel {
            throw StoreInstallError.changedWhileWaiting(id)
        }
        // Replacing the same gizlet keeps the fields of its record this version does not know; a copy
        // from elsewhere is replaced with its record.
        let kept = current.flatMap { app in sameRepository(self.origin(for: app)?.repo, origin.repo) ? originFields(for: app) : nil }
        return try library.install(file, assets: assets, locallyBoundSlots: locallyBoundSlots,
                                   expectedID: id, origin: origin, keeping: kept, isRunning: isRunning)
    }

    /// Fails when an update no longer fits what is installed. An install replaces
    /// whatever has the ID, wherever it came from. An update replaces only the copy
    /// it was found for: that version, installed from its repository (with the same
    /// GitHub id when both are known), so it never undoes an install from elsewhere
    /// made while it waited.
    private func checkSource(repo: String, repositoryID: UInt64?, id: String, replaces: String?) throws {
        guard let replaces else { return }
        guard let current = library.app(id), current.manifest.version == replaces,
              let origin = origin(for: current), sameRepository(origin.repo, repo),
              origin.repositoryID == nil || repositoryID == nil || origin.repositoryID == repositoryID
        else { throw StoreInstallError.changedWhileWaiting(id) }
    }

    private func sameRepository(_ a: String?, _ b: String) -> Bool {
        a?.lowercased() == b.lowercased()
    }

    /// Installs a local `.gzl`; it is no longer updated from the Store.
    @discardableResult
    public func installFile(_ file: URL, isRunning: (String) -> Bool) throws -> InstalledApp {
        commitLock.lock()
        defer { commitLock.unlock() }
        return try library.install(file, isRunning: isRunning)
    }

    public func uninstall(_ id: String, isRunning: (String) -> Bool) throws {
        commitLock.lock()
        defer { commitLock.unlock() }
        try library.uninstall(id, isRunning: isRunning)
    }

    /// Update statuses for the installed apps that came from the Store, each on its channel.
    public func updates() async throws -> [StoreUpdateStatus] {
        let installed = commitLock.withLock {
            let legacy = legacyOrigins()
            return library.list().compactMap { app -> StoreClient.InstalledItem? in
                guard let origin = origin(for: app, legacy: legacy) else { return nil }
                return StoreClient.InstalledItem(repo: origin.repo, repositoryID: origin.repositoryID, id: app.id,
                                                 version: app.manifest.version, channel: origin.channel)
            }
        }
        return try await client.updates(installed)
    }
}
