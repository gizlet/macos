import DiskArbitration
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

@MainActor final class FlightProbe {
    var runs = 0
    var release: CheckedContinuation<Void, Never>?
}

@Suite struct SingleFlightTests {
    /// A second close while one runs waits for it instead of starting another.
    @Test @MainActor func runsOneAtATimeAndLetsLaterCallersWait() async throws {
        let flight = SingleFlight()
        let probe = FlightProbe()
        let first = Task { @MainActor in
            try await flight.run {
                probe.runs += 1
                await withCheckedContinuation { probe.release = $0 }
            }
        }
        while probe.release == nil { await Task.yield() }
        #expect(flight.isRunning)
        let second = Task { @MainActor in try await flight.run { probe.runs += 1 } }
        for _ in 0..<5 { await Task.yield() }
        #expect(probe.runs == 1)
        probe.release?.resume()
        try await first.value
        try await second.value
        #expect(probe.runs == 1)
        #expect(!flight.isRunning)
        // Once it has ended, the next caller runs again.
        try await flight.run { probe.runs += 1 }
        #expect(probe.runs == 2)
    }

    @Test @MainActor func everyWaitingCallerGetsTheError() async {
        let flight = SingleFlight()
        let probe = FlightProbe()
        let first = Task { @MainActor in
            try await flight.run {
                await withCheckedContinuation { probe.release = $0 }
                throw CardToolError(code: "fs_errors", message: "check failed")
            }
        }
        while probe.release == nil { await Task.yield() }
        let second = Task { @MainActor in try await flight.run {} }
        for _ in 0..<5 { await Task.yield() }
        probe.release?.resume()
        await #expect(throws: CardToolError.self) { try await first.value }
        await #expect(throws: CardToolError.self) { try await second.value }
        #expect(!flight.isRunning)
    }
}

@Suite struct CardStateUnknownTests {
    /// After a write that changed the card could not be read back, the card is
    /// read-only for the session; a passing check does not lift it.
    @Test func aCardThatCouldNotBeReadBackStaysReadOnly() {
        var health = CardHealth(state: CardOpenState(state: "clean", writable: true, freeBytes: 1))
        health.record(CardCheck(ok: true))
        #expect(health.checked)
        health.markStateUnknown()
        #expect(health.readOnly == .stateUnknown)
        #expect(!health.checked)
        health.record(CardCheck(ok: true))
        #expect(health.readOnly == .stateUnknown)
        #expect(!health.checked)
        // Problems found as well read as errors.
        health.record(CardCheck(ok: false, problems: ["x"]))
        #expect(health.readOnly == .errors)
    }
}

@Suite struct SystemUpdateRefusalTests {
    func check(busy: Bool = false, preparing: Bool = false, problem: String? = nil, gizlet: Bool = true, work: CardImageWork? = nil,
               image: Bool = true, readOnly: CardReadOnlyReason? = nil) -> SystemUpdateRefusal? {
        SystemUpdateRefusal.check(busy: busy, preparing: preparing, diskProblem: problem, isGizletCard: gizlet, imageWork: work,
                                  hasImage: image, readOnly: readOnly)
    }

    @Test func everyRefusalHasAReason() {
        #expect(check() == nil)
        #expect(check(busy: true) == .busy)
        #expect(check(preparing: true) == .preparing)
        #expect(check(problem: "write-protected") == .diskProblem("write-protected"))
        #expect(check(gizlet: false) == .notGizletCard)
        #expect(check(image: false) == .noImage)
        #expect(check(readOnly: .interrupted) == .readOnly(.interrupted))
        #expect(check(work: .checking) == .imageComing(.checking))
        #expect(check(work: .downloading("v0.5.1")) == .imageComing(.downloading("v0.5.1")))
    }

    /// While the newest image is on its way, the update waits for it, even with an older one here.
    @Test func theNewestImageIsWaitedFor() {
        #expect(check(work: .downloading("v0.5.1"), image: false) == .imageComing(.downloading("v0.5.1")))
        #expect(check(gizlet: false, work: .checking) == .notGizletCard)
        #expect(check(busy: true, work: .checking) == .busy)
    }

    /// The first thing the user can do something about comes first.
    @Test func reasonsComeInOrder() {
        #expect(check(busy: true, preparing: true, problem: "x", gizlet: false, image: false, readOnly: .errors) == .preparing)
        #expect(check(busy: true, problem: "x", gizlet: false, image: false) == .busy)
        #expect(check(problem: "x", gizlet: false, image: false) == .diskProblem("x"))
        #expect(check(gizlet: false, image: false) == .notGizletCard)
        #expect(check(image: false, readOnly: .errors) == .noImage)
    }
}

@Suite struct CardFilesTests {
    let profiles = [CardProfile(id: "0123456789abcdef", name: "小明"), CardProfile(id: "fedcba9876543210", name: "小红")]

    @Test func showsTheFirstProfileUnlessOneIsShown() {
        #expect(CardFiles.profileToSelect(profiles, selected: nil) == "0123456789abcdef")
        #expect(CardFiles.profileToSelect(profiles, selected: "fedcba9876543210") == nil)
        // A profile of another card, or one gone since, is replaced.
        #expect(CardFiles.profileToSelect(profiles, selected: "aaaaaaaaaaaaaaaa") == "0123456789abcdef")
        #expect(CardFiles.profileToSelect([], selected: nil) == nil)
    }

    /// Never a blank pane: no profiles, waiting, a failure, empty, or the files.
    @Test func saysWhatThePaneShows() {
        #expect(CardFiles.content(profiles: [], selected: nil, listingReady: false, entryCount: 0, error: nil) == .noProfiles)
        #expect(CardFiles.content(profiles: profiles, selected: nil, listingReady: false, entryCount: 0, error: nil) == .loading)
        #expect(CardFiles.content(profiles: profiles, selected: "0123456789abcdef", listingReady: false, entryCount: 0, error: nil) == .loading)
        #expect(CardFiles.content(profiles: profiles, selected: "0123456789abcdef", listingReady: false, entryCount: 0, error: "gone") == .failed("gone"))
        #expect(CardFiles.content(profiles: profiles, selected: "0123456789abcdef", listingReady: true, entryCount: 0, error: nil) == .empty)
        #expect(CardFiles.content(profiles: profiles, selected: "0123456789abcdef", listingReady: true, entryCount: 3, error: nil) == .entries)
        #expect(CardFiles.content(profiles: profiles, selected: "aaaaaaaaaaaaaaaa", listingReady: true, entryCount: 3, error: nil) == .loading)
    }

    /// An older card is copied from but not written to; each action says why it is off.
    @Test func saysWhyAnActionIsOff() {
        #expect(CardFiles.addBlock(hasProfile: true, readOnly: nil, supportsInbox: false, busy: false, listingReady: true) == .olderSystem)
        #expect(CardFiles.deleteBlock(hasProfile: true, readOnly: nil, supportsInbox: false, busy: false, listingReady: true, selected: 2) == .olderSystem)
        #expect(CardFiles.exportBlock(hasProfile: true, busy: false, listingReady: true, selected: 2) == nil)
        #expect(CardFiles.addBlock(hasProfile: true, readOnly: .errors, supportsInbox: false, busy: false, listingReady: true) == .readOnly(.errors))
        #expect(CardFiles.addBlock(hasProfile: false, readOnly: nil, supportsInbox: true, busy: false, listingReady: true) == .noProfile)
        #expect(CardFiles.addBlock(hasProfile: true, readOnly: nil, supportsInbox: true, busy: true, listingReady: true) == .busy)
        #expect(CardFiles.addBlock(hasProfile: true, readOnly: nil, supportsInbox: true, busy: false, listingReady: false) == .loading)
        #expect(CardFiles.addBlock(hasProfile: true, readOnly: nil, supportsInbox: true, busy: false, listingReady: true) == nil)
        #expect(CardFiles.deleteBlock(hasProfile: true, readOnly: nil, supportsInbox: true, busy: false, listingReady: true, selected: 0) == .nothingSelected)
        #expect(CardFiles.deleteBlock(hasProfile: true, readOnly: nil, supportsInbox: true, busy: false, listingReady: true, selected: 1) == nil)
        #expect(CardFiles.exportBlock(hasProfile: true, busy: false, listingReady: true, selected: 0) == .nothingSelected)
    }
}

@Suite struct CardImagePlanTests {
    /// The card page needs no visit to Updates: a missing or older image is downloaded.
    @Test func aMissingOrOlderImageIsDownloaded() {
        #expect(CardImagePlan.decide(cached: nil, cachedHasSystem: false, newest: "v0.5.1") == .downloadImage("v0.5.1"))
        #expect(CardImagePlan.decide(cached: "v0.5.0", cachedHasSystem: true, newest: "v0.5.1") == .downloadImage("v0.5.1"))
        #expect(CardImagePlan.decide(cached: "v0.4.62", cachedHasSystem: false, newest: "v0.5.1") == .downloadImage("v0.5.1"))
        #expect(CardImagePlan.decide(cached: "v0.9.0", cachedHasSystem: true, newest: "v0.10.0") == .downloadImage("v0.10.0"))
    }

    @Test func theNewestImageNeedsItsSystemUpdateToo() {
        #expect(CardImagePlan.decide(cached: "v0.5.1", cachedHasSystem: true, newest: "v0.5.1") == .current("v0.5.1"))
        #expect(CardImagePlan.decide(cached: "v0.5.1", cachedHasSystem: false, newest: "v0.5.1") == .downloadSystem("v0.5.1"))
        // A mirror a release behind never takes the image back.
        #expect(CardImagePlan.decide(cached: "v0.5.2", cachedHasSystem: true, newest: "v0.5.1") == .current("v0.5.2"))
    }

    /// Offline, or when the site gives no usable release, what is on this Mac is used.
    @Test func offlineTheImageHereIsUsed() {
        #expect(CardImagePlan.decide(cached: "v0.5.0", cachedHasSystem: true, newest: nil) == .offline(cached: "v0.5.0"))
        #expect(CardImagePlan.decide(cached: nil, cachedHasSystem: false, newest: nil) == .offline(cached: nil))
        #expect(CardImagePlan.decide(cached: "v0.5.0", cachedHasSystem: true, newest: "latest") == .offline(cached: "v0.5.0"))
    }

    @Test func ordersDevBuildNumbersAndStableTransitions() {
        #expect(CardImagePlan.decide(cached: "v0.43.6-dev.2", cachedHasSystem: true, newest: "v0.43.6-dev.10") == .downloadImage("v0.43.6-dev.10"))
        #expect(CardImagePlan.decide(cached: "v0.43.6-dev.10", cachedHasSystem: true, newest: "v0.43.6-dev.10") == .current("v0.43.6-dev.10"))
        #expect(CardImagePlan.decide(cached: "v0.43.6-dev.10", cachedHasSystem: false, newest: "v0.43.6-dev.10") == .downloadSystem("v0.43.6-dev.10"))
        #expect(CardImagePlan.decide(cached: "v0.43.6-dev.10", cachedHasSystem: true, newest: "v0.43.6") == .downloadImage("v0.43.6"))
        #expect(CardImagePlan.decide(cached: "v0.43.6", cachedHasSystem: true, newest: "v0.43.6-dev.10") == .current("v0.43.6"))
    }
}

@Suite struct CardChangeTagTests {
    let supertux = staged("io.gizlet.supertux", source: false)
    let tailscale = staged("io.gizlet.tailscale", source: false, kind: .service)
    let system = CardChange.system(SystemStage(tag: "v0.5.1", source: nil, bytes: 4096))

    /// The user's card, reopened after a write by v0.2.4: its plan holds the system update,
    /// an update, an install and an uninstall. Only the system waits for the handheld; the
    /// app changes wait for this Mac to do them.
    @Test func appChangesInTheCardsPlanWaitForThisMac() {
        var update = staged("io.gizlet.browser", source: false)
        update.version = "0.3.8-dev.21"
        let written: [CardChange] = [system, .install(update), .install(supertux), .uninstall(id: "io.gizlet.old", kind: .app), .install(tailscale)]
        #expect(CardChangeTag.of(system, written: written, installed: false) == CardChangeTag(action: .system("v0.5.1"), state: .onCard))
        #expect(CardChangeTag.of(.install(tailscale), written: written, installed: false) == CardChangeTag(action: .install, state: .onCard))
        #expect(CardChangeTag.of(.install(supertux), written: written, installed: false) == CardChangeTag(action: .install, state: .inInbox))
        #expect(CardChangeTag.of(.install(update), written: written, installed: true) == CardChangeTag(action: .update(to: "0.3.8-dev.21"), state: .inInbox))
        #expect(CardChangeTag.of(.uninstall(id: "io.gizlet.old", kind: .app), written: written, installed: true) == CardChangeTag(action: .uninstall, state: .inInbox))
    }

    /// On a card whose apps go through the inbox (no valid profile, no `card-install`),
    /// app changes in its plan wait for the handheld, as services do.
    @Test func appChangesWaitForTheHandheldOnACardWhoseAppsGoThroughTheInbox() {
        let written: [CardChange] = [.install(supertux), .uninstall(id: "io.gizlet.old", kind: .app), system]
        #expect(CardChangeTag.of(.install(supertux), written: written, installed: false, appsDirect: false) == CardChangeTag(action: .install, state: .onCard))
        #expect(CardChangeTag.of(.uninstall(id: "io.gizlet.old", kind: .app), written: written, installed: true, appsDirect: false).state == .onCard)
        #expect(CardChangeTag.of(.install(supertux), written: [], installed: false, appsDirect: false).state == .edit)
    }

    /// Edits on the page are not on the card until Write Changes, even over one that is.
    @Test func editsAreNotOnTheCard() {
        var newer = supertux
        newer.version = "2.0.0"
        newer.source = URL(fileURLWithPath: "/tmp/supertux-2.0.0.gzl")
        #expect(CardChangeTag.of(.install(newer), written: [.install(supertux)], installed: false) == CardChangeTag(action: .install, state: .edit))
        #expect(CardChangeTag.of(.install(supertux), written: [], installed: false).state == .edit)
        #expect(CardChangeTag.of(.uninstall(id: "io.gizlet.supertux", kind: .app), written: [.install(supertux)], installed: true).state == .edit)
    }
}

@Suite struct CardWaitingTests {
    let supertux = CardChange.install(staged("io.gizlet.supertux", source: false))
    let system = CardChange.system(SystemStage(tag: "v0.5.1", source: nil, bytes: 4096))
    let service = CardChange.install(staged("io.gizlet.tailscale", source: false, kind: .service))

    /// Only services and the system wait for the handheld; apps are this Mac's to do.
    @Test func countsOnlyWhatWaitsForTheHandheld() {
        let written = [supertux, system, service]
        #expect(CardWaiting.count(written: written, modified: false, planID: "20261207T091116Z-d1ed", resultsPlan: nil) == 2)
        // Results of an earlier plan say nothing about this one.
        #expect(CardWaiting.count(written: written, modified: false, planID: "20261207T091116Z-d1ed", resultsPlan: "20261207T082949Z-69dc") == 2)
        // App changes alone: nothing waits for the handheld.
        #expect(CardWaiting.count(written: [supertux], modified: false, planID: "p", resultsPlan: nil) == nil)
    }

    @Test func saysNothingOtherwise() {
        let written = [supertux, system]
        #expect(CardWaiting.count(written: written, modified: true, planID: "p", resultsPlan: nil) == nil)
        #expect(CardWaiting.count(written: [], modified: false, planID: nil, resultsPlan: nil) == nil)
        // The handheld has run this plan: its results show instead.
        #expect(CardWaiting.count(written: written, modified: false, planID: "p", resultsPlan: "p") == nil)
    }

    /// The app changes left in the plan that the page still has: Install Now does them.
    @Test func listsTheAppChangesLeftForTheHandheld() {
        let uninstall = CardChange.uninstall(id: "io.gizlet.old", kind: .app)
        let written = [uninstall, supertux, system, service]
        #expect(CardWaiting.inboxApps(changes: written, written: written) == [uninstall, supertux])
        // One undone is no longer listed; a new edit is not one of them.
        let edit = CardChange.install(staged("io.gizlet.live"))
        #expect(CardWaiting.inboxApps(changes: [supertux, system, edit], written: written) == [supertux])
    }

    /// On a card whose apps go through the inbox, its app changes wait for the handheld:
    /// they are counted with the rest, and nothing is offered to install now.
    @Test func countsAppsOnACardWhoseAppsGoThroughTheInbox() {
        let written = [supertux, system, service]
        #expect(CardWaiting.count(written: written, modified: false, planID: "p", resultsPlan: nil, appsDirect: false) == 3)
        #expect(CardWaiting.count(written: [supertux], modified: false, planID: "p", resultsPlan: nil, appsDirect: false) == 1)
        #expect(CardWaiting.inboxApps(changes: written, written: written, appsDirect: false).isEmpty)
    }
}

@Suite @MainActor struct EjectRetryTests {
    final class Script {
        var errors: [Error?]
        var attempts = 0
        var slept: [TimeInterval] = []
        init(_ errors: [Error?]) { self.errors = errors }
        func attempt() throws {
            attempts += 1
            if let error = errors.removeFirst() { throw error }
        }
    }

    let busy = DiskRefusal(status: DiskRefusal.unixBusy)

    /// The user's card: busy a moment after it was closed, then free.
    @Test func busyIsTriedAgain() async throws {
        let script = Script([busy, DiskRefusal(status: DAReturn(truncatingIfNeeded: kDAReturnBusy)), nil])
        var retries: [Int] = []
        try await BusyRetry.run(delays: BusyRetry.ejectDelays, isBusy: { ($0 as? DiskRefusal)?.isBusy == true },
                                sleep: { script.slept.append($0) }, onRetry: { retries.append($1) }) { try script.attempt() }
        #expect(script.attempts == 3)
        #expect(script.slept == [0.5, 1])
        #expect(retries == [1, 2])
    }

    @Test func busyForFiveSecondsGivesUp() async throws {
        let script = Script(Array(repeating: busy, count: 10))
        await #expect(throws: DiskRefusal.self) {
            try await BusyRetry.run(delays: BusyRetry.ejectDelays, isBusy: { ($0 as? DiskRefusal)?.isBusy == true },
                                    sleep: { script.slept.append($0) }) { try script.attempt() }
        }
        #expect(script.attempts == BusyRetry.ejectDelays.count + 1)
        #expect(script.slept.reduce(0, +) == 5)
    }

    @Test func otherRefusalsAreNotTriedAgain() async throws {
        let refused = DiskRefusal(status: DAReturn(truncatingIfNeeded: kDAReturnNotPermitted))
        let script = Script([refused, nil])
        await #expect(throws: DiskRefusal.self) {
            try await BusyRetry.run(delays: BusyRetry.ejectDelays, isBusy: { ($0 as? DiskRefusal)?.isBusy == true },
                                    sleep: { script.slept.append($0) }) { try script.attempt() }
        }
        #expect(script.attempts == 1)
        #expect(script.slept.isEmpty)
        #expect(!refused.isBusy)
    }

    /// The card is taken out while it is busy and another disk gets its name:
    /// the next attempt leaves that disk alone.
    @Test func aDiskSwappedBetweenRetriesIsNotEjected() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 53_687_091_200, mediaName: "SD Card")
        let other = DiskIdentity(bsdName: "disk6", appearanceTime: 2, size: 1_000_204_886_016, mediaName: "Backup")
        var now: DiskIdentity? = card
        var ejected: [DiskIdentity?] = []
        try await DiskEject.run(card, current: { now }, delays: BusyRetry.ejectDelays, sleep: { _ in now = other }) {
            ejected.append(now)
            throw DiskRefusal(status: DiskRefusal.unixBusy)
        }
        #expect(ejected == [card])
    }

    @Test func aDiskTakenOutBetweenRetriesEndsTheEject() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 53_687_091_200, mediaName: "SD Card")
        var now: DiskIdentity? = card
        var attempts = 0
        try await DiskEject.run(card, current: { now }, delays: BusyRetry.ejectDelays, sleep: { _ in now = nil }) {
            attempts += 1
            throw DiskRefusal(status: DiskRefusal.unixBusy)
        }
        #expect(attempts == 1)
    }

    @Test func theSameDiskIsTriedAgain() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 53_687_091_200, mediaName: "SD Card")
        var attempts = 0
        try await DiskEject.run(card, current: { card }, delays: BusyRetry.ejectDelays, sleep: { _ in }) {
            attempts += 1
            if attempts < 3 { throw DiskRefusal(status: DiskRefusal.unixBusy) }
        }
        #expect(attempts == 3)
    }

    /// The refusal names the dissenter: its own words, the processes using the card, or else its status.
    @Test func aRefusalSaysWho() {
        #expect(busy.isBusy)
        #expect(busy.statusText == "0xc010")
        #expect(busy.errorDescription == "The card is in use (0xc010); close any window or app using it")
        #expect(DiskRefusal(status: DiskRefusal.unixBusy, reason: "Photos is importing").errorDescription == "The card is in use (Photos is importing); close any window or app using it")
        #expect(DiskRefusal(status: DiskRefusal.unixBusy, users: ["Finder", "mds"]).errorDescription == "The card is in use by Finder, mds; quit it or close its windows, then try again")
        #expect(DiskRefusal(status: DAReturn(truncatingIfNeeded: kDAReturnNotMounted)).isNotMounted)
    }

    @Test func unmountEscalatesToForceAfterPoliteBusyRetries() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 32_000_000_000, mediaName: "SD Card")
        var calls: [Bool] = []
        try await DiskUnmount.run(card, current: { card }, politeDelays: [0.1, 0.2], forceDelays: [0.3], sleep: { _ in }) { force in
            calls.append(force)
            if !force { throw DiskRefusal(status: DiskRefusal.unixBusy) }
        }
        #expect(calls == [false, false, false, true])
    }

    @Test func unmountStopsWithoutForcingWhenPoliteRetrySucceeds() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 32_000_000_000, mediaName: "SD Card")
        var calls: [Bool] = []
        try await DiskUnmount.run(card, current: { card }, politeDelays: [0.1, 0.2], forceDelays: [0.3], sleep: { _ in }) { force in
            calls.append(force)
            if calls.count == 1 { throw DiskRefusal(status: DAReturn(truncatingIfNeeded: kDAReturnBusy)) }
        }
        #expect(calls == [false, false])
    }

    @Test func unmountTreatsAlreadyUnmountedAsSuccess() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 32_000_000_000, mediaName: "SD Card")
        var calls: [Bool] = []
        try await DiskUnmount.run(card, current: { card }, politeDelays: [0.1], forceDelays: [0.1], sleep: { _ in }) { force in
            calls.append(force)
            throw DiskRefusal(status: DAReturn(truncatingIfNeeded: kDAReturnNotMounted))
        }
        #expect(calls == [false])
    }

    @Test func unmountRefusesSwappedCardBeforeForcing() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 32_000_000_000, mediaName: "SD Card")
        let other = DiskIdentity(bsdName: "disk6", appearanceTime: 2, size: 1_000_000_000_000, mediaName: "Backup")
        var now: DiskIdentity? = card
        var forcedCalled = false
        await #expect(throws: FlashError.cardChanged) {
            try await DiskUnmount.run(card, current: { now }, politeDelays: [0.1], forceDelays: [0.1], sleep: { _ in now = other }) { force in
                if force { forcedCalled = true }
                throw DiskRefusal(status: DiskRefusal.unixBusy)
            }
        }
        #expect(!forcedCalled)
    }

    @Test func unmountDoesNotForceOnNonBusyRefusal() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 32_000_000_000, mediaName: "SD Card")
        var calls: [Bool] = []
        await #expect(throws: DiskRefusal.self) {
            try await DiskUnmount.run(card, current: { card }, politeDelays: [0.1], forceDelays: [0.1], sleep: { _ in }) { force in
                calls.append(force)
                throw DiskRefusal(status: DAReturn(truncatingIfNeeded: kDAReturnNotPermitted))
            }
        }
        #expect(calls == [false])
    }

    @Test func authOpenClassifiesBusyAndDeviceErrorsSeparatelyFromCancelledAuth() {
        let busyFromErrno = AuthOpen.classifyFailure(status: EBUSY, stderr: "")
        #expect((busyFromErrno as? DiskRefusal)?.isBusy == true)

        let busyFromStderr = AuthOpen.classifyFailure(status: 1, stderr: "/dev/rdisk4: Resource busy\n")
        #expect((busyFromStderr as? DiskRefusal)?.isBusy == true)
        #expect((busyFromStderr as? DiskRefusal)?.reason == "/dev/rdisk4: Resource busy")

        let roError = AuthOpen.classifyFailure(status: EROFS, stderr: "Read-only file system")
        if case FlashError.disk(let msg) = roError {
            #expect(msg.contains("write-protected"))
        } else {
            Issue.record("expected FlashError.disk for EROFS, got \(roError)")
        }

        let goneError = AuthOpen.classifyFailure(status: ENOENT, stderr: "No such file or directory")
        #expect((goneError as? FlashError) == .cardChanged)

        let canceled = AuthOpen.classifyFailure(status: 1, stderr: "Authorization failed (-60006)")
        if case FlashError.authorization = canceled {
        } else {
            Issue.record("expected FlashError.authorization for canceled auth, got \(canceled)")
        }

        let emptyAuth = AuthOpen.classifyFailure(status: 1, stderr: "")
        if case FlashError.authorization = emptyAuth {
        } else {
            Issue.record("expected FlashError.authorization for empty stderr, got \(emptyAuth)")
        }
    }

    @Test func unmountTargetsAbortsPhysicalUnmountWhenCardSwapsDuringSynthesizedUnmount() async throws {
        let card = DiskIdentity(bsdName: "disk6", appearanceTime: 1, size: 32_000_000_000, mediaName: "SD Card")
        let replacement = DiskIdentity(bsdName: "disk6", appearanceTime: 2, size: 1_000_000_000_000, mediaName: "Backup")
        var now: DiskIdentity? = card
        var unmounted: [String] = []
        await #expect(throws: FlashError.cardChanged) {
            try await DiskUnmount.unmountTargets(card, synthesized: ["disk7"], current: { now }) { target in
                unmounted.append(target)
                // Card swapped while synthesized APFS container was unmounting.
                now = replacement
            }
        }
        #expect(unmounted == ["disk7"])
    }

    @Test func syncDescriptorSucceedsOnRegularFileAndThrowsOnBadDescriptor() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("card.img")
        try Data(repeating: 0, count: 4096).write(to: file)
        let fd = open(file.path, O_RDWR)
        #expect(fd >= 0)
        defer { if fd >= 0 { close(fd) } }
        try CardWriter.syncDescriptor(fd)

        // Real error (EBADF) must not be swallowed.
        #expect(throws: FlashError.self) {
            try CardWriter.syncDescriptor(-1)
        }
    }
}
