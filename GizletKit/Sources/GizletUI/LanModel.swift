import AppKit
import Foundation
import GizletCore
import Observation

/// Coordinates the bundled `gizlet-lan` LaunchDaemon (`io.gizlet.lan.plist`), syncs the signed-in
/// Gizlet account token + site origin over `/var/run/gizlet-lan/lan.sock`, mints one-time
/// `127.0.0.1` Dashboard URLs, and forwards discovered Virtual LAN handheld `(lan_key, 10.199.0.x)`
/// pairs into `RemoteModel`.
///
/// Strictly follows `AppModel`'s lazy-start rule: `init` performs no I/O, timers, or SMAppService calls.
@MainActor @Observable
public final class LanModel {
    unowned let app: AppModel
    var makeClient: @Sendable () -> LanClient = { LanClient() }
    var readRegistration: @Sendable () -> LanDaemonRegistration = { LanServiceControl.status() }
    var registerService: @Sendable () throws -> Void = { try LanServiceControl.register() }
    var openLoginItems: @MainActor () -> Void = { LanServiceControl.openLoginItemsSettings() }
    var openInBrowser: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }

    public private(set) var registration: LanDaemonRegistration = .notRegistered
    public private(set) var daemonReachable = false
    public private(set) var status = LanDaemonStatus()
    public private(set) var dashboardURL: URL?
    public private(set) var lastError: String?
    public private(set) var busy = false

    private var started = false
    private var pollTask: Task<Void, Never>?
    private var lastSyncedSignature: String?
    private var refreshInFlight = false
    private var refreshQueued = false
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []

    init(app: AppModel) {
        self.app = app
    }

    func start() {
        guard !started else { return }
        started = true
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refreshOnce()
                let intervalNs: UInt64 = (self.app.section == .lan || self.status.isActive)
                    ? 4_000_000_000
                    : 15_000_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    public func pageOpened() {
        // Leaving Virtual LAN tears down the WKWebView and its nonPersistent cookie store, so
        // always discard any previously consumed launch URL and mint a fresh one-time token.
        dashboardURL = nil
        Task {
            await refreshOnce()
            if daemonReachable {
                await reloadDashboard()
            }
        }
    }

    func accountDidChange() {
        lastSyncedSignature = nil
        guard started || refreshInFlight else { return }
        Task { await refreshOnce() }
    }

    func siteDidChange() {
        lastSyncedSignature = nil
        guard started || refreshInFlight else { return }
        Task { await refreshOnce() }
    }

    public func enableDaemon() {
        busy = true
        lastError = nil
        let reg = registerService
        let readReg = readRegistration
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try reg() }.value
                registration = await Task.detached { readReg() }.value
                try? await Task.sleep(nanoseconds: 600_000_000)
                await refreshOnce()
                if daemonReachable {
                    await reloadDashboard()
                }
            } catch {
                registration = await Task.detached { readReg() }.value
                lastError = error.localizedDescription
            }
            busy = false
        }
    }

    public func openSystemSettings() {
        openLoginItems()
    }

    public func reloadDashboard() async {
        guard daemonReachable else { return }
        if let url = await mintDashboardURL() {
            dashboardURL = url
        }
    }

    public func openDashboardInBrowser() {
        Task {
            if let url = await mintDashboardURL() {
                openInBrowser(url)
            }
        }
    }

    func mintDashboardURL() async -> URL? {
        let client = makeClient()
        let isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let theme = isDark ? "dark" : "light"
        let lang = dashboardLangCode()
        do {
            let launch = try await Task.detached(priority: .userInitiated) {
                try client.dashboardToken()
            }.value
            var comps = URLComponents(string: launch.url)
            var items = comps?.queryItems ?? []
            items.append(URLQueryItem(name: "theme", value: theme))
            items.append(URLQueryItem(name: "lang", value: lang))
            comps?.queryItems = items
            return comps?.url
        } catch {
            lastError = String(describing: error)
            return nil
        }
    }

    private func dashboardLangCode() -> String {
        switch app.l.language {
        case .chinese: return "zh-CN"
        case .traditionalChinese: return "zh-TW"
        case .japanese: return "ja"
        default: return "en"
        }
    }

    public func refreshOnce() async {
        if refreshInFlight {
            refreshQueued = true
            await withCheckedContinuation { continuation in
                refreshWaiters.append(continuation)
            }
            return
        }
        refreshInFlight = true
        defer {
            refreshInFlight = false
            let waiters = refreshWaiters
            refreshWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        repeat {
            refreshQueued = false
            await performRefreshStep()
        } while refreshQueued
    }

    private func performRefreshStep() async {
        let readReg = readRegistration
        registration = await Task.detached { readReg() }.value

        let client = makeClient()
        let token = app.publishModel.sessionToken
        let apiBase = app.site.origin.absoluteString
        let acct: GizletAccount? = if case .signedIn(let info) = app.publishModel.account { info } else { nil }
        let sig = token.map { "\($0)|\(apiBase)|\(acct?.id ?? "")|\(acct?.handle ?? "")" } ?? "signed_out"

        do {
            let nextStatus: LanDaemonStatus = try await Task.detached(priority: .utility) {
                if let token, !token.isEmpty {
                    return try client.authSync(token: token, apiBase: apiBase, userID: acct?.id, handle: acct?.handle)
                }
                let st = try client.status()
                if st.signedIn {
                    return try client.authClear()
                }
                return st
            }.value
            daemonReachable = true
            lastError = nil
            lastSyncedSignature = sig
            status = nextStatus
            app.remoteModel?.updateVirtualLanPeers(nextStatus.peerAddressesByLanKey)
            if app.section == .lan && dashboardURL == nil {
                await reloadDashboard()
            }
        } catch {
            daemonReachable = false
            dashboardURL = nil
            status = LanDaemonStatus()
            app.remoteModel?.updateVirtualLanPeers([:])
            if lastSyncedSignature != nil {
                lastSyncedSignature = nil
            }
        }
    }
}
