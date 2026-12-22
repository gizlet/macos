import Foundation
import GizletCore
import Observation

/// Store favorites and their handheld packages: starring a gizlet keeps its
/// name, repository and icon for offline display and downloads its newest
/// handheld package in the background, so it can go on a card without a
/// connection. Unstarred in every profile, the package and the record go.
@MainActor @Observable
public final class HandheldModel {
    unowned let app: AppModel
    let cache: HandheldCache
    let favorites: FavoriteGizlets
    /// URLSession used for Store offers and package/.gzla downloads (overridable in tests).
    @ObservationIgnored var session: URLSession = GizletHTTP.session

    /// The cached handheld package of each gizlet, by ID.
    public private(set) var packages: [String: CachedHandheldPackage] = [:]
    /// Each cached package as checked, by SHA-256: its manifest and unpacked size.
    public private(set) var inspected: [String: HandheldPackage] = [:]
    /// Each checked companion `.gzla` asset pack, by SHA-256.
    public private(set) var inspectedAssets: [String: HandheldAssetPack] = [:]
    /// What is kept of each starred Store gizlet, by ID.
    public private(set) var records: [String: FavoriteGizlet] = [:]
    /// Downloads in progress, with how far each is when known.
    public private(set) var downloading: [String: Double?] = [:]
    public private(set) var errors: [String: String] = [:]
    /// Gizlets the Store has no `lite` handheld package for.
    public private(set) var unavailable: Set<String> = []
    private var tasks: [String: Task<Void, Never>] = [:]
    /// Packages downloaded for a card's updates this run, kept although not starred.
    private var keptForCards: Set<String> = []
    /// Deduplicated in-flight runtime downloads keyed by spec, runtime ID, or repository slug.
    private var runtimeTasks: [String: (id: UUID, task: Task<CachedHandheldPackage, Error>)] = [:]
    private var lastRefresh: Date?

    /// Packages being checked now, by SHA-256, so each is hashed once.
    private var checking: Set<String> = []

    /// Lists what is cached; checking the packages waits for `start()`.
    init(app: AppModel) {
        self.app = app
        cache = HandheldCache(root: app.root)
        favorites = FavoriteGizlets(root: app.root)
        packages = cache.all()
        records = favorites.all()
    }

    /// Checks every cached package in the background, as the app starts.
    func start() {
        for package in packages.values { inspect(package) }
    }

    /// Every ID starred in some profile on this Mac.
    func allFavorites() -> Set<String> {
        app.profiles.allFavorites().union(app.settings.favorites)
    }

    /// The name to show for a gizlet that may not be installed.
    func name(of id: String) -> String {
        if let record = records[id] { return record.name(for: app.l.tag) }
        if let installed = app.apps.first(where: { $0.id == id }) { return installed.manifest.name(for: app.l.tag) }
        return id
    }

    /// Where a gizlet's handheld package comes from: its Mac install's Store
    /// origin and channel, else the starred record's.
    func source(of id: String) -> (repo: String, channel: StoreChannel)? {
        if let origin = app.storeOrigins[id] { return (origin.repo, origin.channel) }
        if let record = records[id] { return (record.repo, record.channel) }
        return nil
    }

    // MARK: Stars

    /// Stars or unstars a Store gizlet for the current profile.
    public func toggle(_ summary: StoreSummary) {
        let id = summary.appID
        guard isValidAppID(id) else { return }
        if app.isFavorite(id) {
            app.setFavorite(id, false)
            return
        }
        let info = app.storeModel.details[summary.repo]?.summary ?? summary
        let channel = app.storeOrigins[id]?.channel ?? info.installChannel
        do {
            try favorites.save(FavoriteGizlet(info, channel: channel), for: id)
        } catch {
            app.log.record("Could not keep \(id)'s Store record", error: error)
        }
        records = favorites.all()
        if let icon = info.iconURL { saveIcon(icon, for: id) }
        app.setFavorite(id, true)
    }

    /// After the current profile's stars changed: downloads the newly starred,
    /// and drops what no profile stars any more.
    func favoriteChanged(_ id: String, starred: Bool) {
        if starred {
            if records[id]?.handheld != false { start(id) }
            return
        }
        guard !allFavorites().contains(id), !keptForCards.contains(id) else { return }
        tasks[id]?.cancel()
        cache.remove(id, protecting: protectedFiles)
        favorites.remove(id)
        packages[id] = nil
        errors[id] = nil
        records = favorites.all()
    }

    /// Keeps the Store record of an installed app about to be uninstalled from
    /// this Mac while any profile stars it, not only the current one, so it
    /// still shows, goes on cards and gets its handheld package updated.
    func remember(_ installed: InstalledApp, origin: StoreOrigin) {
        do {
            try favorites.keepStoreRecord(of: installed, origin: origin, starred: allFavorites())
        } catch {
            app.log.record("Could not keep \(installed.id)'s Store record", error: error)
        }
        records = favorites.all()
    }

    private func saveIcon(_ url: URL, for id: String) {
        let site = app.site
        let store = favorites
        guard site.allows(url) else { return }
        Task.detached {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            guard let (data, response) = try? await GizletHTTP.session.gizletData(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            try? store.saveIcon(data, for: id)
        }
    }

    /// The icon to show for a gizlet without the Store.
    func icon(of id: String) -> URL? {
        favorites.savedIcon(id) ?? app.apps.first { $0.id == id }?.icon
    }

    // MARK: Downloads

    /// Downloads `id`'s newest handheld package in the background, unless it is
    /// cached already. With `repo`, for an update of a card's app that may not be
    /// starred: kept until the Launcher quits. `skipAssetSHAs` skips downloading
    /// `.gzla` packs already present on the card (0 B transfer). `includeOptionalAssets`
    /// downloads specified optional hosted DLCs alongside required assets.
    func start(_ id: String, repo: String? = nil, channel: StoreChannel? = nil,
               skipAssetSHAs: Set<String> = [], includeOptionalAssets: Set<String> = []) {
        if repo != nil { keptForCards.insert(id) }
        let known = repo.map { (repo: $0, channel: channel ?? .stable) }
        guard tasks[id] == nil, let source = known ?? source(of: id) else { return }
        let name = name(of: id)
        downloading[id] = .some(nil)
        errors[id] = nil
        app.beginHandheldDownload(id, name: name)
        let cache = cache
        let urlSession = session
        tasks[id] = Task {
            defer {
                tasks[id] = nil
                downloading[id] = nil
                app.endHandheldDownload(id)
                // Unstarred while it ran: cleanup left the folder alone meanwhile, so it goes now.
                if !allFavorites().contains(id), !keptForCards.contains(id) {
                    cache.remove(id, protecting: protectedFiles)
                    packages[id] = nil
                }
            }
            do {
                await app.ensureSiteReady()
                let package = try await cache.update(repo: source.repo, channel: source.channel, site: app.site,
                                                     session: urlSession,
                                                     skipAssetSHAs: skipAssetSHAs,
                                                     includeOptionalAssets: includeOptionalAssets) { done, total in
                    guard let total, total > 0 else { return }
                    let fraction = min(1, Double(done) / Double(total))
                    Task { @MainActor [weak self] in
                        guard self?.downloading[id] != nil else { return }
                        self?.downloading[id] = fraction
                        self?.app.progressHandheldDownload(id, fraction)
                    }
                }
                try Task.checkCancellation()
                // Unstarred while it downloaded: nothing is kept but what a pending change copies.
                guard allFavorites().contains(id) || keptForCards.contains(id) else {
                    cache.remove(id, protecting: protectedFiles)
                    return
                }
                cache.removeOlderVersions(of: id, keeping: package, protecting: protectedFiles)
                packages[id] = package
                unavailable.remove(id)
                let checked = await inspectNow(package, skipAssetSHAs: skipAssetSHAs)
                prefetchRuntimes(for: package, manifest: checked?.manifest)
                app.cardModel?.packageArrived(id)
            } catch HandheldCacheError.noHandheldPackage {
                unavailable.insert(id)
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch where Self.isTransientOffline(error) {
                errors[id] = nil
            } catch {
                errors[id] = app.l.describe(error)
                app.log.record("Could not download \(id)'s handheld package", error: error)
            }
        }
    }

    private static func isTransientOffline(_ error: Error) -> Bool {
        if let api = error as? StoreAPIError, api == .offline { return true }
        if let download = error as? DownloadError, download == .offline { return true }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed:
                return true
            default:
                return false
            }
        }
        return false
    }

    func cancel(_ id: String) {
        tasks[id]?.cancel()
    }

    /// Package files pending card changes or a running erase-and-write copy: never deleted until then.
    var protectedFiles: Set<URL> { app.cardModel?.protectedFiles ?? [] }

    private func manifestDependencies(for package: CachedHandheldPackage) -> [String] {
        if let deps = inspected[package.sha256]?.manifest.runtimeDependencies {
            return deps
        }
        guard let url = package.url, let manifest = try? AppLibrary.readManifest(of: url) else {
            return []
        }
        return manifest.runtimeDependencies
    }

    /// IDs of cached runtimes still referenced (directly or transitively) by any starred favorite on this Mac.
    private func neededRuntimeIDs() -> Set<String> {
        let allCached = packages.merging(cache.all()) { current, _ in current }
        var needed = Set<String>()
        var queue = Array(allFavorites())
        var visited = Set<String>()
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard visited.insert(id).inserted, let pkg = allCached[id] else { continue }
            for runtime in pkg.runtimes ?? [] {
                if needed.insert(runtime.id).inserted {
                    queue.append(runtime.id)
                }
            }
            for spec in manifestDependencies(for: pkg) {
                if let cached = cachedRuntime(matching: spec, in: allCached.values) {
                    if needed.insert(cached.id).inserted {
                        queue.append(cached.id)
                    }
                }
            }
        }
        return needed
    }

    /// Finds a cached runtime package matching either its reverse-DNS ID or repository key.
    func cachedRuntime(matching spec: String, minimumVersion: String? = nil) -> CachedHandheldPackage? {
        cachedRuntime(matching: spec, minimumVersion: minimumVersion, in: packages.values)
    }

    private func cachedRuntime<S: Sequence>(
        matching spec: String,
        minimumVersion: String? = nil,
        in candidates: S
    ) -> CachedHandheldPackage? where S.Element == CachedHandheldPackage {
        let lower = spec.lowercased()
        return candidates.first { cached in
            guard cached.packageKind == .runtime else { return false }
            let matchesID = cached.id == spec
            let matchesRepo = cached.repo.lowercased() == lower
            guard matchesID || matchesRepo else { return false }
            if let minimumVersion, GizletVersion.compare(cached.version, minimumVersion) < 0 { return false }
            return true
        }
    }

    /// Downloads any runtime dependencies declared by `package` so they stay ready offline.
    private func prefetchRuntimes(for package: CachedHandheldPackage, manifest: Manifest?) {
        let specs = manifest?.runtimeDependencies ?? []
        let offers = package.runtimes ?? []
        guard !specs.isEmpty || !offers.isEmpty else { return }
        let items = runtimeSpecsToResolve(specs: specs, offers: offers)
        for item in items where cachedRuntime(matching: item.spec, minimumVersion: item.offer?.version) == nil {
            Task { [weak self] in
                _ = try? await self?.ensureRuntime(spec: item.spec, offer: item.offer, target: .r36, keepForCard: false)
            }
        }
    }

    func runtimeSpecsToResolve(specs: [String], offers: [StoreRuntimePackage]) -> [(spec: String, offer: StoreRuntimePackage?)] {
        if specs.isEmpty {
            return offers.map { ($0.id, $0) }
        }
        var items: [(spec: String, offer: StoreRuntimePackage?)] = []
        var seen = Set<String>()
        for spec in specs {
            let lower = spec.lowercased()
            let offer = offers.first { $0.id == spec || $0.repo.lowercased() == lower }
            let dedupKey = offer?.id ?? cachedRuntime(matching: spec)?.id ?? lower
            if seen.insert(dedupKey).inserted {
                items.append((spec, offer))
            }
        }
        for offer in offers where seen.insert(offer.id).inserted {
            items.append((offer.id, offer))
        }
        return items
    }

    /// Downloads (if missing) and inspects a single runtime dependency, keeping it in `packages`.
    @discardableResult
    func ensureRuntime(
        spec: String,
        offer: StoreRuntimePackage?,
        target: CardTarget,
        keepForCard: Bool = false
    ) async throws -> CachedHandheldPackage {
        if keepForCard, let offer {
            keptForCards.insert(offer.id)
        }
        if let existing = cachedRuntime(matching: offer?.id ?? spec, minimumVersion: offer?.version),
           existing.url != nil {
            let sha = existing.sha256
            if inspected[sha] == nil { _ = await inspectNow(existing) }
            if inspected[sha] != nil {
                if keepForCard { keptForCards.insert(existing.id) }
                return existing
            }
        }
        var keys = Set([spec.lowercased()])
        if let offer {
            keys.insert(offer.id.lowercased())
            keys.insert(offer.repo.lowercased())
        }
        if let inflight = keys.lazy.compactMap({ self.runtimeTasks[$0]?.task }).first {
            let package = try await inflight.value
            if keepForCard { keptForCards.insert(package.id) }
            return package
        }
        let taskID = UUID()
        let task = Task<CachedHandheldPackage, Error> { [weak self] in
            guard let self else { throw CancellationError() }
            await app.ensureSiteReady()
            let package: CachedHandheldPackage
            if let offer {
                package = try await cache.downloadRuntime(offer, target: target, site: app.site)
            } else if StoreRepo(spec) != nil {
                do {
                    package = try await cache.update(repo: spec, channel: .stable, site: app.site, target: target)
                } catch HandheldCacheError.noHandheldPackage {
                    let client = StoreClient(site: app.site, platform: target.platform)
                    guard let detail = try? await client.detail(spec), detail.summary.isDevOnly else {
                        throw HandheldCacheError.noHandheldPackage
                    }
                    package = try await cache.update(repo: spec, channel: .dev, site: app.site, target: target)
                }
            } else {
                throw HandheldCacheError.badOffer("missing runtime \(spec)")
            }
            guard package.packageKind == .runtime else {
                throw HandheldCacheError.badOffer("\(package.id) is \(package.kind), not runtime")
            }
            cache.removeOlderVersions(of: package.id, keeping: package, protecting: protectedFiles)
            packages[package.id] = package
            let checked = await inspectNow(package)
            prefetchRuntimes(for: package, manifest: checked?.manifest)
            return package
        }
        for key in keys { runtimeTasks[key] = (taskID, task) }
        defer {
            for key in keys where runtimeTasks[key]?.id == taskID {
                runtimeTasks.removeValue(forKey: key)
            }
        }
        let package = try await task.value
        if keepForCard { keptForCards.insert(package.id) }
        return package
    }

    /// Once card changes are written or dropped: removes the packages no profile
    /// stars and the older versions that were kept only for them.
    func collectGarbage() {
        let protected = protectedFiles
        let kept = allFavorites().union(keptForCards).union(neededRuntimeIDs())
        cache.prune(keeping: kept, protecting: protected)
        for (id, package) in cache.all() where kept.contains(id) {
            cache.removeOlderVersions(of: id, keeping: package, protecting: protected)
        }
        packages = cache.all().filter { kept.contains($0.key) }
    }

    /// At launch and when the TF Card page opens: every starred gizlet's
    /// package is brought to the newest version of its channel, and packages
    /// no profile stars any more are removed. At most once a minute unless `force`.
    func refresh(force: Bool = false) {
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < 60 { return }
        lastRefresh = Date()
        let starred = allFavorites()
        let kept = starred.union(keptForCards).union(neededRuntimeIDs())
        cache.prune(keeping: kept, protecting: protectedFiles)
        packages = cache.all().filter { kept.contains($0.key) }
        for package in packages.values { inspect(package) }
        for id in starred.sorted() where source(of: id) != nil && records[id]?.handheld != false {
            start(id)
        }
    }

    /// Ensures a `.gzla` asset pack is on this Mac and hash-verified, downloading it from its Store URL
    /// on demand if missing (for example, when on-card reuse verification fails with `reuse_invalid`).
    func ensureAsset(_ asset: StagedAsset, appID: String) async throws -> URL {
        let localSource = asset.source
        let cachedURL = cache.assetURL(sha256: asset.sha256)
        let expectedSize = asset.size
        let expectedSHA = asset.sha256
        if let verified = await Task.detached(priority: .userInitiated, operation: { () -> URL? in
            for candidate in [localSource, cachedURL].compactMap({ $0 }) {
                if let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.path),
                   attrs[.type] as? FileAttributeType == .typeRegular,
                   attrs[.size] as? UInt64 == expectedSize,
                   (try? GizletCore.sha256(of: candidate)) == expectedSHA {
                    return candidate
                }
            }
            return nil
        }).value {
            return verified
        }
        guard let remoteURL = asset.downloadURL else {
            throw CardToolError(code: "reuse_invalid", message: "asset \(asset.name) is not cached locally and has no download URL")
        }
        await app.ensureSiteReady()
        return try await cache.downloadAsset(name: asset.name, mount: asset.mount, size: asset.size,
                                             sha256: asset.sha256, rawURL: remoteURL, expectedID: appID,
                                             site: app.site, session: session)
    }

    /// Ensures an optional hosted `.gzla` asset pack is cached and inspected on this Mac.
    func ensureOptionalAsset(_ asset: CachedHandheldAsset, appID: String) async throws -> URL {
        let staged = StagedAsset(name: asset.name, mount: asset.mount, file: asset.file, size: asset.size,
                                 sha256: asset.sha256, unpackedBytes: roundUpToBlock(asset.size),
                                 unpackedKnown: false, source: cache.cachedAssetURL(for: asset),
                                 reuse: false, downloadURL: asset.url)
        let url = try await ensureAsset(staged, appID: appID)
        if inspectedAssets[asset.sha256] == nil {
            let expected = asset.manifestAsset
            let pack = try await Task.detached(priority: .userInitiated) {
                try HandheldAssetPack.inspect(url, expected: expected, appID: appID)
            }.value
            inspectedAssets[pack.sha256] = pack
            app.cardModel?.unpackedSizeKnown(sha256: pack.sha256, bytes: pack.unpackedBytes)
        }
        return url
    }

    @discardableResult
    private func inspectNow(_ package: CachedHandheldPackage, skipAssetSHAs: Set<String> = []) async -> HandheldPackage? {
        if let existing = inspected[package.sha256],
           package.requiredHostedAssets.allSatisfy({ skipAssetSHAs.contains($0.sha256) || inspectedAssets[$0.sha256] != nil }) {
            return existing
        }
        guard let url = package.url else { return nil }
        let id = package.id
        let cache = cache
        let assets = package.hostedAssets
        let result = await Task.detached(priority: .userInitiated) { () -> (HandheldPackage, [String: HandheldAssetPack])? in
            guard let checked = try? HandheldPackage.inspect(url, for: .r36, expectedID: id) else { return nil }
            var checkedAssets: [String: HandheldAssetPack] = [:]
            if !assets.isEmpty {
                for asset in assets {
                    if skipAssetSHAs.contains(asset.sha256) { continue }
                    if let assetURL = cache.cachedAssetURL(for: asset) {
                        guard let pack = try? HandheldAssetPack.inspect(assetURL, expected: asset.manifestAsset, appID: id) else { return nil }
                        checkedAssets[asset.name] = pack
                    } else if asset.required {
                        return nil
                    }
                }
                guard (try? HandheldAssetPack.validateSplitBundle(code: checked, assets: checkedAssets)) != nil else { return nil }
            }
            return (checked, checkedAssets)
        }.value
        if let (checked, checkedAssets) = result {
            checkedPackage(checked, assets: checkedAssets, sha256: package.sha256)
            return checked
        }
        return nil
    }

    private func checkedPackage(_ checked: HandheldPackage, assets: [String: HandheldAssetPack], sha256: String) {
        inspected[sha256] = checked
        for pack in assets.values {
            inspectedAssets[pack.sha256] = pack
            app.cardModel?.unpackedSizeKnown(sha256: pack.sha256, bytes: pack.unpackedBytes)
        }
        app.cardModel?.unpackedSizeKnown(sha256: sha256, bytes: checked.unpackedBytes)
    }

    /// Checks a cached package in the background, once. The model is held
    /// only weakly meanwhile: a model that went is never touched.
    private func inspect(_ package: CachedHandheldPackage) {
        let sha256 = package.sha256
        let allInspected = inspected[sha256] != nil && package.requiredHostedAssets.allSatisfy { inspectedAssets[$0.sha256] != nil }
        guard !allInspected, !checking.contains(sha256), let url = package.url else { return }
        checking.insert(sha256)
        let id = package.id
        let cache = cache
        let assets = package.hostedAssets
        let hashing = Task.detached(priority: .utility) { () -> (HandheldPackage, [String: HandheldAssetPack])? in
            guard let checked = try? HandheldPackage.inspect(url, for: .r36, expectedID: id) else { return nil }
            var checkedAssets: [String: HandheldAssetPack] = [:]
            if !assets.isEmpty {
                for asset in assets {
                    if let assetURL = cache.cachedAssetURL(for: asset) {
                        guard let pack = try? HandheldAssetPack.inspect(assetURL, expected: asset.manifestAsset, appID: id) else { return nil }
                        checkedAssets[asset.name] = pack
                    } else if asset.required {
                        return nil
                    }
                }
                guard (try? HandheldAssetPack.validateSplitBundle(code: checked, assets: checkedAssets)) != nil else { return nil }
            }
            return (checked, checkedAssets)
        }
        Task { [weak self] in
            let result = await hashing.value
            guard let self else { return }
            self.checking.remove(sha256)
            if let (checked, checkedAssets) = result {
                self.checkedPackage(checked, assets: checkedAssets, sha256: sha256)
            }
        }
    }
}
