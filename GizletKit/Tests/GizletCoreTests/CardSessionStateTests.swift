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
