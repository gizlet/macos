import Foundation
import Observation

/// Runs one operation at a time: a caller while it runs waits for that run,
/// and gets its result, instead of starting another. Closing a card goes
/// through one, so a second close never races the first.
@MainActor @Observable
public final class SingleFlight {
    private var running: Task<Void, Error>?

    public init() {}

    public var isRunning: Bool { running != nil }

    public func run(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        if let running {
            try await running.value
            return
        }
        // The task cannot start before it is recorded: both run on the main actor,
        // and nothing suspends in between. It clears itself the moment it ends.
        let task = Task { @MainActor [weak self] in
            defer { self?.running = nil }
            try await operation()
        }
        running = task
        try await task.value
    }
}

/// When the opened card is closed after the TF Card page is left: at once
/// when nothing is running, else as soon as the running operation ends, so
/// the helper, the raw descriptor and the blocked mounts never outlive the page.
public struct DeferredCardClose: Equatable, Sendable {
    public private(set) var pending = false

    public init() {}

    /// The page was left; true when the card is to be closed now.
    public mutating func pageLeft(busy: Bool) -> Bool {
        pending = busy
        return !busy
    }

    /// The page was opened again before the operation ended: the card stays open.
    public mutating func pageOpened() {
        pending = false
    }

    /// An operation ended; true when the card is to be closed now.
    public mutating func operationEnded(busy: Bool, onPage: Bool) -> Bool {
        guard pending, !busy else { return false }
        pending = false
        return !onPage
    }
}

/// The folder the file browser shows and what it lists. Moving to another
/// folder clears the entries at once; a listing counts only for the folder it
/// was asked for, the newest asking; and actions act on the folder the entries
/// came from, never one moved to since.
public struct CardFolderListing: Equatable, Sendable {
    /// The folder shown, relative to the data partition.
    public private(set) var path: String?
    public private(set) var entries: [CardFileEntry] = []
    /// The folder `entries` were listed from; nil while a listing is pending.
    public private(set) var listedPath: String?
    private var request = 0

    public init() {}

    /// Whether the entries are the shown folder's, so actions may use them.
    public var isReady: Bool { path != nil && listedPath == path }

    /// Shows `path`, without entries until its listing arrives; returns the
    /// token that listing is applied with.
    public mutating func show(_ path: String?) -> Int {
        self.path = path
        entries = []
        listedPath = nil
        request += 1
        return request
    }

    /// Applies a listing asked for with `token`; false, changing nothing, when
    /// another folder or a newer listing was asked for since.
    @discardableResult
    public mutating func apply(_ entries: [CardFileEntry], token: Int) -> Bool {
        guard token == request, let path else { return false }
        self.entries = entries
        listedPath = path
        return true
    }

    /// Whether `token` is the newest listing asked for.
    public func isCurrent(_ token: Int) -> Bool { token == request }

    /// A listing that failed: the folder stays without entries.
    public mutating func fail(token: Int) {
        guard token == request else { return }
        entries = []
        listedPath = nil
    }

    /// The full paths of the selected entries in the folder they were listed
    /// from; nil while that is not the folder shown.
    public func targets(_ selection: Set<String>) -> (folder: String, paths: [String])? {
        guard isReady, let folder = listedPath else { return nil }
        let names = entries.map(\.name).filter(selection.contains)
        guard !names.isEmpty else { return nil }
        return (folder, names.map { "\(folder)/\($0)" })
    }

    /// The subfolder `entry` opens, when it is a folder of this listing.
    public func subfolder(_ entry: CardFileEntry) -> String? {
        guard isReady, let folder = listedPath, entry.isDirectory, entries.contains(entry) else { return nil }
        return "\(folder)/\(entry.name)"
    }
}

/// Stop for a running card write. It is honoured right before every step
/// that changes the card, so Stop pressed while a write is still preparing
/// writes nothing at all.
public final class CardStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var changed = false

    public init() {}

    public func stop() { lock.withLock { stopped = true } }

    public var isStopped: Bool { lock.withLock { stopped } }

    /// Whether a step that changes the card has started.
    public var changedCard: Bool { lock.withLock { changed } }

    /// Called right before a step that changes the card: throws once Stop was pressed.
    public func checkpoint() throws {
        try lock.withLock {
            if stopped { throw FlashError.cancelled }
            changed = true
        }
    }
}

/// Why an opened card can only be viewed.
public enum CardReadOnlyReason: Equatable, Sendable {
    /// A desktop write was cut short: the handheld repairs it at its next start.
    case interrupted
    /// The data partition has errors, as `open` or a `check` this session found.
    case errors
    case writeProtected
    /// A write changed the card and then could not be read back, so what it
    /// holds is not known: read-only until it is opened again.
    case stateUnknown
}

/// What this session knows of the data partition's health. A `check` that
/// finds problems makes the card read-only for the rest of the session; a
/// later check that passes does not lift it.
public struct CardHealth: Equatable, Sendable {
    public var state: CardOpenState
    public private(set) var problems: [String]?
    /// Whether a check passed in this session, with none failing.
    public private(set) var checked = false
    /// Set when the card could not be read back after a write changed it.
    public private(set) var stateUnknown = false

    public init(state: CardOpenState) {
        self.state = state
    }

    /// The card could not be read back after a write that changed it.
    public mutating func markStateUnknown() {
        stateUnknown = true
        checked = false
    }

    public mutating func record(_ check: CardCheck) {
        if check.ok {
            checked = problems == nil && !stateUnknown
        } else {
            problems = (problems ?? []) + (check.problems.isEmpty ? ["the check failed"] : check.problems)
            checked = false
        }
    }

    public var readOnly: CardReadOnlyReason? {
        switch state.state {
        case "interrupted": return .interrupted
        case "errors": return .errors
        default: break
        }
        if problems != nil { return .errors }
        if stateUnknown { return .stateUnknown }
        return state.writable ? nil : .writeProtected
    }
}

/// What a new card holds after `gizlet-card grow`, worked out from the image
/// before the card is erased:
/// - Legacy images (without `storage-v2`): partition 3 grows to the last whole
///   MiB of the card (3-partition layout).
/// - `storage-v2` images: partition 3 grows only to `targetP3MiB(diskBytes:)`
///   (1.5 / 2 / 4 GiB), and partition 4 (exFAT `GIZLETDATA`) fills the remainder
///   of the card when at least 512 MiB remain.
public enum CardGrowth {
    /// Minimum size of partition 4 (`GIZLETDATA` exFAT) on a `storage-v2` card: 512 MiB.
    public static let minimumUserDataBytes: UInt64 = 512 << 20

    /// Planned partition 3 and partition 4 geometry for a `storage-v2` fresh flash.
    public struct StorageV2Plan: Equatable, Sendable {
        public var p3StartSector: UInt64
        public var p3Sectors: UInt64
        public var p4StartSector: UInt64?
        public var p4Sectors: UInt64?

        public var p3Bytes: UInt64 { p3Sectors * CardLayout.sectorSize }
        public var p4StartBytes: UInt64? { p4StartSector.map { $0 * CardLayout.sectorSize } }
        public var p4Bytes: UInt64? { p4Sectors.map { $0 * CardLayout.sectorSize } }
        public var createsUserDataPartition: Bool { p4StartSector != nil && p4Sectors != nil }
    }

    /// Target size (in MiB) of ext4 partition 3 (`/var/lib/gizlet`) on a fresh `storage-v2` card:
    /// - `< 10 GiB` -> 1536 MiB (1.5 GiB)
    /// - `< 24 GiB` -> 2048 MiB (2.0 GiB)
    /// - `>= 24 GiB` -> 4096 MiB (4.0 GiB)
    public static func targetP3MiB(diskBytes: UInt64) -> UInt64 {
        if diskBytes < (10 << 30) { return 1536 }
        if diskBytes < (24 << 30) { return 2048 }
        return 4096
    }

    /// Target size (in bytes) of ext4 partition 3 on a fresh `storage-v2` card.
    public static func targetP3Bytes(diskBytes: UInt64) -> UInt64 {
        targetP3MiB(diskBytes: diskBytes) << 20
    }

    /// Computes capped partition 3 and 1 MiB-aligned partition 4 sectors for a `storage-v2` card.
    /// Falls back to full-disk partition 3 (without partition 4) if fewer than 512 MiB remain.
    public static func storageV2Plan(p3StartSector: UInt64, p3Sectors: UInt64, diskBytes: UInt64) -> StorageV2Plan {
        let diskSectors = diskBytes / CardLayout.sectorSize
        let alignedDiskEnd = min((diskSectors / 2048) * 2048, 0xFFFF_FFFF)
        let targetSectors = targetP3Bytes(diskBytes: diskBytes) / CardLayout.sectorSize
        let candidateP3 = max(p3Sectors, targetSectors)
        let p4Start = ((p3StartSector + candidateP3 + 2047) / 2048) * 2048
        if alignedDiskEnd > p4Start {
            let p4Sectors = alignedDiskEnd - p4Start
            if p4Sectors * CardLayout.sectorSize >= minimumUserDataBytes {
                return StorageV2Plan(
                    p3StartSector: p3StartSector,
                    p3Sectors: candidateP3,
                    p4StartSector: p4Start,
                    p4Sectors: p4Sectors
                )
            }
        }
        let fallbackP3 = grownSectors(start: p3StartSector, sectors: p3Sectors, diskBytes: diskBytes)
        return StorageV2Plan(p3StartSector: p3StartSector, p3Sectors: fallbackP3, p4StartSector: nil, p4Sectors: nil)
    }

    /// Computes the `storage-v2` partition plan from an image file and target disk size,
    /// returning `nil` if the image is not a Gizlet OS image or lacks `storage-v2` in `p1/features`.
    public static func storageV2Plan(image: URL, diskBytes: UInt64) throws -> StorageV2Plan? {
        let handle = try FileHandle(forReadingFrom: image)
        defer { try? handle.close() }
        let read: (UInt64, Int) throws -> Data = { offset, count in
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
        guard let layout = try? CardLayout.read(read) else { return nil }
        let featuresData = try? FATRootReader.file("features", partitionStart: layout.bootStart,
                                                   partitionBytes: layout.bootBytes, limit: 64 << 10, read: read)
        guard BootInfo.features(featuresData).contains(BootInfo.storageV2) else { return nil }
        return storageV2Plan(p3StartSector: layout.dataStart / CardLayout.sectorSize,
                             p3Sectors: layout.dataBytes / CardLayout.sectorSize,
                             diskBytes: diskBytes)
    }

    /// The user-accessible free bytes a card of `diskBytes` has once `image` is written
    /// to it and partitioned:
    /// - For `storage-v2` images (when p4 fits >= 512 MiB): exFAT `GIZLETDATA` p4 free bytes.
    /// - For legacy images (or tiny disks without p4): grown ext4 p3 free bytes.
    /// Nil unless the image is laid out as a Gizlet OS card.
    public static func freeBytes(image: URL, diskBytes: UInt64) throws -> UInt64? {
        let handle = try FileHandle(forReadingFrom: image)
        defer { try? handle.close() }
        let read: (UInt64, Int) throws -> Data = { offset, count in
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
        guard let layout = try? CardLayout.read(read) else { return nil }
        let featuresData = try? FATRootReader.file("features", partitionStart: layout.bootStart,
                                                   partitionBytes: layout.bootBytes, limit: 64 << 10, read: read)
        let isStorageV2 = BootInfo.features(featuresData).contains(BootInfo.storageV2)
        if isStorageV2 {
            let plan = storageV2Plan(p3StartSector: layout.dataStart / CardLayout.sectorSize,
                                     p3Sectors: layout.dataBytes / CardLayout.sectorSize,
                                     diskBytes: diskBytes)
            if let p4Sectors = plan.p4Sectors {
                return ExFATFormatter.freeBytes(sectors: p4Sectors)
            }
            let superblock = try read(layout.dataStart + 1024, 1024)
            return freeBytesAfterGrowing(superblock: superblock, sectors: plan.p3Sectors)
        }
        let superblock = try read(layout.dataStart + 1024, 1024)
        let sectors = grownSectors(start: layout.dataStart / CardLayout.sectorSize,
                                   sectors: layout.dataBytes / CardLayout.sectorSize,
                                   diskBytes: diskBytes)
        return freeBytesAfterGrowing(superblock: superblock, sectors: sectors)
    }

    /// The free bytes in ext4 partition 3 (`/var/lib/gizlet`) after growing on a card of
    /// `diskBytes` (capped to `targetP3MiB` for `storage-v2` images when p4 fits, or full-disk
    /// for legacy images). Nil unless the image is laid out as a Gizlet OS card.
    public static func systemFreeBytes(image: URL, diskBytes: UInt64) throws -> UInt64? {
        let handle = try FileHandle(forReadingFrom: image)
        defer { try? handle.close() }
        let read: (UInt64, Int) throws -> Data = { offset, count in
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
        guard let layout = try? CardLayout.read(read) else { return nil }
        let featuresData = try? FATRootReader.file("features", partitionStart: layout.bootStart,
                                                   partitionBytes: layout.bootBytes, limit: 64 << 10, read: read)
        let isStorageV2 = BootInfo.features(featuresData).contains(BootInfo.storageV2)
        let p3Sectors: UInt64
        if isStorageV2 {
            p3Sectors = storageV2Plan(p3StartSector: layout.dataStart / CardLayout.sectorSize,
                                      p3Sectors: layout.dataBytes / CardLayout.sectorSize,
                                      diskBytes: diskBytes).p3Sectors
        } else {
            p3Sectors = grownSectors(start: layout.dataStart / CardLayout.sectorSize,
                                     sectors: layout.dataBytes / CardLayout.sectorSize,
                                     diskBytes: diskBytes)
        }
        let superblock = try read(layout.dataStart + 1024, 1024)
        return freeBytesAfterGrowing(superblock: superblock, sectors: p3Sectors)
    }

    /// Partition 3's sectors after growing, on a card of `diskBytes`.
    /// When `targetBytes` is given, caps growth to the 1 MiB-aligned sector count of `targetBytes`.
    public static func grownSectors(start: UInt64, sectors: UInt64, diskBytes: UInt64,
                                    targetBytes: UInt64? = nil) -> UInt64 {
        let disk = diskBytes / 512
        let aligned = disk / 2048 * 2048
        if let targetBytes {
            let maxEnd = min(aligned, 0xFFFF_FFFF)
            guard maxEnd > start else { return sectors }
            let targetSectors = (targetBytes / 512) / 2048 * 2048
            let capped = min(maxEnd - start, targetSectors)
            return max(capped, sectors)
        }
        guard aligned > start, disk > start + sectors + 2048 else { return sectors }
        let grown = min(aligned - start, 0xFFFF_FFFF - start)
        return max(grown, sectors)
    }

    /// What `gizlet-card open` will report free (`free_bytes`, the handheld's
    /// `statvfs` `f_bavail`) in the image's data filesystem once grown to
    /// `sectors`, counted low: its free blocks now, plus each new block group's
    /// blocks less an inode table, two bitmaps and two blocks for a superblock
    /// and descriptor copy, less one more group's metadata for a last group too
    /// small to keep; then less the reserved blocks, which growing scales with
    /// the filesystem, and the kernel's own reserve (2% of the blocks, at most
    /// 4096). Nil unless `superblock` is an ext4 superblock.
    public static func freeBytesAfterGrowing(superblock sb: Data, sectors: UInt64) -> UInt64? {
        guard sb.count >= 1024, sb.u16(0x38) == 0xEF53 else { return nil }
        let blockSize = UInt64(1024) << UInt64(min(sb.u32(0x18), 6))
        let wide = sb.u32(0x60) & 0x80 != 0
        let blocks = UInt64(sb.u32(0x04)) | (wide ? UInt64(sb.u32(0x150)) << 32 : 0)
        let reserved = UInt64(sb.u32(0x08)) | (wide ? UInt64(sb.u32(0x154)) << 32 : 0)
        var free = UInt64(sb.u32(0x0C)) | (wide ? UInt64(sb.u32(0x158)) << 32 : 0)
        let perGroup = UInt64(sb.u32(0x20))
        let tableBlocks = (UInt64(sb.u32(0x28)) * UInt64(sb.u16(0x58)) + blockSize - 1) / blockSize
        guard blocks > 0 else { return nil }
        var total = blocks
        let target = sectors * 512 / blockSize
        if perGroup > 0, target > blocks {
            let added = target - blocks
            let groups = (added + perGroup - 1) / perGroup
            let overhead = groups * (tableBlocks + 4) + tableBlocks + 54
            free += added > overhead ? added - overhead : 0
            total = target
        }
        let scaledReserve = (reserved * total + blocks - 1) / blocks
        let kernelReserve = min((total * 2 + 99) / 100, 4096)
        let unavailable = scaledReserve + kernelReserve
        return (free > unavailable ? free - unavailable : 0) * blockSize
    }
}

// MARK: Update System

/// Why "Update System…" cannot start now. The page says it in a notice and
/// logs it: a click is never ignored without a word.
public enum SystemUpdateRefusal: Equatable, Sendable {
    /// Another write, copy, opening or close is running.
    case busy
    /// A system update is being prepared already.
    case preparing
    /// The disk may not be written (`diskProblem` says why).
    case diskProblem(String)
    /// It is not a Gizlet OS card, so there is no system to update.
    case notGizletCard
    /// The newest image is being looked for or downloaded: the update waits
    /// for it rather than write an older one.
    case imageComing(CardImageWork)
    /// No Gizlet OS image is downloaded to write.
    case noImage
    /// The opened card can only be viewed.
    case readOnly(CardReadOnlyReason)

    /// The first reason an update of a card cannot start, in the order the
    /// user can do something about it; nil when it can.
    public static func check(busy: Bool, preparing: Bool = false, diskProblem: String?, isGizletCard: Bool,
                             imageWork: CardImageWork? = nil, hasImage: Bool, readOnly: CardReadOnlyReason?) -> SystemUpdateRefusal? {
        if preparing { return .preparing }
        if busy { return .busy }
        if let diskProblem { return .diskProblem(diskProblem) }
        if !isGizletCard { return .notGizletCard }
        if let imageWork { return .imageComing(imageWork) }
        if !hasImage { return .noImage }
        if let readOnly { return .readOnly(readOnly) }
        return nil
    }
}

// MARK: The card page's image

/// What the TF Card page is doing about its image now.
public enum CardImageWork: Equatable, Sendable {
    /// Asking the Gizlet site for the newest release.
    case checking
    /// Downloading the image of this release, or its system update.
    case downloading(String)
}

/// What the TF Card page does about the Gizlet OS image it writes, once it has
/// asked the Gizlet site for the newest release. It never needs a visit to
/// Updates: a missing or older image, and its release's system update, are
/// downloaded; offline, the image already on this Mac is used.
public enum CardImagePlan: Equatable, Sendable {
    /// The image on this Mac is the newest, and its system update is here too.
    case current(String)
    /// The image on this Mac is the newest; its system update is still to download.
    case downloadSystem(String)
    /// The newest release's image is missing or newer than the one on this Mac.
    case downloadImage(String)
    /// The newest release is not known (offline, or the site failed): the image
    /// on this Mac, if any, is used.
    case offline(cached: String?)

    /// `cached` is the image on this Mac, `cachedHasSystem` whether its
    /// release's system update is here too, and `newest` the newest release's
    /// image for the board, nil when the site could not say.
    public static func decide(cached: String?, cachedHasSystem: Bool, newest: String?) -> CardImagePlan {
        guard let newest, let newer = OSReleaseVersion(newest) else { return .offline(cached: cached) }
        guard let cached, let local = OSReleaseVersion(cached), local >= newer else { return .downloadImage(newest) }
        return cachedHasSystem ? .current(cached) : .downloadSystem(cached)
    }
}

// MARK: Files tab

/// What the Files tab shows where its list of files goes.
public enum CardFilesContent: Equatable, Sendable {
    /// The card lists no profiles: the handheld has not made one yet.
    case noProfiles
    /// A profile is being chosen or its folder listed.
    case loading
    /// The folder could not be listed.
    case failed(String)
    case empty
    case entries
}

/// Why a file action is off, for its tooltip.
public enum CardFileActionBlock: Equatable, Sendable {
    case noProfile
    case readOnly(CardReadOnlyReason)
    /// The card's system is older than Gizlet OS 0.5.0: files are not written to it until it is updated.
    case olderSystem
    case busy
    case loading
    case nothingSelected
}

/// The Files tab's choices: which profile to show, what to show, and why an action is off.
public enum CardFiles {
    /// The profile to show when the tab appears: the first one, unless one of
    /// the card's profiles is shown already; nil when nothing needs choosing.
    public static func profileToSelect(_ profiles: [CardProfile], selected: String?) -> String? {
        if let selected, profiles.contains(where: { $0.id == selected }) { return nil }
        return profiles.first?.id
    }

    public static func content(profiles: [CardProfile], selected: String?, listingReady: Bool, entryCount: Int, error: String?) -> CardFilesContent {
        guard !profiles.isEmpty else { return .noProfiles }
        guard let selected, profiles.contains(where: { $0.id == selected }) else { return .loading }
        if let error { return .failed(error) }
        guard listingReady else { return .loading }
        return entryCount == 0 ? .empty : .entries
    }

    /// Why Add Files… is off; nil when it is on.
    public static func addBlock(hasProfile: Bool, readOnly: CardReadOnlyReason?, supportsInbox: Bool, busy: Bool, listingReady: Bool) -> CardFileActionBlock? {
        if !hasProfile { return .noProfile }
        if let readOnly { return .readOnly(readOnly) }
        if !supportsInbox { return .olderSystem }
        if busy { return .busy }
        if !listingReady { return .loading }
        return nil
    }

    /// Why Delete is off; nil when it is on.
    public static func deleteBlock(hasProfile: Bool, readOnly: CardReadOnlyReason?, supportsInbox: Bool, busy: Bool, listingReady: Bool, selected: Int) -> CardFileActionBlock? {
        if let block = addBlock(hasProfile: hasProfile, readOnly: readOnly, supportsInbox: supportsInbox, busy: busy, listingReady: listingReady) { return block }
        return selected == 0 ? .nothingSelected : nil
    }

    /// Why Export To… is off; nil when it is on. Older and read-only cards can be copied from.
    public static func exportBlock(hasProfile: Bool, busy: Bool, listingReady: Bool, selected: Int) -> CardFileActionBlock? {
        if !hasProfile { return .noProfile }
        if busy { return .busy }
        if !listingReady { return .loading }
        return selected == 0 ? .nothingSelected : nil
    }
}

// MARK: Changes on the card

/// What the row of a change says. A change made on the page is not on the card
/// until Write Changes. A service or system update the card's plan already
/// holds waits there for the handheld's next start, and says that instead. An
/// app change an earlier version left in the plan is not done yet: this Mac
/// does it at the next write (contract §6), and the page offers to do it now.
public struct CardChangeTag: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case install
        case update(to: String)
        case uninstall
        case assetAdd(String)
        case assetRemove(String)
        case system(String)
    }

    public enum State: Equatable, Sendable {
        /// Made on the page, not written yet.
        case edit
        /// A service or system update in the card's plan, for the handheld's next start.
        case onCard
        /// An app change an earlier version left in the card's plan, which the next write does.
        case inInbox
    }

    public var action: Action
    public var state: State

    public init(action: Action, state: State) {
        self.action = action
        self.state = state
    }

    /// The tag of `change`. `written` is what the card's plan holds; a change
    /// made over one of them (another version, say) is not written yet.
    /// `installed` says its package is on the card, which makes an install an update.
    /// `appsDirect` says this Mac installs the card's apps (`CardWrite.appsDirect`);
    /// otherwise an app change in the plan waits for the handheld, as a service does.
    public static func of(_ change: CardChange, written: [CardChange], installed: Bool, appsDirect: Bool = true) -> CardChangeTag {
        let action: Action
        switch change {
        case .uninstall: action = .uninstall
        case .install(let package): action = installed ? .update(to: package.version) : .install
        case .assetAdd(_, let asset): action = .assetAdd(asset.name)
        case .assetRemove(_, let name): action = .assetRemove(name)
        case .system(let stage): action = .system(stage.tag)
        }
        let state: State = !written.contains(change) ? .edit : change.isDirect(appsDirect: appsDirect) ? .inInbox : .onCard
        return CardChangeTag(action: action, state: state)
    }
}

/// The changes waiting on a card, when the page should say so.
public enum CardWaiting {
    /// How many services and system updates the card's plan holds for the
    /// handheld: nil when the page has changes of its own, when there are
    /// none, or when the handheld's results are of this plan, which it has
    /// run already. App changes are not counted on a card whose apps this Mac
    /// installs (`appsDirect`): it does them.
    public static func count(written: [CardChange], modified: Bool, planID: String?, resultsPlan: String?, appsDirect: Bool = true) -> Int? {
        let forHandheld = written.filter { !$0.isDirect(appsDirect: appsDirect) }
        guard !modified, !forHandheld.isEmpty else { return nil }
        if let planID, resultsPlan == planID { return nil }
        return forHandheld.count
    }

    /// The app changes an earlier version left in the card's plan that the
    /// page still has, which a write with no other edits can do now. None on a
    /// card whose apps go through the inbox: they wait for the handheld.
    public static func inboxApps(changes: [CardChange], written: [CardChange], appsDirect: Bool = true) -> [CardChange] {
        changes.filter { $0.isDirect(appsDirect: appsDirect) && written.contains($0) }
    }
}
