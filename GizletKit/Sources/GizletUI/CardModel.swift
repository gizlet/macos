import AppKit
import GizletCore
import Observation

/// The TF Card page: writes Gizlet OS to a card (with the profile's favorite
/// apps if asked), and opens a Gizlet OS card to manage it offline. Opening
/// asks for an administrator password once: `authopen` gives the whole disk,
/// and the bundled `gizlet-card` reads and writes its ext4 data partition
/// through that descriptor until the card is ejected or the page is left.
///
/// Write Changes installs, updates and uninstalls apps on the card at once,
/// as the handheld's own installer would, so the card is ready when it goes
/// back in. Services and system updates go into `device/inbox/` with
/// `plan.json`, and the handheld carries them out at its next start; so do
/// apps on a card with no valid profile whose system lacks `card-install`
/// (`appsDirect`). The file browser writes each profile's home folder at once.
@MainActor @Observable
public final class CardModel {
    public enum Mode: Equatable { case pick, erase }
    public enum Tab: Hashable { case apps, files }

    /// An opened card, as the page shows it.
    public struct Session: Equatable {
        public var disk: DiskInfo
        public var layout: CardLayout
        public var boot: BootInfo
        public var contents: CardContents
        /// The data partition's state when opened, and every check of this session.
        public var health: CardHealth

        public var state: CardOpenState { health.state }
        public var identity: DiskIdentity { disk.identity }
        public var target: CardTarget { CardTarget(info: contents.info) }
        /// `true` when the opened card uses the 4-partition (`storage-v2`) MBR layout.
        public var isFourPartition: Bool { layout.isFourPartition }
        /// `true` when the card's `GIZLETBOOT/features` lists `storage-v2`.
        public var supportsStorageV2: Bool { boot.supportsStorageV2 }
    }

    /// Why an opened card can only be viewed.
    public typealias ReadOnly = CardReadOnlyReason

    public struct Run: Equatable {
        public var title: String
        public var steps: [String]
        public var current: Int
        public var fraction: Double?
        public var stoppable: Bool
    }

    /// How Write Changes ended.
    public enum WriteOutcome: Equatable {
        /// Written, checked and ejected.
        case written
        /// An older card's system was updated; it stays open so its apps can be changed.
        case stayedOpen
        /// Nothing was started: no changes, a read-only card, or not enough space.
        case notStarted
        case failed
    }

    /// What happened to one app in a write: the done view lists them.
    public struct AppResult: Equatable, Identifiable {
        public enum Action: Equatable {
            case install
            /// An update; `from` is the version it replaces, when known.
            case update(from: String?)
            case uninstall
            case assetAdd(String)
            case assetRemove(String)
        }

        public enum Status: Equatable {
            case done
            case failed(String)
            /// The write stopped before it got to this app.
            case notDone
        }

        public var id: String
        public var name: String
        public var action: Action
        /// The version installed, or to install.
        public var version: String?
        public var status: Status
        /// Starred on the Home of the profile the handheld starts with.
        public var starred = false
    }

    public struct Done: Equatable {
        public var title: String
        public var detail: String
        /// Each app the write installed, updated or uninstalled.
        public var apps: [AppResult] = []
        /// Why the card, written or closed and checked, could not be ejected; Eject Again tries again.
        public var ejectProblem: String? = nil
        /// The card Eject Again ejects.
        var ejectTarget: DiskIdentity? = nil
    }

    public enum Phase: Equatable {
        case idle
        case opening
        case running(Run)
        case done(Done)
        case failed(String)
    }

    public enum Confirmation: Equatable {
        case erase(DiskInfo)
        case updateSystem(DiskInfo)

        var disk: DiskInfo {
            switch self {
            case .erase(let disk), .updateSystem(let disk): disk
            }
        }
    }

    /// A service waiting for the user to confirm it may run on the handheld.
    public struct ServiceRequest: Identifiable, Equatable {
        public let id = UUID()
        public var name: String
        /// The change to add once confirmed; nil for a favorite chosen for a new card.
        var change: CardChange?
        var favorite: String?
        /// Capabilities declared by the service.
        var capabilities: [String] = []
        /// Runtime dependencies to stage alongside the service once confirmed.
        var runtimes: [StagedPackage] = []
        /// The card's system runs services without root (`unprivileged` in
        /// `device/info.json`); false when the card does not say, or is new.
        var unprivileged = false

        /// What the confirmation says: on a system that runs services as root,
        /// that this one will; on one that does not, what the service asks for.
        public func message(_ l: Localizer) -> String {
            guard unprivileged else {
                return l("A service runs in the background on the handheld as root and may start at boot. As when installing a service from the Store, it needs your confirmation.\n\nOnce confirmed, the handheld does not ask again when it installs it.",
                         "服务会在掌机后台以 root 身份运行，可能开机自启。和在商店里安装服务一样，需要你确认。\n\n确认后，掌机安装它时不会再问。",
                         "サービスは携帯機のバックグラウンドで root として動作し、起動時に自動で始まることがあります。ストアでサービスをインストールするときと同じく、確認が必要です。\n\n確認すると、携帯機はインストール時にもう一度は尋ねません。",
                         "服務會在掌機背景以 root 身分運行，可能開機自啟。和在商店裡安裝服務一樣，需要你確認。\n\n確認後，掌機安裝它時不會再問。")
            }
            guard !capabilities.isEmpty else {
                return l("A service runs in the background on the handheld as its own user, not as root, and may start at boot. It needs no special permissions. As when installing a service from the Store, it needs your confirmation.\n\nOnce confirmed, the handheld does not ask again when it installs it.",
                         "服务会在掌机后台以自己的用户身份运行（不是 root），可能开机自启。它不需要特殊权限。和在商店里安装服务一样，需要你确认。\n\n确认后，掌机安装它时不会再问。",
                         "サービスは携帯機のバックグラウンドで root ではなく専用のユーザーとして動作し、起動時に自動で始まることがあります。特別な権限は必要ありません。ストアでサービスをインストールするときと同じく、確認が必要です。\n\n確認すると、携帯機はインストール時にもう一度は尋ねません。",
                         "服務會在掌機背景以自己的使用者身分運行（不是 root），可能開機自啟。它不需要特殊權限。和在商店裡安裝服務一樣，需要你確認。\n\n確認後，掌機安裝它時不會再問。")
            }
            let head = l("A service runs in the background on the handheld as its own user, not as root, and may start at boot. It asks for these permissions:",
                         "服务会在掌机后台以自己的用户身份运行（不是 root），可能开机自启。它需要以下权限：",
                         "サービスは携帯機のバックグラウンドで root ではなく専用のユーザーとして動作し、起動時に自動で始まることがあります。次の権限を求めています：",
                         "服務會在掌機背景以自己的使用者身分運行（不是 root），可能開機自啟。它需要以下權限：")
            let tail = l("As when installing a service from the Store, it needs your confirmation.\n\nOnce confirmed, the handheld does not ask again when it installs it.",
                         "和在商店里安装服务一样，需要你确认。\n\n确认后，掌机安装它时不会再问。",
                         "ストアでサービスをインストールするときと同じく、確認が必要です。\n\n確認すると、携帯機はインストール時にもう一度は尋ねません。",
                         "和在商店裡安裝服務一樣，需要你確認。\n\n確認後，掌機安裝它時不會再問。")
            let list = capabilities.map { "• " + Self.describe($0, l) }.joined(separator: "\n")
            return head + "\n" + list + "\n\n" + tail
        }

        /// A capability as the user reads it, with its name.
        static func describe(_ capability: String, _ l: Localizer) -> String {
            let what: String? = switch capability {
            case "CAP_NET_ADMIN": l("Change network settings: interfaces, routes and firewall", "修改网络设置：网卡、路由和防火墙",
                                    "ネットワーク設定の変更：インターフェース、ルート、ファイアウォール", "修改網路設定：網卡、路由和防火牆")
            case "CAP_NET_BIND_SERVICE": l("Listen on network ports below 1024", "监听 1024 以下的网络端口",
                                           "1024 未満のネットワークポートで待ち受け", "監聽 1024 以下的網路埠")
            case "CAP_NET_RAW": l("Use raw network sockets, as ping does", "使用原始网络套接字（如 ping）",
                                  "raw ネットワークソケットの使用（ping など）", "使用原始網路通訊端（如 ping）")
            default: nil
            }
            guard let what else { return capability }
            return what + l(" (\(capability))", "（\(capability)）", "（\(capability)）", "（\(capability)）")
        }
    }

    public typealias FileProgress = TransferProgress

    /// An available update of an app on the card.
    public struct UpdateOffer: Equatable {
        public var version: String
        /// The package on this Mac, once downloaded.
        public var package: CachedHandheldPackage?
    }

    unowned let app: AppModel
    var flash: FlashModel { app.flashModel }
    var handheld: HandheldModel { app.handheldModel }
    var l: Localizer { app.l }

    public var mode = Mode.pick
    public var tab = Tab.apps
    public private(set) var phase = Phase.idle
    public private(set) var session: Session?
    public var confirming: Confirmation? {
        didSet { if confirming != oldValue { typedName = "" } }
    }
    public var typedName = ""
    public var serviceRequest: ServiceRequest?
    /// A message for the page's alert: a package that cannot go on the card, files skipped.
    public var notice: Notice?

    // Opened card
    private var client: CardToolClient?
    private var process: CardToolProcess?
    private var descriptor: Int32 = -1
    private var pendingPreservedBootFiles: [PreservedBootFile] = []
    private var pendingBootBackupURL: URL?

    private final class BackupBox: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        func set(_ value: URL) {
            lock.lock()
            url = value
            lock.unlock()
        }
        func get() -> URL? {
            lock.lock()
            defer { lock.unlock() }
            return url
        }
    }
    /// The opened card, whose mounts stay blocked until it is closed.
    private var openedName: String?
    /// Counts openings and closings, so a result for one card session never lands in another.
    private var sessionGeneration = 0
    /// Closes the opened card, one close at a time: a second one waits for the first.
    private let closer = SingleFlight()

    /// Whether the card is being closed: the helper marks the data partition valid and checks it.
    public var isClosing: Bool { closer.isRunning }
    private var writer: CardWriter?
    /// Stop for the write running now, honoured right before each step that changes the card.
    private var stopFlag = CardStop()
    /// Set while the helper copies into the inbox, which only stopping the helper interrupts.
    private var helperWriting = false
    private var helperStopped = false
    /// Closes the card once a running operation ends, when the page was left meanwhile.
    private var deferredClose = DeferredCardClose()
    /// Package files an erase-and-write copies to the new card while it runs.
    private var writingFiles: Set<URL> = []
    /// What the boot partitions of the cards in the list said, read while they were mounted.
    private var previews: [DiskIdentity: BootInfo] = [:]
    /// In-flight `loadPreview` tasks, awaited before unmounting/opening a card so Gizlet itself
    /// never holds a mounted volume open during `DADiskUnmount`.
    private var previewTasks: [DiskIdentity: Task<Void, Never>] = [:]
    /// Board selection state read from each card's `GIZLETBOOT/dtbs/`.
    private var boardConfigs: [DiskIdentity: CardBoardConfig] = [:]
    public private(set) var boardSelectionSaving = false
    public private(set) var boardSelectionError: String?
    public private(set) var boardSelectionSavedDisk: DiskIdentity?

    // App changes
    /// The changes on the page, in the order they were made.
    public private(set) var changes: [CardChange] = []
    /// The changes the card had waiting when it was opened.
    public private(set) var onCard: [CardChange] = []
    /// The image written with a new system update.
    private var systemImage: PreparedImage?
    /// The board selection captured when staging a system update (`nil` preserves the card's setting).
    private(set) var systemBoardSelection: BoardSelection?
    public private(set) var preparingSystem = false
    /// Store updates of the card's apps, asked for its target and each app's channel.
    public private(set) var cardUpdates: [String: StoreUpdateStatus] = [:]
    /// Apps whose update is downloading, to be added as changes once it is in.
    private var awaitingUpdate: Set<String> = []
    /// Starred favorites downloading missing `.gzla` asset packs before staging.
    private var awaitingFavorite: Set<String> = []
    /// Optional hosted DLC slots currently downloading before staging onto the card.
    public private(set) var awaitingCardAssets: Set<String> = []
    private var cardAssetTasks: [String: Task<Void, Never>] = [:]
    /// Optional hosted DLC slot names chosen per favorite app ID (for card install & erase-and-write).
    public var selectedOptionalAssets: [String: Set<String>] = [:]
    /// Apps or favorites whose runtime dependencies are downloading before staging.
    public private(set) var awaitingDependencies: Set<String> = []
    private var dependencyTasks: [String: Task<Void, Never>] = [:]
    /// Runtimes automatically staged by `changes` (runtime ID -> staged dependent package IDs).
    private var autoStagedRuntimes: [String: Set<String>] = [:]

    // New card
    public var includeFavorites = true
    public var uncheckedFavorites: Set<String> = []
    public var checkedServices: Set<String> = []
    public private(set) var eraseImageFeatures: Set<String>?
    public private(set) var eraseBoardCatalog: BoardCatalog?
    public var eraseBoardSelection: BoardSelection = .auto
    /// Optional explicit Start board override for Update System (`nil` preserves the card's
    /// existing `dtbs/selection.txt` / migrates legacy `force-*` on same-SoC updates, and keeps
    /// the target image's default on cross-SoC updates).
    public var updateBoardSelection: BoardSelection?
    private var lastUpdateBoardDisk: DiskIdentity?
    /// The disk whose default OS image (SoC) has already been applied once its boot partition or
    /// MBR layout was inspected, so subsequent switches by the user are never overwritten.
    private var lastDefaultedImageDisk: DiskIdentity?
    /// When a card's detected SoC wasn't cached locally and `releases` was still empty, keep it
    /// pending so `loadRelease()` can apply it once the release manifest loads (unless the user
    /// already changed `flash.source` or switched cards).
    private var deferredDefaultBoard: (disk: DiskIdentity, board: OSBoard, sourceAtDefer: FlashModel.Source)?
    /// The disk for which the user explicitly changed `flash.source`, suppressing card-SoC defaulting
    /// even if `loadPreview` was still awaiting I/O when the user made their choice.
    private var userChoseImageDisk: DiskIdentity?
    /// The disk whose default OS release channel has already been applied once its `device/info.json`
    /// was read, so manual Stable ↔ Dev switches are never overwritten.
    private var lastDefaultedChannelDisk: DiskIdentity?
    /// The disk for which the user explicitly switched `flash.selectedChannel`.
    private var userChoseChannelDisk: DiskIdentity?
    /// Whether the user explicitly changed `eraseBoardSelection` for the current disk.
    private var userChoseEraseBoard = false

    // Files
    public private(set) var profileID: String?
    public private(set) var folder: [String] = []
    /// The folder shown and its entries, which actions use only once they are that folder's.
    private var listing = CardFolderListing()
    public var entries: [CardFileEntry] { listing.entries }
    /// Whether the entries shown are the folder's, so its files can be acted on.
    public var filesReady: Bool { listing.isReady }
    public var selectedFiles: Set<String> = []
    public private(set) var fileProgress: FileProgress?
    public private(set) var fileError: String?

    init(app: AppModel) {
        self.app = app
    }

    @ObservationIgnored var toolOverride: URL?
    var tool: URL? { toolOverride ?? CardToolProcess.bundled }
    public var hasTool: Bool { tool != nil }

    public var isWriting: Bool {
        if case .running = phase { return true }
        return fileProgress != nil || isClosing
    }

    public var isBusy: Bool {
        if phase == .opening { return true }
        return isWriting || preparingSystem || isEjectingAgain
    }

    /// Set while Eject Again runs.
    public private(set) var isEjectingAgain = false

    /// Ejects a closed card if it is still the one closed; tests give their own.
    @ObservationIgnored var ejectDisk: ((DiskIdentity) async throws -> Void)?
    /// Test hook: opens a card without `authopen` or spawning `gizlet-card serve`.
    @ObservationIgnored var sessionOpener: ((DiskInfo) async throws -> (disk: DiskInfo, layout: CardLayout, boot: BootInfo, client: CardToolClient))?
    /// Test hook: overrides live disk lookup before confirming a write without Disk Arbitration.
    @ObservationIgnored var describeDisk: ((String) -> DiskInfo?)?
    /// Test hook: intercepts `writeImage` so tests can verify which image is written without a raw block device fd.
    @ObservationIgnored var writeImageHook: ((PreparedImage, Bool, BoardSelection?) async throws -> [PreservedBootFile])?

    // MARK: Card list

    /// A Gizlet OS card has the `GIZLETBOOT` boot partition.
    public func isGizletCard(_ disk: DiskInfo) -> Bool { disk.volumeNames.contains("GIZLETBOOT") }

    /// Whether `CardPickView` should show its "Gizlet OS" section for `disk`.
    /// Only Gizlet OS cards offer in-place Update System… directly on Pick; non-Gizlet cards
    /// choose their chip/image, start board and apps inside `CardEraseView` instead.
    public func showsPickSystemSection(for disk: DiskInfo?) -> Bool {
        guard let disk, isGizletCard(disk) else { return false }
        return !flash.eraseBoards.isEmpty || flash.cardImageStatus != nil || eraseBoardCatalog != nil
    }

    /// Whether `CardPickView` should refresh OS image metadata and board catalog when `disk`
    /// is selected. Matches Windows `CardPage` by skipping Pick-level refreshes on non-Gizlet cards.
    public func shouldRefreshPickImage(for disk: DiskInfo?) -> Bool {
        guard let disk else { return false }
        return isGizletCard(disk)
    }

    /// One option shown in the card's Start board picker (catalog entry, custom `.dtb`, or missing target).
    public struct BoardChoice: Equatable, Hashable, Identifiable {
        public var selection: BoardSelection
        public var name: String
        public var hint: String?
        public var isCustom: Bool = false
        public var isMissing: Bool = false

        public var id: BoardSelection { selection }

        public func label(_ l: Localizer) -> String {
            if isMissing {
                return l("\(name) (not found in dtbs/)", "\(name)（dtbs/ 中未找到）", "\(name)（dtbs/ に見つかりません）", "\(name)（dtbs/ 中找不到）")
            }
            if isCustom {
                return l("\(name) (custom DTB)", "\(name)（自定义 DTB）", "\(name)（カスタム DTB）", "\(name)（自訂 DTB）")
            }
            if let hint, !hint.isEmpty {
                return "\(name) — \(hint)"
            }
            return name
        }
    }

    /// The model and last start of a Gizlet OS card, from its mounted boot partition.
    public func preview(_ disk: DiskInfo) -> BootInfo? { previews[disk.identity] }

    /// The `dtbs/` board selection state of a mounted Gizlet OS card (`nil` for older OS cards).
    public func boardConfig(_ disk: DiskInfo) -> CardBoardConfig? { boardConfigs[disk.identity] }

    /// Choices shown in the "This Card" Start board picker (excluding the leading Auto-detect option).
    public func boardChoices(for config: CardBoardConfig) -> [BoardChoice] {
        var choices: [BoardChoice] = []
        var known = Set<String>()
        let availableSet = Set(config.availableDTBs.map { $0.lowercased() })
        if let catalog = config.catalog {
            for board in catalog.boards {
                let lower = board.dtb.lowercased()
                guard availableSet.isEmpty || availableSet.contains(lower) else { continue }
                known.insert(lower)
                choices.append(BoardChoice(
                    selection: .dtb(lower),
                    name: board.name,
                    hint: board.localizedHint(for: l.tag)
                ))
            }
        }
        for dtb in config.availableDTBs {
            let lower = dtb.lowercased()
            guard !known.contains(lower) else { continue }
            known.insert(lower)
            choices.append(BoardChoice(selection: .dtb(lower), name: lower, hint: nil, isCustom: true))
        }
        if case .dtb(let selected) = config.selection, !known.contains(selected.lowercased()) {
            choices.append(BoardChoice(selection: .dtb(selected.lowercased()), name: selected.lowercased(), hint: nil, isMissing: true))
        }
        return choices
    }

    /// Canonical SoC board detected for `disk` (from an opened card's MBR signature, its
    /// `GIZLETBOOT/dtbs/boards.json`, `boot.scr`, DTBs, or `gizlet.log`). Used only as a default;
    /// never locks or blocks cross-SoC writes.
    public func detectedCardBoard(for disk: DiskInfo) -> OSBoard? {
        if let session, session.identity == disk.identity {
            if let board = session.layout.board ?? session.boot.board { return board }
        }
        if let catalogPartUUIDBoard = boardConfigs[disk.identity]?.catalog?.detectedPartUUIDBoard {
            return catalogPartUUIDBoard
        }
        if let previewBoard = previews[disk.identity]?.board {
            return previewBoard
        }
        if let catalogBoard = boardConfigs[disk.identity]?.catalog?.detectedBoard {
            return catalogBoard
        }
        if let config = boardConfigs[disk.identity] {
            return BootInfo.board(fromDTBNames: config.availableDTBs)
        }
        return nil
    }

    /// Whether `loadPreview(_:)` has already inspected `disk`'s mounted `GIZLETBOOT` volume.
    func hasLoadedPreview(_ disk: DiskInfo) -> Bool {
        guard isGizletCard(disk),
              disk.volumes.contains(where: { $0.name == "GIZLETBOOT" && $0.mountPoint != nil }) else {
            return true
        }
        return previews[disk.identity] != nil
    }

    func resetUpdateBoardIfDiskChanged(_ disk: DiskInfo) {
        if lastUpdateBoardDisk != disk.identity {
            lastUpdateBoardDisk = disk.identity
            updateBoardSelection = nil
            userChoseEraseBoard = false
            userChoseImageDisk = nil
            lastDefaultedImageDisk = nil
            userChoseChannelDisk = nil
            lastDefaultedChannelDisk = nil
            eraseBoardSelection = eraseBoardCatalog?.defaultSelection ?? .auto
            if deferredDefaultBoard?.disk != disk.identity {
                deferredDefaultBoard = nil
            }
        }
    }

    /// Records an explicit Start board choice from the Erase and Write picker so card defaults
    /// do not overwrite it while staying on the same disk.
    public func selectEraseBoard(_ selection: BoardSelection) {
        userChoseEraseBoard = true
        eraseBoardSelection = selection
    }

    func sourceDidChange() {
        deferredDefaultBoard = nil
        if let activeIdentity = session?.identity ?? flash.selectedDisk?.identity {
            userChoseImageDisk = activeIdentity
        }
    }

    func channelDidChange() {
        if let activeIdentity = session?.identity ?? flash.selectedDisk?.identity {
            userChoseChannelDisk = activeIdentity
        }
    }

    /// Defaults `flash.selectedChannel` once per opened card from its recorded `system_channel`
    /// (or base version), without locking or overriding manual channel switches.
    func applyCardChannelDefaultIfNeeded(for disk: DiskInfo, contents: CardContents) {
        guard lastDefaultedChannelDisk != disk.identity else { return }
        guard !isWriting, !preparingSystem, confirming == nil, change(for: CardChange.systemKey) == nil else { return }
        lastDefaultedChannelDisk = disk.identity
        guard userChoseChannelDisk != disk.identity else { return }
        let cardChannel: OSReleaseChannel
        if let raw = contents.info?.systemChannel {
            cardChannel = (raw == "dev") ? .dev : .stable
        } else if let base = contents.info?.base, let parsed = OSReleaseVersion(base) {
            cardChannel = parsed.channel
        } else {
            return
        }
        if flash.selectedChannel != cardChannel {
            flash.setChannelInternally(cardChannel)
        }
    }

    private func setDefaultImageSource(_ board: OSBoard) {
        flash.setSourceInternally(.cached(board))
    }

    /// Applies `disk`'s detected SoC and Start board as the initial default once per card,
    /// without locking or overriding choices the user makes afterwards (including while preview loads).
    func applyCardDefaultsIfNeeded(for disk: DiskInfo, detectedBoard explicitBoard: OSBoard? = nil) {
        guard lastDefaultedImageDisk != disk.identity else { return }
        guard !isWriting, !preparingSystem, confirming == nil, change(for: CardChange.systemKey) == nil else { return }
        let detected = explicitBoard ?? detectedCardBoard(for: disk)
        let hasInspected = explicitBoard != nil || previews[disk.identity] != nil || boardConfigs[disk.identity] != nil
        guard hasInspected else { return }

        if !userChoseEraseBoard, let catalog = eraseBoardCatalog,
           let matched = cardBoardSelection(for: disk, in: catalog) {
            eraseBoardSelection = matched
        }
        guard userChoseImageDisk != disk.identity else {
            lastDefaultedImageDisk = disk.identity
            deferredDefaultBoard = nil
            return
        }
        guard let detected else {
            deferredDefaultBoard = nil
            return
        }
        lastDefaultedImageDisk = disk.identity
        let canSwitchSource: Bool = switch flash.source {
        case .cached: true
        case .file: mode == .pick
        }
        guard canSwitchSource else {
            deferredDefaultBoard = nil
            return
        }
        let resolved = flash.resolveBoard(for: detected)
        if flash.releases[resolved] != nil || flash.installedImage(for: resolved) != nil {
            deferredDefaultBoard = nil
            if flash.source != .cached(resolved) {
                setDefaultImageSource(resolved)
            }
        } else if flash.releases.isEmpty {
            deferredDefaultBoard = (disk: disk.identity, board: detected, sourceAtDefer: flash.source)
        } else {
            deferredDefaultBoard = nil
        }
    }

    /// Called by `FlashModel.loadRelease()` right after `releases` is populated so a card whose
    /// detected SoC was not cached locally still becomes the default once the release list arrives.
    func applyDeferredDefaultBoardIfAvailable() {
        guard let pending = deferredDefaultBoard else { return }
        deferredDefaultBoard = nil
        guard !isWriting, !preparingSystem, change(for: CardChange.systemKey) == nil else { return }
        let activeIdentity = session?.identity ?? flash.selectedDisk?.identity
        guard activeIdentity == pending.disk else { return }
        guard flash.source == pending.sourceAtDefer else { return }
        let canSwitchSource: Bool = switch flash.source {
        case .cached: true
        case .file: mode == .pick
        }
        guard canSwitchSource else { return }
        let resolved = flash.resolveBoard(for: pending.board)
        if flash.releases[resolved] != nil || flash.installedImage(for: resolved) != nil, flash.source != .cached(resolved) {
            setDefaultImageSource(resolved)
        }
    }

    func loadPreview(_ disk: DiskInfo) async {
        if let running = previewTasks[disk.identity] {
            await running.value
            return
        }
        guard isGizletCard(disk),
              let volume = disk.volumes.first(where: { $0.name == "GIZLETBOOT" })?.mountPoint else { return }
        let identity = disk.identity
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.previewTasks[identity] = nil }
            if self.previews[identity] == nil {
                let info = await Task.detached(priority: .userInitiated) { BootInfo.read(volume: volume) }.value
                self.previews[identity] = info
            }
            let config = await Task.detached(priority: .userInitiated) { CardBootLogs.readBoardConfig(disk: disk) }.value
            self.boardConfigs[identity] = config
            if self.boardSelectionSavedDisk != identity {
                self.boardSelectionError = nil
            }
            if self.session?.identity == identity || self.flash.selectedDisk?.identity == identity {
                self.applyCardDefaultsIfNeeded(for: disk)
            }
        }
        previewTasks[identity] = task
        await task.value
    }

    private func waitForPreview(_ identity: DiskIdentity) async {
        if let running = previewTasks[identity] {
            await running.value
        }
    }

    /// Writes `GIZLETBOOT/dtbs/selection.txt` on a mounted Gizlet OS card without admin authorization.
    public func setBoardSelection(_ selection: BoardSelection, on disk: DiskInfo) async {
        guard !isBusy, !boardSelectionSaving, disk.isWritable else { return }
        guard let liveDisk = flash.disks.first(where: { $0.identity == disk.identity }),
              let gizletVol = CardBootLogs.volumes(of: liveDisk).first(where: \.isGizletBoot) else {
            boardSelectionError = app.l.describe(FlashError.cardChanged)
            return
        }
        if boardConfigs[disk.identity]?.selection == selection && boardConfigs[disk.identity]?.invalidToken == nil {
            return
        }
        boardSelectionSaving = true
        boardSelectionError = nil
        defer { boardSelectionSaving = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                try CardBootLogs.setBoardSelection(selection, on: gizletVol)
            }.value
            let reloaded = await Task.detached(priority: .userInitiated) {
                CardBootLogs.readBoardConfig(volume: gizletVol)
            }.value
            boardConfigs[disk.identity] = reloaded
            boardSelectionSavedDisk = disk.identity
            if !userChoseEraseBoard, let catalog = eraseBoardCatalog,
               let matched = cardBoardSelection(for: disk, in: catalog) {
                eraseBoardSelection = matched
            }
            app.log.record("Card: set dtbs/selection.txt on \(disk.bsdName) to \(selection.rawValue).")
        } catch {
            boardSelectionError = app.l.describe(error)
            app.log.record("Card: could not set dtbs/selection.txt on \(disk.bsdName)", error: error)
        }
    }

    func disksChanged() {
        if let confirming, flash.monitor.describe(confirming.disk.bsdName)?.identity != confirming.disk.identity {
            self.confirming = nil
        }
        if let session, phase == .idle, fileProgress == nil, !isClosing, flash.monitor.describe(session.disk.bsdName)?.identity != session.identity {
            lost()
        }
    }

    func diskDisappeared(_ name: String) {
        if confirming?.disk.bsdName == name { confirming = nil }
        if session?.disk.bsdName == name, !isWriting { lost() }
    }

    /// The opened card was taken out.
    private func lost() {
        app.log.record("Card: the opened card was removed.")
        teardown()
        notice = Notice(title: l("The card was removed", "卡被拔出了", "カードが取り外されました", "卡被拔出了"),
                        message: l("Changes not written yet are gone. If it was being written, put it back and open it again before using it.",
                                   "还没写入的更改已丢弃。如果拔出时正在写入，请插回并重新打开这张卡后再使用。",
                                   "書き込んでいない変更は破棄されました。書き込み中に取り外した場合は、挿し直して開き直してから使ってください。",
                                   "還沒寫入的更改已捨棄。如果拔出時正在寫入，請插回並重新打開這張卡後再使用。"))
    }

    func pageChanged(to page: Page) {
        guard page != .card else {
            deferredClose.pageOpened()
            return
        }
        if deferredClose.pageLeft(busy: isBusy), session != nil {
            Task { await closeQuietly() }
        }
        if case .done = phase { phase = .idle }
        if case .failed = phase { phase = .idle }
        mode = .pick
    }

    /// Leaving the page closes the opened card: the helper marks the data
    /// partition valid, checks it and exits. The card stays in the reader.
    private func closeQuietly() async {
        do {
            try await endSession(eject: false)
        } catch {
            app.log.record("Card: closing on leaving the page failed", error: error)
            notice = Notice(title: l("The card was not closed cleanly", "这张卡没有正常关闭", "カードを正常に閉じられませんでした", "這張卡沒有正常關閉"),
                            message: app.l.describe(error))
        }
    }

    /// Ends every busy operation: closes the card when the page was left
    /// meanwhile, and lets a waiting Launcher update go on.
    private func finishRun() {
        if deferredClose.operationEnded(busy: isBusy, onPage: app.section == .card), session != nil {
            Task { await closeQuietly() }
        }
        app.updateModel.finishWhenIdle()
    }

    /// The files on this Mac that pending changes, or an erase-and-write running
    /// now, copy to a card: the handheld cache keeps them until then.
    public var protectedFiles: Set<URL> { CardPlan.sources(of: changes).union(writingFiles) }

    /// The downloaded image a pending system update writes, which a download never replaces.
    var pendingSystemImage: PreparedImage? { systemImage }

    /// The releases whose system update a pending change copies from this Mac.
    public var protectedSystemTags: Set<String> {
        Set(changes.compactMap { if case .system(let stage) = $0, stage.source != nil { stage.tag } else { nil } })
    }

    // MARK: Opening

    /// "Open This Card…": one administrator password, then the card's apps, system and files.
    public func open(_ disk: DiskInfo) async {
        guard session == nil, !isBusy, let tool else { return }
        resetUpdateBoardIfDiskChanged(disk)
        phase = .opening
        defer { finishRun() }
        do {
            try await startSession(disk, tool: tool)
            phase = .idle
            tab = .apps
            mode = .pick
            afterOpen()
        } catch {
            app.log.record("Card: could not open \(disk.bsdName)", error: error)
            phase = .failed(app.l.describe(error))
        }
    }

    private func startSession(_ chosen: DiskInfo, tool: URL, applyDefaults: Bool = true) async throws {
        if let sessionOpener {
            let opened = try await sessionOpener(chosen)
            try await attach(disk: opened.disk, layout: opened.layout, boot: opened.boot, client: opened.client, applyDefaults: applyDefaults)
            return
        }
        await loadPreview(chosen)
        let preview = previews[chosen.identity]
        let (disk, fd) = try await flash.authorize(chosen.identity)
        descriptor = fd
        openedName = disk.bsdName
        do {
            let capacity = disk.size
            let layout = try await Task.detached { try CardLayout.read(capacity: capacity) { try readBytes(fd, at: $0, count: $1) } }.value
            // The boot partition is read afresh, through the opened card: a system written
            // since the preview changes its features. Only the preview knows when it last started.
            var boot = (try? await Task.detached { try BootInfo.read(layout: layout) { try readBytes(fd, at: $0, count: $1) } }.value) ?? preview
            if boot != nil, boot?.lastBoot == nil { boot?.lastBoot = preview?.lastBoot }
            if boot != nil, boot?.board == nil { boot?.board = layout.board ?? preview?.board }
            let process = try CardToolProcess(tool: tool, device: .descriptor(fd), offset: layout.dataStart)
            let client = CardToolClient(transport: process)
            self.process = process
            self.client = client
            let state = try await client.open()
            let contents = try await client.info()
            session = Session(disk: disk, layout: layout, boot: boot ?? BootInfo(), contents: contents, health: CardHealth(state: state))
            sessionGeneration += 1
            loadPending()
            if applyDefaults {
                applyCardChannelDefaultIfNeeded(for: disk, contents: contents)
                applyCardDefaultsIfNeeded(for: disk, detectedBoard: layout.board ?? boot?.board)
            }
            let layoutNote = layout.isFourPartition ? ", 4-partition (GIZLETDATA \(layout.userDataBytes ?? 0) bytes)" : ""
            app.log.record("Card: opened \(disk.bsdName): data partition \(state.state)\(state.writable ? "" : ", read-only")\(layoutNote), \(contents.packages.count) packages, \(contents.freeBytes) bytes free, features \(boot?.features.sorted().joined(separator: ",") ?? "unknown").")
        } catch {
            if let process { app.log.record("Card: gizlet-card said: \(process.diagnostics.suffix(1000))") }
            teardown()
            throw error
        }
    }

    private func afterOpen() {
        handheld.refresh()
        let app = self.app
        if let name = session?.disk.bsdName {
            Task { [weak app] in
                guard let app else { return }
                await app.flashModel.refreshCardImage(reason: "\(name) opened")
            }
        }
        Task { [weak app, weak self] in
            guard let app, let self else { return }
            await self.checkCardUpdates()
            _ = app
        }
        if let first = session?.contents.profiles.first {
            Task { [weak app, weak self] in
                guard let app, let self else { return }
                await self.selectProfile(first.id)
                _ = app
            }
        }
    }

    /// Stops the helper, closes the descriptor and lets macOS mount the card
    /// again, unless it is about to be ejected: then the eject lets it.
    private func teardown(releasingMounts: Bool = true) {
        client?.terminate()
        client = nil
        process = nil
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
        pendingPreservedBootFiles = []
        pendingBootBackupURL = nil
        if let openedName {
            flash.monitor.unclaim(openedName)
            if releasingMounts { flash.release(openedName) }
        }
        openedName = nil
        session = nil
        sessionGeneration += 1
        changes = []
        onCard = []
        handheld.collectGarbage()
        systemImage = nil
        systemBoardSelection = nil
        cardUpdates = [:]
        awaitingUpdate = []
        awaitingFavorite = []
        awaitingCardAssets = []
        for task in cardAssetTasks.values { task.cancel() }
        cardAssetTasks = [:]
        awaitingDependencies = []
        for task in dependencyTasks.values { task.cancel() }
        dependencyTasks = [:]
        autoStagedRuntimes = [:]
        profileID = nil
        folder = []
        _ = listing.show(nil)
        selectedFiles = []
        fileError = nil
    }

    /// Closes the opened card: the helper sets the valid flag again, checks the
    /// data partition and exits; then the card is ejected when asked.
    /// Closes the opened card, or waits for the close already running: never two at once.
    /// Closing counts as busy until it ends, so nothing else uses the card meanwhile.
    /// Returns why the card, closed and checked, could not be ejected.
    @discardableResult
    private func endSession(eject: Bool) async throws -> Error? {
        guard session != nil || closer.isRunning else { return nil }
        defer { if !closer.isRunning { finishRun() } }
        var ejectFailure: Error?
        try await closer.run { [unowned self] in ejectFailure = try await self.closeSession(eject: eject) }
        return ejectFailure
    }

    private func closeSession(eject: Bool) async throws -> Error? {
        guard let session else { return nil }
        var problems: [String]?
        var closeError: Error?
        let preserved = pendingPreservedBootFiles
        let backupURL = pendingBootBackupURL
        pendingPreservedBootFiles = []
        pendingBootBackupURL = nil
        if let client {
            do {
                let result = try await client.close()
                if let check = result.check, !check.ok { problems = check.problems }
            } catch {
                closeError = error
            }
        }
        let identity = session.identity
        // Closing the device makes macOS read the card's partitions again; its
        // boot volume must not mount before the restore/eject, or it refuses it.
        teardown(releasingMounts: !eject && preserved.isEmpty)
        var restoreError: Error?
        if !preserved.isEmpty {
            do {
                try await restorePreservedBootFiles(preserved, backupURL: backupURL, on: identity)
            } catch {
                restoreError = error
            }
            if !eject || restoreError != nil || problems != nil || closeError != nil {
                flash.release(identity.bsdName)
            }
        } else if eject, problems != nil || closeError != nil {
            flash.release(identity.bsdName)
        }
        if let problems {
            app.log.record("Card: the data partition check after closing found problems: \(problems.joined(separator: "; "))")
        }
        if let restoreError { throw restoreError }
        if let problems { throw CardPageError.checkFailed(problems) }
        if let closeError { throw closeError }
        guard eject else { return nil }
        return await ejectClosed(identity)
    }

    /// Ejects a card closed a moment ago. Its volumes stay blocked from mounting
    /// until the eject has ended: closing the device makes macOS read the card's
    /// partitions again, and a boot volume mounted meanwhile made the eject fail
    /// (EBUSY, 0xC010). Busy is tried again for about five seconds. Returns why
    /// it could not be ejected; nil when it was, or it is no longer there.
    private func ejectClosed(_ target: DiskIdentity) async -> Error? {
        flash.monitor.setMountsBlocked(true, for: target.bsdName)
        defer { flash.release(target.bsdName) }
        do {
            if let ejectDisk {
                try await ejectDisk(target)
            } else {
                // Only this card: one taken out, or another given its name meanwhile, is left alone.
                try await flash.monitor.eject(target) { error, attempt in
                    app.log.record("Card: \(target.bsdName) is busy (\(english(error))); ejecting again, try \(attempt + 1).")
                }
            }
            return nil
        } catch {
            return error
        }
    }

    private func english(_ error: Error) -> String { Localizer(language: .english).describe(error) }

    /// Shows how a write or close ended: done with the card ejected, or, when
    /// only the eject failed, done all the same, saying why it was not ejected,
    /// with Eject Again. What was written is on the card and checked either way.
    private func showDone(_ done: Done, target: DiskIdentity, ejectFailure: Error?, written: Bool = true) {
        if written {
            if lastDefaultedImageDisk == target { lastDefaultedImageDisk = nil }
            if deferredDefaultBoard?.disk == target { deferredDefaultBoard = nil }
            if userChoseImageDisk == target { userChoseImageDisk = nil }
            if lastDefaultedChannelDisk == target { lastDefaultedChannelDisk = nil }
            if userChoseChannelDisk == target { userChoseChannelDisk = nil }
            if lastUpdateBoardDisk == target { userChoseEraseBoard = false }
        }
        var done = done
        if let ejectFailure {
            app.log.record("Card: \(written ? "written" : "closed and checked"); eject failed: \(english(ejectFailure))")
            done.ejectProblem = app.l.describe(ejectFailure)
            done.ejectTarget = target
        }
        phase = .done(done)
    }

    /// Ejects a card the page closed itself, then shows `done`, with why it was not ejected if it was not.
    func ejectAndShow(_ done: Done, target: DiskIdentity, written: Bool = true) async {
        showDone(done, target: target, ejectFailure: await ejectClosed(target), written: written)
    }

    /// "Eject Again", after a write or close whose eject failed.
    public func ejectAgain() async {
        guard case .done(var done) = phase, let target = done.ejectTarget, !isBusy else { return }
        isEjectingAgain = true
        defer { isEjectingAgain = false }
        if let failure = await ejectClosed(target) {
            app.log.record("Card: ejecting \(target.bsdName) failed again: \(english(failure))")
            done.ejectProblem = app.l.describe(failure)
        } else {
            app.log.record("Card: ejected \(target.bsdName) on trying again.")
            done.ejectProblem = nil
            done.ejectTarget = nil
        }
        if case .done = phase { phase = .done(done) }
    }

    /// "Eject": closes the card, checking it once more, and ejects it.
    public func eject() async {
        guard let session, !isBusy else { return }
        let name = session.disk.displayName
        let identity = session.identity
        let waiting = CardWaiting.count(written: onCard, modified: false, planID: session.contents.plan?.id, resultsPlan: session.contents.results?.plan,
                                        appsDirect: appsDirect) ?? 0
        do {
            if let failure = try await endSession(eject: true) {
                let detail = waiting > 0
                    ? l("The changes on it wait for the handheld's next start.", "卡上的更改会在掌机下次开机时执行。", "カードの変更は携帯機の次回起動時に実行されます。", "卡上的更改會在掌機下次開機時執行。")
                    : l("Its data partition was checked and closed.", "数据分区已检查并关闭。", "データパーティションを確認して閉じました。", "資料分割區已檢查並關閉。")
                showDone(Done(title: l("“\(name)” is closed and checked", "「\(name)」已关闭并检查过", "「\(name)」を閉じて確認しました", "「\(name)」已關閉並檢查過"), detail: detail),
                         target: identity, ejectFailure: failure, written: false)
            } else {
                app.log.record("Card: ejected \(name).")
            }
        } catch {
            app.log.record("Card: eject failed", error: error)
            phase = .failed(app.l.describe(error))
        }
    }

    // MARK: State

    /// Read-only for the rest of the session once a check found problems.
    public var readOnly: ReadOnly? { session?.health.readOnly }

    /// Whether this card's system applies changes written from a computer.
    public var supportsInbox: Bool { session?.boot.supportsInbox ?? false }

    /// Whether this card's Gizlet OS supports Inbox schema 2 (split-asset packages in `plan.json`).
    public var supportsInboxV2: Bool { (session?.contents.info?.inbox ?? 1) >= 2 }

    /// Whether this card's Gizlet OS supports Inbox schema 3 (`asset_add` / `asset_remove` in `plan.json`).
    public var supportsInboxV3: Bool { (session?.contents.info?.inbox ?? 1) >= 3 }

    /// Whether apps can be changed: a writable data partition, a system that
    /// applies the inbox, and no waiting plan from a newer desktop version.
    public var appsEditable: Bool {
        guard let session else { return false }
        return readOnly == nil && supportsInbox && !session.contents.planUnreadable
    }

    /// File writes need the same system as app changes.
    public var filesWritable: Bool { readOnly == nil && supportsInbox }

    /// Whether this Mac installs the card's apps itself: the card has a valid
    /// profile, or its system takes the stars of a card with none
    /// (`card-install`). On any other card, such as one written with an older
    /// image and not started yet, apps go through the inbox as services do.
    /// Read from the card as it is now, so it holds however the card was
    /// opened or read again.
    public var appsDirect: Bool {
        guard let session else { return true }
        return CardWrite.appsDirect(bootProfile: session.contents.bootProfile, features: session.boot.features)
    }

    /// Opens a card whose `gizlet-card serve` is already running, as `open`
    /// does after `authopen`: for tests, which have no administrator password.
    func attach(disk: DiskInfo, layout: CardLayout, boot: BootInfo, client: CardToolClient, applyDefaults: Bool = false) async throws {
        let state = try await client.open()
        let contents = try await client.info()
        self.client = client
        openedName = disk.bsdName
        session = Session(disk: disk, layout: layout, boot: boot, contents: contents, health: CardHealth(state: state))
        sessionGeneration += 1
        loadPending()
        if applyDefaults {
            applyCardChannelDefaultIfNeeded(for: disk, contents: contents)
            applyCardDefaultsIfNeeded(for: disk, detectedBoard: layout.board ?? boot.board)
        }
    }

    /// The changes the card has waiting. Their files stay in the inbox: writing
    /// the plan again keeps them, so they need no copy on this Mac.
    private func loadPending() {
        guard let session else { return }
        // A package also checked in the handheld cache has its unpacked size known; see `CardPlan.pending`.
        var sizes = handheld.inspected.mapValues(\.unpackedBytes)
        for (sha, pack) in handheld.inspectedAssets { sizes[sha] = pack.unpackedBytes }
        onCard = CardPlan.pending(on: session.contents, unpackedSizes: sizes)
        changes = onCard
        autoStagedRuntimes = [:]
    }

    /// A cached package's or asset pack's unpacked size became known: waiting changes of it take it,
    /// on the page and in what the card holds alike, so neither looks changed.
    func unpackedSizeKnown(sha256: String, bytes: UInt64) {
        func sized(_ list: [CardChange]) -> [CardChange] {
            list.map { change in
                switch change {
                case .install(var package):
                    var changed = false
                    if package.sha256 == sha256 {
                        let assetsUnpacked = package.assets.reduce(UInt64(0)) { $0 + $1.unpackedBytes }
                        let target = bytes + assetsUnpacked
                        if package.unpackedBytes != target {
                            package.unpackedBytes = target
                            changed = true
                        }
                    }
                    for index in package.assets.indices where package.assets[index].sha256 == sha256 && (package.assets[index].unpackedBytes != bytes || !package.assets[index].unpackedKnown) {
                        let oldAssetBytes = package.assets[index].unpackedBytes
                        package.assets[index].unpackedBytes = bytes
                        package.assets[index].unpackedKnown = true
                        package.unpackedBytes = (package.unpackedBytes >= oldAssetBytes ? package.unpackedBytes - oldAssetBytes : 0) + bytes
                        changed = true
                    }
                    return changed ? .install(package) : change
                case .assetAdd(let appID, var asset) where asset.sha256 == sha256 && (asset.unpackedBytes != bytes || !asset.unpackedKnown):
                    asset.unpackedBytes = bytes
                    asset.unpackedKnown = true
                    return .assetAdd(appID: appID, asset: asset)
                default:
                    return change
                }
            }
        }
        onCard = sized(onCard)
        changes = sized(changes)
    }

    // MARK: Changes

    public func change(for key: String) -> CardChange? { changes.first { $0.key == key } }

    /// Whether the change was already waiting on the card when it was opened.
    public func isOnCard(_ key: String) -> Bool { onCard.contains { $0.key == key } }

    /// Whether the page's changes differ from what the card has waiting.
    public var isModified: Bool { changes != onCard }

    /// What a change's row says: not written yet, or on the card waiting for the handheld.
    public func tag(for change: CardChange) -> CardChangeTag {
        var installed = false
        if case .install(let package) = change { installed = session?.contents.package(package.id) != nil }
        return CardChangeTag.of(change, written: onCard, installed: installed, appsDirect: appsDirect)
    }

    /// App changes an earlier version left in the card's plan, for the handheld
    /// to do. This version does them itself, on a card whose apps it installs: the page offers to now.
    public var inboxApps: [CardChange] { CardWaiting.inboxApps(changes: changes, written: onCard, appsDirect: appsDirect) }

    /// Whether the bar offers Install Now: the card holds app changes from an
    /// earlier write, and the page has no edits of its own.
    public var offersInstallNow: Bool { !isModified && !inboxApps.isEmpty && appsEditable }

    /// How many services and system updates wait on the card for the handheld's
    /// next start, when the page has no edits and the handheld has not run them yet.
    public var waitingOnCard: Int? {
        guard let contents = session?.contents else { return nil }
        return CardWaiting.count(written: onCard, modified: isModified, planID: contents.plan?.id, resultsPlan: contents.results?.plan, appsDirect: appsDirect)
    }

    private func set(_ change: CardChange) {
        if case .uninstall(let appID, _) = change {
            cancelPendingCardAssets(for: appID)
        }
        if let index = changes.firstIndex(where: { $0.key == change.key }) {
            changes[index] = change
        } else {
            changes.append(change)
        }
    }

    private func isPendingUninstall(_ appID: String) -> Bool {
        changes.contains {
            if case .uninstall(let id, _) = $0 { return id == appID }
            return false
        }
    }

    /// Cancels any in-flight DLC downloads and clears pending `asset_add`/`asset_remove` changes for `appID`.
    private func cancelPendingCardAssets(for appID: String) {
        let prefix = "\(appID)\0asset:"
        var removedAny = false
        changes.removeAll { change in
            switch change {
            case .assetAdd(let id, _) where id == appID, .assetRemove(let id, _) where id == appID:
                removedAny = true
                return true
            default:
                return false
            }
        }
        for key in Array(cardAssetTasks.keys) where key.hasPrefix(prefix) {
            cardAssetTasks.removeValue(forKey: key)?.cancel()
            awaitingCardAssets.remove(key)
        }
        for key in Array(awaitingCardAssets) where key.hasPrefix(prefix) {
            awaitingCardAssets.remove(key)
        }
        if removedAny {
            handheld.collectGarbage()
        }
    }

    /// Undoes the change of `key`, including one waiting on the card.
    public func undo(_ key: String) {
        changes.removeAll { $0.key == key }
        autoStagedRuntimes.removeValue(forKey: key)
        for runtimeID in Array(autoStagedRuntimes.keys) {
            autoStagedRuntimes[runtimeID]?.remove(key)
            if autoStagedRuntimes[runtimeID]?.isEmpty == true {
                autoStagedRuntimes.removeValue(forKey: runtimeID)
                changes.removeAll { $0.key == runtimeID }
            }
        }
        if key == CardChange.systemKey {
            systemImage = nil
            systemBoardSelection = nil
        }
        handheld.collectGarbage()
    }

    /// Adds an install (plus any required shared runtimes), asking first when it puts a service on the card that is not there already.
    private func add(_ staged: StagedPackage, name: String, runtimes: [StagedPackage] = []) {
        if staged.isSplit && !CardChange.install(staged).isDirect(appsDirect: appsDirect) && !supportsInboxV2 {
            notice = Notice(
                title: l("Update Gizlet OS first", "请先更新质子 OS", "先に Gizlet OS を更新してください", "請先更新質子 OS"),
                message: app.l.describe(CardPageError.inboxUpgradeRequired)
            )
            return
        }
        if session?.contents.needsServiceConfirmation(id: staged.id, kind: staged.kind) ?? (staged.kind == .service) {
            serviceRequest = ServiceRequest(name: name, change: .install(staged), capabilities: staged.capabilities ?? [],
                                            runtimes: runtimes, unprivileged: session?.contents.info?.unprivileged == true)
        } else {
            commitStaged(staged, runtimes: runtimes)
        }
    }

    private func commitStaged(_ staged: StagedPackage, runtimes: [StagedPackage]) {
        for runtime in runtimes {
            autoStagedRuntimes[runtime.id, default: []].insert(staged.id)
            if case .install(let existing) = change(for: runtime.id),
               GizletVersion.compare(existing.version, runtime.version) >= 0 {
                continue
            }
            set(.install(runtime))
        }
        if staged.kind == .runtime {
            autoStagedRuntimes.removeValue(forKey: staged.id)
        }
        set(.install(staged))
    }

    /// The changes in the order they are applied: non-runtime uninstalls, runtime uninstalls,
    /// runtime installs, other installs, then system updates.
    var orderedChanges: [CardChange] {
        Self.orderChanges(changes)
    }

    private static func orderChanges(_ list: [CardChange]) -> [CardChange] {
        func bucket(_ change: CardChange) -> Int {
            switch change {
            case .uninstall(_, let kind): return kind == .runtime ? 1 : 0
            case .install(let pkg): return pkg.kind == .runtime ? 2 : 3
            case .assetRemove: return 4
            case .assetAdd: return 5
            case .system: return 6
            }
        }
        return (0...6).flatMap { b in list.filter { bucket($0) == b } }
    }

    public func uninstall(_ package: CardPackage) {
        guard appsEditable else { return }
        cancelPendingCardAssets(for: package.id)
        set(.uninstall(id: package.id, kind: package.kind))
    }

    /// User-facing installed packages (apps and services), sorted by name.
    public var cardPackages: [CardPackage] {
        (session?.contents.userPackages ?? []).sorted { $0.name(for: l.tag).localizedStandardCompare($1.name(for: l.tag)) == .orderedAscending }
    }

    /// Shared runtimes installed on the card, sorted by name.
    public var cardRuntimes: [CardPackage] {
        (session?.contents.runtimePackages ?? []).sorted { $0.name(for: l.tag).localizedStandardCompare($1.name(for: l.tag)) == .orderedAscending }
    }

    /// An update of a Store package on the card: online, the newest version of its
    /// channel for the card's target; offline, a newer package downloaded on this Mac.
    public func update(for package: CardPackage) -> UpdateOffer? {
        guard let session, let origin = session.contents.origin(for: package.id) else { return nil }
        let cached = handheld.packages[package.id].flatMap { cached -> CachedHandheldPackage? in
            guard cached.repo.lowercased() == origin.repo.lowercased(), cached.channel == origin.channel,
                  GizletVersion.compare(cached.version, package.version) > 0, fits(cached) == nil else { return nil }
            return cached
        }
        if let version = Self.storeUpdate(cardUpdates[package.id], installed: package.version) {
            return UpdateOffer(version: version, package: cached?.version == version ? cached : nil)
        }
        return cached.map { UpdateOffer(version: $0.version, package: $0) }
    }

    /// The version a Store update check offers for an app with `installed`
    /// on the card: only a newer one. A check made before a write installed
    /// that version, or a newer one, offers nothing any more.
    static func storeUpdate(_ status: StoreUpdateStatus?, installed: String) -> String? {
        guard let status, let version = status.version, !status.isDowngrade, GizletVersion.compare(version, installed) > 0 else { return nil }
        return version
    }

    /// SHA-256 hashes of hosted asset packs currently installed on `package` on the card
    /// (never skipping optional packs that were merely declared in `manifest.assets` without being installed).
    static func installedCardAssetSHAs(for package: CardPackage, origin: CardOrigin?) -> Set<String> {
        let installedNames = package.installedAssets.map(Set.init)
        if let manifestAssets = package.manifest?.assets {
            let active = manifestAssets.filter { asset in
                guard asset.download else { return false }
                if let installedNames {
                    return installedNames.contains(asset.name)
                }
                if let originAssets = origin?.assets {
                    return originAssets.contains(where: { $0.name == asset.name })
                }
                return asset.required
            }
            return Set(active.compactMap(\.sha256))
        }
        return Set((origin?.assets ?? []).compactMap(\.sha256))
    }

    /// Hosted asset slot names currently installed on `package` on the card.
    static func installedCardAssetNames(for package: CardPackage, origin: CardOrigin?) -> Set<String> {
        if let installed = package.installedAssets {
            return Set(installed)
        }
        if let originAssets = origin?.assets {
            return Set(originAssets.map(\.name))
        }
        return []
    }

    /// Updates a card package from its downloaded package, or downloads it first.
    public func update(_ package: CardPackage) {
        guard appsEditable, let offer = update(for: package), let origin = session?.contents.origin(for: package.id) else { return }
        let offers = cardUpdates[package.id]?.runtimes ?? []
        if let cached = offer.package, let staged = staged(cached, favorite: false) {
            stageWithDependencies(staged, name: package.name(for: l.tag), extraOffers: offers)
            return
        }
        awaitingUpdate.insert(package.id)
        let cardAssets = Self.installedCardAssetSHAs(for: package, origin: origin)
        let keepOptional = Self.installedCardAssetNames(for: package, origin: origin)
        handheld.start(package.id, repo: origin.repo, channel: origin.channel,
                       skipAssetSHAs: cardAssets, includeOptionalAssets: keepOptional)
    }

    /// Optional hosted DLC slots declared by an installed card package's manifest.
    public func cardOptionalAssets(for package: CardPackage) -> [ManifestAsset] {
        (package.manifest?.assets ?? []).filter { $0.download && !$0.required }
    }

    /// Whether an optional hosted DLC slot is currently installed on `package` on the card.
    public func isCardAssetInstalled(_ slotName: String, on package: CardPackage) -> Bool {
        if let installed = package.installedAssets {
            return installed.contains(slotName)
        }
        return session?.contents.origin(for: package.id)?.assets?.contains(where: { $0.name == slotName }) == true
    }

    /// Optional hosted DLC slots offered by a cached favorite package.
    public func optionalAssets(forFavorite id: String) -> [CachedHandheldAsset] {
        handheld.packages[id]?.optionalHostedAssets ?? []
    }

    public func isOptionalAssetSelected(_ name: String, for id: String) -> Bool {
        selectedOptionalAssets[id]?.contains(name) == true
    }

    public func setOptionalAssetSelected(_ name: String, for id: String, _ selected: Bool) {
        var set = selectedOptionalAssets[id] ?? []
        if selected {
            set.insert(name)
            if let cached = handheld.packages[id],
               let asset = cached.optionalHostedAssets.first(where: { $0.name == name }),
               handheld.cache.cachedAssetURL(for: asset) == nil {
                Task { _ = try? await handheld.ensureOptionalAsset(asset, appID: id) }
            }
        } else {
            set.remove(name)
        }
        selectedOptionalAssets[id] = set.isEmpty ? nil : set
    }

    /// Stages removing an optional hosted DLC slot from an installed card app.
    public func removeCardAsset(_ slotName: String, from package: CardPackage) {
        guard appsEditable, !isPendingUninstall(package.id) else { return }
        let change = CardChange.assetRemove(appID: package.id, name: slotName)
        if !change.isDirect(appsDirect: appsDirect) && !supportsInboxV3 {
            notice = Notice(
                title: l("Update Gizlet OS first", "请先更新质子 OS", "先に Gizlet OS を更新してください", "請先更新質子 OS"),
                message: app.l.describe(CardPageError.inboxUpgradeRequiredV3)
            )
            return
        }
        set(change)
    }

    /// Downloads (if needed) and stages adding an optional hosted DLC slot onto an installed card app.
    public func addCardAsset(_ asset: ManifestAsset, to package: CardPackage) {
        guard appsEditable, !isPendingUninstall(package.id), asset.download,
              let size = asset.size, let sha256 = asset.sha256, let session else { return }
        let key = CardChange.assetKey(appID: package.id, name: asset.name)
        let dummy = CardChange.assetAdd(appID: package.id, asset: StagedAsset(
            name: asset.name, mount: asset.mount, file: assetPackFileName(id: package.id, name: asset.name),
            size: size, sha256: sha256, unpackedBytes: roundUpToBlock(size), unpackedKnown: false, source: nil
        ))
        if !dummy.isDirect(appsDirect: appsDirect) && !supportsInboxV3 {
            notice = Notice(
                title: l("Update Gizlet OS first", "请先更新质子 OS", "先に Gizlet OS を更新してください", "請先更新質子 OS"),
                message: app.l.describe(CardPageError.inboxUpgradeRequiredV3)
            )
            return
        }
        guard !awaitingCardAssets.contains(key) else { return }
        awaitingCardAssets.insert(key)
        let generation = sessionGeneration
        let target = session.target
        let origin = session.contents.origin(for: package.id)
        let urlSession = self.handheld.session
        cardAssetTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.cardAssetTasks[key] = nil
                self.awaitingCardAssets.remove(key)
            }
            do {
                let fileName = assetPackFileName(id: package.id, name: asset.name)
                let cachedCandidate = self.handheld.cache.assetURL(sha256: sha256)
                let localURL: URL
                let downloadURL: URL?
                if let attrs = try? FileManager.default.attributesOfItem(atPath: cachedCandidate.path),
                   attrs[.type] as? FileAttributeType == .typeRegular,
                   attrs[.size] as? UInt64 == size,
                   (try? GizletCore.sha256(of: cachedCandidate)) == sha256 {
                    localURL = cachedCandidate
                    downloadURL = nil
                } else if let favAsset = self.handheld.packages[package.id]?.hostedAssets.first(where: { $0.name == asset.name && $0.sha256 == sha256 }) {
                    localURL = try await self.handheld.ensureOptionalAsset(favAsset, appID: package.id)
                    downloadURL = favAsset.url
                } else if let origin {
                    await self.app.ensureSiteReady()
                    let client = StoreClient(site: self.app.site, platform: target.platform, session: urlSession)
                    let offer = try await client.offer(origin.repo, channel: origin.channel)
                    guard let offered = offer.package.hostedAssets.first(where: { $0.name == asset.name }),
                          offered.sha256 == sha256, let rawURL = offered.url else {
                        throw StoreInstallError.updateBaseGameForDLC(appName: package.name(for: self.l.tag), slotName: asset.displayTitle(for: self.l.tag))
                    }
                    localURL = try await self.handheld.cache.downloadAsset(
                        name: asset.name, mount: asset.mount, size: size, sha256: sha256,
                        rawURL: rawURL, expectedID: package.id, site: self.app.site, session: urlSession
                    )
                    downloadURL = self.app.site.assetURL(for: rawURL)
                } else {
                    throw StoreInstallError.updateBaseGameForDLC(appName: package.name(for: self.l.tag), slotName: asset.displayTitle(for: self.l.tag))
                }
                try Task.checkCancellation()
                let pack = try await Task.detached(priority: .userInitiated) {
                    try HandheldAssetPack.inspect(localURL, expected: asset, appID: package.id)
                }.value
                guard !Task.isCancelled, self.sessionGeneration == generation, self.appsEditable,
                      !self.isPendingUninstall(package.id) else { return }
                let staged = StagedAsset(name: asset.name, mount: asset.mount, file: fileName, size: size,
                                         sha256: sha256, unpackedBytes: pack.unpackedBytes, unpackedKnown: true,
                                         source: localURL, reuse: false, downloadURL: downloadURL)
                self.set(.assetAdd(appID: package.id, asset: staged))
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                guard !Task.isCancelled, self.sessionGeneration == generation, !self.isPendingUninstall(package.id) else { return }
                self.notice = Notice(
                    title: self.l("Cannot add \(asset.displayTitle(for: self.l.tag))", "无法添加 \(asset.displayTitle(for: self.l.tag))",
                                  "\(asset.displayTitle(for: self.l.tag)) を追加できません", "無法新增 \(asset.displayTitle(for: self.l.tag))"),
                    message: self.app.l.describe(error)
                )
            }
        }
    }

    public func isDownloadingUpdate(_ id: String) -> Bool {
        (awaitingUpdate.contains(id) && handheld.downloading[id] != nil) || awaitingDependencies.contains(id)
    }

    /// A package downloaded for a waiting update or favorite install.
    func packageArrived(_ id: String) {
        if awaitingUpdate.remove(id) != nil, let package = session?.contents.package(id), appsEditable,
           let offer = update(for: package), let cached = offer.package, let staged = staged(cached, favorite: false) {
            let offers = cardUpdates[id]?.runtimes ?? []
            stageWithDependencies(staged, name: package.name(for: l.tag), extraOffers: offers)
            return
        }
        if awaitingFavorite.remove(id) != nil, appsEditable, let cached = handheld.packages[id],
           fits(cached) == nil, let staged = staged(cached, favorite: true) {
            stageWithDependencies(staged, name: handheld.name(of: id), extraOffers: cached.runtimes ?? [])
        }
    }

    /// Why a cached package cannot go on this card; nil when it can.
    public func fits(_ cached: CachedHandheldPackage) -> String? {
        guard let checked = handheld.inspected[cached.sha256] else { return nil }
        let target = session?.target ?? .r36
        if !target.targets.contains(checked.manifest.target) {
            return l("Built for \(checked.manifest.target)", "为 \(checked.manifest.target) 构建", "\(checked.manifest.target) 向けです", "為 \(checked.manifest.target) 建置")
        }
        if !target.runs(target: checked.manifest.target, tier: checked.manifest.tier) {
            return l("Needs a full-tier device", "需要 full 档的设备", "full ティアの機器が必要です", "需要 full 檔的裝置")
        }
        return nil
    }

    /// Whether the card already holds a matching hosted asset pack for `appID` so we can ask `gizlet-card` / inbox to reuse it (0 B).
    nonisolated static func canReuseAssetOnCard(appID: String, asset: ManifestAsset, in contents: CardContents?) -> Bool {
        guard let contents, asset.download else { return false }
        if let pkg = contents.package(appID) {
            if let installed = pkg.installedAssets, !installed.contains(asset.name) {
                return false
            }
            if pkg.installedAssets == nil, let originAssets = contents.origin(for: appID)?.assets,
               !originAssets.contains(where: { $0.name == asset.name }) {
                return false
            }
            if let manifestAssets = pkg.manifest?.assets {
                return manifestAssets.contains(where: { $0.matchesHostedPack(asset) })
            }
        }
        if let originAssets = contents.origin(for: appID)?.assets {
            return originAssets.contains(where: { $0.matchesHostedPack(asset) })
        }
        return false
    }

    func staged(_ cached: CachedHandheldPackage, favorite: Bool,
                selectedOptional: Set<String>? = nil,
                onCard contents: CardContents? = nil) -> StagedPackage? {
        guard let url = cached.url, let checked = handheld.inspected[cached.sha256] else { return nil }
        let cardContents = contents ?? session?.contents
        let chosenOptional: Set<String>
        if let selectedOptional {
            chosenOptional = selectedOptional
        } else if favorite {
            chosenOptional = selectedOptionalAssets[cached.id] ?? []
        } else if let existingPkg = cardContents?.package(cached.id) {
            if let installed = existingPkg.installedAssets {
                chosenOptional = Set(installed)
            } else if let originAssets = cardContents?.origin(for: cached.id)?.assets {
                chosenOptional = Set(originAssets.map(\.name))
            } else {
                chosenOptional = []
            }
        } else {
            chosenOptional = []
        }
        var stagedAssets: [StagedAsset] = []
        var totalUnpacked = checked.unpackedBytes
        for asset in cached.hostedAssets where asset.required || chosenOptional.contains(asset.name) {
            let assetURL = handheld.cache.cachedAssetURL(for: asset)
            let reusable = Self.canReuseAssetOnCard(appID: cached.id, asset: asset.manifestAsset, in: cardContents)
            if assetURL == nil && !reusable { return nil }
            let inspectedAsset = handheld.inspectedAssets[asset.sha256]
            let assetUnpacked = inspectedAsset?.unpackedBytes ?? roundUpToBlock(asset.size)
            totalUnpacked += assetUnpacked
            stagedAssets.append(StagedAsset(name: asset.name, mount: asset.mount, file: asset.file, size: asset.size,
                                            sha256: asset.sha256, unpackedBytes: assetUnpacked,
                                            unpackedKnown: inspectedAsset != nil, source: assetURL,
                                            reuse: reusable, downloadURL: asset.url))
        }
        return StagedPackage(id: cached.id, version: cached.version, kind: cached.packageKind, file: url.lastPathComponent, size: cached.size,
                             sha256: cached.sha256, unpackedBytes: totalUnpacked, source: url, store: cached.store, favorite: favorite,
                             name: handheld.name(of: cached.id), capabilities: checked.manifest.capabilities,
                             runtimeDependencies: checked.manifest.runtimeDependencies, assets: stagedAssets)
    }

    /// Pending installs with no row of their own, listed by themselves with
    /// Undo: a local `.gzl`, or a change waiting on the card, for a package that is
    /// neither installed nor among the favorites listed.
    public var otherInstalls: [StagedPackage] {
        var rows = Set(session?.contents.packages.map(\.id) ?? [])
        if supportsInbox { rows.formUnion(favoritesToAdd) }
        return CardPlan.installsWithoutRow(orderedChanges, rows: rows)
    }

    /// The current profile's favorites that are not on the card.
    public var favoritesToAdd: [String] {
        let installed = Set(session?.contents.packages.map(\.id) ?? [])
        return app.settings.favorites.filter {
            !installed.contains($0) && handheld.packages[$0]?.packageKind != .runtime && hasHandheldVersion($0)
        }
    }

    /// Whether a favorite has or may have a handheld package.
    func hasHandheldVersion(_ id: String) -> Bool {
        if handheld.packages[id] != nil || handheld.downloading[id] != nil { return true }
        if handheld.unavailable.contains(id) { return handheld.records[id]?.needsFullTier ?? false }
        if let record = handheld.records[id] { return record.handheld != false || record.needsFullTier }
        return handheld.source(of: id) != nil
    }

    /// Installs a favorite from its downloaded package; a service is confirmed first.
    /// If a split favorite had a required or selected optional `.gzla` not yet cached, downloads the missing packs first.
    public func install(favorite id: String) {
        guard appsEditable, let cached = handheld.packages[id], fits(cached) == nil else { return }
        let chosenOptional = selectedOptionalAssets[id] ?? []
        if let staged = staged(cached, favorite: true, selectedOptional: chosenOptional) {
            stageWithDependencies(staged, name: handheld.name(of: id), extraOffers: cached.runtimes ?? [])
        } else if cached.hostedAssets.contains(where: { ($0.required || chosenOptional.contains($0.name)) && handheld.cache.cachedAssetURL(for: $0) == nil }) {
            awaitingFavorite.insert(id)
            handheld.start(id, repo: cached.repo, channel: cached.channel, includeOptionalAssets: chosenOptional)
        }
    }

    /// Adds the service the alert showed; dismissing it has already cleared `serviceRequest`.
    public func confirmService(_ request: ServiceRequest) {
        serviceRequest = nil
        if case .install(let pkg) = request.change {
            commitStaged(pkg, runtimes: request.runtimes)
        } else if let change = request.change {
            set(change)
        }
        if let id = request.favorite { checkedServices.insert(id) }
    }

    private func stageWithDependencies(_ staged: StagedPackage, name: String, extraOffers: [StoreRuntimePackage]) {
        guard let session else { return }
        let generation = sessionGeneration
        let plan = planRuntimeDependencies(for: staged.runtimeDependencies, extraOffers: extraOffers,
                                           target: session.target, contents: session.contents)
        if plan.missing.isEmpty {
            add(staged, name: name, runtimes: plan.ready)
            return
        }
        guard dependencyTasks[staged.id] == nil else { return }
        awaitingDependencies.insert(staged.id)
        dependencyTasks[staged.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.dependencyTasks[staged.id] = nil
                self.awaitingDependencies.remove(staged.id)
            }
            do {
                let runtimes = try await self.resolveRuntimeDependencies(
                    for: staged.runtimeDependencies, extraOffers: extraOffers,
                    target: session.target, contents: session.contents
                )
                guard self.sessionGeneration == generation, self.appsEditable else { return }
                self.add(staged, name: name, runtimes: runtimes)
            } catch is CancellationError {
            } catch {
                guard self.sessionGeneration == generation else { return }
                self.notice = Notice(
                    title: self.l("\(name) needs a shared runtime", "\(name) 需要共享运行时", "\(name) には共有ランタイムが必要です", "\(name) 需要共享執行時期"),
                    message: self.app.l.describe(error)
                )
            }
        }
    }

    /// Checks which required shared runtimes are already satisfied or ready in cache, and which must be fetched.
    private func planRuntimeDependencies(
        for specs: [String], extraOffers: [StoreRuntimePackage], target: CardTarget, contents: CardContents?
    ) -> (ready: [StagedPackage], missing: [(spec: String, offer: StoreRuntimePackage?)]) {
        let items = handheld.runtimeSpecsToResolve(specs: specs, offers: extraOffers)
        var ready: [StagedPackage] = []
        var missing: [(spec: String, offer: StoreRuntimePackage?)] = []
        var queue = items
        var visited = Set<String>()
        while !queue.isEmpty {
            let item = queue.removeFirst()
            let key = item.offer?.id ?? item.spec.lowercased()
            guard visited.insert(key).inserted else { continue }
            if isRuntimeSatisfied(spec: item.spec, offer: item.offer, contents: contents, queued: ready) {
                continue
            }
            if let cached = handheld.cachedRuntime(matching: item.offer?.id ?? item.spec, minimumVersion: item.offer?.version),
               fits(cached) == nil, let rtStaged = self.staged(cached, favorite: false) {
                if !isRuntimeSatisfied(spec: rtStaged.id, offer: item.offer, contents: contents, queued: ready) {
                    ready.append(rtStaged)
                    for subSpec in rtStaged.runtimeDependencies { queue.append((subSpec, nil)) }
                }
            } else {
                missing.append(item)
            }
        }
        return (ready, missing)
    }

    private func isRuntimeSatisfied(spec: String, offer: StoreRuntimePackage?, contents: CardContents?, queued: [StagedPackage]) -> Bool {
        let lower = spec.lowercased()
        let matchesIDOrRepo: (String, String?) -> Bool = { id, repo in
            id == spec || (offer != nil && id == offer?.id) || repo?.lowercased() == lower
        }
        if let contents {
            let uninstalling = Set(changes.compactMap { if case .uninstall(let id, _) = $0 { id } else { nil } })
            if let installed = contents.runtimePackages.first(where: {
                !uninstalling.contains($0.id) && matchesIDOrRepo($0.id, contents.origin(for: $0.id)?.repo)
            }) {
                if offer == nil || GizletVersion.compare(installed.version, offer!.version) >= 0 {
                    return true
                }
            }
        }
        for case .install(let pkg) in changes where pkg.kind == .runtime {
            if matchesIDOrRepo(pkg.id, pkg.store?.repo) && (offer == nil || GizletVersion.compare(pkg.version, offer!.version) >= 0) {
                return true
            }
        }
        return queued.contains {
            matchesIDOrRepo($0.id, $0.store?.repo) && (offer == nil || GizletVersion.compare($0.version, offer!.version) >= 0)
        }
    }

    private func resolveRuntimeDependencies(
        for specs: [String], extraOffers: [StoreRuntimePackage], target: CardTarget, contents: CardContents?
    ) async throws -> [StagedPackage] {
        let plan = planRuntimeDependencies(for: specs, extraOffers: extraOffers, target: target, contents: contents)
        var resolved = plan.ready
        var pending = plan.missing
        var visitedSpecs = Set<String>()
        while !pending.isEmpty {
            let item = pending.removeFirst()
            let visitKey = item.offer?.id ?? item.spec.lowercased()
            guard visitedSpecs.insert(visitKey).inserted else { continue }
            if isRuntimeSatisfied(spec: item.spec, offer: item.offer, contents: contents, queued: resolved) {
                continue
            }
            let cached = try await handheld.ensureRuntime(spec: item.spec, offer: item.offer, target: target, keepForCard: true)
            if let problem = fits(cached) { throw PackageError.unsupported(problem) }
            guard let rtStaged = self.staged(cached, favorite: false) else {
                throw HandheldCacheError.badOffer("runtime \(cached.id) failed package check")
            }
            guard !isRuntimeSatisfied(spec: rtStaged.id, offer: item.offer, contents: contents, queued: resolved) else {
                continue
            }
            resolved.append(rtStaged)
            var transitiveQueue = rtStaged.runtimeDependencies.map { ($0, StoreRuntimePackage?.none) }
            while !transitiveQueue.isEmpty {
                let (subSpec, subOffer) = transitiveQueue.removeFirst()
                let subKey = subSpec.lowercased()
                guard !isRuntimeSatisfied(spec: subSpec, offer: subOffer, contents: contents, queued: resolved) else { continue }
                if let subCached = handheld.cachedRuntime(matching: subSpec),
                   fits(subCached) == nil,
                   let subStaged = self.staged(subCached, favorite: false) {
                    if !isRuntimeSatisfied(spec: subStaged.id, offer: nil, contents: contents, queued: resolved) {
                        resolved.append(subStaged)
                        for nextSpec in subStaged.runtimeDependencies {
                            transitiveQueue.append((nextSpec, nil))
                        }
                    }
                } else if !visitedSpecs.contains(subKey) {
                    pending.append((subSpec, subOffer))
                }
            }
        }
        return resolved
    }

    /// "Open .gzl File…": checks the package (and any sibling `.gzla` asset packs for Schema 4)
    /// as the handheld will before it becomes a change.
    public func addPackage(_ url: URL) async {
        guard appsEditable, let session else { return }
        let target = session.target
        let contents = session.contents
        let generation = sessionGeneration
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let (package, stagedAssets, totalUnpacked) = try await Task.detached(priority: .userInitiated) { () -> (HandheldPackage, [StagedAsset], UInt64) in
                let package = try HandheldPackage.inspect(url, for: target)
                let manifest = package.manifest
                guard CardPlan.isInboxName(package.inboxName) else {
                    throw HandheldPackageProblem.invalid("the version \(manifest.version) has characters a card file name cannot hold")
                }
                var stagedAssets: [StagedAsset] = []
                var inspectedAssets: [String: HandheldAssetPack] = [:]
                var totalUnpacked = package.unpackedBytes
                if manifest.isSplit {
                    let folder = url.deletingLastPathComponent()
                    let fm = FileManager.default
                    for declared in manifest.hostedAssets {
                        guard let declaredSize = declared.size, let declaredSHA = declared.sha256 else { continue }
                        let fileName = assetPackFileName(id: manifest.id, name: declared.name)
                        guard CardPlan.isInboxName(fileName) else {
                            throw HandheldPackageProblem.invalid("asset file name \(fileName) is not a safe inbox name")
                        }
                        let sibling = folder.appendingPathComponent(fileName)
                        let reusable = Self.canReuseAssetOnCard(appID: manifest.id, asset: declared, in: contents)
                        if fm.fileExists(atPath: sibling.path) {
                            let pack = try HandheldAssetPack.inspect(sibling, expected: declared, appID: manifest.id)
                            inspectedAssets[declared.name] = pack
                            totalUnpacked += pack.unpackedBytes
                            stagedAssets.append(StagedAsset(name: declared.name, mount: declared.mount, file: fileName,
                                                            size: declaredSize, sha256: declaredSHA,
                                                            unpackedBytes: pack.unpackedBytes, source: sibling, reuse: reusable))
                        } else if reusable {
                            let estimate = roundUpToBlock(declaredSize)
                            totalUnpacked += estimate
                            stagedAssets.append(StagedAsset(name: declared.name, mount: declared.mount, file: fileName,
                                                            size: declaredSize, sha256: declaredSHA,
                                                            unpackedBytes: estimate, unpackedKnown: false, source: nil, reuse: true))
                        } else if declared.required {
                            throw HandheldPackageProblem.invalid("missing asset pack \(fileName)")
                        }
                    }
                    try HandheldAssetPack.validateSplitBundle(code: package, assets: inspectedAssets)
                }
                return (package, stagedAssets, totalUnpacked)
            }.value
            // Checked for this card: dropped if it was closed, or another opened, meanwhile.
            guard generation == sessionGeneration, appsEditable else { return }
            let manifest = package.manifest
            let staged = StagedPackage(id: manifest.id, version: manifest.version, kind: manifest.kind, file: package.inboxName, size: package.size,
                                       sha256: package.sha256, unpackedBytes: totalUnpacked, source: url, store: nil, favorite: false,
                                       name: manifest.name(for: l.tag), capabilities: manifest.capabilities,
                                       runtimeDependencies: manifest.runtimeDependencies, assets: stagedAssets)
            let runtimes = try await resolveRuntimeDependencies(for: manifest.runtimeDependencies, extraOffers: [],
                                                              target: target, contents: self.session?.contents)
            guard generation == sessionGeneration, appsEditable else { return }
            add(staged, name: manifest.name(for: l.tag), runtimes: runtimes)
        } catch {
            notice = Notice(title: l("\(url.lastPathComponent) cannot go on this card", "不能把 \(url.lastPathComponent) 装进这张卡", "\(url.lastPathComponent) はこのカードに入れられません", "不能把 \(url.lastPathComponent) 裝進這張卡"),
                            message: app.l.describe(error))
        }
    }

    // MARK: System

    /// The user-selected release/cache board used for system updates.
    public var systemBoard: OSBoard? { flash.cardBoard }

    /// The user-selected release/cache board used to update `disk`.
    public func systemBoard(for disk: DiskInfo? = nil) -> OSBoard? { flash.cardBoard }

    /// The downloaded image a system update writes, with its release.
    public func systemSource(for disk: DiskInfo? = nil) -> (image: PreparedImage, tag: String)? {
        guard let board = flash.cardBoard,
              let image = flash.installedImage(for: board),
              let tag = image.releaseTag,
              image.isGizletR36S else { return nil }
        return (image, tag)
    }

    /// The downloaded image a system update writes, with its release.
    public var systemSource: (image: PreparedImage, tag: String)? {
        systemSource(for: nil)
    }

    /// Resolves `eraseBoardSelection` against `catalog`, guaranteeing `.auto` is never sent
    /// to an image with `supportsAuto == false` and unknown DTBs fall back to `catalog.defaultSelection`.
    public func resolvedBoardSelection(for catalog: BoardCatalog?) -> BoardSelection? {
        guard let catalog else { return nil }
        switch eraseBoardSelection {
        case .auto:
            return catalog.supportsAuto ? .auto : catalog.defaultSelection
        case .dtb(let selected):
            let valid = catalog.boards.contains { $0.dtb.caseInsensitiveCompare(selected) == .orderedSame }
            return valid ? .dtb(selected.lowercased()) : catalog.defaultSelection
        }
    }

    /// Resolves `updateBoardSelection` against `catalog`: `nil` preserves the card's existing
    /// `dtbs/selection.txt` (or migrates legacy `force-*`) on same-SoC updates and uses the
    /// target image's default on cross-SoC updates.
    public func resolvedUpdateBoardSelection(for catalog: BoardCatalog?) -> BoardSelection? {
        guard let catalog, let updateBoardSelection else { return nil }
        switch updateBoardSelection {
        case .auto:
            return catalog.supportsAuto ? .auto : nil
        case .dtb(let selected):
            let valid = catalog.boards.contains { $0.dtb.caseInsensitiveCompare(selected) == .orderedSame }
            return valid ? .dtb(selected.lowercased()) : nil
        }
    }

    /// Returns the card's board and the selected target board when updating between two incompatible
    /// memory variants of the same SoC family (e.g. H700 LPDDR4 ↔ H700 LPDDR3); `nil` otherwise.
    public func memoryVariantMismatch(for disk: DiskInfo? = nil) -> (card: OSBoard, target: OSBoard)? {
        guard let activeDisk = disk ?? session?.disk ?? flash.selectedDisk,
              let cardBoard = detectedCardBoard(for: activeDisk)?.canonical,
              let targetBoard = systemBoard(for: activeDisk)?.canonical,
              cardBoard != targetBoard,
              cardBoard.dtbFamily == targetBoard.dtbFamily else {
            return nil
        }
        return (cardBoard, targetBoard)
    }

    /// The card's current Start board selection if it belongs to `catalog`'s DTB family and is valid
    /// in `catalog` (or a custom DTB on a same-DTB-family card when `allowCustom` is true).
    public func cardBoardSelection(for disk: DiskInfo?, in catalog: BoardCatalog, allowCustom: Bool = false) -> BoardSelection? {
        guard let disk, let config = boardConfigs[disk.identity], config.invalidToken == nil else { return nil }
        let cardFamily = detectedCardBoard(for: disk)?.dtbFamily
        let targetFamily: OSBoard? = {
            if let catalogBoard = catalog.detectedBoard { return catalogBoard.dtbFamily }
            if mode == .erase, case .file = flash.source { return nil }
            return flash.cardBoard?.dtbFamily
        }()
        if let cardFamily, let targetFamily, cardFamily != targetFamily {
            return nil
        }
        switch config.selection {
        case .auto:
            return catalog.supportsAuto ? .auto : nil
        case .dtb(let selected):
            if catalog.boards.contains(where: { $0.dtb.caseInsensitiveCompare(selected) == .orderedSame }) {
                return .dtb(selected.lowercased())
            }
            return (allowCustom && config.hasSelectionFile) ? .dtb(selected.lowercased()) : nil
        }
    }

    /// Label for the `nil` ("Keep card setting") option in the Update System Start board picker.
    /// Shows the card's actual Start board when updating the same SoC; otherwise shows the target image's default.
    public func keepCardBoardLabel(for catalog: BoardCatalog, _ l: Localizer) -> String {
        let activeDisk = session?.disk ?? flash.selectedDisk
        if let activeDisk, let cardSel = cardBoardSelection(for: activeDisk, in: catalog, allowCustom: true) {
            let name: String = switch cardSel {
            case .auto:
                l("Auto-detect", "自动识别", "自動判定", "自動偵測")
            case .dtb(let dtb):
                catalog.boards.first(where: { $0.dtb.caseInsensitiveCompare(dtb) == .orderedSame })?.name ?? dtb
            }
            return l("Keep card setting (\(name))",
                     "保留卡片当前设置（\(name)）",
                     "カードの現在の設定を保持（\(name)）",
                     "保留卡片目前設定（\(name)）")
        }
        let defaultName = defaultBoardDisplayName(for: catalog, l)
        return l("Keep card setting (default: \(defaultName))",
                 "保留卡片当前设置（默认：\(defaultName)）",
                 "カードの現在の設定を保持（既定：\(defaultName)）",
                 "保留卡片目前設定（預設：\(defaultName)）")
    }

    /// Display name for a catalog's default board selection (e.g. "Auto-detect" or "Anbernic RG35XX Plus").
    public func defaultBoardDisplayName(for catalog: BoardCatalog, _ l: Localizer) -> String {
        switch catalog.defaultSelection {
        case .auto:
            return l("Auto-detect", "自动识别", "自動判定", "自動偵測")
        case .dtb(let dtb):
            return catalog.boards.first(where: { $0.dtb.caseInsensitiveCompare(dtb) == .orderedSame })?.name ?? dtb
        }
    }

    /// Human-readable label for the selected Start board of the active image, or `nil` when the image has no catalog.
    public func selectedBoardDisplayName(_ l: Localizer) -> String? {
        guard let catalog = eraseBoardCatalog, let resolved = resolvedBoardSelection(for: catalog) else { return nil }
        switch resolved {
        case .auto:
            return l("Auto-detect", "自动识别", "自動判定", "自動偵測")
        case .dtb(let dtb):
            return catalog.boards.first(where: { $0.dtb.caseInsensitiveCompare(dtb) == .orderedSame })?.name ?? dtb
        }
    }

    /// Human-readable label for an explicit Update System Start board override, or `nil` when preserving the card's setting.
    public func selectedUpdateBoardDisplayName(_ l: Localizer) -> String? {
        guard let catalog = eraseBoardCatalog, let resolved = resolvedUpdateBoardSelection(for: catalog) else { return nil }
        switch resolved {
        case .auto:
            return l("Auto-detect", "自动识别", "自動判定", "自動偵測")
        case .dtb(let dtb):
            return catalog.boards.first(where: { $0.dtb.caseInsensitiveCompare(dtb) == .orderedSame })?.name ?? dtb
        }
    }

    /// The card's known system update channel, when an opened card recorded `system_channel` or a base version.
    public func cardSystemChannel(for disk: DiskInfo? = nil) -> OSReleaseChannel? {
        guard let session, disk == nil || session.identity == disk?.identity else { return nil }
        if let raw = session.contents.info?.systemChannel {
            return raw == "dev" ? .dev : .stable
        }
        if let base = session.contents.info?.base, let parsed = OSReleaseVersion(base) {
            return parsed.channel
        }
        return nil
    }

    /// The release channel the handheld will actually follow after writing the targeted system image.
    /// When the Dev track currently resolves to a Stable release tag (no `-dev.` suffix), the image
    /// and system bundle carry that Stable tag, so the handheld follows Stable unless switched in Settings.
    public func effectiveTargetChannel(for disk: DiskInfo? = nil) -> OSReleaseChannel {
        if let tag = systemSource(for: disk)?.tag, let parsed = OSReleaseVersion(tag) {
            return parsed.channel
        }
        return flash.selectedChannel
    }

    /// Returns `(from, to)` when updating an opened card will switch the handheld across Stable ↔ Dev tracks; `nil` otherwise.
    public func channelSwitch(for disk: DiskInfo? = nil) -> (from: OSReleaseChannel, to: OSReleaseChannel)? {
        let target = effectiveTargetChannel(for: disk)
        guard let current = cardSystemChannel(for: disk), current != target else { return nil }
        return (current, target)
    }

    /// The card's system release, when the handheld recorded it.
    public var cardSystem: String? { session?.contents.info?.base }

    /// Whether the downloaded image is newer than the card's system.
    public var systemUpdateAvailable: Bool { isNewer(systemSource?.tag) }

    /// The release the System row offers: the newest one while it downloads, else the downloaded image's.
    public var offeredSystem: String? {
        if case .downloading(let tag, _, _) = flash.cardImageStatus, !tag.isEmpty { return tag }
        return systemSource?.tag
    }

    /// Whether an opened card shows its System section: always shown when an image,
    /// release board, download status, or pending system change exists.
    public var showsSystemRow: Bool {
        guard session != nil else { return false }
        return !supportsInbox || change(for: CardChange.systemKey) != nil || offersSystemUpdate
            || flash.cardImageStatus != nil || !flash.eraseBoards.isEmpty
    }

    /// Whether the System row offers a system update (including cross-SoC / same-version updates).
    public var offersSystemUpdate: Bool { offeredSystem != nil }

    private func isNewer(_ tag: String?) -> Bool {
        guard let tag, let new = OSReleaseVersion(tag) else { return false }
        // An older system says no version; it is older than any image that takes changes.
        guard let base = cardSystem.flatMap(OSReleaseVersion.init) else { return !supportsInbox }
        return new > base
    }

    /// "Update System": a change that writes the image's boot and system areas
    /// and stages the same release's Runtime and Launcher in the inbox.
    /// Returns whether the change is there afterwards; when it cannot be added, a notice says why.
    @discardableResult
    public func toggleSystem() async -> Bool {
        if change(for: CardChange.systemKey) != nil {
            undo(CardChange.systemKey)
            app.log.record("Card: the system update change was undone.")
            return false
        }
        let board = systemBoard()
        if let refusal = SystemUpdateRefusal.check(busy: false, preparing: preparingSystem, diskProblem: nil, isGizletCard: true,
                                                   imageWork: flash.cardImageWork(for: board), hasImage: systemSource != nil, readOnly: readOnly) {
            refuse(refusal, disk: session?.disk.bsdName ?? "the card", board: board)
            return false
        }
        guard let source = systemSource else { return false }
        let generation = sessionGeneration
        let hadSession = session != nil
        let isFourPartitionCard = session?.isFourPartition == true
        preparingSystem = true
        defer {
            preparingSystem = false
            finishRun()
        }
        if isFourPartitionCard {
            let imageFeatures = await flash.features(of: source.image)
            guard sessionGeneration == generation, (!hadSession || session != nil) else { return false }
            if !imageFeatures.contains(BootInfo.storageV2) {
                app.log.record("Card: refused system update to \(source.tag): target image lacks storage-v2 for a 4-partition card.")
                notice = Notice(title: l("The system cannot be updated now", "现在还不能更新系统", "今はシステムを更新できません", "現在還不能更新系統"),
                                message: app.l.describe(FlashError.updateImageTooOldForFourPartition))
                return false
            }
        }
        app.log.record("Card: preparing the Gizlet OS \(source.tag) system update (Runtime and Launcher).")
        do {
            let bundle = try await flash.systemBundle(source.tag)
            let catalog = await flash.boardCatalog(of: source.image)
            guard sessionGeneration == generation, (!hadSession || session != nil) else { return false }
            systemImage = source.image
            systemBoardSelection = resolvedUpdateBoardSelection(for: catalog)
            set(.system(SystemStage(tag: source.tag, source: bundle.folder, bytes: bundle.bytes)))
            app.log.record("Card: the Gizlet OS \(source.tag) system update is ready (\(bundle.bytes) bytes, board=\(systemBoardSelection?.rawValue ?? "keep")).")
            return true
        } catch {
            guard sessionGeneration == generation, (!hadSession || session != nil) else { return false }
            app.log.record("Card: the Gizlet OS \(source.tag) system update could not be prepared", error: error)
            notice = Notice(title: l("The system update cannot be prepared", "系统更新还不能用", "システム更新を準備できません", "系統更新還不能用"),
                            message: l("\(source.tag)'s Runtime and Launcher are not on this Mac and could not be downloaded: \(app.l.describe(error))",
                                       "这台 Mac 上没有 \(source.tag) 的 Runtime 和 Launcher 更新包，也无法下载：\(app.l.describe(error))",
                                       "このMacに \(source.tag) の Runtime と Launcher がなく、ダウンロードもできません：\(app.l.describe(error))",
                                       "這台 Mac 上沒有 \(source.tag) 的 Runtime 和 Launcher 更新包，也無法下載：\(app.l.describe(error))"))
            return false
        }
    }

    // MARK: Space

    /// Breakdown of package bytes vs missing shared runtime bytes to be written to a card.
    public struct WriteSizeBreakdown: Equatable, Sendable {
        public var appBytes: UInt64
        public var runtimeBytes: UInt64
        public var runtimeCount: Int
        public var unknownRuntimeCount: Int

        public init(appBytes: UInt64, runtimeBytes: UInt64 = 0, runtimeCount: Int = 0, unknownRuntimeCount: Int = 0) {
            self.appBytes = appBytes
            self.runtimeBytes = runtimeBytes
            self.runtimeCount = runtimeCount
            self.unknownRuntimeCount = unknownRuntimeCount
        }

        public var totalBytes: UInt64 { appBytes + runtimeBytes }
    }

    /// Computes app size plus any shared runtimes missing from `contents` (pass `nil` for a new card).
    public func writeSizeBreakdown(forFavorite id: String, onCard contents: CardContents?) -> WriteSizeBreakdown? {
        guard let cached = handheld.packages[id] else { return nil }
        let specs = handheld.inspected[cached.sha256]?.manifest.runtimeDependencies ?? []
        let plan = planRuntimeDependencies(for: specs, extraOffers: cached.runtimes ?? [],
                                           target: session?.target ?? .r36, contents: contents)
        var runtimeBytes: UInt64 = 0
        var runtimeCount = 0
        var unknownRuntimeCount = 0
        for rt in plan.ready {
            runtimeBytes += rt.size
            runtimeCount += 1
        }
        for missing in plan.missing {
            runtimeCount += 1
            if let size = missing.offer?.size {
                runtimeBytes += size
            } else {
                unknownRuntimeCount += 1
            }
        }
        let chosenOptional = selectedOptionalAssets[id] ?? []
        let activeAssets = cached.hostedAssets.filter { $0.required || chosenOptional.contains($0.name) }
        let reusableAssetBytes = activeAssets.filter {
            Self.canReuseAssetOnCard(appID: cached.id, asset: $0.manifestAsset, in: contents)
        }.reduce(UInt64(0)) { $0 + $1.size }
        let selectedTotal = cached.totalSize(includingOptional: chosenOptional)
        let appBytes = selectedTotal > reusableAssetBytes ? selectedTotal - reusableAssetBytes : cached.size
        return WriteSizeBreakdown(appBytes: appBytes, runtimeBytes: runtimeBytes,
                                  runtimeCount: runtimeCount, unknownRuntimeCount: unknownRuntimeCount)
    }

    /// Breakdown of currently staged installs on the opened card (apps/services vs missing runtimes).
    public var stagedWriteSizeBreakdown: WriteSizeBreakdown {
        var appBytes: UInt64 = 0
        var runtimeBytes: UInt64 = 0
        var runtimeCount = 0
        for change in changes {
            switch change {
            case .install(let pkg):
                if pkg.kind == .runtime {
                    runtimeBytes += pkg.size
                    runtimeCount += 1
                } else {
                    appBytes += pkg.totalTransferSize
                }
            case .assetAdd(_, let asset):
                appBytes += asset.size
            default:
                break
            }
        }
        return WriteSizeBreakdown(appBytes: appBytes, runtimeBytes: runtimeBytes, runtimeCount: runtimeCount)
    }

    /// Breakdown for a new TF card: chosen favorites plus deduplicated required runtimes.
    public var eraseWriteSizeBreakdown: WriteSizeBreakdown {
        let chosen = eraseCandidates.filter(isChosenForErase)
        var appBytes: UInt64 = 0
        var runtimeBytes: UInt64 = 0
        var seenRuntimes = Set<String>()
        var runtimeCount = 0
        var unknownRuntimeCount = 0
        for id in chosen {
            guard let cached = handheld.packages[id] else { continue }
            appBytes += cached.totalSize(includingOptional: selectedOptionalAssets[id] ?? [])
            let specs = handheld.inspected[cached.sha256]?.manifest.runtimeDependencies ?? []
            let plan = planRuntimeDependencies(for: specs, extraOffers: cached.runtimes ?? [],
                                               target: .r36, contents: nil)
            for rt in plan.ready where seenRuntimes.insert(rt.id).inserted {
                runtimeBytes += rt.size
                runtimeCount += 1
            }
            for missing in plan.missing {
                let key = missing.offer?.id ?? missing.spec.lowercased()
                guard seenRuntimes.insert(key).inserted else { continue }
                runtimeCount += 1
                if let size = missing.offer?.size {
                    runtimeBytes += size
                } else {
                    unknownRuntimeCount += 1
                }
            }
        }
        return WriteSizeBreakdown(appBytes: appBytes, runtimeBytes: runtimeBytes,
                                  runtimeCount: runtimeCount, unknownRuntimeCount: unknownRuntimeCount)
    }

    public var space: CardSpace? {
        guard let session else { return nil }
        let ordered = orderedChanges
        // Inbox files the write's first stage deletes count as freed, and only when it stages.
        let direct = appsDirect
        let freed = CardWrite.make(ordered, onCard: onCard, cardPlan: session.contents.plan, appsDirect: direct).freedByFirstStage(session.contents.inbox)
        return CardSpace.estimate(free: session.contents.freeBytes, changes: ordered, inbox: session.contents.inbox,
                                  installed: session.contents.installedBytes, freed: freed, appsDirect: direct)
    }

    public var canWrite: Bool {
        // App changes an earlier write left on the card are done by a write with no edits too.
        guard let session, isModified || !inboxApps.isEmpty, !isBusy, space?.fits == true else { return false }
        // A plan from a newer Launcher is never replaced, not even by a system update.
        guard !session.contents.planUnreadable else { return false }
        if appsEditable { return true }
        // An older system: only its update may be written, and then apps can be changed.
        return readOnly == nil && changes.allSatisfy { if case .system(let stage) = $0 { stage.source != nil } else { false } }
    }

    struct Counts {
        var uninstall = 0, install = 0, update = 0, assetAdd = 0, assetRemove = 0, system = false
        var packages: Int { install + update }
    }

    var counts: Counts {
        var counts = Counts()
        for change in changes {
            switch change {
            case .uninstall: counts.uninstall += 1
            case .install(let package):
                if session?.contents.package(package.id) != nil { counts.update += 1 } else { counts.install += 1 }
            case .assetAdd: counts.assetAdd += 1
            case .assetRemove: counts.assetRemove += 1
            case .system: counts.system = true
            }
        }
        return counts
    }

    /// "Changes: uninstall 1 · install 2 · update 1 · update system".
    public var changeSummary: String {
        let counts = counts
        guard !changes.isEmpty else { return l("No changes yet", "还没有更改", "まだ変更はありません", "還沒有更改") }
        var parts: [String] = []
        if counts.uninstall > 0 { parts.append(l("uninstall \(counts.uninstall)", "卸载 \(counts.uninstall)", "アンインストール \(counts.uninstall)", "解除安裝 \(counts.uninstall)")) }
        if counts.install > 0 { parts.append(l("install \(counts.install)", "安装 \(counts.install)", "インストール \(counts.install)", "安裝 \(counts.install)")) }
        if counts.update > 0 { parts.append(l("update \(counts.update)", "更新 \(counts.update)", "アップデート \(counts.update)", "更新 \(counts.update)")) }
        if counts.assetAdd > 0 { parts.append(l("add \(counts.assetAdd) DLC", "添加 \(counts.assetAdd) 个扩展包", "DLC \(counts.assetAdd) 件を追加", "新增 \(counts.assetAdd) 個擴充包")) }
        if counts.assetRemove > 0 { parts.append(l("remove \(counts.assetRemove) DLC", "移除 \(counts.assetRemove) 个扩展包", "DLC \(counts.assetRemove) 件を削除", "移除 \(counts.assetRemove) 個擴充包")) }
        if counts.system { parts.append(l("update system", "更新系统", "システムを更新", "更新系統")) }
        return l("Changes: ", "更改：", "変更：", "更改：") + parts.joined(separator: " · ")
    }

    // MARK: Writing changes

    var fromLine: String { "Gizlet for macOS \(app.updateModel.currentVersion)" }

    /// "Write Changes" (contract §6): a new system first; then check the data
    /// partition, write the services and the system update with the plan into
    /// the inbox, uninstall apps and install them one at a time, check again
    /// and eject. A failure of one app stops the rest: each finished app stays
    /// installed. Whatever fails, the page keeps every change not made to write
    /// again (`keepWhatWasNotDone`). An older card whose system was just
    /// updated stays open so its apps can be changed.
    @discardableResult
    public func writeChanges() async -> WriteOutcome {
        guard canWrite, let session, let client else { return .notStarted }
        let ordered = orderedChanges
        let write = CardWrite.make(ordered, onCard: onCard, cardPlan: session.contents.plan, appsDirect: appsDirect)
        // Before the apps: the services, the system and the carried app changes, unless the plan is that already.
        let firstStage = Result { try write.firstStage(id: InboxPlan.newID(), from: fromLine, created: Date()) }
        let stagesFirst: Bool = if case .success(nil) = firstStage { false } else { true }
        let newSystem = ordered.contains { if case .system(let stage) = $0 { stage.source != nil } else { false } }
        let stayOpen = !supportsInbox
        var steps: [String] = []
        if newSystem { steps.append(l("Update the boot and system areas", "更新启动和系统区域", "起動領域とシステム領域を更新", "更新啟動和系統區域")) }
        let checkStep = steps.count
        steps.append(l("Check the data partition", "检查数据分区", "データパーティションを確認", "檢查資料分割區"))
        let stageStep = steps.count
        if stagesFirst { steps.append(stageTitle(write.inbox)) }
        let uninstallStep = steps.count
        if !write.uninstalls.isEmpty {
            let count = write.uninstalls.count
            steps.append(l(count == 1 ? "Uninstall 1 app" : "Uninstall \(count) apps", "卸载 \(count) 个应用", "アプリ \(count) 個をアンインストール", "解除安裝 \(count) 個應用"))
        }
        let installStep = steps.count
        steps += write.installs.map(installTitle)
        let assetRemoveStep = steps.count
        if !write.assetRemoves.isEmpty {
            let count = write.assetRemoves.count
            steps.append(l(count == 1 ? "Remove 1 expansion pack" : "Remove \(count) expansion packs",
                           "移除 \(count) 个扩展包", "拡張パック \(count) 件を削除", "移除 \(count) 個擴充包"))
        }
        let assetAddStep = steps.count
        steps += write.assetAdds.map { item in
            let appName = session.contents.package(item.appID)?.name(for: l.tag) ?? handheld.name(of: item.appID)
            return l("Add \(item.asset.name) to \(appName)", "为\(appName)添加扩展包 \(item.asset.name)",
                     "\(appName) に \(item.asset.name) を追加", "為\(appName)新增擴充包 \(item.asset.name)")
        }
        let checkAgainStep = steps.count
        steps.append(l("Check again", "再检查一遍", "もう一度確認", "再檢查一遍"))
        if !stayOpen { steps.append(l("Eject", "推出", "取り出す", "推出")) }
        let name = session.disk.displayName
        let stop = beginRun()
        phase = .running(Run(title: l("Writing to “\(name)”", "正在写入「\(name)」", "「\(name)」に書き込み中", "正在寫入「\(name)」"), steps: steps, current: 0, fraction: nil, stoppable: true))
        app.log.record("Card: writing \(ordered.count) changes to \(session.disk.bsdName): \(write.inbox.count) for the handheld\(stagesFirst ? "" : " (the inbox stays as it is)"), \(write.carried.count) app changes from the card's plan, \(write.uninstalls.count) apps to uninstall, \(write.installs.count) to install.")
        var apps = appResults(write)
        // Set once staging may have changed the inbox: a failure after it re-reads the card.
        var stageStarted = false
        // Set once an app is being changed: a failure after it re-reads the card, and writes the plan again if it must.
        var appsStarted = false
        // The plan on the card, and the carried app changes made: what the last stage, or a re-stage after a stop, starts from.
        var currentPlan = session.contents.plan?.changes
        var made = Set<String>()
        var lastStageTried = false
        do {
            try await Task.detached(priority: .userInitiated) { try CardPlan.checkSources(ordered) }.value
            // The system update goes on the card whole and as signed, or not at all.
            for case .system(let system) in ordered where system.source != nil {
                do {
                    try await flash.verifyBundle(system.tag)
                } catch {
                    undo(CardChange.systemKey)
                    throw error
                }
            }
            if newSystem {
                guard let image = systemImage else { throw FlashError.image("The system image is not ready") }
                try await flash.checkUnchanged(image)
                try stop.checkpoint()
                let preserved = try await writeImage(image, keepData: true, boardSelection: systemBoardSelection, step: 0, verifyStep: nil)
                if !preserved.isEmpty {
                    pendingPreservedBootFiles = preserved
                    app.log.record("Card: backed up \(preserved.map(\.name).joined(separator: ", ")) from \(session.disk.bsdName)s1 (GIZLETBOOT) before updating system areas.")
                }
                let fd = descriptor
                if fd >= 0 {
                    let capacity = session.disk.size
                    let updatedLayout = (try? await Task.detached { try CardLayout.read(capacity: capacity) { try readBytes(fd, at: $0, count: $1) } }.value) ?? session.layout
                    self.session?.layout = updatedLayout
                    let boot = try await Task.detached { try BootInfo.read(layout: updatedLayout) { try readBytes(fd, at: $0, count: $1) } }.value
                    self.session?.boot.features = boot.features
                    // A preview read before the write would make the card look older when it is opened again.
                    previews[session.identity] = self.session?.boot
                    app.log.record("Card: system areas written; features \(boot.features.sorted().joined(separator: ",")).")
                    guard boot.supportsInbox else { throw CardPageError.imageWithoutInbox }
                } else {
                    guard session.boot.supportsInbox else { throw CardPageError.imageWithoutInbox }
                }
            }
            advance(to: checkStep)
            try await requireCheck()
            if let stage = try firstStage.get() {
                if stage.plan?.schema == InboxPlan.assetSlotsSchema && !supportsInboxV3 {
                    throw CardPageError.inboxUpgradeRequiredV3
                }
                if stage.plan?.schema == InboxPlan.splitSchema && !supportsInboxV2 {
                    throw CardPageError.inboxUpgradeRequired
                }
                advance(to: stageStep)
                try stop.checkpoint()
                helperWriting = true
                stageStarted = true
                let result: CardStageResult
                do {
                    result = try await client.stage(plan: stage.plan, files: stage.files, dirs: stage.dirs) { progress in
                        Task { @MainActor [weak self] in self?.setFraction(progress.fraction) }
                    }
                } catch {
                    helperWriting = false
                    throw error
                }
                helperWriting = false
                currentPlan = stage.plan?.changes
                app.log.record("Card: staged plan \(stage.plan?.id ?? "none"): \(stage.files.filter { $0.src == nil }.count + stage.dirs.filter { $0.src == nil }.count) entries kept, \(result.written) bytes copied, verified \(result.verified).")
            }
            if !write.uninstalls.isEmpty { advance(to: uninstallStep) }
            for (index, id) in write.uninstalls.enumerated() {
                try stop.checkpoint()
                appsStarted = true
                let uninstallKind = ordered.lazy.compactMap {
                    if case .uninstall(let uid, let kind) = $0, uid == id { return kind }
                    return nil
                }.first
                do {
                    let result = try await client.uninstall(id, kind: uninstallKind)
                    let removed = result.removed
                    apps[index].status = .done
                    made.insert(id)
                    let gcSuffix = (result.gcRuntimes.flatMap { $0.isEmpty ? nil : " (removed unused runtimes: \($0.joined(separator: ", ")))" }) ?? ""
                    app.log.record("Card: uninstalled \(id)\(removed ? "" : " (it was not installed)")\(gcSuffix).")
                } catch {
                    apps[index].status = .failed(app.l.describe(error))
                    app.log.record("Card: uninstalling \(id) failed", error: error)
                    throw error
                }
            }
            for (offset, package) in write.installs.enumerated() {
                let index = write.uninstalls.count + offset
                advance(to: installStep + offset)
                try stop.checkpoint()
                appsStarted = true
                do {
                    let result = try await installPackageWithReuseFallback(package, using: client) { progress in
                        Task { @MainActor [weak self] in self?.setFraction(progress.fraction) }
                    }
                    apps[index].status = .done
                    made.insert(package.id)
                    apps[index].version = result.version
                    if case .update(let from) = apps[index].action { apps[index].action = .update(from: result.replaced ?? from) }
                    // A card with no profile yet gets its apps here only when its system takes their stars (`appsDirect`).
                    apps[index].starred = result.starred
                    app.log.record("Card: installed \(result.id) \(result.version)\(result.replaced.map { " over \($0)" } ?? "") from \(package.source == nil ? "the inbox" : "this Mac"): \(result.files) files, \(result.bytes) bytes\(result.starred ? ", starred" : "").")
                } catch {
                    apps[index].status = .failed(app.l.describe(error))
                    app.log.record("Card: installing \(package.id) \(package.version) failed", error: error)
                    throw error
                }
            }
            if !write.assetRemoves.isEmpty { advance(to: assetRemoveStep) }
            for (offset, item) in write.assetRemoves.enumerated() {
                let index = write.uninstalls.count + write.installs.count + offset
                try stop.checkpoint()
                appsStarted = true
                do {
                    let result = try await client.assetRemove(app: item.appID, name: item.name)
                    apps[index].status = .done
                    made.insert(CardChange.assetKey(appID: item.appID, name: item.name))
                    app.log.record("Card: removed asset \(item.name) from \(item.appID) (removed: \(result.removed), \(result.files) files, \(result.bytes) bytes).")
                } catch {
                    apps[index].status = .failed(app.l.describe(error))
                    app.log.record("Card: removing asset \(item.name) from \(item.appID) failed", error: error)
                    throw error
                }
            }
            for (offset, item) in write.assetAdds.enumerated() {
                let index = write.uninstalls.count + write.installs.count + write.assetRemoves.count + offset
                advance(to: assetAddStep + offset)
                try stop.checkpoint()
                appsStarted = true
                let source: CardInstallAsset.Source = item.asset.source.map { .host($0) } ?? .inbox(item.asset.file)
                let req = CardAssetAddRequest(app: item.appID, name: item.asset.name, mount: item.asset.mount,
                                              size: item.asset.size, sha256: item.asset.sha256, source: source)
                do {
                    let result = try await client.assetAdd(req) { progress in
                        Task { @MainActor [weak self] in self?.setFraction(progress.fraction) }
                    }
                    apps[index].status = .done
                    made.insert(CardChange.assetKey(appID: item.appID, name: item.asset.name))
                    app.log.record("Card: added asset \(result.name) to \(result.id): \(result.files) files, \(result.bytes) bytes.")
                } catch {
                    apps[index].status = .failed(app.l.describe(error))
                    app.log.record("Card: adding asset \(item.asset.name) to \(item.appID) failed", error: error)
                    throw error
                }
            }
            // Every carried app change is made: they leave the plan, with their packages.
            lastStageTried = true
            if let last = try write.lastStage(made: made, current: currentPlan, id: InboxPlan.newID(), from: fromLine, created: Date()) {
                _ = try await client.stage(plan: last.plan, files: last.files, dirs: last.dirs)
                currentPlan = last.plan?.changes
                app.log.record("Card: \(write.carried.count) app changes from the card's plan are made and left it (plan \(last.plan?.id ?? "none")).")
            }
            advance(to: checkAgainStep)
            let check = try await client.check()
            record(check, after: "writing")
            guard check.ok else { throw CardPageError.checkFailed(check.problems) }
            // The page shows what the card holds now: the apps installed, what waits for the handheld.
            self.session?.contents = try await client.info()
            loadPending()
            if stayOpen && !pendingPreservedBootFiles.isEmpty {
                // Close and restore backed-up GIZLETBOOT files immediately instead of keeping them only in memory.
                let ejectFailure = try await endSession(eject: true)
                showDone(Done(title: l("“\(name)” is updated", "「\(name)」已更新", "「\(name)」を更新しました", "「\(name)」已更新"),
                              detail: l("Your data and boot configuration files were kept, and the card is safe to remove.",
                                        "数据和启动配置文件已保留，可以安全取出。",
                                        "データと起動設定ファイルは保持されています。カードを取り出せます。",
                                        "資料和啟動設定檔已保留，可以安全取出。")),
                         target: session.identity, ejectFailure: ejectFailure)
                finishRun()
                return .written
            }
            if stayOpen {
                phase = .idle
                finishRun()
                return .stayedOpen
            }
            advance(to: checkAgainStep + 1)
            // Written and checked: an eject that fails now is a warning, not a failed write.
            let ejectFailure = try await endSession(eject: true)
            showDone(Done(title: l("The changes are written to “\(name)” and checked", "更改已写入「\(name)」，并检查过", "変更を「\(name)」に書き込み、確認しました", "更改已寫入「\(name)」，並檢查過"),
                          detail: doneDetail(write.inbox), apps: apps), target: session.identity, ejectFailure: ejectFailure)
            finishRun()
            return .written
        } catch {
            // The page is still busy here: nothing else starts before the card is read back.
            // What the user chose, as the page had it when the write stopped.
            let page = changes
            if appsStarted, !helperStopped, !lastStageTried, self.session != nil {
                // Stopped part-way: the carried app changes made leave the plan, the rest stay for the handheld.
                await restageAfterStop(write, made: made, current: currentPlan)
            }
            // Before any stage nothing on the card changed, and the page is as it was.
            if stageStarted || appsStarted, !helperStopped, self.session != nil {
                await keepWhatWasNotDone(page, made: made)
            }
            var closedForBootRestore = false
            if !pendingPreservedBootFiles.isEmpty, self.session != nil {
                closedForBootRestore = true
                do {
                    _ = try await endSession(eject: false)
                } catch let restoreError {
                    failRun(restoreError, apps: appsStarted ? apps : nil, keptOnPage: false)
                    finishRun()
                    return .failed
                }
            }
            failRun(error, apps: appsStarted ? apps : nil, keptOnPage: !closedForBootRestore,
                    closedForBootRestore: closedForBootRestore && (stageStarted || appsStarted))
        }
        finishRun()
        return .failed
    }

    /// What `install` is asked for a package: from this Mac, or from the inbox an earlier write left it in.
    /// Companion assets marked `reuse` send `reuse: true` with 0 B host transfer; on `reuse_invalid`,
    /// `installPackageWithReuseFallback` fetches the missing `.gzla` and retries with `src`.
    func installRequest(_ package: StagedPackage) -> CardInstallRequest {
        let installAssets = package.assets.map { asset -> CardInstallAsset in
            if asset.reuse {
                return CardInstallAsset(name: asset.name, mount: asset.mount, size: asset.size, sha256: asset.sha256,
                                        source: nil, reuse: true)
            }
            return CardInstallAsset(name: asset.name, mount: asset.mount, size: asset.size, sha256: asset.sha256,
                                    source: asset.source.map { .host($0) } ?? .inbox(asset.file), reuse: false)
        }
        return CardInstallRequest(source: package.source.map { .host($0) } ?? .inbox(package.file), size: package.size, sha256: package.sha256,
                                  id: package.id, origin: package.store, favorite: package.favorite, assets: installAssets)
    }

    /// Runs `client.install` for `package`; if `gizlet-card` reports `reuse_invalid`, ensures every
    /// reused `.gzla` is present on this Mac (downloading from Store if needed) and retries once with `src`.
    private func installPackageWithReuseFallback(_ package: StagedPackage, using client: CardToolClient,
                                                 progress: @escaping @Sendable (CardProgress) -> Void) async throws -> CardInstallResult {
        do {
            return try await client.install(installRequest(package), progress: progress)
        } catch let error as CardToolError where error.code == "reuse_invalid" && package.assets.contains(where: \.reuse) {
            app.log.record("Card: on-card asset reuse for \(package.id) failed verification (\(error.message)); falling back to full .gzla transfer.")
            var fallback = package
            for index in fallback.assets.indices where fallback.assets[index].reuse {
                let asset = fallback.assets[index]
                let localURL = try await handheld.ensureAsset(asset, appID: package.id)
                fallback.assets[index].source = localURL
                fallback.assets[index].reuse = false
            }
            return try await client.install(installRequest(fallback), progress: progress)
        }
    }

    /// The apps a write changes, none done yet: uninstalls, installs, asset removes, asset adds, as `write` lists them.
    private func appResults(_ write: CardWrite) -> [AppResult] {
        let contents = session?.contents
        let uninstalls = write.uninstalls.map { id in
            AppResult(id: id, name: contents?.package(id)?.name(for: l.tag) ?? handheld.name(of: id), action: .uninstall,
                      version: contents?.package(id)?.version, status: .notDone)
        }
        let installs = write.installs.map { package in
            let old = contents?.package(package.id)
            return AppResult(id: package.id, name: appName(package), action: old.map { .update(from: $0.version) } ?? .install,
                             version: package.version, status: .notDone)
        }
        let assetRemoves = write.assetRemoves.map { item in
            let appName = contents?.package(item.appID)?.name(for: l.tag) ?? handheld.name(of: item.appID)
            return AppResult(id: CardChange.assetKey(appID: item.appID, name: item.name),
                             name: "\(appName) · \(item.name)", action: .assetRemove(item.name), status: .notDone)
        }
        let assetAdds = write.assetAdds.map { item in
            let appName = contents?.package(item.appID)?.name(for: l.tag) ?? handheld.name(of: item.appID)
            return AppResult(id: CardChange.assetKey(appID: item.appID, name: item.asset.name),
                             name: "\(appName) · \(item.asset.name)", action: .assetAdd(item.asset.name), status: .notDone)
        }
        return uninstalls + installs + assetRemoves + assetAdds
    }

    private func appName(_ package: StagedPackage) -> String {
        session?.contents.package(package.id)?.name(for: l.tag) ?? package.name ?? handheld.name(of: package.id)
    }

    /// The step of an app's install: "Install SuperTux", "Update Browser to 0.3.8".
    private func installTitle(_ package: StagedPackage) -> String {
        let name = appName(package)
        if session?.contents.package(package.id) != nil {
            return l("Update \(name) to \(package.version)", "把\(name)更新到 \(package.version)", "\(name) を \(package.version) に更新", "把\(name)更新到 \(package.version)")
        }
        return l("Install \(name)", "安装\(name)", "\(name) をインストール", "安裝\(name)")
    }

    /// The step that writes the inbox: the services and system update for the
    /// handheld, or, with none, the plan the earlier write's app changes leave.
    private func stageTitle(_ inbox: [CardChange]) -> String {
        guard !inbox.isEmpty else {
            return l("Update the handheld's list of changes", "更新交给掌机的更改清单", "携帯機に渡す変更リストを更新", "更新交給掌機的更改清單")
        }
        let count = inbox.count
        return l(count == 1 ? "Write 1 change for the handheld's next start" : "Write \(count) changes for the handheld's next start", "写入 \(count) 项更改，等掌机下次开机执行", "携帯機の次回起動で実行する変更 \(count) 件を書き込む", "寫入 \(count) 項更改，等掌機下次開機執行")
    }

    /// After a write stopped among its apps: writes the plan again without the
    /// carried app changes it made, so the ones not made stay in it, for the
    /// handheld or the next write, with their packages.
    private func restageAfterStop(_ write: CardWrite, made: Set<String>, current: [PlanChange]?) async {
        guard let client else { return }
        do {
            guard let plan = try write.lastStage(made: made, current: current, id: InboxPlan.newID(), from: fromLine, created: Date()) else { return }
            _ = try await client.stage(plan: plan.plan, files: plan.files, dirs: plan.dirs)
            let kept = write.carried.filter { !made.contains($0.key) }.map(\.key)
            app.log.record("Card: the write stopped part-way; the plan keeps the app changes not made: \(kept.isEmpty ? "none" : kept.joined(separator: ", ")).")
        } catch {
            // The plan still names every carried change: the handheld makes again any already made, at the same version.
            app.log.record("Card: the plan could not be written again after the write stopped; it keeps every app change it had", error: error)
        }
    }

    /// After a write failed once it may have changed the card (at its first
    /// stage, among its apps, or after them; contract §6 amendment): reads what
    /// the card holds now, and keeps on the page every change of `page`, the
    /// page as it was, but the app changes `made`. So nothing the user chose
    /// disappears, nothing undone comes back, and Write Changes tries the rest
    /// again. A change the card's plan now holds as the page had it shows as on
    /// the card; one whose package was only in the inbox is kept while that
    /// package is still there. If the card cannot be read, it is read-only
    /// until it is opened again.
    private func keepWhatWasNotDone(_ page: [CardChange], made: Set<String>) async {
        guard let client else { return }
        do {
            let contents = try await client.info()
            guard session != nil else { return }
            session?.contents = contents
            loadPending()
            let present = Dictionary(contents.inbox.map { ($0.name, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            let chosen = page.filter { !made.contains($0.key) }
            // First what the card's plan holds as the page had it, in the plan's order, as an opened card lists it; then the rest in the page's.
            var kept = onCard.filter { written in chosen.contains { $0.key == written.key && $0.planChange == written.planChange } }
            var gone: [CardChange] = []
            for change in chosen where !kept.contains(where: { $0.key == change.key }) {
                switch change {
                case .install(let package) where (package.source == nil && present[package.file] != package.size)
                    || package.assets.contains(where: { !$0.reuse && $0.source == nil && present[$0.file] != $0.size }):
                    gone.append(change)
                case .assetAdd(_, let asset) where asset.source == nil && present[asset.file] != asset.size:
                    gone.append(change)
                case .system(let system) where system.source == nil && present[system.directory] == nil:
                    gone.append(change)
                default:
                    kept.append(change)
                }
            }
            changes = kept
            func names(_ list: [CardChange]) -> String {
                list.isEmpty ? "none" : list.map { $0.key == CardChange.systemKey ? "the system update" : $0.key }.joined(separator: ", ")
            }
            app.log.record("Card: the write failed; done on the card: \(made.isEmpty ? "none" : made.sorted().joined(separator: ", ")); kept on the page to write again: \(names(kept))\(gone.isEmpty ? "" : "; dropped, as their packages are no longer in the inbox: \(names(gone))") (plan \(contents.plan?.id ?? "none")).")
        } catch {
            session?.health.markStateUnknown()
            app.log.record("Card: the card could not be read back after a failed write; it is read-only until it is opened again", error: error)
        }
    }

    /// After a write, what the handheld still does at its next start, from the
    /// changes in the inbox: "it installs 1 service and last updates the system".
    /// With apps among them, on a card whose apps go through the inbox, the
    /// counts name no kind: "it uninstalls 1, then installs and updates 2".
    private func doneDetail(_ inbox: [CardChange]) -> String {
        var uninstalls = 0, installs = 0, assetChanges = 0, system = false
        for change in inbox {
            switch change {
            case .uninstall: uninstalls += 1
            case .install: installs += 1
            case .assetAdd, .assetRemove: assetChanges += 1
            case .system: system = true
            }
        }
        let services = !inbox.contains { $0.isApp || $0.isRuntime }
        var bits: [String] = []
        if uninstalls > 0 {
            bits.append(services
                ? l(uninstalls == 1 ? "uninstalls 1 service" : "uninstalls \(uninstalls) services", "先卸载 \(uninstalls) 个服务", "サービス \(uninstalls) 個をアンインストールし", "先解除安裝 \(uninstalls) 個服務")
                : l("uninstalls \(uninstalls)", "先卸载 \(uninstalls) 个", "\(uninstalls) 個をアンインストールし", "先解除安裝 \(uninstalls) 個"))
        }
        if installs > 0 {
            if services {
                let named = installs == 1 ? "1 service" : "\(installs) services"
                bits.append(bits.isEmpty ? l("installs and updates \(named)", "安装和更新 \(installs) 个服务", "サービス \(installs) 個をインストール・更新し", "安裝和更新 \(installs) 個服務")
                                         : l("then installs and updates \(named)", "再安装和更新 \(installs) 个服务", "次にサービス \(installs) 個をインストール・更新し", "再安裝和更新 \(installs) 個服務"))
            } else {
                bits.append(bits.isEmpty ? l("installs and updates \(installs)", "安装和更新 \(installs) 个", "\(installs) 個をインストール・更新し", "安裝和更新 \(installs) 個")
                                         : l("then installs and updates \(installs)", "再安装和更新 \(installs) 个", "次に \(installs) 個をインストール・更新し", "再安裝和更新 \(installs) 個"))
            }
        }
        if assetChanges > 0 {
            bits.append(l("updates \(assetChanges) expansion pack\(assetChanges == 1 ? "" : "s")",
                          "更新 \(assetChanges) 个扩展包", "拡張パック \(assetChanges) 件を更新し", "更新 \(assetChanges) 個擴充包"))
        }
        if system {
            bits.append(bits.isEmpty ? l("updates the system", "更新系统", "システムを更新します", "更新系統")
                                     : l("and last updates the system", "最后更新系统", "最後にシステムを更新します", "最後更新系統"))
        }
        guard !bits.isEmpty else {
            return l("Put it back in the handheld: it is ready, with nothing waiting.", "插回掌机即可，已经就绪，没有等待执行的更改。", "携帯機に戻せばすぐに使えます。待機中の変更はありません。", "插回掌機即可，已經就緒，沒有等待執行的更改。")
        }
        return l("Put it back in the handheld and start it: it \(bits.joined(separator: ", ")). No connection needed.",
                 "插回掌机开机，掌机会\(bits.joined(separator: "，"))。不用联网。",
                 "携帯機に戻して起動すると、\(bits.joined(separator: "、"))。ネット接続は不要です。",
                 "插回掌機開機，掌機會\(bits.joined(separator: "，"))。不用連網。")
    }

    /// Which apps a write that stopped did and did not do.
    func appSummary(_ apps: [AppResult], keptOnPage: Bool) -> String {
        let done = apps.filter { $0.status == .done }.map(\.name)
        let notDone = apps.filter { $0.status != .done }.map(\.name)
        var parts: [String] = []
        if !done.isEmpty {
            parts.append(l("Done on the card: \(done.joined(separator: ", ")).", "已在卡上完成：\(done.joined(separator: "、"))。",
                           "カードで完了：\(done.joined(separator: "、"))。", "已在卡上完成：\(done.joined(separator: "、"))。"))
        }
        if !notDone.isEmpty {
            parts.append(keptOnPage
                ? l("Not done, and still on the page to write again: \(notDone.joined(separator: ", ")).", "没完成、仍留在页面上可以再写入的：\(notDone.joined(separator: "、"))。",
                    "未完了（ページに残っており、もう一度書き込めます）：\(notDone.joined(separator: "、"))。", "沒完成、仍留在頁面上可以再寫入的：\(notDone.joined(separator: "、"))。")
                : l("Not done: \(notDone.joined(separator: ", ")).", "没完成：\(notDone.joined(separator: "、"))。", "未完了：\(notDone.joined(separator: "、"))。", "沒完成：\(notDone.joined(separator: "、"))。"))
        }
        return parts.joined(separator: " ")
    }

    private func advance(to step: Int) {
        guard case .running(var run) = phase else { return }
        if run.steps.indices.contains(step) {
            app.log.record("Card: \(run.title), step \(step + 1) of \(run.steps.count): \(run.steps[step]).")
        }
        run.current = step
        run.fraction = nil
        phase = .running(run)
    }

    private func setFraction(_ fraction: Double?) {
        guard case .running(var run) = phase else { return }
        run.fraction = fraction
        phase = .running(run)
    }

    private func setStoppable(_ stoppable: Bool) {
        guard case .running(var run) = phase else { return }
        run.stoppable = stoppable
        phase = .running(run)
    }

    /// Checks the data partition before a write; with problems the card becomes read-only.
    private func requireCheck() async throws {
        guard let client else { throw CardToolError(code: "exited", message: "gizlet-card has closed the card") }
        let check = try await client.check()
        record(check, after: nil)
        guard check.ok else { throw CardPageError.dataErrors }
    }

    /// Notes a check's result: with problems, the card is read-only for the rest of the session.
    private func record(_ check: CardCheck, after: String?) {
        session?.health.record(check)
        guard !check.ok else { return }
        app.log.record("Card: the data partition check\(after.map { " after \($0)" } ?? "") found problems; the card is read-only until it is opened again: \(check.problems.joined(separator: "; "))")
    }

    /// A fresh Stop for the write starting now.
    private func beginRun() -> CardStop {
        stopFlag = CardStop()
        helperStopped = false
        return stopFlag
    }

    /// Writes an image to the opened card, keeping the data partition when asked.
    /// Returns any `authorized_keys` / `setup.ini` files backed up from `GIZLETBOOT` before writing.
    @discardableResult
    private func writeImage(_ image: PreparedImage, keepData: Bool, boardSelection: BoardSelection? = nil, step: Int, verifyStep: Int?) async throws -> [PreservedBootFile] {
        guard let session else { throw FlashError.cardChanged }
        if let writeImageHook {
            return try await writeImageHook(image, keepData, boardSelection)
        }
        let writer = CardWriter()
        self.writer = writer
        defer { self.writer = nil }
        let fd = descriptor, blockSize = session.disk.blockSize, capacity = session.disk.size
        let backupRoot = app.root.url.appendingPathComponent("device/boot-backups", isDirectory: true)
        let backupBox = BackupBox()
        let reporter = ProgressThrottle { [weak self] phase, fraction in
            Task { @MainActor in
                guard let self else { return }
                if phase == .verifying, let verifyStep { self.advance(to: verifyStep) }
                self.setFraction(fraction)
            }
        }
        do {
            let preserved = try await Task.detached(priority: .userInitiated) {
                if keepData {
                    return try writer.writeKeepingData(image, to: fd, blockSize: blockSize, capacity: capacity,
                                                       boardSelection: boardSelection,
                                                       onBackup: { files in
                                                           let saved = try PreservedBootFiles.saveRecoveryBackup(files, in: backupRoot)
                                                           backupBox.set(saved)
                                                       }) { phase, done, total in
                        reporter.report(phase, total > 0 ? Double(done) / Double(total) : 0)
                    }
                }
                try writer.write(image, to: fd, blockSize: blockSize, capacity: capacity, keepData: false, boardSelection: boardSelection) { phase, done, total in
                    reporter.report(phase, total > 0 ? Double(done) / Double(total) : 0)
                }
                return [PreservedBootFile]()
            }.value
            pendingBootBackupURL = backupBox.get()
            return preserved
        } catch {
            if let saved = backupBox.get() {
                pendingBootBackupURL = saved
                app.log.record("Card: system update did not finish; recovery backup kept at \(saved.path).", error: error)
            }
            throw error
        }
    }

    /// Mounts only partition 1 (`GIZLETBOOT`) of `identity` after the raw disk handle is closed,
    /// writes back preserved boot files without following symlinks, verifies them byte-for-byte,
    /// deletes `backupURL` only after verification succeeds, unmounts partition 1, and records the
    /// outcome in `device/launcher.log`.
    private func restorePreservedBootFiles(_ preserved: [PreservedBootFile], backupURL: URL?, on identity: DiskIdentity) async throws {
        let names = preserved.map(\.name).joined(separator: ", ")
        let partitionBSDName = "\(identity.bsdName)s1"
        flash.monitor.setMountsBlocked(true, for: identity.bsdName)
        flash.monitor.setMountAllowed(true, forPartition: partitionBSDName)
        defer {
            flash.monitor.setMountAllowed(false, forPartition: partitionBSDName)
        }
        var didMount = false
        do {
            let mountURL = try await flash.monitor.mountPartition(partitionBSDName, for: identity, expectedVolumeName: CardBootLogs.gizletBootVolumeName)
            didMount = true
            try await Task.detached(priority: .userInitiated) {
                try PreservedBootFiles.writeAndVerify(preserved, toMountedRoot: mountURL) { dirFD in
                    guard DiskMonitor.verifyMountedPartition(partitionBSDName, expectedIdentity: identity,
                                                             expectedVolumeName: CardBootLogs.gizletBootVolumeName,
                                                             dirFD: dirFD, mountURL: mountURL) else {
                        throw FlashError.cardChanged
                    }
                }
            }.value
        } catch {
            if didMount {
                try? await flash.monitor.unmountPartition(partitionBSDName)
            }
            let backupNote = backupURL.map { " · backup: \($0.path)" } ?? ""
            app.log.record("Card: failed to restore preserved boot files (\(names)) to \(partitionBSDName) (GIZLETBOOT)\(backupNote); please copy them back manually", error: error)
            throw FlashError.updateBootFilesRestoreFailed(files: preserved.map(\.name), detail: english(error) + backupNote)
        }
        PreservedBootFiles.deleteRecoveryBackup(at: backupURL)
        do {
            try await flash.monitor.unmountPartition(partitionBSDName)
        } catch {
            app.log.record("Card: restored and verified \(names) on \(partitionBSDName), but unmounting it before eject was delayed (\(english(error))).")
        }
        app.log.record("Card: restored and verified \(names) on \(partitionBSDName) (GIZLETBOOT).")
    }

    /// Shows why a write ended early. `apps` are the apps it was changing, once
    /// it got to them, said with which were done; `keptOnPage` says the ones
    /// not done stay on the page to write again.
    private func failRun(_ error: Error, apps: [AppResult]? = nil, keptOnPage: Bool = false, closedForBootRestore: Bool = false) {
        var message: String
        if stopFlag.isStopped && !stopFlag.changedCard {
            message = l("Stopped before anything was written to the card.", "已停止，卡上没有写入任何内容。", "カードに何も書き込む前に停止しました。", "已停止，卡上沒有寫入任何內容。")
        } else if stopFlag.isStopped, apps != nil {
            message = l("Stopped.", "已停止。", "停止しました。", "已停止。")
        } else if let failed = apps?.first(where: { if case .failed = $0.status { true } else { false } }), case .failed(let reason) = failed.status {
            switch failed.action {
            case .install:
                message = l("\(failed.name) could not be installed: \(reason)", "没能安装\(failed.name)：\(reason)", "\(failed.name) をインストールできませんでした：\(reason)", "沒能安裝\(failed.name)：\(reason)")
            case .update:
                message = l("\(failed.name) could not be updated: \(reason)", "没能更新\(failed.name)：\(reason)", "\(failed.name) を更新できませんでした：\(reason)", "沒能更新\(failed.name)：\(reason)")
            case .uninstall:
                message = l("\(failed.name) could not be uninstalled: \(reason)", "没能卸载\(failed.name)：\(reason)", "\(failed.name) をアンインストールできませんでした：\(reason)", "沒能解除安裝\(failed.name)：\(reason)")
            case .assetAdd(let slot):
                message = l("Expansion pack \(slot) could not be added: \(reason)", "没能添加扩展包 \(slot)：\(reason)", "拡張パック \(slot) を追加できませんでした：\(reason)", "沒能新增擴充包 \(slot)：\(reason)")
            case .assetRemove(let slot):
                message = l("Expansion pack \(slot) could not be removed: \(reason)", "没能移除扩展包 \(slot)：\(reason)", "拡張パック \(slot) を削除できませんでした：\(reason)", "沒能移除擴充包 \(slot)：\(reason)")
            }
        } else if stopFlag.isStopped {
            message = l("Stopped. The handheld does not carry out changes that were not completely written.", "已停止。没写完的更改，掌机不会执行。", "停止しました。書き込みが終わっていない変更は、携帯機で実行されません。", "已停止。沒寫完的更改，掌機不會執行。")
        } else {
            message = app.l.describe(error)
        }
        if let apps, !apps.isEmpty { message += "\n\n" + appSummary(apps, keptOnPage: keptOnPage) }
        if closedForBootRestore {
            message += "\n\n" + l("The card was closed so its backed-up boot configuration files could be written back. Open the card again to finish the remaining changes.",
                                  "卡片已关闭以写回备份的启动配置文件。请重新打开卡片继续完成剩余更改。",
                                  "バックアップした起動設定ファイルを書き戻すためカードを閉じました。残りの変更を続けるにはカードを開き直してください。",
                                  "卡片已關閉以寫回備份的啟動設定檔。請重新開啟卡片繼續完成剩餘更改。")
        }
        let isRestoreError: Bool
        if case .updateBootFilesRestoreFailed? = error as? FlashError {
            isRestoreError = true
        } else {
            isRestoreError = false
        }
        if let saved = pendingBootBackupURL, !isRestoreError {
            message += "\n\n" + l("A backup of your boot configuration files was kept at \(saved.path).",
                                  "启动配置文件的备份已保留在 \(saved.path)。",
                                  "起動設定ファイルのバックアップは \(saved.path) に保持されています。",
                                  "啟動設定檔的備份已保留在 \(saved.path)。")
        }
        app.log.record("Card: writing stopped", error: error)
        if helperStopped || (error as? CardToolError)?.code == "exited" { teardown() }
        phase = .failed(message)
    }

    /// "Stop": prevents every step that changes the card from starting, and
    /// ends the image write, or the helper while it copies. The plan is
    /// renamed into place last, so the handheld never sees half of it.
    public func stop() {
        guard case .running(let run) = phase, run.stoppable else { return }
        stopFlag.stop()
        if let writer {
            writer.cancel()
        } else if helperWriting {
            helperStopped = true
            client?.terminate()
        }
    }

    /// "Done" after a write or a failure.
    public func dismissResult() {
        guard !isWriting else { return }
        phase = .idle
        if session == nil { mode = .pick }
    }

    // MARK: Store updates of the card's apps

    /// Asks the Store for updates of the card's Store apps and runtimes, each on its channel,
    /// for the card's target and tier. Offline, only downloaded packages count.
    func checkCardUpdates() async {
        guard let session else { return }
        let items = session.contents.packages.compactMap { package -> StoreClient.InstalledItem? in
            guard let origin = session.contents.origin(for: package.id) else { return nil }
            return StoreClient.InstalledItem(repo: origin.repo, repositoryID: origin.repositoryID, id: package.id, version: package.version, channel: origin.channel)
        }
        guard !items.isEmpty else { return }
        await app.ensureSiteReady()
        let client = StoreClient(site: app.site, platform: session.target.platform)
        do {
            let statuses = try await client.updates(items)
            guard self.session?.identity == session.identity else { return }
            cardUpdates = Dictionary(statuses.filter(\.hasUpdate).map { ($0.appID, $0) }, uniquingKeysWith: { $1 })
        } catch {
            cardUpdates = [:]
        }
    }

    // MARK: New cards and system updates

    public func requestErase(_ disk: DiskInfo) {
        guard problem(disk) == nil, !isBusy, session == nil else { return }
        confirming = .erase(disk)
    }

    /// "Update System…": asks to confirm the update of `disk`, or says in a
    /// notice, and in the log, why it cannot start now.
    public func requestSystemUpdate(_ disk: DiskInfo) {
        app.log.record("Card: Update System requested for \(disk.bsdName).")
        let opened = session?.disk.bsdName == disk.bsdName
        let board = systemBoard(for: disk)
        let source = systemSource(for: disk)
        if let refusal = SystemUpdateRefusal.check(busy: isBusy, preparing: preparingSystem, diskProblem: problem(disk),
                                                   isGizletCard: opened || isGizletCard(disk), imageWork: flash.cardImageWork(for: board),
                                                   hasImage: source != nil, readOnly: opened ? readOnly : nil) {
            refuse(refusal, disk: disk.bsdName, board: board)
            return
        }
        confirming = .updateSystem(disk)
        app.log.record("Card: asking to confirm the update of \(disk.bsdName) to Gizlet OS \(source?.tag ?? "?")\(opened ? " (opened)" : "").")
    }

    /// Why Erase and Write waits for its image; nothing was written.
    func eraseWaitText(_ l: Localizer) -> String {
        switch flash.cardImageWork {
        case .checking:
            return l("The Gizlet site is being asked for the newest Gizlet OS. Erase and Write can start once that is done; nothing was written.",
                     "正在向 Gizlet 网站查询最新的质子 OS，完成后才能清空并写入。没有写入任何内容。",
                     "Gizlet サイトで最新の Gizlet OS を確認しています。終わると消去して書き込めます。何も書き込んでいません。",
                     "正在向 Gizlet 網站查詢最新的質子 OS，完成後才能清空並寫入。沒有寫入任何內容。")
        case .downloading(let tag):
            return l("Gizlet OS \(tag), the newest, is downloading. Erase and Write can start once it is downloaded; nothing was written.",
                     "最新的质子 OS \(tag) 正在下载，下载完成后才能清空并写入。没有写入任何内容。",
                     "最新の Gizlet OS \(tag) をダウンロード中です。ダウンロードが終わると消去して書き込めます。何も書き込んでいません。",
                     "最新的質子 OS \(tag) 正在下載，下載完成後才能清空並寫入。沒有寫入任何內容。")
        case nil:
            return l("No Gizlet OS image is on this Mac yet. Download it first or choose a local file; nothing was written.",
                     "这台 Mac 上还没有质子 OS 镜像。请先下载镜像，或选择本地文件。没有写入任何内容。",
                     "この Mac にはまだ Gizlet OS イメージがありません。先にダウンロードするか、ローカルファイルを選んでください。何も書き込んでいません。",
                     "這台 Mac 上還沒有質子 OS 映像檔。請先下載映像檔，或選擇本地檔案。沒有寫入任何內容。")
        }
    }

    /// Shows why an update cannot start, and logs it in English.
    private func refuse(_ refusal: SystemUpdateRefusal, disk: String, board: OSBoard? = nil) {
        app.log.record("Card: Update System for \(disk) refused: \(systemUpdateRefusalText(refusal, Localizer(language: .english), board: board))")
        notice = Notice(title: l("The system cannot be updated now", "现在还不能更新系统", "今はシステムを更新できません", "現在還不能更新系統"),
                        message: systemUpdateRefusalText(refusal, app.l, board: board))
    }

    /// Says why an update cannot start, in `l`'s language.
    func systemUpdateRefusalText(_ refusal: SystemUpdateRefusal, _ l: Localizer, board: OSBoard? = nil) -> String {
        switch refusal {
        case .busy:
            return l("Something is being written to or read from the card. Wait for it to finish, then try again.",
                     "卡正在写入或读取。等它完成后再试。",
                     "カードの読み書き中です。終わってからもう一度お試しください。",
                     "卡正在寫入或讀取。等它完成後再試。")
        case .preparing:
            return l("The system update is being prepared already.", "系统更新已经在准备了。", "システム更新はすでに準備中です。", "系統更新已經在準備了。")
        case .diskProblem(let problem):
            return l("This disk cannot be written: \(problem).", "不能写入这个磁盘：\(problem)。", "このディスクには書き込めません：\(problem)。", "不能寫入這個磁碟：\(problem)。")
        case .notGizletCard:
            return l("This is not a Gizlet OS card, so it has no system to update. Use Write Gizlet OS… to put Gizlet OS on it.",
                     "这不是质子 OS 卡，没有可更新的系统。可以用「写入质子 OS…」把质子 OS 写进去。",
                     "Gizlet OS のカードではないため、更新するシステムがありません。「Gizlet OS を書き込む…」で Gizlet OS を書き込めます。",
                     "這不是質子 OS 卡，沒有可更新的系統。可以用「寫入質子 OS…」把質子 OS 寫進去。")
        case .imageComing(.checking):
            return l("Checking the Gizlet site for the newest Gizlet OS. Try again in a moment.",
                     "正在向 Gizlet 网站查询最新的质子 OS，请稍后再试。",
                     "Gizlet サイトで最新の Gizlet OS を確認しています。少ししてからもう一度お試しください。",
                     "正在向 Gizlet 網站查詢最新的質子 OS，請稍後再試。")
        case .imageComing(.downloading(let tag)):
            return l("Gizlet OS \(tag), the newest, is downloading; its progress is shown on this page. Update System… can start once it is downloaded.",
                     "最新的质子 OS \(tag) 正在下载，进度显示在这个页面上。下载完成后就能「更新系统…」。",
                     "最新の Gizlet OS \(tag) をダウンロード中です。進み具合はこのページに表示されます。ダウンロードが終わると「システムを更新…」できます。",
                     "最新的質子 OS \(tag) 正在下載，進度顯示在這個頁面上。下載完成後就能「更新系統…」。")
        case .noImage:
            let model = board?.displayName
            if let reason = imageProblem(for: board) {
                if let model {
                    return l("No Gizlet OS image is on this Mac, and the newest could not be downloaded (\(model): \(reason)). Connect to the internet, then try again.",
                             "这台 Mac 上还没有 \(model) 的质子 OS 镜像，也没能下载最新的：\(reason)。请连上网络后再试。",
                             "この Mac に \(model) 用の Gizlet OS イメージがなく、最新のものもダウンロードできませんでした：\(reason)。インターネットに接続してから、もう一度お試しください。",
                             "這台 Mac 上還沒有 \(model) 的質子 OS 映像檔，也沒能下載最新的：\(reason)。請連上網路後再試。")
                }
                return l("No Gizlet OS image is on this Mac, and the newest could not be downloaded: \(reason). Connect to the internet, then try again.",
                         "这台 Mac 上没有质子 OS 镜像，也没能下载最新的：\(reason)。请连上网络后再试。",
                         "この Mac に Gizlet OS イメージがなく、最新のものもダウンロードできませんでした：\(reason)。インターネットに接続してから、もう一度お試しください。",
                         "這台 Mac 上沒有質子 OS 映像檔，也沒能下載最新的：\(reason)。請連上網路後再試。")
            }
            if let model {
                return l("No Gizlet OS image is on this Mac yet (\(model)). Download it here or in Updates first, then try again.",
                         "这台 Mac 上还没有 \(model) 的质子 OS 镜像。请先在这里或「更新」中下载，之后再试。",
                         "この Mac にはまだ \(model) 用の Gizlet OS イメージがありません。先にここまたは「更新」からダウンロードしてから、もう一度お試しください。",
                         "這台 Mac 上還沒有 \(model) 的質子 OS 映像檔。請先在這裡或「更新」中下載，之後再試。")
            }
            return l("No Gizlet OS image is on this Mac yet. Download it here or in Updates first, then try again.",
                     "这台 Mac 上还没有质子 OS 镜像。请先在这里或「更新」中下载，之后再试。",
                     "この Mac にはまだ Gizlet OS イメージがありません。先にここまたは「更新」からダウンロードしてから、もう一度お試しください。",
                     "這台 Mac 上還沒有質子 OS 映像檔。請先在這裡或「更新」中下載，之後再試。")
        case .readOnly(let reason):
            return readOnlyText(reason, l)
        }
    }

    func problem(_ disk: DiskInfo) -> String? { flash.problem(disk) }

    /// Why the newest image could not be had, when the board's image is offline or failed.
    private func imageProblem(for board: OSBoard?) -> String? {
        switch flash.cardImageStatus(for: board ?? flash.cardBoard) {
        case .offline(_, let reason), .failed(_, _, let reason): reason
        default: nil
        }
    }

    /// After the confirmation dialog: the write it asked about. The alert passes
    /// the confirmation it showed, since dismissing it has already cleared `confirming`.
    public func confirm(_ confirmation: Confirmation) async {
        confirming = nil
        // A newer image may have started downloading while the alert was up: the older one is not written.
        if case .erase(let disk) = confirmation, !flash.sourceReady {
            app.log.record("Card: Erase and Write of \(disk.bsdName) waits for the image: \(eraseWaitText(Localizer(language: .english)))")
            notice = Notice(title: l("Erase and Write cannot start yet", "还不能清空并写入", "まだ消去して書き込めません", "還不能清空並寫入"), message: eraseWaitText(app.l))
            return
        }
        // The same for a system update, whichever way it writes the image.
        if case .updateSystem(let disk) = confirmation {
            let board = systemBoard(for: disk)
            if let work = flash.cardImageWork(for: board) {
                refuse(.imageComing(work), disk: disk.bsdName, board: board)
                return
            }
            if systemSource(for: disk) == nil {
                refuse(.noImage, disk: disk.bsdName, board: board)
                return
            }
        }
        let describe = describeDisk ?? { [monitor = flash.monitor] in monitor.describe($0) }
        guard let current = describe(confirmation.disk.bsdName), current.identity == confirmation.disk.identity else {
            app.log.record("Card: \(confirmation.disk.bsdName) changed before the confirmation; nothing was written.")
            phase = .failed(app.l.describe(FlashError.cardChanged))
            return
        }
        switch confirmation {
        case .erase(let disk):
            app.log.record("Card: Erase and Write confirmed for \(disk.bsdName).")
            await eraseAndWrite(disk)
        case .updateSystem(let disk):
            app.log.record("Card: Update System confirmed for \(disk.bsdName).")
            await updateSystem(disk)
        }
    }

    /// The favorites a new card can take, in the order starred.
    public var eraseCandidates: [String] {
        app.settings.favorites.filter { handheld.packages[$0]?.packageKind != .runtime && hasHandheldVersion($0) }
    }

    /// Whether a favorite goes on the new card: downloaded, an R36 runs it, ticked, and a service confirmed.
    public func isChosenForErase(_ id: String) -> Bool {
        guard includeFavorites, let cached = handheld.packages[id], cached.packageKind != .runtime,
              handheld.inspected[cached.sha256] != nil, fits(cached) == nil else { return false }
        let chosenOptional = selectedOptionalAssets[id] ?? []
        guard cached.hostedAssets.filter({ $0.required || chosenOptional.contains($0.name) })
            .allSatisfy({ handheld.cache.cachedAssetURL(for: $0) != nil }) else { return false }
        if cached.packageKind == .service { return checkedServices.contains(id) }
        return !uncheckedFavorites.contains(id)
    }

    public func setChosenForErase(_ id: String, _ chosen: Bool) {
        guard let cached = handheld.packages[id] else { return }
        if cached.packageKind == .service {
            if chosen {
                // The new card's system says whether it runs services as root only once it has started.
                serviceRequest = ServiceRequest(name: handheld.name(of: id), change: nil, favorite: id,
                                                capabilities: handheld.inspected[cached.sha256]?.manifest.capabilities ?? [])
            } else {
                checkedServices.remove(id)
            }
        } else if chosen {
            uncheckedFavorites.remove(id)
        } else {
            uncheckedFavorites.insert(id)
        }
    }

    var erasePackages: [StagedPackage] {
        var userPackages: [StagedPackage] = []
        var runtimePackages: [StagedPackage] = []
        var seenRuntimes = Set<String>()
        for id in eraseCandidates.filter(isChosenForErase) {
            guard let cached = handheld.packages[id], let pkg = staged(cached, favorite: true, onCard: CardContents(freeBytes: 0)) else { continue }
            let plan = planRuntimeDependencies(for: pkg.runtimeDependencies, extraOffers: cached.runtimes ?? [],
                                               target: .r36, contents: nil)
            for rt in plan.ready where seenRuntimes.insert(rt.id).inserted {
                runtimePackages.append(rt)
            }
            userPackages.append(pkg)
        }
        return runtimePackages + userPackages
    }

    private func prepareErasePackages(for target: CardTarget) async throws -> [StagedPackage] {
        guard includeFavorites && eraseCanIncludeApps else { return [] }
        var userPackages: [StagedPackage] = []
        var runtimePackages: [StagedPackage] = []
        var seenRuntimes = Set<String>()
        for id in eraseCandidates.filter(isChosenForErase) {
            guard let cached = handheld.packages[id], let pkg = staged(cached, favorite: true, onCard: CardContents(freeBytes: 0)) else { continue }
            let runtimes = try await resolveRuntimeDependencies(for: pkg.runtimeDependencies,
                                                              extraOffers: cached.runtimes ?? [],
                                                              target: target, contents: nil)
            for rt in runtimes where seenRuntimes.insert(rt.id).inserted {
                runtimePackages.append(rt)
            }
            userPackages.append(pkg)
        }
        return runtimePackages + userPackages
    }

    /// Key identifying the currently selected image (for Erase & Write or Update System) to load metadata.
    var eraseImageTaskKey: String {
        let channel = flash.selectedChannel.rawValue
        if mode == .erase {
            switch flash.source {
            case .cached(let board):
                return "erase:cached:\(channel):\(board.id):\(flash.installedImage(for: board)?.sha256 ?? "none")"
            case .file(let url):
                return "erase:file:\(url.path):\(flash.prepared?.sha256 ?? "raw")"
            }
        }
        let boardID = flash.cardBoard?.id ?? "none"
        return "system:\(channel):\(boardID):\(systemSource?.image.sha256 ?? "none")"
    }

    /// The active image's features and board catalog, read once the page shows it.
    func loadEraseImageFeatures() async {
        let image: PreparedImage? = (mode == .erase) ? (flash.cachedImage ?? flash.prepared) : systemSource?.image
        if let image {
            eraseImageFeatures = await flash.features(of: image)
            eraseBoardCatalog = await flash.boardCatalog(of: image)
        } else if mode == .erase, case .file(let url) = flash.source {
            eraseImageFeatures = nil
            eraseBoardCatalog = await flash.boardCatalog(ofFile: url)
        } else {
            eraseImageFeatures = nil
            eraseBoardCatalog = nil
        }
        if let catalog = eraseBoardCatalog {
            let activeDisk = session?.disk ?? flash.selectedDisk
            if !userChoseEraseBoard, let cardSel = cardBoardSelection(for: activeDisk, in: catalog) {
                eraseBoardSelection = cardSel
            } else {
                eraseBoardSelection = resolvedBoardSelection(for: catalog) ?? catalog.defaultSelection
            }
            updateBoardSelection = resolvedUpdateBoardSelection(for: catalog)
        } else {
            eraseBoardSelection = .auto
            updateBoardSelection = nil
        }
    }

    /// Whether the chosen image can take apps on a new card.
    public var eraseCanIncludeApps: Bool {
        guard hasTool else { return false }
        if case .file = flash.source { return true }
        return eraseImageFeatures?.contains(BootInfo.cardInbox) == true
    }

    /// "Erase and Write": checks the image, writes and reads back the card,
    /// grows the data partition over the whole card, and puts the chosen
    /// favorites on it (`fillNewCard`): installed at once and starred when the
    /// image's system takes the stars of a card with no profile, else in its
    /// inbox for the first start, as services always go.
    func eraseAndWrite(_ chosen: DiskInfo) async {
        var packages = includeFavorites && eraseCanIncludeApps ? erasePackages : []
        previews[chosen.identity] = nil
        boardConfigs[chosen.identity] = nil
        let name = chosen.displayName
        // The image's features decide how the apps go on; until it is read again, as the page read them.
        var direct = Self.newCardAppsDirect(features: eraseImageFeatures ?? [BootInfo.cardInstall])
        let stop = beginRun()
        phase = .running(Run(title: l("Writing to “\(name)”", "正在写入「\(name)」", "「\(name)」に書き込み中", "正在寫入「\(name)」"),
                             steps: eraseSteps(packages, direct: direct, grows: true), current: 0, fraction: nil, stoppable: true))
        var fd: Int32 = -1
        var helper: CardToolClient?
        // The packages stay in the handheld cache until they are on the card.
        writingFiles = CardPlan.sources(of: packages.map { .install($0) })
        var results: [AppResult] = []
        var appsStarted = false
        defer {
            helper?.terminate()
            if fd >= 0 { close(fd) }
            flash.release(chosen.bsdName)
            writingFiles = []
            handheld.collectGarbage()
        }
        do {
            packages = try await prepareErasePackages(for: .r36)
            writingFiles = CardPlan.sources(of: packages.map { .install($0) })
            let image = try await flash.prepare { [weak self] _, fraction in
                Task { @MainActor in self?.setFraction(fraction) }
            }
            try await flash.checkUnchanged(image)
            let imageCatalog = await flash.boardCatalog(of: image)
            let selectedBoard = resolvedBoardSelection(for: imageCatalog)
            let tool = self.tool
            let grows = image.isGizletR36S && tool != nil
            let imageFeatures = image.isGizletR36S ? await flash.features(of: image) : []
            let isStorageV2 = imageFeatures.contains(BootInfo.storageV2)
            let storageV2Plan: CardGrowth.StorageV2Plan? = if grows && isStorageV2 {
                try await Task.detached(priority: .userInitiated) {
                    try CardGrowth.storageV2Plan(image: image.url, diskBytes: chosen.size)
                }.value
            } else {
                nil
            }
            let createsUserData = storageV2Plan?.createsUserDataPartition == true
            if !packages.isEmpty {
                guard image.isGizletR36S, imageFeatures.contains(BootInfo.cardInbox) else { throw CardPageError.imageWithoutInbox }
                direct = Self.newCardAppsDirect(features: imageFeatures)
            }
            setSteps(eraseSteps(packages, direct: direct, grows: grows, createsUserData: createsUserData))
            // Every package must still be there as it was checked before the card is erased.
            let changes = packages.map { CardChange.install($0) }
            try await Task.detached(priority: .userInitiated) { try CardPlan.checkSources(changes) }.value
            // And they must fit, unpacked, on the card grown: else nothing is written.
            if !packages.isEmpty {
                let url = image.url, size = chosen.size
                guard let userFree = try await Task.detached(priority: .userInitiated, operation: { try CardGrowth.freeBytes(image: url, diskBytes: size) }).value else {
                    throw CardPageError.imageWithoutInbox
                }
                let systemFree = try await Task.detached(priority: .userInitiated, operation: { try CardGrowth.systemFreeBytes(image: url, diskBytes: size) }).value
                // Direct installs and inbox staging write to ext4 p3; on storage-v2, p3 is capped.
                let free = isStorageV2 ? min(userFree, systemFree ?? userFree) : userFree
                let space = CardSpace.estimate(free: free, changes: changes, inbox: [], appsDirect: direct)
                app.log.record("Card: the apps and services need \(space.stageBytes) bytes copied and then room to unpack; about \(free) bytes are free once grown (user partition \(userFree) bytes); \(space.shortfall) short.")
                guard space.fits else { throw CardPageError.notEnoughSpace(space.shortfall) }
            }
            let apps = packages.filter { $0.kind == .app }.count
            let runtimes = packages.filter { $0.kind == .runtime }.count
            let services = packages.filter { $0.kind == .service }.count
            let runtimeText = runtimes > 0 ? ", \(runtimes) runtimes" : ""
            let route = direct ? "\(apps) apps\(runtimeText) to install, \(services) services for the inbox"
                               : "\(packages.count) packages for the inbox, as the image's system does not take stars on a card with no profile"
            let layoutTag = createsUserData ? "storage-v2 (4-partition, p3=\(CardGrowth.targetP3MiB(diskBytes: chosen.size)) MiB)" : "3-partition"
            app.log.record("Card: erasing \(chosen.bsdName) with \(image.releaseTag ?? "a local image") (\(image.size) bytes), layout=\(layoutTag), board=\(selectedBoard?.rawValue ?? "default"), \(route).")
            await waitForPreview(chosen.identity)
            let opened = try await flash.authorize(chosen.identity)
            fd = opened.descriptor
            try stop.checkpoint()
            advance(to: 1)
            let writer = CardWriter()
            self.writer = writer
            let descriptor = fd, disk = opened.disk
            let reporter = ProgressThrottle { [weak self] phase, fraction in
                Task { @MainActor in
                    guard let self else { return }
                    if phase == .verifying, case .running(let run) = self.phase, run.current == 1 { self.advance(to: 2) }
                    self.setFraction(fraction)
                }
            }
            try await Task.detached(priority: .userInitiated) {
                try writer.write(image, to: descriptor, blockSize: disk.blockSize, capacity: disk.size, boardSelection: selectedBoard) { phase, done, total in
                    reporter.report(phase, total > 0 ? Double(done) / Double(total) : 0)
                }
            }.value
            self.writer = nil
            setStoppable(false)
            app.log.record("Card: card written and verified.")
            var next = 3
            if grows, let tool {
                advance(to: next)
                try stop.checkpoint()
                let targetP3Bytes: UInt64? = createsUserData ? storageV2Plan?.p3Bytes : nil
                let grown = try await Task.detached(priority: .userInitiated) {
                    try CardToolProcess.grow(tool: tool, device: .descriptor(descriptor), targetBytes: targetP3Bytes)
                }.value
                let capNote = targetP3Bytes.map { " (capped at \($0 >> 20) MiB)" } ?? ""
                app.log.record("Card: data partition \(grown.grown ? "grown to \(grown.sectors ?? 0) sectors" : "left as it is")\(capNote).")
                next += 1
                if createsUserData {
                    advance(to: next)
                    try stop.checkpoint()
                    let userPart = try await Task.detached(priority: .userInitiated) {
                        try CardPartitioning.createAndFormatUserDataPartition(
                            descriptor: descriptor,
                            capacity: disk.size,
                            blockSize: disk.blockSize
                        )
                    }.value
                    if let userPart {
                        app.log.record("Card: formatted exFAT GIZLETDATA partition 4 at sector \(userPart.startSector) (\(userPart.bytes) bytes, \(userPart.freeBytes) bytes free, serial \(String(format: "%08X", userPart.volumeSerial))).")
                    } else {
                        app.log.record("Card: skipped creating partition 4 (already present or less than 512 MiB remaining).")
                    }
                    next += 1
                }
            }
            if !packages.isEmpty, let tool {
                advance(to: next)
                let layout = try await Task.detached { try CardLayout.read(capacity: disk.size) { try readBytes(descriptor, at: $0, count: $1) } }.value
                let client = CardToolClient(transport: try CardToolProcess(tool: tool, device: .descriptor(descriptor), offset: layout.dataStart))
                helper = client
                next = try await fillNewCard(client, packages: packages, direct: direct, stop: stop, step: next, results: &results, appsStarted: &appsStarted)
                helper = nil
            }
            advance(to: next)
            close(fd)
            fd = -1
            flash.monitor.unclaim(chosen.bsdName)
            await ejectAndShow(Done(title: l("“\(name)” is written and verified", "「\(name)」已写入并校验", "「\(name)」への書き込みと検証が完了しました", "「\(name)」已寫入並驗證"),
                                    detail: newCardDetail(apps: packages.filter { $0.kind == .app }.count,
                                                          services: packages.filter { $0.kind == .service }.count, direct: direct),
                                    apps: results),
                               target: chosen.identity)
            mode = .pick
        } catch {
            writer = nil
            failRun(error, apps: appsStarted ? results : nil)
        }
        finishRun()
    }

    /// Whether a new card's apps are installed by this Mac: it has no profile
    /// yet, so only when the image's system takes their stars (`card-install`,
    /// Gizlet OS 0.5.2 and later). An older image, such as one kept on an
    /// offline Mac, gets them in its inbox, for its first start to install and star.
    static func newCardAppsDirect(features: Set<String>) -> Bool {
        CardWrite.appsDirect(bootProfile: nil, features: features)
    }

    /// The steps of Erase and Write, `grows` when the data partition is grown, and
    /// `createsUserData` when a `storage-v2` exFAT `GIZLETDATA` partition 4 is also formatted.
    private func eraseSteps(_ packages: [StagedPackage], direct: Bool, grows: Bool, createsUserData: Bool = false) -> [String] {
        var steps = [l("Check the image", "校验镜像", "イメージを検証", "驗證映像檔"), l("Write the card", "写入卡片", "カードに書き込む", "寫入卡片"),
                     l("Read back and compare", "读回比对", "読み戻して照合", "讀取比對")]
        if grows {
            if createsUserData {
                steps.append(l("Extend the system partition", "扩容系统分区", "システムパーティションを拡張", "擴容系統分割區"))
                steps.append(l("Format GIZLETDATA (exFAT)", "格式化 GIZLETDATA（exFAT）", "GIZLETDATA（exFAT）をフォーマット", "格式化 GIZLETDATA（exFAT）"))
            } else {
                steps.append(l("Extend the data partition over the card", "把数据分区扩到整张卡", "データパーティションをカード全体に広げる", "把資料分割區擴到整張卡"))
            }
        }
        if !packages.isEmpty {
            let write = CardWrite.make(packages.map { .install($0) }, onCard: [], cardPlan: nil, appsDirect: direct)
            steps.append(l("Check the data partition", "检查数据分区", "データパーティションを確認", "檢查資料分割區"))
            if !write.inbox.isEmpty { steps.append(stageTitle(write.inbox)) }
            steps += write.installs.map(installTitle)
            steps.append(l("Check again", "再检查一遍", "もう一度確認", "再檢查一遍"))
        }
        steps.append(l("Eject", "推出", "取り出す", "推出"))
        return steps
    }

    /// Puts the chosen favorites on a new card, through `client` on its data
    /// partition just grown, from step `step`; returns the step after. With
    /// `direct` (`newCardAppsDirect`) the apps are installed at once, starred,
    /// and the services staged for the first start; otherwise all of them go in
    /// the inbox, with `favorite`, as before 0.2.5, so the first start installs
    /// them and stars the apps. `results` lists the apps installed, and
    /// `appsStarted` is set once one is being installed.
    func fillNewCard(_ client: CardToolClient, packages: [StagedPackage], direct: Bool, stop: CardStop, step: Int,
                     results: inout [AppResult], appsStarted: inout Bool) async throws -> Int {
        var next = step
        let state = try await client.open()
        guard state.writable else { throw CardPageError.dataErrors }
        let check = try await client.check()
        guard check.ok else { throw CardPageError.checkFailed(check.problems) }
        let changes = packages.map { CardChange.install($0) }
        // The estimate before erasing was low; the grown card must hold them too.
        let space = CardSpace.estimate(free: state.freeBytes, changes: changes, inbox: [], appsDirect: direct)
        guard space.fits else { throw CardPageError.notEnoughSpace(space.shortfall) }
        next += 1
        let write = CardWrite.make(changes, onCard: [], cardPlan: nil, appsDirect: direct)
        results = write.installs.map { AppResult(id: $0.id, name: appName($0), action: .install, version: $0.version, status: .notDone) }
        if !write.inbox.isEmpty {
            advance(to: next)
            try stop.checkpoint()
            let stage = try write.plan(made: [], id: InboxPlan.newID(), from: fromLine, created: Date())
            if stage.plan?.schema == InboxPlan.splitSchema {
                let info = try await client.info()
                guard (info.info?.inbox ?? 1) >= 2 else { throw CardPageError.inboxUpgradeRequired }
            }
            let result = try await client.stage(plan: stage.plan, files: stage.files, dirs: stage.dirs) { progress in
                Task { @MainActor [weak self] in self?.setFraction(progress.fraction) }
            }
            app.log.record("Card: staged plan \(stage.plan?.id ?? "none") on the new card: \(write.inbox.count) packages for its first start, \(result.written) bytes copied, verified \(result.verified).")
            next += 1
        }
        for (index, package) in write.installs.enumerated() {
            advance(to: next)
            try stop.checkpoint()
            appsStarted = true
            do {
                let result = try await installPackageWithReuseFallback(package, using: client) { progress in
                    Task { @MainActor [weak self] in self?.setFraction(progress.fraction) }
                }
                results[index].status = .done
                results[index].version = result.version
                results[index].starred = result.starred
                app.log.record("Card: installed \(result.id) \(result.version) on the new card: \(result.files) files, \(result.bytes) bytes\(result.starred ? ", starred" : "").")
            } catch {
                results[index].status = .failed(app.l.describe(error))
                app.log.record("Card: installing \(package.id) \(package.version) on the new card failed", error: error)
                throw error
            }
            next += 1
        }
        advance(to: next)
        let close = try await client.close()
        if let check = close.check, !check.ok { throw CardPageError.checkFailed(check.problems) }
        return next + 1
    }

    /// What the done view says of a new card: its apps installed, or, with an
    /// image whose system does not take their stars, waiting for its first
    /// start; its services at its first start.
    func newCardDetail(apps: Int, services: Int, direct: Bool) -> String {
        if !direct, apps > 0 {
            let named = apps == 1 ? "1 app" : "\(apps) apps"
            if services == 0 {
                return l("Put it in the handheld: at its first start it installs \(named) and stars \(apps == 1 ? "it" : "them") on Home.",
                         "插进掌机开机，掌机第一次开机时会装好 \(apps) 个应用，并在首页标 ★。",
                         "携帯機に挿して起動すると、最初の起動時に \(apps) 個のアプリをインストールし、ホームで ★ を付けます。",
                         "插進掌機開機，掌機第一次開機時會裝好 \(apps) 個應用，並在首頁標 ★。")
            }
            return l("Put it in the handheld: at its first start it installs \(named), starred on Home, and \(services) service\(services == 1 ? "" : "s").",
                     "插进掌机开机，掌机第一次开机时会装好 \(apps) 个应用（在首页标 ★）和 \(services) 个服务。",
                     "携帯機に挿して起動すると、最初の起動時に \(apps) 個のアプリ（ホームで ★ 付き）とサービス \(services) 個をインストールします。",
                     "插進掌機開機，掌機第一次開機時會裝好 \(apps) 個應用（在首頁標 ★）和 \(services) 個服務。")
        }
        switch (apps > 0, services > 0) {
        case (false, false):
            return l("You can remove the card and put it in your handheld.", "可以取出并插入掌机。", "カードを取り外して携帯機に挿入できます。", "可以取出並插入掌機。")
        case (true, false):
            return l("Its apps are installed: put it in the handheld and start playing.", "应用已经装好，插进掌机就能用。", "アプリはインストール済みです。携帯機に挿せばすぐに使えます。", "應用已經裝好，插進掌機就能用。")
        case (false, true):
            return l("Put it in the handheld: at its first start it installs \(services) service\(services == 1 ? "" : "s").", "插进掌机开机，掌机第一次开机时会装好 \(services) 个服务。",
                     "携帯機に挿して起動すると、最初の起動時にサービス \(services) 個をインストールします。", "插進掌機開機，掌機第一次開機時會裝好 \(services) 個服務。")
        case (true, true):
            return l("Its apps are installed. Put it in the handheld: at its first start it installs \(services) service\(services == 1 ? "" : "s").", "应用已经装好。插进掌机开机，掌机第一次开机时会装好 \(services) 个服务。",
                     "アプリはインストール済みです。携帯機に挿して起動すると、最初の起動時にサービス \(services) 個をインストールします。", "應用已經裝好。插進掌機開機，掌機第一次開機時會裝好 \(services) 個服務。")
        }
    }

    /// Replaces the running steps, once what the run does is known.
    private func setSteps(_ steps: [String]) {
        guard case .running(var run) = phase else { return }
        run.steps = steps
        phase = .running(run)
    }

    /// "Update System…" from the card list: opens the card and writes the new
    /// system with its Runtime and Launcher. Without the helper, or with a data
    /// partition that cannot be written, only the boot and system areas are written.
    func updateSystem(_ chosen: DiskInfo) async {
        defer { finishRun() }
        let fromList = session == nil
        if session == nil, let tool, systemSource(for: chosen) != nil {
            app.log.record("Card: opening \(chosen.bsdName) to update its system.")
            phase = .opening
            do {
                // Preserve the channel and board the user already confirmed on the card list
                // instead of overriding them with per-card open defaults.
                try await startSession(chosen, tool: tool, applyDefaults: false)
                phase = .idle
            } catch {
                app.log.record("Card: could not open \(chosen.bsdName) to update it", error: error)
                phase = .failed(app.l.describe(error))
                finishRun()
                return
            }
        }
        // A card holding a newer Launcher's plan keeps it: only its boot and system areas are written.
        if session != nil, readOnly == nil, systemSource(for: chosen) != nil, session?.contents.planUnreadable != true {
            if change(for: CardChange.systemKey) == nil { await toggleSystem() }
            guard change(for: CardChange.systemKey) != nil else {
                // The bundle could not be prepared: the notice says why; one is set here if nothing did.
                app.log.record("Card: the system update of \(chosen.bsdName) was not prepared; nothing was written.")
                if notice == nil {
                    notice = Notice(title: l("The system cannot be updated now", "现在还不能更新系统", "今はシステムを更新できません", "現在還不能更新系統"),
                                    message: l("The system update could not be prepared; nothing was written. The log has the details.",
                                               "系统更新没能准备好，没有写入任何内容。详情记在日志里。",
                                               "システム更新を準備できなかったため、何も書き込んでいません。詳しくはログを確認してください。",
                                               "系統更新沒能準備好，沒有寫入任何內容。詳情記在日誌裡。"))
                }
                if fromList { _ = try? await endSession(eject: false) }
                return
            }
            app.log.record("Card: writing the system update to \(chosen.bsdName).")
            let outcome = await writeChanges()
            app.log.record("Card: the system update of \(chosen.bsdName) ended: \(outcome).")
            if outcome == .notStarted {
                let reason = space.flatMap { $0.fits ? nil : app.l.describe(CardPageError.notEnoughSpace($0.shortfall)) }
                    ?? readOnlyMessage(self, l)
                    ?? l("The system update could not be written; nothing was changed.", "系统更新没能写入，卡没有任何改动。", "システム更新を書き込めませんでした。何も変更していません。", "系統更新沒能寫入，卡沒有任何改動。")
                app.log.record("Card: the system update was not written: \(reason)")
                if fromList { _ = try? await endSession(eject: false) }
                phase = .failed(reason)
                return
            }
            if fromList, outcome == .stayedOpen, session != nil {
                // An older card stays open after its update; from the card list it is ejected.
                let name = chosen.displayName
                let identity = session?.identity ?? chosen.identity
                do {
                    let ejectFailure = try await endSession(eject: true)
                    showDone(Done(title: l("“\(name)” is updated", "「\(name)」已更新", "「\(name)」を更新しました", "「\(name)」已更新"),
                                  detail: l("Your apps, saves and settings were kept. At its next start the handheld installs the new Runtime and Launcher.",
                                            "应用、存档和设置都保留了。掌机下次开机时会装好新的 Runtime 和 Launcher。",
                                            "アプリ、セーブデータ、設定はそのままです。次回の起動時に新しい Runtime と Launcher がインストールされます。",
                                            "應用、存檔和設定都保留了。掌機下次開機時會裝好新的 Runtime 和 Launcher。")),
                             target: identity, ejectFailure: ejectFailure)
                } catch {
                    failRun(error)
                }
            }
            return
        }
        guard let source = systemSource(for: chosen) else {
            let board = systemBoard(for: chosen)
            if fromList, session != nil { _ = try? await endSession(eject: false) }
            if let work = flash.cardImageWork(for: board) {
                refuse(.imageComing(work), disk: chosen.bsdName, board: board)
            } else {
                refuse(.noImage, disk: chosen.bsdName, board: board)
                Task { await flash.loadRelease() }
            }
            return
        }
        let catalog = await flash.boardCatalog(of: source.image)
        let selectedBoard = resolvedUpdateBoardSelection(for: catalog)
        app.log.record("Card: updating only the boot and system areas of \(chosen.bsdName) (board=\(selectedBoard?.rawValue ?? "keep"), \(tool == nil ? "no gizlet-card" : readOnly != nil ? "read-only data partition" : "a newer Launcher's plan is waiting")).")
        await updateImageOnly(chosen, image: source.image, boardSelection: selectedBoard)
    }

    /// Writes the boot and system areas only, as "Update Card" did, keeping the data partition.
    private func updateImageOnly(_ chosen: DiskInfo, image: PreparedImage, boardSelection: BoardSelection? = nil) async {
        let name = chosen.displayName
        previews[chosen.identity] = nil
        boardConfigs[chosen.identity] = nil
        let stop = beginRun()
        phase = .running(Run(title: l("Updating “\(name)”", "正在更新「\(name)」", "「\(name)」を更新中", "正在更新「\(name)」"),
                             steps: [l("Check the image", "校验镜像", "イメージを検証", "驗證映像檔"), l("Update the boot and system areas", "更新启动和系统区域", "起動領域とシステム領域を更新", "更新啟動和系統區域"),
                                     l("Read back and compare", "读回比对", "読み戻して照合", "讀取比對"), l("Eject", "推出", "取り出す", "推出")],
                             current: 0, fraction: nil, stoppable: true))
        let opened = session != nil
        var fd: Int32 = -1
        defer {
            if !opened {
                if fd >= 0 { close(fd) }
                flash.release(chosen.bsdName)
            }
        }
        do {
            try await flash.checkUnchanged(image)
            if !opened { await waitForPreview(chosen.identity) }
            fd = opened ? descriptor : try await flash.authorize(chosen.identity).descriptor
            try stop.checkpoint()
            advance(to: 1)
            let writer = CardWriter()
            self.writer = writer
            let descriptorCopy = fd
            let reporter = ProgressThrottle { [weak self] phase, fraction in
                Task { @MainActor in
                    guard let self else { return }
                    if phase == .verifying, case .running(let run) = self.phase, run.current == 1 { self.advance(to: 2) }
                    self.setFraction(fraction)
                }
            }
            let backupRoot = app.root.url.appendingPathComponent("device/boot-backups", isDirectory: true)
            let backupBox = BackupBox()
            let preserved: [PreservedBootFile]
            do {
                preserved = try await Task.detached(priority: .userInitiated) {
                    try writer.writeKeepingData(image, to: descriptorCopy, blockSize: chosen.blockSize, capacity: chosen.size,
                                                boardSelection: boardSelection,
                                                onBackup: { files in
                                                    let saved = try PreservedBootFiles.saveRecoveryBackup(files, in: backupRoot)
                                                    backupBox.set(saved)
                                                }) { phase, done, total in
                        reporter.report(phase, total > 0 ? Double(done) / Double(total) : 0)
                    }
                }.value
            } catch {
                if let saved = backupBox.get() {
                    pendingBootBackupURL = saved
                    app.log.record("Card: system update did not finish; recovery backup kept at \(saved.path).", error: error)
                }
                throw error
            }
            self.writer = nil
            let backupURL = backupBox.get()
            if !preserved.isEmpty {
                app.log.record("Card: backed up \(preserved.map(\.name).joined(separator: ", ")) from \(chosen.bsdName)s1 (GIZLETBOOT) before updating system areas.")
            }
            let identity = session?.identity ?? chosen.identity
            let ejectFailure: Error?
            if opened {
                if !preserved.isEmpty {
                    pendingPreservedBootFiles = preserved
                    pendingBootBackupURL = backupURL
                }
                advance(to: 3)
                ejectFailure = try await endSession(eject: true)
            } else {
                close(fd)
                fd = -1
                flash.monitor.unclaim(chosen.bsdName)
                if !preserved.isEmpty {
                    try await restorePreservedBootFiles(preserved, backupURL: backupURL, on: identity)
                }
                advance(to: 3)
                ejectFailure = await ejectClosed(chosen.identity)
            }
            showDone(Done(title: l("“\(name)” is updated", "「\(name)」已更新", "「\(name)」を更新しました", "「\(name)」已更新"),
                          detail: l("Your data was kept, and the card is safe to remove.", "数据已保留，可以安全取出。", "データは保持されています。カードを取り出せます。", "資料已保留，可以安全取出。")),
                     target: identity, ejectFailure: ejectFailure)
        } catch {
            writer = nil
            failRun(error)
        }
        finishRun()
    }

    // MARK: Files

    public var profiles: [CardProfile] { session?.contents.profiles ?? [] }
    public var profile: CardProfile? { profiles.first { $0.id == profileID } }

    /// The folder shown, relative to the card's data partition.
    var currentPath: String? {
        guard let profile else { return nil }
        return ([profile.home] + folder).joined(separator: "/")
    }

    public func selectProfile(_ id: String) async {
        profileID = id
        folder = []
        await reloadFolder()
    }

    /// The Files tab appeared: shows the first profile unless one is shown.
    public func showFiles() async {
        guard let session else { return }
        if let id = CardFiles.profileToSelect(session.contents.profiles, selected: profileID) {
            app.log.record("Card: Files shows the profile \(id).")
            await selectProfile(id)
        } else if session.contents.profiles.isEmpty {
            app.log.record("Card: Files: the card lists no profiles.")
        }
    }

    /// What the Files tab shows where its list of files goes.
    public var filesContent: CardFilesContent {
        CardFiles.content(profiles: profiles, selected: profileID, listingReady: filesReady, entryCount: entries.count, error: fileError)
    }

    public var addFilesBlock: CardFileActionBlock? {
        CardFiles.addBlock(hasProfile: profile != nil, readOnly: readOnly, supportsInbox: supportsInbox, busy: isBusy, listingReady: filesReady)
    }

    public var deleteFilesBlock: CardFileActionBlock? {
        CardFiles.deleteBlock(hasProfile: profile != nil, readOnly: readOnly, supportsInbox: supportsInbox, busy: isBusy,
                              listingReady: filesReady, selected: selectedFiles.count)
    }

    public var exportFilesBlock: CardFileActionBlock? {
        CardFiles.exportBlock(hasProfile: profile != nil, busy: isBusy, listingReady: filesReady, selected: selectedFiles.count)
    }

    /// Opens a folder of the listing shown, not one of a folder left since.
    public func enter(_ entry: CardFileEntry) async {
        guard listing.subfolder(entry) != nil else { return }
        folder.append(entry.name)
        await reloadFolder()
    }

    /// Goes back to the folder `depth` levels below the home folder.
    public func goUp(to depth: Int) async {
        guard depth < folder.count else { return }
        folder = Array(folder.prefix(depth))
        await reloadFolder()
    }

    /// Lists the folder shown. Its entries are cleared at once, file actions
    /// wait for the listing, and a listing for a folder left since is dropped.
    func reloadFolder() async {
        selectedFiles = []
        let path = currentPath
        let token = listing.show(path)
        fileError = nil
        guard let client, let path else { return }
        do {
            let listed = try await client.list(path).sorted { first, second in
                if first.isDirectory != second.isDirectory { return first.isDirectory }
                return first.name.localizedStandardCompare(second.name) == .orderedAscending
            }
            listing.apply(listed, token: token)
        } catch {
            guard listing.isCurrent(token) else { return }
            listing.fail(token: token)
            if (error as? CardToolError)?.code == "not_found", folder.isEmpty {
                // A profile the handheld made before it kept files has no home folder yet.
                fileError = l("This profile has no home folder on the card yet. Start the handheld once, then open the card again.",
                              "卡上还没有这个用户的文件夹。把卡插回掌机开机一次，再重新打开这张卡。",
                              "このプロフィールのホームフォルダはまだカードにありません。携帯機で一度起動してから、カードを開き直してください。",
                              "卡上還沒有這個使用者的資料夾。把卡插回掌機開機一次，再重新打開這張卡。")
            } else {
                fileError = app.l.describe(error)
            }
            app.log.record("Card: listing \(path) failed", error: error)
        }
    }

    private func refreshFree() async {
        guard let client, let contents = try? await client.info() else { return }
        session?.contents.freeBytes = contents.freeBytes
        session?.contents.inbox = contents.inbox
    }

    /// Before the first file written in an opening, the data partition is checked.
    private func checkBeforeFileWrite() async throws {
        guard session?.health.checked != true else { return }
        try await requireCheck()
    }

    private static func rootExpectedBytes(in plan: HostTransferPlan, root: URL) -> UInt64 {
        let rootPath = root.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var sum: UInt64 = 0
        for file in plan.files where file.localURL.path == rootPath || file.localURL.path.hasPrefix(prefix) {
            sum &+= file.size
        }
        return sum
    }

    /// "Add Files…" or drag-and-drop: copies files and folders into the folder shown, each file
    /// written aside and renamed when complete. Links and special files are skipped.
    public func addFiles(_ urls: [URL]) async {
        guard filesWritable, let client, listing.isReady, let path = listing.listedPath, !isBusy, !urls.isEmpty else { return }
        let accessing = urls.map { $0.startAccessingSecurityScopedResource() }
        fileProgress = FileProgress(title: l("Checking the data partition", "正在检查数据分区", "データパーティションを確認中", "正在檢查資料分割區"))
        defer {
            for (url, on) in zip(urls, accessing) where on { url.stopAccessingSecurityScopedResource() }
            fileProgress = nil
            finishRun()
        }
        do {
            try await checkBeforeFileWrite()
            await refreshFree()
            fileProgress = FileProgress(title: l("Scanning files…", "正在扫描文件…", "ファイルをスキャン中…", "正在掃描檔案…"))
            let plan = try await Task.detached(priority: .userInitiated) { try HostTransferPlan.build(from: urls) }.value
            let roots = plan.roots
            guard !roots.isEmpty else { return }
            let needed = await Task.detached(priority: .userInitiated) { hostBytes(roots) }.value
            let free = session?.contents.freeBytes ?? 0
            if needed + CardSpace.reserve > free {
                let missing = needed + CardSpace.reserve - free
                notice = Notice(title: l("Not enough space on the card", "卡上的空间不够", "カードの空き容量が足りません", "卡上的空間不夠"),
                                message: l("These need \(l.bytes(needed)); the card has \(l.bytes(free)) free, \(l.bytes(missing)) short. Nothing was copied.",
                                           "这些文件需要 \(l.bytes(needed))，卡上剩余 \(l.bytes(free))，还差 \(l.bytes(missing))。没有拷入任何文件。",
                                           "必要な容量は \(l.bytes(needed))、カードの空きは \(l.bytes(free)) で、\(l.bytes(missing)) 足りません。何もコピーしていません。",
                                           "這些檔案需要 \(l.bytes(needed))，卡上剩餘 \(l.bytes(free))，還差 \(l.bytes(missing))。沒有拷入任何檔案。"))
                return
            }

            let itemTotal = plan.files.isEmpty ? roots.count : plan.files.count
            let meter = TransferMeter(totalBytes: plan.totalBytes, itemCount: itemTotal)
            var completedBeforeRoot: UInt64 = 0
            var currentItem = 0
            var files = 0
            var skipped: [CardPutResult.Skipped] = []

            for (rootIndex, url) in roots.enumerated() {
                let rootName = url.lastPathComponent
                let expectedBytes = Self.rootExpectedBytes(in: plan, root: url)
                let rootState = CardPutRootState()
                let titleFor: @Sendable (String) -> String = { [l] name in
                    l("Copying “\(name)” to the card", "正在写入「\(name)」", "「\(name)」をカードにコピー中", "正在寫入「\(name)」")
                }
                if plan.files.isEmpty {
                    meter.beginItem(index: rootIndex + 1, name: rootName, totalItems: roots.count)
                } else {
                    meter.beginItem(index: min(plan.files.count, max(1, currentItem + 1)), name: rootName)
                }
                fileProgress = meter.snapshot(title: titleFor(rootName), cancellable: false)

                let baseBytes = completedBeforeRoot
                let initialItem = currentItem
                let fileCount = plan.files.count
                let rootCount = roots.count
                let result = try await client.put(url, into: path) { progress in
                    let activeName: String = if let name = progress.name, !name.isEmpty, name != "preparing", name != "copying" {
                        name
                    } else {
                        rootName
                    }
                    let update = rootState.record(done: progress.done, total: progress.total, activeName: activeName)
                    if update.nameChanged {
                        if fileCount > 0 {
                            let nextIndex = min(fileCount, initialItem + update.distinctNames)
                            meter.beginItem(index: nextIndex, name: activeName)
                        } else {
                            meter.beginItem(index: rootIndex + 1, name: activeName, totalItems: rootCount)
                        }
                    }
                    meter.setBytesDone(baseBytes &+ update.rootDone)
                    guard update.shouldEmit else { return }
                    let snap = meter.snapshot(title: titleFor(activeName), cancellable: false)
                    Task { @MainActor [weak self] in
                        guard let self, self.fileProgress != nil else { return }
                        self.fileProgress = snap
                    }
                }
                let finalState = rootState.summary()
                if fileCount > 0 {
                    currentItem = min(fileCount, initialItem + max(finalState.distinctNames, result.files))
                }
                let rootBytes = max(finalState.rootDone, max(finalState.rootTotal, expectedBytes))
                completedBeforeRoot &+= rootBytes
                meter.setBytesDone(completedBeforeRoot)
                if fileCount == 0 { meter.completeItem() }
                fileProgress = meter.snapshot(title: titleFor(rootName), cancellable: false)

                files += result.files
                skipped += result.skipped
            }
            meter.setBytesDone(plan.totalBytes)
            app.log.record("Card: copied \(files) files into \(path), skipped \(skipped.count).")
            if !skipped.isEmpty { notice = skippedNotice(copied: files, skipped: skipped) }
        } catch {
            app.log.record("Card: copying to the card failed", error: error)
            notice = Notice(title: l("Copying stopped", "拷贝没有完成", "コピーが完了しませんでした", "拷貝沒有完成"), message: app.l.describe(error))
        }
        await refreshFree()
        await reloadFolder()
    }

    private func skippedNotice(copied: Int, skipped: [CardPutResult.Skipped]) -> Notice {
        let count = skipped.count
        let reasons = Set(skipped.map(\.reason)).sorted().map { reason -> String in
            switch reason {
            case "link": l("links", "链接", "リンク", "連結")
            case "special": l("special files", "特殊文件", "特殊ファイル", "特殊檔案")
            case "too_long": l("names over 255 bytes", "名字超过 255 字节", "255 バイトを超える名前", "名字超過 255 位元組")
            default: l("system files", "系统文件", "システムファイル", "系統檔案")
            }
        }
        return Notice(title: l("Copied \(copied) files, skipped \(count)", "拷入了 \(copied) 个文件，跳过了 \(count) 个", "\(copied) 個のファイルをコピーし、\(count) 個をスキップしました", "拷入了 \(copied) 個檔案，跳過了 \(count) 個"),
                      message: l("Skipped: \(reasons.joined(separator: ", ")).", "跳过的是：\(reasons.joined(separator: "、"))。", "スキップしたもの：\(reasons.joined(separator: "、"))。", "跳過的是：\(reasons.joined(separator: "、"))。"))
    }

    /// "Export To…": copies the selection into a folder on this Mac. A name
    /// taken there, or two names differing only in case, get " (2)".
    public func export(to directory: URL) async {
        guard let client, !isBusy, let targets = listing.targets(selectedFiles) else { return }
        let path = targets.folder
        let names = targets.paths.map { String($0.dropFirst(path.count + 1)) }
        let entryByName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        let chosenEntries = names.compactMap { entryByName[$0] }
        let knownTotal: UInt64? = (!chosenEntries.isEmpty && chosenEntries.count == names.count && chosenEntries.allSatisfy { !$0.isDirectory })
            ? chosenEntries.reduce(UInt64(0)) { $0 &+ $1.bytes }
            : nil
        let meter = TransferMeter(totalBytes: knownTotal, itemCount: names.count)
        fileProgress = FileProgress(title: l("Exporting", "正在导出", "書き出し中", "正在匯出"))
        defer {
            fileProgress = nil
            finishRun()
        }
        let accessing = directory.startAccessingSecurityScopedResource()
        defer { if accessing { directory.stopAccessingSecurityScopedResource() } }
        var completedBeforeEntry: UInt64 = 0
        var files = 0, skipped = 0
        do {
            for (index, name) in names.enumerated() {
                let entry = entryByName[name]
                let isSingleDirectory = names.count == 1 && entry?.isDirectory == true
                let expectedBytes: UInt64 = (entry?.isDirectory == false) ? (entry?.bytes ?? 0) : 0
                let entryState = CardPutRootState()
                let titleFor: @Sendable (String) -> String = { [l] item in
                    l("Exporting “\(item)”", "正在导出「\(item)」", "「\(item)」を書き出し中", "正在匯出「\(item)」")
                }
                meter.beginItem(index: index + 1, name: name)
                fileProgress = meter.snapshot(title: titleFor(name), cancellable: false)
                let destination = availableName(name, in: directory)
                let baseBytes = completedBeforeEntry
                let result = try await client.get("\(path)/\(name)", to: destination) { progress in
                    let activeName: String = if let active = progress.name, !active.isEmpty, active != "preparing", active != "copying" {
                        active
                    } else {
                        name
                    }
                    let update = entryState.record(done: progress.done, total: progress.total, activeName: activeName)
                    if isSingleDirectory, update.rootTotal > 0 {
                        meter.setTotalBytes(update.rootTotal)
                    }
                    meter.setBytesDone(baseBytes &+ update.rootDone)
                    guard update.shouldEmit else { return }
                    let snap = meter.snapshot(title: titleFor(activeName), cancellable: false)
                    Task { @MainActor [weak self] in
                        guard let self, self.fileProgress != nil else { return }
                        self.fileProgress = snap
                    }
                }
                let finalState = entryState.summary()
                completedBeforeEntry &+= max(finalState.rootDone, max(finalState.rootTotal, expectedBytes))
                meter.setBytesDone(completedBeforeEntry)
                meter.completeItem()
                fileProgress = meter.snapshot(title: titleFor(name), cancellable: false)
                files += result.files
                skipped += result.skipped
            }
            app.log.record("Card: exported \(files) files from \(path), skipped \(skipped).")
            if skipped > 0 {
                notice = Notice(title: l("Exported \(files) files, skipped \(skipped)", "导出了 \(files) 个文件，跳过了 \(skipped) 个", "\(files) 個のファイルを書き出し、\(skipped) 個をスキップしました", "匯出了 \(files) 個檔案，跳過了 \(skipped) 個"),
                                message: l("Links and special files are not copied.", "链接和特殊文件不会拷出来。", "リンクと特殊ファイルはコピーされません。", "連結和特殊檔案不會拷出來。"))
            }
        } catch {
            notice = Notice(title: l("Exporting stopped", "导出没有完成", "書き出しが完了しませんでした", "匯出沒有完成"), message: app.l.describe(error))
        }
    }

    /// "Delete": removes the selection from the card at once.
    public func deleteSelected() async {
        guard filesWritable, let client, !isBusy, let targets = listing.targets(selectedFiles) else { return }
        let path = targets.folder
        let names = targets.paths.map { String($0.dropFirst(path.count + 1)) }
        fileProgress = FileProgress(title: l("Deleting", "正在删除", "削除中", "正在刪除"))
        defer {
            fileProgress = nil
            finishRun()
        }
        do {
            try await checkBeforeFileWrite()
            for name in names { try await client.remove("\(path)/\(name)") }
            app.log.record("Card: deleted \(names.count) items in \(path).")
        } catch {
            notice = Notice(title: l("Deleting stopped", "删除没有完成", "削除が完了しませんでした", "刪除沒有完成"), message: app.l.describe(error))
        }
        await refreshFree()
        await reloadFolder()
    }
}

/// Errors of the card page's own checks.
public enum CardPageError: Error, Equatable, LocalizedError {
    /// `check` found problems before a write: nothing is changed.
    case dataErrors
    /// `check` found problems after a write.
    case checkFailed([String])
    /// The image's system does not apply changes from a computer.
    case imageWithoutInbox
    /// Staging a split-asset package into the inbox requires Gizlet OS with inbox schema 2.
    case inboxUpgradeRequired
    /// Staging individual DLC `asset_add`/`asset_remove` operations into the inbox requires Gizlet OS with inbox schema 3.
    case inboxUpgradeRequiredV3
    /// The apps chosen for a new card do not fit on it by this many bytes; nothing was written.
    case notEnoughSpace(UInt64)

    public var errorDescription: String? {
        switch self {
        case .dataErrors: "The data partition has errors; the desktop does not change it"
        case .checkFailed(let problems): "The data partition check failed: \(problems.joined(separator: "; "))"
        case .imageWithoutInbox: "This image's system does not take apps from a computer; Gizlet OS 0.5.0 or later does"
        case .inboxUpgradeRequired: "This card's Gizlet OS does not support split-asset packages in the inbox yet; update Gizlet OS first"
        case .inboxUpgradeRequiredV3: "This card's Gizlet OS does not support individual expansion pack changes in the inbox yet; update Gizlet OS first"
        case .notEnoughSpace(let missing): "The chosen apps do not fit on this card: \(missing) bytes short"
        }
    }
}

/// Thread-safe progress accumulator for a single `gizlet-card` `put` or `get` call, tracking
/// high-water bytes, filename transitions, and a 100 ms UI throttle.
private final class CardPutRootState: @unchecked Sendable {
    private let lock = NSLock()
    private var rootDone: UInt64 = 0
    private var rootTotal: UInt64 = 0
    private var lastName: String?
    private var distinctNames = 0
    private var lastEmit: TimeInterval = 0

    struct Update {
        var rootDone: UInt64
        var rootTotal: UInt64
        var nameChanged: Bool
        var distinctNames: Int
        var shouldEmit: Bool
    }

    func record(done: UInt64, total: UInt64, activeName: String) -> Update {
        lock.withLock {
            if done > rootDone { rootDone = done }
            if total > rootTotal { rootTotal = total }
            let changed = lastName != activeName
            if changed {
                lastName = activeName
                distinctNames += 1
            }
            let now = ProcessInfo.processInfo.systemUptime
            let force = changed || (rootTotal > 0 && rootDone >= rootTotal)
            let emit = force || lastEmit == 0 || now - lastEmit >= 0.1
            if emit { lastEmit = now }
            return Update(rootDone: rootDone, rootTotal: rootTotal, nameChanged: changed, distinctNames: distinctNames, shouldEmit: emit)
        }
    }

    func summary() -> (rootDone: UInt64, rootTotal: UInt64, distinctNames: Int) {
        lock.withLock { (rootDone, rootTotal, distinctNames) }
    }
}
