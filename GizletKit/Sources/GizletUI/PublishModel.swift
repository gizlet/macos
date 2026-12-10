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
    /// Gizlets whose kept upload this account was refused: it waits for the account it belongs to.
    private var refused: Set<String> = []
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
    /// The stable release asked for from this Mac, by key, with when: only to announce how it
    /// ended, and to keep asking until the server lists it. Whether one is being checked comes
    /// from the server's list (`stableBusy`), and this is cleared on every ready or failed answer.
    private var stableAsked: [String: (tag: String, asked: Date)] = [:]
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
    private var watchID = UUID()
    /// Seconds between two reads of a build being checked, doubled after each failed read, up to a minute.
    var pollInterval: TimeInterval = 3
    /// Reads of a gizlet's state that failed in a row, for backing off.
    private var readFailures: [String: Int] = [:]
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

    /// Who a request is made for: the sign-in it belongs to, and a client holding that sign-in's
    /// token. An answer that comes back after a sign-out or another sign-in is dropped, and what
    /// would follow it is not sent, so no request goes out with another account's token.
    struct Caller: Sendable {
        let generation: Int
        let client: PublishClient
    }

    private func currentCaller() -> Caller { Caller(generation: accountGeneration, client: client) }
    private func isCurrent(_ caller: Caller) -> Bool { caller.generation == accountGeneration }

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

    /// Reads the account, then its gizlets, which goes on with an upload kept from before.
    private func refreshAccount() async {
        let generation = accountGeneration
        await app.ensureSiteReady()
        guard generation == accountGeneration else { return }
        let caller = currentCaller()
        do {
            let info = try await caller.client.me()
            guard isCurrent(caller) else { return }
            let wasSignedIn = isSignedIn
            account = .signedIn(info)
            // The same sign-in read again (after being offline) keeps the handhelds' connections.
            if wasSignedIn { app.remoteModel?.accountConfirmed() } else { app.remoteModel?.accountChanged() }
            await loadGizlets()
        } catch let error as PublishAPIError where error.status == 401 {
            guard isCurrent(caller) else { return }
            signedOutByServer()
        } catch {
            guard isCurrent(caller) else { return }
            // Offline: keep the token and show what can be shown; the page, or the network coming back, tries again.
            if case .unknown = account {
                account = .signedIn(GizletAccount(name: nil, handle: nil))
                app.remoteModel?.accountChanged()
            }
            listProblem = l.publishError(error)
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
            guard generation == accountGeneration else { return }
            let client = self.client
            do {
                let code = try await client.deviceCode()
                guard generation == accountGeneration else { return }
                account = .authorizing(code)
                open(code.browserURL)
                let token = try await DeviceFlow.waitForToken(code, client: client)
                guard generation == accountGeneration else { return }
                let info = try await client.signedIn(token).me()
                guard generation == accountGeneration else { return }
                try tokens.write(token)
                self.token = token
                account = .signedIn(info)
                app.remoteModel?.accountChanged()
                app.log.record("Signed in to gizlet.io as \(info.handle ?? "?").")
                banner = Banner(kind: .success, text: l("Signed in as \(info.displayName).", "已登录 \(info.displayName)。", "\(info.displayName) としてサインインしました。", "已登入 \(info.displayName)。"))
                // Its gizlets, and an upload of one of them kept from before, which goes on.
                await loadGizlets()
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
        stableAsked = [:]
        readFailures = [:]
        refused = []
        selected = nil
        draft = nil
        banner = nil
        app.remoteModel?.accountChanged()
        app.log.record("Signed out of gizlet.io.")
    }

    /// gizlet.io refused the token in a request made elsewhere (the Handhelds page): signs out as here.
    func refusedByServer() {
        guard isSignedIn else { return }
        signedOutByServer()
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

    /// Reads the account's gizlets. Once they are known, an upload of one of them kept from
    /// before (the Launcher quit, a sign-out or the connection dropped) goes on.
    public func loadGizlets(select key: String? = nil) async {
        guard token != nil else { return }
        let caller = currentCaller()
        do {
            let list = try await caller.client.hostedGizlets()
            guard isCurrent(caller) else { return }
            gizlets = list
            gizletsLoaded = true
            listProblem = nil
            let wanted = key ?? selected ?? settings.selected
            let choice = gizlets.first { $0.repo == wanted }?.repo ?? gizlets.first?.repo
            if let choice { await select(choice) } else { selected = nil }
            guard isCurrent(caller) else { return }
            resumePending()
        } catch {
            guard isCurrent(caller) else { return }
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
        let generation = accountGeneration
        await loadState(key)
        guard generation == accountGeneration else { return }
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
        let caller = currentCaller()
        do {
            let state = try await caller.client.state(repo)
            guard isCurrent(caller) else { return }
            let before = states[key]
            states[key] = state
            stateProblems[key] = nil
            announce(state, before: before)
            readFailures[key] = nil
            // A submitted upload whose build is no longer listed (dropped or cleaned up) makes way for the next.
            if let upload, upload.repo == key, upload.phase == .checking, let build = upload.build,
               !state.builds.contains(where: { !$0.isStable && $0.build == build }) {
                if settings.uploads[key]?.build == build {
                    settings.uploads[key] = nil
                    saveSettings()
                }
                self.upload = nil
                resumePending()
            }
            if gizlets.contains(where: { $0.repo == key }) == false, state.repo == key, selected == key {
                await loadGizlets(select: key)
            }
            watch()
        } catch {
            guard isCurrent(caller) else { return }
            if failed(error) { return }
            stateProblems[key] = l.publishError(error)
            readFailures[key, default: 0] += 1
            // A gizlet that is gone or not this account's will never say how its build ended: the next upload goes on.
            if let error = error as? PublishAPIError, ["not_found", "not_owner", "scope"].contains(error.code),
               let upload, upload.repo == key, upload.phase == .checking {
                if error.code == "not_found", let build = upload.build, settings.uploads[key]?.build == build {
                    settings.uploads[key] = nil
                    saveSettings()
                } else if ["not_owner", "scope"].contains(error.code) {
                    refused.insert(key)
                }
                self.upload = nil
                resumePending()
            }
            // Any other failed read is asked again, later each time.
            watch()
        }
    }

    // MARK: Watching

    /// Whether a stable release of `key` is being written and checked, as the server lists it.
    public func stableBusy(_ key: String) -> Bool { states[key]?.stableInProgress != nil }

    private func needsWatching(_ key: String) -> Bool {
        if let upload, upload.repo == key, upload.phase == .checking { return true }
        if let asked = stableAsked[key], Date().timeIntervalSince(asked.asked) < 15 * 60 { return true }
        guard let state = states[key] else { return false }
        return state.stableInProgress != nil || state.builds.contains { $0.status == "checking" }
    }

    /// The gizlets to keep asking about: the one whose submitted upload is being checked, whichever
    /// is shown and whether or not its state could be read yet, and every one with a build or stable
    /// release being checked.
    private var watchedKeys: [String] {
        var keys = Set(states.keys).union(stableAsked.keys).filter(needsWatching)
        if let upload, upload.phase == .checking { keys.insert(upload.repo) }
        return keys.sorted()
    }

    /// How long to wait before asking again: `pollInterval`, longer after two minutes, and doubled
    /// for each read in a row that failed, up to a minute.
    private func watchDelay(waited: TimeInterval, keys: [String]) -> TimeInterval {
        let base = waited < 120 ? pollInterval : pollInterval * 10 / 3
        let failures = keys.map { readFailures[$0] ?? 0 }.max() ?? 0
        return min(60, base * pow(2, Double(min(failures, 5))))
    }

    /// Asks for the state of every gizlet in `watchedKeys`, until none is left: a failed read is
    /// asked again, later each time, so a build is followed until it is ready or failed.
    private func watch() {
        guard watchTask == nil, !watchedKeys.isEmpty else { return }
        let id = UUID()
        watchID = id
        watchTask = Task { [weak self] in
            var waited: TimeInterval = 0
            while !Task.isCancelled {
                guard let keys = self?.watchedKeys, !keys.isEmpty, let delay = self?.watchDelay(waited: waited, keys: keys) else { break }
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { break }
                waited += delay
                for key in keys { await self?.loadState(key) }
            }
            if self?.watchID == id { self?.watchTask = nil }
        }
    }

    private func announce(_ state: HostedState, before: HostedState?) {
        let key = state.repo
        var freed = false
        // A build or stable release being checked (again: a stable version can be tried once more after
        // it failed) is announced when it ends, even if the same one was announced before.
        for build in state.builds where build.isPending || build.role == "pending" {
            announced = announced.filter { !$0.hasPrefix("\(key) \(build.id) ") }
        }
        for build in state.builds where build.isReady || build.isFailed {
            let asked = build.isStable && stableAsked[key]?.tag == build.tag
            // Every ready or failed answer ends the stable release asked for, announced already or not.
            if asked { stableAsked[key] = nil }
            let id = "\(key) \(build.id) \(build.status)"
            guard !announced.contains(id) else { continue }
            let mine = upload?.repo == key && upload?.build == build.build && !build.isStable
            let wasChecking = before?.builds.first { $0.id == build.id }.map { $0.isPending || $0.role == "pending" } ?? false
            guard mine || wasChecking || asked else { continue }
            announced.insert(id)
            if build.isStable {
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
                if settings.uploads[key]?.build == build.build {
                    settings.uploads[key] = nil
                    saveSettings()
                }
                upload = nil
                freed = true
                app.log.record("Publish: build #\(build.build) of \(key) is \(build.status).")
            }
        }
        // The next gizlet's upload goes on once this one's build is checked.
        if freed { resumePending() }
        // A stable release that failed and was taken out of the list ends with the next version unchanged.
        if let asked = stableAsked[key], !state.builds.contains(where: { $0.tag == asked.tag }), before?.builds.contains(where: { $0.tag == asked.tag }) == true {
            stableAsked[key] = nil
        }
    }

    func say(_ kind: Banner.Kind, _ text: String, notify: Bool = false, page: URL? = nil, installLink: String? = nil) {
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
        let caller = currentCaller()
        let client = caller.client, scanner = scanner, l = l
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
            guard isCurrent(caller), scanGenerations[key] == generation else { return }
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

    /// The upload of `key` kept for later: cut short, or waiting for another gizlet's to finish.
    public func savedUpload(_ key: String) -> PendingUpload? { settings.uploads[key] }

    /// Opens a build of what the scan found, sends what the server does not have, and submits it.
    /// A gizlet with an upload kept from before goes on with that one instead.
    public func startUpload(_ key: String) {
        guard upload == nil, token != nil, let repo = StoreRepo(key) else { return }
        if settings.uploads[key] != nil, !refused.contains(key) {
            resumePending()
            return
        }
        guard case .ready(let scan) = scans[key], scan.isComplete else { return }
        let caller = currentCaller()
        upload = Upload(repo: key, phase: .opening)
        banner = nil
        SystemNotification.requestPermission()
        uploadTask = Task { await runUpload(repo, scan: scan, as: caller) }
    }

    private func runUpload(_ repo: StoreRepo, scan: ProjectScan, as caller: Caller) async {
        let key = repo.key
        do {
            let opened = try await caller.client.openBuild(repo, gizletToml: scan.gizletToml, files: scan.buildFiles, packages: scan.buildPackages)
            guard isCurrent(caller) else { return }
            let pending = try PendingUpload(opened: opened, repo: key, scan: scan)
            var project = settings.projects[key] ?? PublishSettings.Project(folder: scan.folder.path)
            project.lastBuild = opened.build
            project.lastFingerprint = scan.fingerprint
            project.lastFiles = scan.files.map(\.sha256)
            settings.projects[key] = project
            settings.uploads[key] = pending
            saveSettings()
            app.log.record("Publish: opened build #\(opened.build) of \(key); \(pending.blobs.count) of \(scan.files.count + scan.packages.count) files to send.")
            upload = Upload(repo: key, phase: .sending, pending: pending, build: opened.build, tag: opened.tag)
            await loadState(key)
            guard isCurrent(caller) else { return }
            await send(pending, as: caller)
        } catch is CancellationError {
            if isCurrent(caller), upload?.repo == key { upload = nil }
        } catch {
            guard isCurrent(caller) else { return }
            endUpload(error, key: key, build: nil)
        }
    }

    /// Sends what is left of `pending` with the token of the sign-in it was started in, and submits it.
    private func send(_ pending: PendingUpload, as caller: Caller) async {
        let uploader = BuildUploader(client: caller.client)
        do {
            let (done, submitted) = try await uploader.finish(pending, saved: { [weak self] upload in
                await self?.saved(upload, as: caller)
            }, sending: { [weak self] platform, bytes in
                Task { @MainActor in self?.sending(platform, bytes, as: caller) }
            })
            guard isCurrent(caller) else { return }
            var checking = done
            checking.submitted = true
            checking.tag = submitted.tag
            settings.uploads[pending.repo] = checking
            saveSettings()
            upload?.pending = checking
            upload?.phase = .checking
            upload?.inFlight = [:]
            upload?.tag = submitted.tag
            app.log.record("Publish: submitted build #\(pending.build) of \(pending.repo).")
            await loadState(pending.repo)
            watch()
        } catch is CancellationError {
        } catch let error as PublishAPIError where error.isTransient {
            guard isCurrent(caller) else { return }
            upload?.phase = .interrupted
            upload?.inFlight = [:]
            app.log.record("Publish: upload of build #\(pending.build) interrupted", error: error)
            scheduleResume()
        } catch {
            guard isCurrent(caller) else { return }
            endUpload(error, key: pending.repo, build: pending.build)
        }
    }

    private func saved(_ pending: PendingUpload, as caller: Caller) {
        guard isCurrent(caller), upload?.repo == pending.repo, upload?.build == pending.build else { return }
        upload?.pending = pending
        settings.uploads[pending.repo] = pending
        saveSettings()
    }

    private func sending(_ platform: String, _ bytes: UInt64, as caller: Caller) {
        guard isCurrent(caller), upload?.phase == .sending else { return }
        let before = upload?.inFlight[platform] ?? 0
        // Progress is drawn once a megabyte moves, and when a part ends.
        guard bytes == 0 || bytes < before || bytes - before >= 1 << 20 else { return }
        upload?.inFlight[platform] = bytes
    }

    /// Ends an upload that cannot go on: the build it opened is dropped, so the same files may be
    /// uploaded again, and the next gizlet's upload goes on. One refused to this account is kept
    /// for the account it belongs to.
    private func endUpload(_ error: Error, key: String, build: Int?) {
        if failed(error) { return }
        if upload?.repo == key { upload = nil }
        if let error = error as? PublishAPIError, ["not_owner", "scope"].contains(error.code) {
            refused.insert(key)
            say(.failure, l.publishError(error))
            resumePending()
            return
        }
        if let build {
            if settings.uploads[key]?.build == build { settings.uploads[key] = nil }
            forget(build, of: key)
        }
        saveSettings()
        app.log.record("Publish: upload\(build.map { " of build #\($0)" } ?? "") failed", error: error)
        let name = states[key]?.name ?? gizlets.first { $0.repo == key }?.name
        say(.failure, l.publishError(error, build: build, name: name, key: key), notify: build != nil)
        Task { await loadState(key) }
        if case PublishProjectError.fileChanged = error { scan(key) }
        resumePending()
    }

    /// Goes on with an interrupted upload now.
    public func resumeUpload() {
        guard let upload, upload.phase == .interrupted, let pending = upload.pending, token != nil else { return }
        resumeTask?.cancel()
        if pending.isExpired() {
            endUpload(PublishAPIError(status: 410, code: "build_expired", message: "expired"), key: pending.repo, build: pending.build)
            return
        }
        self.upload?.phase = .sending
        let caller = currentCaller()
        uploadTask = Task { await send(pending, as: caller) }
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

    /// The network is back: an interrupted upload goes on, a build being checked is asked about at
    /// once, and an upload kept from before is picked up, reading the account and its gizlets first
    /// when they could not be read offline.
    func networkReturned() {
        guard token != nil else { return }
        if upload?.phase == .interrupted {
            resumeUpload()
            return
        }
        if let upload, upload.phase == .checking {
            readFailures[upload.repo] = nil
            Task { await loadState(upload.repo) }
            return
        }
        guard upload == nil, !settings.uploads.isEmpty, case .signedIn(let info) = account else { return }
        if info.handle == nil {
            Task { await refreshAccount() }
        } else if !gizletsLoaded {
            Task { await loadGizlets() }
        } else {
            resumePending()
        }
    }

    /// Goes on with an upload kept in `publish.json` (from before the Launcher quit, a sign-out
    /// or a dropped connection, or waiting for another gizlet's), once the account's gizlets are
    /// known: one at a time, and only of this account's gizlets; another account's waits for it.
    private func resumePending() {
        guard upload == nil, token != nil, gizletsLoaded else { return }
        let now = Date()
        let mine = settings.uploads.values
            .filter { saved in gizlets.contains { $0.repo == saved.repo } && !refused.contains(saved.repo) }
            .sorted { $0.repo < $1.repo }
        let expired = mine.filter { !$0.submitted && $0.isExpired(now: now) }
        for pending in expired {
            settings.uploads[pending.repo] = nil
            forget(pending.build, of: pending.repo)
            say(.failure, l.publishError(PublishAPIError(status: 410, code: "build_expired", message: "expired"), build: pending.build))
        }
        if !expired.isEmpty { saveSettings() }
        guard let pending = mine.first(where: { $0.submitted || !$0.isExpired(now: now) }) else { return }
        upload = Upload(repo: pending.repo, phase: pending.submitted ? .checking : .interrupted, pending: pending, build: pending.build, tag: pending.tag)
        if pending.submitted {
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
        if let stable = states.keys.sorted().lazy.compactMap({ self.states[$0]?.stableInProgress }).first {
            let version = stable.version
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
        let caller = currentCaller()
        do {
            let release = try await caller.client.publishStable(repo, build: build.build)
            guard isCurrent(caller) else { return }
            stableAsked[key] = (release.tag, Date())
            app.log.record("Publish: stable \(release.tag) of \(key) from build #\(build.build).")
            await loadState(key)
            guard isCurrent(caller) else { return }
            watch()
        } catch {
            guard isCurrent(caller) else { return }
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
        let caller = currentCaller()
        do {
            let answer = try await caller.client.setVersion(repo, version: version)
            guard isCurrent(caller) else { return false }
            say(.success, l("The next stable is now \(answer.version).", "下一正式版改成 \(answer.version)。", "次の正式版を \(answer.version) に変更しました。", "下一正式版改成 \(answer.version)。"))
            await loadState(key)
            return true
        } catch {
            guard isCurrent(caller) else { return false }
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
        let caller = currentCaller()
        do {
            let list = try await caller.client.githubRepos(matching: words)
            guard isCurrent(caller) else { return }
            repos[key] = list
            repoProblems[key] = nil
            if repos[key]?.linked == true { connectingGitHub = false }
        } catch is CancellationError {
        } catch {
            guard isCurrent(caller) else { return }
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
        let caller = currentCaller()
        do {
            _ = try await caller.client.bindGitHub(hosted, repo: repo)
            guard isCurrent(caller) else { return }
            say(.success, l("Bound \(repo).", "已绑定 \(repo)。", "\(repo) を連携しました。", "已綁定 \(repo)。"))
            await loadState(key)
        } catch {
            guard isCurrent(caller) else { return }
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
        let caller = currentCaller()
        do {
            try await caller.client.unbindGitHub(hosted)
            guard isCurrent(caller) else { return }
            say(.success, l("Unbound \(repo).", "已解除和 \(repo) 的绑定。", "\(repo) との連携を解除しました。", "已解除和 \(repo) 的綁定。"))
            await loadState(key)
            guard isCurrent(caller) else { return }
            await loadRepos(key)
        } catch {
            guard isCurrent(caller) else { return }
            if failed(error) { return }
            say(.failure, l.publishError(error))
        }
    }

    // MARK: Deleting

    public func delete(_ key: String, confirm slug: String) async -> Bool {
        guard let repo = StoreRepo(key) else { return false }
        busy.insert(key)
        defer { busy.remove(key) }
        let caller = currentCaller()
        do {
            try await caller.client.delete(repo, confirm: slug)
            guard isCurrent(caller) else { return false }
            settings.projects[key] = nil
            settings.uploads[key] = nil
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
            guard isCurrent(caller) else { return false }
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
        let caller = currentCaller()
        Task {
            var next = draft
            next.reading = false
            do {
                let toml = try GizletToml.read(in: folder)
                let inspect = try await caller.client.inspect(toml)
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
            guard isCurrent(caller), self.draft?.folder == next.folder else { return }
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
        let caller = currentCaller()
        do {
            let state = try await caller.client.create(.init(slug: draft.slug, id: inspect.appID, name: inspect.name, version: version))
            guard isCurrent(caller) else { return }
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
            guard isCurrent(caller) else { return }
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
            guard isCurrent(caller) else { return }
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
