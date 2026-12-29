import DiskArbitration
import Foundation
import IOKit

/// A volume on a disk, as Disk Arbitration describes it.
public struct VolumeInfo: Equatable, Hashable, Sendable {
    public var bsdName: String
    public var name: String?
    public var kind: String?
    public var mountPoint: URL?
}

/// What tells one inserted medium from another: the same card put back in, or
/// another one, appears again with a new appearance time.
public struct DiskIdentity: Equatable, Hashable, Sendable {
    public var bsdName: String
    public var appearanceTime: Double
    public var size: UInt64
    public var mediaName: String?
}

/// A whole disk and its volumes.
public struct DiskInfo: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { bsdName }
    public var bsdName: String
    public var mediaName: String?
    public var vendor: String?
    public var model: String?
    public var size: UInt64
    public var blockSize: Int
    public var isRemovable: Bool
    public var isEjectable: Bool
    public var isInternal: Bool
    public var isWritable: Bool
    public var protocolName: String?
    public var isVirtual: Bool
    public var isSynthesized: Bool
    public var appearanceTime: Double
    public var volumes: [VolumeInfo]

    public var identity: DiskIdentity {
        DiskIdentity(bsdName: bsdName, appearanceTime: appearanceTime, size: size, mediaName: mediaName)
    }

    public var displayName: String {
        let parts = [vendor, model].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? (mediaName ?? bsdName) : parts.joined(separator: " ")
    }

    public var volumeNames: [String] { volumes.compactMap(\.name).filter { !$0.isEmpty } }

    /// Disks over 256 GB are rarely TF cards; confirming one takes typing its name.
    public var isUnusuallyLarge: Bool { size > 256_000_000_000 }

    public var rawDevicePath: String { "/dev/r\(bsdName)" }
}

/// Why a disk may not be written; nil when it may.
public func diskProblem(_ disk: DiskInfo, protected: Set<String>, allowDiskImages: Bool = false) -> String? {
    guard disk.bsdName.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil else { return "not a whole disk" }
    if protected.contains(disk.bsdName) { return "the system disk or the disk Gizlet runs from" }
    if disk.isSynthesized { return "an APFS container" }
    if disk.isVirtual && !allowDiskImages { return "a disk image" }
    if disk.isInternal && !disk.isRemovable { return "an internal disk" }
    if !disk.isRemovable && !disk.isEjectable { return "not removable" }
    if !disk.isWritable { return "write-protected" }
    if disk.size < 512 << 20 { return "smaller than the image" }
    return nil
}

/// The whole disks behind the volumes that must never be written: the startup
/// volume and its data volume, every physical store of their APFS container,
/// and the disks that hold the running app and the launcher's data.
public func protectedDisks(extraPaths: [URL] = []) -> Set<String> {
    var result = Set<String>()
    guard let session = DASessionCreate(kCFAllocatorDefault) else { return result }
    let paths = ["/", "/System/Volumes/Data", NSHomeDirectory()] + extraPaths.map(\.path)
    for path in paths {
        var stats = statfs()
        guard statfs(path, &stats) == 0 else { continue }
        let device = withUnsafePointer(to: &stats.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard device.hasPrefix("/dev/"), let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, String(device.dropFirst(5))),
              let whole = DADiskCopyWholeDisk(disk), let name = DADiskGetBSDName(whole).map({ String(cString: $0) }) else { continue }
        result.insert(name)
        result.formUnion(physicalStores(of: whole))
    }
    return result
}

/// The whole physical disks an APFS (or other synthesized) disk is built on,
/// found by walking the I/O Registry up from its media.
func physicalStores(of disk: DADisk) -> Set<String> {
    var result = Set<String>()
    let media = DADiskCopyIOMedia(disk)
    guard media != IO_OBJECT_NULL else { return result }
    defer { IOObjectRelease(media) }
    var queue: [io_registry_entry_t] = [media]
    IOObjectRetain(media)
    var visited = 0
    while let entry = queue.popLast(), visited < 64 {
        visited += 1
        defer { IOObjectRelease(entry) }
        if IOObjectConformsTo(entry, "IOMedia") != 0,
           let whole = IORegistryEntryCreateCFProperty(entry, "Whole" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool, whole,
           let name = IORegistryEntryCreateCFProperty(entry, "BSD Name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
            result.insert(name)
        }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetParentIterator(entry, kIOServicePlane, &iterator) == KERN_SUCCESS else { continue }
        while case let parent = IOIteratorNext(iterator), parent != IO_OBJECT_NULL {
            queue.append(parent)
        }
        IOObjectRelease(iterator)
    }
    return result
}

/// Whether a disk's media sits on an APFS container, which makes it synthesized.
func isSynthesized(_ disk: DADisk) -> Bool {
    let media = DADiskCopyIOMedia(disk)
    guard media != IO_OBJECT_NULL else { return false }
    defer { IOObjectRelease(media) }
    var parent: io_registry_entry_t = 0
    guard IORegistryEntryGetParentEntry(media, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
    defer { IOObjectRelease(parent) }
    return IOObjectConformsTo(parent, "AppleAPFSContainer") != 0
}

/// Disk Arbitration's refusal to unmount or eject a disk: its status, what the
/// dissenting app said if it said anything, and the processes that have files
/// open on the disk's volumes, by name, as Finder names them.
public struct DiskRefusal: Error, Equatable, LocalizedError, Sendable {
    public var status: Int32
    public var reason: String?
    public var users: [String]

    public init(status: Int32, reason: String? = nil, users: [String] = []) {
        self.status = status
        self.reason = reason
        self.users = users
    }

    /// The kernel's EBUSY as Disk Arbitration passes it on (0xC010): a volume
    /// of the disk is mounted, or a file on it is open.
    public static let unixBusy = Int32(0xC000) | EBUSY

    /// Busy, which may pass in a moment: it is tried again.
    public var isBusy: Bool {
        status == Self.unixBusy || status == DAReturn(truncatingIfNeeded: kDAReturnBusy)
            || status == DAReturn(truncatingIfNeeded: kDAReturnExclusiveAccess)
    }

    /// Already unmounted: Disk Arbitration reports this when no volume is mounted.
    public var isNotMounted: Bool {
        status == DAReturn(truncatingIfNeeded: kDAReturnNotMounted)
    }

    public var statusText: String { String(format: "0x%x", UInt32(bitPattern: status)) }

    public var errorDescription: String? {
        if !users.isEmpty { return "The card is in use by \(users.joined(separator: ", ")); quit it or close its windows, then try again" }
        return "The card is in use (\(reason ?? statusText)); close any window or app using it"
    }
}

/// Tries an operation again while it fails as busy. Ejecting a card a moment
/// after it was closed races macOS reading its partitions again.
public enum BusyRetry {
    /// About five seconds in all.
    public static let ejectDelays: [TimeInterval] = [0.5, 1, 1.5, 2]
    /// Brief polite unmount retries before escalating to forced unmount (~1.5 s).
    public static let unmountDelays: [TimeInterval] = [0.25, 0.5, 0.75]
    /// Forced unmount retries if macOS background services are still draining (~3 s).
    public static let forceUnmountDelays: [TimeInterval] = [0.5, 1, 1.5]
    /// Short retries while claiming a disk with Disk Arbitration (~1 s).
    public static let claimDelays: [TimeInterval] = [0.25, 0.5]

    /// Runs `attempt`; while it throws an error `isBusy` accepts, waits the next
    /// of `delays` and runs it again. The last error is thrown. On the main
    /// actor, as Disk Arbitration's callbacks are.
    @MainActor
    public static func run<T>(delays: [TimeInterval], isBusy: (Error) -> Bool,
                              sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                              onRetry: (Error, Int) -> Void = { _, _ in },
                              _ attempt: () async throws -> T) async throws -> T {
        var next = 0
        while true {
            do {
                return try await attempt()
            } catch {
                guard next < delays.count, isBusy(error) else { throw error }
                onRetry(error, next + 1)
                try await sleep(delays[next])
                next += 1
            }
        }
    }
}

/// Unmounting one confirmed disk: tries polite unmount with brief busy retries
/// first, then escalates to forced unmount (`kDADiskUnmountOptionForce`) when
/// macOS background daemons (Spotlight `mds_stores`, `fseventsd`, QuickLook, or
/// Finder previews) hold idle references on the volume. Every attempt checks
/// the disk is still `identity` and never touches a swapped or removed card.
public enum DiskUnmount {
    /// Unmounts synthesized APFS children (if any) and then the physical disk itself,
    /// revalidating `current() == identity` before every single unmount call so a card
    /// swapped during a synthesized unmount never touches a replacement disk.
    @MainActor
    public static func unmountTargets(
        _ identity: DiskIdentity,
        synthesized: [String],
        current: () -> DiskIdentity?,
        unmountOne: (String) async throws -> Void
    ) async throws {
        for synth in synthesized {
            guard current() == identity else { throw FlashError.cardChanged }
            try await unmountOne(synth)
        }
        guard current() == identity else { throw FlashError.cardChanged }
        try await unmountOne(identity.bsdName)
    }

    @MainActor
    public static func run(
        _ identity: DiskIdentity,
        current: () -> DiskIdentity?,
        politeDelays: [TimeInterval] = BusyRetry.unmountDelays,
        forceDelays: [TimeInterval] = BusyRetry.forceUnmountDelays,
        allowForce: Bool = true,
        sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        onRetry: (Error, Int, Bool) -> Void = { _, _, _ in },
        attempt: (_ force: Bool) async throws -> Void
    ) async throws {
        do {
            try await BusyRetry.run(
                delays: politeDelays,
                isBusy: { ($0 as? DiskRefusal)?.isBusy == true },
                sleep: sleep,
                onRetry: { error, attemptNum in onRetry(error, attemptNum, false) }
            ) {
                guard current() == identity else { throw FlashError.cardChanged }
                do {
                    try await attempt(false)
                } catch let refusal as DiskRefusal where refusal.isNotMounted {
                    return
                }
            }
        } catch let refusal as DiskRefusal where refusal.isBusy && allowForce {
            onRetry(refusal, 0, true)
            try await BusyRetry.run(
                delays: forceDelays,
                isBusy: { ($0 as? DiskRefusal)?.isBusy == true },
                sleep: sleep,
                onRetry: { error, attemptNum in onRetry(error, attemptNum, true) }
            ) {
                guard current() == identity else { throw FlashError.cardChanged }
                do {
                    try await attempt(true)
                } catch let inner as DiskRefusal where inner.isNotMounted {
                    return
                }
            }
        }
    }
}

/// Ejecting one disk, tried again while busy, and never another one: every
/// attempt first checks the disk is still the one asked for.
public enum DiskEject {
    /// Runs `attempt` while `current`, the identity of the disk with that BSD
    /// name now, is `identity`. A disk gone, or another disk given its name
    /// between attempts, means the disk asked for is no longer there: nothing
    /// more is done to whatever has the name now. On the main actor, where
    /// `DiskMonitor` reads and Disk Arbitration's callbacks change what it knows.
    @MainActor
    public static func run(_ identity: DiskIdentity, current: () -> DiskIdentity?, delays: [TimeInterval],
                           sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                           onRetry: (Error, Int) -> Void = { _, _ in }, attempt: () async throws -> Void) async throws {
        try await BusyRetry.run(delays: delays, isBusy: { ($0 as? DiskRefusal)?.isBusy == true }, sleep: sleep, onRetry: onRetry) {
            guard current() == identity else { return }
            try await attempt()
        }
    }
}

/// The names of the processes with files open on the volumes mounted at `paths`.
public func processesUsing(volumes paths: [URL]) -> [String] {
    var names = Set<String>()
    for path in paths {
        let size = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path.path, UInt32(PROC_LISTPIDSPATH_PATH_IS_VOLUME), nil, 0)
        guard size > 0 else { continue }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.size + 16)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path.path, UInt32(PROC_LISTPIDSPATH_PATH_IS_VOLUME), $0.baseAddress, Int32($0.count))
        }
        for pid in pids.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size) where pid > 0 {
            var name = [CChar](repeating: 0, count: 256)
            if proc_name(pid, &name, UInt32(name.count)) > 0 { names.insert(String(cString: name)) }
        }
    }
    return names.sorted()
}

/// Watches disks as they appear, change and disappear, through Disk Arbitration
/// on the main queue, and keeps the whole disks with their volumes.
public final class DiskMonitor: @unchecked Sendable {
    public private(set) var disks: [String: DiskInfo] = [:]
    public var onChange: (([DiskInfo]) -> Void)?
    public var onDisappear: ((String) -> Void)?

    private let session: DASession
    private var known: [String: DADisk] = [:]
    private var blockedMounts = Set<String>()
    private var allowedMountPartitions = Set<String>()
    private var claimedDisks: [String: DADisk] = [:]
    private var started = false

    public init() {
        session = DASessionCreate(kCFAllocatorDefault)!
    }

    deinit {
        for disk in claimedDisks.values {
            DADiskUnclaim(disk)
        }
        claimedDisks.removeAll()
        DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    public func start() {
        guard !started else { return }
        started = true
        let context = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, { disk, context in
            Unmanaged<DiskMonitor>.fromOpaque(context!).takeUnretainedValue().appeared(disk)
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { disk, context in
            Unmanaged<DiskMonitor>.fromOpaque(context!).takeUnretainedValue().disappeared(disk)
        }, context)
        DARegisterDiskDescriptionChangedCallback(session, nil, nil, { disk, _, context in
            Unmanaged<DiskMonitor>.fromOpaque(context!).takeUnretainedValue().appeared(disk)
        }, context)
        DARegisterDiskMountApprovalCallback(session, nil, { disk, context in
            let monitor = Unmanaged<DiskMonitor>.fromOpaque(context!).takeUnretainedValue()
            guard let whole = DADiskCopyWholeDisk(disk), let name = DADiskGetBSDName(whole).map({ String(cString: $0) }),
                  monitor.blockedMounts.contains(name) else { return nil }
            if let partName = DADiskGetBSDName(disk).map({ String(cString: $0) }),
               monitor.allowedMountPartitions.contains(partName) {
                return nil
            }
            return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(kDAReturnExclusiveAccess), "Gizlet is writing this card" as CFString))
        }, context)
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    /// The current description of a whole disk, read afresh.
    public func describe(_ bsdName: String) -> DiskInfo? {
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else { return nil }
        return info(for: disk)
    }

    /// While blocked, macOS is refused when it tries to mount the disk's volumes.
    public func setMountsBlocked(_ blocked: Bool, for bsdName: String) {
        if blocked {
            blockedMounts.insert(bsdName)
        } else {
            unclaim(bsdName)
            blockedMounts.remove(bsdName)
            allowedMountPartitions = allowedMountPartitions.filter { !$0.hasPrefix(bsdName + "s") }
        }
    }

    /// Temporarily allows one specific partition (e.g. `disk4s1`) to mount while keeping the rest of its disk blocked.
    public func setMountAllowed(_ allowed: Bool, forPartition partitionBSDName: String) {
        if allowed { allowedMountPartitions.insert(partitionBSDName) } else { allowedMountPartitions.remove(partitionBSDName) }
    }

    public func mountsBlocked(_ bsdName: String) -> Bool { blockedMounts.contains(bsdName) }

    /// Claims `identity` exclusively with Disk Arbitration (best-effort) so macOS will not
    /// probe or run `fsck` on it while authorization or raw disk writes are in progress.
    @MainActor
    public func claim(_ identity: DiskIdentity) async {
        let bsdName = identity.bsdName
        guard claimedDisks[bsdName] == nil else { return }
        guard describe(bsdName)?.identity == identity,
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else { return }
        let releaseContext = Unmanaged.passUnretained(self).toOpaque()
        do {
            try await BusyRetry.run(delays: BusyRetry.claimDelays, isBusy: { ($0 as? DiskRefusal)?.isBusy == true }) {
                guard describe(bsdName)?.identity == identity else { throw FlashError.cardChanged }
                try await callback { context, done in
                    DADiskClaim(disk, DADiskClaimOptions(kDADiskClaimOptionDefault), { claimed, rawContext in
                        let monitor = Unmanaged<DiskMonitor>.fromOpaque(rawContext!).takeUnretainedValue()
                        if let name = DADiskGetBSDName(claimed).map({ String(cString: $0) }),
                           monitor.claimedDisks[name] != nil {
                            return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(kDAReturnExclusiveAccess), "Gizlet is using this card" as CFString))
                        }
                        return nil
                    }, releaseContext, done, context)
                }
            }
            if describe(bsdName)?.identity == identity {
                claimedDisks[bsdName] = disk
            } else {
                DADiskUnclaim(disk)
            }
        } catch {
            // Claiming is best-effort defense in depth alongside mount-approval blocking.
        }
    }

    /// Releases any Disk Arbitration claim held on `bsdName`.
    public func unclaim(_ bsdName: String) {
        if let disk = claimedDisks.removeValue(forKey: bsdName) {
            DADiskUnclaim(disk)
        }
    }

    /// Synthesized whole disks (such as an APFS container on a previously Mac-formatted SD card)
    /// whose physical stores include `physicalBSDName` and never overlap any protected disk.
    private func synthesizedDisks(on physicalBSDName: String, protected: Set<String>) -> [String] {
        var result: [String] = []
        for (name, disk) in known where name != physicalBSDName && !protected.contains(name) {
            guard name.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil,
                  isSynthesized(disk) else { continue }
            let stores = physicalStores(of: disk)
            guard stores.contains(physicalBSDName), stores.isDisjoint(with: protected) else { continue }
            result.append(name)
        }
        return result.sorted()
    }

    private func unmountWholeDisk(_ bsdName: String, force: Bool) async throws {
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else { throw FlashError.cardChanged }
        let options = DADiskUnmountOptions(kDADiskUnmountOptionWhole) | (force ? DADiskUnmountOptions(kDADiskUnmountOptionForce) : 0)
        do {
            try await callback { context, done in
                DADiskUnmount(disk, options, done, context)
            }
        } catch let refusal as DiskRefusal where refusal.isNotMounted {
            return
        }
    }

    /// Unmounts `identity` (and any synthesized APFS container backed by it), retrying while
    /// busy and escalating to forced unmount if background services still hold the volume.
    @MainActor
    public func unmount(
        _ identity: DiskIdentity,
        protected: Set<String> = [],
        allowForce: Bool = true,
        onRetry: (Error, Int, Bool) -> Void = { _, _, _ in }
    ) async throws {
        let bsdName = identity.bsdName
        unclaim(bsdName)
        var usedForce = false
        do {
            try await DiskUnmount.run(
                identity,
                current: { describe(bsdName)?.identity },
                allowForce: allowForce,
                onRetry: onRetry
            ) { force in
                if force { usedForce = true }
                try await DiskUnmount.unmountTargets(
                    identity,
                    synthesized: synthesizedDisks(on: bsdName, protected: protected),
                    current: { describe(bsdName)?.identity }
                ) { target in
                    try await unmountWholeDisk(target, force: force)
                }
            }
            if usedForce {
                // Give the kernel a brief moment to finish tearing down evicted vnodes
                // before opening `/dev/rdiskN` with O_RDWR.
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        } catch var refusal as DiskRefusal {
            refusal.users = processesUsing(volumes: describe(bsdName)?.volumes.compactMap(\.mountPoint) ?? [])
            throw refusal
        }
    }

    @MainActor
    public func unmount(_ bsdName: String) async throws {
        guard let info = describe(bsdName) else { throw FlashError.cardChanged }
        try await unmount(info.identity)
    }

    /// Mounts one specific partition on `identity`, waiting briefly while macOS re-probes a freshly written MBR.
    @MainActor
    public func mountPartition(_ partitionBSDName: String, for identity: DiskIdentity,
                               expectedVolumeName: String? = nil, timeout: TimeInterval = 15) async throws -> URL {
        guard partitionBSDName.hasPrefix(identity.bsdName + "s") else { throw FlashError.cardChanged }
        let deadline = Date().addingTimeInterval(timeout)
        var lastError: Error?
        while true {
            guard describe(identity.bsdName)?.identity == identity else { throw FlashError.cardChanged }
            if let partDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, partitionBSDName) {
                if let details = DADiskCopyDescription(partDisk) as? [CFString: Any],
                   let mountURL = details[kDADiskDescriptionVolumePathKey] as? URL {
                    let volumeName = details[kDADiskDescriptionVolumeNameKey] as? String
                    if let expectedVolumeName, volumeName?.caseInsensitiveCompare(expectedVolumeName) != .orderedSame {
                        throw FlashError.updateBootFilesInvalid("Mounted partition \(partitionBSDName) is not \(expectedVolumeName).")
                    }
                    return mountURL
                }
                do {
                    try await callback { context, done in
                        DADiskMount(partDisk, nil, DADiskMountOptions(kDADiskMountOptionDefault), done, context)
                    }
                    if let details = DADiskCopyDescription(partDisk) as? [CFString: Any],
                       let mountURL = details[kDADiskDescriptionVolumePathKey] as? URL {
                        let volumeName = details[kDADiskDescriptionVolumeNameKey] as? String
                        if let expectedVolumeName, volumeName?.caseInsensitiveCompare(expectedVolumeName) != .orderedSame {
                            throw FlashError.updateBootFilesInvalid("Mounted partition \(partitionBSDName) is not \(expectedVolumeName).")
                        }
                        return mountURL
                    }
                } catch let refusal as DiskRefusal {
                    lastError = refusal
                }
            }
            if Date() >= deadline {
                throw lastError ?? FlashError.disk("Could not mount \(partitionBSDName)")
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    /// Unmounts one specific partition, retrying while Disk Arbitration reports busy and falling
    /// back to a forced unmount if background services still hold it.
    @MainActor
    public func unmountPartition(_ partitionBSDName: String,
                                 retryDelays: [TimeInterval] = BusyRetry.ejectDelays) async throws {
        do {
            try await BusyRetry.run(delays: retryDelays, isBusy: { ($0 as? DiskRefusal)?.isBusy == true }) {
                guard let partDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, partitionBSDName) else { return }
                if let details = DADiskCopyDescription(partDisk) as? [CFString: Any],
                   details[kDADiskDescriptionVolumePathKey] == nil {
                    return
                }
                do {
                    try await callback { context, done in
                        DADiskUnmount(partDisk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), done, context)
                    }
                } catch let refusal as DiskRefusal where refusal.isNotMounted {
                    return
                }
            }
        } catch let refusal as DiskRefusal where refusal.isBusy {
            guard let partDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, partitionBSDName) else { return }
            do {
                try await callback { context, done in
                    DADiskUnmount(partDisk, DADiskUnmountOptions(kDADiskUnmountOptionForce), done, context)
                }
            } catch let inner as DiskRefusal where inner.isNotMounted {
                return
            }
        }
    }

    /// Verifies that an open directory fd belongs to the expected writable mounted partition of `expectedIdentity`.
    public static func verifyMountedPartition(_ partitionBSDName: String, expectedIdentity: DiskIdentity,
                                              expectedVolumeName: String, dirFD: Int32, mountURL: URL) -> Bool {
        var fsStat = statfs()
        guard fstatfs(dirFD, &fsStat) == 0, (fsStat.f_flags & UInt32(MNT_RDONLY)) == 0 else { return false }
        let mountedFrom = withUnsafePointer(to: &fsStat.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        let mountedOn = withUnsafePointer(to: &fsStat.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        let expectedDevice = "/dev/\(partitionBSDName)"
        let resolvedMountOn = URL(fileURLWithPath: mountedOn).resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedExpected = mountURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard mountedFrom == expectedDevice, resolvedMountOn == resolvedExpected else { return false }
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let wholeDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, expectedIdentity.bsdName),
              let wholeDesc = DADiskCopyDescription(wholeDisk) as? [CFString: Any],
              let partDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, partitionBSDName),
              let partDesc = DADiskCopyDescription(partDisk) as? [CFString: Any] else {
            return false
        }
        let appearance = (wholeDesc["DAAppearanceTime" as CFString] as? NSNumber)?.doubleValue ?? 0
        let size = (wholeDesc[kDADiskDescriptionMediaSizeKey] as? NSNumber)?.uint64Value ?? 0
        let mediaName = wholeDesc[kDADiskDescriptionMediaNameKey] as? String
        let writable = wholeDesc[kDADiskDescriptionMediaWritableKey] as? Bool ?? false
        let liveIdentity = DiskIdentity(bsdName: expectedIdentity.bsdName, appearanceTime: appearance, size: size, mediaName: mediaName)
        guard liveIdentity == expectedIdentity, writable,
              let volumeName = partDesc[kDADiskDescriptionVolumeNameKey] as? String,
              volumeName.caseInsensitiveCompare(expectedVolumeName) == .orderedSame else {
            return false
        }
        return true
    }

    /// Unmounts the disk's volumes and ejects it. Busy is tried again after each
    /// of `retryDelays`, unmounting again first: closing a card makes macOS read
    /// its partitions again, and a volume mounted meanwhile refuses the eject.
    /// Each attempt is of `identity` only: a disk taken out, or another given
    /// its name meanwhile, ends it. A refusal that stays names the processes
    /// using the disk's volumes. On the main actor: `describe` reads the disks
    /// the callbacks change there.
    @MainActor
    public func eject(_ identity: DiskIdentity, retryDelays: [TimeInterval] = BusyRetry.ejectDelays,
                      onRetry: (Error, Int) -> Void = { _, _ in }) async throws {
        let bsdName = identity.bsdName
        unclaim(bsdName)
        do {
            try await DiskEject.run(identity, current: { describe(bsdName)?.identity }, delays: retryDelays, onRetry: onRetry) {
                guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else { return }
                do {
                    try await callback { context, done in
                        DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), done, context)
                    }
                } catch let refusal as DiskRefusal where refusal.isNotMounted {
                    // Already unmounted; proceed to eject.
                } catch let refusal as DiskRefusal where refusal.isBusy {
                    do {
                        try await callback { context, done in
                            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole | kDADiskUnmountOptionForce), done, context)
                        }
                    } catch let forced as DiskRefusal where forced.isNotMounted {
                        // Already unmounted; proceed to eject.
                    }
                } catch {
                    // Another refusal to unmount: the eject says whether it matters.
                }
                try await callback { context, done in
                    DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), done, context)
                }
            }
        } catch var refusal as DiskRefusal {
            refusal.users = processesUsing(volumes: describe(bsdName)?.volumes.compactMap(\.mountPoint) ?? [])
            throw refusal
        }
    }

    private final class Completion {
        var continuation: CheckedContinuation<Void, Error>?
    }

    private func callback(_ start: (UnsafeMutableRawPointer, @escaping DADiskUnmountCallback) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let completion = Completion()
            completion.continuation = continuation
            let context = Unmanaged.passRetained(completion).toOpaque()
            start(context) { _, dissenter, context in
                let completion = Unmanaged<Completion>.fromOpaque(context!).takeRetainedValue()
                if let dissenter {
                    completion.continuation?.resume(throwing: DiskRefusal(status: DADissenterGetStatus(dissenter),
                                                                          reason: DADissenterGetStatusString(dissenter) as String?))
                } else {
                    completion.continuation?.resume()
                }
            }
        }
    }

    private func name(of disk: DADisk) -> String? {
        DADiskGetBSDName(disk).map { String(cString: $0) }
    }

    private func appeared(_ disk: DADisk) {
        guard let name = name(of: disk) else { return }
        known[name] = disk
        refresh(wholeName(of: disk) ?? name)
    }

    private func disappeared(_ disk: DADisk) {
        guard let name = name(of: disk) else { return }
        known.removeValue(forKey: name)
        unclaim(name)
        if disks.removeValue(forKey: name) != nil {
            onDisappear?(name)
            onChange?(sortedDisks)
        } else if let whole = wholeName(of: disk) {
            refresh(whole)
        }
    }

    private func wholeName(of disk: DADisk) -> String? {
        DADiskCopyWholeDisk(disk).flatMap { name(of: $0) }
    }

    public var sortedDisks: [DiskInfo] { disks.values.sorted { ($0.size, $0.bsdName) < ($1.size, $1.bsdName) } }

    private func refresh(_ wholeName: String) {
        guard let disk = known[wholeName] ?? DADiskCreateFromBSDName(kCFAllocatorDefault, session, wholeName), let info = info(for: disk) else { return }
        disks[wholeName] = info
        onChange?(sortedDisks)
    }

    func info(for disk: DADisk) -> DiskInfo? {
        guard let description = DADiskCopyDescription(disk) as? [CFString: Any],
              description[kDADiskDescriptionMediaWholeKey] as? Bool == true, let bsdName = name(of: disk) else { return nil }
        let protocolName = description[kDADiskDescriptionDeviceProtocolKey] as? String
        let model = description[kDADiskDescriptionDeviceModelKey] as? String
        let volumes = known.keys.filter { $0.hasPrefix(bsdName + "s") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { part -> VolumeInfo? in
            guard let partition = known[part], let details = DADiskCopyDescription(partition) as? [CFString: Any] else { return nil }
            return VolumeInfo(bsdName: part, name: details[kDADiskDescriptionVolumeNameKey] as? String,
                              kind: details[kDADiskDescriptionVolumeKindKey] as? String,
                              mountPoint: details[kDADiskDescriptionVolumePathKey] as? URL)
        }
        return DiskInfo(
            bsdName: bsdName,
            mediaName: description[kDADiskDescriptionMediaNameKey] as? String,
            vendor: description[kDADiskDescriptionDeviceVendorKey] as? String,
            model: model,
            size: (description[kDADiskDescriptionMediaSizeKey] as? NSNumber)?.uint64Value ?? 0,
            blockSize: (description[kDADiskDescriptionMediaBlockSizeKey] as? NSNumber)?.intValue ?? 512,
            isRemovable: description[kDADiskDescriptionMediaRemovableKey] as? Bool ?? false,
            isEjectable: description[kDADiskDescriptionMediaEjectableKey] as? Bool ?? false,
            isInternal: description[kDADiskDescriptionDeviceInternalKey] as? Bool ?? true,
            isWritable: description[kDADiskDescriptionMediaWritableKey] as? Bool ?? false,
            protocolName: protocolName,
            isVirtual: protocolName == "Virtual Interface" || model == "Disk Image",
            isSynthesized: isSynthesized(disk),
            appearanceTime: (description["DAAppearanceTime" as CFString] as? NSNumber)?.doubleValue ?? 0,
            volumes: volumes
        )
    }
}
