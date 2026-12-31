import Darwin
import Foundation

/// Logical Gizlet button indices matching `gizlet-device-input`'s `Button::ALL` order.
public enum GizletButton: Int, CaseIterable, Sendable {
    case up = 0
    case down = 1
    case left = 2
    case right = 3
    case a = 4
    case b = 5
    case x = 6
    case y = 7
    case l1 = 8
    case r1 = 9
    case l2 = 10
    case r2 = 11
    case select = 12
    case start = 13
    case l3 = 14
    case r3 = 15

    public var bit: UInt32 { 1 << UInt32(rawValue) }

    public var name: String {
        switch self {
        case .up: "up"
        case .down: "down"
        case .left: "left"
        case .right: "right"
        case .a: "a"
        case .b: "b"
        case .x: "x"
        case .y: "y"
        case .l1: "l1"
        case .r1: "r1"
        case .l2: "l2"
        case .r2: "r2"
        case .select: "select"
        case .start: "start"
        case .l3: "l3"
        case .r3: "r3"
        }
    }

    public static func parse(_ name: String) -> GizletButton? {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "up": .up
        case "down": .down
        case "left": .left
        case "right": .right
        case "a": .a
        case "b": .b
        case "x": .x
        case "y": .y
        case "l1": .l1
        case "r1": .r1
        case "l2": .l2
        case "r2": .r2
        case "select": .select
        case "start": .start
        case "l3": .l3
        case "r3": .r3
        default: nil
        }
    }

    public static func mask(from names: [String]) -> UInt32 {
        names.reduce(0) { acc, name in
            acc | (parse(name)?.bit ?? 0)
        }
    }

    public static func names(from mask: UInt32) -> [String] {
        allCases.compactMap { (mask & $0.bit) != 0 ? $0.name : nil }
    }
}

/// Logical gamepad state published over a 136-byte `GZVI` v1 seqlock file.
public struct VirtualPadSnapshot: Equatable, Sendable {
    public var buttons: UInt32
    public var presses: UInt32
    public var leftStick: (Float, Float)
    public var rightStick: (Float, Float)
    public var triggers: (Float, Float)
    public var ttlMs: UInt32

    public init(
        buttons: UInt32 = 0,
        presses: UInt32 = 0,
        leftStick: (Float, Float) = (0, 0),
        rightStick: (Float, Float) = (0, 0),
        triggers: (Float, Float) = (0, 0),
        ttlMs: UInt32 = 0
    ) {
        self.buttons = buttons & 0xFFFF
        self.presses = presses & 0xFFFF
        self.leftStick = (Self.clampAxis(leftStick.0), Self.clampAxis(leftStick.1))
        self.rightStick = (Self.clampAxis(rightStick.0), Self.clampAxis(rightStick.1))
        self.triggers = (Self.clampUnit(triggers.0), Self.clampUnit(triggers.1))
        self.ttlMs = ttlMs
    }

    public static func == (lhs: VirtualPadSnapshot, rhs: VirtualPadSnapshot) -> Bool {
        lhs.buttons == rhs.buttons
            && lhs.presses == rhs.presses
            && lhs.leftStick.0 == rhs.leftStick.0
            && lhs.leftStick.1 == rhs.leftStick.1
            && lhs.rightStick.0 == rhs.rightStick.0
            && lhs.rightStick.1 == rhs.rightStick.1
            && lhs.triggers.0 == rhs.triggers.0
            && lhs.triggers.1 == rhs.triggers.1
            && lhs.ttlMs == rhs.ttlMs
    }

    private static func clampAxis(_ v: Float) -> Float {
        v.isFinite ? min(max(v, -1), 1) : 0
    }

    private static func clampUnit(_ v: Float) -> Float {
        v.isFinite ? min(max(v, 0), 1) : 0
    }
}

/// Telemetry record emitted whenever logical virtual gamepad state changes.
public struct InputTelemetryEvent: Codable, Equatable, Sendable {
    public var tMs: Int64
    public var unixMs: UInt64
    public var frameSeq: UInt64
    public var inputSeq: UInt64
    public var event: String
    public var buttons: [String]
    public var buttonMask: UInt32
    public var leftStick: [Float]
    public var rightStick: [Float]
    public var triggers: [Float]

    enum CodingKeys: String, CodingKey {
        case tMs = "t_ms"
        case unixMs = "unix_ms"
        case frameSeq = "frame_seq"
        case inputSeq = "input_seq"
        case event
        case buttons
        case buttonMask = "button_mask"
        case leftStick = "left_stick"
        case rightStick = "right_stick"
        case triggers
    }
}

public enum VirtualPadError: Error, LocalizedError {
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .io(let message): message
        }
    }
}

/// Writer for the `GZVI` v1 136-byte seqlock shared-memory file consumed by
/// `gizlet-device-input v2.4.0+` (`GIZLET_VIRTUAL_INPUT`).
///
/// Maintains a continuous `baseState` plus any active timed `POST /input/action`
/// overlays so releasing one timed action never clobbers concurrent holds.
public final class VirtualPadChannel: @unchecked Sendable {
    public static let magic: [UInt8] = [0x47, 0x5A, 0x56, 0x49] // "GZVI"
    public static let version: UInt32 = 1
    public static let recordSize = 136

    private struct ActionOverlay {
        var buttons: UInt32
        var leftStick: (Float, Float)?
        var rightStick: (Float, Float)?
        var triggers: (Float, Float)?
        var timer: DispatchSourceTimer?
    }

    public let path: URL
    private let fd: Int32
    private let lock = NSLock()
    private let schedulerQueue = DispatchQueue(label: "io.gizlet.bridge.vpad")
    private var seq: UInt64 = 0
    private var pressCounts = [UInt32](repeating: 0, count: 16)
    private var lastPublishedButtons: UInt32 = 0
    private var baseState = VirtualPadSnapshot()
    private var baseExpiresAtNs: UInt64?
    private var baseExpiryTimer: DispatchSourceTimer?
    private var overlays: [UUID: ActionOverlay] = [:]
    private var closed = false
    private var onChange: ((UInt64, VirtualPadSnapshot, String) -> Void)?

    public init(path: URL, onChange: ((UInt64, VirtualPadSnapshot, String) -> Void)? = nil) throws {
        self.path = path
        self.onChange = onChange
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let opened = open(path.path, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard opened >= 0 else {
            throw VirtualPadError.io("cannot create virtual gamepad file \(path.path): \(String(cString: strerror(errno)))")
        }
        self.fd = opened
        let initial = Self.encodeRecord(
            seq: 0,
            snapshot: VirtualPadSnapshot(),
            pressCounts: pressCounts,
            updatedUnixMs: Self.nowUnixMs()
        )
        do {
            try Self.pwriteAll(fd: opened, bytes: initial, offset: 0)
        } catch {
            Darwin.close(opened)
            throw error
        }
    }

    deinit {
        close()
    }

    public func setObserver(_ observer: ((UInt64, VirtualPadSnapshot, String) -> Void)?) {
        lock.lock()
        onChange = observer
        lock.unlock()
    }

    public var currentSeq: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return seq
    }

    /// Sets the continuous base state (`POST /input/state`), merges active timed
    /// overlays, and publishes a new committed seqlock frame.
    @discardableResult
    public func setState(_ snapshot: VirtualPadSnapshot) throws -> (seq: UInt64, effective: VirtualPadSnapshot) {
        lock.lock()
        baseExpiryTimer?.cancel()
        baseExpiryTimer = nil
        baseState = snapshot
        if snapshot.ttlMs > 0 {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            let ttlNs = UInt64(snapshot.ttlMs) * 1_000_000
            let expiryNs = nowNs &+ ttlNs
            baseExpiresAtNs = expiryNs
            let timer = DispatchSource.makeTimerSource(queue: schedulerQueue)
            timer.schedule(deadline: .now() + DispatchTimeInterval.milliseconds(Int(snapshot.ttlMs)))
            timer.setEventHandler { [weak self] in
                self?.expireBaseState(expectedExpiryNs: expiryNs)
            }
            baseExpiryTimer = timer
            timer.resume()
        } else {
            baseExpiresAtNs = nil
        }
        let published: (seq: UInt64, effective: VirtualPadSnapshot, observer: ((UInt64, VirtualPadSnapshot, String) -> Void)?)
        do {
            published = try publishLocked(extraPresses: snapshot.presses)
        } catch {
            lock.unlock()
            throw error
        }
        lock.unlock()
        published.observer?(published.seq, published.effective, "state")
        return (published.seq, published.effective)
    }

    /// Applies a timed action overlay (`POST /input/action`) for `holdMs` ms and
    /// schedules an automatic release without disturbing concurrent buttons/sticks.
    @discardableResult
    public func triggerAction(
        buttons: UInt32,
        leftStick: (Float, Float)? = nil,
        rightStick: (Float, Float)? = nil,
        triggers: (Float, Float)? = nil,
        holdMs: UInt32,
        releaseAfter: Bool = true
    ) throws -> (seq: UInt64, effective: VirtualPadSnapshot) {
        let id = UUID()
        lock.lock()
        var overlay = ActionOverlay(
            buttons: buttons & 0xFFFF,
            leftStick: leftStick,
            rightStick: rightStick,
            triggers: triggers,
            timer: nil
        )
        let published: (seq: UInt64, effective: VirtualPadSnapshot, observer: ((UInt64, VirtualPadSnapshot, String) -> Void)?)
        if releaseAfter {
            let timer = DispatchSource.makeTimerSource(queue: schedulerQueue)
            let delay = DispatchTimeInterval.milliseconds(Int(max(holdMs, 1)))
            timer.schedule(deadline: .now() + delay)
            timer.setEventHandler { [weak self] in
                self?.releaseOverlay(id: id)
            }
            overlay.timer = timer
            overlays[id] = overlay
            do {
                published = try publishLocked(extraPresses: buttons & 0xFFFF)
            } catch {
                overlays.removeValue(forKey: id)
                timer.cancel()
                lock.unlock()
                throw error
            }
            timer.resume()
            lock.unlock()
        } else {
            pruneExpiredBaseStateLocked()
            baseState = VirtualPadSnapshot(
                buttons: baseState.buttons | (buttons & 0xFFFF),
                presses: 0,
                leftStick: leftStick ?? baseState.leftStick,
                rightStick: rightStick ?? baseState.rightStick,
                triggers: triggers ?? baseState.triggers,
                ttlMs: remainingBaseTtlMsLocked()
            )
            do {
                published = try publishLocked(extraPresses: buttons & 0xFFFF)
            } catch {
                lock.unlock()
                throw error
            }
            lock.unlock()
        }
        published.observer?(published.seq, published.effective, "action_press")
        return (published.seq, published.effective)
    }

    /// Cancels timed overlays, resets the file to idle, and closes/unlinks it.
    public func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        baseExpiryTimer?.cancel()
        baseExpiryTimer = nil
        baseExpiresAtNs = nil
        for (_, overlay) in overlays {
            overlay.timer?.cancel()
        }
        overlays.removeAll()
        baseState = VirtualPadSnapshot()
        let published = try? publishLocked(extraPresses: 0)
        closed = true
        onChange = nil
        lock.unlock()
        if let published {
            published.observer?(published.seq, published.effective, "close")
        }
        Darwin.close(fd)
        try? FileManager.default.removeItem(at: path)
    }

    private func expireBaseState(expectedExpiryNs: UInt64) {
        lock.lock()
        guard !closed, baseExpiresAtNs == expectedExpiryNs else {
            lock.unlock()
            return
        }
        baseExpiryTimer?.cancel()
        baseExpiryTimer = nil
        baseExpiresAtNs = nil
        baseState = VirtualPadSnapshot()
        let published = try? publishLocked(extraPresses: 0)
        lock.unlock()
        if let published {
            published.observer?(published.seq, published.effective, "state_expired")
        }
    }

    /// Must hold `lock`.
    private func pruneExpiredBaseStateLocked() {
        guard let exp = baseExpiresAtNs else { return }
        if DispatchTime.now().uptimeNanoseconds >= exp {
            baseExpiryTimer?.cancel()
            baseExpiryTimer = nil
            baseExpiresAtNs = nil
            baseState = VirtualPadSnapshot()
        }
    }

    /// Must hold `lock`.
    private func remainingBaseTtlMsLocked() -> UInt32 {
        guard let exp = baseExpiresAtNs else { return 0 }
        let now = DispatchTime.now().uptimeNanoseconds
        guard exp > now else { return 0 }
        let remainingMs = (exp - now + 999_999) / 1_000_000
        return UInt32(min(remainingMs, UInt64(UInt32.max)))
    }

    private func releaseOverlay(id: UUID) {
        lock.lock()
        guard !closed, let removed = overlays.removeValue(forKey: id) else {
            lock.unlock()
            return
        }
        removed.timer?.cancel()
        let published = try? publishLocked(extraPresses: 0)
        lock.unlock()
        if let published {
            published.observer?(published.seq, published.effective, "action_release")
        }
    }

    /// Must hold `lock`.
    private func publishLocked(extraPresses: UInt32) throws -> (seq: UInt64, effective: VirtualPadSnapshot, observer: ((UInt64, VirtualPadSnapshot, String) -> Void)?) {
        guard !closed else {
            throw VirtualPadError.io("virtual gamepad channel is closed")
        }
        let effective = mergedStateLocked(extraPresses: extraPresses)
        let pulses = (extraPresses & 0xFFFF) | (effective.buttons & ~lastPublishedButtons)
        for i in 0..<16 where ((pulses >> UInt32(i)) & 1) != 0 {
            pressCounts[i] &+= 1
        }
        lastPublishedButtons = effective.buttons

        let writingSeq = seq &+ 1
        var nextSeq = seq &+ 2
        if nextSeq == 0 { nextSeq = 2 }

        let record = Self.encodeRecord(
            seq: nextSeq,
            snapshot: VirtualPadSnapshot(
                buttons: effective.buttons,
                presses: pulses,
                leftStick: effective.leftStick,
                rightStick: effective.rightStick,
                triggers: effective.triggers,
                ttlMs: effective.ttlMs
            ),
            pressCounts: pressCounts,
            updatedUnixMs: Self.nowUnixMs()
        )
        // 3-step seqlock write: odd seq_head -> payload + seq_tail -> even seq_head.
        try Self.pwriteAll(fd: fd, bytes: Self.leBytes(writingSeq), offset: 8)
        try Self.pwriteAll(fd: fd, bytes: Array(record[16..<Self.recordSize]), offset: 16)
        try Self.pwriteAll(fd: fd, bytes: Self.leBytes(nextSeq), offset: 8)
        seq = nextSeq

        return (nextSeq, effective, onChange)
    }

    /// Must hold `lock`.
    private func mergedStateLocked(extraPresses: UInt32) -> VirtualPadSnapshot {
        pruneExpiredBaseStateLocked()
        var buttons = baseState.buttons
        var left = baseState.leftStick
        var right = baseState.rightStick
        var triggers = baseState.triggers
        for overlay in overlays.values {
            buttons |= overlay.buttons
            if let s = overlay.leftStick { left = s }
            if let s = overlay.rightStick { right = s }
            if let t = overlay.triggers { triggers = t }
        }
        // While timed overlays are active, base expiry is enforced by `baseExpiryTimer`
        // so the written file TTL never cuts a longer timed action short.
        let effectiveTtlMs = overlays.isEmpty ? remainingBaseTtlMsLocked() : 0
        return VirtualPadSnapshot(
            buttons: buttons,
            presses: extraPresses,
            leftStick: left,
            rightStick: right,
            triggers: triggers,
            ttlMs: effectiveTtlMs
        )
    }

    public static func encodeRecord(
        seq: UInt64,
        snapshot: VirtualPadSnapshot,
        pressCounts: [UInt32],
        updatedUnixMs: UInt64
    ) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: recordSize)
        buf.replaceSubrange(0..<4, with: magic)
        buf.replaceSubrange(4..<8, with: leBytes(version))
        buf.replaceSubrange(8..<16, with: leBytes(seq))
        buf.replaceSubrange(16..<20, with: leBytes(snapshot.buttons & 0xFFFF))
        buf.replaceSubrange(20..<24, with: leBytes(snapshot.presses & 0xFFFF))
        buf.replaceSubrange(24..<28, with: leBytes(snapshot.leftStick.0.bitPattern))
        buf.replaceSubrange(28..<32, with: leBytes(snapshot.leftStick.1.bitPattern))
        buf.replaceSubrange(32..<36, with: leBytes(snapshot.rightStick.0.bitPattern))
        buf.replaceSubrange(36..<40, with: leBytes(snapshot.rightStick.1.bitPattern))
        buf.replaceSubrange(40..<44, with: leBytes(snapshot.triggers.0.bitPattern))
        buf.replaceSubrange(44..<48, with: leBytes(snapshot.triggers.1.bitPattern))
        buf.replaceSubrange(48..<52, with: leBytes(snapshot.ttlMs))
        buf.replaceSubrange(52..<56, with: leBytes(UInt32(0)))
        buf.replaceSubrange(56..<64, with: leBytes(updatedUnixMs))
        for i in 0..<16 {
            let count = i < pressCounts.count ? pressCounts[i] : 0
            let off = 64 + i * 4
            buf.replaceSubrange(off..<(off + 4), with: leBytes(count))
        }
        buf.replaceSubrange(128..<136, with: leBytes(seq))
        return buf
    }

    private static func leBytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        var le = value.littleEndian
        return withUnsafeBytes(of: &le) { Array($0) }
    }

    private static func pwriteAll(fd: Int32, bytes: [UInt8], offset: off_t) throws {
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = pwrite(fd, base.advanced(by: written), raw.count - written, offset + off_t(written))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw VirtualPadError.io("pwrite failed: \(String(cString: strerror(errno)))")
                }
                if n == 0 {
                    throw VirtualPadError.io("short pwrite on virtual gamepad file")
                }
                written += n
            }
        }
    }

    static func nowUnixMs() -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince1970 * 1000))
    }
}
