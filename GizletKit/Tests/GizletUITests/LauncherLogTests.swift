import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

@Suite(.serialized) @MainActor struct LauncherLogTests {
    @Test func formatsErrorsAsSingleCompactLines() {
        let underlying = NSError(
            domain: kCFErrorDomainCFNetwork as String,
            code: -1009,
            userInfo: [NSLocalizedDescriptionKey: "No route\nline 2"]
        )
        let urlError = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorNotConnectedToInternet,
            userInfo: [
                NSLocalizedDescriptionKey: "The Internet connection appears to be offline.",
                NSUnderlyingErrorKey: underlying,
                "_NSURLErrorRelatedURLSessionTaskErrorKey": ["LocalDataTask <UUID>.<1>"],
            ]
        )
        let formattedURL = LauncherLog.formatError(urlError)
        #expect(formattedURL == "URLError -1009: The Internet connection appears to be offline.")
        #expect(!formattedURL.contains("\n"))
        #expect(!formattedURL.contains("UserInfo"))
        #expect(!formattedURL.contains("LocalDataTask"))

        let flash = LauncherLog.formatError(FlashError.release("the latest release\ncannot be found"))
        #expect(flash == "Cannot use the Gizlet OS release: the latest release cannot be found")
        #expect(!flash.contains("\n"))

        let api = LauncherLog.formatError(PublishAPIError(status: 503, code: "unavailable", message: "try\nlater"))
        #expect(api == "HTTP 503 unavailable: try later")
        #expect(!api.contains("\n"))

        let cardErr = LauncherLog.formatError(CardToolError(code: "fs_errors", message: "reading inode 2050:\nInode checksum does not match inode"))
        #expect(cardErr == "CardToolError fs_errors: reading inode 2050: Inode checksum does not match inode")
        #expect(!cardErr.contains("\n"))

        let cardSpace = LauncherLog.formatError(CardToolError(code: "no_space", message: "full", needed: 2048, free: 1024))
        #expect(cardSpace == "CardToolError no_space: full (needed=2048 free=1024)")

        let cardVerify = LauncherLog.formatError(CardToolError(code: "verify", message: "", offset: 4096))
        #expect(cardVerify == "CardToolError verify (offset=4096)")

        let posix = NSError(
            domain: NSPOSIXErrorDomain,
            code: 28,
            userInfo: [
                NSLocalizedDescriptionKey: "No space left\non device",
                NSUnderlyingErrorKey: NSError(domain: NSCocoaErrorDomain, code: 640, userInfo: nil),
            ]
        )
        let formattedPosix = LauncherLog.formatError(posix)
        #expect(formattedPosix == "NSPOSIXErrorDomain 28: No space left on device (NSCocoaErrorDomain 640)")
        #expect(!formattedPosix.contains("\n"))
    }

    @Test func recordsSingleLineAndEnforcesLengthCap() throws {
        let root = try scratchRoot()
        let log = LauncherLog(directory: root.device)
        let longMessage = "line1\n   line2\t" + String(repeating: "x", count: 3000)
        log.record(longMessage)

        let lines = log.text.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(lines.count == 1)
        let line = String(lines[0])
        #expect(line.contains("line1 line2 "))
        // Timestamp + space + 2048-char capped body.
        let bodyStart = try #require(line.firstIndex(of: " "))
        let body = line[line.index(after: bodyStart)...]
        #expect(body.count == LauncherLog.maxEntryLength)
    }

    @Test func compactsWithHysteresisInsteadOfRewritingEveryLine() throws {
        let root = try scratchRoot()
        let log = LauncherLog(directory: root.device, retainedLimit: 200, compactThreshold: 360)
        #expect(log.resetCount == 0)

        // Append until over retainedLimit (200) but still below compactThreshold (360): no compaction yet.
        // Each entry is 65 bytes (5 * 65 = 325).
        for i in 1...5 {
            log.record("entry-\(i) " + String(repeating: "a", count: 35))
        }
        #expect(log.text.utf8.count > 200)
        #expect(log.text.utf8.count <= 360)
        #expect(log.resetCount == 0)
        let revBeforeCompact = log.revision

        // Entry 6 crosses compactThreshold (390 > 360), compacting immediately back to <= retainedLimit (195).
        log.record("entry-6 " + String(repeating: "a", count: 35))
        #expect(log.resetCount == 1)
        #expect(log.revision == revBeforeCompact + 1)
        #expect(log.text.utf8.count <= 200)
        #expect(!log.text.contains("entry-1"))
        #expect(log.text.contains("entry-6"))
        #expect(launcherLog(root) == log.text)

        // Entry 7 grows past retainedLimit (260) while staying under compactThreshold (360): no second compaction.
        log.record("entry-7 " + String(repeating: "a", count: 35))
        #expect(log.resetCount == 1)
        #expect(log.text.utf8.count > 200)
        #expect(log.text.utf8.count <= 360)
        #expect(launcherLog(root).contains("entry-7"))
    }

    @Test func clearRemovesMemoryAndDiskLog() throws {
        let root = try scratchRoot()
        let log = LauncherLog(directory: root.device)
        log.record("hello world")
        #expect(!log.text.isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.device.appendingPathComponent("launcher.log").path))

        let prevReset = log.resetCount
        let prevRev = log.revision
        #expect(log.clear())
        #expect(log.text.isEmpty)
        #expect(log.revision == prevRev + 1)
        #expect(log.resetCount == prevReset + 1)
        #expect(!FileManager.default.fileExists(atPath: root.device.appendingPathComponent("launcher.log").path))

        // Re-opening after clear stays empty.
        let reloaded = LauncherLog(directory: root.device)
        #expect(reloaded.text.isEmpty)
    }

    @Test func backgroundReleaseErrorsAreDeduplicatedUntilRecoveryOrManualCheck() async throws {
        let root = try scratchRoot()
        let (model, release) = try CardImageTests().siteModel(root, release: "v0.5.1", online: false)
        let flash = model.flashModel!
        model.log.clear()

        // Three identical background checks log only once.
        await flash.loadRelease(manual: false)
        await flash.loadRelease(manual: false)
        await flash.loadRelease(manual: false)
        let afterThree = model.log.text.components(separatedBy: "Could not check for Gizlet OS updates").count - 1
        #expect(afterThree == 1)
        #expect(!model.log.text.contains("UserInfo={"))

        // Manual check logs even when the error is unchanged.
        await flash.loadRelease(manual: true)
        let afterManual = model.log.text.components(separatedBy: "Could not check for Gizlet OS updates").count - 1
        #expect(afterManual == 2)

        // Subsequent recovery logs once and resets deduplication.
        let loadedRelease = try #require(release)
        FakeSiteProtocol.serve(loadedRelease.responses)
        await flash.loadRelease(manual: false)
        await flash.loadRelease(manual: false)
        let recoveredCount = model.log.text.components(separatedBy: "Gizlet OS update check recovered.").count - 1
        #expect(recoveredCount == 1)

        // Failing again after recovery logs once more.
        FakeSiteProtocol.drop(loadedRelease.responses.keys)
        await flash.loadRelease(manual: false)
        await flash.loadRelease(manual: false)
        let afterSecondOutage = model.log.text.components(separatedBy: "Could not check for Gizlet OS updates").count - 1
        #expect(afterSecondOutage == 3)
    }
}
