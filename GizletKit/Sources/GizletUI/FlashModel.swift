import AppKit
import GizletCore
import Observation

/// Writes a downloaded Gizlet OS image or a local file to the selected card.
///
/// A card is written only after the user confirms that exact medium. Its
/// identity includes the time it appeared, so taking it out and putting it
/// (or another) back in needs a new confirmation; the identity, and that it
/// is not a protected disk, are checked again just before the device is
/// opened, after authorization, and against the opened device itself.
@MainActor @Observable
public final class FlashModel {
    public enum Source: Equatable {
        case cached(OSBoard)
        case file(URL)
    }

    public enum Step: Equatable {
        case idle
        case preparing(PreparePhase, Double?)
        case authorizing
        case writing(Double)
        case verifying(Double)
        case done(String, keptData: Bool)
        /// Written and verified, but macOS could not eject it: something still uses it.
        case doneNotEjected(String, DiskIdentity, keptData: Bool)
        case failed(String)
    }

    unowned let app: AppModel
    let monitor = DiskMonitor()
    public private(set) var disks: [DiskInfo] = []
    public private(set) var protected: Set<String> = []
    private let library: OSImageCache
    private(set) var releases: [OSBoard: OSImageRelease] = [:]
    private(set) var installed: [OSBoard: PreparedImage]
    struct Transfer {
        var phase: PreparePhase = .downloading
        var fraction: Double?
    }
    private(set) var transfers: [OSBoard: Transfer] = [:]
    private(set) var downloadErrors: [OSBoard: String] = [:]
    private(set) var lastReleaseCheck: Date?
    public private(set) var releaseError: String?
    public var isCheckingRelease: Bool { releaseCheck != nil }
    public private(set) var prepared: PreparedImage?
    public private(set) var step = Step.idle
    public var source = Source.cached(.r36s) {
        didSet { if source != oldValue { prepared = nil } }
    }
    public var selection: String? {
        didSet { if selection != oldValue { confirming = nil } }
    }
    /// The card the confirmation dialog is asking about; cleared when it changes.
    /// The card the confirmation dialog names, as it was when the user asked to write it.
    public var confirming: DiskInfo?
    public private(set) var keepingData = false
    public var typedName = ""
    private var writer: CardWriter?
    private var started = false
    private var releaseCheck: Task<Void, Never>?
    private var siteGeneration = 0
    let allowDiskImages = ProcessInfo.processInfo.environment["GIZLET_ALLOW_DISK_IMAGES"] == "1"

    init(app: AppModel) {
        self.app = app
        library = OSImageCache(root: app.root.launcher.appendingPathComponent("os-images"))
        installed = library.installed()
        if let first = installed.keys.sorted(by: { $0.id < $1.id }).first { source = .cached(first) }
    }

    var cache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("io.gizlet.macos/os-images", isDirectory: true)
    }

    public func start() {
        guard !started else { return }
        started = true
        protected = protectedDisks(extraPaths: [Bundle.main.bundleURL, app.root.url])
        monitor.onChange = { [weak self] disks in
            Task { @MainActor in self?.disksChanged(disks) }
        }
        monitor.onDisappear = { [weak self] name in
            Task { @MainActor in self?.diskDisappeared(name) }
        }
        monitor.start()
    }

    func siteDidChange() {
        siteGeneration += 1
        releaseCheck?.cancel()
        releaseCheck = nil
        releases = [:]
        lastReleaseCheck = nil
        releaseError = nil
        Task { await loadRelease() }
    }

    public func loadRelease() async {
        if let releaseCheck {
            await releaseCheck.value
            return
        }
        await app.ensureSiteReady()
        if let releaseCheck {
            await releaseCheck.value
            return
        }
        let generation = siteGeneration
        let site = app.site
        let check = Task {
            defer {
                if siteGeneration == generation {
                    releaseCheck = nil
                }
            }
            do {
                let loaded = try await OSReleaseFeed(site: site).latestImages()
                guard !Task.isCancelled, siteGeneration == generation else { return }
                releases = loaded
                lastReleaseCheck = Date()
                releaseError = nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, siteGeneration == generation else { return }
                app.log.record("Could not check for Gizlet OS updates", error: error)
                releaseError = app.l.describe(error)
            }
        }
        releaseCheck = check
        await check.value
    }

    var boards: [OSBoard] {
        Set(installed.keys).union(releases.keys).union(transfers.keys).sorted { $0.id < $1.id }
    }

    func availableImage(for board: OSBoard) -> OSImageRelease? {
        guard let remote = releases[board], let version = ReleaseVersion(remote.tag) else { return nil }
        if let tag = installed[board]?.releaseTag, let local = ReleaseVersion(tag), version <= local { return nil }
        return remote
    }

    func canDownload(_ board: OSBoard) -> Bool {
        transfers[board] == nil && (source != .cached(board) || (!isBusy && confirming == nil))
    }

    func download(_ board: OSBoard) async {
        guard canDownload(board), let release = availableImage(for: board) else { return }
        transfers[board] = Transfer()
        downloadErrors[board] = nil
        defer { transfers[board] = nil }
        do {
            let image = try await library.install(release, for: board, previousDownloads: cache) { phase, done, total in
                let fraction = total.flatMap { $0 > 0 ? Double(done) / Double($0) : nil }
                Task { @MainActor [weak self] in
                    guard self?.transfers[board] != nil else { return }
                    self?.transfers[board] = Transfer(phase: phase, fraction: fraction)
                }
            }
            let wasEmpty = installed.isEmpty
            installed[board] = image
            if wasEmpty, case .cached = source { source = .cached(board) }
            if source == .cached(board) { prepared = nil }
        } catch {
            downloadErrors[board] = app.l.describe(error)
            app.log.record("Could not cache \(board.id) \(release.tag)", error: error)
        }
    }

    var sourceReady: Bool {
        if case .cached(let board) = source { return installed[board] != nil && transfers[board] == nil }
        return true
    }

    public var isWriting: Bool {
        switch step {
        case .authorizing, .writing, .verifying: true
        default: false
        }
    }

    public var isBusy: Bool {
        if case .preparing = step { return true }
        return isWriting
    }

    public func problem(_ disk: DiskInfo) -> String? {
        diskProblem(disk, protected: protected, allowDiskImages: allowDiskImages)
    }

    /// Cards that may be written first, then the rest of the external disks, each smallest first.
    public var listedDisks: [DiskInfo] {
        disks.filter { !$0.isInternal || $0.isRemovable || problem($0) == nil }
            .sorted { (problem($0) == nil ? 0 : 1, $0.size) < (problem($1) == nil ? 0 : 1, $1.size) }
    }

    public var selectedDisk: DiskInfo? {
        disks.first { $0.bsdName == selection }
    }

    private func disksChanged(_ disks: [DiskInfo]) {
        self.disks = disks
        if let confirming, monitor.describe(confirming.bsdName)?.identity != confirming.identity {
            self.confirming = nil
        }
        if selection == nil, let first = listedDisks.first(where: { problem($0) == nil }) {
            selection = first.bsdName
        }
    }

    private func diskDisappeared(_ name: String) {
        if confirming?.bsdName == name { confirming = nil }
        if selection == name, !isWriting { selection = nil }
    }

    // MARK: Writing

    /// Prepares the image if needed, then asks to confirm the selected card.
    public func requestWrite(keepData: Bool = false) async {
        guard let disk = selectedDisk, problem(disk) == nil, !isBusy, confirming == nil, sourceReady else { return }
        guard !keepData || disk.volumeNames.contains("GIZLETBOOT") else { return }
        let identity = disk.identity
        if prepared == nil {
            await prepare()
            guard prepared != nil else { return }
        }
        // The dialog names the card chosen when Write was pressed, and only if it is still there.
        guard selection == identity.bsdName, let current = monitor.describe(identity.bsdName), current.identity == identity else {
            app.log.record("Flash: card changed before confirmation.")
            step = .failed(app.l.describe(FlashError.cardChanged))
            return
        }
        typedName = ""
        keepingData = keepData
        confirming = current
    }

    public func prepare() async {
        switch source {
        case .cached(let board):
            prepared = installed[board]
            step = .idle
        case .file(let url):
            app.log.record("Flash: preparing a local image.")
            step = .preparing(.verifying, nil)
            do {
                prepared = try await ImagePreparer(cache: cache).prepare(.file(url)) { phase, done, total in
                    let fraction = total.flatMap { $0 > 0 ? Double(done) / Double($0) : nil }
                    Task { @MainActor [weak self] in
                        if case .preparing = self?.step { self?.step = .preparing(phase, fraction) }
                    }
                }
                step = .idle
            } catch {
                app.log.record("Flash: image preparation failed", error: error)
                step = .failed(app.l.describe(error))
            }
        }
    }

    /// Re-reads the card: the same medium that was confirmed, and still allowed.
    private func confirmedDisk(_ identity: DiskIdentity) throws -> DiskInfo {
        let paths = [Bundle.main.bundleURL, app.root.url] + (prepared.map { [$0.url] } ?? [])
        protected = protectedDisks(extraPaths: paths)
        guard let disk = monitor.describe(identity.bsdName), disk.identity == identity else { throw FlashError.cardChanged }
        if let problem = problem(disk) { throw FlashError.disk(app.l("This disk cannot be written: \(problem)", "不能写入这个磁盘：\(problem)", "このディスクには書き込めません：\(problem)", "不能寫入這個磁碟：\(problem)")) }
        return disk
    }

    /// Writes the confirmed card. `identity` is the medium the user confirmed.
    public func write(confirmed identity: DiskIdentity, keepData: Bool) async {
        confirming = nil
        guard let image = prepared, !isWriting else { return }
        // A local image may have been replaced since it was checked: check it again before the card is touched.
        step = .preparing(.verifying, nil)
        let unchanged = await Task.detached(priority: .userInitiated) {
            (try? FileManager.default.attributesOfItem(atPath: image.url.path)[.size] as? UInt64) == image.size
                && (try? sha256(of: image.url)) == image.sha256
        }.value
        guard unchanged else {
            app.log.record("Flash: the prepared image changed. Nothing was written.")
            prepared = nil
            if case .cached(let board) = source {
                try? library.discard(board, ifMatching: image)
                installed[board] = nil
                if let next = installed.keys.sorted(by: { $0.id < $1.id }).first { source = .cached(next) }
                step = .failed(app.l("The cached image changed. Download it again in Updates.", "本地镜像已变更。请前往「更新」重新下载。", "保存済みイメージが変更されています。「更新」で再ダウンロードしてください。", "本機映像檔已變更。請前往「更新」重新下載。"))
                return
            }
            step = .failed(app.l("The image file changed since it was checked; nothing was written. Write again to check it anew.",
                                 "镜像文件在校验之后发生了变化，没有写入任何内容。请重新写入，以便再次校验。", "検証後にイメージファイルが変更されたため、書き込みは行われませんでした。書き込みをやり直して再検証してください。", "映像檔檔案在驗證之後發生了變化，沒有寫入任何內容。請重新寫入，以便再次驗證。"))
            return
        }
        let bsdName = identity.bsdName
        app.log.record("Flash: confirmed \(bsdName), image size \(image.size) bytes, keep data: \(keepData).")
        step = .authorizing
        monitor.setMountsBlocked(true, for: bsdName)
        var descriptor: Int32 = -1
        defer {
            if descriptor >= 0 { close(descriptor) }
            monitor.setMountsBlocked(false, for: bsdName)
            app.updateModel.finishWhenIdle()
        }
        do {
            let disk = try confirmedDisk(identity)
            try await monitor.unmount(bsdName)
            let path = disk.rawDevicePath
            descriptor = try await Task.detached { try AuthOpen.open(path) }.value
            // The password dialog takes time: the card must still be the confirmed one.
            _ = try confirmedDisk(identity)
            var opened = stat(), named = stat()
            guard fstat(descriptor, &opened) == 0, stat(path, &named) == 0, opened.st_rdev == named.st_rdev,
                  opened.st_mode & S_IFMT == S_IFCHR else { throw FlashError.cardChanged }

            step = .writing(0)
            app.log.record("Flash: writing \(bsdName).")
            let writer = CardWriter()
            self.writer = writer
            let fd = descriptor
            let reporter = ProgressThrottle { [weak self] phase, fraction in
                Task { @MainActor in
                    guard let self, self.isWriting else { return }
                    if phase == .verifying, case .writing = self.step {
                        self.app.log.record("Flash: reading back the card.")
                    }
                    self.step = phase == .writing ? .writing(fraction) : .verifying(fraction)
                }
            }
            try await Task.detached(priority: .userInitiated) {
                try writer.write(image, to: fd, blockSize: disk.blockSize, capacity: disk.size, keepData: keepData) { phase, done, total in
                    reporter.report(phase, total > 0 ? Double(done) / Double(total) : 0)
                }
            }.value
            app.log.record("Flash: card written and verified.")
            close(descriptor)
            descriptor = -1
            // Safe to remove only once ejected; a card already taken out is gone anyway.
            if monitor.describe(bsdName)?.identity == identity {
                do {
                    try await monitor.eject(bsdName)
                    step = .done(disk.displayName, keptData: keepData)
                } catch {
                    app.log.record("Flash: card was verified but could not eject", error: error)
                    step = .doneNotEjected(disk.displayName, identity, keptData: keepData)
                }
            } else {
                step = .done(disk.displayName, keptData: keepData)
            }
        } catch {
            app.log.record("Flash: write or verification interrupted", error: error)
            step = .failed(app.l.describe(error))
        }
        writer = nil
    }

    /// Tries again to eject a written card that something was using.
    public func ejectAgain() async {
        guard case .doneNotEjected(let name, let identity, let keepData) = step else { return }
        guard monitor.describe(identity.bsdName)?.identity == identity else {
            step = .done(name, keptData: keepData)
            return
        }
        if (try? await monitor.eject(identity.bsdName)) != nil { step = .done(name, keptData: keepData) }
    }

    public func cancel() {
        writer?.cancel()
    }

    public func reset() {
        if !isBusy { step = .idle }
    }
}

/// Passes on progress at most every half percent, from the writing thread.
final class ProgressThrottle: @unchecked Sendable {
    private let send: (WritePhase, Double) -> Void
    private var last: (WritePhase, Double)?
    private let lock = NSLock()

    init(_ send: @escaping (WritePhase, Double) -> Void) {
        self.send = send
    }

    func report(_ phase: WritePhase, _ fraction: Double) {
        lock.lock()
        let due = last == nil || last!.0 != phase || fraction - last!.1 >= 0.005 || fraction >= 1
        if due { last = (phase, fraction) }
        lock.unlock()
        if due { send(phase, fraction) }
    }
}
