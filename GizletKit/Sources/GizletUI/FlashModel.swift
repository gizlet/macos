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
    public enum Source: Equatable, Hashable {
        case cached(OSBoard)
        case file(URL)
    }

    unowned let app: AppModel
    let monitor = DiskMonitor()
    public private(set) var disks: [DiskInfo] = []
    public private(set) var protected: Set<String> = []
    private let imagesRoot: URL
    private let devImagesRoot: URL
    private var libraries: [OSReleaseChannel: OSImageCache]
    let bundles: OSBundleCache
    /// The session images and system updates download with; tests give their own.
    var session: URLSession = GizletHTTP.session {
        didSet {
            libraries = [
                .stable: OSImageCache(root: imagesRoot, session: session),
                .dev: OSImageCache(root: devImagesRoot, session: session),
            ]
        }
    }
    /// Makes the release feed of a site; tests give one with their own key and session.
    var makeFeed: (GizletSite) throws -> OSReleaseFeed = { try OSReleaseFeed(site: $0) }
    private(set) var releasesByChannel: [OSReleaseChannel: [OSBoard: OSImageRelease]] = [.stable: [:], .dev: [:]]
    /// The newest release's offline system update per channel, when its manifest has one.
    private(set) var latestSystems: [OSReleaseChannel: OSSystemBundle] = [:]
    private(set) var installedByChannel: [OSReleaseChannel: [OSBoard: PreparedImage]]
    struct Transfer {
        var phase: PreparePhase = .downloading
        var fraction: Double?
        /// The release downloading.
        var tag: String?
        /// Whether it is the release's Runtime and Launcher, which come after its image.
        var system = false
    }
    private(set) var transfersByTrack: [OSImageTrack: Transfer] = [:]
    private(set) var downloadErrorsByTrack: [OSImageTrack: String] = [:]
    private(set) var lastReleaseChecks: [OSReleaseChannel: Date] = [:]
    private(set) var releaseErrors: [OSReleaseChannel: String] = [:]
    public var isCheckingRelease: Bool { releaseCheck != nil }
    public private(set) var prepared: PreparedImage?
    private var updatingSourceInternally = false
    private var updatingChannelInternally = false
    public var selectedChannel: OSReleaseChannel = .stable {
        didSet {
            if selectedChannel != oldValue {
                prepared = nil
                if !updatingChannelInternally {
                    app.cardModel?.channelDidChange()
                }
            }
        }
    }
    public var source = Source.cached(.rk3326) {
        didSet {
            if source != oldValue {
                prepared = nil
                if !updatingSourceInternally {
                    app.cardModel?.sourceDidChange()
                }
            }
        }
    }

    func setSourceInternally(_ newSource: Source) {
        updatingSourceInternally = true
        defer { updatingSourceInternally = false }
        source = newSource
    }

    func setChannelInternally(_ newChannel: OSReleaseChannel) {
        updatingChannelInternally = true
        defer { updatingChannelInternally = false }
        selectedChannel = newChannel
    }

    // Active-channel projections (preserve existing callers and tests).
    var releases: [OSBoard: OSImageRelease] { releases(for: selectedChannel) }
    var latestSystem: OSSystemBundle? { latestSystems[.stable] }
    var installed: [OSBoard: PreparedImage] { installed(for: selectedChannel) }
    var transfers: [OSBoard: Transfer] {
        var result: [OSBoard: Transfer] = [:]
        for (track, transfer) in transfersByTrack where track.channel == selectedChannel {
            result[track.board] = transfer
        }
        return result
    }
    var downloadErrors: [OSBoard: String] {
        var result: [OSBoard: String] = [:]
        for (track, error) in downloadErrorsByTrack where track.channel == selectedChannel {
            result[track.board] = error
        }
        return result
    }
    var lastReleaseCheck: Date? { lastReleaseChecks[selectedChannel] ?? lastReleaseChecks[.stable] }
    public var releaseError: String? { releaseErrors[selectedChannel] }

    func releases(for channel: OSReleaseChannel) -> [OSBoard: OSImageRelease] {
        releasesByChannel[channel] ?? [:]
    }

    func latestSystem(for channel: OSReleaseChannel) -> OSSystemBundle? {
        latestSystems[channel]
    }

    func installed(for channel: OSReleaseChannel) -> [OSBoard: PreparedImage] {
        installedByChannel[channel] ?? [:]
    }

    func transfer(for board: OSBoard, channel: OSReleaseChannel) -> Transfer? {
        transfersByTrack[OSImageTrack(board: board, channel: channel)]
    }

    func downloadError(for board: OSBoard, channel: OSReleaseChannel) -> String? {
        downloadErrorsByTrack[OSImageTrack(board: board, channel: channel)]
    }

    func releaseError(for channel: OSReleaseChannel) -> String? {
        releaseErrors[channel]
    }

    func lastReleaseCheck(for channel: OSReleaseChannel) -> Date? {
        lastReleaseChecks[channel]
    }

    /// True when the remote Dev release for `board` currently resolves to the same tag as Stable
    /// (for example right after a stable tag ships on `main` before the next dev commit builds).
    func devMatchesStable(for board: OSBoard) -> Bool {
        guard let devTag = releasesByChannel[.dev]?[board]?.tag,
              let stableTag = releasesByChannel[.stable]?[board]?.tag else { return false }
        return devTag == stableTag
    }

    /// The boot partition `features` of each image read, by SHA-256.
    private var cachedFeatures: [String: Set<String>] = [:]
    /// Optional hook for tests to observe or suspend while reading image `features`.
    @ObservationIgnored var readImageFeatures: ((PreparedImage) async -> Set<String>)?
    /// The boot partition `dtbs/boards.json` catalog of each image read, by SHA-256.
    private var cachedBoardCatalogs: [String: BoardCatalog?] = [:]
    public var selection: String?
    private var started = false
    private var releaseCheck: Task<Void, Never>?
    private var releaseCheckManual = false
    /// The last background OS release check error written to the log per channel, to suppress duplicates.
    private var downloadTasksByTrack: [OSImageTrack: Task<Void, Never>] = [:]
    private var lastLoggedReleaseErrors: [OSReleaseChannel: String] = [:]
    /// The TF Card page's metadata check for its newest release, while it runs.
    private var cardImageRefresh: Task<Void, Never>?
    /// The board `cardImageRefresh` is currently checking (`nil` while resolving the feed).
    private var cardImageRefreshBoard: OSBoard?
    /// Boards with a queued `refreshCardImage` waiting behind an active refresh (`nil` when no board was resolved yet).
    private var queuedRefreshBoards: [OSBoard?: Int] = [:]
    /// The `(board, channel)` pair the last `runCardImageRefresh` checked.
    private var lastRefreshedTrack: OSImageTrack?
    private var siteGeneration = 0
    let allowDiskImages = ProcessInfo.processInfo.environment["GIZLET_ALLOW_DISK_IMAGES"] == "1"

    init(app: AppModel) {
        self.app = app
        imagesRoot = app.root.launcher.appendingPathComponent("os-images")
        devImagesRoot = app.root.launcher.appendingPathComponent("os-images-dev")
        let stableLib = OSImageCache(root: imagesRoot)
        let devLib = OSImageCache(root: devImagesRoot)
        libraries = [.stable: stableLib, .dev: devLib]
        bundles = OSBundleCache(root: app.root.launcher.appendingPathComponent("os-bundles"))
        let stableInstalled = stableLib.installed()
        let devInstalled = devLib.installed()
        installedByChannel = [.stable: stableInstalled, .dev: devInstalled]
        if let first = OSBoard.sort(stableInstalled.keys).first {
            source = .cached(first)
        } else if let first = OSBoard.sort(devInstalled.keys).first {
            source = .cached(first)
        }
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
        releaseCheckManual = false
        lastLoggedReleaseErrors = [:]
        releasesByChannel = [.stable: [:], .dev: [:]]
        latestSystems = [:]
        lastReleaseChecks = [:]
        releaseErrors = [:]
        Task { await loadRelease() }
    }

    public func loadRelease(manual: Bool = false) async {
        if let releaseCheck {
            if manual { releaseCheckManual = true }
            await releaseCheck.value
            return
        }
        await app.ensureSiteReady()
        if let releaseCheck {
            if manual { releaseCheckManual = true }
            await releaseCheck.value
            return
        }
        let generation = siteGeneration
        let site = app.site
        releaseCheckManual = manual
        let check = Task {
            defer {
                if siteGeneration == generation {
                    releaseCheck = nil
                    releaseCheckManual = false
                }
            }
            let feed: OSReleaseFeed
            do {
                feed = try makeFeed(site)
            } catch {
                guard !Task.isCancelled, siteGeneration == generation else { return }
                let summary = LauncherLog.formatError(error)
                let described = app.l.describe(error)
                for channel in OSReleaseChannel.allCases {
                    let label = channel == .dev ? "Gizlet OS (dev)" : "Gizlet OS"
                    if releaseCheckManual || summary != lastLoggedReleaseErrors[channel] {
                        lastLoggedReleaseErrors[channel] = summary
                        app.log.record("Could not check for \(label) updates: \(summary)")
                    }
                    releaseErrors[channel] = described
                }
                return
            }

            async let stableResult: Result<(images: [OSBoard: OSImageRelease], system: OSSystemBundle?), Error> = {
                do { return .success(try await feed.latestRelease(channel: .stable)) }
                catch { return .failure(error) }
            }()
            async let devResult: Result<(images: [OSBoard: OSImageRelease], system: OSSystemBundle?), Error> = {
                do { return .success(try await feed.latestRelease(channel: .dev)) }
                catch { return .failure(error) }
            }()

            let results: [(OSReleaseChannel, Result<(images: [OSBoard: OSImageRelease], system: OSSystemBundle?), Error>)] = [
                (.stable, await stableResult),
                (.dev, await devResult),
            ]
            guard !Task.isCancelled, siteGeneration == generation else { return }
            let now = Date()
            var anySucceeded = false
            for (channel, result) in results {
                let label = channel == .dev ? "Gizlet OS (dev)" : "Gizlet OS"
                switch result {
                case .success(let loaded):
                    anySucceeded = true
                    releasesByChannel[channel] = loaded.images
                    latestSystems[channel] = loaded.system
                    lastReleaseChecks[channel] = now
                    releaseErrors[channel] = nil
                    if lastLoggedReleaseErrors[channel] != nil {
                        lastLoggedReleaseErrors[channel] = nil
                        app.log.record("\(label) update check recovered.")
                    }
                case .failure(is CancellationError):
                    break
                case .failure(let error):
                    let summary = LauncherLog.formatError(error)
                    if releaseCheckManual || summary != lastLoggedReleaseErrors[channel] {
                        lastLoggedReleaseErrors[channel] = summary
                        app.log.record("Could not check for \(label) updates: \(summary)")
                    }
                    releaseErrors[channel] = app.l.describe(error)
                }
            }
            if anySucceeded {
                app.cardModel?.applyDeferredDefaultBoardIfAvailable()
                if case .cached(let chosen) = source, releases[chosen] == nil {
                    let resolved = resolveBoard(for: chosen)
                    if releases[resolved] != nil, installed[resolved] != nil || installed[chosen] == nil {
                        setSourceInternally(.cached(resolved))
                    } else if !boardExistsOnAnyTrack(chosen), let preferred = OSBoard.sort(releases.keys).first {
                        setSourceInternally(.cached(preferred))
                    }
                }
            }
        }
        releaseCheck = check
        await check.value
    }

    var boards: [OSBoard] {
        var all = Set<OSBoard>()
        for channel in OSReleaseChannel.allCases {
            all.formUnion(installed(for: channel).keys)
            all.formUnion(releases(for: channel).keys)
        }
        for track in transfersByTrack.keys {
            all.insert(track.board)
        }
        return OSBoard.sort(all)
    }

    /// Boards displayed in the chip-first Updates page: chips with at least one cached image
    /// (Stable or Dev) first, then uncached chips, preserving RK3326-first tie-breaker order.
    var updatesBoards: [OSBoard] {
        let all = boards
        let cached = all.filter { hasAnyCachedImage(for: $0) }
        let uncached = all.filter { !hasAnyCachedImage(for: $0) }
        return cached + uncached
    }

    func hasAnyCachedImage(for board: OSBoard) -> Bool {
        installedByChannel[.stable]?[board] != nil || installedByChannel[.dev]?[board] != nil
    }

    /// Whether `board` (or a compatible alias of it) is published or cached on either channel.
    /// Prevents a release check, card default, or download on a track with a smaller board set
    /// from silently retaining or switching `source` to an incompatible SoC.
    func boardExistsOnAnyTrack(_ board: OSBoard) -> Bool {
        let resolved = resolveBoard(for: board)
        return OSReleaseChannel.allCases.contains { ch in
            releases(for: ch)[board] != nil
                || installedImage(for: board, channel: ch) != nil
                || releases(for: ch)[resolved] != nil
                || installedImage(for: resolved, channel: ch) != nil
        }
    }

    var allReleasesEmpty: Bool {
        OSReleaseChannel.allCases.allSatisfy { releases(for: $0).isEmpty }
    }

    /// The boards Erase and Write / TF Card pickers offer: every board in the latest releases
    /// (plus any cached board whose SoC is not covered by the release); offline, the newest
    /// cached image per canonical SoC across tracks.
    public var eraseBoards: [OSBoard] {
        let primaryReleases = releases(for: selectedChannel)
        let otherChannel: OSReleaseChannel = selectedChannel == .stable ? .dev : .stable
        let secondaryReleases = releases(for: otherChannel)
        let allReleaseBoards: Set<OSBoard> = {
            var set = Set(primaryReleases.keys)
            let primaryCanonicals = Set(set.map(\.canonical))
            for board in secondaryReleases.keys where !primaryCanonicals.contains(board.canonical) {
                set.insert(board)
            }
            return set
        }()
        let allInstalled = Set(installed(for: selectedChannel).keys).union(installed(for: otherChannel).keys)
        if allReleaseBoards.isEmpty {
            let byCanonical = Dictionary(grouping: allInstalled, by: \.canonical)
            let newestPerSoC = byCanonical.values.compactMap { group in
                group.max { lhs, rhs in
                    let lv = (installed(for: selectedChannel)[lhs] ?? installed(for: otherChannel)[lhs])?.releaseTag.flatMap(OSReleaseVersion.init)
                    let rv = (installed(for: selectedChannel)[rhs] ?? installed(for: otherChannel)[rhs])?.releaseTag.flatMap(OSReleaseVersion.init)
                    switch (lv, rv) {
                    case let (a?, b?): return a < b
                    case (nil, _?): return true
                    case (_?, nil): return false
                    case (nil, nil): return OSBoard.sort([lhs, rhs]).first == rhs
                    }
                }
            }
            return OSBoard.sort(newestPerSoC)
        }
        let releaseCanonicals = Set(allReleaseBoards.map(\.canonical))
        let extraCached = allInstalled.filter { !releaseCanonicals.contains($0.canonical) }
        return OSBoard.sort(allReleaseBoards.union(extraCached))
    }

    /// The best cached image compatible with `board` on `channel`: prefers `board` itself,
    /// then falls back to compatible legacy aliases (e.g. `gameconsole/r36` / `gameconsole/r36s`
    /// for `rockchip/rk3326`), newest version first. Never crosses to a different SoC or channel.
    public func installedImage(for board: OSBoard, channel: OSReleaseChannel) -> PreparedImage? {
        let map = installed(for: channel)
        if let exact = map[board] { return exact }
        return board.compatibleBoards.compactMap { candidate -> (PreparedImage, OSReleaseVersion?)? in
            guard let image = map[candidate] else { return nil }
            return (image, image.releaseTag.flatMap(OSReleaseVersion.init))
        }.max { lhs, rhs in
            switch (lhs.1, rhs.1) {
            case let (a?, b?): return a < b
            case (nil, _?): return true
            case (_?, nil): return false
            case (nil, nil): return false
            }
        }?.0
    }

    public func installedImage(for board: OSBoard) -> PreparedImage? {
        installedImage(for: board, channel: selectedChannel)
    }

    /// Maps a detected card SoC (e.g. `rockchip/rk3326`, `allwinner/h700`, `allwinner/a133`)
    /// to the concrete board key in `releases` or `installed` on `channel`, handling legacy
    /// RK3326 names (`gameconsole/r36`, `gameconsole/r36s`) without crossing to a different SoC.
    public func resolveBoard(for detected: OSBoard, channel: OSReleaseChannel) -> OSBoard {
        let candidates = detected.compatibleBoards
        let rel = releases(for: channel)
        for candidate in candidates where rel[candidate] != nil {
            return candidate
        }
        let otherChannel: OSReleaseChannel = channel == .stable ? .dev : .stable
        let otherRel = releases(for: otherChannel)
        for candidate in candidates where otherRel[candidate] != nil {
            return candidate
        }
        let map = installed(for: channel)
        let cached = candidates.compactMap { candidate -> (OSBoard, OSReleaseVersion?)? in
            guard let image = map[candidate] else { return nil }
            return (candidate, image.releaseTag.flatMap(OSReleaseVersion.init))
        }
        if let best = cached.max(by: { lhs, rhs in
            switch (lhs.1, rhs.1) {
            case let (a?, b?): return a < b
            case (nil, _?): return true
            case (_?, nil): return false
            case (nil, nil): return OSBoard.sort([lhs.0, rhs.0]).first == rhs.0
            }
        }) {
            return best.0
        }
        return detected
    }

    public func resolveBoard(for detected: OSBoard) -> OSBoard {
        resolveBoard(for: detected, channel: selectedChannel)
    }

    func availableImage(for board: OSBoard, channel: OSReleaseChannel) -> OSImageRelease? {
        guard let remote = releases(for: channel)[board], let version = OSReleaseVersion(remote.tag) else { return nil }
        if let tag = installed(for: channel)[board]?.releaseTag, let local = OSReleaseVersion(tag), version <= local { return nil }
        return remote
    }

    func availableImage(for board: OSBoard) -> OSImageRelease? {
        availableImage(for: board, channel: selectedChannel)
    }

    func canDownload(_ board: OSBoard, channel: OSReleaseChannel) -> Bool {
        let track = OSImageTrack(board: board, channel: channel)
        let busyOnThisTrack = isBusy && selectedChannel == channel && source == .cached(board)
        return transfersByTrack[track] == nil && !busyOnThisTrack && !isProtectedForPendingUpdate(board, channel: channel)
    }

    func canDownload(_ board: OSBoard) -> Bool {
        canDownload(board, channel: selectedChannel)
    }

    func isProtectedForPendingUpdate(_ board: OSBoard, channel: OSReleaseChannel) -> Bool {
        guard let pending = app.cardModel?.pendingSystemImage else { return false }
        return installed(for: channel)[board] == pending
    }

    func isProtectedForPendingUpdate(_ board: OSBoard) -> Bool {
        isProtectedForPendingUpdate(board, channel: selectedChannel)
    }

    func canDelete(_ board: OSBoard, channel: OSReleaseChannel) -> Bool {
        let track = OSImageTrack(board: board, channel: channel)
        return installed(for: channel)[board] != nil && transfersByTrack[track] == nil
            && !isBusy && !isProtectedForPendingUpdate(board, channel: channel)
    }

    func canDelete(_ board: OSBoard) -> Bool {
        canDelete(board, channel: selectedChannel)
    }

    /// Removes the board's cached image on `channel` (and any unused system update bundles when no transfer is active).
    func deleteImage(_ board: OSBoard, channel: OSReleaseChannel? = nil) throws {
        let targetChannel = channel ?? selectedChannel
        guard canDelete(board, channel: targetChannel), let library = libraries[targetChannel] else { return }
        let removedTag = installed(for: targetChannel)[board]?.releaseTag
        let track = OSImageTrack(board: board, channel: targetChannel)
        try library.remove(board)
        installedByChannel[targetChannel, default: [:]][board] = nil
        downloadErrorsByTrack[track] = nil
        if targetChannel == selectedChannel && source == .cached(board) {
            prepared = nil
            if let next = OSBoard.sort(installed(for: targetChannel).keys).first {
                setSourceInternally(.cached(next))
            } else if let next = OSBoard.sort(releases(for: targetChannel).keys).first {
                setSourceInternally(.cached(next))
            }
        }
        app.log.record("Deleted cached Gizlet OS (\(targetChannel.rawValue)) image for \(board.id) (\(removedTag ?? "unknown")).")
        if transfersByTrack.isEmpty {
            // Prune synchronously on MainActor so `keptBundleTags` cannot go stale if a new download starts immediately after.
            bundles.pruneUnused(keeping: keptBundleTags)
        }
    }

    /// Cancels an active image or system update download for `(board, channel)`.
    func cancelDownload(_ board: OSBoard, channel: OSReleaseChannel? = nil) {
        let track = OSImageTrack(board: board, channel: channel ?? selectedChannel)
        downloadTasksByTrack[track]?.cancel()
    }

    /// Retries a failed download for `(board, channel)` in place (image, missing system update, or release check).
    func retryCardImageDownload(for board: OSBoard, channel: OSReleaseChannel? = nil) async {
        let targetChannel = channel ?? selectedChannel
        if availableImage(for: board, channel: targetChannel) != nil {
            await download(board, channel: targetChannel)
        } else if installed(for: targetChannel)[board] != nil {
            await downloadSystem(board, channel: targetChannel)
        } else {
            await loadRelease(manual: true)
        }
    }

    /// Downloads the board's newest image on `channel` and its release's offline system update in place.
    func download(_ board: OSBoard, channel: OSReleaseChannel? = nil) async {
        let targetChannel = channel ?? selectedChannel
        let track = OSImageTrack(board: board, channel: targetChannel)
        if let existing = downloadTasksByTrack[track] {
            await existing.value
            return
        }
        guard canDownload(board, channel: targetChannel),
              let release = availableImage(for: board, channel: targetChannel),
              let library = libraries[targetChannel] else { return }
        let sourceAtStart = source
        let channelAtStart = selectedChannel
        transfersByTrack[track] = Transfer(tag: release.tag)
        downloadErrorsByTrack[track] = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.transfersByTrack[track] = nil
                self.downloadTasksByTrack[track] = nil
            }
            do {
                let previousDownloads: URL? = targetChannel == .stable ? self.cache : nil
                let image = try await library.install(release, for: board, previousDownloads: previousDownloads) { [weak self] phase, done, total in
                    let fraction = total.flatMap { $0 > 0 ? Double(done) / Double($0) : nil }
                    Task { @MainActor [weak self] in
                        guard self?.transfersByTrack[track]?.system == false else { return }
                        self?.transfersByTrack[track]?.phase = phase
                        self?.transfersByTrack[track]?.fraction = fraction
                    }
                }
                let wasEmpty = self.installed(for: targetChannel).isEmpty
                self.installedByChannel[targetChannel, default: [:]][board] = image
                if targetChannel == self.selectedChannel, case .cached(let chosen) = self.source, chosen != board {
                    let chosenExistsAnywhere = self.boardExistsOnAnyTrack(chosen)
                    let chosenOnlyOnOtherTrack = self.releases(for: targetChannel)[chosen] == nil && chosenExistsAnywhere
                    let firstImage = wasEmpty && !chosenOnlyOnOtherTrack && self.source == sourceAtStart && self.selectedChannel == channelAtStart
                    let renamedReplacement = self.source == sourceAtStart && self.selectedChannel == channelAtStart
                        && chosen.compatibleBoards.contains(board) && self.releases(for: targetChannel)[chosen] == nil
                    let chosenUnavailable = !chosenExistsAnywhere
                    if firstImage || renamedReplacement || chosenUnavailable {
                        self.setSourceInternally(.cached(board))
                    }
                }
                if targetChannel == self.selectedChannel && self.source == .cached(board) { self.prepared = nil }
                if let system = self.latestSystems[targetChannel], system.tag == release.tag {
                    try Task.checkCancellation()
                    try await self.installSystem(system, for: board, channel: targetChannel)
                }
            } catch let error where error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                library.removeIncoming(board)
                self.downloadErrorsByTrack[track] = nil
                self.app.log.record("Cancelled download of Gizlet OS (\(targetChannel.rawValue)) \(release.tag) for \(board.id).")
            } catch {
                self.downloadErrorsByTrack[track] = self.app.l.describe(error)
                self.app.log.record("Could not cache \(board.id) (\(targetChannel.rawValue)) \(release.tag)", error: error)
            }
        }
        downloadTasksByTrack[track] = task
        await task.value
    }

    /// The releases of all cached images across Stable and Dev, plus any pending card system updates, whose bundles are kept.
    private var keptBundleTags: Set<String> {
        var tags = Set<String>()
        for map in installedByChannel.values {
            tags.formUnion(map.values.compactMap(\.releaseTag))
        }
        tags.formUnion(app.cardModel?.protectedSystemTags ?? [])
        return tags
    }

    /// Downloads a release's system update for the board's image, its progress in `transfersByTrack`.
    private func installSystem(_ bundle: OSSystemBundle, for board: OSBoard, channel: OSReleaseChannel) async throws {
        let track = OSImageTrack(board: board, channel: channel)
        transfersByTrack[track] = Transfer(tag: bundle.tag, system: true)
        _ = try await bundles.install(bundle, keeping: keptBundleTags, session: session) { [weak self] done, total in
            let fraction = total.flatMap { $0 > 0 ? Double(done) / Double($0) : nil }
            Task { @MainActor [weak self] in
                guard self?.transfersByTrack[track]?.system == true else { return }
                self?.transfersByTrack[track]?.fraction = fraction
            }
        }
    }

    /// The offline system update of release `tag` on this Mac, downloading it first if it is not.
    func systemBundle(_ tag: String) async throws -> (folder: URL, bytes: UInt64) {
        if let installed = bundles.installed(tag) { return installed }
        await app.ensureSiteReady()
        let bundle = try await makeFeed(app.site).release(tag: tag)
        _ = try await bundles.install(bundle, keeping: keptBundleTags, session: session)
        guard let installed = bundles.installed(tag) else { throw FlashError.release("the system update of \(tag) did not download") }
        return installed
    }

    /// Checks the system update of `tag` on this Mac against its signed manifest; a damaged one is removed.
    func verifyBundle(_ tag: String) async throws {
        try await bundles.verify(tag, feed: makeFeed(app.site))
    }

    // MARK: The TF Card page's image

    /// What the TF Card page says about its image.
    func needsSystemBundle(for board: OSBoard, channel: OSReleaseChannel) -> Bool {
        guard let tag = installed(for: channel)[board]?.releaseTag, bundles.installed(tag) == nil else { return false }
        return releases(for: channel)[board]?.tag == tag && latestSystems[channel]?.tag == tag
    }

    func needsSystemBundle(for board: OSBoard) -> Bool {
        needsSystemBundle(for: board, channel: selectedChannel)
    }

    public enum CardImageStatus: Equatable {
        case checking
        /// `system` while it is the release's Runtime and Launcher, which come after its image.
        case downloading(tag: String, system: Bool, fraction: Double?)
        /// The newest release's image is on this Mac.
        case current(String)
        /// A newer release is available; `cached` (if any) stays in use until the user clicks to update or download.
        case updateAvailable(tag: String, cached: String?)
        /// The newest image is installed, but its Runtime and Launcher bundle is missing or incomplete.
        case systemBundleMissing(tag: String)
        /// The latest Dev manifest does not publish a card image for this board yet.
        case devImagesUnavailable(cached: String?)
        /// The latest Stable manifest does not publish a card image for this board yet (only available on Dev).
        case stableImagesUnavailable(cached: String?)
        /// The Gizlet site could not be asked; the image on this Mac, if any, is used.
        case offline(cached: String?, reason: String)
        /// The newest could not be downloaded; the image on this Mac, if any, is used.
        case failed(tag: String?, cached: String?, reason: String)
    }

    /// The release check the card page reuses: selecting card after card asks the site once a minute at most.
    static let releaseFreshness: TimeInterval = 60

    /// The board whose image the TF Card page shows and refreshes: the user's chosen
    /// cached board (resolved across RK3326 aliases when present in the latest release
    /// or cache), else the preferred board of the newest release, else the preferred
    /// image already on this Mac.
    public var cardBoard: OSBoard? {
        if case .cached(let chosen) = source {
            let resolved = resolveBoard(for: chosen)
            if releases(for: selectedChannel)[resolved] != nil
                || installedImage(for: resolved, channel: selectedChannel) != nil
                || releases(for: .stable)[resolved] != nil
                || releases(for: .dev)[resolved] != nil
                || installedImage(for: resolved, channel: .stable) != nil
                || installedImage(for: resolved, channel: .dev) != nil {
                return resolved
            }
        }
        if let newest = OSBoard.sort(releases(for: selectedChannel).keys).first { return newest }
        if let fallback = OSBoard.sort(releases(for: .stable).keys).first { return fallback }
        if let cached = OSBoard.sort(installed(for: selectedChannel).keys).first { return cached }
        return OSBoard.sort(installed(for: .stable).keys).first
    }

    /// Task identity for automatic image refresh on the Pick / Manage views.
    public var pickRefreshTaskKey: String {
        "\(selectedChannel.rawValue):\(cardBoard?.id ?? "none")"
    }

    /// Task identity for Erase and Write's automatic image refresh: includes the source kind
    /// and selected channel so switching Stable ↔ Dev or from a local file back to a downloaded
    /// Gizlet OS image always refreshes metadata.
    public var eraseRefreshTaskKey: String {
        switch source {
        case .cached(let board):
            let id = cardBoard?.id ?? board.id
            return selectedChannel == .stable ? "cached:\(id)" : "cached:\(selectedChannel.rawValue):\(id)"
        case .file: return "file"
        }
    }

    public func cardImageStatus(for board: OSBoard?, channel: OSReleaseChannel? = nil) -> CardImageStatus? {
        let targetChannel = channel ?? selectedChannel
        if let board, let transfer = transfer(for: board, channel: targetChannel) {
            return .downloading(tag: transfer.tag ?? "", system: transfer.system, fraction: transfer.fraction)
        }
        let boardQueued = (queuedRefreshBoards[nil] ?? 0) > 0
            || (board?.compatibleBoards.contains { (queuedRefreshBoards[$0] ?? 0) > 0 } == true)
        // The background release check every two minutes is not shown: only the page's own.
        if (cardImageRefresh != nil && (cardImageRefreshBoard == nil || cardImageRefreshBoard == board)) || boardQueued {
            return .checking
        }
        let cached = board.flatMap { installedImage(for: $0, channel: targetChannel)?.releaseTag }
        if let board, let error = downloadError(for: board, channel: targetChannel) {
            return .failed(tag: releases(for: targetChannel)[board]?.tag, cached: cached, reason: error)
        }
        if let error = releaseError(for: targetChannel) { return .offline(cached: cached, reason: error) }
        if let board, let available = availableImage(for: board, channel: targetChannel) {
            return .updateAvailable(tag: available.tag, cached: cached)
        }
        if targetChannel == .dev, let board, releases(for: .dev)[board] == nil, lastReleaseCheck(for: .dev) != nil {
            return .devImagesUnavailable(cached: cached)
        }
        if targetChannel == .stable, let board, releases(for: .stable)[board] == nil, cached == nil,
           lastReleaseCheck(for: .stable) != nil,
           releases(for: .dev)[board] != nil || installedImage(for: board, channel: .dev) != nil {
            return .stableImagesUnavailable(cached: nil)
        }
        guard let board, let exactCached = installed(for: targetChannel)[board]?.releaseTag,
              let newest = releases(for: targetChannel)[board]?.tag,
              let local = OSReleaseVersion(exactCached), let remote = OSReleaseVersion(newest), local >= remote else { return nil }
        if needsSystemBundle(for: board, channel: targetChannel) {
            return .systemBundleMissing(tag: exactCached)
        }
        return .current(exactCached)
    }

    public var cardImageStatus: CardImageStatus? {
        cardImageStatus(for: cardBoard, channel: selectedChannel)
    }

    /// What "Update System…" waits for for a specific board: only an active image download
    /// started by the user for that board on the active channel. Metadata checks never block using a cached image.
    public func cardImageWork(for board: OSBoard?) -> CardImageWork? {
        switch cardImageStatus(for: board, channel: selectedChannel) {
        case .downloading(let tag, false, _): .downloading(tag)
        default: nil
        }
    }

    public var cardImageWork: CardImageWork? {
        cardImageWork(for: cardBoard)
    }

    /// Checks the Gizlet site for release metadata without downloading any image.
    /// Existing local images remain usable immediately; the user clicks to download
    /// or update in place when a newer release is available.
    public func refreshCardImage(reason: String) async {
        while let existing = cardImageRefresh {
            let waitingBoard = cardBoard
            queuedRefreshBoards[waitingBoard, default: 0] += 1
            defer {
                let remaining = (queuedRefreshBoards[waitingBoard] ?? 1) - 1
                queuedRefreshBoards[waitingBoard] = remaining > 0 ? remaining : nil
            }
            await existing.value
            let activeTrack = cardBoard.map { OSImageTrack(board: $0, channel: selectedChannel) }
            guard let activeTrack, activeTrack != lastRefreshedTrack else { return }
        }
        cardImageRefreshBoard = cardBoard
        let refresh = Task {
            defer {
                cardImageRefresh = nil
                cardImageRefreshBoard = nil
            }
            await runCardImageRefresh(reason: reason)
        }
        cardImageRefresh = refresh
        await refresh.value
    }

    private func runCardImageRefresh(reason: String) async {
        let activeChannel = selectedChannel
        let stale = releaseError(for: activeChannel) != nil
            || lastReleaseCheck(for: activeChannel).map({ Date().timeIntervalSince($0) > Self.releaseFreshness }) ?? true
        if stale {
            await loadRelease()
        }
        guard let board = cardBoard else {
            lastRefreshedTrack = nil
            app.log.record("Card: no Gizlet OS image is on this Mac and the newest cannot be found (\(reason)): \(releaseError(for: activeChannel) ?? "the release lists no image").")
            return
        }
        cardImageRefreshBoard = board
        lastRefreshedTrack = OSImageTrack(board: board, channel: activeChannel)
        let cached = installedImage(for: board, channel: activeChannel)?.releaseTag
        if let error = releaseError(for: activeChannel) {
            let label = activeChannel == .dev ? "Gizlet OS (dev)" : "Gizlet OS"
            app.log.record("Card: the newest \(label) cannot be found (\(reason)): \(error); \(cached.map { "using \($0) from this Mac" } ?? "no image is on this Mac").")
        }
    }

    /// Downloads the system update of the board's image's release when it is
    /// not on this Mac, as `download` does after an image.
    func downloadSystem(_ board: OSBoard, channel: OSReleaseChannel? = nil) async {
        let targetChannel = channel ?? selectedChannel
        let track = OSImageTrack(board: board, channel: targetChannel)
        if let existing = downloadTasksByTrack[track] {
            await existing.value
            return
        }
        guard let tag = installed(for: targetChannel)[board]?.releaseTag,
              bundles.installed(tag) == nil,
              transfersByTrack[track] == nil else { return }
        // The newest release without a system update (before Gizlet OS 0.5.0) has none to download.
        if releases(for: targetChannel)[board]?.tag == tag, latestSystems[targetChannel] == nil { return }
        transfersByTrack[track] = Transfer(tag: tag, system: true)
        downloadErrorsByTrack[track] = nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.transfersByTrack[track] = nil
                self.downloadTasksByTrack[track] = nil
            }
            do {
                let bundle: OSSystemBundle
                if let latest = self.latestSystems[targetChannel], latest.tag == tag {
                    bundle = latest
                } else {
                    await self.app.ensureSiteReady()
                    bundle = try await self.makeFeed(self.app.site).release(tag: tag)
                }
                try Task.checkCancellation()
                try await self.installSystem(bundle, for: board, channel: targetChannel)
                self.app.log.record("Card: the Runtime and Launcher of Gizlet OS \(tag) are downloaded.")
            } catch let error where error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                self.downloadErrorsByTrack[track] = nil
                self.app.log.record("Cancelled download of the system update of Gizlet OS \(tag) for \(board.id).")
            } catch {
                self.downloadErrorsByTrack[track] = self.app.l.describe(error)
                self.app.log.record("Could not download the system update of \(tag)", error: error)
            }
        }
        downloadTasksByTrack[track] = task
        await task.value
    }

    /// Whether the image to write is here. A cached image is ready immediately
    /// unless the user started downloading a newer image for that same board and channel.
    var sourceReady: Bool {
        if case .cached(let board) = source {
            let active = resolveBoard(for: board, channel: selectedChannel)
            return installedImage(for: board, channel: selectedChannel) != nil
                && (transfer(for: active, channel: selectedChannel).map(\.system) ?? true)
        }
        return true
    }

    /// The downloaded image of the source, when it is one.
    var cachedImage: PreparedImage? {
        if case .cached(let board) = source { return installedImage(for: board, channel: selectedChannel) }
        return nil
    }

    /// Whether a card is being written: the Launcher's own update waits for it.
    public var isWriting: Bool { app.cardModel?.isWriting ?? false }

    public var isBusy: Bool { app.cardModel?.isBusy ?? false }

    public func problem(_ disk: DiskInfo) -> String? {
        diskProblem(disk, protected: protected, allowDiskImages: allowDiskImages)
    }

    /// Whether a disk may be opened for read-only boot log inspection (including
    /// write-protected removable cards), never protected/system/internal disks.
    public func canInspectBootLogs(_ disk: DiskInfo) -> Bool {
        CardBootLogs.inspectProblem(disk, protected: protected, allowDiskImages: allowDiskImages) == nil
    }

    /// Cards that may be written first, then the rest of the external disks, each smallest first.
    public var listedDisks: [DiskInfo] {
        disks.filter { !$0.isInternal || $0.isRemovable || problem($0) == nil }
            .sorted { (problem($0) == nil ? 0 : 1, $0.size) < (problem($1) == nil ? 0 : 1, $1.size) }
    }

    public var selectedDisk: DiskInfo? {
        disks.first { $0.bsdName == selection }
    }

    func disksChanged(_ disks: [DiskInfo]) {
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
            guard let image = installedImage(for: board) else {
                throw FlashError.image(app.l("No Gizlet OS image is on this Mac yet. Download it first or choose a local file.",
                                             "这台 Mac 上还没有质子 OS 镜像。请先下载镜像，或选择本地文件。",
                                             "この Mac にはまだ Gizlet OS イメージがありません。先にダウンロードするか、ローカルファイルを選んでください。",
                                             "這台 Mac 上還沒有質子 OS 映像檔。請先下載映像檔，或選擇本地檔案。"))
            }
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
        for channel in OSReleaseChannel.allCases {
            if let board = installed(for: channel).first(where: { $0.value == image })?.key {
                try? libraries[channel]?.discard(board, ifMatching: image)
                installedByChannel[channel, default: [:]][board] = nil
                if channel == selectedChannel && source == .cached(board),
                   let next = OSBoard.sort(installed(for: channel).keys).first {
                    setSourceInternally(.cached(next))
                }
                Task { await loadRelease() }
                throw FlashError.image(app.l("The downloaded image changed since it was checked, so it was removed. Download it again before writing. Nothing was written.",
                                             "下载的镜像在校验后发生了变化，已删除。写入前请重新下载。没有写入任何内容。",
                                             "ダウンロード済みのイメージが検証後に変更されたため、削除しました。書き込む前にもう一度ダウンロードしてください。何も書き込んでいません。",
                                             "下載的映像檔在驗證後發生了變化，已刪除。寫入前請重新下載。沒有寫入任何內容。"))
            }
        }
        throw FlashError.image(app.l("The image file changed since it was checked; nothing was written. Write again to check it anew.",
                                     "镜像文件在校验之后发生了变化，没有写入任何内容。请重新写入，以便再次校验。", "検証後にイメージファイルが変更されたため、書き込みは行われませんでした。書き込みをやり直して再検証してください。", "映像檔檔案在驗證之後發生了變化，沒有寫入任何內容。請重新寫入，以便再次驗證。"))
    }

    /// The boot partition `features` of an image, read from the file.
    func features(of image: PreparedImage) async -> Set<String> {
        if let known = cachedFeatures[image.sha256] { return known }
        let features: Set<String>
        if let readImageFeatures {
            features = await readImageFeatures(image)
        } else {
            let url = image.url
            features = await Task.detached(priority: .userInitiated) { () -> Set<String> in
                guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
                defer { try? handle.close() }
                let read: (UInt64, Int) throws -> Data = { offset, count in
                    try handle.seek(toOffset: offset)
                    return try handle.read(upToCount: count) ?? Data()
                }
                guard let layout = try? CardLayout.read(read), let boot = try? BootInfo.read(layout: layout, read) else { return [] }
                return boot.features
            }.value
        }
        cachedFeatures[image.sha256] = features
        return features
    }

    /// Reads `dtbs/boards.json` from an uncompressed disk image file when `dtbs/selection.txt` exists.
    func boardCatalog(ofFile url: URL) async -> BoardCatalog? {
        await Task.detached(priority: .userInitiated) { () -> BoardCatalog? in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            let read: (UInt64, Int) throws -> Data = { offset, count in
                try handle.seek(toOffset: offset)
                return try handle.read(upToCount: count) ?? Data()
            }
            guard let layout = try? CardLayout.read(read) else { return nil }
            return try? FATRootReader.boardCatalog(partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, read: read)
        }.value
    }

    /// The boot partition `dtbs/boards.json` catalog of a prepared image, cached by SHA-256.
    func boardCatalog(of image: PreparedImage) async -> BoardCatalog? {
        if let known = cachedBoardCatalogs[image.sha256] { return known }
        let catalog = await boardCatalog(ofFile: image.url)
        cachedBoardCatalogs[image.sha256] = catalog
        return catalog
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

    /// Unmounts the card (escalating to forced unmount when macOS background services hold it),
    /// claims it against background probing, keeps macOS from mounting it again, and opens the
    /// whole disk read/write through `authopen`, which asks for an administrator password once.
    /// The caller closes the descriptor and calls `release`.
    func authorize(_ identity: DiskIdentity) async throws -> (disk: DiskInfo, descriptor: Int32) {
        let bsdName = identity.bsdName
        monitor.setMountsBlocked(true, for: bsdName)
        var descriptor: Int32 = -1
        do {
            let disk = try confirmedDisk(identity)
            try await monitor.unmount(identity, protected: protected, allowForce: true) { [weak self] error, attempt, forced in
                let mode = forced ? "forcing unmount" : "retrying unmount"
                self?.app.log.record("Card: \(bsdName) is busy (\(error.localizedDescription)); \(mode) (try \(attempt + 1)).")
            }
            await monitor.claim(identity)
            // Re-check before prompting so a card swapped during unmount is never opened.
            _ = try confirmedDisk(identity)
            let path = disk.rawDevicePath
            do {
                descriptor = try await Task.detached { try AuthOpen.open(path) }.value
            } catch var refusal as DiskRefusal {
                refusal.users = processesUsing(volumes: monitor.describe(bsdName)?.volumes.compactMap(\.mountPoint) ?? [])
                throw refusal
            }
            // The password dialog takes time: the card must still be the confirmed one.
            _ = try confirmedDisk(identity)
            var opened = stat(), named = stat()
            guard fstat(descriptor, &opened) == 0, stat(path, &named) == 0, opened.st_rdev == named.st_rdev,
                  opened.st_mode & S_IFMT == S_IFCHR else { throw FlashError.cardChanged }
            return (disk, descriptor)
        } catch {
            if descriptor >= 0 { close(descriptor) }
            monitor.unclaim(bsdName)
            monitor.setMountsBlocked(false, for: bsdName)
            throw error
        }
    }

    /// Lets macOS mount the card again.
    func release(_ bsdName: String) {
        monitor.unclaim(bsdName)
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
