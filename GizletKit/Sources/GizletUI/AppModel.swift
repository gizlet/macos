import AppKit
import GizletCore
import Network
import Observation
import SwiftUI

/// The launcher's pages: the Store's Discover, Games and Apps, what is installed,
/// updates, the TF card page that writes and manages cards, the publish console
/// of hosted gizlets, the account's handhelds over Wi-Fi, and Settings (from the
/// profile button or ⌘,).
public enum Page: String, CaseIterable, Identifiable, Hashable {
    case discover, games, apps, library, updates, card, lan, publish, logs, handhelds, settings
    public var id: String { rawValue }

    static let store: [Page] = [.discover, .games, .apps]
    static let device: [Page] = [.library, .updates, .card, .lan, .logs]
    static let developer: [Page] = [.publish]
    // Keep the existing Go shortcuts (⌘7 for My Gizlets, ⌘8 for Logs, ⌘9 for Virtual LAN).
    static let shortcuts: [Page] = store + [.library, .updates, .card, .publish, .logs, .lan]

    /// A page by name, as `GIZLET_PAGE` gives it; `flash` is the TF card page's earlier name.
    public init?(name: String) {
        if name == "flash" { self = .card } else if let page = Page(rawValue: name) { self = page } else { return nil }
    }
}

/// A message for the window's alert.
public struct Notice: Identifiable, Equatable {
    public let id = UUID()
    public var title: String
    public var message: String
}

/// A sheet edits only the IDs it could show when opened, in a private copy.
struct FavoriteOrder {
    let profileID: String
    private let original: [String]
    private(set) var ids: [String]
    var changed: Bool { ids != original }

    init(profileID: String, ids: [String]) {
        self.profileID = profileID
        original = ids
        self.ids = ids
    }

    /// A List drop specifies an insertion point in the original list.
    mutating func move(from offsets: IndexSet, to destination: Int) {
        ids.move(fromOffsets: offsets, toOffset: destination)
    }

    /// The arrow and top buttons specify the final position instead.
    mutating func move(_ id: String, to position: Int) {
        guard ids.indices.contains(position), let index = ids.firstIndex(of: id) else { return }
        move(from: IndexSet(integer: index), to: position > index ? position + 1 : position)
    }

    /// Fill only the slots of still-starred, still-editable IDs. New and hidden
    /// stars stay in their latest slots, and a removed star has no slot to fill.
    func merged(with latest: [String], editable: Set<String>) -> [String] {
        let slots = editable.intersection(latest).intersection(ids)
        var reordered = ids.filter(slots.contains).makeIterator()
        return latest.map { slots.contains($0) ? reordered.next() ?? $0 : $0 }
    }
}

/// The launcher's state: the shared app library, the profile in use with its
/// settings, and the apps running now. Sub-models drive the Store, Flash and updates.
@MainActor @Observable
public final class AppModel {
    public let root: DataRoot
    public let platform: Platform
    let log: LauncherLog
    let library: AppLibrary
    let profiles: Profiles
    let siteResolver: SiteResolver
    private var store: StoreInstaller
    public private(set) var site: GizletSite
    public private(set) var isRefreshingSite = false
    private var initialSiteTask: Task<Void, Never>?
    private var hasCompletedInitialDetection = false
    private var siteRefreshTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var pathDebounceTask: Task<Void, Never>?
    private var sawInitialPath = false
    private var lastNetworkKey: UInt64
    private var hasStarted = false

    struct StoreDownload: Identifiable {
        let id: String
        let name: String
        var fraction: Double?
        var stage: StoreDownloadStage = .preparing
        var transfer: TransferProgress?
        var detailName: String?
        var installing = false
        var cancelling = false
        /// A handheld package for cards, kept on this Mac; `id` is `handheld:<app id>`.
        var handheld = false
    }

    private(set) var storeDownloads: [StoreDownload] = []
    private var downloadTasks: [String: Task<InstalledApp, Error>] = [:]

    public var section: Page = .discover {
        didSet { if section != oldValue { cardModel?.pageChanged(to: section) } }
    }
    public private(set) var apps: [InstalledApp] = []
    /// Where each installed Store app came from, with its update channel, read with `apps`.
    public private(set) var storeOrigins: [String: StoreOrigin] = [:]
    public private(set) var profileList: [Profile] = []
    public private(set) var profile: Profile
    public private(set) var settings = ProfileSettings()
    /// The current profile's keyboard and controller mapping for the apps it opens.
    public private(set) var input = InputMapping.defaults
    /// The apps running now, from this run of the Launcher or an earlier one.
    public private(set) var runningIDs: Set<String> = []
    let runningApps: RunningApps
    /// Refreshes `runningIDs` every 2 seconds once started; it stops when the model goes.
    private var runningWatch: RepeatingMainTimer?
    public private(set) var appUpdates: [String: StoreUpdateStatus] = [:]
    private var appUpdateCheck = 0
    public private(set) var busyApps: Set<String> = []
    public var notice: Notice?
    public var showFavoritesOnly = false
    public var requestImport = false

    public var storeModel: StoreModel!
    public var flashModel: FlashModel!
    public var cardModel: CardModel!
    public var handheldModel: HandheldModel!
    public var updateModel: UpdateModel!
    public var publishModel: PublishModel!
    public var remoteModel: RemoteModel!
    public var lanModel: LanModel!
    public var assetsModel: AssetsModel!

    public var l: Localizer { Localizer.resolve(settings.language) }

    /// The Launcher's one model, made once at startup by `GizletLauncher.run()`,
    /// before SwiftUI starts and outside any view or scene body. A body must
    /// never make one: a body runs again whenever what it read changes, and a
    /// model made there reads its own state, so each one made would make the next.
    public static let shared = AppModel(tokens: KeychainTokenStore())

    /// How many models this process made, for the test that scenes make none.
    static private(set) var made = 0

    /// Makes a model of `root`. Nothing starts until `start()`: no timers,
    /// no hashing, no network; the app has exactly one model, `shared`. The
    /// gizlet.io sign-in is kept in `tokens`: the keychain for `shared`, and
    /// only in memory for any other model, so tests never reach the keychain.
    public init(root: DataRoot = .standard(), platform: Platform = .current, tokens: AccountTokenStore = MemoryTokenStore()) {
        Self.made += 1
        self.root = root
        self.platform = platform
        log = LauncherLog(directory: root.device)
        library = AppLibrary(root: root, platform: platform)
        profiles = Profiles(root: root)
        siteResolver = SiteResolver(root: root)
        let initialSite = siteResolver.cached()
        site = initialSite
        lastNetworkKey = GizletSite.currentNetworkKey()
        let client = StoreClient(site: initialSite, platform: platform)
        store = StoreInstaller(library: library, client: client)
        runningApps = RunningApps(root: root)
        library.sweep()
        profiles.sweep()
        do {
            profile = try profiles.current()
        } catch {
            profile = Profile(id: String(repeating: "0", count: 16), name: "", created: 0)
            notice = Notice(title: "Gizlet", message: l.describe(error))
            log.record("Could not load the active profile", error: error)
        }
        if let page = ProcessInfo.processInfo.environment["GIZLET_PAGE"].flatMap(Page.init(name:)) { section = page }
        loadProfile()
        storeModel = StoreModel(app: self, client: client)
        flashModel = FlashModel(app: self)
        handheldModel = HandheldModel(app: self)
        cardModel = CardModel(app: self)
        updateModel = UpdateModel(app: self)
        publishModel = PublishModel(app: self, tokens: tokens)
        remoteModel = RemoteModel(app: self)
        lanModel = LanModel(app: self)
        assetsModel = AssetsModel(app: self)
        log.record("Gizlet Launcher \(updateModel.currentVersion) on \(ProcessInfo.processInfo.operatingSystemVersionString) (\(platform.targets.joined(separator: ", "))).")
    }

    /// Reads which apps run now; a Launcher update waiting for them goes on once none does.
    func refreshRunning() {
        let ids = Set(runningApps.running.map(\.id))
        guard ids != runningIDs else { return }
        runningIDs = ids
        updateModel?.finishWhenIdle()
    }

    var profileStore: ProfileStore { ProfileStore(directory: profiles.directory(profile.id)) }

    func loadProfile() {
        settings = profileStore.loadSettings()
        input = profileStore.loadInput()
        profileList = profiles.list()
        refreshApps()
        applyAppearance()
    }

    public func applyAppearance() {
        switch settings.appearance {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func report(_ error: Error, _ title: String) {
        if error is CancellationError { return }
        log.record(title, error: error)
        notice = Notice(title: title, message: l.describe(error))
    }

    // MARK: Settings

    public func update(_ change: (inout ProfileSettings) -> Void) {
        var next = settings
        change(&next)
        do {
            try profileStore.save(next)
            settings = next
            applyAppearance()
        } catch {
            report(error, l("Cannot save the setting", "无法保存设置", "設定を保存できません", "無法保存設定"))
        }
    }

    public func updateInput(_ change: (inout InputMapping) -> Void) {
        var next = input
        change(&next)
        guard next != input else { return }
        do {
            try profileStore.save(next)
            input = next
        } catch {
            report(error, l("Cannot save the controller settings", "无法保存控制器设置", "コントローラー設定を保存できません", "無法保存控制器設定"))
        }
    }

    // MARK: Apps

    public func refreshApps() {
        apps = library.list()
        storeOrigins = store.origins()
        assetsModel?.reload()
    }

    public var visibleApps: [InstalledApp] {
        let favorites = settings.favorites
        let recent = profileStore.recent()
        let shown = showFavoritesOnly ? apps.filter { favorites.contains($0.id) } : apps
        return shown.sorted { first, second in
            let a = favorites.firstIndex(of: first.id), b = favorites.firstIndex(of: second.id)
            if (a != nil) != (b != nil) { return a != nil }
            if let a, let b, a != b { return a < b }
            let ra = recent[first.id] ?? 0, rb = recent[second.id] ?? 0
            if ra != rb { return ra > rb }
            return first.manifest.name(for: l.tag).localizedStandardCompare(second.manifest.name(for: l.tag)) == .orderedAscending
        }
    }

    /// The Library grid still shows installed apps only. The editor can also
    /// identify an uninstalled favorite from its saved Store record.
    private var editableFavoriteIDs: Set<String> {
        Set(apps.map(\.id)).union(handheldModel.records.keys)
    }

    var favoriteOrder: FavoriteOrder {
        FavoriteOrder(profileID: profile.id, ids: settings.favorites.filter(editableFavoriteIDs.contains))
    }

    /// Re-read at Save, then publish to the Library only after the atomic write.
    /// A reorder never goes through the star/unstar download and cleanup paths.
    func saveFavoriteOrder(_ order: FavoriteOrder) throws {
        guard profile.id == order.profileID else { throw CancellationError() }
        guard order.changed else { return }
        var latest = try profileStore.readSettings()
        let merged = order.merged(with: latest.favorites, editable: editableFavoriteIDs)
        if merged != latest.favorites {
            latest.favorites = merged
            try profileStore.save(latest)
        }
        let appearanceChanged = settings.appearance != latest.appearance
        settings = latest
        if appearanceChanged { applyAppearance() }
    }

    public func isFavorite(_ id: String) -> Bool { settings.favorites.contains(id) }

    public func toggleFavorite(_ id: String) {
        setFavorite(id, !isFavorite(id))
    }

    /// Stars or unstars a gizlet for the current profile, the same stars in the
    /// Library and the Store. A starred gizlet with a handheld package has it
    /// downloaded for cards; one no profile stars any more has it removed.
    public func setFavorite(_ id: String, _ starred: Bool) {
        guard isFavorite(id) != starred else { return }
        update { settings in
            if starred { settings.favorites.append(id) } else { settings.favorites.removeAll { $0 == id } }
        }
        guard isFavorite(id) == starred else { return }
        handheldModel?.favoriteChanged(id, starred: starred)
    }

    public func isRunning(_ id: String) -> Bool { runningIDs.contains(id) }

    /// Whether an app runs at the moment it is asked, for checks off the main actor.
    private var liveRunning: @Sendable (String) -> Bool {
        let apps = runningApps
        return { apps.isRunning($0) }
    }

    /// Opens an app with its folder as the working directory and the Gizlet
    /// environment: its ID, package and shared content, its saves in the current
    /// profile, the language, the profile's key and controller mapping when it
    /// has one, and the A/B layout a keyboard uses. Not while it is being updated.
    public func launch(_ app: InstalledApp) {
        guard !runningApps.isRunning(app.id) else { return }
        do {
            if runningApps.isReserved(app.id) {
                throw RunningApps.Refusal.busy(app.id)
            }
            let baseEnvironment = ProcessInfo.processInfo.environment
            var extraEnvironment: [String: String] = [:]
            let gizletMappings = Gamepads.gizletControllerMappings()
            if !gizletMappings.isEmpty {
                let extra = gizletMappings.joined(separator: "\n")
                if let existing = baseEnvironment["SDL_GAMECONTROLLERCONFIG"], !existing.isEmpty {
                    extraEnvironment["SDL_GAMECONTROLLERCONFIG"] = existing + "\n" + extra
                } else {
                    extraEnvironment["SDL_GAMECONTROLLERCONFIG"] = extra
                }
            }
            // Its own process group, so Quit ends what it starts too; the running
            // list notices the group ending on its next look. Prepare asset mounts
            // inside `runningApps.launch` so a rejected launch never mutates a
            // running or update-reserved package.
            try runningApps.launch(app.id, profile: profile.id) {
                guard let currentApp = library.app(app.id) else {
                    throw PackageError.io("\(app.id) is not installed")
                }
                let plan = try AppLaunch.prepare(
                    app: currentApp,
                    profile: profile,
                    library: library,
                    profileStore: profileStore,
                    assetStore: assetsModel.store,
                    languageTag: l.tag,
                    baseEnvironment: baseEnvironment,
                    includeInputConfig: true,
                    extraEnvironment: extraEnvironment
                ) {
                    guard let host = Bundle.main.url(forAuxiliaryExecutable: "gizlet-game-host") else {
                        throw PackageError.unsupported("The Gizlet game host is missing")
                    }
                    return host
                }
                return try ProcessGroup.spawn(
                    plan.executable,
                    arguments: plan.arguments,
                    environment: plan.environment,
                    directory: plan.directory
                )
            }
            refreshRunning()
            try? profileStore.markPlayed(app.id)
        } catch {
            report(error, l("Cannot open \(app.manifest.name(for: l.tag))", "无法打开\(app.manifest.name(for: l.tag))", "\(app.manifest.name(for: l.tag))を開けません", "無法開啟\(app.manifest.name(for: l.tag))"))
        }
    }

    /// Asks a running app to quit, and ends it three seconds later if it is still running.
    public func stop(_ id: String) {
        runningApps.stop(id)
    }

    /// Runs `body` with `id` reserved: it cannot launch meanwhile, and is refused if it runs.
    func replacing<T>(_ id: String, _ body: () async throws -> T) async throws -> T {
        try runningApps.reserve(id)
        busyApps.insert(id)
        defer {
            busyApps.remove(id)
            runningApps.release(id)
        }
        return try await body()
    }

    func replacing<T>(_ id: String, _ body: () throws -> T) throws -> T {
        try runningApps.reserve(id)
        defer { runningApps.release(id) }
        return try body()
    }

    public func importPackage(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let manifest = try library.peek(url)
            if let installed = library.app(manifest.id), let origin = store.origin(for: manifest.id) {
                _ = installed
                notice = Notice(title: l("Installed from a file", "已从文件安装", "ファイルからインストール済み", "已從檔案安裝"),
                                message: l("\(manifest.name) was from \(origin.repo); it will no longer get Store updates.",
                                           "\(manifest.name) 原来自 \(origin.repo)，之后不再从商店更新。", "\(manifest.name)は\(origin.repo)から入手したアプリです。今後はストアの更新を受け取れません。", "\(manifest.name) 原來自 \(origin.repo)，之後不再從商店更新。"))
            }
            let app = try replacing(manifest.id) { try store.installFile(url, isRunning: liveRunning) }
            // Consult existing asset-index.json cache only (0 disk traversal).
            _ = try? assetsModel.store.autoBindFromCache(for: app.manifest)
            refreshApps()
            appUpdates.removeValue(forKey: app.id)
            section = .library
        } catch {
            report(error, l("Cannot install \(url.lastPathComponent)", "无法安装 \(url.lastPathComponent)", "\(url.lastPathComponent)をインストールできません", "無法安裝 \(url.lastPathComponent)"))
        }
    }

    public func uninstall(_ id: String) {
        do {
            if let installed = apps.first(where: { $0.id == id }), let origin = storeOrigins[id] {
                handheldModel.remember(installed, origin: origin)
            }
            try replacing(id) { try store.uninstall(id, isRunning: liveRunning) }
            appUpdates.removeValue(forKey: id)
            refreshApps()
        } catch {
            report(error, l("Cannot uninstall", "无法卸载", "アンインストールできません", "無法解除安裝"))
        }
    }

    public func origin(of id: String) -> StoreOrigin? { storeOrigins[id] }

    /// The channel an installed Store app updates from; nil for apps from a file.
    public func channel(of id: String) -> StoreChannel? { storeOrigins[id]?.channel }

    /// Switches the channel an installed Store app updates from, for every
    /// profile, then checks for its update at once. The update is offered, not
    /// installed: in the Library menu and in Updates, where going back to an
    /// older stable release reads "Switch Back to Stable".
    public func setChannel(_ channel: StoreChannel, for id: String) async {
        guard self.channel(of: id) != channel, !busyApps.contains(id), downloadTasks[id] == nil else { return }
        do {
            let origin = try store.setChannel(channel, for: id)
            log.record("\(id) now updates from the \(channel.rawValue) channel.")
            appUpdates.removeValue(forKey: id)
            refreshApps()
            async let versions: Void = storeModel.detail(origin.repo)
            async let updates: Void = checkAppUpdates()
            _ = await (versions, updates)
        } catch {
            report(error, l("Cannot change the update channel", "无法切换更新通道", "アップデートチャンネルを変更できません", "無法切換更新通道"))
        }
    }

    func checkForUpdates() async {
        async let launcher: Void = updateModel.check(manual: true)
        async let os: Void = flashModel.loadRelease(manual: true)
        async let apps: Void = checkAppUpdates()
        _ = await (launcher, os, apps)
    }

    public func checkAppUpdates() async {
        await ensureSiteReady()
        // The newest check wins, so one started before a channel switch never replaces the one after it.
        appUpdateCheck += 1
        let check = appUpdateCheck
        let source = store
        do {
            let statuses = try await source.updates()
            guard source === store, check == appUpdateCheck else { return }
            // An answer for the channel an app had before it was switched is left for the next check.
            let offered = statuses.filter { status in
                guard let origin = storeOrigins[status.appID] else { return false }
                return status.hasUpdate && (status.channel == nil || status.channel == origin.channel)
            }
            appUpdates = Dictionary(offered.map { ($0.appID, $0) }, uniquingKeysWith: { $1 })
        } catch {
            // Update badges wait for the next check; the Store page reports being offline.
        }
    }

    public func upgrade(_ id: String) async {
        guard let update = appUpdates[id], !busyApps.contains(id) else { return }
        do {
            let name = apps.first(where: { $0.id == id })?.manifest.name ?? id
            let localStore = assetsModel.store
            _ = try await download(id: id, name: name) { store, check, begin, progress in
                try await store.upgrade(update, localAssetStore: localStore, isRunning: check, beginInstall: begin, progress: progress)
            }
        } catch is CancellationError {
        } catch {
            report(error, l("Cannot update", "无法更新", "更新できません", "無法更新"))
        }
    }

    func storeInstall(_ repo: String, appID: String, name: String, channel: StoreChannel,
                      selectedOptionalAssets: Set<String> = [], progress: @escaping StoreProgress) async throws -> InstalledApp {
        let localStore = assetsModel.store
        return try await download(id: appID, name: name, progress: progress) { store, check, begin, report in
            try await store.install(repo: repo, channel: channel, selectedOptionalAssets: selectedOptionalAssets,
                                    localAssetStore: localStore, isRunning: check, beginInstall: begin, progress: report)
        }
    }

    func downloadDLC(appID: String, slotName: String, progress: @escaping StoreProgress) async throws {
        await ensureSiteReady()
        let store = self.store
        let check = self.liveRunning
        try await replacing(appID) {
            try await store.installDLC(appID: appID, slotName: slotName, isRunning: check, progress: progress)
        }
        refreshApps()
    }

    func removeDLC(appID: String, slotName: String) throws {
        let store = self.store
        let check = self.liveRunning
        try replacing(appID) {
            try store.removeDLC(appID: appID, slotName: slotName, isRunning: check)
        }
        refreshApps()
    }

    typealias StoreProgress = @Sendable (UInt64, UInt64?) -> Void
    private typealias BeginInstall = @Sendable () async throws -> Void

    private func download(id: String, name: String, progress: @escaping StoreProgress = { _, _ in },
                          operation: @escaping (StoreInstaller, @escaping (String) -> Bool, BeginInstall, @escaping StoreProgress) async throws -> InstalledApp) async throws -> InstalledApp {
        guard downloadTasks[id] == nil else { throw CancellationError() }
        let store = store, check = liveRunning
        let initial = TransferProgress(title: "", fraction: nil, cancellable: true)
        storeDownloads.append(StoreDownload(id: id, name: name, stage: .preparing, transfer: initial))
        let meter = TransferMeter()
        let throttle = DownloadProgressThrottle()
        let task = Task {
            try await replacing(id) {
                try await operation(store, check, {
                    try await self.beginStoreInstall(id)
                }, { done, total in
                    progress(done, total)
                    meter.setTotalBytes(total)
                    meter.setBytesDone(done)
                    let isFinal = total.map { $0 > 0 && done >= $0 } ?? false
                    guard let seq = throttle.next(force: done == 0 || isFinal) else { return }
                    let snapshot = meter.snapshot(title: "", cancellable: true)
                    Task { @MainActor in
                        guard throttle.acceptOnMain(seq) else { return }
                        if let index = self.storeDownloads.firstIndex(where: { $0.id == id && !$0.installing && !$0.cancelling }) {
                            self.storeDownloads[index].stage = .downloading
                            self.storeDownloads[index].fraction = snapshot.fraction
                            self.storeDownloads[index].transfer = snapshot
                        }
                    }
                })
            }
        }
        downloadTasks[id] = task
        defer {
            downloadTasks.removeValue(forKey: id)
            storeDownloads.removeAll { $0.id == id }
        }
        let app = try await task.value
        refreshApps()
        appUpdates.removeValue(forKey: app.id)
        return app
    }

    private func beginStoreInstall(_ id: String) throws {
        guard let index = storeDownloads.firstIndex(where: { $0.id == id && !$0.cancelling }) else { throw CancellationError() }
        storeDownloads[index].installing = true
        storeDownloads[index].stage = .installing
        storeDownloads[index].transfer = TransferProgress(title: "", fraction: nil, cancellable: false)
    }

    func cancelStoreDownload(_ id: String) {
        guard let index = storeDownloads.firstIndex(where: { $0.id == id && !$0.installing && !$0.cancelling }) else { return }
        storeDownloads[index].cancelling = true
        storeDownloads[index].stage = .cancelling
        storeDownloads[index].transfer?.cancellable = false
        if storeDownloads[index].handheld {
            handheldModel.cancel(String(id.dropFirst(Self.handheldPrefix.count)))
        } else {
            downloadTasks[id]?.cancel()
        }
    }

    private static let handheldPrefix = "handheld:"

    func beginHandheldDownload(_ id: String, name: String) {
        guard !storeDownloads.contains(where: { $0.id == Self.handheldPrefix + id }) else { return }
        let initial = TransferProgress(title: "", fraction: nil, cancellable: true)
        storeDownloads.append(StoreDownload(id: Self.handheldPrefix + id, name: name, stage: .preparing, transfer: initial, handheld: true))
    }

    func updateHandheldDownload(_ id: String, state: HandheldTransferState) {
        if let index = storeDownloads.firstIndex(where: { $0.id == Self.handheldPrefix + id }) {
            if storeDownloads[index].cancelling && state.stage != .cancelling { return }
            storeDownloads[index].stage = state.stage
            storeDownloads[index].fraction = state.progress.fraction
            storeDownloads[index].transfer = state.progress
            storeDownloads[index].detailName = state.detailName
            if state.stage == .cancelling {
                storeDownloads[index].cancelling = true
            }
        }
    }

    func endHandheldDownload(_ id: String) {
        storeDownloads.removeAll { $0.id == Self.handheldPrefix + id }
    }

    // MARK: Gizlet Site

    /// Starts disk monitoring, network path observation, and startup site detection before update checks.
    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        refreshRunning()
        assetsModel.reconcileRules()
        // Apps started by an earlier run have no process object to say when they end.
        runningWatch = RepeatingMainTimer(interval: 2) { [weak self] in self?.refreshRunning() }
        handheldModel.start()
        flashModel.start()
        remoteModel.start()
        publishModel.start()
        lanModel.start()
        startNetworkMonitoring()
        if let existing = initialSiteTask {
            Task {
                await existing.value
                self.updateModel.start()
                self.handheldModel.refresh(force: true)
            }
        } else if !hasCompletedInitialDetection && siteResolver.needsInitialDetection() {
            let task = Task { await self.runInitialSiteDetection() }
            initialSiteTask = task
            Task {
                await task.value
                self.updateModel.start()
                self.handheldModel.refresh(force: true)
            }
        } else {
            updateModel.start()
            handheldModel.refresh(force: true)
            if !hasCompletedInitialDetection && !site.isOverride && siteResolver.needsRefresh() {
                Task { await self.refreshSite(force: false) }
            }
        }
    }

    /// On first launch without a cached site/location, awaits one short-timeout detection pass.
    /// After initial detection, kicks off a non-blocking refresh whenever cached site data is stale or incomplete.
    func ensureSiteReady() async {
        if let initialSiteTask {
            await initialSiteTask.value
            return
        }
        if !hasCompletedInitialDetection && siteResolver.needsInitialDetection() {
            let task = Task { await self.runInitialSiteDetection() }
            initialSiteTask = task
            await task.value
            return
        }
        if !site.isOverride && siteResolver.needsRefresh() && siteRefreshTask == nil {
            Task { await self.refreshSite(force: false) }
        }
    }

    private func runInitialSiteDetection() async {
        isRefreshingSite = true
        defer {
            isRefreshingSite = false
            hasCompletedInitialDetection = true
            initialSiteTask = nil
        }
        let detected = await siteResolver.refresh(force: false)
        lastNetworkKey = detected.location?.network ?? GizletSite.currentNetworkKey()
        applySite(detected, reloadConsumers: false)
    }

    public func setSiteRegion(_ region: String?) {
        var next = site.preferences
        next.region = region
        do {
            let updated = try siteResolver.savePreferences(next)
            applySite(updated, reloadConsumers: true)
        } catch {
            report(error, l("Cannot save the setting", "无法保存设置", "設定を保存できません", "無法保存設定"))
        }
    }

    public func setSiteMirror(_ mirror: String?) {
        var next = site.preferences
        next.mirror = mirror
        do {
            let updated = try siteResolver.savePreferences(next)
            applySite(updated, reloadConsumers: true)
        } catch {
            report(error, l("Cannot save the setting", "无法保存设置", "設定を保存できません", "無法保存設定"))
        }
    }

    public func refreshSite(force: Bool = true) async {
        guard !site.isOverride else { return }
        if let existing = siteRefreshTask {
            if !force {
                await existing.value
                return
            }
            existing.cancel()
            await existing.value
        }
        let task = Task {
            isRefreshingSite = true
            defer { isRefreshingSite = false }
            let refreshed = await siteResolver.refresh(force: force)
            guard !Task.isCancelled else { return }
            lastNetworkKey = refreshed.location?.network ?? GizletSite.currentNetworkKey()
            applySite(refreshed, reloadConsumers: true)
        }
        siteRefreshTask = task
        await task.value
        if siteRefreshTask == task {
            siteRefreshTask = nil
        }
    }

    private func applySite(_ next: GizletSite, reloadConsumers: Bool) {
        let originChanged = next.origin != site.origin
        let clientChanged = originChanged || next.isOverride != site.isOverride || next.mirrors != site.mirrors
        site = next
        guard clientChanged else { return }
        let client = StoreClient(site: next, platform: platform)
        store = StoreInstaller(library: library, client: client)
        let shouldReset = reloadConsumers && originChanged
        storeModel.updateClient(client, resetCache: shouldReset)
        guard shouldReset else { return }
        log.record("Gizlet site switched to \(next.displaySite).")
        appUpdates = [:]
        updateModel.siteDidChange()
        flashModel.siteDidChange()
        lanModel.siteDidChange()
        Task { await checkAppUpdates() }
    }

    private func startNetworkMonitoring() {
        guard pathMonitor == nil, !site.isOverride else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.handleNetworkPathUpdate(satisfied: satisfied)
            }
        }
        monitor.start(queue: DispatchQueue(label: "io.gizlet.macos.network"))
        pathMonitor = monitor
    }

    private func handleNetworkPathUpdate(satisfied: Bool) {
        if !sawInitialPath {
            sawInitialPath = true
            return
        }
        if satisfied { publishModel?.networkReturned() }
        guard satisfied else { return }
        pathDebounceTask?.cancel()
        pathDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            // Handhelds are looked for again on the network the Mac is on now.
            remoteModel?.networkChanged()
            guard !site.isOverride else { return }
            let key = GizletSite.currentNetworkKey()
            guard key != lastNetworkKey || siteResolver.needsRefresh() else { return }
            lastNetworkKey = key
            await refreshSite(force: false)
        }
    }

    // MARK: Profiles

    public func createProfile(_ name: String) -> Bool {
        do {
            _ = try profiles.create(name: name)
            profileList = profiles.list()
            return true
        } catch {
            report(error, l("Cannot create the profile", "无法创建 Profile", "プロフィールを作成できません", "無法創建 Profile"))
            return false
        }
    }

    public func renameProfile(_ id: String, to name: String) -> Bool {
        do {
            let renamed = try profiles.rename(id, to: name)
            if renamed.id == profile.id { profile = renamed }
            profileList = profiles.list()
            return true
        } catch {
            report(error, l("Cannot rename the profile", "无法重命名 Profile", "プロフィール名を変更できません", "無法重新命名 Profile"))
            return false
        }
    }

    public func deleteProfile(_ id: String) {
        if runningApps.running.contains(where: { $0.profile == id }) {
            notice = Notice(title: l("Quit the open apps first", "请先退出正在运行的应用", "起動中のアプリを先に終了してください", "請先退出正在運行的應用"),
                            message: l("An app is still using this profile's saves.", "有应用仍在使用这个 Profile 的存档。", "このプロフィールのセーブデータを使用しているアプリがあります。", "有應用仍在使用這個 Profile 的存檔。"))
            return
        }
        do {
            try profiles.delete(id)
            profileList = profiles.list()
        } catch {
            report(error, l("Cannot delete the profile", "无法删除 Profile", "プロフィールを削除できません", "無法刪除 Profile"))
        }
    }

    /// Switches at once. Apps keep writing to the profile they were opened in,
    /// so they must be quit first.
    public func switchProfile(_ id: String) {
        guard id != profile.id else { return }
        if !runningApps.running.isEmpty {
            notice = Notice(title: l("Quit the open apps first", "请先退出正在运行的应用", "起動中のアプリを先に終了してください", "請先退出正在運行的應用"),
                            message: l("Apps that are open keep their saves in the current profile.", "正在运行的应用会把存档写入当前 Profile。", "起動中のアプリは現在のプロフィールにデータを保存します。", "正在運行的應用會把存檔寫入目前 Profile。"))
            return
        }
        do {
            try profiles.switchTo(id)
            profile = try profiles.current()
            loadProfile()
        } catch {
            report(error, l("Cannot switch profiles", "无法切换 Profile", "プロフィールを切り替えられません", "無法切換 Profile"))
        }
    }
}

/// Coalesces high-frequency background progress callbacks (~100 ms) while enforcing
/// monotonic delivery order so older snapshots never overwrite newer stage transitions.
final class DownloadProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var issuedSequence: UInt64 = 0
    private var appliedSequence: UInt64 = 0
    private var lastEmitUptime: TimeInterval = -.infinity
    private let minInterval: TimeInterval

    init(minInterval: TimeInterval = 0.1) {
        self.minInterval = minInterval
    }

    func next(force: Bool) -> UInt64? {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if !force, now - lastEmitUptime < minInterval { return nil }
            lastEmitUptime = now
            issuedSequence &+= 1
            return issuedSequence
        }
    }

    func acceptOnMain(_ sequence: UInt64) -> Bool {
        lock.withLock {
            guard sequence >= appliedSequence else { return false }
            appliedSequence = sequence
            return true
        }
    }
}

/// A repeating timer on the main run loop that is invalidated when this
/// object goes, so it can never outlive what owns it.
@MainActor
final class RepeatingMainTimer {
    private let timer: Timer

    init(interval: TimeInterval, _ fire: @escaping @MainActor () -> Void) {
        timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { fire() }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The timer itself, for the test that it goes with its owner.
    var underlying: Timer { timer }

    deinit {
        // Owned by main-actor models, so it goes on the main thread, where the timer runs.
        timer.invalidate()
    }
}
