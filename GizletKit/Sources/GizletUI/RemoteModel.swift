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

    /// A file on its way to a handheld.
    public struct Transfer: Equatable {
        public var title: String
        public var fraction: Double?
    }

    public enum Tab: String, CaseIterable, Identifiable {
        case apps, files, system
        public var id: String { rawValue }
    }

    unowned let app: AppModel
    /// Makes the Bonjour browser; tests make none.
    var makeBrowser: (@escaping @Sendable ([HandheldBrowser.Service], HandheldBrowser.State) -> Void) -> HandheldBrowser? = { HandheldBrowser(onChange: $0) }
    /// Checks the key an address presents; tests answer without a network.
    var probe: @Sendable (String, String?) async -> HandheldProbe.Answer = { await HandheldProbe.check($0, expected: $1) }
    /// The address a Bonjour service answers at.
    var resolve: @Sendable (HandheldBrowser.Service) async -> String? = { await HandheldBrowser.resolve($0) }
    /// Makes the connection to a handheld; tests pass a session of their own.
    var makeLink: (String, String, URL, @escaping @Sendable (String) async throws -> String) -> HandheldLink = {
        HandheldLink(deviceID: $0, key: $1, base: $2, ticket: $3)
    }

    /// The account's handhelds, as gizlet.io lists them.
    public private(set) var devices: [AccountDevice] = []
    public private(set) var loaded = false
    public private(set) var listProblem: String?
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
    public private(set) var listings: [String: HandheldListing] = [:]
    public private(set) var folders: [String: String] = [:]
    public var tabs: [String: Tab] = [:]
    public private(set) var busy: Set<String> = []
    public private(set) var transfers: [String: Transfer] = [:]
    public var notes: [String: Note] = [:]
    /// The newest Gizlet OS release with a system update, once read.
    public private(set) var latestSystem: OSSystemBundle?

    private var links: [String: HandheldLink] = [:]
    /// The task connecting to each handheld, cancelled when its link goes.
    private var connectTasks: [String: Task<Void, Never>] = [:]
    /// Goes up for a handheld whenever its link goes, so what the old link brings back is dropped.
    private var epochs: [String: Int] = [:]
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
    func start() {
        guard !started else { return }
        started = true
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
        found = [:]
        presented = [:]
        connections = [:]
        infos = [:]
        programs = [:]
        listings = [:]
        folders = [:]
        transfers = [:]
        notes = [:]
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
        guard isSignedIn else { return }
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < 15 { return }
        refresh()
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
            let advertised = services.filter { $0.keyPrefix == prefix }.compactMap { resolved[$0] }
            let addresses = unique(advertised + lan.addresses + (found[device.id].map { [$0] } ?? []))
            var confirmed: String?
            var other: (address: String, key: String)?
            await withTaskGroup(of: (String, HandheldProbe.Answer).self) { group in
                for address in addresses { group.addTask { [probe] in (address, await probe(address, lan.key)) } }
                for await (address, answer) in group {
                    switch answer {
                    case .confirmed:
                        // Prefer the address Bonjour gave, else the first to answer.
                        if confirmed == nil || advertised.contains(address) && !advertised.contains(confirmed!) { confirmed = address }
                    case .other(let key) where advertised.contains(address):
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
                programs[id] = loadedPrograms
                connections[id] = .connected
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

    /// Ends a handheld's link: the connection under way stops, the link asks nothing more of
    /// gizlet.io or the handheld, and whatever it still brings back is dropped.
    private func drop(_ id: String) {
        epochs[id, default: 0] += 1
        connectTasks[id]?.cancel()
        connectTasks[id] = nil
        if let link = links[id] { Task { await link.disconnect() } }
        links[id] = nil
        connections[id] = nil
        infos[id] = nil
        programs[id] = nil
        listings[id] = nil
        transfers[id] = nil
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
        if let link = links[id] { Task { await link.disconnect() } }
        links[id] = nil
    }

    /// Runs `body` on a connected handheld with `what` marked busy; a failure becomes a note or the connection's state.
    private func run(_ id: String, _ what: String, _ body: @escaping (HandheldLink) async throws -> Void) async {
        guard let link = links[id] else { return }
        let key = "\(id):\(what)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        let generation = generation
        let epoch = epochs[id, default: 0]
        do {
            try await body(link)
        } catch {
            guard generation == self.generation, epochs[id, default: 0] == epoch else { return }
            failed(id, error)
        }
    }

    public func isBusy(_ id: String, _ what: String) -> Bool { busy.contains("\(id):\(what)") }

    private func say(_ id: String, _ kind: Note.Kind, _ text: String) {
        notes[id] = Note(kind: kind, text: text)
    }

    // MARK: Apps

    public func reloadPrograms(_ id: String) async {
        await run(id, "programs") { link in
            let list = try await link.programs()
            self.programs[id] = list
        }
    }

    public func uninstall(_ program: HandheldProgram, on id: String) async {
        await run(id, "program:\(program.id)") { link in
            try await link.uninstall(program.id)
            self.say(id, .success, self.l("Uninstalled \(program.name).", "已卸载\(program.name)。", "\(program.name)をアンインストールしました。", "已解除安裝\(program.name)。"))
            self.programs[id] = try await link.programs()
        }
    }

    /// Sends a `.gzl` to the handheld and installs it there.
    public func install(_ file: URL, on id: String, removeAfter: Bool = false) async {
        await run(id, "install") { link in
            defer { if removeAfter { try? FileManager.default.removeItem(at: file) } }
            let uploads = try await self.uploadsFolder(id, link)
            self.transfers[id] = Transfer(title: file.lastPathComponent, fraction: 0)
            defer { self.transfers[id] = nil }
            let installed = try await link.install(file, uploads: uploads, progress: self.reporter(id))
            self.say(id, .success, installed.updated
                ? self.l("Updated \(installed.name) to \(installed.version).", "已把\(installed.name)更新到 \(installed.version)。", "\(installed.name)を \(installed.version) に更新しました。", "已把\(installed.name)更新到 \(installed.version)。")
                : self.l("Installed \(installed.name) \(installed.version).", "已安装\(installed.name) \(installed.version)。", "\(installed.name) \(installed.version) をインストールしました。", "已安裝\(installed.name) \(installed.version)。"))
            self.programs[id] = try await link.programs()
        }
    }

    /// Installs a starred gizlet's handheld package kept on this Mac.
    public func installFavorite(_ gizlet: String, on id: String) async {
        guard let url = app.handheldModel.packages[gizlet]?.url else { return }
        await install(url, on: id)
    }

    /// Starred gizlets whose handheld package is on this Mac, by name.
    public var favoritePackages: [(id: String, name: String)] {
        app.handheldModel.packages.filter { $0.value.url != nil }.keys
            .map { (id: $0, name: app.handheldModel.name(of: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func uploadsFolder(_ id: String, _ link: HandheldLink) async throws -> String {
        if let info = infos[id] { return info.uploads }
        let info = try await link.info()
        infos[id] = info
        return info.uploads
    }

    private func reporter(_ id: String) -> @Sendable (UInt64, UInt64) -> Void {
        { done, total in
            Task { @MainActor [weak self] in
                guard self?.transfers[id] != nil else { return }
                self?.transfers[id]?.fraction = total > 0 ? Double(done) / Double(total) : nil
            }
        }
    }

    // MARK: Files

    public func folder(of id: String) -> String {
        folders[id] ?? infos[id]?.places.first?.path ?? "/"
    }

    public func list(_ id: String, path: String? = nil) async {
        let path = path ?? folder(of: id)
        await run(id, "list") { link in
            let listing = try await link.list(path)
            self.folders[id] = listing.path
            self.listings[id] = listing
        }
    }

    public func download(_ name: String, on id: String, to destination: URL) async {
        let path = HandheldPath.join(folder(of: id), name)
        await run(id, "download") { link in
            self.transfers[id] = Transfer(title: name, fraction: nil)
            defer { self.transfers[id] = nil }
            try await link.download(path, to: destination)
            self.say(id, .success, self.l("Saved \(name).", "已保存\(name)。", "\(name)を保存しました。", "已儲存\(name)。"))
        }
    }

    /// Sends files into the folder shown.
    public func upload(_ files: [URL], on id: String) async {
        let folder = folder(of: id)
        await run(id, "upload") { link in
            for file in files where !file.hasDirectoryPath {
                self.transfers[id] = Transfer(title: file.lastPathComponent, fraction: 0)
                _ = try await link.upload(file, to: HandheldPath.join(folder, file.lastPathComponent), progress: self.reporter(id))
            }
            self.transfers[id] = nil
            self.listings[id] = try await link.list(folder)
        }
        transfers[id] = nil
    }

    public func makeFolder(_ name: String, on id: String) async {
        let folder = folder(of: id)
        await run(id, "mkdir") { link in
            try await link.makeFolder(HandheldPath.join(folder, name))
            self.listings[id] = try await link.list(folder)
        }
    }

    public func delete(_ names: [String], on id: String) async {
        let folder = folder(of: id)
        await run(id, "delete") { link in
            try await link.delete(names.map { HandheldPath.join(folder, $0) })
            self.listings[id] = try await link.list(folder)
        }
    }

    // MARK: System

    public func reloadInfo(_ id: String) async {
        await run(id, "info") { link in self.infos[id] = try await link.info() }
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
        guard let latest = latestSystem, let running = infos[id]?.system?.launcher, let have = ReleaseVersion(running),
              let next = ReleaseVersion(latest.tag), have < next else { return nil }
        return latest
    }

    /// Sends the newest release's Runtime and Launcher, as the handheld's own update would install them.
    public func updateSystem(_ id: String) async {
        guard let bundle = systemUpdate(for: id) else { return }
        let runningRuntime = infos[id]?.system?.runtime
        await run(id, "system") { link in
            self.transfers[id] = Transfer(title: self.l("Downloading Gizlet OS \(bundle.tag)", "正在下载质子 OS \(bundle.tag)", "Gizlet OS \(bundle.tag) をダウンロード中", "正在下載質子 OS \(bundle.tag)"), fraction: nil)
            defer { self.transfers[id] = nil }
            let folder = try await self.verifiedSystemBundle(bundle.tag)
            let uploads = try await self.uploadsFolder(id, link)
            if runningRuntime != bundle.tag {
                self.transfers[id] = Transfer(title: "Runtime \(bundle.tag)", fraction: 0)
                _ = try await link.updateSystem(.runtime, file: folder.appendingPathComponent(bundle.runtime.path), uploads: uploads, progress: self.reporter(id))
            }
            self.transfers[id] = Transfer(title: "Launcher \(bundle.tag)", fraction: 0)
            _ = try await link.updateSystem(.launcher, file: folder.appendingPathComponent(bundle.launcher.path), uploads: uploads, progress: self.reporter(id))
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
        await run(id, "system") { link in
            let uploads = try await self.uploadsFolder(id, link)
            self.transfers[id] = Transfer(title: file.lastPathComponent, fraction: 0)
            defer { self.transfers[id] = nil }
            let output = try await link.updateSystem(part, file: file, uploads: uploads, progress: self.reporter(id))
            let last = output.split(separator: "\n").last.map(String.init) ?? ""
            self.say(id, .success, last.isEmpty ? self.l("Done.", "完成。", "完了しました。", "完成。") : last)
            self.infos[id] = try? await link.info()
        }
    }

    public func power(_ what: HandheldLink.Power, on id: String) async {
        await run(id, "power") { link in
            try await link.power(what)
            self.say(id, .success, what == .reboot
                ? self.l("The handheld is restarting.", "掌机正在重启。", "携帯機を再起動しています。", "掌機正在重新啟動。")
                : self.l("The Launcher is restarting.", "Launcher 正在重启。", "Launcher を再起動しています。", "Launcher 正在重新啟動。"))
        }
        if what == .reboot { disconnect(id); selected = id }
    }

    public func saveLog(on id: String, to destination: URL) async {
        await run(id, "log") { link in
            try await link.saveLog(to: destination)
            self.say(id, .success, self.l("Saved the log.", "已保存日志。", "ログを保存しました。", "已儲存日誌。"))
        }
    }

    // MARK: From the Publish page

    /// The handhelds a package can go to now: on this network, newest first.
    public var reachable: [AccountDevice] { devices.filter { status(of: $0).isOnNetwork } }

    /// Downloads a gizlet's newest handheld package on `channel` and installs it on a handheld,
    /// connecting first; true once installed.
    public func installStore(_ repo: String, channel: StoreChannel, on id: String) async -> Bool {
        notes[id] = nil
        if connections[id] != .connected {
            connect(id)
            while isConnecting(id) { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard connections[id] == .connected else { return false }
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-handheld-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var installed = false
        await run(id, "install") { link in
            self.transfers[id] = Transfer(title: repo, fraction: nil)
            defer { self.transfers[id] = nil }
            await self.app.ensureSiteReady()
            let report = self.reporter(id)
            let package = try await HandheldCache(directory: temp).update(repo: repo, channel: channel, site: self.app.site) { done, total in
                report(done, total ?? 0)
            }
            guard let file = package.url else { throw HandheldCacheError.noHandheldPackage }
            let uploads = try await self.uploadsFolder(id, link)
            self.transfers[id] = Transfer(title: file.lastPathComponent, fraction: 0)
            let result = try await link.install(file, uploads: uploads, progress: self.reporter(id))
            installed = true
            self.say(id, .success, self.l("Installed \(result.name) \(result.version).", "已安装\(result.name) \(result.version)。", "\(result.name) \(result.version) をインストールしました。", "已安裝\(result.name) \(result.version)。"))
            self.programs[id] = try? await link.programs()
        }
        return installed
    }
}

/// The model, held weakly, for callbacks from other threads.
private final class WeakModel: @unchecked Sendable {
    weak var model: RemoteModel?

    init(_ model: RemoteModel) { self.model = model }
}
