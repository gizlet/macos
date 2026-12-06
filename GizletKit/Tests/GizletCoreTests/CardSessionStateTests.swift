import Foundation
@testable import GizletCore
import Testing

@Suite struct DeferredCardCloseTests {
    @Test func closesAtOnceWhenIdle() {
        var close = DeferredCardClose()
        let now = close.pageLeft(busy: false)
        #expect(now)
        #expect(!close.pending)
        let later = close.operationEnded(busy: false, onPage: false)
        #expect(!later)
    }

    /// An export (or any copy or write) running when the page is left closes the card when it ends.
    @Test func closesWhenTheRunningOperationEnds() {
        var close = DeferredCardClose()
        let now = close.pageLeft(busy: true)
        #expect(!now)
        #expect(close.pending)
        // Another step of the same operation still runs.
        let stillBusy = close.operationEnded(busy: true, onPage: false)
        #expect(!stillBusy)
        let ended = close.operationEnded(busy: false, onPage: false)
        #expect(ended)
        #expect(!close.pending)
        let again = close.operationEnded(busy: false, onPage: false)
        #expect(!again)
    }

    @Test func staysOpenWhenThePageIsOpenedAgain() {
        var close = DeferredCardClose()
        _ = close.pageLeft(busy: true)
        close.pageOpened()
        let afterOpening = close.operationEnded(busy: false, onPage: true)
        #expect(!afterOpening)
        _ = close.pageLeft(busy: true)
        let onPage = close.operationEnded(busy: false, onPage: true)
        #expect(!onPage)
        #expect(!close.pending)
    }
}

@Suite struct CardFolderListingTests {
    let xiaoming = "profiles/0123456789abcdef/home"
    let xiaohong = "profiles/fedcba9876543210/home"
    let song = CardFileEntry(name: "a.mp3", type: "file", bytes: 3, mtime: 0)
    let music = CardFileEntry(name: "music", type: "dir", bytes: 0, mtime: 0)

    @Test func actsOnlyOnTheFolderItsEntriesCameFrom() {
        var listing = CardFolderListing()
        let first = listing.show(xiaoming)
        #expect(!listing.isReady)
        #expect(listing.targets(["a.mp3"]) == nil)
        let applied = listing.apply([song, music], token: first)
        #expect(applied)
        #expect(listing.isReady)
        #expect(listing.targets(["a.mp3"])?.paths == ["\(xiaoming)/a.mp3"])
        #expect(listing.subfolder(music) == "\(xiaoming)/music")
        #expect(listing.subfolder(song) == nil)

        // Another profile: the old entries go at once and nothing can act on them.
        let second = listing.show(xiaohong)
        #expect(listing.entries.isEmpty)
        #expect(listing.targets(["a.mp3"]) == nil)
        #expect(listing.subfolder(music) == nil)
        // The first listing arriving late is dropped.
        let late = listing.apply([song], token: first)
        #expect(!late)
        #expect(listing.entries.isEmpty)
        let current = listing.apply([music], token: second)
        #expect(current)
        #expect(listing.targets(["a.mp3"]) == nil)
        let targets = listing.targets(["music"])
        #expect(targets?.folder == xiaohong)
        #expect(targets?.paths == ["\(xiaohong)/music"])
    }

    @Test func aFailedListingLeavesNoEntries() {
        var listing = CardFolderListing()
        let token0 = listing.show(xiaoming)
        let first = listing.apply([song], token: token0)
        #expect(first)
        let token = listing.show(xiaohong)
        #expect(listing.isCurrent(token))
        listing.fail(token: token)
        #expect(!listing.isReady)
        #expect(listing.entries.isEmpty)
        _ = listing.show(nil)
        #expect(!listing.isReady)
        #expect(!listing.isCurrent(token))
    }
}

@Suite struct CardStopTests {
    /// A write's steps, as Write Changes runs them: checks first, then each step
    /// that changes the card behind a checkpoint.
    func run(_ stop: CardStop, stopDuring: String?) -> [String] {
        var ran: [String] = []
        func step(_ name: String, changesCard: Bool) throws {
            if changesCard { try stop.checkpoint() }
            ran.append(name)
            if name == stopDuring { stop.stop() }
        }
        do {
            try step("check sources", changesCard: false)
            try step("check image", changesCard: false)
            try step("check models", changesCard: false)
            try step("write system", changesCard: true)
            try step("check data", changesCard: false)
            try step("stage", changesCard: true)
        } catch {
            ran.append("stopped")
        }
        return ran
    }

    @Test func stopWhilePreparingWritesNothing() {
        for preparing in ["check sources", "check image", "check models"] {
            let stop = CardStop()
            let ran = run(stop, stopDuring: preparing)
            #expect(!ran.contains("write system"), "\(preparing)")
            #expect(!ran.contains("stage"))
            #expect(ran.last == "stopped")
            #expect(!stop.changedCard)
        }
    }

    @Test func stopAfterTheSystemKeepsTheRestFromStarting() {
        let stop = CardStop()
        let ran = run(stop, stopDuring: "check data")
        #expect(ran.contains("write system"))
        #expect(!ran.contains("stage"))
        #expect(stop.changedCard)
        let untouched = CardStop()
        #expect(run(untouched, stopDuring: nil).last == "stage")
        #expect(throws: FlashError.cancelled) {
            untouched.stop()
            try untouched.checkpoint()
        }
    }
}

@Suite struct CardHealthTests {
    let clean = CardOpenState(state: "clean", writable: true, freeBytes: 1)

    /// A check that reports problems, after a write or before one, makes the
    /// card read-only for the rest of the session.
    @Test func aFailedCheckMakesTheCardReadOnlyForTheSession() {
        var health = CardHealth(state: clean)
        #expect(health.readOnly == nil)
        health.record(CardCheck(ok: true))
        #expect(health.checked)
        health.record(CardCheck(ok: false, problems: ["free blocks count wrong for group 0"]))
        #expect(health.readOnly == .errors)
        #expect(!health.checked)
        #expect(health.problems == ["free blocks count wrong for group 0"])
        health.record(CardCheck(ok: true))
        #expect(health.readOnly == .errors)
        #expect(!health.checked)
        health.record(CardCheck(ok: false))
        #expect(health.problems?.count == 2)
    }

    @Test func readsTheOpenedState() {
        #expect(CardHealth(state: CardOpenState(state: "interrupted", writable: false, freeBytes: 0)).readOnly == .interrupted)
        #expect(CardHealth(state: CardOpenState(state: "errors", writable: false, freeBytes: 0)).readOnly == .errors)
        #expect(CardHealth(state: CardOpenState(state: "recovered", writable: false, freeBytes: 0)).readOnly == .writeProtected)
        #expect(CardHealth(state: CardOpenState(state: "recovered", writable: true, freeBytes: 0)).readOnly == nil)
    }
}

@Suite struct CardGrowthTests {
    /// The image's data superblock: one 32768-block group of 4 KiB blocks,
    /// 1638 of them reserved, 8192 inodes of 256 bytes, 64-bit.
    func superblock(free: UInt32 = 30_000) -> Data {
        var sb = Data(count: 1024)
        func put(_ value: UInt32, _ offset: Int, _ size: Int = 4) { for i in 0..<size { sb[offset + i] = UInt8(value >> (8 * UInt32(i)) & 0xFF) } }
        put(32768, 0x04); put(1638, 0x08); put(free, 0x0C); put(2, 0x18); put(32768, 0x20); put(8192, 0x28)
        put(0xEF53, 0x38, 2); put(256, 0x58, 2); put(0x80, 0x60)
        return sb
    }

    @Test func growsTheDataPartitionToTheLastWholeMiB() {
        let start: UInt64 = 688128, sectors: UInt64 = 262144
        #expect(CardGrowth.grownSectors(start: start, sectors: sectors, diskBytes: 32_000_000_000) == 62_498_816 - start)
        // No more than 2048 sectors beyond it: as it is.
        #expect(CardGrowth.grownSectors(start: start, sectors: sectors, diskBytes: (start + sectors + 1000) * 512) == sectors)
    }

    @Test func countsWhatIsFreeAfterGrowingLow() throws {
        let sb = superblock()
        // Not grown: what is free now, less the reserved blocks and the kernel's 2%.
        #expect(CardGrowth.freeBytesAfterGrowing(superblock: sb, sectors: 262144) == (30_000 - 1638 - 656) * 4096)
        // Grown to 4 GiB: 31 new groups, each less its inode table (512 blocks)
        // and up to 4 more; the reserve grows to 5% and the kernel's to 4096 blocks.
        let free = try #require(CardGrowth.freeBytesAfterGrowing(superblock: sb, sectors: 8_388_608))
        let added: UInt64 = (1_048_576 - 32768) * 4096
        #expect(free < 30_000 * 4096 + added)
        #expect(free > 30_000 * 4096 + added * 90 / 100)
        #expect(CardGrowth.freeBytesAfterGrowing(superblock: Data(count: 1024), sectors: 8_388_608) == nil)
    }

    @Test func appsThatFitOnlyCompressedAreRefused() {
        // 120 MiB free once grown: two packages that copy in 40 MiB but unpack to 100 MiB.
        let mib: UInt64 = 1 << 20
        let packages = (0..<2).map { index in
            CardChange.install(StagedPackage(id: "io.gizlet.app\(index)", version: "1", kind: .app, file: "io.gizlet.app\(index)-1-aarch64-unknown-linux-gnu-lite.gzl",
                                             size: 20 * mib, sha256: String(repeating: "a", count: 64), unpackedBytes: 100 * mib,
                                             source: URL(fileURLWithPath: "/tmp/\(index).gzl"), store: nil, favorite: true))
        }
        let space = CardSpace.estimate(free: 120 * mib, changes: packages, inbox: [])
        #expect(!space.fits)
        #expect(space.shortfall > 0)
        #expect(CardSpace.estimate(free: 400 * mib, changes: packages, inbox: []).fits)
    }
}
