import Foundation
@testable import GizletCore
import Testing

/// What the handheld page shows of `GET /api/info`'s battery.
@Suite struct HandheldBatteryTests {
    private func info(_ json: String) throws -> HandheldInfo {
        try JSONDecoder().decode(HandheldInfo.self, from: Data(json.utf8))
    }

    @Test func readsTheBatteryWhereTheHandheldReportsIt() throws {
        let charging = try info(#"{"device": "gizlet-a1b2", "system": {"gizlet_os": true, "battery": {"percent": 82, "charging": true}}}"#)
        #expect(charging.system?.battery == HandheldInfo.Battery(percent: 82, charging: true))
        let notSaid = try info(#"{"device": "gizlet-a1b2", "system": {"battery": {"percent": 40}}}"#)
        #expect(notSaid.system?.battery == HandheldInfo.Battery(percent: 40, charging: false))
    }

    @Test func noBatteryOnOlderSystemsOrComputers() throws {
        for json in [#"{"device": "a", "system": {"gizlet_os": true}}"#,
                     #"{"device": "a", "system": {"battery": null}}"#,
                     #"{"device": "a", "system": {"battery": {"charging": true}}}"#,
                     #"{"device": "a", "system": {"battery": "82%"}}"#] {
            let read = try info(json)
            // A battery it cannot read is no chip, and the rest of the system still shows.
            #expect(read.system != nil, "\(json)")
            #expect(read.system?.battery == nil, "\(json)")
        }
    }

    @Test func aPercentOutOfRangeIsClamped() throws {
        #expect(try info(#"{"device": "a", "system": {"battery": {"percent": 104}}}"#).system?.battery?.percent == 100)
        #expect(try info(#"{"device": "a", "system": {"battery": {"percent": -3}}}"#).system?.battery?.percent == 0)
    }
}

/// The Apps tab's channels, development marks and updates, from the handheld's `device/store/origins.json`.
@Suite struct HandheldOriginsTests {
    let file = Data("""
        {"io.gizlet.overeaten": {"repo": "github.com/gizlet/overeaten", "repository_id": 42, "channel": "stable", "version": "1.4.0"},
         "gizlet.io.idy.recettear": {"repo": "gizlet.io/idy/recettear-rust", "repository_id": 1000000000042, "channel": "dev"},
         "io.gizlet.live": {"repo": "github.com/gizlet/live"},
         "io.gizlet.junk": 3}
        """.utf8)

    let overeaten = HandheldProgram(id: "io.gizlet.overeaten", name: "自助大胃王", version: "1.4.0", source: "github.com/gizlet/overeaten")
    let recettear = HandheldProgram(id: "gizlet.io.idy.recettear", name: "Recettear", version: "0.1.1-dev.5", source: "gizlet.io/idy/recettear-rust")
    let local = HandheldProgram(id: "io.example.local", name: "Local", version: "1.0.0")

    @Test func readsEachRecordsRepositoryAndChannel() {
        let records = HandheldOrigins.read(file)
        #expect(records.count == 3)
        #expect(records["io.gizlet.overeaten"] == HandheldOrigins.Record(repo: "github.com/gizlet/overeaten", repositoryID: 42, channel: .stable))
        #expect(records["gizlet.io.idy.recettear"]?.channel == .dev)
        // No channel recorded is stable.
        #expect(records["io.gizlet.live"] == HandheldOrigins.Record(repo: "github.com/gizlet/live", repositoryID: nil, channel: .stable))
        #expect(HandheldOrigins.read(Data("not json".utf8)).isEmpty)
        #expect(HandheldOrigins.read(Data()).isEmpty)
        #expect(HandheldOrigins.read(Data("[1, 2]".utf8)).isEmpty)
    }

    /// No file is no Store install recorded; a read that failed is not taken for that.
    @Test func aChannelThatCannotBeReadIsNotGuessed() throws {
        #expect(try HandheldOrigins.records(.success(file)).count == 3)
        #expect(try HandheldOrigins.records(.failure(HandheldError.refused(status: 404, code: "not_found", message: "no such file"))).isEmpty)
        #expect(throws: (any Error).self) { try HandheldOrigins.records(.failure(HandheldError.unreachable)) }
        #expect(throws: (any Error).self) { try HandheldOrigins.records(.failure(HandheldError.refused(status: 500, code: "failed", message: "no"))) }
        #expect(throws: (any Error).self) { try HandheldOrigins.records(.failure(CancellationError())) }
        #expect(throws: (any Error).self) { try HandheldOrigins.records(.success(Data("not json".utf8))) }
        #expect(throws: (any Error).self) { try HandheldOrigins.records(.success(Data(count: HandheldOrigins.limit + 1))) }
    }

    @Test func theChannelOfAProgramIsItsRecordsElseItsVersions() {
        let records = HandheldOrigins.read(file)
        #expect(HandheldOrigins.channel(of: recettear, in: records) == .dev)
        #expect(HandheldOrigins.channel(of: overeaten, in: records) == .stable)
        // From the Store with no record (an older handheld): a development version is on dev.
        let unrecorded = HandheldProgram(id: "io.gizlet.hop-relay", name: "弹跳信使", version: "0.2.1-dev.3", source: "github.com/gizlet/hop-relay")
        #expect(HandheldOrigins.channel(of: unrecorded, in: records) == .dev)
        #expect(HandheldOrigins.channel(of: unrecorded, in: [:]) == .dev)
        // A stable version recorded on dev stays on dev.
        let switched = HandheldProgram(id: "gizlet.io.idy.recettear", name: "Recettear", version: "0.1.0", source: "gizlet.io/idy/recettear-rust")
        #expect(HandheldOrigins.channel(of: switched, in: records) == .dev)
        // Installed from a file: no channel, no mark, no updates.
        #expect(HandheldOrigins.channel(of: local, in: records) == nil)
    }

    private func status(_ id: String, installed: String, version: String, status: String = "update", package: Bool = true,
                        channel: StoreChannel = .stable, repo: String = "github.com/gizlet/x", repositoryID: UInt64? = nil) throws -> StoreUpdateStatus {
        let pkg = package ? #", "package": {"file": "x.gzl", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "size": 10, "sha256": "aa"}"# : ""
        let rid = repositoryID.map { #", "repository_id": \#($0)"# } ?? ""
        let json = #"{"repo": "\#(repo)", "id": "\#(id)", "installed": "\#(installed)", "status": "\#(status)", "version": "\#(version)", "channel": "\#(channel.rawValue)"\#(rid)\#(pkg)}"#
        return try JSONDecoder().decode(StoreUpdateStatus.self, from: Data(json.utf8))
    }

    @Test func offersOnlyNewerVersionsOfStoreInstalls() throws {
        let programs = [overeaten, recettear, local]
        let statuses = [
            // A newer version: offered, whatever case the Store gives the repository.
            try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.5.0", repo: "github.com/Gizlet/Overeaten"),
            // Back to stable from a development release: not offered here.
            try status("gizlet.io.idy.recettear", installed: "0.1.1-dev.5", version: "0.1.0"),
            // Installed from a file.
            try status("io.example.local", installed: "1.0.0", version: "2.0.0"),
            // Not installed at all.
            try status("io.gizlet.other", installed: "1.0.0", version: "2.0.0"),
        ]
        let offered = HandheldOrigins.updates(statuses, for: programs)
        #expect(Set(offered.keys) == ["io.gizlet.overeaten"])
        #expect(offered["io.gizlet.overeaten"]?.version == "1.5.0")

        let devUpdate = try status("gizlet.io.idy.recettear", installed: "0.1.1-dev.5", version: "0.1.1-dev.6", channel: .dev)
        #expect(HandheldOrigins.updates([devUpdate], for: programs)["gizlet.io.idy.recettear"]?.channel == .dev)
        // Nothing to download, or nothing newer: no button.
        #expect(HandheldOrigins.updates([try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.5.0", package: false)], for: programs).isEmpty)
        #expect(HandheldOrigins.updates([try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.4.0", status: "current")], for: programs).isEmpty)
        // The handheld already has it by the time the Store answers.
        let updated = HandheldProgram(id: "io.gizlet.overeaten", name: "自助大胃王", version: "1.5.0", source: "github.com/gizlet/overeaten")
        #expect(HandheldOrigins.updates([try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.5.0")], for: [updated]).isEmpty)
    }

    /// An update found for one copy is never offered for, or installed over, another: replaced
    /// from another repository, updated past it, or uninstalled while the Store was asked.
    @Test func anUpdateStaysWithTheCopyItWasFoundFor() throws {
        let found = HandheldOrigins.updates([try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.5.0")], for: [overeaten])
        #expect(found["io.gizlet.overeaten"]?.program == overeaten)
        #expect(found["io.gizlet.overeaten"]?.channel == .stable)
        // The same copy, now running: still offered.
        var running = overeaten
        running.running = true
        #expect(HandheldOrigins.keep(found, for: [running]).count == 1)
        let other = HandheldProgram(id: "io.gizlet.overeaten", name: "自助大胃王", version: "1.4.0", source: "github.com/someone/overeaten")
        let newer = HandheldProgram(id: "io.gizlet.overeaten", name: "自助大胃王", version: "1.6.0", source: "github.com/gizlet/overeaten")
        for now in [[other], [newer], []] {
            #expect(HandheldOrigins.keep(found, for: now).isEmpty, "\(now)")
        }
        // An update found for the replaced copy is refused at install too.
        #expect(!HandheldOrigins.isStill(overeaten, on: .stable, in: [other], records: [:]))
        #expect(!HandheldOrigins.isStill(overeaten, on: .stable, in: [newer], records: [:]))
    }

    @Test func anUpdateGoesOnlyToTheCopyItWasFoundFor() {
        let records = HandheldOrigins.read(file)
        #expect(HandheldOrigins.isStill(overeaten, on: .stable, in: [overeaten, local], records: records))
        // Uninstalled meanwhile: not brought back.
        #expect(!HandheldOrigins.isStill(overeaten, on: .stable, in: [local], records: records))
        // Updated or replaced from elsewhere meanwhile.
        let newer = HandheldProgram(id: "io.gizlet.overeaten", name: "自助大胃王", version: "1.5.0", source: "github.com/gizlet/overeaten")
        #expect(!HandheldOrigins.isStill(overeaten, on: .stable, in: [newer], records: records))
        let fromFile = HandheldProgram(id: "io.gizlet.overeaten", name: "自助大胃王", version: "1.4.0")
        #expect(!HandheldOrigins.isStill(overeaten, on: .stable, in: [fromFile], records: records))
        let fork = HandheldProgram(id: "io.gizlet.overeaten", name: "自助大胃王", version: "1.4.0", source: "github.com/someone/overeaten")
        #expect(!HandheldOrigins.isStill(overeaten, on: .stable, in: [fork], records: records))
        // Switched to the other channel meanwhile.
        #expect(!HandheldOrigins.isStill(overeaten, on: .dev, in: [overeaten], records: records))
    }

    /// A repository renamed and its old name taken by another: a copy installed from the new one
    /// has the same app ID, version, source and channel, but is not the copy the update was found for.
    @Test func anUpdateGoesOnlyToACopyFromItsRepository() throws {
        let records = HandheldOrigins.read(file)
        let answer = try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.5.0", repositoryID: 42)
        let update = try #require(HandheldOrigins.updates([answer], for: [overeaten], records: records)["io.gizlet.overeaten"])
        #expect(update.repositoryID == 42)
        #expect(HandheldOrigins.isStill(update, in: [overeaten], records: records))
        var replaced = records
        replaced["io.gizlet.overeaten"]?.repositoryID = 43
        #expect(!HandheldOrigins.isStill(update, in: [overeaten], records: replaced))

        // The handheld's record is the copy's repository, whatever the Store answers for the name.
        let renamed = try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.5.0", repositoryID: 43)
        #expect(HandheldOrigins.updates([renamed], for: [overeaten], records: records)["io.gizlet.overeaten"]?.repositoryID == 42)
        // None recorded when asked: the repository the Store answered for.
        let unrecorded = try #require(HandheldOrigins.updates([answer], for: [overeaten])["io.gizlet.overeaten"])
        #expect(unrecorded.repositoryID == 42)
        #expect(!HandheldOrigins.isStill(unrecorded, in: [overeaten], records: replaced))
        // Neither known, or none recorded now: the copy's name, version and channel decide.
        let unknown = HandheldUpdate(status: answer, program: overeaten)
        #expect(HandheldOrigins.isStill(unknown, in: [overeaten], records: replaced))
        replaced["io.gizlet.overeaten"]?.repositoryID = nil
        #expect(HandheldOrigins.isStill(update, in: [overeaten], records: replaced))
    }

    /// The repository renamed after the check and its old name taken: downloading the update by
    /// that name gets the other repository's package, which the update does not install.
    @Test func anUpdateInstallsOnlyAPackageFromItsRepository() throws {
        let records = HandheldOrigins.read(file)
        let answer = try status("io.gizlet.overeaten", installed: "1.4.0", version: "1.5.0", repositoryID: 42)
        let update = try #require(HandheldOrigins.updates([answer], for: [overeaten], records: records)["io.gizlet.overeaten"])
        func package(_ id: String, repositoryID: UInt64) -> CachedHandheldPackage {
            CachedHandheldPackage(id: id, version: "1.5.0", kind: "app", size: 10, sha256: "aa",
                                  repo: "github.com/gizlet/overeaten", repositoryID: repositoryID, channel: .stable)
        }
        #expect(update.fits(package("io.gizlet.overeaten", repositoryID: 42)))
        // Another repository under the name, with the same app or another one.
        #expect(!update.fits(package("io.gizlet.overeaten", repositoryID: 43)))
        #expect(!update.fits(package("io.someone.other", repositoryID: 42)))
        // No repository known for the update: the app ID decides.
        let unknown = HandheldUpdate(status: answer, program: overeaten)
        #expect(unknown.fits(package("io.gizlet.overeaten", repositoryID: 43)))
        #expect(!unknown.fits(package("io.someone.other", repositoryID: 43)))
    }
}
