import AppKit
import Foundation
import GizletCore
import Observation

/// The Virtual LAN page. The account's LANs come from gizlet.io and are managed with the same
/// gizlet.io calls the website makes. This computer only hosts LANs, never joins one: each LAN it
/// hosts is one `gizlet-lan host` process the privileged daemon (`io.gizlet.lan`) runs on its own
/// `10.199.n.0/24`, and its status page opens in the browser. The Launcher picks n per LAN.
/// Hosting is the user's to turn on and off, like a room on a game platform: nothing turns it on
/// at launch, and signing out or quitting turns it off.
///
/// Follows `AppModel`'s lazy-start rule: `init` does no I/O, starts no timers and touches no service.
@MainActor @Observable
public final class LanModel {
    public struct Note: Equatable, Identifiable {
        public enum Kind: Equatable { case success, failure }
        public let id = UUID()
        public var kind: Kind
        public var text: String
    }

    /// Someone asking to join a LAN the account owns.
    public struct Applicant: Identifiable, Equatable {
        public var gateway: LanGateway
        public var member: LanMember
        public var id: String { "\(gateway.id)/\(member.userID)" }
    }

    /// Weak: a task of this model can outlive the `AppModel` of a test.
    weak var app: AppModel?
    private var l: Localizer { app?.l ?? Localizer(language: .english) }
    private var publish: PublishModel? { app?.publishModel }

    // What the model reaches outside; tests replace these.
    var control = LanControl()
    var netStore: LanNetStore
    var readRegistration: @Sendable () -> LanDaemonRegistration = { LanServiceControl.status() }
    var registerService: @Sendable () throws -> Void = { try LanServiceControl.register() }
    var unregisterService: @Sendable () throws -> Void = { try LanServiceControl.unregister() }
    var openLoginItems: @MainActor () -> Void = { LanServiceControl.openLoginItemsSettings() }
    var openInBrowser: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    var fetchStatus: @Sendable (Int) async throws -> LanHostStatus = { try await LanHostStatus.fetch(port: $0) }
    var interfaceAddresses: @Sendable () -> [String] = { LanNets.interfaceAddresses() }
    var portFree: @Sendable (Int, Int32) -> Bool = { LanNets.isPortFree($0, type: $1) }
    var computerName: @Sendable () -> String? = { Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) }

    // The background service.
    public private(set) var registration: LanDaemonRegistration = .notRegistered
    public private(set) var daemonReachable = false
    /// A daemon older than `LanControl.minimumDaemonVersion` answers; it must restart before it can host.
    public private(set) var daemonOutdated = false
    public private(set) var serviceBusy = false
    public private(set) var serviceProblem: String?

    // The account's LANs on gizlet.io.
    public private(set) var gateways: [LanGateway] = []
    public private(set) var invites: [LanInvite] = []
    public private(set) var applications: [LanApplication] = []
    /// People asking to join each LAN the account owns.
    public private(set) var applicants: [String: [LanMember]] = [:]
    public private(set) var listLoaded = false
    public private(set) var listProblem: String?

    // What this computer hosts.
    public private(set) var hosts: [String: LanHost] = [:]
    public private(set) var statuses: [String: LanHostStatus] = [:]
    /// Where each LAN's switch is going while its `host_start` or `host_stop` is on the way.
    public private(set) var switching: [String: Bool] = [:]
    /// Why turning hosting on or off failed before the daemon listed anything.
    public private(set) var rowProblems: [String: String] = [:]
    public private(set) var nets: [String: Int] = [:]
    /// The LAN another computer hosts, while the page asks whether to take it over.
    public var takeover: LanGateway?

    // The members sheet.
    public var membersOf: String?
    public private(set) var members: [LanMember] = []
    public private(set) var membersLoaded = false
    public private(set) var membersProblem: String?

    public var note: Note?
    public private(set) var working = false

    @ObservationIgnored private var started = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var wakeRequested = false
    @ObservationIgnored private var nextListLoad = Date.distantPast
    @ObservationIgnored private var listRun: Task<Void, Never>?
    @ObservationIgnored private var listAgain = false
    /// Connection number whose daemon version has already been verified against `minimumDaemonVersion`.
    @ObservationIgnored private var verifiedConnection: Int?
    @ObservationIgnored private var netsLoaded = false
    @ObservationIgnored private var accountKey: String?
    @ObservationIgnored private var restartTried = false
    /// LANs started without taking over: a `host_conflict` asks whether to take them over.
    @ObservationIgnored private var askOnConflict: Set<String> = []
    @ObservationIgnored private var lastPeers: [String: String] = [:]
    /// Counts `host_start` and `host_stop` answers, so a reading of the daemon taken before one is dropped.
    @ObservationIgnored private var hostChanges = 0

    init(app: AppModel) {
        self.app = app
        netStore = LanNetStore(device: app.root.device)
    }

    func start() {
        guard !started else { return }
        started = true
        accountKey = publish?.sessionToken
        loadNetsIfNeeded()
        pollTask = Task { [weak self] in
            while let self, self.app != nil, !Task.isCancelled {
                await self.tick()
                await self.sleepUntilNextTick()
            }
        }
    }

    // MARK: What the page shows

    var pageVisible: Bool { app?.section == .lan }
    var isSignedIn: Bool { publish?.sessionToken != nil }

    public var ownedGateways: [LanGateway] { gateways.filter(\.isOwner) }
    public var joinedGateways: [LanGateway] { gateways.filter { !$0.isOwner } }
    public var hostingCount: Int { hosts.values.filter { $0.state == "starting" || $0.state == "running" }.count }
    public var devicesOnline: Int { statuses.values.reduce(0) { $0 + $1.peers.count } }
    public var isHostingAny: Bool { hosts.values.contains(where: \.isLive) || switching.values.contains(true) }

    public var waitingApplicants: [Applicant] {
        ownedGateways.flatMap { gateway in (applicants[gateway.id] ?? []).map { Applicant(gateway: gateway, member: $0) } }
    }

    public func gateway(_ id: String) -> LanGateway? { gateways.first { $0.id == id } }

    /// Whether the LAN's switch shows on.
    public func isOn(_ id: String) -> Bool {
        if let target = switching[id] { return target }
        guard let state = hosts[id]?.state else { return false }
        return state == "starting" || state == "running"
    }

    /// Whether the LAN is hosted on another computer, as far as gizlet.io knows.
    public func isHostedElsewhere(_ gateway: LanGateway) -> Bool {
        gateway.online && hosts[gateway.id]?.isLive != true && switching[gateway.id] == nil
    }

    public func storedNet(_ id: String) -> Int? { nets[id] }

    /// Why the LAN is not hosted here although it was meant to be, if it says so.
    public func problem(_ id: String) -> (text: String, ended: Bool)? {
        if switching[id] != nil { return nil }
        if let host = hosts[id], host.isFinished {
            return (reason(host), host.state == "ended")
        }
        return rowProblems[id].map { ($0, false) }
    }

    func reason(_ host: LanHost) -> String {
        switch host.code ?? "" {
        case "host_conflict": return l.lanFailConflict
        case "port_in_use": return l.lanFailPort(host.busyPort)
        case "tun_failed": return l.lanFailTun
        case "unauthorized": return l.lanFailAuth
        case "not_found": return l.lanFailNotFound
        case "network": return l.lanFailNetwork
        case "taken_over": return l.lanEndedTakenOver
        case "gateway_deleted": return l.lanEndedDeleted
        default: return l.lanFailGeneric(host.message ?? host.code ?? host.state)
        }
    }

    /// The LAN's status page, in the Launcher's language and appearance.
    public func statusPageURL(_ id: String) -> URL? {
        guard let host = hosts[id], host.isRunning else { return nil }
        let isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = host.statusPort
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "lang", value: statusPageLanguage), URLQueryItem(name: "theme", value: isDark ? "dark" : "light")]
        return components.url
    }

    public func openStatusPage(_ id: String) {
        if let url = statusPageURL(id) { openInBrowser(url) }
    }

    private var statusPageLanguage: String {
        switch l.language {
        case .chinese: "zh-CN"
        case .traditionalChinese: "zh-TW"
        case .japanese: "ja"
        default: "en"
        }
    }

    // MARK: Refreshing

    public func pageOpened() {
        loadNetsIfNeeded()
        nextListLoad = .distantPast
        wake()
    }

    func accountDidChange() {
        let key = publish?.sessionToken
        guard key != accountKey else { return }
        let hadAccount = accountKey != nil
        accountKey = key
        if hadAccount {
            // Signed out, or someone else signed in: what this computer hosted was the earlier account's.
            Task { await stopAllHosting() }
        }
        gateways = []
        invites = []
        applications = []
        applicants = [:]
        listLoaded = false
        listProblem = nil
        membersOf = nil
        takeover = nil
        note = nil
        nextListLoad = .distantPast
        wake()
    }

    func siteDidChange() {
        // The same account on another gizlet.io origin: LANs hosted here keep running.
        nextListLoad = .distantPast
        wake()
    }

    func wake() {
        wakeRequested = true
    }

    private var pollInterval: Double {
        if !switching.isEmpty || hosts.values.contains(where: { $0.state == "starting" || $0.state == "stopping" }) { return 1 }
        if pageVisible || isHostingAny { return 4 }
        return 15
    }

    private func sleepUntilNextTick() async {
        let interval = pollInterval
        var waited = 0.0
        while waited < interval, !wakeRequested, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            waited += 0.25
        }
        wakeRequested = false
    }

    func tick() async {
        await refreshDaemon()
        if pageVisible, isSignedIn, Date() >= nextListLoad {
            await reloadList()
        }
    }

    /// Reads the daemon's hosts and each running one's status page.
    public func refreshDaemon() async {
        let readReg = readRegistration
        registration = await Task.detached { readReg() }.value
        let changes = hostChanges
        do {
            let (list, connection) = try await control.hosts()
            if verifiedConnection != connection {
                let version = try await control.version()
                if LanControl.isOutdated(version) {
                    daemonOutdated = true
                    daemonReachable = false
                    verifiedConnection = nil
                    await apply([])
                    if pageVisible, !restartTried, registration == .enabled {
                        restartTried = true
                        restartService()
                    }
                    return
                }
                verifiedConnection = connection
            }
            daemonReachable = true
            daemonOutdated = false
            // A switch answered meanwhile: this reading is older than what it set.
            guard changes == hostChanges else { return }
            await apply(list)
        } catch LanClientError.timedOut {
            // Busy, not gone: the connection and the hosts it owns are still there.
            daemonReachable = true
        } catch LanClientError.refused {
            // A daemon from before 0.2.0 does not know `hosts`.
            let version = try? await control.version()
            daemonOutdated = LanControl.isOutdated(version)
            daemonReachable = !daemonOutdated
            verifiedConnection = nil
            await apply([])
            if daemonOutdated, pageVisible, !restartTried, registration == .enabled {
                restartTried = true
                restartService()
            }
        } catch {
            daemonReachable = false
            verifiedConnection = nil
            await apply([])
        }
    }

    private func apply(_ list: [LanHost]) async {
        let before = hosts
        var next: [String: LanHost] = [:]
        for host in list { next[host.gatewayID] = host }
        hosts = next

        for (id, host) in next where host.state == "failed" && host.code == "host_conflict" && askOnConflict.contains(id) {
            askOnConflict.remove(id)
            if takeover == nil, let gateway = gateway(id) { takeover = gateway }
        }
        // A host that went away or stopped on its own changes what gizlet.io says about the LAN.
        let gone = before.filter { id, host in host.isLive && next[id]?.isLive != true }
        if !gone.isEmpty { nextListLoad = Date().addingTimeInterval(1) }

        let running = next.values.filter(\.isRunning)
        let fetch = fetchStatus
        var read: [String: LanHostStatus] = [:]
        await withTaskGroup(of: (String, LanHostStatus?).self) { group in
            for host in running {
                let port = host.statusPort, id = host.gatewayID
                group.addTask { (id, try? await fetch(port)) }
            }
            for await (id, status) in group {
                if let status { read[id] = status }
            }
        }
        // Keep the last reading of a page that missed one answer.
        for host in running where read[host.gatewayID] == nil {
            if let last = statuses[host.gatewayID] { read[host.gatewayID] = last }
        }
        statuses = read

        var peers: [String: String] = [:]
        for status in read.values {
            peers.merge(status.peerAddressesByLanKey) { first, _ in first }
        }
        if peers != lastPeers {
            lastPeers = peers
            app?.remoteModel?.updateVirtualLanPeers(peers)
        }
    }

    /// Reads the account's LANs, invites and requests, and who asks to join the LANs it owns.
    /// Asked while a read is on its way, it waits for that one and then for a read of its own,
    /// so what a change just did is never overwritten by an answer from before it.
    public func reloadList() async {
        guard isSignedIn else { return }
        if let running = listRun {
            listAgain = true
            await running.value
            return
        }
        let run = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                listAgain = false
                await loadListOnce()
            } while listAgain && isSignedIn
        }
        listRun = run
        await run.value
        listRun = nil
    }

    private func loadListOnce() async {
        nextListLoad = Date().addingTimeInterval(15)
        guard let client = publish?.client else { return }
        let token = publish?.sessionToken
        do {
            let list = try await client.lanGateways()
            var waiting: [String: [LanMember]] = [:]
            await withTaskGroup(of: (String, [LanMember]?).self) { group in
                for gateway in list.gateways where gateway.isOwner && gateway.pendingCount > 0 {
                    let id = gateway.id
                    group.addTask { (id, try? await client.lanGatewayMembers(id)) }
                }
                for await (id, members) in group {
                    if let members { waiting[id] = members.filter { $0.status == "pending_admin" } }
                }
            }
            guard token == publish?.sessionToken else { return }
            gateways = list.gateways
            invites = list.invites
            applications = list.applications
            applicants = waiting.filter { !$0.value.isEmpty }
            listLoaded = true
            listProblem = nil
        } catch let error as PublishAPIError where error.status == 401 {
            guard token == publish?.sessionToken else { return }
            publish?.refusedByServer()
        } catch is CancellationError {
        } catch {
            guard token == publish?.sessionToken else { return }
            listProblem = l.publishError(error)
        }
    }

    // MARK: The background service

    public func enableService() {
        if daemonOutdated, registration == .enabled {
            restartService()
            return
        }
        serviceBusy = true
        serviceProblem = nil
        let register = registerService, readReg = readRegistration
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try register() }.value
            } catch {
                serviceProblem = error.localizedDescription
            }
            registration = await Task.detached { readReg() }.value
            try? await Task.sleep(nanoseconds: 600_000_000)
            await refreshDaemon()
            serviceBusy = false
        }
    }

    /// Restarts the daemon with the Launcher's own copy, after a Launcher update left an older one running.
    public func restartService() {
        guard !serviceBusy else { return }
        serviceBusy = true
        serviceProblem = nil
        verifiedConnection = nil
        let unregister = unregisterService, register = registerService, readReg = readRegistration
        let control = control
        Task {
            await control.disconnect()
            do {
                try? await Task.detached(priority: .userInitiated) { try unregister() }.value
                try await Task.sleep(nanoseconds: 1_000_000_000)
                try await Task.detached(priority: .userInitiated) { try register() }.value
            } catch {
                serviceProblem = error.localizedDescription
            }
            registration = await Task.detached { readReg() }.value
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await refreshDaemon()
                if daemonReachable { break }
            }
            serviceBusy = false
        }
    }

    public func openSystemSettings() {
        openLoginItems()
    }

    // MARK: Hosting

    public func setHosting(_ gateway: LanGateway, on: Bool) {
        if on {
            guard !isOn(gateway.id) else { return }
            if isHostedElsewhere(gateway) {
                takeover = gateway
            } else {
                startHosting(gateway, takeover: false)
            }
        } else {
            stopHosting(gateway.id)
        }
    }

    /// Takes hosting over from the other computer. The alert passes the LAN it showed: it has
    /// already cleared `takeover` by the time its button acts.
    public func confirmTakeover(_ gateway: LanGateway? = nil) {
        guard let gateway = gateway ?? takeover else { return }
        takeover = nil
        startHosting(gateway, takeover: true)
    }

    func startHosting(_ gateway: LanGateway, takeover: Bool) {
        let id = gateway.id
        guard gateway.isOwner, switching[id] == nil, let token = publish?.sessionToken, !token.isEmpty, let app else { return }
        switching[id] = true
        rowProblems[id] = nil
        if takeover { askOnConflict.remove(id) } else { askOnConflict.insert(id) }
        let apiBase = app.site.origin.absoluteString
        let name = computerName
        Task {
            defer {
                switching[id] = nil
                wake()
            }
            do {
                // Ensure the running daemon meets `minimumDaemonVersion` before hosting.
                if LanControl.isOutdated(try await control.version()) {
                    daemonOutdated = true
                    daemonReachable = false
                    rowProblems[id] = l.lanServiceOutdated
                    return
                }
                let hostname = await Task.detached { name() }.value
                var net = try await allocateNet(for: id)
                var request = LanHostStart(gatewayID: id, net: net, token: token, apiBase: apiBase, hostname: hostname, takeover: takeover)
                // Signed out (or into another account) meanwhile: this start was the earlier account's.
                guard publish?.sessionToken == token else { return }
                let host: LanHost
                do {
                    host = try await control.hostStart(request)
                } catch LanClientError.refused(let code, _) where code == "net_in_use" {
                    net = try await allocateNet(for: id, avoiding: [net])
                    request.net = net
                    guard publish?.sessionToken == token else { return }
                    host = try await control.hostStart(request)
                }
                hostChanges += 1
                guard publish?.sessionToken == token else {
                    // Signed out while it was starting: it was the earlier account's.
                    _ = try? await control.hostStop(gatewayID: id)
                    return
                }
                hosts[id] = host
            } catch LanClientError.refused(let code, _) where code == "already_hosting" {
                // Hosted here already: the next reading of the daemon shows it.
            } catch is LanAllocationError {
                askOnConflict.remove(id)
                rowProblems[id] = l.lanNoFreeSubnet
            } catch {
                askOnConflict.remove(id)
                rowProblems[id] = l.lanFailGeneric(error.localizedDescription)
            }
        }
    }

    func stopHosting(_ id: String) {
        guard switching[id] == nil else { return }
        switching[id] = false
        rowProblems[id] = nil
        askOnConflict.remove(id)
        Task {
            defer {
                switching[id] = nil
                wake()
            }
            do {
                try await control.hostStop(gatewayID: id)
                hostChanges += 1
                if var host = hosts[id], host.isLive {
                    host.state = "stopping"
                    hosts[id] = host
                }
            } catch {
                rowProblems[id] = error.localizedDescription
            }
        }
    }

    /// Stops every LAN this computer hosts (signing out): the ones known here and the ones the
    /// daemon lists, then closes the connection, which stops anything else it owns.
    func stopAllHosting() async {
        askOnConflict.removeAll()
        takeover = nil
        var ids = Set(hosts.values.filter(\.isLive).map(\.gatewayID))
        if let (list, _) = try? await control.hosts() {
            ids.formUnion(list.filter(\.isLive).map(\.gatewayID))
        }
        for id in ids.sorted() {
            _ = try? await control.hostStop(gatewayID: id)
        }
        hostChanges += 1
        await control.disconnect()
        await refreshDaemon()
    }

    /// Stops every LAN this computer hosts and waits for them to leave gizlet.io, for at most
    /// `seconds` in all (quitting). What is left when time is up stops once the app exits and
    /// its connection closes.
    public func stopAllHosting(waitingUpTo seconds: Double) async {
        let control = control
        let ids = hosts.values.filter(\.isLive).map(\.gatewayID)
        let work = Task.detached {
            for id in ids {
                _ = try? await control.hostStop(gatewayID: id)
            }
            while !Task.isCancelled {
                guard let (list, _) = try? await control.hosts(), list.contains(where: \.isLive) else { return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        await Self.wait(for: work, upTo: seconds)
        work.cancel()
    }

    /// Returns once `work` has ended or `seconds` have passed, whichever is first.
    private static func wait(for work: Task<Void, Never>, upTo seconds: Double) async {
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false

            func claim() -> Bool {
                lock.withLock {
                    defer { done = true }
                    return !done
                }
            }
        }
        let once = Once()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task.detached {
                await work.value
                if once.claim() { continuation.resume() }
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                if once.claim() { continuation.resume() }
            }
        }
    }

    // MARK: Subnet numbers

    enum LanAllocationError: Error, Equatable { case noFreeSubnet }

    private func loadNetsIfNeeded() {
        guard !netsLoaded else { return }
        netsLoaded = true
        nets = netStore.load()
    }

    /// The LAN's n: the one it got before if that can still be used, else the smallest free one, kept for next time.
    func allocateNet(for id: String, avoiding: Set<Int> = []) async throws -> Int {
        loadNetsIfNeeded()
        let addresses = interfaceAddresses, portFree = portFree
        // Several LANs may start at once: what another one reserved while this one probed the
        // computer counts, so the pick is checked again, and kept, once the probe is back.
        for _ in 0..<8 {
            let taken = takenNets(except: id, avoiding: avoiding)
            let stored = nets[id]
            let picked: Int? = await Task.detached(priority: .userInitiated) {
                let interfaces = addresses()
                let usable = { (n: Int) in LanNets.isFree(n, interfaceAddresses: interfaces, portFree: portFree) }
                if let stored, !taken.contains(stored), usable(stored) { return stored }
                return LanNets.pick(taken: taken, usable: usable)
            }.value
            guard let picked else { throw LanAllocationError.noFreeSubnet }
            guard !takenNets(except: id, avoiding: avoiding).contains(picked) else { continue }
            if nets[id] != picked {
                nets[id] = picked
                try? netStore.save(nets)
            }
            return picked
        }
        throw LanAllocationError.noFreeSubnet
    }

    /// The numbers other LANs keep here or host on now, and the ones to avoid.
    private func takenNets(except id: String, avoiding: Set<Int>) -> Set<Int> {
        var taken = Set(nets.filter { $0.key != id }.map(\.value))
        taken.formUnion(hosts.values.filter { $0.gatewayID != id && $0.isLive }.map(\.net))
        taken.formUnion(avoiding)
        return taken
    }

    private func forgetNet(_ id: String) {
        loadNetsIfNeeded()
        guard nets.removeValue(forKey: id) != nil else { return }
        try? netStore.save(nets)
    }

    // MARK: Managing LANs (gizlet.io)

    /// What one gizlet.io call came to.
    enum Outcome: Equatable {
        case done
        case failed(String)
        /// The account changed while it was on the way: its answer belongs to no one here.
        case stale

        var problem: String? { if case .failed(let text) = self { text } else { nil } }
    }

    /// Runs one gizlet.io call with the account's token, then reads the list again.
    private func manage(reloadMembers: Bool = false, errorText: ((Error) -> String?)? = nil,
                        _ action: (PublishClient) async throws -> Void) async -> Outcome {
        guard isSignedIn, let client = publish?.client, let token = publish?.sessionToken else { return .failed(l.lanSignedOut) }
        working = true
        defer { working = false }
        do {
            try await action(client)
        } catch let error as PublishAPIError where error.status == 401 {
            guard token == publish?.sessionToken else { return .stale }
            publish?.refusedByServer()
            return .failed(l.lanFailAuth)
        } catch {
            guard token == publish?.sessionToken else { return .stale }
            if (error as? PublishAPIError)?.code == "status_changed" {
                // It changed in the meantime and gizlet.io did nothing: show it as it is now.
                await reloadList()
                if reloadMembers { await loadMembers() }
            }
            return .failed(errorText?(error) ?? lanError(error))
        }
        guard token == publish?.sessionToken else { return .stale }
        await reloadList()
        if reloadMembers { await loadMembers() }
        return .done
    }

    func lanError(_ error: Error) -> String {
        guard let error = error as? PublishAPIError else { return l.publishError(error) }
        switch error.code {
        case "not_found": return l.lanFailNotFound
        case "kicked": return l.lanErrKicked
        case "applies_closed": return l.lanErrAppliesClosed
        case "already_member": return l.lanErrAlreadyMember
        case "already_pending": return l.lanErrAlreadyPending
        case "bad_join_code": return l.lanErrBadJoinCode
        case "user_not_found": return l.lanErrUserNotFound
        case "already_invited": return l.lanErrAlreadyInvited
        case "self_invite": return l.lanErrSelfInvite
        case "bad_handle": return l.lanErrBadHandle
        case "bad_name": return l.lanBadName
        case "too_many_gateways": return l.lanTooMany
        case "status_changed": return l.lanErrChanged
        default: return l.publishError(error)
        }
    }

    private func report(_ outcome: Outcome, success: String? = nil) {
        switch outcome {
        case .failed(let text): note = Note(kind: .failure, text: text)
        case .done: if let success { note = Note(kind: .success, text: success) }
        case .stale: break
        }
    }

    /// Creates a LAN; the error text for the sheet, or nil.
    public func createLAN(named name: String) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...48).contains(trimmed.count) else { return l.lanBadName }
        return await manage { _ = try await $0.createLanGateway(name: trimmed) }.problem
    }

    /// Saves a LAN's name and how many devices may be online at once; the error text for the sheet, or nil.
    public func saveSettings(_ gateway: LanGateway, name: String, maxDevices: Int) async -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...48).contains(trimmed.count) else { return l.lanBadName }
        guard (2...253).contains(maxDevices) else { return l.lanBadMaxDevices }
        let change = LanGatewayChange(name: trimmed == gateway.name ? nil : trimmed, maxDevices: maxDevices == gateway.maxDevices ? nil : maxDevices)
        guard change != LanGatewayChange() else { return nil }
        return await manage { _ = try await $0.updateLanGateway(gateway.id, change) }.problem
    }

    public func deleteLAN(_ gateway: LanGateway) async {
        if hosts[gateway.id] != nil {
            _ = try? await control.hostStop(gatewayID: gateway.id)
            hostChanges += 1
        }
        let outcome = await manage { try await $0.deleteLanGateway(gateway.id) }
        if outcome == .done {
            forgetNet(gateway.id)
            if membersOf == gateway.id { membersOf = nil }
        }
        report(outcome)
        wake()
    }

    /// Asks to join a LAN with its join code; whether it worked.
    public func requestToJoin(code: String) async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var result: LanApplyResult?
        let notFound = l.lanErrJoinNotFound
        let outcome = await manage(errorText: { ($0 as? PublishAPIError)?.code == "not_found" ? notFound : nil }) {
            result = try await $0.applyToLanGateway(joinCode: trimmed)
        }
        if outcome == .done, let result {
            report(.done, success: result.status == "active" ? l.lanJoined(result.gatewayName) : l.lanApplied(result.gatewayName))
        } else {
            report(outcome)
        }
        return outcome == .done
    }

    private var myUserID: String? { publish?.accountInfo?.id }

    public func acceptInvite(_ invite: LanInvite) async {
        guard let me = myUserID else { return report(.failed(l.lanFailAuth)) }
        let outcome = await manage { try await $0.approveLanMember(invite.gatewayID, userID: me) }
        report(outcome, success: l.lanJoined(invite.gatewayName))
    }

    public func declineInvite(_ invite: LanInvite) async {
        guard let me = myUserID else { return report(.failed(l.lanFailAuth)) }
        report(await manage { try await $0.removeLanMember(invite.gatewayID, userID: me, status: "pending_user") })
    }

    public func leave(_ gateway: LanGateway) async {
        guard let me = myUserID else { return report(.failed(l.lanFailAuth)) }
        report(await manage { try await $0.removeLanMember(gateway.id, userID: me, status: "active") })
    }

    public func withdraw(_ application: LanApplication) async {
        guard let me = myUserID else { return report(.failed(l.lanFailAuth)) }
        report(await manage { try await $0.removeLanMember(application.gatewayID, userID: me, status: "pending_admin") })
    }

    public func approve(_ member: LanMember, in gatewayID: String) async {
        report(await manage(reloadMembers: membersOf == gatewayID) { try await $0.approveLanMember(gatewayID, userID: member.userID) })
    }

    /// Removes a member, rejects a request or cancels an invite, only while they are still as their row
    /// shows them: one who accepted an invite or was approved meanwhile is not removed unconfirmed.
    public func remove(_ member: LanMember, from gatewayID: String) async {
        report(await manage(reloadMembers: membersOf == gatewayID) {
            try await $0.removeLanMember(gatewayID, userID: member.userID, status: member.status)
        })
    }

    // MARK: The members sheet

    public var membersGateway: LanGateway? { membersOf.flatMap(gateway) }

    public func openMembers(_ gateway: LanGateway) {
        membersOf = gateway.id
        members = []
        membersLoaded = false
        membersProblem = nil
        Task { await loadMembers() }
    }

    public func loadMembers() async {
        guard let id = membersOf else { return }
        do {
            guard let client = publish?.client else { return }
            let list = try await client.lanGatewayMembers(id)
            guard membersOf == id else { return }
            members = list.sorted { order($0) < order($1) }
            membersLoaded = true
            membersProblem = nil
        } catch {
            guard membersOf == id else { return }
            membersProblem = lanError(error)
        }
    }

    private func order(_ member: LanMember) -> Int {
        if member.role == "admin" { return 0 }
        switch member.status {
        case "pending_admin": return 1
        case "active": return 2
        case "pending_user": return 3
        default: return 4
        }
    }

    /// Invites someone by handle; the error text for the sheet, or nil.
    public func invite(handle: String, to gatewayID: String) async -> String? {
        let bare = handle.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        guard !bare.isEmpty else { return l.lanErrBadHandle }
        return await manage(reloadMembers: true) { try await $0.inviteToLanGateway(gatewayID, handle: bare) }.problem
    }

    public func resetJoinCode(_ gatewayID: String) async {
        report(await manage { _ = try await $0.updateLanGateway(gatewayID, LanGatewayChange(resetJoinCode: true)) })
    }

    public func setAcceptApplies(_ gatewayID: String, _ on: Bool) async {
        report(await manage { _ = try await $0.updateLanGateway(gatewayID, LanGatewayChange(acceptApplies: on)) })
    }
}
