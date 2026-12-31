import Darwin
import Foundation

/// The apps running from a data folder, kept in `device/running.json` so a
/// Launcher that quits and opens again (after an update, say) still knows
/// them, and so concurrent processes sharing the same data folder (such as
/// `Gizlet.app` and `GizletBridge`) coordinate running state and file-update
/// reservations without launching duplicate copies or modifying running files.
/// A record names the process by its ID and start time, so a reused process ID
/// is never taken for the app.
///
/// An app is also *reserved* while an update or uninstall replaces its files:
/// it cannot be launched then, and it cannot be reserved while it runs.
/// Every check and change happens under an advisory file lock (`running.lock`)
/// plus in-process lock, so the answer holds across threads and processes.
public final class RunningApps: @unchecked Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public var id: String
        public var pid: Int32
        /// When the process started, in microseconds since 1970.
        public var started: UInt64
        public var profile: String
    }

    private struct Reservation: Codable, Equatable, Sendable {
        var id: String
        var ownerPID: Int32
        var ownerStarted: UInt64
        var token: String
    }

    public enum Refusal: Error, Equatable, LocalizedError {
        case running(String)
        case busy(String)

        public var errorDescription: String? {
            switch self {
            case .running(let id): "\(id) is running; quit it first"
            case .busy(let id): "\(id) is being updated; try again when it is done"
            }
        }
    }

    let file: URL
    private let reservationsFile: URL
    private let lockFile: URL
    private let instanceToken = UUID().uuidString
    private let ownerPID = ProcessInfo.processInfo.processIdentifier
    private let ownerStarted: UInt64
    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private var reservations: [String: Reservation] = [:]

    public init(root: DataRoot) {
        file = root.device.appendingPathComponent("running.json")
        reservationsFile = root.device.appendingPathComponent("running-reservations.json")
        lockFile = root.device.appendingPathComponent("running.lock")
        ownerStarted = Self.startTime(of: ProcessInfo.processInfo.processIdentifier) ?? 0
        withCoordinatedLock {
            reloadAndPruneLocked()
        }
    }

    deinit {
        withCoordinatedLock {
            reloadAndPruneLocked()
            let before = reservations.count
            reservations = reservations.filter { $0.value.token != instanceToken }
            if reservations.count != before {
                persistReservationsLocked()
            }
        }
    }

    /// The apps running now; records of processes that ended are dropped.
    public var running: [Record] {
        withCoordinatedLock {
            reloadAndPruneLocked()
            return records.values.sorted { $0.id < $1.id }
        }
    }

    public func isRunning(_ id: String) -> Bool {
        withCoordinatedLock {
            reloadAndPruneLocked()
            return records[id] != nil
        }
    }

    public func isReserved(_ id: String) -> Bool {
        withCoordinatedLock {
            reloadAndPruneLocked()
            return reservations[id] != nil
        }
    }

    /// Starts `id` with `start`, which runs the process and returns its ID, unless
    /// it runs already or is reserved. The record is written before this returns.
    public func launch(_ id: String, profile: String, start: () throws -> Int32) throws {
        try withCoordinatedLock {
            reloadAndPruneLocked()
            if records[id] != nil { throw Refusal.running(id) }
            if reservations[id] != nil { throw Refusal.busy(id) }
            let pid = try start()
            records[id] = Record(id: id, pid: pid, started: Self.startTime(of: pid) ?? 0, profile: profile)
            persistRecordsLocked()
        }
    }

    /// Forgets `id` once process `pid` has ended.
    public func ended(_ id: String, pid: Int32) {
        withCoordinatedLock {
            reloadAndPruneLocked()
            if records[id]?.pid == pid {
                records.removeValue(forKey: id)
                persistRecordsLocked()
            }
        }
    }

    /// Keeps `id` from launching while its files are replaced; fails while it runs.
    public func reserve(_ id: String) throws {
        try withCoordinatedLock {
            reloadAndPruneLocked()
            if records[id] != nil { throw Refusal.running(id) }
            if reservations[id] != nil { throw Refusal.busy(id) }
            reservations[id] = Reservation(
                id: id,
                ownerPID: ownerPID,
                ownerStarted: ownerStarted,
                token: instanceToken
            )
            persistReservationsLocked()
        }
    }

    public func release(_ id: String) {
        withCoordinatedLock {
            reloadAndPruneLocked()
            if reservations[id]?.token == instanceToken {
                reservations.removeValue(forKey: id)
                persistReservationsLocked()
            }
        }
    }

    /// Asks every process of a running app's group to quit, and ends them
    /// `grace` seconds later if they have not.
    public func stop(_ id: String, grace: TimeInterval = 3) {
        guard let record = running.first(where: { $0.id == id }) else { return }
        kill(-record.pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
            if running.contains(record) { kill(-record.pid, SIGKILL) }
        }
    }

    /// Acquires the in-process lock and cross-process advisory `flock` on `running.lock`.
    private func withCoordinatedLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        let dir = lockFile.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd >= 0 {
            while flock(fd, LOCK_EX) != 0 && errno == EINTR {}
        }
        defer {
            if fd >= 0 {
                _ = flock(fd, LOCK_UN)
                Darwin.close(fd)
            }
        }
        return try body()
    }

    /// Must hold coordinated lock.
    private func reloadAndPruneLocked() {
        var loadedRecords: [String: Record] = [:]
        var recordsDirty = false
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([Record].self, from: data) {
            for record in saved {
                if Self.isAlive(record) {
                    loadedRecords[record.id] = record
                } else {
                    recordsDirty = true
                }
            }
        }
        records = loadedRecords
        if recordsDirty {
            persistRecordsLocked()
        }

        var loadedReservations: [String: Reservation] = [:]
        var reservationsDirty = false
        if let data = try? Data(contentsOf: reservationsFile),
           let saved = try? JSONDecoder().decode([Reservation].self, from: data) {
            for res in saved {
                if Self.isOwnerAlive(res) {
                    loadedReservations[res.id] = res
                } else {
                    reservationsDirty = true
                }
            }
        }
        reservations = loadedReservations
        if reservationsDirty {
            persistReservationsLocked()
        }
    }

    private func persistRecordsLocked() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? writeAtomically(encoder.encode(records.values.sorted { $0.id < $1.id }), to: file)
    }

    private func persistReservationsLocked() {
        if reservations.isEmpty {
            try? FileManager.default.removeItem(at: reservationsFile)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? writeAtomically(encoder.encode(reservations.values.sorted { $0.id < $1.id }), to: reservationsFile)
    }

    private static func isOwnerAlive(_ reservation: Reservation) -> Bool {
        guard reservation.ownerPID > 0 else { return false }
        return startTime(of: reservation.ownerPID) == reservation.ownerStarted
    }

    /// Whether the app's process group still has a process. While its first
    /// process lives, its start time tells it from a reused process ID; once it
    /// has ended, the group lives on in what it started. macOS never gives a new
    /// process the ID of a group that still exists, so the group is the app's.
    static func isAlive(_ record: Record) -> Bool {
        guard record.pid > 0 else { return false }
        if let started = startTime(of: record.pid) { return started == record.started }
        return kill(-record.pid, 0) == 0 || errno == EPERM
    }

    /// When process `pid` started, in microseconds since 1970; nil when there is none.
    static func startTime(of pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
}
