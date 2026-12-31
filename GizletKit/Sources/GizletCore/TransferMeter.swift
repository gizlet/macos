import Foundation

/// Point-in-time transfer progress, throughput, and ETA snapshot rendered by `TransferProgressBar`.
/// All extended fields default to `nil` / `false` so simple indeterminate stage transitions
/// (`TransferProgress(title: ..., fraction: nil)`) remain concise and backward-compatible.
public struct TransferProgress: Equatable, Sendable {
    public var title: String
    public var fraction: Double?
    public var itemIndex: Int?
    public var itemCount: Int?
    public var bytesDone: UInt64?
    public var totalBytes: UInt64?
    public var bytesPerSecond: Double?
    public var estimatedRemaining: TimeInterval?
    public var cancellable: Bool

    public init(
        title: String,
        fraction: Double? = nil,
        itemIndex: Int? = nil,
        itemCount: Int? = nil,
        bytesDone: UInt64? = nil,
        totalBytes: UInt64? = nil,
        bytesPerSecond: Double? = nil,
        estimatedRemaining: TimeInterval? = nil,
        cancellable: Bool = false
    ) {
        self.title = title
        self.fraction = fraction
        self.itemIndex = itemIndex
        self.itemCount = itemCount
        self.bytesDone = bytesDone
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.estimatedRemaining = estimatedRemaining
        self.cancellable = cancellable
    }

    /// Integer percentage (`0...99` until exact completion, `100` only when complete), or `nil` when indeterminate.
    public var percent: Int? {
        if let total = totalBytes, total > 0, let done = bytesDone {
            let clamped = min(done, total)
            if clamped >= total { return 100 }
            return min(99, Int(floor((Double(clamped) / Double(total)) * 100.0)))
        }
        guard let fraction else { return nil }
        let clamped = min(max(fraction, 0), 1)
        if clamped >= 1 { return 100 }
        return min(99, Int(floor(clamped * 100.0)))
    }
}

/// Tracks multi-item file transfer progress with a sliding-window throughput estimate and ETA.
/// Supports pausing elapsed time (for example while waiting on a user conflict dialog)
/// and deterministic clock injection for unit tests.
public final class TransferMeter: @unchecked Sendable {
    /// Sliding window duration over which transfer speed is averaged.
    public static let window: TimeInterval = 5.0

    /// Minimum active elapsed time before throughput and ETA are surfaced.
    public static let warmup: TimeInterval = 0.8

    private static let maxETA: TimeInterval = 99 * 86_400

    private let clock: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var samples: [(at: TimeInterval, bytes: UInt64)] = []
    private let startedAt: TimeInterval
    private var pausedTotal: TimeInterval = 0
    private var pausedAt: TimeInterval?
    private var bytesDone: UInt64 = 0
    private var totalBytes: UInt64?
    private var itemIndex: Int = 0
    private var completedItems: Int = 0
    private var itemCount: Int
    private var currentName: String = ""

    public init(
        totalBytes: UInt64? = nil,
        itemCount: Int = 0,
        clock: (@Sendable () -> TimeInterval)? = nil
    ) {
        let resolvedClock = clock ?? { ProcessInfo.processInfo.systemUptime }
        self.clock = resolvedClock
        self.totalBytes = totalBytes
        self.itemCount = max(0, itemCount)
        self.startedAt = resolvedClock()
        self.samples = [(0, 0)]
    }

    private func effectiveElapsedUnlocked() -> TimeInterval {
        let now = clock()
        let activePause: TimeInterval = if let pausedAt, now > pausedAt { now - pausedAt } else { 0 }
        return max(0, now - startedAt - pausedTotal - activePause)
    }

    private func recordSampleUnlocked(at: TimeInterval, bytes: UInt64) {
        if let last = samples.last, at <= last.at {
            samples[samples.count - 1] = (last.at, max(last.bytes, bytes))
        } else {
            samples.append((at, bytes))
        }
        pruneUnlocked(now: at)
    }

    private func pruneUnlocked(now: TimeInterval) {
        while samples.count > 2, now - samples[1].at >= Self.window {
            samples.removeFirst()
        }
    }

    /// Begins transferring 1-based item `index` named `name`.
    public func beginItem(index: Int, name: String, totalItems: Int? = nil) {
        lock.withLock {
            if let totalItems { itemCount = max(0, totalItems) }
            itemIndex = max(0, index)
            currentName = name
        }
    }

    /// Marks one item completed (used for zero-byte batch fallback progress).
    public func completeItem() {
        lock.withLock {
            completedItems += 1
            if itemCount > 0, completedItems > itemCount {
                completedItems = itemCount
            }
        }
    }

    /// Sets or clears the known total byte count.
    public func setTotalBytes(_ total: UInt64?) {
        lock.withLock {
            totalBytes = total
        }
    }

    /// Adjusts the known total byte count (for example when a conflicting file is skipped).
    public func adjustTotalBytes(_ delta: Int64) {
        lock.withLock {
            guard let current = totalBytes else { return }
            if delta >= 0 {
                totalBytes = current &+ UInt64(delta)
            } else {
                let reduction = UInt64(clamping: delta == Int64.min ? Int64.max : -delta)
                totalBytes = current > reduction ? current - reduction : 0
            }
        }
    }

    /// Advances transferred bytes by `delta`.
    public func advance(by delta: UInt64) {
        guard delta > 0 else { return }
        lock.withLock {
            bytesDone &+= delta
            recordSampleUnlocked(at: effectiveElapsedUnlocked(), bytes: bytesDone)
        }
    }

    /// Sets transferred bytes monotonically to at least `bytes`.
    public func setBytesDone(_ bytes: UInt64) {
        lock.withLock {
            guard bytes > bytesDone else { return }
            bytesDone = bytes
            recordSampleUnlocked(at: effectiveElapsedUnlocked(), bytes: bytesDone)
        }
    }

    /// Freezes elapsed time (for example while awaiting user confirmation on a conflict sheet).
    public func pause() {
        lock.withLock {
            if pausedAt == nil {
                pausedAt = clock()
            }
        }
    }

    /// Resumes elapsed time after `pause()`.
    public func resume() {
        lock.withLock {
            guard let paused = pausedAt else { return }
            let now = clock()
            if now > paused {
                pausedTotal += now - paused
            }
            pausedAt = nil
        }
    }

    /// Captures an immutable `TransferProgress` snapshot for UI rendering.
    public func snapshot(title: String, cancellable: Bool = false) -> TransferProgress {
        lock.withLock {
            let now = effectiveElapsedUnlocked()
            pruneUnlocked(now: now)

            let clampedDone = totalBytes.map { min(bytesDone, $0) } ?? bytesDone
            let fraction: Double?
            if let knownTotal = totalBytes, knownTotal > 0 {
                fraction = min(max(Double(clampedDone) / Double(knownTotal), 0), 1)
            } else if totalBytes == 0, itemCount > 0 {
                fraction = min(max(Double(completedItems) / Double(itemCount), 0), 1)
            } else {
                fraction = nil
            }

            var speed: Double?
            if now >= Self.warmup, let anchor = samples.first {
                let dt = now - anchor.at
                if dt >= Self.warmup, bytesDone > anchor.bytes {
                    speed = Double(bytesDone - anchor.bytes) / dt
                }
            }

            var eta: TimeInterval?
            if let targetTotal = totalBytes, targetTotal > 0, clampedDone < targetTotal, let bps = speed, bps > 0 {
                let seconds = Double(targetTotal - clampedDone) / bps
                if seconds.isFinite, seconds >= 0, seconds <= Self.maxETA {
                    eta = seconds
                }
            }

            return TransferProgress(
                title: title,
                fraction: fraction,
                itemIndex: itemIndex > 0 ? itemIndex : nil,
                itemCount: itemCount > 0 ? itemCount : nil,
                bytesDone: clampedDone,
                totalBytes: totalBytes,
                bytesPerSecond: speed,
                estimatedRemaining: eta,
                cancellable: cancellable
            )
        }
    }
}
