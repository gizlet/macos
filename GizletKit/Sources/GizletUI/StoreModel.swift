import GizletCore
import Observation
import SwiftUI

/// The Store's pages: Discover (the featured hero and sections), the Games and
/// Apps shelves, search from the sidebar, gizlet pages and installs.
@MainActor @Observable
public final class StoreModel {
    public enum Shelf: String { case games = "game", apps = "app" }

    unowned let app: AppModel
    var client: StoreClient
    public private(set) var siteGeneration = 0

    public private(set) var featured: StoreFeatured?
    public private(set) var shelves: [Shelf: [StoreSummary]] = [:]
    public var selectedPlatform: [Shelf: StoreGamePlatform] = [:]
    public private(set) var platformItems: [Shelf: [StoreGamePlatform: [StoreSummary]]] = [:]
    public private(set) var loadingPlatform: [Shelf: StoreGamePlatform] = [:]
    public private(set) var results: [StoreSummary]?
    public private(set) var loading = false
    public private(set) var error: String?
    /// The sidebar's search text; non-empty shows the results page.
    public var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    /// Gizlet pages opened from any Store page.
    public var path: [StoreSummary] = []
    public private(set) var details: [String: StoreDetail] = [:]
    /// Why the last search or a gizlet's page could not load.
    public private(set) var searchError: String?
    public private(set) var detailErrors: [String: String] = [:]
    public private(set) var installing: [String: Double] = [:]
    private var searchTask: Task<Void, Never>?
    private var platformTasks: [Shelf: Task<Void, Never>] = [:]
    /// When each gizlet's page last loaded, so installed gizlets' channel versions stay recent.
    private var detailLoaded: [String: Date] = [:]
    /// Whether a gizlet's newer development release has a package for this Mac,
    /// asked on its page when the release it shows has none; asked again for each new development release.
    private var devPackages: [String: (version: String, runs: Bool)] = [:]

    init(app: AppModel, client: StoreClient) {
        self.app = app
        self.client = client
    }

    func updateClient(_ client: StoreClient, resetCache: Bool) {
        self.client = client
        guard resetCache else { return }
        siteGeneration += 1
        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        searchTask = nil
        for task in platformTasks.values { task.cancel() }
        platformTasks = [:]
        loading = false
        loadingPlatform = [:]
        featured = nil
        shelves = [:]
        platformItems = [:]
        results = nil
        details = [:]
        detailLoaded = [:]
        devPackages = [:]
        error = nil
        searchError = nil
        detailErrors = [:]
        if isSearching {
            queryChanged()
        }
    }

    public var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var loadTask: Task<Void, Never>?

    /// Loads the Store once; pages call it as they appear.
    public func load() async {
        guard featured == nil else { return }
        await reload()
    }

    /// Loads the pages afresh. The load belongs to the model, not to the view
    /// that asked, so a page redrawn meanwhile does not cancel it.
    public func reload() async {
        if let loadTask {
            await loadTask.value
            return
        }
        await app.ensureSiteReady()
        if let loadTask {
            await loadTask.value
            return
        }
        let generation = siteGeneration
        let client = self.client
        let task = Task {
            loading = true
            defer {
                if siteGeneration == generation {
                    loading = false
                }
            }
            do {
                async let hero = client.discoverHeroes()
                async let top = client.browse()
                async let games = client.browse(category: Shelf.games.rawValue)
                async let apps = client.browse(category: Shelf.apps.rawValue)
                let loaded = try await (hero, top, games, apps)
                guard !Task.isCancelled, siteGeneration == generation else { return }
                let topItems = loaded.1.filter { !$0.isRuntime && !$0.isInstaller }
                let gameItems = loaded.2.filter { !$0.isRuntime && !$0.isInstaller }
                let appItems = loaded.3.filter { !$0.isRuntime && !$0.isInstaller }
                self.featured = Self.makeDiscover(hero: loaded.0, featured: topItems, games: gameItems, apps: appItems)
                shelves[.games] = gameItems
                shelves[.apps] = appItems
                platformItems = [:]
                error = nil
                for (shelf, active) in selectedPlatform {
                    selectPlatform(active, on: shelf)
                }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, siteGeneration == generation else { return }
                self.error = app.l.describe(error)
            }
            if !Task.isCancelled, siteGeneration == generation {
                await app.checkAppUpdates()
            }
        }
        loadTask = task
        await task.value
        if siteGeneration == generation {
            loadTask = nil
        }
    }

    public func retrySearch() {
        queryChanged()
    }

    public func selectedPlatform(on shelf: Shelf) -> StoreGamePlatform? {
        selectedPlatform[shelf]
    }

    public func loadingPlatform(on shelf: Shelf) -> StoreGamePlatform? {
        loadingPlatform[shelf]
    }

    /// Items shown on `shelf` (`.games` or `.apps`) for `platform` (nil = All platforms). Uses server-filtered
    /// results when loaded, falling back to local filtering (mapping `platform == nil` foreground apps to `"native"`).
    public func items(on shelf: Shelf, for platform: StoreGamePlatform?) -> [StoreSummary] {
        guard let platform else { return shelves[shelf] ?? [] }
        if let loaded = platformItems[shelf]?[platform] { return loaded }
        return (shelves[shelf] ?? []).filter { $0.effectiveGamePlatform == platform.rawValue }
    }

    public func games(for platform: StoreGamePlatform?) -> [StoreSummary] {
        items(on: .games, for: platform)
    }

    public func apps(for platform: StoreGamePlatform?) -> [StoreSummary] {
        items(on: .apps, for: platform)
    }

    /// Selects a platform filter for `shelf` (`.games` or `.apps`) and refreshes that slice from the Store API.
    /// Hidden legacy platforms (such as `.portmaster`) are ignored and clear the filter back to All.
    public func selectPlatform(_ platform: StoreGamePlatform?, on shelf: Shelf) {
        let effective = platform.flatMap { $0.isShownInStoreFilter ? $0 : nil }
        selectedPlatform[shelf] = effective
        platformTasks[shelf]?.cancel()
        platformTasks[shelf] = nil
        loadingPlatform[shelf] = nil
        guard let platform = effective else { return }
        let generation = siteGeneration
        loadingPlatform[shelf] = platform
        platformTasks[shelf] = Task {
            await app.ensureSiteReady()
            guard !Task.isCancelled, siteGeneration == generation else { return }
            let client = self.client
            do {
                let loaded = try await client.browse(category: shelf.rawValue, platform: platform.rawValue)
                guard !Task.isCancelled, siteGeneration == generation else { return }
                platformItems[shelf, default: [:]][platform] = loaded.filter { !$0.isRuntime && !$0.isInstaller }
            } catch is CancellationError {
            } catch {
                // Keep local fallback slice if offline or transient failure.
            }
            if siteGeneration == generation, loadingPlatform[shelf] == platform {
                loadingPlatform[shelf] = nil
            }
        }
    }

    static func makeDiscover(hero explicitHero: [StoreSummary] = [], featured: [StoreSummary], games: [StoreSummary], apps: [StoreSummary]) -> StoreFeatured {
        let games = games.filter { !$0.isRuntime && !$0.isInstaller }
        let apps = apps.filter { !$0.isRuntime && !$0.isInstaller }
        var hero: [StoreSummary] = []
        var seen = Set<String>()
        for item in explicitHero where !item.isRuntime && !item.isInstaller && seen.insert(item.repo.lowercased()).inserted {
            hero.append(item)
        }
        if hero.isEmpty {
            for item in (featured.isEmpty ? games + apps : featured) where !item.isRuntime && !item.isInstaller && seen.insert(item.repo.lowercased()).inserted {
                hero.append(item)
                if hero.count == 3 { break }
            }
        }
        var sections: [StoreSection] = []
        if !games.isEmpty {
            sections.append(StoreSection(
                id: "games",
                title: "Games",
                titles: ["zh-CN": "游戏", "zh-TW": "遊戲", "ja": "ゲーム"],
                gizlets: Array(games.prefix(12))
            ))
        }
        if !apps.isEmpty {
            sections.append(StoreSection(
                id: "apps",
                title: "Apps & tools",
                titles: ["zh-CN": "应用", "zh-TW": "應用", "ja": "アプリ"],
                gizlets: Array(apps.prefix(12))
            ))
        }
        return StoreFeatured(hero: hero, sections: sections)
    }

    private func queryChanged() {
        searchTask?.cancel()
        searchError = nil
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            results = nil
            return
        }
        path = []
        // Results belong to the words they were found for.
        results = nil
        let generation = siteGeneration
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await app.ensureSiteReady()
            guard !Task.isCancelled, siteGeneration == generation else { return }
            let client = self.client
            do {
                let found = try await client.search(words)
                guard !Task.isCancelled, siteGeneration == generation else { return }
                results = found.filter { !$0.isRuntime }
                searchError = nil
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, siteGeneration == generation { searchError = app.l.describe(error) }
            }
        }
    }

    public func detail(_ repo: String) async {
        await app.ensureSiteReady()
        let generation = siteGeneration
        let client = self.client
        do {
            detailErrors[repo] = nil
            let loaded = try await client.detail(repo)
            guard !Task.isCancelled, siteGeneration == generation else { return }
            details[repo] = loaded
            detailLoaded[repo] = Date()
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, siteGeneration == generation {
                detailErrors[repo] = app.l.describe(error)
            }
        }
    }

    /// The installed app a Store entry is, matched by its ID and the repository it came from.
    public func installed(_ summary: StoreSummary) -> InstalledApp? {
        guard let installed = app.apps.first(where: { $0.id == summary.appID }) else { return nil }
        let origin = app.origin(of: summary.appID)
        return origin == nil || origin?.repo == summary.repo ? installed : nil
    }

    /// Cover art an installed app's Store entry has, for the Library's tiles.
    public func cover(for appID: String) -> URL? {
        let all = (featured?.hero ?? []) + (featured?.sections.flatMap(\.gizlets) ?? []) + shelves.values.flatMap { $0 }
        return all.first { $0.appID == appID }?.coverURL
    }

    /// Each channel's newest release of a gizlet, from its page or the lists, when the Store said.
    public func channels(of repo: String) -> StoreChannels? {
        if let channels = details[repo]?.summary.channels { return channels }
        let lists = (featured?.hero ?? []) + (featured?.sections.flatMap(\.gizlets) ?? []) + shelves.values.flatMap { $0 } + (results ?? [])
        return lists.first { $0.repo == repo && $0.channels != nil }?.channels
    }

    /// Whether `summary` is installed from its repository and updates from the development channel.
    public func isOnDev(_ summary: StoreSummary) -> Bool {
        guard let installed = installed(summary) else { return false }
        return app.channel(of: installed.id) == .dev
    }

    /// The channel a new install of `summary` uses: stable, or dev for a gizlet
    /// with only development releases, or whose development release alone has a Mac package.
    public func installChannel(for summary: StoreSummary) -> StoreChannel {
        let info = details[summary.repo]?.summary ?? summary
        return info.installChannel == .dev || onlyDevRunsHere(info) ? .dev : .stable
    }

    /// Whether this Mac can install `summary` from some channel.
    public func runsHere(_ summary: StoreSummary) -> Bool {
        summary.runs(on: app.platform) || devRunsHere(summary)
    }

    /// Whether only the development release of `summary` has a package for this Mac.
    public func onlyDevRunsHere(_ summary: StoreSummary) -> Bool {
        !summary.runs(on: app.platform) && devRunsHere(summary)
    }

    /// What the Store said about the newest development release `summary`'s page knows of.
    private func devRunsHere(_ summary: StoreSummary) -> Bool {
        let info = details[summary.repo]?.summary ?? summary
        guard let dev = info.channels?.dev?.version, let known = devPackages[summary.repo], known.version == dev else { return false }
        return known.runs
    }

    /// For a gizlet whose shown release has no package for this Mac but has a newer
    /// development release, asks the Store whether that release has one.
    public func checkDevPackage(_ summary: StoreSummary) async {
        guard !summary.runs(on: app.platform), let dev = summary.channels?.dev?.version, devPackages[summary.repo]?.version != dev else { return }
        let generation = siteGeneration
        let client = self.client
        do {
            _ = try await client.offer(summary.repo, channel: .dev)
            if siteGeneration == generation { devPackages[summary.repo] = (dev, true) }
        } catch let error as StoreAPIError where ["no_compatible_package", "not_found"].contains(error.code) {
            if siteGeneration == generation { devPackages[summary.repo] = (dev, false) }
        } catch {
            // Offline or still being checked: asked again when the page opens next.
        }
    }

    /// Loads the pages of installed Store gizlets not loaded in the last ten
    /// minutes, for the versions their channel menus show.
    public func refreshInstalledDetails() async {
        let stale = Date().addingTimeInterval(-600)
        let repos = Set(app.storeOrigins.values.map(\.repo)).filter { (detailLoaded[$0] ?? .distantPast) < stale }
        for repo in repos.sorted() where !Task.isCancelled {
            await detail(repo)
        }
    }

    /// Installs `summary` from `channel`, by default the one a new install uses, and records it.
    public func install(_ summary: StoreSummary, channel: StoreChannel? = nil) async {
        guard installing[summary.repo] == nil else { return }
        installing[summary.repo] = 0
        defer { installing.removeValue(forKey: summary.repo) }
        let repo = summary.repo
        let channel = channel ?? installChannel(for: summary)
        do {
            _ = try await app.storeInstall(repo, appID: summary.appID, name: summary.name(for: app.l.tag), channel: channel) { done, total in
                Task { @MainActor [weak self] in
                    if let total, total > 0, self?.installing[repo] != nil { self?.installing[repo] = Double(done) / Double(total) }
                }
            }
        } catch is CancellationError {
        } catch {
            app.report(error, app.l("Cannot install \(summary.name(for: app.l.tag))", "无法安装\(summary.name(for: app.l.tag))", "\(summary.name(for: app.l.tag))をインストールできません", "無法安裝\(summary.name(for: app.l.tag))"))
        }
    }
}
