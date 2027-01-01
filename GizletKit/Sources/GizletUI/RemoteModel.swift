import AppKit
import Foundation
import GizletCore
import Observation

/// The Handhelds page: the account's handhelds from gizlet.io, found on this
/// network with Bonjour and the addresses each reported, each confirmed by the
/// key of its certificate, and the open connections to them. It uses the
/// gizlet.io sign-in of the Publish page and never sends that token to a
/// handheld: each connection trades a ticket gizlet.io signs for a session.
@MainActor @Observable
public final class RemoteModel {
    /// Where a connection to a handheld stands.
    public enum Connection: Equatable {
        case connecting(HandheldLink.Step)
        case connected
        case failed(String)
        /// The handheld at the address presented another key; nothing was sent to it.
        case mismatch(expected: String, presented: String)
    }

    /// A message on a handheld's page.
    public struct Note: Equatable, Identifiable {
        public enum Kind: Equatable { case success, failure }
        public let id = UUID()
        public var kind: Kind
        public var text: String
    }

    /// A file transfer in progress on a handheld.
    public typealias Transfer = TransferProgress

    /// User choice when a remote upload encounters an existing file on the handheld.
    public enum ConflictChoice: Equatable, Sendable {
        case replace
        case replaceAll
        case skip
        case skipAll
        case cancel
    }

    /// Pending filename conflict awaiting user choice during a remote upload batch.
    public struct ConflictPrompt: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var deviceID: String
        public var remotePath: String
        public var fileName: String
        public var hasRemaining: Bool

        public init(deviceID: String, remotePath: String, fileName: String, hasRemaining: Bool) {
            self.deviceID = deviceID
            self.remotePath = remotePath
            self.fileName = fileName
            self.hasRemaining = hasRemaining
        }
    }

    public enum Tab: String, CaseIterable, Identifiable {
        case apps, files, system
        public var id: String { rawValue }
    }

    /// The inline handheld log viewer state for one device (source unit, clear checkpoint, and rendered lines).
    public struct HandheldLogState: Equatable, Sendable {
        public var unit: String = HandheldLogs.allUnit
        public var rawText: String?
        public var clearedSnapshot: String?
        public var text: String?
        public var revision: UInt64 = 0
        public var resetCount: UInt64 = 0
        public var error: String?

        public init(unit: String = HandheldLogs.allUnit, rawText: String? = nil, clearedSnapshot: String? = nil,
                    text: String? = nil, revision: UInt64 = 0, resetCount: UInt64 = 0, error: String? = nil) {
            self.unit = unit
            self.rawText = rawText
            self.clearedSnapshot = clearedSnapshot
            self.text = text
            self.revision = revision
            self.resetCount = resetCount
            self.error = error
        }
    }

    unowned let app: AppModel
    /// Makes the Bonjour browser; tests make none.
    var makeBrowser: (@escaping @Sendable ([HandheldBrowser.Service], HandheldBrowser.State) -> Void) -> HandheldBrowser? = { HandheldBrowser(onChange: $0) }
    /// Makes the USB relay monitor; tests may stub or disable it.
    var makeUsbMonitor: (String, Bool, @escaping @Sendable ([UsbHandheld]) -> Void) -> UsbHandheldMonitor? = {
        UsbHandheldMonitor(hostName: $0, shareInternet: $1, onChange: $2)
    }
    /// Checks the key an address presents; tests answer without a network.
    var probe: @Sendable (String, String?) async -> HandheldProbe.Answer = { await HandheldProbe.check($0, expected: $1) }
    /// The address a Bonjour service answers at.
    var resolve: @Sendable (HandheldBrowser.Service) async -> String? = { await HandheldBrowser.resolve($0) }
    /// Makes the connection to a handheld; tests pass a session of their own.
    /// The session Store requests go out on: updates of the handhelds' apps and the packages installed on them.
    var storeSession: URLSession = GizletHTTP.session
    var makeLink: (String, String, URL, @escaping @Sendable (String) async throws -> String) -> HandheldLink = {
        HandheldLink(deviceID: $0, key: $1, base: $2, ticket: $3)
    }

    /// The account's handhelds, as gizlet.io lists them.
    public private(set) var devices: [AccountDevice] = []
    public private(set) var loaded = false
    public private(set) var listProblem: String?
    public var listNote: Note?
    public private(set) var removing: Set<String> = []
    public private(set) var searching = false
    public private(set) var localNetworkDenied = false
    /// Handhelds on this network that are not the account's: only how many.
    public private(set) var others = 0
    /// Where each handheld was confirmed, by device id.
    public private(set) var found: [String: String] = [:]
    /// The key something answered with for a handheld instead of its own, by device id.
    public private(set) var presented: [String: String] = [:]
    /// The handheld the page shows; nil for the list.
    public var selected: String?
    public private(set) var connections: [String: Connection] = [:]
    public private(set) var infos: [String: HandheldInfo] = [:]
    public private(set) var programs: [String: [HandheldProgram]] = [:]
    /// Each handheld's Store installs as its `device/store/origins.json` says, by app ID.
    public private(set) var origins: [String: [String: HandheldOrigins.Record]] = [:]
    /// What the Store has newer for programs installed from it, by app ID.
    public private(set) var updates: [String: [String: HandheldUpdate]] = [:]
    /// The program whose update is being installed on each handheld.
    public private(set) var updating: [String: String] = [:]
    public private(set) var listings: [String: HandheldListing] = [:]
    public private(set) var folders: [String: String] = [:]
    public var tabs: [String: Tab] = [:]
    public private(set) var busy: Set<String> = []
    public private(set) var transfers: [String: Transfer] = [:]
    public private(set) var conflictPrompts: [String: ConflictPrompt] = [:]
    public var notes: [String: Note] = [:]
    /// Optional conflict resolver hook used by unit tests; defaults to presenting `conflictPrompts`.
    var resolveConflict: (@MainActor (ConflictPrompt) async -> ConflictChoice)?
    /// Scans local files and folders into a transfer plan; tests can override to test scan-phase cancellation deterministically.
    var scanLocalFiles: @Sendable ([URL]) throws -> HostTransferPlan = { try HostTransferPlan.build(from: $0) }
    /// Per-device inline handheld log state on the System tab.
    public private(set) var handheldLogs: [String: HandheldLogState] = [:]
    /// Devices currently fetching inline logs from `/api/logs`.
    public private(set) var loadingLogs: Set<String> = []
    /// How often the visible connected Handheld page refreshes battery and storage.
    var statusPollInterval: Duration = .seconds(15)
    /// The newest Gizlet OS release with a system update, once read.
    public private(set) var latestSystem: OSSystemBundle?
    /// Handhelds currently connected over USB Device mode (CDC-NCM relay).
    public private(set) var usbHandhelds: [UsbHandheld] = []
    /// Whether this Mac shares its internet connection with USB-connected handhelds.
    public private(set) var shareInternetOverUSB: Bool = true

    private static let shareInternetDefaultsKey = "gizlet.usb.shareInternet"
    private var usbMonitor: UsbHandheldMonitor?

    private var links: [String: HandheldLink] = [:]
    /// Handhelds whose programs changed while their updates were being asked for.
    private var checkAgain: Set<String> = []
    /// Devices with a background `/api/info` poll in flight.
    private var pollingInfo: Set<String> = []
    /// Monotonic generation per device for inline log fetches.
    private var logLoads: [String: Int] = [:]
    /// The task connecting to each handheld, cancelled when its link goes.
    private var connectTasks: [String: Task<Void, Never>] = [:]
    /// Goes up for a handheld whenever its link goes, so what the old link brings back is dropped.
    private var epochs: [String: Int] = [:]
    /// The operations running on each handheld's link, by what they do.
    private var operations: [String: [String: Task<Void, Error>]] = [:]
    /// Continuations awaiting user resolution of a batch upload conflict per handheld.
    private var conflictContinuations: [String: CheckedContinuation<ConflictChoice, Never>] = [:]
    /// Transfer operations explicitly cancelled by the user via `cancelTransfer(_:)`.
    private var userCancelledTransfers: Set<String> = []
    /// Bonjour found something while a search ran: it searches once more when done.
    private var searchAgain = false
    private var browser: HandheldBrowser?
    private var services: [HandheldBrowser.Service] = []
    /// The address of each Bonjour service, by instance name and key prefix.
    private var resolved: [HandheldBrowser.Service: String] = [:]
    /// Goes up with every sign-in and sign-out, so an answer for the account before is dropped.
    private var generation = 0
    private var refreshTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var lastRefresh: Date?
    /// Nothing is read or looked for until the app starts or the page is shown.
    private var started = false

    init(app: AppModel) {
        self.app = app
        if let saved = UserDefaults.standard.object(forKey: Self.shareInternetDefaultsKey) as? Bool {
            self.shareInternetOverUSB = saved
        }
    }

    var l: Localizer { app.l }

    private var publish: PublishModel { app.publishModel }

    public var isSignedIn: Bool { publish.isSignedIn }

    /// A handheld of the account by id.
    public func device(_ id: String) -> AccountDevice? { devices.first { $0.id == id } }

    public func status(of device: AccountDevice) -> HandheldStatus {
        HandheldStatus.of(device, found: found[device.id], presented: presented[device.id])
    }

    public func tab(of id: String) -> Tab { tabs[id] ?? .apps }

    /// This Mac's name, as the handheld lists it.
    nonisolated static var computerName: String {
        let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return String((name.isEmpty ? "Mac" : name).prefix(64))
    }

    // MARK: The account

    /// The app started: the account's handhelds are read once it is signed in, for the sidebar.
    /// USB handheld detection runs even while signed out so new handhelds can bootstrap online.
    func start() {
        guard !started else { return }
        started = true
        startUsbMonitoring()
        if isSignedIn { refresh() }
    }

    /// The sign-in changed: everything of the account before goes, and the new one's handhelds are read.
    func accountChanged() {
        generation += 1
        refreshTask?.cancel()
        probeTask?.cancel()
        for id in Array(links.keys) + Array(connectTasks.keys) { drop(id) }
        links = [:]
        devices = []
        loaded = false
        listProblem = nil
        listNote = nil
        removing = []
        found = [:]
        presented = [:]
        connections = [:]
        infos = [:]
        programs = [:]
        origins = [:]
        updates = [:]
        updating = [:]
        checkAgain = []
        listings = [:]
        folders = [:]
        transfers = [:]
        cancelAllConflicts()
        userCancelledTransfers = []
        notes = [:]
        handheldLogs = [:]
        loadingLogs = []
        pollingInfo = []
        logLoads = [:]
        busy = []
        selected = nil
        lastRefresh = nil
        if isSignedIn {
            if started { refresh() }
        } else {
            stopBrowsing()
        }
    }

    /// The account was read again for the same sign-in: the list is read if it could not be before.
    func accountConfirmed() {
        guard started, isSignedIn, !loaded else { return }
        refresh()
    }

    /// The page appeared: reads the list again unless it was read in the last 15 seconds.
    func pageAppeared() {
        started = true
        startUsbMonitoring()
        guard isSignedIn else { return }
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < 15 { return }
        refresh()
    }

    // MARK: USB reverse network sharing

    private func startUsbMonitoring() {
        guard usbMonitor == nil else { return }
        usbMonitor = makeUsbMonitor(Self.computerName, shareInternetOverUSB) { [weak self] list in
            Task { @MainActor [weak self] in self?.usbChanged(list) }
        }
        usbMonitor?.start()
    }

    public func setShareInternetOverUSB(_ enabled: Bool) {
        guard shareInternetOverUSB != enabled else { return }
        shareInternetOverUSB = enabled
        UserDefaults.standard.set(enabled, forKey: Self.shareInternetDefaultsKey)
        for idx in usbHandhelds.indices {
            usbHandhelds[idx].sharingInternet = enabled
        }
        usbMonitor?.setShareInternet(enabled)
    }

    public func setGamepadModeOverUSB(id: String, enabled: Bool) {
        if let idx = usbHandhelds.firstIndex(where: { $0.id == id }) {
            guard usbHandhelds[idx].gamepadActive != enabled else { return }
            usbHandhelds[idx].gamepadActive = enabled
        }
        usbMonitor?.setGamepadMode(id: id, enabled: enabled)
    }

    /// The live USB relay connection matching one of the account's handhelds, if plugged in.
    public func usbConnection(for device: AccountDevice) -> UsbHandheld? {
        guard let lan = device.lan else { return nil }
        let prefix = LANKey.prefix(lan.key)
        if let byKey = usbHandhelds.first(where: { $0.keyPrefix == prefix }) { return byKey }
        let host = lan.host.lowercased()
        if !host.isEmpty, let byHost = usbHandhelds.first(where: { $0.hostname.lowercased() == host }) { return byHost }
        return nil
    }

    /// USB-connected handhelds not matched to any device on the signed-in account
    /// (unsigned handhelds, signed-out desktop, or another account's handheld).
    public var unmatchedUsbHandhelds: [UsbHandheld] {
        let matchedIDs = Set(devices.compactMap { usbConnection(for: $0)?.id })
        return usbHandhelds.filter { !matchedIDs.contains($0.id) }
    }

    func usbChanged(_ next: [UsbHandheld]) {
        let previous = Dictionary(uniqueKeysWithValues: usbHandhelds.map { ($0.id, $0) })
        usbHandhelds = next
        guard isSignedIn else { return }

        let knownPrefixes = Set(devices.compactMap { $0.lan.map { LANKey.prefix($0.key) } })
        let newlySignedIn = next.contains { usb in
            guard usb.signedIn, let kp = usb.keyPrefix, !knownPrefixes.contains(kp) else { return false }
            return previous[usb.id]?.signedIn != true || previous[usb.id]?.keyPrefix != kp
        }
        if newlySignedIn {
            refresh()
            return
        }

        let addressChanged = next.contains { usb in
            let prev = previous[usb.id]
            return prev == nil || prev?.preferredAddress != usb.preferredAddress || prev?.ipv4 != usb.ipv4
        }
        if addressChanged, loaded {
            if searching {
                searchAgain = true
                return
            }
            probeTask?.cancel()
            let generation = generation
            probeTask = Task { [weak self] in await self?.search(generation: generation) }
        }
    }

    /// The network changed: the handhelds are looked for again.
    func networkChanged() {
        guard isSignedIn, loaded else { return }
        resolved = [:]
        refresh()
    }

    /// Reads the account's handhelds, then looks for them on this network.
    public func refresh() {
        guard isSignedIn else { return }
        refreshTask?.cancel()
        let generation = generation
        searching = true
        lastRefresh = Date()
        refreshTask = Task { [weak self] in
            await self?.loadDevices(generation: generation)
            guard let self, generation == self.generation, !Task.isCancelled else { return }
            if devices.contains(where: { $0.lan?.access == true }) { startBrowsing() }
            await search(generation: generation)
        }
    }

    private func loadDevices(generation: Int) async {
        await app.ensureSiteReady()
        let client = publish.client
        do {
            let list = try await client.devices()
            guard generation == self.generation else { return }
            devices = list.filter(\.isHandheld)
            loaded = true
            listProblem = nil
            // What is known of a handheld whose key changed (it signed in again) is not its any more.
            for (id, _) in found where device(id)?.lan?.access != true { found[id] = nil }
            for id in Array(links.keys) where links[id]?.key != device(id)?.lan?.key { drop(id) }
        } catch is CancellationError {
        } catch {
            guard generation == self.generation else { return }
            if let error = error as? PublishAPIError, error.status == 401 {
                publish.refusedByServer()
                return
            }
            listProblem = l.publishError(error)
            searching = false
        }
    }

    // MARK: Finding them

    private func startBrowsing() {
        guard browser == nil else { return }
        browser = makeBrowser { [weak self] services, state in
            Task { @MainActor [weak self] in self?.browsed(services, state) }
        }
        browser?.start()
    }

    private func stopBrowsing() {
        browser?.stop()
        browser = nil
        services = []
        resolved = [:]
        others = 0
        localNetworkDenied = false
    }

    private func browsed(_ next: [HandheldBrowser.Service], _ state: HandheldBrowser.State) {
        let wasDenied = localNetworkDenied
        localNetworkDenied = state == .denied
        if state == .denied { return }
        let added = Set(next).subtracting(services)
        services = next
        resolved = resolved.filter { next.contains($0.key) }
        countOthers()
        // A newly found handheld, or permission given at last, is looked for at once, or
        // once more after the search under way, which resolved the services it knew then.
        guard !added.isEmpty || wasDenied, loaded else { return }
        if searching {
            searchAgain = true
            return
        }
        probeTask?.cancel()
        let generation = generation
        probeTask = Task { [weak self] in await self?.search(generation: generation) }
    }

    /// The owner's handhelds online in a LAN this computer hosts (`lan_key` -> `10.199.n.x`), pushed by `LanModel`.
    private var virtualLanAddresses: [String: String] = [:]

    /// Updates Virtual LAN peer `(lan_key -> 10.199.n.x)` addresses and triggers a re-probe when changed.
    func updateVirtualLanPeers(_ peers: [String: String]) {
        guard peers != virtualLanAddresses else { return }
        virtualLanAddresses = peers
        guard started, isSignedIn else { return }
        if searching {
            searchAgain = true
        } else {
            let gen = generation
            probeTask = Task { await search(generation: gen) }
        }
    }

    private func countOthers() {
        let prefixes = Set(devices.compactMap { $0.lan.map { LANKey.prefix($0.key) } })
        others = Set(services.filter { service in service.keyPrefix.map { !prefixes.contains($0) } ?? false }.map(\.name)).count
    }

    /// Looks for each handheld with Wi-Fi access on: at the addresses its Bonjour
    /// service answers at, and the ones it reported. An address counts only once
    /// it presents the handheld's key.
    private func search(generation: Int) async {
        searching = true
        defer { if generation == self.generation { searching = false } }
        repeat {
            searchAgain = false
            await searchOnce(generation: generation)
        } while searchAgain && generation == self.generation && !Task.isCancelled
    }

    private func searchOnce(generation: Int) async {
        countOthers()
        let candidates = devices.filter { $0.lan?.access == true }
        // Bonjour services by key prefix, each resolved once.
        for service in services where resolved[service] == nil {
            if let address = await resolve(service) {
                guard generation == self.generation else { return }
                resolved[service] = address
            }
        }
        var refetched = false
        for device in candidates {
            guard let lan = device.lan, generation == self.generation, !Task.isCancelled else { return }
            let prefix = LANKey.prefix(lan.key)
            let usbAddresses: [String] = usbConnection(for: device).map { usb in
                unique([usb.ipv4, usb.preferredAddress].compactMap { $0 })
            } ?? []
            let advertised = services.filter { $0.keyPrefix == prefix }.compactMap { resolved[$0] }
            let virtualLan = virtualLanAddresses[lan.key].map { [$0] } ?? []
            let addresses = unique(usbAddresses + advertised + lan.addresses + virtualLan + (found[device.id].map { [$0] } ?? []))
            var confirmed: String?
            var other: (address: String, key: String)?
            await withTaskGroup(of: (String, HandheldProbe.Answer).self) { group in
                for address in addresses { group.addTask { [probe] in (address, await probe(address, lan.key)) } }
                for await (address, answer) in group {
                    switch answer {
                    case .confirmed:
                        // Prefer USB, then Bonjour, then the first reported address to answer.
                        if confirmed == nil {
                            confirmed = address
                        } else if usbAddresses.contains(address) && !usbAddresses.contains(confirmed!) {
                            confirmed = address
                        } else if !usbAddresses.contains(confirmed!) && advertised.contains(address) && !advertised.contains(confirmed!) {
                            confirmed = address
                        }
                    case .other(let key) where usbAddresses.contains(address) || advertised.contains(address):
                        other = (address, key)
                    default:
                        break
                    }
                }
            }
            guard generation == self.generation else { return }
            if let confirmed {
                found[device.id] = confirmed
                presented[device.id] = nil
            } else {
                found[device.id] = nil
                // A Bonjour service with its key prefix but another key: the list may be old (it signed in again).
                if let other, !refetched {
                    refetched = true
                    await loadDevices(generation: generation)
                    guard generation == self.generation else { return }
                    if self.device(device.id)?.lan?.key == other.key {
                        found[device.id] = other.address
                        presented[device.id] = nil
                        continue
                    }
                }
                presented[device.id] = other?.key
            }
        }
        for id in Array(found.keys) where !candidates.contains(where: { $0.id == id }) { found[id] = nil }
    }

    private func unique(_ addresses: [String]) -> [String] {
        var seen = Set<String>()
        return addresses.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Tries an address typed in: whichever of the account's handhelds answers there with its key.
    public func tryAddress(_ text: String) async -> Bool {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where address.lowercased().hasPrefix(prefix) { address.removeFirst(prefix.count) }
        while address.hasSuffix("/") { address.removeLast() }
        if address.hasPrefix("["), address.hasSuffix("]") { address = String(address.dropFirst().dropLast()) }
        guard !address.isEmpty, !address.contains("/") else { return false }
        if !loaded { await loadDevices(generation: generation) }
        guard case .other(let key) = await probe(address, nil),
              let device = devices.first(where: { $0.lan?.key == key && $0.lan?.access == true }) else { return false }
        found[device.id] = address
        presented[device.id] = nil
        open(device.id)
        return true
    }

    // MARK: Connecting

    /// Shows a handheld's page, connecting to it if it is on this network.
    public func open(_ id: String) {
        selected = id
        app.storeModel.query = ""
        app.storeModel.path = []
        app.section = .handhelds
        if connections[id] == .connected || isConnecting(id) { return }
        if case .mismatch = connections[id] { return }
        connect(id)
    }

    public func isConnecting(_ id: String) -> Bool {
        if case .connecting = connections[id] { true } else { false }
    }

    /// Connects to a handheld found on this network: a nonce, a ticket gizlet.io signs for it, a session.
    public func connect(_ id: String) {
        guard let device = device(id), let lan = device.lan, lan.access, let address = found[id],
              let base = HandheldLink.baseURL(address) else {
            connections[id] = nil
            return
        }
        let generation = generation
        let link: HandheldLink
        if let existing = links[id], existing.base == base, existing.key == lan.key {
            link = existing
        } else {
            let client = publish.client
            let name = Self.computerName
            link = makeLink(id, lan.key, base) { nonce in try await client.lanTicket(device: id, nonce: nonce, name: name) }
            links[id] = link
        }
        connections[id] = .connecting(.found)
        let owner = WeakModel(self)
        let epoch = epochs[id, default: 0]
        connectTasks[id]?.cancel()
        connectTasks[id] = Task { [weak self] in
            do {
                try await link.connect { step in
                    Task { @MainActor in
                        guard let model = owner.model, generation == model.generation, model.epochs[id, default: 0] == epoch, model.isConnecting(id) else { return }
                        model.connections[id] = .connecting(step)
                    }
                }
                async let info = link.info()
                async let list = link.programs()
                let (loadedInfo, loadedPrograms) = try await (info, list)
                guard let self, generation == self.generation, epochs[id, default: 0] == epoch, links[id] === link else { return }
                connectTasks[id] = nil
                infos[id] = loadedInfo
                connections[id] = .connected
                show(loadedPrograms, on: id)
                app.log.record("Connected to handheld \(device.displayName) at \(address).")
            } catch {
                guard let self, generation == self.generation, epochs[id, default: 0] == epoch else { return }
                connectTasks[id] = nil
                failed(id, error)
            }
        }
    }

    /// Disconnects this Mac from a handheld; its page goes back to the list.
    public func disconnect(_ id: String) {
        drop(id)
        selected = nil
    }

    /// Signs a handheld out of the gizlet.io account and removes it from the list.
    @discardableResult
    public func removeDevice(_ id: String) async -> Bool {
        guard isSignedIn, !removing.contains(id) else { return false }
        let generation = self.generation
        let name = device(id)?.displayName ?? id
        let client = publish.client
        removing.insert(id)
        defer { if generation == self.generation { removing.remove(id) } }
        await app.ensureSiteReady()
        guard generation == self.generation, isSignedIn else { return false }
        do {
            try await client.removeDevice(id: id)
        } catch let error as PublishAPIError where error.status == 404 {
            // Already signed out or removed on gizlet.io: clear it locally too.
        } catch let error as PublishAPIError where error.status == 401 {
            guard generation == self.generation else { return false }
            publish.refusedByServer()
            return false
        } catch {
            guard generation == self.generation else { return false }
            let message = l.handheldError(error)
            if selected == id {
                notes[id] = Note(kind: .failure, text: message)
            } else {
                listNote = Note(kind: .failure, text: message)
            }
            return false
        }
        guard generation == self.generation, isSignedIn else { return false }
        refreshTask?.cancel()
        probeTask?.cancel()
        drop(id)
        devices.removeAll { $0.id == id }
        found[id] = nil
        presented[id] = nil
        notes[id] = nil
        listProblem = nil
        listNote = Note(kind: .success, text: l.handheldRemoved(name))
        if selected == id { selected = nil }
        app.log.record("Removed handheld \(name) from account.")
        refresh()
        return true
    }

    /// Ends a handheld's link: the connection under way stops, the link asks nothing more of
    /// gizlet.io or the handheld, and whatever it still brings back is dropped.
    private func drop(_ id: String) {
        epochs[id, default: 0] += 1
        connectTasks[id]?.cancel()
        connectTasks[id] = nil
        cancelOperations(id)
        if let link = links[id] { Task { await link.disconnect() } }
        links[id] = nil
        connections[id] = nil
        folders[id] = nil
        infos[id] = nil
        programs[id] = nil
        origins[id] = nil
        updates[id] = nil
        updating[id] = nil
        listings[id] = nil
        transfers[id] = nil
        answerConflict(.cancel, for: id)
        userCancelledTransfers.remove(id)
        handheldLogs[id] = nil
        loadingLogs.remove(id)
        pollingInfo.remove(id)
        logLoads[id] = nil
    }

    /// What a failed request means for the connection.
    private func failed(_ id: String, _ error: Error) {
        if error is CancellationError { return }
        app.log.record("Handheld \(device(id)?.displayName ?? id)", error: error)
        switch error {
        case HandheldError.mismatch(let expected, let presented):
            forget(id)
            connections[id] = .mismatch(expected: expected, presented: presented)
            found[id] = nil
        case HandheldError.unreachable:
            forget(id)
            found[id] = nil
            connections[id] = .failed(l.handheldError(error))
            refresh()
        case let error as PublishAPIError where error.status == 401:
            publish.refusedByServer()
        case let error as PublishAPIError where error.status == 404:
            forget(id)
            connections[id] = .failed(l.handheldError(error))
            refresh()
        default:
            if connections[id] == .connected {
                notes[id] = Note(kind: .failure, text: l.handheldError(error))
            } else {
                forget(id)
                connections[id] = .failed(l.handheldError(error))
            }
        }
    }

    /// Closes a handheld's link after a failure, keeping what its page shows.
    private func forget(_ id: String) {
        epochs[id, default: 0] += 1
        cancelOperations(id)
        answerConflict(.cancel, for: id)
        userCancelledTransfers.remove(id)
        if let link = links[id] { Task { await link.disconnect() } }
        links[id] = nil
    }

    /// One operation on a handheld's link: what it brings back counts only while that link is
    /// still the handheld's and the account is the same.
    struct Turn: Sendable {
        let id: String
        let epoch: Int
        let generation: Int
    }

    func isCurrent(_ turn: Turn) -> Bool {
        turn.generation == generation && epochs[turn.id, default: 0] == turn.epoch && links[turn.id] != nil
    }

    /// Runs `body` on a connected handheld with `what` marked busy, as a task of its own that
    /// is cancelled when the link goes. A failure becomes a note or the connection's state; a
    /// body checks `isCurrent` before changing anything with what it got.
    private func run(_ id: String, _ what: String, _ body: @escaping @MainActor (HandheldLink, Turn) async throws -> Void) async {
        guard let link = links[id] else { return }
        let key = "\(id):\(what)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        let turn = Turn(id: id, epoch: epochs[id, default: 0], generation: generation)
        let task = Task { @MainActor in try await body(link, turn) }
        operations[id, default: [:]][key] = task
        defer {
            busy.remove(key)
            if operations[id]?[key] == task { operations[id]?[key] = nil }
        }
        do {
            try await task.value
        } catch {
            guard isCurrent(turn) else { return }
            failed(id, error)
        }
    }

    /// Stops what a handheld's link is doing.
    private func cancelOperations(_ id: String) {
        for task in operations[id]?.values ?? [:].values { task.cancel() }
        operations[id] = nil
    }

    public func isBusy(_ id: String, _ what: String) -> Bool { busy.contains("\(id):\(what)") }

    private func say(_ id: String, _ kind: Note.Kind, _ text: String) {
        notes[id] = Note(kind: kind, text: text)
    }

    /// Cancels the active cancellable transfer (upload, download, install, or system update) on `id`.
    public func cancelTransfer(_ id: String) {
        let transferOps = ["upload", "download", "install", "system"]
        var cancelledAny = false
        for op in transferOps {
            let key = "\(id):\(op)"
            if let task = operations[id]?[key] {
                cancelledAny = true
                userCancelledTransfers.insert(id)
                task.cancel()
            }
        }
        if conflictPrompts[id] != nil || conflictContinuations[id] != nil {
            cancelledAny = true
            userCancelledTransfers.insert(id)
            answerConflict(.cancel, for: id)
        }
        if cancelledAny {
            transfers[id] = nil
            say(id, .failure, l("Cancelled. What was copied before stays.", "已取消。已经拷贝的部分会保留。", "キャンセルしました。コピー済みの分はそのまま残ります。", "已取消。已經拷貝的部分會保留。"))
        }
    }

    /// Resolves a pending filename conflict prompt for handheld `id`.
    public func answerConflict(_ choice: ConflictChoice, for id: String) {
        conflictPrompts[id] = nil
        if let continuation = conflictContinuations.removeValue(forKey: id) {
            continuation.resume(returning: choice)
        }
    }

    private func cancelAllConflicts() {
        conflictPrompts = [:]
        let pending = conflictContinuations
        conflictContinuations = [:]
        for continuation in pending.values {
            continuation.resume(returning: .cancel)
        }
    }

    private func promptConflict(remotePath: String, hasRemaining: Bool, turn: Turn) async -> ConflictChoice {
        let fileName = (remotePath as NSString).lastPathComponent
        let prompt = ConflictPrompt(deviceID: turn.id, remotePath: remotePath, fileName: fileName, hasRemaining: hasRemaining)
        if let resolveConflict {
            return await resolveConflict(prompt)
        }
        guard isCurrent(turn) else { return .cancel }
        let id = turn.id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || !isCurrent(turn) {
                    continuation.resume(returning: .cancel)
                    return
                }
                conflictPrompts[id] = prompt
                conflictContinuations[id] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.answerConflict(.cancel, for: id)
            }
        }
    }

    /// Shows a transfer, while the operation is current.
    private func show(_ turn: Turn, _ transfer: Transfer?) {
        guard isCurrent(turn) else { return }
        transfers[turn.id] = transfer
    }

    // MARK: Apps

    public func reloadPrograms(_ id: String) async {
        await run(id, "programs") { link, turn in
            let list = try await link.programs()
            guard self.isCurrent(turn) else { return }
            self.show(list, on: id)
        }
    }

    public func uninstall(_ program: HandheldProgram, on id: String) async {
        await run(id, "program:\(program.id)") { link, turn in
            try await link.uninstall(program.id)
            let list = try? await link.programs()
            let freshInfo = try? await link.info()
            guard self.isCurrent(turn) else { return }
            self.say(id, .success, self.l("Uninstalled \(program.name).", "已卸载\(program.name)。", "\(program.name)をアンインストールしました。", "已解除安裝\(program.name)。"))
            if let list { self.show(list, on: id) }
            if let freshInfo, self.infos[id] != freshInfo { self.infos[id] = freshInfo }
        }
    }

    /// Sends a `.gzl` (and any companion `.gzla` asset packs beside it for Schema 4) to the handheld
    /// and installs it there, replacing what has its app ID. With `origin`, the Store release it is,
    /// the handheld records it so it is updated from there.
    public func install(_ file: URL, origin: HandheldOrigin? = nil, assets: [HandheldAssetUpload]? = nil, on id: String) async {
        await run(id, "install") { link, turn in
            let companionAssets = assets ?? Self.siblingAssets(for: file)
            try await self.performInstall(file, origin: origin, assets: companionAssets, link: link, turn: turn)
        }
    }

    private func performInstall(_ file: URL, origin: HandheldOrigin?, assets: [HandheldAssetUpload],
                                link: HandheldLink, turn: Turn) async throws {
        let id = turn.id
        let uploads = try await self.uploadsFolder(link, turn)
        let label = file.lastPathComponent
        let packageSize = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
        let assetTotal = assets.reduce(UInt64(0)) { sum, asset in
            sum &+ ((try? FileManager.default.attributesOfItem(atPath: asset.url.path)[.size] as? UInt64) ?? 0)
        }
        let meter = TransferMeter(totalBytes: packageSize &+ assetTotal, itemCount: 1 + assets.count)
        meter.beginItem(index: 1, name: label)
        let tracker = TransferTracker()
        self.show(turn, meter.snapshot(title: label, cancellable: true))
        defer {
            tracker.finish()
            self.show(turn, nil)
        }
        let installed = try await link.install(
            file, uploads: uploads, origin: origin, assets: assets,
            stage: self.stageReporter(turn, tracker: tracker, installingTitle: self.installingTransferTitle(label)),
            progress: self.meterUploadReporter(turn, tracker: tracker, meter: meter, title: label, cancellable: true))
        let list = try? await link.programs()
        let freshInfo = try? await link.info()
        guard self.isCurrent(turn) else { return }
        self.say(id, .success, installed.updated
            ? self.l("Updated \(installed.name) to \(installed.version).", "已把\(installed.name)更新到 \(installed.version)。", "\(installed.name)を \(installed.version) に更新しました。", "已把\(installed.name)更新到 \(installed.version)。")
            : self.l("Installed \(installed.name) \(installed.version).", "已安装\(installed.name) \(installed.version)。", "\(installed.name) \(installed.version) をインストールしました。", "已安裝\(installed.name) \(installed.version)。"))
        if let list { self.show(list, on: id) }
        if let freshInfo, self.infos[id] != freshInfo { self.infos[id] = freshInfo }
    }

    /// Discovers regular sibling `<id>-assets-<name>.gzla` files next to a local Schema 4/5 `.gzl`
    /// for hosted (`download == true`) asset slots only. Never copies local disk directories (`download == false`).
    private static func siblingAssets(for package: URL) -> [HandheldAssetUpload] {
        guard let manifest = try? AppLibrary.readManifest(of: package), manifest.isSplit else { return [] }
        let folder = package.deletingLastPathComponent()
        let fm = FileManager.default
        return manifest.hostedAssets.compactMap { asset in
            let fileName = assetPackFileName(id: manifest.id, name: asset.name)
            let url = folder.appendingPathComponent(fileName)
            var st = stat()
            guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, fm.isReadableFile(atPath: url.path) else {
                return nil
            }
            return HandheldAssetUpload(fileName: fileName, url: url)
        }
    }

    /// A new list of programs, whose Store updates are asked for again.
    private func show(_ list: [HandheldProgram], on id: String) {
        programs[id] = list
        // An update stays offered while the copy it was found for is still installed; the Store is asked again anyway.
        updates[id] = updates[id].map { HandheldOrigins.keep($0, for: list) }
        Task { [weak self] in await self?.checkUpdates(id) }
    }

    /// The channel a program is updated on, when it was installed from the Store.
    public func channel(of program: HandheldProgram, on id: String) -> StoreChannel? {
        HandheldOrigins.channel(of: program, in: origins[id] ?? [:])
    }

    /// Reads the channel of each Store install on the handheld and asks the Store what it has
    /// newer for each, on that channel, as the Apps tab's Update buttons show.
    public func checkUpdates(_ id: String) async {
        guard links[id] != nil else { return }
        if isBusy(id, "updates") {
            checkAgain.insert(id)
            return
        }
        await run(id, "updates") { link, turn in
            let list = self.programs[id] ?? []
            // For the list, a file it cannot read is taken as none: channels follow the versions,
            // and an update is checked again, strictly, before it is installed.
            let records = (try? await self.readOrigins(link, turn)) ?? [:]
            guard self.isCurrent(turn) else { return }
            self.origins[id] = records
            let items = list.compactMap { program -> StoreClient.InstalledItem? in
                guard let repo = program.source, let channel = HandheldOrigins.channel(of: program, in: records) else { return nil }
                // The recorded repository id lets the Store follow a renamed or moved repository.
                return StoreClient.InstalledItem(repo: repo, repositoryID: records[program.id]?.repositoryID, id: program.id, version: program.version,
                                                 channel: channel)
            }
            guard !items.isEmpty else {
                self.updates[id] = [:]
                return
            }
            await self.app.ensureSiteReady()
            let client = StoreClient(site: self.app.site, platform: CardTarget.r36.platform, session: self.storeSession)
            // The Store out of reach offers nothing; the handheld still works.
            guard let statuses = try? await client.updates(items), self.isCurrent(turn) else { return }
            // Found for the copies listed when asked; those changed since get none (their check is queued).
            self.updates[id] = HandheldOrigins.keep(HandheldOrigins.updates(statuses, for: list, records: records), for: self.programs[id] ?? [])
        }
        if checkAgain.remove(id) != nil { await checkUpdates(id) }
    }

    /// The handheld's `device/store/origins.json`: none when it has none, an error when it could
    /// not be read (`HandheldOrigins.records`).
    private func readOrigins(_ link: HandheldLink, _ turn: Turn) async throws -> [String: HandheldOrigins.Record] {
        let device = infos[turn.id]?.places.first { $0.id == "device" }?.path ?? "/data/device"
        let download: Result<Data, Error>
        do {
            // Refused as it arrives once past the limit: a damaged file never fills the disk or memory.
            download = .success(try await link.read(HandheldPath.join(device, HandheldOrigins.file), limit: HandheldOrigins.limit))
        } catch {
            download = .failure(error)
        }
        return try HandheldOrigins.records(download)
    }

    /// Installs the update the Store has for a program, from the channel it is on,
    /// preserving any optional hosted DLC packs currently installed on the handheld.
    public func update(_ program: HandheldProgram, on id: String) async {
        guard let update = updates[id]?[program.id], HandheldOrigins.sameCopy(update.program, program), let source = update.program.source else { return }
        // Where the Store says the app is now, which a renamed repository changes.
        let repo = update.status.repo.isEmpty ? source : update.status.repo
        updating[id] = program.id
        defer { if updating[id] == program.id { updating[id] = nil } }
        let installedAssets = await installedHostedAssetNames(for: program, on: id)
        // It replaces only the copy it was found for.
        if await installStore(repo, channel: update.channel, tag: update.status.tag, replacing: update,
                              includeOptionalAssets: installedAssets, on: id) {
            updates[id]?[program.id] = nil
        }
    }

    /// Reads the hosted asset slot names currently installed for `program` on handheld `id`:
    /// 1) `program.installedAssets` reported by `GET /api/apps`,
    /// 2) `.gizlet/assets/*.CHECKSUMS` listed under the handheld's package directory,
    /// 3) `device/store/origins.json` `assets` list as fallback.
    private func installedHostedAssetNames(for program: HandheldProgram, on id: String) async -> Set<String> {
        if let reported = program.installedAssets {
            return Set(reported)
        }
        if let link = links[id] {
            let device = infos[id]?.places.first { $0.id == "device" }?.path ?? "/data/device"
            let kindDir = program.isService ? "services" : "apps"
            let assetsDir = HandheldPath.join(device, "packages/\(kindDir)/\(program.id)/.gizlet/assets")
            if let listing = try? await link.list(assetsDir) {
                let names = listing.entries.compactMap { entry -> String? in
                    guard !entry.dir, entry.name.hasSuffix(".CHECKSUMS") else { return nil }
                    let stem = String(entry.name.dropLast(".CHECKSUMS".count))
                    return isValidAssetName(stem) ? stem : nil
                }
                return Set(names)
            }
            if origins[id] == nil {
                let deviceOriginsPath = HandheldPath.join(device, HandheldOrigins.file)
                if let data = try? await link.read(deviceOriginsPath, limit: HandheldOrigins.limit) {
                    let parsed = HandheldOrigins.read(data)
                    if !parsed.isEmpty { origins[id] = parsed }
                }
            }
        }
        return Set((origins[id]?[program.id]?.assets ?? []).map(\.name))
    }

    /// Installs a starred gizlet's handheld package kept on this Mac (along with required hosted `.gzla`
    /// packs and any explicitly selected optional hosted DLCs; never copying local disk directories).
    public func installFavorite(_ gizlet: String, selectedOptionalAssets: Set<String> = [], on id: String) async {
        guard let package = app.handheldModel.packages[gizlet], let url = package.url else { return }
        await run(id, "install") { link, turn in
            var companionAssets: [HandheldAssetUpload] = []
            for asset in package.hostedAssets where asset.required || selectedOptionalAssets.contains(asset.name) {
                let staged = StagedAsset(name: asset.name, mount: asset.mount, file: asset.file, size: asset.size,
                                         sha256: asset.sha256, unpackedBytes: 0, source: nil, reuse: false, downloadURL: asset.url)
                let assetURL = try await self.app.handheldModel.ensureAsset(staged, appID: package.id)
                companionAssets.append(HandheldAssetUpload(fileName: assetPackFileName(id: package.id, name: asset.name), url: assetURL))
            }
            try await self.performInstall(url, origin: HandheldOrigin(package, includedOptionalAssets: selectedOptionalAssets),
                                          assets: companionAssets, link: link, turn: turn)
        }
    }

    /// Starred gizlets whose handheld package is on this Mac, by name.
    public var favoritePackages: [(id: String, name: String)] {
        app.handheldModel.packages.filter { $0.value.url != nil }.keys
            .map { (id: $0, name: app.handheldModel.name(of: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func uploadsFolder(_ link: HandheldLink, _ turn: Turn) async throws -> String {
        if let info = infos[turn.id] { return info.uploads }
        let info = try await link.info()
        if isCurrent(turn) { infos[turn.id] = info }
        return info.uploads
    }

    private func installingTransferTitle(_ name: String) -> String {
        self.l("Installing \(name) on the handheld…", "正在掌机上安装 \(name)…", "携帯機で \(name) をインストール中…", "正在掌機上安裝 \(name)…")
    }

    private func applyingTransferTitle(_ name: String) -> String {
        self.l("Applying \(name) on the handheld…", "正在掌机上应用 \(name)…", "携帯機で \(name) を適用中…", "正在掌機上套用 \(name)…")
    }

    private func meterUploadReporter(_ turn: Turn, tracker: TransferTracker, meter: TransferMeter,
                                     title: String, cancellable: Bool) -> @Sendable (UInt64, UInt64) -> Void {
        let id = turn.id
        let throttle = UIProgressThrottle()
        return { done, total in
            guard tracker.canReportUpload() else { return }
            if total > 0 { meter.setTotalBytes(total) }
            meter.setBytesDone(done)
            let force = total > 0 && done >= total
            guard throttle.shouldEmit(force: force) else { return }
            let snap = meter.snapshot(title: title, cancellable: cancellable)
            Task { @MainActor [weak self] in
                guard let self, tracker.canReportUpload(), self.isCurrent(turn), self.transfers[id] != nil else { return }
                self.transfers[id] = snap
            }
        }
    }

    private func stageReporter(_ turn: Turn, tracker: TransferTracker, installingTitle: String) -> @Sendable (HandheldLink.InstallStage) -> Void {
        { stage in
            guard stage == .installing, tracker.beginInstalling() else { return }
            Task { @MainActor [weak self] in
                guard let self, !tracker.isFinished, self.isCurrent(turn) else { return }
                self.show(turn, Transfer(title: installingTitle, fraction: nil))
            }
        }
    }

    // MARK: Files

    /// The folder the Files tab shows, or is about to.
    public func folder(of id: String) -> String {
        folders[id] ?? infos[id]?.places.first?.path ?? "/"
    }

    /// Shows a folder: it becomes the one shown at once, and its listing replaces the
    /// one shown only if no other folder was asked for meanwhile.
    public func list(_ id: String, path: String? = nil) async {
        let path = path ?? folder(of: id)
        guard links[id] != nil else { return }
        folders[id] = path
        await run(id, "list:\(path)") { link, turn in
            let listing = try await link.list(path)
            self.showListing(listing, asked: path, turn)
        }
    }

    /// A listing of `asked`, shown if that folder is still the one shown.
    private func showListing(_ listing: HandheldListing, asked: String, _ turn: Turn) {
        guard isCurrent(turn), folders[turn.id] == asked || folders[turn.id] == listing.path else { return }
        folders[turn.id] = listing.path
        listings[turn.id] = listing
    }

    /// Downloads `name` from `folder`, the folder of the listing it was chosen in.
    public func download(_ name: String, in folder: String, on id: String, to destination: URL) async {
        let path = HandheldPath.join(folder, name)
        let knownSize = listings[id]?.entries.first(where: { $0.name == name && !$0.dir })?.size
        await run(id, "download") { link, turn in
            self.userCancelledTransfers.remove(id)
            let meter = TransferMeter(totalBytes: knownSize, itemCount: 1)
            meter.beginItem(index: 1, name: name)
            let title = self.l("Downloading \(name)", "正在下载 \(name)", "\(name) をダウンロード中", "正在下載 \(name)")
            self.show(turn, meter.snapshot(title: title, cancellable: true))
            let tracker = TransferTracker()
            let throttle = UIProgressThrottle()
            defer {
                tracker.finish()
                self.show(turn, nil)
            }
            try await link.download(path, to: destination) { done, total in
                guard tracker.canReportUpload() else { return }
                if let total, total > 0 { meter.setTotalBytes(total) }
                meter.setBytesDone(done)
                let force = total.map { $0 > 0 && done >= $0 } ?? false
                guard throttle.shouldEmit(force: force) else { return }
                let snap = meter.snapshot(title: title, cancellable: true)
                Task { @MainActor [weak self] in
                    guard let self, tracker.canReportUpload(), self.isCurrent(turn), self.transfers[id] != nil else { return }
                    self.transfers[id] = snap
                }
            }
            guard self.isCurrent(turn) else { return }
            self.say(id, .success, self.l("Saved \(name).", "已保存\(name)。", "\(name)を保存しました。", "已儲存\(name)。"))
        }
    }

    private enum ConflictPolicy { case ask, replaceAll, skipAll }

    private static func seedAncestors(_ known: inout Set<String>, path: String) {
        var current = "/" + HandheldPath.components(path).joined(separator: "/")
        while true {
            known.insert(current)
            if current == "/" { break }
            current = HandheldPath.parent(current)
        }
    }

    private static func isExistsError(_ error: Error) -> Bool {
        if case HandheldError.refused(let status, let code, _) = error {
            return status == 409 && code == "exists"
        }
        return false
    }

    /// Sends files and/or folders recursively into `folder`, creating empty directories,
    /// prompting on filename conflicts with batch apply-to-all options, and reporting
    /// fine-grained transfer progress, speed, and ETA.
    public func upload(_ urls: [URL], into folder: String, on id: String) async {
        guard !urls.isEmpty else { return }
        await run(id, "upload") { link, turn in
            self.userCancelledTransfers.remove(id)
            let accessing = urls.map { $0.startAccessingSecurityScopedResource() }
            defer {
                for (url, on) in zip(urls, accessing) where on { url.stopAccessingSecurityScopedResource() }
                self.answerConflict(.cancel, for: id)
                self.show(turn, nil)
            }

            let scanningTitle = self.l("Scanning files…", "正在扫描文件…", "ファイルをスキャン中…", "正在掃描檔案…")
            self.show(turn, Transfer(title: scanningTitle, fraction: nil, cancellable: true))
            let scanner = self.scanLocalFiles
            let scanTask = Task.detached(priority: .userInitiated) {
                try scanner(urls)
            }
            let plan = try await withTaskCancellationHandler {
                try await scanTask.value
            } onCancel: {
                scanTask.cancel()
            }
            try Task.checkCancellation()

            let skippedLinks = plan.skipped.filter { $0.reason == HostTransferPlan.reasonLink || $0.reason == HostTransferPlan.reasonSpecial }.count
            let skippedOther = plan.skipped.count - skippedLinks
            if plan.isEmpty {
                guard self.isCurrent(turn) else { return }
                let msg = self.uploadSummary(files: 0, folders: 0, skippedConflicts: 0, skippedLinks: skippedLinks, skippedOther: skippedOther)
                self.say(id, skippedLinks + skippedOther > 0 ? .failure : .success, msg)
                return
            }

            let meter = TransferMeter(totalBytes: plan.totalBytes, itemCount: plan.files.count)
            var knownDirs = Set<String>()
            Self.seedAncestors(&knownDirs, path: folder)
            var policy = ConflictPolicy.ask
            var uploadedFiles = 0
            var createdFolders = 0
            var skippedConflicts = 0
            var finishedNormally = false
            defer {
                if !finishedNormally && (uploadedFiles > 0 || createdFolders > 0) && self.isCurrent(turn) {
                    Task { @MainActor [weak self] in
                        guard let self, self.isCurrent(turn) else { return }
                        if let listing = try? await link.list(folder) {
                            self.showListing(listing, asked: folder, turn)
                        }
                        if let freshInfo = try? await link.info(), self.isCurrent(turn), self.infos[id] != freshInfo {
                            self.infos[id] = freshInfo
                        }
                    }
                }
            }

            for (index, item) in plan.files.enumerated() {
                try Task.checkCancellation()
                let remote = HandheldPath.join(folder, item.relativePath)
                let title = self.l("Uploading \(item.relativePath)", "正在上传 \(item.relativePath)", "\(item.relativePath) をアップロード中", "正在上傳 \(item.relativePath)")
                meter.beginItem(index: index + 1, name: item.relativePath)
                self.show(turn, meter.snapshot(title: title, cancellable: true))

                func uploadOnce(replace: Bool) async throws {
                    let tracker = TransferTracker()
                    let throttle = UIProgressThrottle()
                    let fileProgress = MonotonicDelta()
                    defer { tracker.finish() }
                    _ = try await link.upload(item.localURL, to: remote, replace: replace) { done, total in
                        guard tracker.canReportUpload() else { return }
                        let delta = fileProgress.advance(to: done)
                        if delta > 0 { meter.advance(by: delta) }
                        let force = total > 0 && done >= total
                        guard throttle.shouldEmit(force: force) else { return }
                        let snap = meter.snapshot(title: title, cancellable: true)
                        Task { @MainActor [weak self] in
                            guard let self, tracker.canReportUpload(), self.isCurrent(turn), self.transfers[id] != nil else { return }
                            self.transfers[id] = snap
                        }
                    }
                    let remainder = fileProgress.advance(to: item.size)
                    if remainder > 0 { meter.advance(by: remainder) }
                }

                let replace = (policy == .replaceAll)
                do {
                    try await uploadOnce(replace: replace)
                } catch where !replace && Self.isExistsError(error) {
                    if policy == .skipAll {
                        meter.adjustTotalBytes(-Int64(clamping: item.size))
                        meter.completeItem()
                        skippedConflicts += 1
                        self.show(turn, meter.snapshot(title: title, cancellable: true))
                        continue
                    }
                    meter.pause()
                    let choice = await self.promptConflict(
                        remotePath: remote,
                        hasRemaining: plan.files.count > 1 && index < plan.files.count - 1,
                        turn: turn
                    )
                    meter.resume()
                    try Task.checkCancellation()
                    switch choice {
                    case .cancel:
                        self.userCancelledTransfers.insert(id)
                        self.say(id, .failure, self.l("Cancelled. What was copied before stays.", "已取消。已经拷贝的部分会保留。", "キャンセルしました。コピー済みの分はそのまま残ります。", "已取消。已經拷貝的部分會保留。"))
                        throw CancellationError()
                    case .skip, .skipAll:
                        if choice == .skipAll { policy = .skipAll }
                        meter.adjustTotalBytes(-Int64(clamping: item.size))
                        meter.completeItem()
                        skippedConflicts += 1
                        self.show(turn, meter.snapshot(title: title, cancellable: true))
                        continue
                    case .replace, .replaceAll:
                        if choice == .replaceAll { policy = .replaceAll }
                        try await uploadOnce(replace: true)
                    }
                }

                meter.completeItem()
                uploadedFiles += 1
                Self.seedAncestors(&knownDirs, path: HandheldPath.parent(remote))
                self.show(turn, meter.snapshot(title: title, cancellable: true))
            }

            for (index, emptyDir) in plan.emptyDirectories.enumerated() {
                try Task.checkCancellation()
                let remoteDir = HandheldPath.join(folder, emptyDir)
                let title = self.l("Uploading \(emptyDir)", "正在上传 \(emptyDir)", "\(emptyDir) をアップロード中", "正在上傳 \(emptyDir)")
                if plan.files.isEmpty {
                    meter.beginItem(index: index + 1, name: emptyDir, totalItems: plan.emptyDirectories.count)
                }
                self.show(turn, meter.snapshot(title: title, cancellable: true))
                knownDirs = try await link.ensureDirectory(remoteDir, knownDirs: knownDirs)
                if plan.files.isEmpty { meter.completeItem() }
                createdFolders += 1
            }

            finishedNormally = true
            self.show(turn, nil)
            if let listing = try? await link.list(folder) {
                self.showListing(listing, asked: folder, turn)
            }
            if let freshInfo = try? await link.info(), self.isCurrent(turn), self.infos[id] != freshInfo {
                self.infos[id] = freshInfo
            }
            guard self.isCurrent(turn) else { return }
            let summary = self.uploadSummary(
                files: uploadedFiles,
                folders: createdFolders,
                skippedConflicts: skippedConflicts,
                skippedLinks: skippedLinks,
                skippedOther: skippedOther
            )
            self.say(id, .success, summary)
        }
    }

    private func uploadSummary(files: Int, folders: Int, skippedConflicts: Int, skippedLinks: Int, skippedOther: Int) -> String {
        var parts: [String] = []
        if files > 0 && folders > 0 {
            parts.append(l("\(files) \(files == 1 ? "file" : "files") copied and \(folders) empty \(folders == 1 ? "folder" : "folders") created.",
                           "已拷贝 \(files) 个文件、创建 \(folders) 个空文件夹。",
                           "\(files) 個のファイルをコピーし、\(folders) 個の空フォルダーを作成しました。",
                           "已拷貝 \(files) 個檔案、建立 \(folders) 個空資料夾。"))
        } else if files > 0 {
            parts.append(l(files == 1 ? "1 file copied." : "\(files) files copied.",
                           "已拷贝 \(files) 个文件。",
                           "\(files) 個のファイルをコピーしました。",
                           "已拷貝 \(files) 個檔案。"))
        } else if folders > 0 {
            parts.append(l(folders == 1 ? "1 empty folder created." : "\(folders) empty folders created.",
                           "已创建 \(folders) 个空文件夹。",
                           "\(folders) 個の空フォルダーを作成しました。",
                           "已建立 \(folders) 個空資料夾。"))
        }
        if skippedConflicts > 0 {
            parts.append(l(skippedConflicts == 1 ? "1 conflicting file skipped." : "\(skippedConflicts) conflicting files skipped.",
                           "已跳过 \(skippedConflicts) 个同名文件。",
                           "\(skippedConflicts) 個の同名ファイルをスキップしました。",
                           "已略過 \(skippedConflicts) 個同名檔案。"))
        }
        if skippedLinks + skippedOther > 0 {
            let total = skippedLinks + skippedOther
            if skippedOther == 0 {
                parts.append(l("\(skippedLinks) links or special files skipped.",
                               "跳过了 \(skippedLinks) 个符号链接或特殊文件。",
                               "\(skippedLinks) 個のリンクまたは特殊ファイルをスキップしました。",
                               "跳過了 \(skippedLinks) 個符號連結或特殊檔案。"))
            } else {
                parts.append(l("\(total) items skipped (links, special files, system files or names over 255 bytes).",
                               "跳过了 \(total) 个项目（符号链接、特殊文件、系统文件或超过 255 字节的名字）。",
                               "\(total) 項目をスキップしました（リンク・特殊ファイル・システムファイル・255 バイト超の名前）。",
                               "跳過了 \(total) 個項目（符號連結、特殊檔案、系統檔案或超過 255 位元組的名字）。"))
            }
        }
        if parts.isEmpty {
            return l("Nothing was copied.", "没有拷贝任何文件。", "何もコピーしませんでした。", "沒有拷貝任何檔案。")
        }
        return parts.joined(separator: " ")
    }

    public func makeFolder(_ name: String, in folder: String, on id: String) async {
        await run(id, "mkdir") { link, turn in
            try await link.makeFolder(HandheldPath.join(folder, name))
            self.showListing(try await link.list(folder), asked: folder, turn)
        }
    }

    /// Deletes `names` in `folder`, the folder of the listing they were chosen in.
    public func delete(_ names: [String], in folder: String, on id: String) async {
        await run(id, "delete") { link, turn in
            try await link.delete(names.map { HandheldPath.join(folder, $0) })
            self.showListing(try await link.list(folder), asked: folder, turn)
            if let freshInfo = try? await link.info(), self.isCurrent(turn), self.infos[id] != freshInfo { self.infos[id] = freshInfo }
        }
    }

    // MARK: System

    public func reloadInfo(_ id: String) async {
        await run(id, "info") { link, turn in
            let info = try await link.info()
            if self.isCurrent(turn) { self.infos[id] = info }
        }
    }

    /// Lightweight periodic `/api/info` refresh for the visible Handheld page: updates battery
    /// and storage quietly without flashing busy indicators, surfacing transient errors, or
    /// competing with active file transfers or system operations.
    public func refreshInfoSilently(_ id: String) async {
        guard connections[id] == .connected,
              let link = links[id],
              transfers[id] == nil,
              !pollingInfo.contains(id),
              !isBusy(id, "info"),
              !isBusy(id, "power"),
              !isBusy(id, "system") else { return }
        let turn = Turn(id: id, epoch: epochs[id, default: 0], generation: generation)
        pollingInfo.insert(id)
        defer { pollingInfo.remove(id) }
        guard let fresh = try? await link.info(), isCurrent(turn) else { return }
        if infos[id] != fresh { infos[id] = fresh }
    }

    /// The newest Gizlet OS release with a system update, read once a run.
    public func loadLatestSystem() async {
        guard latestSystem == nil else { return }
        if let known = app.flashModel.latestSystem {
            latestSystem = known
            return
        }
        await app.ensureSiteReady()
        latestSystem = try? await app.flashModel.makeFeed(app.site).latestRelease().system
    }

    /// The release a handheld can update to: newer than the Launcher it runs.
    public func systemUpdate(for id: String) -> OSSystemBundle? {
        guard let latest = latestSystem, let running = infos[id]?.system?.launcher, let have = OSReleaseVersion(running),
              let next = OSReleaseVersion(latest.tag), have < next else { return nil }
        return latest
    }

    /// Sends the newest release's Runtime and Launcher, as the handheld's own update would install them.
    public func updateSystem(_ id: String) async {
        guard let bundle = systemUpdate(for: id) else { return }
        let system = infos[id]?.system
        await run(id, "system") { link, turn in
            self.show(turn, Transfer(title: self.l("Downloading Gizlet OS \(bundle.tag)", "正在下载质子 OS \(bundle.tag)", "Gizlet OS \(bundle.tag) をダウンロード中", "正在下載質子 OS \(bundle.tag)"), fraction: nil))
            defer { self.show(turn, nil) }
            let folder = try await self.verifiedSystemBundle(bundle.tag)
            let uploads = try await self.uploadsFolder(link, turn)
            if system?.needsRuntimeUpdate(bundleTag: bundle.tag, bundleRuntimeSHA256: bundle.runtime.sha256) ?? true {
                let label = "Runtime \(bundle.tag)"
                let runtimeURL = folder.appendingPathComponent(bundle.runtime.path)
                let runtimeSize = (try? FileManager.default.attributesOfItem(atPath: runtimeURL.path)[.size] as? UInt64) ?? 0
                let runtimeMeter = TransferMeter(totalBytes: runtimeSize, itemCount: 1)
                runtimeMeter.beginItem(index: 1, name: label)
                let tracker = TransferTracker()
                defer { tracker.finish() }
                self.show(turn, runtimeMeter.snapshot(title: label, cancellable: true))
                _ = try await link.updateSystem(
                    .runtime, file: runtimeURL, uploads: uploads,
                    stage: self.stageReporter(turn, tracker: tracker, installingTitle: self.applyingTransferTitle(label)),
                    progress: self.meterUploadReporter(turn, tracker: tracker, meter: runtimeMeter, title: label, cancellable: true))
            }
            let launcherLabel = "Launcher \(bundle.tag)"
            let launcherURL = folder.appendingPathComponent(bundle.launcher.path)
            let launcherSize = (try? FileManager.default.attributesOfItem(atPath: launcherURL.path)[.size] as? UInt64) ?? 0
            let launcherMeter = TransferMeter(totalBytes: launcherSize, itemCount: 1)
            launcherMeter.beginItem(index: 1, name: launcherLabel)
            let launcherTracker = TransferTracker()
            defer { launcherTracker.finish() }
            self.show(turn, launcherMeter.snapshot(title: launcherLabel, cancellable: true))
            _ = try await link.updateSystem(
                .launcher, file: launcherURL, uploads: uploads,
                stage: self.stageReporter(turn, tracker: launcherTracker, installingTitle: self.applyingTransferTitle(launcherLabel)),
                progress: self.meterUploadReporter(turn, tracker: launcherTracker, meter: launcherMeter, title: launcherLabel, cancellable: true))
            guard self.isCurrent(turn) else { return }
            self.say(id, .success, self.l("Gizlet OS \(bundle.tag) is installed; restart the handheld to use it.", "质子 OS \(bundle.tag) 已装好，重启掌机后使用。",
                                          "Gizlet OS \(bundle.tag) をインストールしました。携帯機を再起動すると使えます。", "質子 OS \(bundle.tag) 已裝好，重新啟動掌機後使用。"))
        }
    }

    /// The release's system update on this Mac, checked file by file against its signed
    /// manifest; one found damaged is downloaded again and checked again.
    private func verifiedSystemBundle(_ tag: String) async throws -> URL {
        _ = try await app.flashModel.systemBundle(tag)
        do {
            try await app.flashModel.verifyBundle(tag)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            app.log.record("The system update of \(tag) on this Mac did not check out; downloading it again", error: error)
            _ = try await app.flashModel.systemBundle(tag)
            try await app.flashModel.verifyBundle(tag)
        }
        return try await app.flashModel.systemBundle(tag).folder
    }

    /// Applies a Runtime image (`.sqfs`) or a signed Launcher (`.gizlet`) chosen on this Mac.
    public func updateSystem(from file: URL, on id: String) async {
        let part: HandheldLink.SystemPart = file.pathExtension.lowercased() == "sqfs" ? .runtime : .launcher
        await run(id, "system") { link, turn in
            let uploads = try await self.uploadsFolder(link, turn)
            let label = file.lastPathComponent
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
            let meter = TransferMeter(totalBytes: size, itemCount: 1)
            meter.beginItem(index: 1, name: label)
            let tracker = TransferTracker()
            self.show(turn, meter.snapshot(title: label, cancellable: true))
            defer {
                tracker.finish()
                self.show(turn, nil)
            }
            let output = try await link.updateSystem(
                part, file: file, uploads: uploads,
                stage: self.stageReporter(turn, tracker: tracker, installingTitle: self.applyingTransferTitle(label)),
                progress: self.meterUploadReporter(turn, tracker: tracker, meter: meter, title: label, cancellable: true))
            let info = try? await link.info()
            guard self.isCurrent(turn) else { return }
            let last = output.split(separator: "\n").last.map(String.init) ?? ""
            self.say(id, .success, last.isEmpty ? self.l("Done.", "完成。", "完了しました。", "完成。") : last)
            if let info { self.infos[id] = info }
        }
    }

    public func power(_ what: HandheldLink.Power, on id: String) async {
        await run(id, "power") { link, turn in
            try await link.power(what)
            guard self.isCurrent(turn) else { return }
            self.say(id, .success, what == .reboot
                ? self.l("The handheld is restarting.", "掌机正在重启。", "携帯機を再起動しています。", "掌機正在重新啟動。")
                : self.l("The Launcher is restarting.", "Launcher 正在重启。", "Launcher を再起動しています。", "Launcher 正在重新啟動。"))
        }
        if what == .reboot { disconnect(id); selected = id }
    }

    public func handheldLogState(for id: String) -> HandheldLogState {
        handheldLogs[id] ?? HandheldLogState()
    }

    /// Switches the handheld log source (e.g. `*`, `session`, or a systemd unit), clearing any
    /// previous source's checkpoint and immediately fetching if logs are already shown.
    public func setLogUnit(_ unit: String, for id: String) {
        let normalized = HandheldLogs.normalizeUnit(unit)
        var state = handheldLogState(for: id)
        guard state.unit != normalized else { return }
        let wasOpen = state.text != nil
        logLoads[id, default: 0] += 1
        loadingLogs.remove(id)
        state.unit = normalized
        state.rawText = nil
        state.clearedSnapshot = nil
        state.error = nil
        if wasOpen {
            state.text = ""
            state.revision += 1
            state.resetCount += 1
        }
        handheldLogs[id] = state
        if wasOpen {
            Task { [weak self] in await self?.loadLogs(on: id) }
        }
    }

    /// Fetches the last `lines` lines for the selected handheld log source, applying any
    /// clear-history checkpoint so only newer lines appear after clearing.
    public func loadLogs(on id: String, lines: Int = HandheldLogs.defaultLines) async {
        guard let link = links[id] else { return }
        let load = logLoads[id, default: 0] + 1
        logLoads[id] = load
        let unit = handheldLogState(for: id).unit
        let turn = Turn(id: id, epoch: epochs[id, default: 0], generation: generation)
        loadingLogs.insert(id)
        defer { if logLoads[id] == load { loadingLogs.remove(id) } }
        do {
            let fetched = try await link.logs(unit: unit, lines: lines)
            guard isCurrent(turn), logLoads[id] == load, handheldLogState(for: id).unit == unit else { return }
            var state = handheldLogState(for: id)
            state.rawText = fetched
            state.text = HandheldLogs.afterCheckpoint(state.clearedSnapshot, current: fetched)
            state.revision += 1
            state.resetCount += 1
            state.error = nil
            handheldLogs[id] = state
        } catch {
            guard isCurrent(turn), logLoads[id] == load else { return }
            if error is CancellationError { return }
            switch error {
            case HandheldError.unreachable, HandheldError.mismatch:
                failed(id, error)
            default:
                var state = handheldLogState(for: id)
                state.error = l.handheldError(error)
                if state.text == nil { state.text = "" }
                handheldLogs[id] = state
            }
        }
    }

    /// Clears the visible handheld log and saves the current snapshot as a checkpoint so later
    /// refreshes only display lines emitted after the clear.
    public func clearLogs(on id: String) {
        var state = handheldLogState(for: id)
        guard state.text != nil else { return }
        state.clearedSnapshot = state.rawText ?? state.clearedSnapshot ?? ""
        state.text = ""
        state.revision += 1
        state.resetCount += 1
        state.error = nil
        handheldLogs[id] = state
    }

    public func saveLog(on id: String, unit: String? = nil, to destination: URL) async {
        let resolvedUnit = HandheldLogs.normalizeUnit(unit ?? handheldLogState(for: id).unit)
        await run(id, "log") { link, turn in
            try await link.saveLog(unit: resolvedUnit, to: destination)
            guard self.isCurrent(turn) else { return }
            self.say(id, .success, self.l("Saved the log.", "已保存日志。", "ログを保存しました。", "已儲存日誌。"))
        }
    }

    // MARK: From the Publish page

    /// The handhelds a package can go to now: on this network, newest first.
    public var reachable: [AccountDevice] { devices.filter { status(of: $0).isOnNetwork } }

    /// Downloads a gizlet's handheld package and installs it on a handheld, connecting first; true
    /// once installed. `tag` is the release to install, such as a Publish page row's; without one,
    /// the newest on `channel`. The handheld updates it from `channel` afterwards. With `replacing`, an
    /// update, it is installed only while the copy the update was found for is still the one on the
    /// handheld, from the same repository and on that channel: an update never brings back an app
    /// uninstalled meanwhile, nor replaces one installed since.
    public func installStore(_ repo: String, channel: StoreChannel, tag: String? = nil, replacing expected: HandheldUpdate? = nil,
                             includeOptionalAssets: Set<String> = [], on id: String) async -> Bool {
        notes[id] = nil
        if connections[id] != .connected {
            connect(id)
            while isConnecting(id) { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard connections[id] == .connected else { return false }
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-handheld-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var installed = false
        await run(id, "install") { link, turn in
            let downloadMeter = TransferMeter(totalBytes: nil, itemCount: 1)
            downloadMeter.beginItem(index: 1, name: repo)
            self.show(turn, downloadMeter.snapshot(title: repo, cancellable: true))
            defer { self.show(turn, nil) }
            await self.app.ensureSiteReady()
            let downloadTracker = TransferTracker()
            let report = self.meterUploadReporter(turn, tracker: downloadTracker, meter: downloadMeter, title: repo, cancellable: true)
            let cache = HandheldCache(directory: temp)
            let progress: @Sendable (UInt64, UInt64?) -> Void = { done, total in report(done, total ?? 0) }
            let package: CachedHandheldPackage
            do {
                defer { downloadTracker.finish() }
                package = if let tag {
                    try await cache.download(repo: repo, tag: tag, channel: channel, site: self.app.site, session: self.storeSession,
                                             includeOptionalAssets: includeOptionalAssets, progress: progress)
                } else {
                    try await cache.update(repo: repo, channel: channel, site: self.app.site, session: self.storeSession,
                                           includeOptionalAssets: includeOptionalAssets, progress: progress)
                }
            }
            guard let file = package.url else { throw HandheldCacheError.noHandheldPackage }
            var companionAssets: [HandheldAssetUpload] = []
            for asset in package.hostedAssets where asset.required || includeOptionalAssets.contains(asset.name) {
                guard let assetURL = cache.cachedAssetURL(for: asset) else {
                    throw StoreInstallError.badPackage
                }
                companionAssets.append(HandheldAssetUpload(fileName: assetPackFileName(id: package.id, name: asset.name), url: assetURL))
            }
            // An update installs only the app it was found for, from that repository; an explicit
            // install takes whatever the Store has under the name.
            if let expected, !expected.fits(package) {
                guard self.isCurrent(turn) else { return }
                let name = expected.program.name
                self.say(id, .failure, self.l("\(name)'s update now comes from another repository, so it wasn't installed. Its updates are checked again.",
                                              "\(name)的更新现在来自另一个仓库，所以没有安装。已重新检查它的更新。",
                                              "\(name)のアップデートが別のリポジトリのものになったため、インストールしませんでした。アップデートを確認し直しています。",
                                              "\(name)的更新現在來自另一個倉庫，所以沒有安裝。已重新檢查它的更新。"))
                self.updates[id]?[expected.program.id] = nil
                Task { [weak self] in await self?.checkUpdates(id) }
                return
            }
            // An update goes only to the copy it was found for: checked before the upload, and
            // again once the package is on the handheld, right before it is installed.
            let check: (@Sendable () async throws -> Void)? = expected.map { expected in
                { @MainActor in
                    let now = try await link.programs()
                    // A channel that cannot be read stops the update instead of being guessed.
                    let records = try await self.readOrigins(link, turn)
                    guard HandheldOrigins.isStill(expected, in: now, records: records) else {
                        throw StaleUpdate(programs: now, records: records)
                    }
                }
            }
            let result: HandheldInstalled
            do {
                try await check?()
                let uploads = try await self.uploadsFolder(link, turn)
                let label = file.lastPathComponent
                let fileSize = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
                let assetBytes = companionAssets.reduce(UInt64(0)) { sum, asset in
                    sum &+ ((try? FileManager.default.attributesOfItem(atPath: asset.url.path)[.size] as? UInt64) ?? 0)
                }
                let installMeter = TransferMeter(totalBytes: fileSize &+ assetBytes, itemCount: 1 + companionAssets.count)
                installMeter.beginItem(index: 1, name: label)
                let installTracker = TransferTracker()
                defer { installTracker.finish() }
                self.show(turn, installMeter.snapshot(title: label, cancellable: true))
                result = try await link.install(
                    file, uploads: uploads,
                    origin: HandheldOrigin(package, includedOptionalAssets: includeOptionalAssets),
                    assets: companionAssets, check: check,
                    stage: self.stageReporter(turn, tracker: installTracker, installingTitle: self.installingTransferTitle(label)),
                    progress: self.meterUploadReporter(turn, tracker: installTracker, meter: installMeter, title: label, cancellable: true))
            } catch let stale as StaleUpdate {
                guard self.isCurrent(turn), let name = expected?.program.name else { return }
                self.origins[id] = stale.records
                self.say(id, .failure, self.l("\(name) changed on the handheld, so the update wasn't installed. Its updates are checked again.",
                                              "\(name)在掌机上变了，所以没有安装这个更新。已重新检查它的更新。",
                                              "携帯機の\(name)が変わったため、アップデートはインストールしませんでした。アップデートを確認し直しています。",
                                              "\(name)在掌機上變了，所以沒有安裝這個更新。已重新檢查它的更新。"))
                self.show(stale.programs, on: id)
                return
            }
            installed = true
            let list = try? await link.programs()
            guard self.isCurrent(turn) else { return }
            self.say(id, .success, result.updated
                ? self.l("Updated \(result.name) to \(result.version).", "已把\(result.name)更新到 \(result.version)。", "\(result.name)を \(result.version) に更新しました。", "已把\(result.name)更新到 \(result.version)。")
                : self.l("Installed \(result.name) \(result.version).", "已安装\(result.name) \(result.version)。", "\(result.name) \(result.version) をインストールしました。", "已安裝\(result.name) \(result.version)。"))
            if let list { self.show(list, on: id) }
        }
        return installed
    }
}

/// An update whose app changed on the handheld since it was found: what the handheld has now.
private struct StaleUpdate: Error {
    var programs: [HandheldProgram]
    var records: [String: HandheldOrigins.Record]
}

/// Tracks one upload/install phase so late async byte-progress updates cannot overwrite the
/// installing stage, a subsequent transfer, or the cleared transfer state after completion.
private final class TransferTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var installing = false

    var isFinished: Bool { lock.withLock { finished } }

    func canReportUpload() -> Bool {
        lock.withLock { !finished && !installing }
    }

    func beginInstalling() -> Bool {
        lock.withLock {
            guard !finished else { return false }
            installing = true
            return true
        }
    }

    func finish() {
        lock.withLock { finished = true }
    }
}

/// Converts per-file cumulative byte updates into strictly non-negative deltas.
private final class MonotonicDelta: @unchecked Sendable {
    private let lock = NSLock()
    private var highWater: UInt64 = 0

    func advance(to bytes: UInt64) -> UInt64 {
        lock.withLock {
            guard bytes > highWater else { return 0 }
            let delta = bytes - highWater
            highWater = bytes
            return delta
        }
    }
}

/// Throttles high-frequency UI progress bar updates to at most ~10 Hz (100 ms interval).
private final class UIProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastEmit: TimeInterval = 0
    private let interval: TimeInterval

    init(interval: TimeInterval = 0.1) { self.interval = interval }

    func shouldEmit(force: Bool = false) -> Bool {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if force || lastEmit == 0 || now - lastEmit >= interval {
                lastEmit = now
                return true
            }
            return false
        }
    }
}

/// The model, held weakly, for callbacks from other threads.
private final class WeakModel: @unchecked Sendable {
    weak var model: RemoteModel?

    init(_ model: RemoteModel) { self.model = model }
}
