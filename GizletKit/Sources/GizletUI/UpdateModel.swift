import AppKit
import GizletCore
import Observation
import ServiceManagement

/// The Launcher's own updates: checked at start and every two minutes while it
/// runs, reading only the small signed manifest. An update is downloaded and
/// verified when the user asks, and installed once no card is being written.
@MainActor @Observable
public final class UpdateModel {
    public static let interval: TimeInterval = 120

    public enum State: Equatable {
        case idle
        case checking
        case upToDate
        /// Nothing is published yet.
        case noRelease
        case available(LauncherRelease)
        case downloading(LauncherRelease, Double)
        case waitingForFlash(LauncherRelease)
        /// Open games would outlive the Launcher's relaunch, so it waits for them to quit.
        case waitingForApps(LauncherRelease)
        case installing(LauncherRelease)
        case failed(String)
    }

    unowned let app: AppModel
    public private(set) var state = State.idle
    public private(set) var lastChecked: Date?
    /// The release the update sheet shows; set when a check finds one not yet dismissed.
    public var prompt: LauncherRelease?
    public let currentVersion: String
    private var dismissed: String?
    private var timer: Timer?
    private var staged: UpdateInstaller.Staged?
    private var siteGeneration = 0
    private var activeCheckTask: Task<Void, Never>?

    init(app: AppModel) {
        self.app = app
        currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private func currentFeed() -> UpdateFeed? {
        try? UpdateFeed(site: app.site)
    }

    var installer: UpdateInstaller? {
        currentFeed().map { UpdateInstaller(feed: $0, workDirectory: app.root.launcher.appendingPathComponent("updates", isDirectory: true)) }
    }

    public func start() {
        guard timer == nil else { return }
        Task { await checkInBackground() }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkInBackground() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func siteDidChange() {
        siteGeneration += 1
        activeCheckTask?.cancel()
        activeCheckTask = nil
        switch state {
        case .downloading, .waitingForFlash, .waitingForApps, .installing:
            // Keep an in-flight download or staged install untouched on its original site.
            return
        case .idle, .checking, .upToDate, .noRelease, .available, .failed:
            state = .idle
            lastChecked = nil
            prompt = nil
            dismissed = nil
        }
        if timer != nil {
            Task { await check(manual: false) }
        }
    }

    private func checkInBackground() async {
        if !app.site.isOverride && app.siteResolver.needsRefresh() {
            let before = app.site.origin
            await app.refreshSite(force: false)
            if app.site.origin != before {
                return
            }
        }
        async let launcher: Void = check(manual: false)
        async let os: Void = app.flashModel.loadRelease()
        _ = await (launcher, os)
    }

    public var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing, .waitingForFlash, .waitingForApps: true
        default: false
        }
    }

    public func check(manual: Bool) async {
        await app.ensureSiteReady()
        guard let feed = currentFeed() else {
            state = .failed("The update key cannot be read")
            return
        }
        switch state {
        case .checking, .downloading, .installing, .waitingForFlash, .waitingForApps: return
        default: break
        }
        if manual { dismissed = nil }
        let generation = siteGeneration
        let previous = state
        state = .checking
        let task = Task {
            do {
                let release = try await feed.latest()
                guard !Task.isCancelled, siteGeneration == generation else { return }
                lastChecked = Date()
                switch try compare(release, running: currentVersion) {
                case .upToDate:
                    state = .upToDate
                case .available(let release):
                    state = .available(release)
                    if dismissed != release.version { prompt = release }
                }
            } catch is CancellationError {
            } catch UpdateError.noRelease {
                guard !Task.isCancelled, siteGeneration == generation else { return }
                lastChecked = Date()
                state = .noRelease
            } catch {
                guard !Task.isCancelled, siteGeneration == generation else { return }
                lastChecked = Date()
                // A background check that fails keeps what an earlier one found.
                if manual {
                    state = .failed(app.l.describe(error))
                } else if case .available = previous {
                    state = previous
                } else {
                    state = .failed(app.l.describe(error))
                }
            }
        }
        activeCheckTask = task
        await task.value
        if siteGeneration == generation {
            activeCheckTask = nil
        }
    }

    public func later(_ release: LauncherRelease) {
        dismissed = release.version
        prompt = nil
    }

    /// Downloads and verifies the release, then installs it and reopens; while
    /// a card is being written, the install waits for the write to end.
    public func install(_ release: LauncherRelease) async {
        prompt = nil
        guard let installer else { return }
        if let problem = UpdateInstaller.replaceableLocation(of: Bundle.main.bundleURL) {
            state = .failed(problem)
            return
        }
        state = .downloading(release, 0)
        do {
            let staged = try await installer.stage(release) { done, total in
                Task { @MainActor [weak self] in
                    if let total, total > 0, case .downloading = self?.state { self?.state = .downloading(release, Double(done) / Double(total)) }
                }
            }
            self.staged = staged
            finishWhenIdle()
        } catch {
            state = .failed(app.l.describe(error))
        }
    }

    /// Called after staging, when a card write ends and when an app quits:
    /// installs once no card is being written and no app is open.
    func finishWhenIdle() {
        guard let staged, let installer else { return }
        if app.flashModel.isWriting {
            state = .waitingForFlash(staged.release)
            return
        }
        if !app.runningApps.running.isEmpty {
            state = .waitingForApps(staged.release)
            return
        }
        state = .installing(staged.release)
        do {
            try installer.scheduleReplacement(of: Bundle.main.bundleURL, with: staged)
            NSApp.terminate(nil)
        } catch {
            self.staged = nil
            state = .failed(app.l.describe(error))
        }
    }

    // MARK: Opening at login

    public var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                app.report(error, app.l("Cannot change opening at login", "无法更改登录时打开", "ログイン時に開く設定を変更できません", "無法更改登入時開啟"))
            }
        }
    }
}
