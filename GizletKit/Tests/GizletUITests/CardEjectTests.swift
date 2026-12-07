import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

/// A write that ends with the card written and checked but not ejected is done,
/// with why it was not ejected and Eject Again, and never "writing stopped".
@Suite(.serialized) @MainActor struct CardEjectTests {
    let done = CardModel.Done(title: "The changes are written to “SD Card” and checked", detail: "Put it back in the handheld.")

    /// The user's card: written and verified, then the eject refused as busy (0xC010).
    @Test func aFailedEjectAfterAWriteIsDoneWithAWarning() async throws {
        let root = try scratchRoot()
        let model = englishModel(root)
        let card = model.cardModel!
        let disk = GizletUITests.card()
        var blockedWhileEjecting = false
        card.ejectDisk = { target in
            // macOS must not mount the boot volume of the card being ejected.
            blockedWhileEjecting = model.flashModel.monitor.mountsBlocked(target.bsdName)
            throw DiskRefusal(status: DiskRefusal.unixBusy)
        }
        await card.ejectAndShow(done, target: disk.identity)
        #expect(blockedWhileEjecting)
        #expect(!model.flashModel.monitor.mountsBlocked("disk9"))
        guard case .done(let shown) = card.phase else {
            Issue.record("expected done, got \(card.phase)")
            return
        }
        #expect(shown.title == done.title)
        #expect(shown.ejectProblem == "The card is in use (0xc010); close any window or app using it")
        #expect(shown.ejectTarget == disk.identity)
        let log = launcherLog(root)
        #expect(log.contains("Card: written; eject failed: The card is in use (0xc010); close any window or app using it"))
        #expect(!log.contains("writing stopped"))

        // Eject Again, which works this time.
        card.ejectDisk = { _ in }
        await card.ejectAgain()
        guard case .done(let after) = card.phase else {
            Issue.record("expected done, got \(card.phase)")
            return
        }
        #expect(after.ejectProblem == nil)
        #expect(after.title == done.title)
        #expect(launcherLog(root).contains("Card: ejected disk9 on trying again."))
        #expect(!card.isEjectingAgain)
    }

    /// Eject Again that fails again says why, and can be tried once more.
    @Test func ejectAgainThatFailsSaysWhy() async throws {
        let root = try scratchRoot()
        let model = englishModel(root)
        let card = model.cardModel!
        card.ejectDisk = { _ in throw DiskRefusal(status: DiskRefusal.unixBusy, users: ["Finder"]) }
        await card.ejectAndShow(done, target: GizletUITests.card().identity)
        await card.ejectAgain()
        guard case .done(let shown) = card.phase else {
            Issue.record("expected done, got \(card.phase)")
            return
        }
        #expect(shown.ejectProblem == "The card is in use by Finder; quit it or close its windows, then try again")
        #expect(shown.ejectTarget != nil)
        #expect(launcherLog(root).contains("Card: ejecting disk9 failed again: The card is in use by Finder"))
    }

    @Test func anEjectThatWorksIsDoneWithoutAWarning() async throws {
        let root = try scratchRoot()
        let model = englishModel(root)
        let card = model.cardModel!
        card.ejectDisk = { _ in }
        await card.ejectAndShow(done, target: GizletUITests.card().identity)
        #expect(card.phase == .done(done))
        #expect(!launcherLog(root).contains("eject failed"))
    }
}
