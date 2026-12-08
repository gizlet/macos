import AppKit
import GizletCore
import Observation
import SwiftUI
import UserNotifications

/// The publish console of hosted gizlets (`gizlet.io/<owner>/<slug>`): signing
/// in to gizlet.io with the device flow, the account's hosted gizlets, each one's
/// project folder on this Mac, uploads, stable releases, the next version and
/// the bound GitHub repository. It belongs to the app, not the window, so
/// uploads and checks go on with the window closed; the menu bar shows them and
/// a system notification says when a build is ready or failed, or a stable
/// release is live.
@MainActor @Observable
public final class PublishModel {
    public enum Account: Equatable {
        /// The keychain was not read yet.
        case unknown
        case signedOut
        /// Waiting for the code to be allowed in the browser.
        case authorizing(DeviceCode)
        case signedIn(GizletAccount)
    }

    public enum Tab: String, CaseIterable, Identifiable {
        case builds, github, settings
        public var id: String { rawValue }
    }

    /// What a hosted gizlet's project folder holds for its next build.
    public enum ScanState: Equatable {
        case noFolder
        case scanning
        case ready(ProjectScan)
        case failed(ScanFailure)
    }

    public enum ScanFailure: Equatable {
        case noGizletToml
        /// The folder's `gizlet.toml` is another gizlet's: its `id`.
        case idMismatch(String)
        /// Its `hosted` names another key.
        case hostedMismatch(String)
        /// Anything else, already in the interface's language.
        case other(String)
    }

    /// The upload in progress; there is one at a time.
    public struct Upload: Equatable {
        public enum Phase: Equatable { case opening, sending, interrupted, checking }

        public var repo: String
        public var phase: Phase
        public var pending: PendingUpload?
        public var build: Int?
        public var tag: String?
        /// The bytes of the part in flight, by platform.
        public var inFlight: [String: UInt64] = [:]

        /// How far each platform is, from 0 to 1.
        public var fractions: [String: Double] {
            guard let pending else { return [:] }
            return phase == .checking ? pending.totals.mapValues { _ in 1 } : pending.fractions(inFlight: inFlight)
        }

        public var sentBytes: UInt64 {
            guard let pending else { return 0 }
            let inFlight = inFlight.values.reduce(0, +)
            return min(pending.missingBytes, pending.missingBytes - pending.remainingBytes + inFlight)
        }

        public var totalBytes: UInt64 { pending?.missingBytes ?? 0 }
        public var fraction: Double { totalBytes == 0 ? (phase == .checking ? 1 : 0) : Double(sentBytes) / Double(totalBytes) }
    }

    /// A message at the top of the page; a system notification says the same when it matters.
    public struct Banner: Identifiable, Equatable {
        public enum Kind: Equatable { case info, success, failure }
        public let id = UUID()
        public var kind: Kind
        public var text: String
        /// The page "Open Page" opens.
        public var page: URL?
        /// The link "Copy Install Link" copies.
        public var installLink: String?
    }

    /// The new-gizlet dialog.
    public struct Draft: Equatable {
        public var folder: URL?
        public var gizletToml: String?
        public var inspect: HostedInspect?
        public var reading = false
        public var problem: String?
        /// The problem is the folder's: choosing another one is the way on.
        public var needsOtherFolder = false
        /// A hosted gizlet of this account the folder already belongs to.
        public var existing: String?
        public var slug = ""
        public var writeHosted = true
        public var creating = false
    }

    unowned let app: AppModel
    let tokens: AccountTokenStore
    let scanner = ProjectScanner()
    var session: URLSession = .shared
    /// Opens a page in the default browser.
    var openInBrowser: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Posts a system notification.
    var notify: @MainActor (String, String) -> Void = { SystemNotification.post(title: $0, body: $1) }

    public private(set) var account: Account = .unknown
    private var token: String?
    /// Goes up on every sign-in and sign-out, so an answer to a request made before is dropped.
    private var accountGeneration = 0
    private var signInTask: Task<Void, Never>?
    public private(set) var signInProblem: String?

    public private(set) var gizlets: [HostedGizlet] = []
    public private(set) var gizletsLoaded = false
    public private(set) var listProblem: String?
    public private(set) var selected: String?
    public var tab: Tab = .builds
    public private(set) var states: [String: HostedState] = [:]
    public private(set) var stateProblems: [String: String] = [:]
    public private(set) var settings: PublishSettings
    public private(set) var scans: [String: ScanState] = [:]
    private var scanGenerations: [String: Int] = [:]
    public private(set) var upload: Upload?
    private var uploadTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    /// Stable releases asked for and not live or failed yet, by key, with when they were asked.
    public private(set) var stableRequests: [String: (release: StableRelease, asked: Date)] = [:]
    /// Failed builds whose "OK" was clicked.
    public private(set) var dismissed: Set<String> = []
    public private(set) var busy: Set<String> = []
    public private(set) var installing: Set<String> = []
    public var banner: Banner?
    public var draft: Draft?
    public private(set) var repos: [String: GitHubRepoList] = [:]
    public private(set) var repoProblems: [String: String] = [:]
    /// When GitHub was last offered to be connected in the browser, to look again on return.
    public private(set) var connectingGitHub = false
    private var watchTask: Task<Void, Never>?
    /// What was already announced, so a build is announced once.
    private var announced: Set<String> = []
    private var started = false

    init(app: AppModel, tokens: AccountTokenStore) {
        self.app = app
        self.tokens = tokens
        settings = PublishSettings.load(from: app.root)
    }

    var l: Localizer { app.l }
    var client: PublishClient { PublishClient(site: app.site, token: token, session: session) }

    public var isSignedIn: Bool { if case .signedIn = account { true } else { false } }

    public var accountInfo: GizletAccount? { if case .signedIn(let info) = account { info } else { nil } }

    // MARK: Start

    /// Reads the sign-in from the keychain, then the account's gizlets, and goes on with an upload cut short.
    public func start() {
        guard !started else { return }
        started = true
        token = tokens.read()
        guard token != nil else {
            account = .signedOut
            return
        }
        Task { await refreshAccount() }
    }

    private func refreshAccount() async {
        let generation = accountGeneration
        await app.ensureSiteReady()
        do {
            let info = try await client.me()
            guard generation == accountGeneration else { return }
            account = .signedIn(info)
            await loadGizlets()
            guard generation == accountGeneration else { return }
            resumePending()
        } catch let error as PublishAPIError where error.status == 401 {
            guard generation == accountGeneration else { return }
            signedOutByServer()
        } catch {
            guard generation == accountGeneration else { return }
            // Offline: keep the token, show what can be shown, and try again on the page.
            if case .unknown = account { account = .signedIn(GizletAccount(name: nil, handle: nil)) }
            listProblem = l.publishError(error)
            resumePending()
        }
    }

    // MARK: Account

    /// Starts the device flow: opens the current site's `/device` page with the code filled in, and waits.
    public func signIn() {
        signInTask?.cancel()
        signInProblem = nil
        accountGeneration += 1
        let generation = accountGeneration
        signInTask = Task {
            await app.ensureSiteReady()
            do {
                let code = try await client.deviceCode()
                account = .authorizing(code)
                open(code.browserURL)
                let token = try await DeviceFlow.waitForToken(code, client: client)
                guard generation == accountGeneration else { return }
                try tokens.write(token)
                self.token = token
                let info = try await client.me()
                guard generation == accountGeneration else { return }
                account = .signedIn(info)
                app.log.record("Signed in to gizlet.io as \(info.handle ?? "?").")
                banner = Banner(kind: .success, text: l("Signed in as \(info.displayName).", "已登录 \(info.displayName)。", "\(info.displayName) としてサインインしました。", "已登入 \(info.displayName)。"))
                await loadGizlets()
                resumePending()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, generation == accountGeneration else { return }
                if case .signedIn = account {} else { account = .signedOut }
                signInProblem = l.publishError(error)
            }
        }
    }

    public func cancelSignIn() {
        accountGeneration += 1
        signInTask?.cancel()
        signInTask = nil
        account = .signedOut
    }

    public func reopenBrowser() {
        if case .authorizing(let code) = account { open(code.browserURL) }
    }

    /// Forgets the token. An upload in progress stops; what was sent is kept and goes on after signing in again.
    public func signOut() {
        accountGeneration += 1
        signInTask?.cancel()
        uploadTask?.cancel()
        resumeTask?.cancel()
        watchTask?.cancel()
        watchTask = nil
        tokens.delete()
        token = nil
        account = .signedOut
        upload = nil
        gizlets = []
        gizletsLoaded = false
        states = [:]
        scans = [:]
        repos = [:]
        stableRequests = [:]
        selected = nil
        draft = nil
        banner = nil
        app.log.record("Signed out of gizlet.io.")
    }

    /// The server no longer takes the token: it was revoked or expired.
    private func signedOutByServer() {
        signOut()
        signInProblem = l("The sign-in has expired; sign in again.", "登录已失效，再登录一次。", "サインインの有効期限が切れました。もう一度サインインしてください。", "登入已失效，再登入一次。")
    }

    /// Handles an error of a request: a token the server refuses signs out.
    private func failed(_ error: Error) -> Bool {
        if let error = error as? PublishAPIError, error.status == 401 {
            signedOutByServer()
            return true
        }
        return false
    }

    // MARK: Gizlets

    public func loadGizlets(select key: String? = nil) async {
        guard token != nil else { return }
        let generation = accountGeneration
        do {
            let list = try await client.hostedGizlets()
            guard generation == accountGeneration else { return }
            gizlets = list
            gizletsLoaded = true
            listProblem = nil
            let wanted = key ?? selected ?? settings.selected
            let choice = gizlets.first { $0.repo == wanted }?.repo ?? gizlets.first?.repo
            if let choice { await select(choice) } else { selected = nil }
        } catch {
            guard generation == accountGeneration else { return }
            if failed(error) { return }
            listProblem = l.publishError(error)
        }
    }

    public var current: HostedGizlet? { gizlets.first { $0.repo == selected } }
    public var currentState: HostedState? { selected.flatMap { states[$0] } }

    public func select(_ key: String) async {
        let changed = selected != key
        selected = key
        if settings.selected != key {
            settings.selected = key
            saveSettings()
        }
        if changed { tab = .builds }
        await loadState(key)
        if scans[key] == nil || scans[key] == .noFolder { scan(key) }
    }

    /// Loads the page again: the list, the state and the project.
    public func refresh() async {
        if case .unknown = account { return }
        if accountInfo?.handle == nil, token != nil { await refreshAccount(); return }
        await loadGizlets()
        if let selected { scan(selected) }
    }

    /// Reads a gizlet's state, and announces builds and stable releases that finished since.
    public func loadState(_ key: String) async {
        guard let repo = StoreRepo(key), token != nil else { return }
        let generation = accountGeneration
        do {
            let state = try await client.state(repo)
            guard generation == accountGeneration else { return }
            let before = states[key]
            states[key] = state
            stateProblems[key] = nil
            announce(state, before: before)
            if gizlets.contains(where: { $0.repo == key }) == false, state.repo == key, selected == key {
                await loadGizlets(select: key)
            }
            if needsWatching(key) { watch() }
        } catch {
            guard generation == accountGeneration else { return }
            if failed(error) { return }
            stateProblems[key] = l.publishError(error)
        }
    }

    // MARK: Watching

    private func needsWatching(_ key: String) -> Bool {
        if let upload, upload.repo == key, upload.phase == .checking { return true }
        if let request = stableRequests[key], Date().timeIntervalSince(request.asked) < 15 * 60 { return true }
        return states[key]?.builds.contains { $0.status == "checking" } ?? false
    }

    /// Asks for the state of every gizlet with a build or stable release being checked, every few seconds, until none is.
    private func watch() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            var waited: TimeInterval = 0
            while !Task.isCancelled {
                guard let keys = self.map({ model in Array(model.states.keys).filter(model.needsWatching) }), !keys.isEmpty else { break }
                let delay: TimeInterval = waited < 120 ? 3 : 10
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                waited += delay
                for key in keys { await self?.loadState(key) }
            }
            self?.watchTask = nil
        }
    }

    private func announce(_ state: HostedState, before: HostedState?) {
        let key = state.repo
        for build in state.builds where build.isReady || build.isFailed {
            let id = "\(key) \(build.id) \(build.status)"
            guard !announced.contains(id) else { continue }
            let mine = upload?.repo == key && upload?.build == build.build && !build.isStable
            let wasChecking = before?.builds.first { $0.id == build.id }.map(\.isPending) ?? false
            let stableAsked = build.isStable && stableRequests[key]?.release.tag == build.tag
            guard mine || wasChecking || stableAsked else { continue }
            announced.insert(id)
            if build.isStable {
                stableRequests[key] = nil
                if build.isReady {
                    say(.success, l("Stable \(build.version) is live. The next stable is \(state.version).", "正式版 \(build.version) 已上线。下一正式版是 \(state.version)。",
                                    "正式版 \(build.version) を公開しました。次の正式版は \(state.version) です。", "正式版 \(build.version) 已上線。下一正式版是 \(state.version)。"),
                        notify: true, page: state.shareURL)
                } else {
                    say(.failure, l("Stable \(build.version) did not pass the checks; the next stable is still \(state.version). You can publish another development build.",
                                    "正式版 \(build.version) 没通过检查，下一正式版还是 \(state.version)。可以换一个开发版再发。",
                                    "正式版 \(build.version) はチェックに通りませんでした。次の正式版は \(state.version) のままです。別の開発版を公開できます。",
                                    "正式版 \(build.version) 沒通過檢查，下一正式版還是 \(state.version)。可以換一個開發版再發。"), notify: true)
                }
            } else if build.isReady {
                say(.success, l("Build #\(build.build) is ready: \(build.tag).", "build #\(build.build) 已就绪：\(build.tag)。", "ビルド #\(build.build) の準備ができました：\(build.tag)。", "build #\(build.build) 已就緒：\(build.tag)。"),
                    notify: true, page: state.shareURL, installLink: installLink(state))
            } else {
                say(.failure, l.buildFailure(build), notify: true)
            }
            if mine {
                upload = nil
                app.log.record("Publish: build #\(build.build) of \(key) is \(build.status).")
            }
        }
        // A stable release that failed and was taken out of the list ends with the next version unchanged.
        if let request = stableRequests[key], !state.builds.contains(where: { $0.tag == request.release.tag }), before?.builds.contains(where: { $0.tag == request.release.tag }) == true {
            stableRequests[key] = nil
        }
    }

    private func say(_ kind: Banner.Kind, _ text: String, notify: Bool = false, page: URL? = nil, installLink: String? = nil) {
        banner = Banner(kind: kind, text: text, page: page, installLink: installLink)
        if notify { self.notify("Gizlet", text) }
    }

    // MARK: Links

    /// The short link, `https://<site>/<id>`, else the page.
    public func installLink(_ state: HostedState) -> String? {
        if let short = state.shortLink, !short.isEmpty { return app.site.origin.appendingPathComponent(short).absoluteString }
        return state.shareURL?.absoluteString
    }

    /// The short link as shown: `gizlet.io/k3x9`.
    public func shortLinkText(_ state: HostedState) -> String? {
        guard let short = state.shortLink, !short.isEmpty else { return nil }
        return "\(app.site.displaySite.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""))/\(short)"
    }

    /// Opens a page the server named, only over HTTPS (or the `GIZLET_MIRROR` origin).
    public func open(_ url: URL) {
        guard app.site.allows(url) else { return }
        openInBrowser(url)
    }

    public func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        banner = Banner(kind: .info, text: l("Copied.", "已复制。", "コピーしました。", "已複製。"))
    }

    // MARK: Project folders

    public func folder(for key: String) -> URL? { settings.folder(for: key) }

    /// Remembers `folder` as the project of `key` on this Mac, and scans it.
    public func setFolder(_ folder: URL, for key: String) {
        var project = settings.projects[key] ?? PublishSettings.Project(folder: folder.path)
        project.folder = folder.standardizedFileURL.path
        settings.projects[key] = project
        saveSettings()
        scan(key)
    }

    /// Scans `key`'s project folder: its `gizlet.toml` through `inspect`, then each file's sha256.
    public func scan(_ key: String) {
        guard let folder = settings.folder(for: key) else {
            scans[key] = .noFolder
            return
        }
        scanGenerations[key, default: 0] += 1
        let generation = scanGenerations[key]
        scans[key] = .scanning
        let appID = states[key]?.appID ?? gizlets.first { $0.repo == key }?.appID
        let client = client, scanner = scanner, l = l
        Task {
            let result: ScanState
            do {
                let toml = try GizletToml.read(in: folder)
                let inspect = try await client.inspect(toml)
                if let appID, !appID.isEmpty, inspect.appID != appID {
                    result = .failed(.idMismatch(inspect.appID))
                } else if let hosted = inspect.hosted, hosted.lowercased() != key.lowercased() {
                    result = .failed(.hostedMismatch(hosted))
                } else {
                    result = .ready(try await Task.detached { try scanner.scan(folder: folder, gizletToml: toml, inspect: inspect) }.value)
                }
            } catch PublishProjectError.noGizletToml {
                result = .failed(.noGizletToml)
            } catch {
                result = .failed(.other(l.publishError(error)))
            }
            guard scanGenerations[key] == generation else { return }
            scans[key] = result
        }
    }

    /// Whether the scan holds the same as the last build uploaded from this Mac, which
    /// was submitted (being checked, ready or failed) and is of the next version: that
    /// build's number. A build dropped before it was submitted, no longer kept, or of
    /// a version before New Version raised it, does not count.
    public func unchangedBuild(_ key: String, _ scan: ProjectScan) -> Int? {
        guard let project = settings.projects[key], project.lastFingerprint == scan.fingerprint, let build = project.lastBuild,
              let state = states[key],
              state.builds.contains(where: { !$0.isStable && $0.build == build && $0.baseVersion == state.version && ["checking", "ready", "failed"].contains($0.status) })
        else { return nil }
        return build
    }

    /// Whether the store files are the same as in the last build uploaded from this Mac, so none is sent.
    public func storeFilesUnchanged(_ key: String, _ scan: ProjectScan) -> Bool {
        guard let last = settings.projects[key]?.lastFiles, !scan.files.isEmpty else { return false }
        return Set(scan.files.map(\.sha256)).isSubset(of: Set(last))
    }

    // MARK: Uploading

    /// Opens a build of what the scan found, sends what the server does not have, and submits it.
    public func startUpload(_ key: String) {
        guard upload == nil, case .ready(let scan) = scans[key], scan.isComplete, let repo = StoreRepo(key) else { return }
        upload = Upload(repo: key, phase: .opening)
        banner = nil
        SystemNotification.requestPermission()
        uploadTask = Task { await runUpload(repo, scan: scan) }
    }

    private func runUpload(_ repo: StoreRepo, scan: ProjectScan) async {
        let key = repo.key
        do {
            let opened = try await client.openBuild(repo, gizletToml: scan.gizletToml, files: scan.buildFiles, packages: scan.buildPackages)
            let pending = try PendingUpload(opened: opened, repo: key, scan: scan)
            var project = settings.projects[key] ?? PublishSettings.Project(folder: scan.folder.path)
            project.lastBuild = opened.build
            project.lastFingerprint = scan.fingerprint
            project.lastFiles = scan.files.map(\.sha256)
            settings.projects[key] = project
            settings.pending = pending
            saveSettings()
            app.log.record("Publish: opened build #\(opened.build) of \(key); \(pending.blobs.count) of \(scan.files.count + scan.packages.count) files to send.")
            upload = Upload(repo: key, phase: .sending, pending: pending, build: opened.build, tag: opened.tag)
            await loadState(key)
            await send(pending)
        } catch is CancellationError {
            upload = nil
        } catch {
            endUpload(error, build: nil)
        }
    }

    private func send(_ pending: PendingUpload) async {
        let uploader = BuildUploader(client: client)
        do {
            let (_, submitted) = try await uploader.finish(pending, saved: { [weak self] upload in
                await self?.saved(upload)
            }, sending: { [weak self] platform, bytes in
                Task { @MainActor in self?.sending(platform, bytes) }
            })
            settings.pending = nil
            saveSettings()
            upload?.phase = .checking
            upload?.inFlight = [:]
            upload?.tag = submitted.tag
            app.log.record("Publish: submitted build #\(pending.build) of \(pending.repo).")
            await loadState(pending.repo)
            watch()
        } catch is CancellationError {
        } catch let error as PublishAPIError where error.isTransient {
            upload?.phase = .interrupted
            upload?.inFlight = [:]
            app.log.record("Publish: upload of build #\(pending.build) interrupted", error: error)
            scheduleResume()
        } catch {
            endUpload(error, build: pending.build)
        }
    }

    private func saved(_ pending: PendingUpload) {
        guard upload?.repo == pending.repo, upload?.build == pending.build else { return }
        upload?.pending = pending
        settings.pending = pending
        saveSettings()
    }

    private func sending(_ platform: String, _ bytes: UInt64) {
        guard upload?.phase == .sending else { return }
        let before = upload?.inFlight[platform] ?? 0
        // Progress is drawn once a megabyte moves, and when a part ends.
        guard bytes == 0 || bytes < before || bytes - before >= 1 << 20 else { return }
        upload?.inFlight[platform] = bytes
    }

    /// Ends an upload that cannot go on: the build it opened is dropped, so the same files may be uploaded again.
    /// One refused to this account is kept for the account it belongs to.
    private func endUpload(_ error: Error, build: Int?) {
        if failed(error) { return }
        let key = upload?.repo
        upload = nil
        if let error = error as? PublishAPIError, ["not_owner", "scope"].contains(error.code) {
            say(.failure, l.publishError(error))
            return
        }
        settings.pending = nil
        if let key, let build { forget(build, of: key) }
        saveSettings()
        app.log.record("Publish: upload\(build.map { " of build #\($0)" } ?? "") failed", error: error)
        let name = key.flatMap { key in states[key]?.name ?? gizlets.first { $0.repo == key }?.name }
        say(.failure, l.publishError(error, build: build, name: name, key: key), notify: build != nil)
        if let key {
            Task { await loadState(key) }
            if case PublishProjectError.fileChanged = error { scan(key) }
        }
    }

    /// Goes on with an interrupted upload now.
    public func resumeUpload() {
        guard let upload, upload.phase == .interrupted, let pending = upload.pending, token != nil else { return }
        resumeTask?.cancel()
        if pending.isExpired() {
            endUpload(PublishAPIError(status: 410, code: "build_expired", message: "expired"), build: pending.build)
            return
        }
        self.upload?.phase = .sending
        uploadTask = Task { await send(pending) }
    }

    /// Tries an interrupted upload again by itself, every 20 seconds and when the network comes back.
    private func scheduleResume() {
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled else { return }
            self?.resumeUpload()
        }
    }

    /// The network is back: an interrupted upload goes on.
    func networkReturned() {
        if upload?.phase == .interrupted { resumeUpload() }
    }

    /// Picks up the upload `publish.json` kept from before the Launcher quit or signed
    /// out, when it is one of this account's gizlets; another account's waits for it.
    private func resumePending() {
        guard upload == nil, let pending = settings.pending, token != nil, gizlets.contains(where: { $0.repo == pending.repo }) else { return }
        if pending.isExpired() {
            settings.pending = nil
            forget(pending.build, of: pending.repo)
            saveSettings()
            say(.failure, l.publishError(PublishAPIError(status: 410, code: "build_expired", message: "expired"), build: pending.build))
            return
        }
        upload = Upload(repo: pending.repo, phase: pending.submitted ? .checking : .interrupted, pending: pending, build: pending.build, tag: pending.tag)
        if pending.submitted {
            settings.pending = nil
            saveSettings()
            Task { await loadState(pending.repo); watch() }
        } else {
            resumeUpload()
        }
    }

    /// What the menu bar shows while an upload or check runs; nil when nothing does.
    public var statusLine: String? {
        if let upload {
            let build = upload.build.map { "#\($0)" } ?? ""
            switch upload.phase {
            case .opening:
                return l("Starting the upload…", "正在开始上传…", "アップロードを開始しています…", "正在開始上傳…")
            case .sending:
                let percent = Int((upload.fraction * 100).rounded(.down))
                return l("Uploading build \(build): \(percent)%", "上传 build \(build)：\(percent)%", "ビルド \(build) をアップロード中：\(percent)%", "上傳 build \(build)：\(percent)%")
            case .interrupted:
                return l("Upload interrupted; waiting for the connection…", "上传中断，等待网络…", "アップロード中断。接続を待っています…", "上傳中斷，等待網路…")
            case .checking:
                return l("Checking build \(build)…", "build \(build) 检查中…", "ビルド \(build) を確認中…", "build \(build) 檢查中…")
            }
        }
        if let request = stableRequests.values.first {
            let version = request.release.tag.hasPrefix("v") ? String(request.release.tag.dropFirst()) : request.release.tag
            return l("Checking stable \(version)…", "正式版 \(version) 检查中…", "正式版 \(version) を確認中…", "正式版 \(version) 檢查中…")
        }
        return nil
    }

    /// The upload's progress for the menu bar's percentage; nil when nothing is being sent.
    public var statusFraction: Double? {
        guard let upload, upload.phase == .opening || upload.phase == .sending else { return nil }
        return upload.fraction
    }

    // MARK: Builds

    public func dismiss(_ build: HostedBuild, of key: String) {
        dismissed.insert("\(key) \(build.id)")
    }

    public func isDismissed(_ build: HostedBuild, of key: String) -> Bool { dismissed.contains("\(key) \(build.id)") }

    /// Publishes a kept, ready development build as the next stable version.
    public func publishStable(_ build: HostedBuild, of key: String) async {
        guard let repo = StoreRepo(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        SystemNotification.requestPermission()
        do {
            let release = try await client.publishStable(repo, build: build.build)
            stableRequests[key] = (release, Date())
            app.log.record("Publish: stable \(release.tag) of \(key) from build #\(build.build).")
            await loadState(key)
            watch()
        } catch {
            if failed(error) { return }
            say(.failure, l.publishError(error, build: build.build))
            await loadState(key)
        }
    }

    /// Sets the next stable version; only higher is taken.
    public func setVersion(_ version: String, of key: String) async -> Bool {
        guard let repo = StoreRepo(key) else { return false }
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            let answer = try await client.setVersion(repo, version: version)
            say(.success, l("The next stable is now \(answer.version).", "下一正式版改成 \(answer.version)。", "次の正式版を \(answer.version) に変更しました。", "下一正式版改成 \(answer.version)。"))
            await loadState(key)
            return true
        } catch {
            if failed(error) { return false }
            say(.failure, l.publishError(error))
            return false
        }
    }

    /// Installs the newest development build on this Mac, on the dev channel, as the Store installs one.
    public func installLatestDev(of key: String) async {
        guard let state = states[key], let latest = state.latestDev, !installing.contains(key) else { return }
        installing.insert(key)
        defer { installing.remove(key) }
        do {
            _ = try await app.storeInstall(key, appID: state.appID, name: state.name, channel: .dev) { _, _ in }
            say(.success, l("Installed \(latest.tag) on this Mac from the dev channel.", "已按 dev 通道在这台 Mac 上安装 \(latest.tag)。",
                            "dev チャンネルで \(latest.tag) をこの Mac にインストールしました。", "已按 dev 通道在這台 Mac 上安裝 \(latest.tag)。"))
        } catch is CancellationError {
        } catch {
            say(.failure, l.describe(error))
        }
    }

    // MARK: GitHub

    public func loadRepos(_ key: String, matching words: String = "") async {
        let generation = accountGeneration
        do {
            let list = try await client.githubRepos(matching: words)
            guard generation == accountGeneration else { return }
            repos[key] = list
            repoProblems[key] = nil
            if repos[key]?.linked == true { connectingGitHub = false }
        } catch is CancellationError {
        } catch {
            guard generation == accountGeneration else { return }
            if failed(error) { return }
            repoProblems[key] = l.publishError(error)
        }
    }

    /// Opens the account page on the current site, where GitHub is connected.
    public func connectGitHub() {
        connectingGitHub = true
        openInBrowser(URL(string: app.site.origin.absoluteString + "/account#profile") ?? app.site.origin)
    }

    public func bind(_ repo: String, to key: String) async {
        guard let hosted = StoreRepo(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            _ = try await client.bindGitHub(hosted, repo: repo)
            say(.success, l("Bound \(repo).", "已绑定 \(repo)。", "\(repo) を連携しました。", "已綁定 \(repo)。"))
            await loadState(key)
        } catch {
            if failed(error) { return }
            let problem = error as? PublishAPIError
            say(.failure, l.publishError(error))
            if let install = problem?.installURL { banner?.page = install }
        }
    }

    public func unbind(_ key: String) async {
        guard let hosted = StoreRepo(key) else { return }
        let repo = states[key]?.github?.shortName ?? ""
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            try await client.unbindGitHub(hosted)
            say(.success, l("Unbound \(repo).", "已解除和 \(repo) 的绑定。", "\(repo) との連携を解除しました。", "已解除和 \(repo) 的綁定。"))
            await loadState(key)
            await loadRepos(key)
        } catch {
            if failed(error) { return }
            say(.failure, l.publishError(error))
        }
    }

    // MARK: Deleting

    public func delete(_ key: String, confirm slug: String) async -> Bool {
        guard let repo = StoreRepo(key) else { return false }
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            try await client.delete(repo, confirm: slug)
            settings.projects[key] = nil
            if settings.selected == key { settings.selected = nil }
            saveSettings()
            states[key] = nil
            scans[key] = nil
            selected = nil
            app.log.record("Publish: deleted \(key).")
            say(.info, l("Deleted \(key).", "已删除 \(key)。", "\(key) を削除しました。", "已刪除 \(key)。"))
            await loadGizlets()
            return true
        } catch {
            if failed(error) { return false }
            say(.failure, l.publishError(error))
            return false
        }
    }

    // MARK: New gizlet

    public func newGizlet() {
        draft = Draft()
    }

    /// Reads the folder's `gizlet.toml` through `inspect`, for the new-gizlet dialog.
    public func readDraftFolder(_ folder: URL) {
        var draft = Draft(folder: folder.standardizedFileURL)
        draft.writeHosted = self.draft?.writeHosted ?? true
        draft.reading = true
        self.draft = draft
        Task {
            var next = draft
            next.reading = false
            do {
                let toml = try GizletToml.read(in: folder)
                let inspect = try await client.inspect(toml)
                next.gizletToml = toml
                next.inspect = inspect
                next.slug = Self.suggestedSlug(folder: folder, inspect: inspect)
                if let mine = gizlets.first(where: { $0.repo == inspect.hosted || (!$0.appID.isEmpty && $0.appID == inspect.appID) }) {
                    next.existing = mine.repo
                }
            } catch {
                next.problem = l.publishError(error)
                next.needsOtherFolder = true
            }
            guard self.draft?.folder == next.folder else { return }
            self.draft = next
        }
    }

    /// The folder's `hosted` slug, else its name in the characters a slug takes, else the id's last part.
    static func suggestedSlug(folder: URL, inspect: HostedInspect) -> String {
        if let hosted = inspect.hosted.flatMap(StoreRepo.init), hosted.isHosted { return hosted.name }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
        var name = String(folder.lastPathComponent.lowercased().map { allowed.contains($0) ? $0 : "-" }.prefix(100))
        while name.contains("--") { name = name.replacingOccurrences(of: "--", with: "-") }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if StoreRepo.isValidSlug(name) { return name }
        return String(inspect.appID.split(separator: ".").last ?? "")
    }

    /// The folder belongs to one of this account's gizlets: remember it there instead.
    public func useDraftFolderForExisting() async {
        guard let draft, let folder = draft.folder, let key = draft.existing else { return }
        self.draft = nil
        setFolder(folder, for: key)
        await select(key)
    }

    public func createFromDraft() async {
        guard var draft, let inspect = draft.inspect, let folder = draft.folder, StoreRepo.isValidSlug(draft.slug), !draft.creating else { return }
        draft.creating = true
        draft.problem = nil
        self.draft = draft
        let version = inspect.version.flatMap { GizletVersion.isPlain($0) ? $0 : nil }
        do {
            let state = try await client.create(.init(slug: draft.slug, id: inspect.appID, name: inspect.name, version: version))
            let key = state.repo
            states[key] = state
            settings.projects[key] = PublishSettings.Project(folder: folder.path)
            settings.selected = key
            saveSettings()
            var wrote = false
            var problem: String?
            if draft.writeHosted {
                do {
                    try GizletToml.writeHosted(key, in: folder)
                    wrote = true
                } catch {
                    problem = l.publishError(error)
                }
            }
            app.log.record("Publish: created \(key)\(wrote ? " and wrote hosted into gizlet.toml" : "").")
            self.draft = nil
            await loadGizlets(select: key)
            if let problem {
                say(.failure, l("Created \(key), but gizlet.toml could not be changed: \(problem)", "已建立 \(key)，但改不了 gizlet.toml：\(problem)",
                                "\(key) を作成しましたが、gizlet.toml を変更できませんでした：\(problem)", "已建立 \(key)，但改不了 gizlet.toml：\(problem)"))
            } else if wrote {
                say(.success, l("Created \(key) and wrote hosted into gizlet.toml.", "已建立 \(key)，并把 hosted 写进了 gizlet.toml。",
                                "\(key) を作成し、gizlet.toml に hosted を書き込みました。", "已建立 \(key)，並把 hosted 寫進了 gizlet.toml。"))
            } else {
                say(.success, l("Created \(key).", "已建立 \(key)。", "\(key) を作成しました。", "已建立 \(key)。"))
            }
        } catch {
            if failed(error) { return }
            draft.creating = false
            draft.problem = l.publishError(error, slug: draft.slug, appID: inspect.appID)
            draft.needsOtherFolder = (error as? PublishAPIError).map { ["id_taken", "bad_id", "bad_toml"].contains($0.code) } ?? false
            if self.draft?.folder == draft.folder { self.draft = draft }
        }
    }

    // MARK: Settings

    /// Forgets what `build` held, when it was the last one from this Mac and was dropped before it was submitted.
    private func forget(_ build: Int, of key: String) {
        guard settings.projects[key]?.lastBuild == build else { return }
        settings.projects[key]?.lastFingerprint = nil
        settings.projects[key]?.lastFiles = nil
    }

    private func saveSettings() {
        do {
            try settings.save(to: app.root)
        } catch {
            app.log.record("Could not save publish.json", error: error)
        }
    }
}

extension GizletVersion {
    /// `X.Y.Z` with numbers only, as a hosted gizlet's next version is.
    static func isPlain(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isASCIIDigit) }
    }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

/// System notifications of the Launcher, posted only from the app bundle: a
/// development build run from SwiftPM, and tests, have none.
@MainActor
enum SystemNotification {
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    /// Asks once, when an upload or stable release starts, so the first notification can show.
    static func requestPermission() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
