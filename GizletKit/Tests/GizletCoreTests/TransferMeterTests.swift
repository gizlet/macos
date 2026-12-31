import Foundation
@testable import GizletCore
import Testing

@Suite struct TransferMeterTests {
    final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: TimeInterval = 0
        func set(_ t: TimeInterval) { lock.withLock { current = t } }
        func now() -> TimeInterval { lock.withLock { current } }
    }

    @Test func warmupSuppressesSpeedAndETAThenComputesAccurateRate() throws {
        let clock = ManualClock()
        let meter = TransferMeter(totalBytes: 10_000, itemCount: 2, clock: { clock.now() })
        meter.beginItem(index: 1, name: "alpha.bin")

        clock.set(0.5)
        meter.advance(by: 2_500)
        let early = meter.snapshot(title: "alpha.bin")
        #expect(early.bytesDone == 2_500)
        #expect(early.totalBytes == 10_000)
        #expect(early.percent == 25)
        #expect(early.bytesPerSecond == nil)
        #expect(early.estimatedRemaining == nil)

        clock.set(1.0)
        meter.advance(by: 2_500)
        let steady = meter.snapshot(title: "alpha.bin")
        #expect(steady.bytesDone == 5_000)
        #expect(steady.percent == 50)
        let bps = try #require(steady.bytesPerSecond)
        #expect(bps > 4_999 && bps < 5_001)
        let eta = try #require(steady.estimatedRemaining)
        #expect(eta > 0.99 && eta < 1.01)
    }

    @Test func slidingWindowTracksRecentThroughputChanges() throws {
        let clock = ManualClock()
        let meter = TransferMeter(totalBytes: 100_000, itemCount: 1, clock: { clock.now() })

        for s in 1...6 {
            clock.set(Double(s))
            meter.advance(by: 1_000)
        }
        let slow = try #require(meter.snapshot(title: "t").bytesPerSecond)
        #expect(slow > 950 && slow < 1_050)

        for s in 7...12 {
            clock.set(Double(s))
            meter.advance(by: 10_000)
        }
        let fast = try #require(meter.snapshot(title: "t").bytesPerSecond)
        #expect(fast > 9_500 && fast < 10_500)
    }

    @Test func pauseAndResumeExcludeDialogWaitTimeFromSpeedAndETA() throws {
        let clock = ManualClock()
        let meter = TransferMeter(totalBytes: 10_000, itemCount: 2, clock: { clock.now() })

        clock.set(1.0)
        meter.advance(by: 2_000)

        meter.pause()
        clock.set(61.0)
        let whilePaused = try #require(meter.snapshot(title: "t").bytesPerSecond)
        #expect(whilePaused > 1_999 && whilePaused < 2_001)

        meter.resume()
        clock.set(62.0)
        meter.advance(by: 2_000)

        let resumed = meter.snapshot(title: "t")
        let bps = try #require(resumed.bytesPerSecond)
        #expect(bps > 1_999 && bps < 2_001)
        let eta = try #require(resumed.estimatedRemaining)
        #expect(eta > 2.99 && eta < 3.01)
    }

    @Test func percentNeverReachesHundredBeforeExactCompletion() {
        let clock = ManualClock()
        let meter = TransferMeter(totalBytes: 1_000, itemCount: 1, clock: { clock.now() })

        clock.set(1.0)
        meter.advance(by: 999)
        let almost = meter.snapshot(title: "t")
        #expect(almost.percent == 99)
        #expect(almost.estimatedRemaining != nil)

        meter.advance(by: 1)
        let done = meter.snapshot(title: "t")
        #expect(done.percent == 100)
        #expect(done.fraction == 1.0)
        #expect(done.estimatedRemaining == nil)
    }

    @Test func adjustTotalBytesRecalculatesProgressWhenSkippingConflicts() {
        let clock = ManualClock()
        clock.set(1.0)
        let meter = TransferMeter(totalBytes: 10_000, itemCount: 2, clock: { clock.now() })
        meter.advance(by: 5_000)
        #expect(meter.snapshot(title: "t").percent == 50)

        meter.adjustTotalBytes(-5_000)
        let snap = meter.snapshot(title: "t")
        #expect(snap.totalBytes == 5_000)
        #expect(snap.bytesDone == 5_000)
        #expect(snap.percent == 100)
        #expect(snap.estimatedRemaining == nil)
    }

    @Test func zeroByteBatchUsesCompletedItemCountForProgress() {
        let clock = ManualClock()
        let meter = TransferMeter(totalBytes: 0, itemCount: 4, clock: { clock.now() })
        meter.beginItem(index: 1, name: "empty.txt")
        #expect(meter.snapshot(title: "t").percent == 0)

        meter.completeItem()
        meter.completeItem()
        let half = meter.snapshot(title: "t")
        #expect(half.percent == 50)
        #expect(half.fraction == 0.5)

        meter.completeItem()
        meter.completeItem()
        #expect(meter.snapshot(title: "t").percent == 100)
    }

    @Test func unknownTotalKeepsFractionNullWhileStillReportingSpeedAndMonotonicBytes() throws {
        let clock = ManualClock()
        let meter = TransferMeter(totalBytes: nil, itemCount: 1, clock: { clock.now() })

        clock.set(2.0)
        meter.setBytesDone(8_000)
        meter.setBytesDone(4_000) // Regression ignored.
        let snap = meter.snapshot(title: "t")
        #expect(snap.bytesDone == 8_000)
        #expect(snap.totalBytes == nil)
        #expect(snap.fraction == nil)
        #expect(snap.percent == nil)
        #expect(snap.estimatedRemaining == nil)
        let bps = try #require(snap.bytesPerSecond)
        #expect(bps > 3_999 && bps < 4_001)
    }
}
