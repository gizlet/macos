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

    public init(repo: String, repositoryID: UInt64?, version: String, tag: String, sha256: String, channel: StoreChannel = .stable) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.version = version
        self.tag = tag
        self.sha256 = sha256
        self.channel = channel
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case repo, version, tag, sha256, channel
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
    }
}

public enum StoreInstallError: Error, LocalizedError, Equatable {
    case otherSource(id: String, from: String?)
    case repositoryChanged(id: String)
    case changedWhileWaiting(String)
    case notReady
    case badPackage

    public var errorDescription: String? {
        switch self {
        case .otherSource(let id, let from?): "\(id) was installed from \(from); uninstall it first to install this one"
        case .otherSource(let id, nil): "\(id) was installed from a file; uninstall it first to install it from the Store"
        case .repositoryChanged(let id): "The repository \(id) came from was replaced by another; uninstall it first"
        case .changedWhileWaiting(let id): "\(id) changed while waiting to update; check for updates again"
        case .notReady: "The package is still being checked; try again in a minute"
        case .badPackage: "The Gizlet Store sent an invalid package"
        }
    }
}

/// Installs and updates apps from the Store into the shared library. Only the
/// repository an app came from, with GitHub's same id for it, replaces it: a
/// package declaring the same ID from elsewhere never reaches its saves.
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
    public func install(repo: String, channel: StoreChannel = .stable, isRunning: @escaping (String) -> Bool,
                        beginInstall: @Sendable () async throws -> Void = {},
                        progress: @escaping @Sendable (UInt64, UInt64?) -> Void) async throws -> InstalledApp {
        let offer = try await client.offer(repo, channel: channel)
        return try await install(repo: offer.repo, repositoryID: offer.repositoryID, id: offer.appID, kind: offer.kind,
                                 version: offer.version, tag: offer.tag, package: offer.package, channel: channel, replaces: nil,
                                 isRunning: isRunning, beginInstall: beginInstall, progress: progress)
    }

    /// Installs an update `/v1/updates` offered, which may be older than what is
    /// installed (`downgrade`) after switching back to `stable`. The app keeps its channel.
    @discardableResult
    public func upgrade(_ update: StoreUpdateStatus, isRunning: @escaping (String) -> Bool,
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
                                 isRunning: isRunning, beginInstall: beginInstall, progress: progress)
    }

    /// Sets the channel an installed Store app is updated from, keeping the rest of
    /// its record. What is installed stays until an update from that channel is.
    @discardableResult
    public func setChannel(_ channel: StoreChannel, for id: String) throws -> StoreOrigin {
        try commitLock.withLock {
            guard let app = library.app(id) else { throw PackageError.notInstalled(id) }
            guard var origin = origin(for: app) else { throw StoreInstallError.otherSource(id: id, from: nil) }
            guard origin.channel != channel else { return origin }
            origin.channel = channel
            try library.setOrigin(origin, for: id, keeping: originFields(for: app))
            return origin
        }
    }

    private func install(repo: String, repositoryID: UInt64?, id: String, kind: String, version: String, tag: String,
                         package: StorePackage, channel: StoreChannel, replaces: String?, isRunning: @escaping (String) -> Bool,
                         beginInstall: @Sendable () async throws -> Void,
                         progress: @escaping @Sendable (UInt64, UInt64?) -> Void) async throws -> InstalledApp {
        guard isValidAppID(id) else { throw StoreInstallError.badPackage }
        guard kind == "app" else { throw PackageError.unsupported("Services run on Gizlet OS handhelds, not on a Mac") }
        try commitLock.withLock {
            try checkSource(repo: repo, repositoryID: repositoryID, id: id, replaces: replaces)
        }
        guard let rawURL = package.url, let sha256 = package.sha256, let size = package.size else { throw StoreInstallError.notReady }
        let url = client.site.assetURL(for: rawURL)
        guard isSHA256Hex(sha256), size > 0, size <= Self.packageLimit, client.site.allows(url) else {
            throw StoreInstallError.badPackage
        }
        let file = downloads.appendingPathComponent("\(sha256).gzl")
        do {
            try await downloader.download(url, to: file, size: size, sha256: sha256, progress: progress)
        } catch {
            if Task.isCancelled || error is CancellationError {
                try? FileManager.default.removeItem(at: file.appendingPathExtension("part"))
                throw CancellationError()
            }
            throw error
        }
        defer { try? FileManager.default.removeItem(at: file) }
        try await beginInstall()
        try Task.checkCancellation()
        // What is installed may have changed while downloading: check again, and
        // replace the package and its origin together.
        return try commit(file, origin: StoreOrigin(repo: repo, repositoryID: repositoryID, version: version, tag: tag, sha256: sha256, channel: channel),
                          id: id, replaces: replaces, isRunning: isRunning)
    }

    private func commit(_ file: URL, origin: StoreOrigin, id: String, replaces: String?, isRunning: (String) -> Bool) throws -> InstalledApp {
        commitLock.lock()
        defer { commitLock.unlock() }
        try checkSource(repo: origin.repo, repositoryID: origin.repositoryID, id: id, replaces: replaces)
        let current = library.app(id)
        if replaces != nil, let current, self.origin(for: current)?.channel != origin.channel {
            throw StoreInstallError.changedWhileWaiting(id)
        }
        // Replacing the same gizlet keeps the fields of its record this version does not know.
        return try library.install(file, expectedID: id, origin: origin, keeping: current.flatMap { originFields(for: $0) }, isRunning: isRunning)
    }

    /// Fails unless the repository may install `id` now: an installed app is only
    /// replaced by the repository it came from, with the same GitHub repository id,
    /// and an update only replaces the version it was offered for.
    private func checkSource(repo: String, repositoryID: UInt64?, id: String, replaces: String?) throws {
        let current = library.app(id)
        if let replaces, current?.manifest.version != replaces { throw StoreInstallError.changedWhileWaiting(id) }
        guard let current else { return }
        switch origin(for: current) {
        case .some(let origin) where origin.repo != repo:
            throw StoreInstallError.otherSource(id: id, from: origin.repo)
        case .some(let origin) where origin.repositoryID != nil && origin.repositoryID != repositoryID:
            throw StoreInstallError.repositoryChanged(id: id)
        case .none:
            throw StoreInstallError.otherSource(id: id, from: nil)
        default:
            break
        }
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
