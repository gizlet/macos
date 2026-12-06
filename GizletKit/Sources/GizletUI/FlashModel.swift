import AppKit
import GizletCore
import Observation

/// The Gizlet OS images and the cards they go on: the downloaded image of each
/// handheld with its release's offline system update, a local image file, and
/// the disks that may be written. `CardModel` writes and manages cards with them.
///
/// A card is opened only after the user chose or confirmed that exact medium.
/// Its identity includes the time it appeared, so taking it out and putting it
/// (or another) back in needs a new confirmation; the identity, and that it
/// is not a protected disk, are checked again just before the device is
/// opened, after authorization, and against the opened device itself.
@MainActor @Observable
public final class FlashModel {
    public enum Source: Equatable {
        case cached(OSBoard)
        case file(URL)
    }

    unowned let app: AppModel
    let monitor = DiskMonitor()
    public private(set) var disks: [DiskInfo] = []
    public private(set) var protected: Set<String> = []
    private let library: OSImageCache
    let bundles: OSBundleCache
    private(set) var releases: [OSBoard: OSImageRelease] = [:]
    /// The newest release's offline system update, when its manifest has one.
    private(set) var latestSystem: OSSystemBundle?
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
    public var source = Source.cached(.r36s) {
        didSet { if source != oldValue { prepared = nil } }
    }
    /// The boot partition `features` of each image read, by SHA-256.
    private var cachedFeatures: [String: Set<String>] = [:]
    public var selection: String?
    private var started = false
    private var releaseCheck: Task<Void, Never>?
    private var siteGeneration = 0
    let allowDiskImages = ProcessInfo.processInfo.environment["GIZLET_ALLOW_DISK_IMAGES"] == "1"

    init(app: AppModel) {
        self.app = app
        library = OSImageCache(root: app.root.launcher.appendingPathComponent("os-images"))
        bundles = OSBundleCache(root: app.root.launcher.appendingPathComponent("os-bundles"))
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
        latestSystem = nil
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
                let loaded = try await OSReleaseFeed(site: site).latestRelease()
                guard !Task.isCancelled, siteGeneration == generation else { return }
                releases = loaded.images
                latestSystem = loaded.system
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
        transfers[board] == nil && (source != .cached(board) || !isBusy)
    }

    /// Downloads the board's newest image and its release's offline system update.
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
            if let system = latestSystem, system.tag == release.tag {
                transfers[board] = Transfer(phase: .downloading, fraction: nil)
                _ = try await bundles.install(system, keeping: keptBundleTags) { done, total in
                    let fraction = total.flatMap { $0 > 0 ? Double(done) / Double($0) : nil }
                    Task { @MainActor [weak self] in
                        guard self?.transfers[board] != nil else { return }
                        self?.transfers[board] = Transfer(phase: .downloading, fraction: fraction)
                    }
                }
            }
        } catch {
            downloadErrors[board] = app.l.describe(error)
            app.log.record("Could not cache \(board.id) \(release.tag)", error: error)
        }
    }

    /// The releases of the cached images, and of a system update a pending card change copies, whose bundles are kept.
    private var keptBundleTags: Set<String> {
        Set(installed.values.compactMap(\.releaseTag)).union(app.cardModel?.protectedSystemTags ?? [])
    }

    /// The offline system update of release `tag` on this Mac, downloading it first if it is not.
    func systemBundle(_ tag: String) async throws -> (folder: URL, bytes: UInt64) {
        if let installed = bundles.installed(tag) { return installed }
        await app.ensureSiteReady()
        let bundle = try await OSReleaseFeed(site: app.site).release(tag: tag)
        _ = try await bundles.install(bundle, keeping: keptBundleTags)
        guard let installed = bundles.installed(tag) else { throw FlashError.release("the system update of \(tag) did not download") }
        return installed
    }

    /// Checks the system update of `tag` on this Mac against its signed manifest; a damaged one is removed.
    func verifyBundle(_ tag: String) async throws {
        try await bundles.verify(tag, feed: OSReleaseFeed(site: app.site))
    }

    var sourceReady: Bool {
        if case .cached(let board) = source { return installed[board] != nil && transfers[board] == nil }
        return true
    }

    /// The downloaded image of the source, when it is one.
    var cachedImage: PreparedImage? {
        if case .cached(let board) = source { return installed[board] }
        return nil
    }

    /// Whether a card is being written: the Launcher's own update waits for it.
    public var isWriting: Bool { app.cardModel?.isWriting ?? false }

    public var isBusy: Bool { app.cardModel?.isBusy ?? false }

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
        app.cardModel?.disksChanged()
        if selection == nil, let first = listedDisks.first(where: { problem($0) == nil }) {
            selection = first.bsdName
        }
    }

    private func diskDisappeared(_ name: String) {
        app.cardModel?.diskDisappeared(name)
        if selection == name, !isWriting { selection = nil }
    }

    // MARK: Images

    /// The image to write: the downloaded one, or a local file unpacked and hashed.
    func prepare(progress: @escaping @Sendable (PreparePhase, Double?) -> Void) async throws -> PreparedImage {
        if let prepared { return prepared }
        switch source {
        case .cached(let board):
            guard let image = installed[board] else { throw FlashError.image("Download a system image in Updates first") }
            prepared = image
            return image
        case .file(let url):
            app.log.record("Card: preparing a local image.")
            let image = try await ImagePreparer(cache: cache).prepare(.file(url)) { phase, done, total in
                progress(phase, total.flatMap { $0 > 0 ? Double(done) / Double($0) : nil })
            }
            prepared = image
            return image
        }
    }

    /// Checks again that the image is the one prepared: a file may have been
    /// replaced since. A changed cached image is discarded.
    func checkUnchanged(_ image: PreparedImage) async throws {
        let unchanged = await Task.detached(priority: .userInitiated) {
            (try? FileManager.default.attributesOfItem(atPath: image.url.path)[.size] as? UInt64) == image.size
                && (try? sha256(of: image.url)) == image.sha256
        }.value
        guard !unchanged else { return }
        app.log.record("Card: the prepared image changed. Nothing was written.")
        prepared = nil
        if case .cached(let board) = source {
            try? library.discard(board, ifMatching: image)
            installed[board] = nil
            if let next = installed.keys.sorted(by: { $0.id < $1.id }).first { source = .cached(next) }
            throw FlashError.image(app.l("The cached image changed. Download it again in Updates.", "本地镜像已变更。请前往「更新」重新下载。", "保存済みイメージが変更されています。「更新」で再ダウンロードしてください。", "本機映像檔已變更。請前往「更新」重新下載。"))
        }
        throw FlashError.image(app.l("The image file changed since it was checked; nothing was written. Write again to check it anew.",
                                     "镜像文件在校验之后发生了变化，没有写入任何内容。请重新写入，以便再次校验。", "検証後にイメージファイルが変更されたため、書き込みは行われませんでした。書き込みをやり直して再検証してください。", "映像檔檔案在驗證之後發生了變化，沒有寫入任何內容。請重新寫入，以便再次驗證。"))
    }

    /// The boot partition `features` of an image, read from the file.
    func features(of image: PreparedImage) async -> Set<String> {
        if let known = cachedFeatures[image.sha256] { return known }
        let url = image.url
        let features = await Task.detached(priority: .userInitiated) { () -> Set<String> in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
            defer { try? handle.close() }
            let read: (UInt64, Int) throws -> Data = { offset, count in
                try handle.seek(toOffset: offset)
                return try handle.read(upToCount: count) ?? Data()
            }
            guard let layout = try? CardLayout.read(read), let boot = try? BootInfo.read(layout: layout, read) else { return [] }
            return boot.features
        }.value
        cachedFeatures[image.sha256] = features
        return features
    }

    // MARK: Cards

    /// Re-reads the card: the same medium that was chosen, and still allowed.
    func confirmedDisk(_ identity: DiskIdentity) throws -> DiskInfo {
        let paths = [Bundle.main.bundleURL, app.root.url] + (prepared.map { [$0.url] } ?? [])
        protected = protectedDisks(extraPaths: paths)
        guard let disk = monitor.describe(identity.bsdName), disk.identity == identity else { throw FlashError.cardChanged }
        if let problem = problem(disk) { throw FlashError.disk(app.l("This disk cannot be written: \(problem)", "不能写入这个磁盘：\(problem)", "このディスクには書き込めません：\(problem)", "不能寫入這個磁碟：\(problem)")) }
        return disk
    }

    /// Unmounts the card, keeps macOS from mounting it again, and opens the
    /// whole disk read/write through `authopen`, which asks for an administrator
    /// password once. The caller closes the descriptor and calls `release`.
    func authorize(_ identity: DiskIdentity) async throws -> (disk: DiskInfo, descriptor: Int32) {
        let bsdName = identity.bsdName
        monitor.setMountsBlocked(true, for: bsdName)
        var descriptor: Int32 = -1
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
            return (disk, descriptor)
        } catch {
            if descriptor >= 0 { close(descriptor) }
            monitor.setMountsBlocked(false, for: bsdName)
            throw error
        }
    }

    /// Lets macOS mount the card again.
    func release(_ bsdName: String) {
        monitor.setMountsBlocked(false, for: bsdName)
        app.updateModel.finishWhenIdle()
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
