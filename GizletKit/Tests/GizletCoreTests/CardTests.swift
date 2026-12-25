import Foundation
@testable import GizletCore
import Testing

let gnu = CardTarget.gnu
let sha = String(repeating: "a", count: 64)

func handheldManifest(id: String = "io.gizlet.live", version: String = "0.9.1", target: String = gnu, tier: String = "lite", kind: String? = nil) -> String {
    let kindField = kind.map { #", "kind": "\#($0)""# } ?? ""
    let schema = kind == nil ? 1 : 2
    return #"{"schema": \#(schema), "id": "\#(id)", "name": "Live", "version": "\#(version)", "target": "\#(target)", "tier": "\#(tier)", "entry": "bin/live"\#(kindField)}"#
}

func handheldPackage(id: String = "io.gizlet.live", version: String = "0.9.1", target: String = gnu, tier: String = "lite", kind: String? = nil) -> Data {
    makePackage(manifest: handheldManifest(id: id, version: version, target: target, tier: tier, kind: kind),
                files: [ZipFile(name: "bin/live", data: Data(repeating: 7, count: 10_000), mode: 0o100755)])
}

func staged(_ id: String, size: UInt64 = 10 << 20, unpacked: UInt64 = 20 << 20, source: Bool = true, store: Bool = true, kind: PackageKind = .app) -> StagedPackage {
    StagedPackage(id: id, version: "1.0.0", kind: kind, file: "\(id)-1.0.0-\(gnu)-lite.gzl", size: size, sha256: sha, unpackedBytes: unpacked,
                  source: source ? URL(fileURLWithPath: "/tmp/\(id).gzl") : nil,
                  store: store ? StoreReference(repo: "github.com/gizlet/\(id)", repositoryID: 42, channel: .stable) : nil, favorite: store)
}

@Suite struct CardPlanTests {
    @Test func ordersUninstallsThenInstallsThenTheSystem() throws {
        let changes: [CardChange] = [
            .system(SystemStage(tag: "v0.5.1", source: URL(fileURLWithPath: "/tmp/bundle"), bytes: 1 << 20)),
            .install(staged("io.gizlet.live")),
            .uninstall(id: "io.gizlet.hello", kind: .app),
            .install(staged("io.gizlet.files", source: false, store: false, kind: .service)),
        ]
        let created = Date(timeIntervalSince1970: 1_796_635_812)
        let built = try CardPlan.build(changes, id: "20261207T093012Z-7f3a", from: "Gizlet for macOS 0.2.0", created: created)
        let plan = try #require(built.plan)
        #expect(plan.schema == 1)
        #expect(plan.created == "2026-12-07T09:30:12Z")
        #expect(plan.changes.map(\.op) == ["uninstall", "install", "install", "system"])
        #expect(plan.changes[1].id == "io.gizlet.live")
        #expect(plan.changes[3].dir == "system-v0.5.1")
        // Every file and folder the plan names is listed: copied from this Mac, or kept from the inbox.
        #expect(built.files.map(\.name) == ["io.gizlet.live-1.0.0-\(gnu)-lite.gzl", "io.gizlet.files-1.0.0-\(gnu)-lite.gzl"])
        #expect(built.files.map(\.src) == ["/tmp/io.gizlet.live.gzl", nil])
        #expect(built.dirs == [CardStageDirectory(name: "system-v0.5.1", src: "/tmp/bundle")])
    }

    @Test func writesTheContractsFields() throws {
        let built = try CardPlan.build([.install(staged("io.gizlet.live")), .install(staged("io.gizlet.local", store: false)), .uninstall(id: "io.gizlet.svc", kind: .service)],
                                       id: "x", from: "f", created: Date())
        let object = try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(built.plan)) as! [String: Any]
        let changes = object["changes"] as! [[String: Any]]
        #expect(changes[0] as NSDictionary == ["op": "uninstall", "id": "io.gizlet.svc", "kind": "service"] as NSDictionary)
        let store = changes[1]
        #expect(store["repository_id"] as? Int == 42)
        #expect(store["repo"] as? String == "github.com/gizlet/io.gizlet.live")
        #expect(store["channel"] as? String == "stable")
        #expect(store["favorite"] as? Bool == true)
        #expect(store["kind"] as? String == "app")
        #expect(store["size"] as? Int == 10 << 20)
        // A local file has no repo, repository_id or channel, and no favorite.
        let local = changes[2]
        #expect(local["repo"] == nil && local["repository_id"] == nil && local["channel"] == nil && local["favorite"] == nil)
    }

    @Test func noChangesRemoveThePlan() throws {
        let built = try CardPlan.build([], id: "x", from: "f", created: Date())
        #expect(built.plan == nil)
        #expect(built.files.isEmpty)
    }

    @Test func refusesTwoChangesForOneAppAndUnsafeNames() {
        #expect(throws: CardPlanError.duplicate("io.gizlet.live")) {
            try CardPlan.build([.uninstall(id: "io.gizlet.live", kind: .app), .install(staged("io.gizlet.live"))], id: "x", from: "f", created: Date())
        }
        var bad = staged("io.gizlet.live")
        bad.file = "../plan.json"
        #expect(throws: CardPlanError.self) { try CardPlan.build([.install(bad)], id: "x", from: "f", created: Date()) }
        #expect(!CardPlan.isInboxName("plan.json"))
        #expect(!CardPlan.isInboxName("plan.json.new"))
        #expect(!CardPlan.isInboxName(String(repeating: "a", count: 241)))
        #expect(CardPlan.isInboxName(String(repeating: "a", count: 240)))
        #expect(!CardPlan.isInboxName(".io.gizlet.live.gzl.part"))
        #expect(CardPlan.isInboxName("io.gizlet.live-0.2.3-dev.44-aarch64-unknown-linux-gnu-lite.gzl"))
    }

    @Test func checksEverySourceBeforeWriting() throws {
        let directory = try temporaryDirectory()
        let file = try write(handheldPackage(), to: directory, name: "live.gzl")
        var package = staged("io.gizlet.live", size: UInt64(try Data(contentsOf: file).count))
        package.source = file
        package.sha256 = try GizletCore.sha256(of: file)
        let bundle = directory.appendingPathComponent("bundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
        try Data("{}".utf8).write(to: bundle.appendingPathComponent("manifest.json"))
        let kept = staged("io.gizlet.kept", source: false)
        let changes: [CardChange] = [.uninstall(id: "io.gizlet.hello", kind: .app), .install(package), .install(kept),
                                     .system(SystemStage(tag: "v0.5.1", source: bundle, bytes: 1))]
        try CardPlan.checkSources(changes)
        #expect(CardPlan.sources(of: changes) == [file.standardizedFileURL, bundle.standardizedFileURL])
        // Replaced since it was checked, or gone.
        try handheldPackage(version: "0.9.2").write(to: file)
        #expect(throws: CardPlanError.sourceChanged(package.file)) { try CardPlan.checkSources(changes) }
        try FileManager.default.removeItem(at: file)
        #expect(throws: CardPlanError.sourceChanged(package.file)) { try CardPlan.checkSources([.install(package)]) }
        try FileManager.default.removeItem(at: bundle.appendingPathComponent("manifest.json"))
        #expect(throws: CardPlanError.sourceChanged("system-v0.5.1")) { try CardPlan.checkSources([changes[3]]) }
    }

    @Test func listsPendingInstallsWithoutARowOfTheirOwn() {
        let local = staged("io.gizlet.local", store: false)
        let changes: [CardChange] = [.uninstall(id: "io.gizlet.hello", kind: .app), .install(staged("io.gizlet.installed")),
                                     .install(staged("io.gizlet.favorite")), .install(local),
                                     .install(staged("io.gizlet.waiting", source: false))]
        let other = CardPlan.installsWithoutRow(changes, rows: ["io.gizlet.installed", "io.gizlet.favorite", "io.gizlet.hello"])
        #expect(other.map(\.id) == ["io.gizlet.local", "io.gizlet.waiting"])
        #expect(other[0].store == nil)
    }

    @Test func confirmsAServiceUnlessThatServiceIsInstalled() {
        let contents = CardContents(freeBytes: 0, packages: [CardPackage(kind: .app, id: "io.gizlet.files", manifest: nil),
                                                             CardPackage(kind: .service, id: "io.gizlet.tailscale", manifest: nil)])
        // An app with the same ID does not make a service safe.
        #expect(contents.needsServiceConfirmation(id: "io.gizlet.files", kind: .service))
        #expect(contents.needsServiceConfirmation(id: "io.gizlet.new", kind: .service))
        #expect(!contents.needsServiceConfirmation(id: "io.gizlet.tailscale", kind: .service))
        #expect(!contents.needsServiceConfirmation(id: "io.gizlet.files", kind: .app))
        #expect(!contents.needsServiceConfirmation(id: "io.gizlet.tailscale", kind: .app))
    }

    @Test func planIDsAreTimeAndFourHexDigits() {
        let id = InboxPlan.newID(at: Date(timeIntervalSince1970: 1_796_635_812), random: 0x7f3a)
        #expect(id == "20261207T093012Z-7f3a")
        #expect(InboxPlan.newID().range(of: #"^\d{8}T\d{6}Z-[0-9a-f]{4}$"#, options: .regularExpression) != nil)
    }

    @Test func carriesOverWhatTheHandheldHasNotDone() throws {
        let plan = InboxPlan(id: "p1", from: "f", created: "c", changes: [
            .uninstall("io.gizlet.hello", kind: .app),
            staged("io.gizlet.live").change,
            staged("io.gizlet.gone").change,
            staged("io.gizlet.busy").change,
            .system(tag: "v0.5.1"),
        ])
        let results = InboxResults(plan: "p1", finished: nil, results: [
            .init(op: "uninstall", id: "io.gizlet.hello", status: "done"),
            .init(op: "install", id: "io.gizlet.live", version: "1.0.0", status: "rejected", code: "tier"),
            .init(op: "install", id: "io.gizlet.busy", version: "1.0.0", status: "deferred", code: "running"),
        ])
        let inbox = [CardInboxEntry(name: staged("io.gizlet.busy").file, bytes: 10 << 20), CardInboxEntry(name: "system-v0.5.1", bytes: 4096)]
        let contents = CardContents(freeBytes: 1 << 30, plan: plan, results: results, inbox: inbox)
        let pending = CardPlan.pending(on: contents)
        // Done and rejected changes are gone; one whose file is missing cannot be kept.
        #expect(pending.map(\.key) == ["io.gizlet.busy", CardChange.systemKey])
        guard case .install(let busy) = pending[0] else { Issue.record("not an install"); return }
        #expect(busy.source == nil)
        #expect(busy.store?.repositoryID == 42)
        #expect(busy.favorite)
        // Written again, they are kept as the inbox has them, without a copy on this Mac.
        let again = try CardPlan.build(pending, id: "p2", from: "f", created: Date())
        #expect(again.plan?.changes.map(\.op) == ["install", "system"])
        #expect(again.files == [CardStageFile(name: busy.file, src: nil, size: busy.size, sha256: busy.sha256)])
        #expect(again.dirs == [CardStageDirectory(name: "system-v0.5.1", src: nil)])
        // A kept entry takes no room.
        #expect(CardSpace.estimate(free: 1 << 30, changes: pending, inbox: inbox).stageBytes == 0)
    }

    /// A waiting package's unpacked size comes from this Mac when it has checked
    /// the same package; otherwise its compressed size stands in (a low estimate).
    @Test func waitingPackagesTakeTheirUnpackedSizeWhenKnown() {
        let cached = staged("io.gizlet.cached", size: 10 << 20)
        var other = staged("io.gizlet.other", size: 6000)
        other.sha256 = String(repeating: "b", count: 64)
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [cached.change, other.change])
        let inbox = [CardInboxEntry(name: cached.file, bytes: cached.size), CardInboxEntry(name: other.file, bytes: other.size)]
        let contents = CardContents(freeBytes: 1 << 30, plan: plan, inbox: inbox)
        let pending = CardPlan.pending(on: contents, unpackedSizes: [cached.sha256: 200 << 20])
        let sizes = pending.compactMap { change -> UInt64? in if case .install(let package) = change { package.unpackedBytes } else { nil } }
        #expect(sizes == [200 << 20, roundUpToBlock(6000)])
        // With the real size, 250 MiB free no longer looks like enough for it and a new 60 MiB one.
        let more = staged("io.gizlet.more", size: 20 << 20, unpacked: 60 << 20)
        #expect(!CardSpace.estimate(free: 250 << 20, changes: pending + [.install(more)], inbox: inbox).fits)
        #expect(CardSpace.estimate(free: 250 << 20, changes: CardPlan.pending(on: contents) + [.install(more)], inbox: inbox).fits)
    }

    /// A waiting package this Mac has not checked takes its unpacked size from
    /// what gizlet-card says of its inbox file, not its compressed size; one
    /// this Mac checked keeps the exact size.
    @Test func waitingPackagesTakeTheirUnpackedSizeFromTheCard() {
        let cached = staged("io.gizlet.cached", size: 10 << 20)
        var other = staged("io.gizlet.other", size: 20 << 20)
        other.sha256 = String(repeating: "b", count: 64)
        var older = staged("io.gizlet.older", size: 6000)
        older.sha256 = String(repeating: "c", count: 64)
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [cached.change, other.change, older.change])
        let inbox = [CardInboxEntry(name: cached.file, bytes: cached.size, unpackedBytes: 1 << 20, unpackedEntries: 1),
                     CardInboxEntry(name: other.file, bytes: other.size, unpackedBytes: 90 << 20, unpackedEntries: 9),
                     CardInboxEntry(name: older.file, bytes: older.size)]
        let contents = CardContents(freeBytes: 1 << 30, plan: plan, inbox: inbox)
        let pending = CardPlan.pending(on: contents, unpackedSizes: [cached.sha256: 200 << 20])
        let sizes = pending.compactMap { change -> UInt64? in if case .install(let package) = change { package.unpackedBytes } else { nil } }
        let fromCard: UInt64 = (90 << 20) + 10 * 4096
        #expect(sizes == [200 << 20, fromCard, roundUpToBlock(6000)])
        // The 20 MiB file unpacks to 90 MiB beside it: 60 MiB free looked like enough
        // while its compressed size stood in, and is not.
        let kept = Array(pending.dropFirst())
        #expect(!CardSpace.estimate(free: 60 << 20, changes: kept, inbox: inbox).fits)
        #expect(CardSpace.estimate(free: 91 << 20, changes: kept, inbox: inbox).fits)
        let sizeless = inbox.map { CardInboxEntry(name: $0.name, bytes: $0.bytes) }
        let guessed = Array(CardPlan.pending(on: CardContents(freeBytes: 1 << 30, plan: plan, inbox: sizeless)).dropFirst())
        #expect(CardSpace.estimate(free: 60 << 20, changes: guessed, inbox: sizeless).fits)
    }

    @Test func resultsOfAnotherPlanDoNotSettleChanges() {
        let plan = InboxPlan(id: "p2", from: "f", created: "c", changes: [.uninstall("io.gizlet.hello", kind: .app)])
        let results = InboxResults(plan: "p1", finished: "2026-12-07T09:42:31Z", results: [.init(op: "uninstall", id: "io.gizlet.hello", status: "done")])
        #expect(CardPlan.pending(on: CardContents(freeBytes: 0, plan: plan, results: results)).count == 1)
    }
}

@Suite struct CardSpaceTests {
    /// Codex P2 on 7111592: the stage after the apps deletes the inbox packages of the apps
    /// installed from there, before the handheld unpacks the services. 150 MiB free, an app
    /// waiting in the inbox that unpacks to 100 MiB, and a waiting service that needs 100 MiB:
    /// the app's 100 MiB package, gone, makes room for the service.
    @Test func whatTheStageAfterTheAppsDeletesMakesRoomForTheServices() {
        let app = staged("io.gizlet.app", size: 100 << 20, unpacked: 100 << 20, source: false)
        let service = staged("io.gizlet.svc", size: 1 << 20, unpacked: 100 << 20, source: false, kind: .service)
        let inbox = [CardInboxEntry(name: app.file, bytes: 100 << 20), CardInboxEntry(name: service.file, bytes: 1 << 20)]
        let changes: [CardChange] = [.install(app), .install(service)]
        #expect(CardSpace.estimate(free: 150 << 20, changes: changes, inbox: inbox).fits)
        // Without the app's package in the inbox there is nothing to free, and the service is short.
        #expect(CardSpace.estimate(free: 150 << 20, changes: changes, inbox: [inbox[1]]).shortfall == 50 << 20)
        // On a card whose apps go through the inbox the handheld installs both, deleting each package once it is in.
        #expect(CardSpace.estimate(free: 150 << 20, changes: changes, inbox: inbox, appsDirect: false).fits)
        #expect(!CardSpace.estimate(free: 99 << 20, changes: changes, inbox: inbox, appsDirect: false).fits)
    }

    let mib: UInt64 = 1 << 20

    /// Only the files of services and the system go into the inbox; apps are installed from where they are.
    @Test func stagesOnlyServicesAndTheSystem() {
        let present = staged("io.gizlet.old", kind: .service)
        let changes: [CardChange] = [.install(staged("io.gizlet.svc", size: 10 * mib, kind: .service)), .install(present),
                                     .install(staged("io.gizlet.live", size: 30 * mib)), .uninstall(id: "io.gizlet.hello", kind: .app)]
        let space = CardSpace.estimate(free: 1024 * mib, changes: changes, inbox: [CardInboxEntry(name: present.file, bytes: present.size)])
        #expect(space.stageBytes == 10 * mib)
        #expect(space.fits)
    }

    @Test func needsRoomForTheFilesFirst() {
        let space = CardSpace.estimate(free: 50 * mib, changes: [.install(staged("io.gizlet.big", size: 60 * mib, unpacked: 60 * mib, kind: .service))], inbox: [])
        #expect(!space.fits)
        // The file and the reserve, less what is free; then it would still need its unpacked copy beside it.
        #expect(space.shortfall >= 26 * mib)
    }

    /// Apps are unpacked one at a time, each counting its unpacked size, with the margin.
    @Test func needsRoomToUnpackEachAppInTurn() {
        let changes: [CardChange] = [.install(staged("io.gizlet.a", size: 20 * mib, unpacked: 70 * mib)), .install(staged("io.gizlet.b", size: 20 * mib, unpacked: 10 * mib))]
        let space = CardSpace.estimate(free: 75 * mib, changes: changes, inbox: [])
        #expect(space.stageBytes == 0)
        #expect(!space.fits)
        // The first fits beside the reserve with 75 - 70 = 5 MiB left; the second needs 10 + 16 of it.
        #expect(space.shortfall == 10 * mib + CardSpace.reserve - 5 * mib)
        #expect(CardSpace.estimate(free: 100 * mib, changes: changes, inbox: []).fits)
    }

    /// Uninstalls free what the apps take, and an update frees the version it replaces once it is in.
    @Test func countsWhatUninstallsAndReplacedVersionsFree() {
        let update = CardChange.install(staged("io.gizlet.live", size: 20 * mib, unpacked: 60 * mib))
        let new = CardChange.install(staged("io.gizlet.new", size: 10 * mib, unpacked: 40 * mib))
        let installed: [String: UInt64] = ["io.gizlet.live": 50 * mib, "io.gizlet.old": 30 * mib]
        // 80 MiB free: the update fits beside its old version (60 + 16), then frees 50; the new one needs 40 + 16 of the 70 left.
        #expect(CardSpace.estimate(free: 80 * mib, changes: [update, new], inbox: [], installed: installed).fits)
        // Without the card saying what the old version takes, nothing is freed: short.
        #expect(!CardSpace.estimate(free: 80 * mib, changes: [update, new], inbox: [], installed: [:]).fits)
        // With 50 MiB free the update is 26 MiB short; an uninstall first frees 30 MiB, enough.
        let tight = CardSpace.estimate(free: 50 * mib, changes: [update], inbox: [], installed: installed)
        #expect(tight.shortfall == 60 * mib + CardSpace.reserve - 50 * mib)
        #expect(CardSpace.estimate(free: 50 * mib, changes: [.uninstall(id: "io.gizlet.old", kind: .app), update], inbox: [], installed: installed).fits)
    }

    /// Nothing copied from this Mac, no margin: on a nearly full card a write that only
    /// uninstalls, removes the waiting plan or installs from the inbox still fits.
    @Test func aWriteThatCopiesNothingNeedsNoMargin() {
        let free: UInt64 = 3 * mib
        #expect(CardSpace.estimate(free: free, changes: [], inbox: []).fits)
        #expect(CardSpace.estimate(free: free, changes: [.uninstall(id: "io.gizlet.hello", kind: .app)], inbox: []).fits)
        let kept = staged("io.gizlet.kept", size: 1 * mib, unpacked: 2 * mib, source: false)
        let keptOnly = CardSpace.estimate(free: free, changes: [.install(kept)], inbox: [CardInboxEntry(name: kept.file, bytes: kept.size)])
        #expect(keptOnly.stageBytes == 0)
        #expect(keptOnly.fits)
        // A package from the inbox that cannot unpack is still short, by what it needs and no more.
        let big = staged("io.gizlet.big", size: 1 * mib, unpacked: 5 * mib, source: false)
        #expect(CardSpace.estimate(free: free, changes: [.install(big)], inbox: []).shortfall == 2 * mib)
        // An app from this Mac brings the margin back: 1 + 16 MiB against the 3 MiB free.
        let copy = staged("io.gizlet.new", size: 1 * mib, unpacked: 1 * mib)
        let copied = CardSpace.estimate(free: free, changes: [.install(copy)], inbox: [])
        #expect(!copied.fits)
        #expect(copied.shortfall == 1 * mib + CardSpace.reserve - free)
    }

    @Test func aSystemUpdateNeedsRoomForItsFilesAndTheirInstall() {
        let system = CardChange.system(SystemStage(tag: "v0.5.1", source: URL(fileURLWithPath: "/tmp/b"), bytes: 80 * mib))
        let tight = CardSpace.estimate(free: 120 * mib, changes: [system], inbox: [])
        #expect(!tight.fits)
        #expect(CardSpace.estimate(free: 200 * mib, changes: [system], inbox: []).fits)
        // Already staged, it needs no copy.
        let staged = CardChange.system(SystemStage(tag: "v0.5.1", source: nil, bytes: 0))
        #expect(CardSpace.estimate(free: 20 * mib, changes: [staged], inbox: [CardInboxEntry(name: "system-v0.5.1", bytes: 4096)]).stageBytes == 0)
    }
}

@Suite struct CardWriteTests {
    let service = staged("io.gizlet.tailscale", kind: .service)
    let system = CardChange.system(SystemStage(tag: "v0.5.1", source: nil, bytes: 4096))

    /// Services and the system go to the inbox; apps are this Mac's, uninstalls first.
    @Test func splitsTheChangesBetweenTheInboxAndThisMac() throws {
        let live = staged("io.gizlet.live")
        let changes: [CardChange] = [.uninstall(id: "io.gizlet.hello", kind: .app), .uninstall(id: "io.gizlet.svc", kind: .service),
                                     .install(live), .install(service), system]
        let write = CardWrite.make(changes, onCard: [system], cardPlan: InboxPlan(id: "p", from: "f", created: "c", changes: [.system(tag: "v0.5.1")]))
        #expect(write.inbox == [.uninstall(id: "io.gizlet.svc", kind: .service), .install(service), system])
        #expect(write.carried.isEmpty)
        #expect(write.uninstalls == ["io.gizlet.hello"])
        #expect(write.installs == [live])
        let first = try #require(try write.firstStage(id: "p2", from: "f", created: Date()))
        #expect(first.plan?.changes.map(\.op) == ["uninstall", "install", "system"])
        #expect(first.files.map(\.name) == [service.file])
        // Nothing carried: the stage after the apps changes nothing.
        #expect(try write.lastStage(made: ["io.gizlet.hello", "io.gizlet.live"], current: first.plan?.changes, id: "p3", from: "f", created: Date()) == nil)
    }

    /// Apps only, on a card whose plan holds just the system: the inbox stays as it is.
    @Test func leavesTheInboxAloneWhenOnlyAppsChange() throws {
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [.system(tag: "v0.5.1")])
        let write = CardWrite.make([system, .install(staged("io.gizlet.live"))], onCard: [system], cardPlan: plan)
        #expect(try write.firstStage(id: "p2", from: "f", created: Date()) == nil)
        #expect(try write.lastStage(made: ["io.gizlet.live"], current: plan.changes, id: "p3", from: "f", created: Date()) == nil)
        #expect(write.installs.map(\.id) == ["io.gizlet.live"])
        #expect(try CardWrite.make([.install(staged("io.gizlet.live"))], onCard: [], cardPlan: nil).firstStage(id: "p", from: "f", created: Date()) == nil)
    }

    /// The user's card: three app changes an earlier version left in the plan, with the system.
    /// They stay in the plan until made, so the card needs no first stage; the stage after
    /// the apps drops them, and with them their packages.
    @Test func keepsTheAppChangesAnEarlierWriteLeftUntilTheyAreMade() throws {
        let supertux = staged("io.gizlet.supertux", source: false)
        var browser = staged("io.gizlet.browser", source: false)
        browser.version = "0.3.8-dev.21"
        browser.file = "io.gizlet.browser-0.3.8-dev.21-\(gnu)-lite.gzl"
        let onCard: [CardChange] = [.uninstall(id: "io.gizlet.old", kind: .app), .install(browser), .install(supertux), system]
        let plan = InboxPlan(id: "p", from: "Gizlet for macOS 0.2.4", created: "c",
                             changes: [.uninstall("io.gizlet.old", kind: .app), browser.change, supertux.change, .system(tag: "v0.5.1")])
        let write = CardWrite.make(onCard, onCard: onCard, cardPlan: plan)
        #expect(write.inbox == [system])
        #expect(write.carried.map(\.key) == ["io.gizlet.old", "io.gizlet.browser", "io.gizlet.supertux"])
        #expect(write.uninstalls == ["io.gizlet.old"])
        #expect(write.installs.map(\.id) == ["io.gizlet.browser", "io.gizlet.supertux"])
        #expect(try write.firstStage(id: "p2", from: "f", created: Date()) == nil)
        let last = try #require(try write.lastStage(made: ["io.gizlet.old", "io.gizlet.browser", "io.gizlet.supertux"], current: plan.changes,
                                                    id: "p3", from: "f", created: Date()))
        #expect(last.plan?.changes.map(\.op) == ["system"])
        #expect(last.files.isEmpty)
        #expect(last.dirs == [CardStageDirectory(name: "system-v0.5.1", src: nil)])
    }

    /// A write that stops after the first of two carried installs keeps only the second in the plan, with its package.
    @Test func aStoppedWriteKeepsTheChangesNotMade() throws {
        let supertux = staged("io.gizlet.supertux", source: false)
        let browser = staged("io.gizlet.browser", source: false)
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [browser.change, supertux.change, .system(tag: "v0.5.1")])
        let onCard: [CardChange] = [.install(browser), .install(supertux), system]
        let write = CardWrite.make(onCard, onCard: onCard, cardPlan: plan)
        let kept = try #require(try write.lastStage(made: ["io.gizlet.browser"], current: plan.changes, id: "p2", from: "f", created: Date()))
        #expect(kept.plan?.changes.map { $0.id ?? $0.tag } == ["io.gizlet.supertux", "v0.5.1"])
        #expect(kept.files == [CardStageFile(name: supertux.file, src: nil, size: supertux.size, sha256: supertux.sha256)])
        // Nothing made yet: the plan stays as it is.
        #expect(try write.lastStage(made: [], current: plan.changes, id: "p3", from: "f", created: Date()) == nil)
    }

    /// Changes the page undid or replaced leave the plan in the first stage; the carried ones stay.
    @Test func theFirstStageDropsWhatThePageNoLongerHas() throws {
        let gone = staged("io.gizlet.gone", source: false)
        let browser = staged("io.gizlet.browser", source: false)
        var newer = browser
        newer.version = "2.0.0"
        newer.source = URL(fileURLWithPath: "/tmp/browser-2.0.0.gzl")
        let supertux = staged("io.gizlet.supertux", source: false)
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [gone.change, browser.change, supertux.change, .system(tag: "v0.5.1")])
        // gone's package is missing, so the page does not show it; browser has a newer version on the page.
        let onCard: [CardChange] = [.install(browser), .install(supertux), system]
        let write = CardWrite.make([.install(newer), .install(supertux), system], onCard: onCard, cardPlan: plan)
        #expect(write.carried.map(\.key) == ["io.gizlet.supertux"])
        let first = try #require(try write.firstStage(id: "p2", from: "f", created: Date()))
        #expect(first.plan?.changes.map { $0.id ?? $0.tag } == ["io.gizlet.supertux", "v0.5.1"])
        #expect(first.files.map(\.name) == [supertux.file])
        // A service change in the plan stays there.
        let services = InboxPlan(id: "p", from: "f", created: "c", changes: [service.change])
        let kept = CardChange.install(staged("io.gizlet.tailscale", source: false, kind: .service))
        #expect(try CardWrite.make([kept], onCard: [kept], cardPlan: services).firstStage(id: "p", from: "f", created: Date()) == nil)
    }

    /// What the first stage deletes counts as freed only when the write stages.
    @Test func countsWhatTheFirstStageDeletes() {
        let supertux = staged("io.gizlet.supertux", source: false)
        let undone = staged("io.gizlet.undone", source: false)
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [supertux.change, undone.change])
        let entries = [CardInboxEntry(name: supertux.file, bytes: 10 << 20), CardInboxEntry(name: undone.file, bytes: 30 << 20),
                       CardInboxEntry(name: "plan.json", bytes: 900), CardInboxEntry(name: "results.json", bytes: 300)]
        // undone was undone on the page: the first stage deletes its file.
        let staging = CardWrite.make([.install(supertux)], onCard: [.install(supertux), .install(undone)], cardPlan: plan)
        #expect(staging.freedByFirstStage(entries) == 30 << 20)
        // Both kept: no first stage, nothing deleted, nothing freed, though the plan is to drop them later.
        let both: [CardChange] = [.install(supertux), .install(undone)]
        #expect(CardWrite.make(both, onCard: both, cardPlan: plan).freedByFirstStage(entries) == 0)
        // A leftover file no plan names is not freed when the write does not stage.
        let leftover = entries + [CardInboxEntry(name: "io.gizlet.left-1.0.0-\(gnu)-lite.gzl", bytes: 50 << 20)]
        #expect(CardWrite.make(both, onCard: both, cardPlan: plan).freedByFirstStage(leftover) == 0)
        #expect(CardSpace.estimate(free: 20 << 20, changes: [.install(staged("io.gizlet.new", unpacked: 30 << 20))], inbox: [], freed: 30 << 20).fits)
        #expect(!CardSpace.estimate(free: 20 << 20, changes: [.install(staged("io.gizlet.new", unpacked: 30 << 20))], inbox: []).fits)
    }

    /// Contract §6 amendment: apps go onto the card from this Mac only on a card with a
    /// valid profile, or whose system takes the stars of a card with none.
    @Test func decidesWhichCardsGetTheirAppsFromThisMac() {
        #expect(CardWrite.appsDirect(bootProfile: "0123456789abcdef", features: [BootInfo.cardInbox]))
        #expect(CardWrite.appsDirect(bootProfile: nil, features: [BootInfo.cardInbox, BootInfo.cardInstall]))
        #expect(!CardWrite.appsDirect(bootProfile: nil, features: [BootInfo.cardInbox]))
    }

    /// On any other card every change goes into the plan, as before 0.2.5: apps copied
    /// into the inbox for the handheld, nothing installed or carried.
    @Test func putsEveryChangeInThePlanOnACardWhoseAppsGoThroughTheInbox() throws {
        let waiting = staged("io.gizlet.waiting", source: false)
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [waiting.change])
        let new = staged("io.gizlet.new"), service = staged("io.gizlet.svc", kind: .service)
        let changes: [CardChange] = [.uninstall(id: "io.gizlet.old", kind: .app), .install(waiting), .install(new), .install(service)]
        let write = CardWrite.make(changes, onCard: [.install(waiting)], cardPlan: plan, appsDirect: false)
        #expect(write.inbox == changes)
        #expect(write.carried.isEmpty && write.uninstalls.isEmpty && write.installs.isEmpty)
        let first = try #require(try write.firstStage(id: "q", from: "f", created: Date()))
        #expect(first.plan?.changes.map(\.op) == ["uninstall", "install", "install", "install"])
        #expect(first.files.map { $0.src != nil } == [false, true, true])
        // No app is this Mac's to do, so nothing is left for a stage after them.
        #expect(try write.lastStage(made: [], current: first.plan?.changes, id: "r", from: "f", created: Date()) == nil)
    }

    /// Contract §6 amendment: every stage after the first names the files and folders it
    /// keeps without `src`, as they are in the inbox by then.
    @Test func laterStagesKeepWhatTheFirstCopied() throws {
        let waiting = staged("io.gizlet.waiting", source: false)
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [waiting.change])
        let service = staged("io.gizlet.svc", kind: .service)
        let system = SystemStage(tag: "v0.5.2", source: URL(fileURLWithPath: "/tmp/system-v0.5.2"), bytes: 100 << 20)
        let write = CardWrite.make([.install(waiting), .install(service), .system(system)], onCard: [.install(waiting)], cardPlan: plan)
        #expect(write.carried == [.install(waiting)])
        let first = try #require(try write.firstStage(id: "q", from: "f", created: Date()))
        #expect(first.files.map(\.name) == [waiting.file, service.file])
        #expect(first.files.map { $0.src != nil } == [false, true])
        #expect(first.dirs.map { $0.src != nil } == [true])
        // Stopped before the app, or after it: either way nothing is copied again.
        for made: Set<String> in [[], [waiting.id]] {
            let later = try #require(try write.lastStage(made: made, current: made.isEmpty ? nil : first.plan?.changes, id: "r", from: "f", created: Date()))
            #expect(later.files.allSatisfy { $0.src == nil })
            #expect(later.dirs.allSatisfy { $0.src == nil })
            #expect(later.files.map(\.name) == (made.isEmpty ? [waiting.file, service.file] : [service.file]))
            #expect(later.files.last?.sha256 == service.sha256 && later.files.last?.size == service.size)
        }
    }
}

@Suite struct HandheldPackageTests {
    @Test func checksAPackageAsTheHandheldDoes() throws {
        let directory = try temporaryDirectory()
        let url = try write(handheldPackage(), to: directory, name: "live.gzl")
        let package = try HandheldPackage.inspect(url, for: .r36, expectedID: "io.gizlet.live")
        #expect(package.manifest.id == "io.gizlet.live")
        #expect(package.inboxName == "io.gizlet.live-0.9.1-aarch64-unknown-linux-gnu-lite.gzl")
        #expect(package.sha256 == (try GizletCore.sha256(of: url)))
        // manifest.json, bin/, bin/live and CHECKSUMS, each in whole blocks, and the package's folder.
        #expect(package.unpackedBytes >= 4 * 4096 + 8192)
        #expect(try HandheldPackage.inspect(try write(handheldPackage(target: CardTarget.musl), to: directory, name: "musl.gzl"), for: .r36).manifest.target == CardTarget.musl)
    }

    @Test func refusesAnotherTargetTierOrID() throws {
        let directory = try temporaryDirectory()
        #expect(throws: HandheldPackageProblem.target("x86_64-apple-darwin")) {
            try HandheldPackage.inspect(try write(handheldPackage(target: "x86_64-apple-darwin"), to: directory, name: "mac.gzl"), for: .r36)
        }
        let full = try write(handheldPackage(tier: "full"), to: directory, name: "full.gzl")
        #expect(throws: HandheldPackageProblem.tier) { try HandheldPackage.inspect(full, for: .r36) }
        #expect(try HandheldPackage.inspect(full, for: CardTarget(info: CardDeviceInfo(targets: [gnu], tier: "full"))).manifest.tier == "full")
        #expect(throws: HandheldPackageProblem.id(expected: "io.gizlet.other", found: "io.gizlet.live")) {
            try HandheldPackage.inspect(try write(handheldPackage(), to: directory, name: "id.gzl"), for: .r36, expectedID: "io.gizlet.other")
        }
    }

    @Test func refusesFilesThatDoNotMatchChecksums() throws {
        let directory = try temporaryDirectory()
        let tampered = makePackage(manifest: handheldManifest(), files: [ZipFile(name: "bin/live", data: Data("a".utf8), mode: 0o100755)],
                                   checksums: "\(String(repeating: "0", count: 64))  bin/live\n\(sha256(of: Data(handheldManifest().utf8)))  manifest.json\n")
        #expect(throws: HandheldPackageProblem.invalid("bin/live does not match its checksum")) {
            try HandheldPackage.inspect(try write(tampered, to: directory, name: "bad.gzl"), for: .r36)
        }
        let missing = makeZip([ZipFile(name: "manifest.json", data: Data(handheldManifest().utf8)), ZipFile(name: "bin/live", data: Data("a".utf8))])
        #expect(throws: HandheldPackageProblem.invalid("no CHECKSUMS")) { try HandheldPackage.inspect(try write(missing, to: directory, name: "none.gzl"), for: .r36) }
    }

    @Test func aCardWithoutInfoIsAnR36() {
        #expect(CardTarget(info: nil) == .r36)
        #expect(CardTarget(info: CardDeviceInfo(targets: [], tier: "weird")) == .r36)
        #expect(CardTarget(info: CardDeviceInfo(targets: ["riscv64gc-unknown-linux-gnu"], tier: "full")).platform.targets == ["riscv64gc-unknown-linux-gnu"])
    }
}

@Suite(.serialized) struct HandheldCacheTests {
    let site = GizletSite(origin: URL(string: "https://store.test")!, isOverride: true, mirrors: .empty, preferences: SitePreferences(), location: nil)
    let installURL = "https://store.test/api/v1/gizlets/github.com/gizlet/live/install"

    func offer(_ package: Data, version: String = "0.9.1", target: String = CardTarget.musl, kind: String = "app") -> StubProtocol.Response {
        let url = "https://dl.test/live-\(version)-\(target).gzl"
        StubProtocol.responses[url] = .init(status: 200, body: package)
        let body = """
            {"repo": "github.com/gizlet/live", "repository_id": 901234567, "id": "io.gizlet.live", "name": "Live", "kind": "\(kind)",
             "version": "\(version)", "tag": "v\(version)",
             "package": {"file": "x.gzl", "target": "\(target)", "tier": "lite", "size": \(package.count), "sha256": "\(sha256(of: package))", "url": "\(url)"}}
            """
        return .init(status: 200, body: Data(body.utf8))
    }

    var noGNU: StubProtocol.Response {
        .init(status: 404, body: Data(#"{"error": {"code": "no_compatible_package", "message": "none"}}"#.utf8))
    }

    @Test func downloadsTheMuslPackageWhenThereIsNoGNUOne() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let package = handheldPackage(target: CardTarget.musl)
        let session = StubProtocol.session([
            "\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": noGNU,
            "\(installURL)?target=\(CardTarget.musl)&tier=lite&channel=stable&split=2": offer(package),
        ])
        let cached = try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        let name = "io.gizlet.live-0.9.1-\(CardTarget.musl)-lite.gzl"
        #expect(cached.file == name)
        #expect(cached.repositoryID == 901234567)
        #expect(cached.channel == .stable)
        #expect(cache.package("io.gizlet.live") == cached)
        let record = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("io.gizlet.live/\(name).json"))) as! [String: Any]
        #expect(Set(record.keys) == ["id", "version", "kind", "size", "sha256", "repo", "repository_id", "channel"])
        #expect(try Data(contentsOf: try #require(cached.url)) == package)
    }

    @Test func keepsOnlyTheNewestVersionAndRemovesOnRequest() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let first = handheldPackage(version: "0.9.1", target: gnu)
        var session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=dev&split=2": offer(first, version: "0.9.1", target: gnu)])
        _ = try await cache.update(repo: "github.com/gizlet/live", channel: .dev, site: site, session: session)
        // The same package again is not downloaded again.
        let download = "https://dl.test/live-0.9.1-\(gnu).gzl"
        let downloads = StubProtocol.requests.filter { $0.url?.absoluteString == download }.count
        _ = try await cache.update(repo: "github.com/gizlet/live", channel: .dev, site: site, session: session)
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == download }.count == downloads)
        let second = handheldPackage(version: "0.9.2", target: gnu)
        session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=dev&split=2": offer(second, version: "0.9.2", target: gnu)])
        let newer = try await cache.update(repo: "github.com/gizlet/live", channel: .dev, site: site, session: session)
        #expect(newer.version == "0.9.2")
        #expect(cache.package("io.gizlet.live") == newer)
        let folder = directory.appendingPathComponent("io.gizlet.live")
        // The older version stays until it is removed explicitly.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4)
        cache.removeOlderVersions(of: "io.gizlet.live", keeping: newer)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == ["io.gizlet.live-0.9.2-\(gnu)-lite.gzl", "io.gizlet.live-0.9.2-\(gnu)-lite.gzl.json"])
        cache.prune(keeping: ["io.gizlet.other"])
        #expect(cache.all().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// A cached package damaged without its size changing is not trusted: the
    /// next refresh finds it no longer matches its record and downloads it again.
    @Test func downloadsADamagedCachedPackageAgain() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let good = handheldPackage(version: "0.9.5", target: gnu)
        let session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": offer(good, version: "0.9.5", target: gnu)])
        let cached = try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        let file = try #require(cached.url)
        var damaged = good
        damaged[damaged.count / 2] ^= 0xFF
        try damaged.write(to: file)
        // Its record still matches it by size.
        #expect(cache.package("io.gizlet.live") == cached)
        let download = "https://dl.test/live-0.9.5-\(gnu).gzl"
        let downloads = StubProtocol.requests.filter { $0.url?.absoluteString == download }.count
        let refreshed = try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == download }.count == downloads + 1)
        #expect(refreshed == cached)
        #expect(try Data(contentsOf: file) == good)
        // Whole again, it is not downloaded a third time.
        _ = try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == download }.count == downloads + 1)
    }

    /// Cleanup leaves a folder a download is writing in alone: the `.part` file
    /// and the package about to be recorded stay, and so does the folder.
    @Test func cleanupLeavesADownloadingFolderAlone() throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let folder = directory.appendingPathComponent("io.gizlet.live")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = "io.gizlet.live-1.0.0-\(gnu)-lite.gzl", new = "io.gizlet.live-1.0.1-\(gnu)-lite.gzl"
        for name in [old, old + ".json", new + ".part", new] { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        let current = CachedHandheldPackage(id: "io.gizlet.live", version: "1.0.0", kind: "app", size: 1, sha256: sha, repo: "github.com/gizlet/live",
                                            repositoryID: 1, channel: .stable, url: folder.appendingPathComponent(old))
        HandheldDownloads.shared.begin(folder)
        cache.removeOlderVersions(of: "io.gizlet.live", keeping: current)
        cache.prune(keeping: [])
        cache.remove("io.gizlet.live")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4)
        HandheldDownloads.shared.end(folder)
        #expect(!HandheldDownloads.shared.isActive(folder))
        cache.removeOlderVersions(of: "io.gizlet.live", keeping: current)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == [old, old + ".json"])
    }

    /// A prune while a package downloads does not make the download fail.
    @Test func aDownloadSurvivesCleanupWhileItRuns() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let package = handheldPackage(version: "2.0.0", target: gnu)
        let session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": offer(package, version: "2.0.0", target: gnu)])
        let folder = directory.appendingPathComponent("io.gizlet.live")
        StubProtocol.onLoad["https://dl.test/live-2.0.0-\(gnu).gzl"] = {
            // As collectGarbage or a refresh would, while the download is under way.
            cache.prune(keeping: [])
            cache.remove("io.gizlet.live")
        }
        let cached = try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        #expect(try Data(contentsOf: try #require(cached.url)) == package)
        #expect(cache.package("io.gizlet.live") == cached)
        #expect(!HandheldDownloads.shared.isActive(folder))
    }

    /// A Publish page row installs its own release, such as the spare development build, not the
    /// one its channel offers now; the channel stays the row's, for the updates that follow.
    @Test func downloadsTheReleaseARowNamesWhateverTheChannelOffers() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let spare = handheldPackage(version: "0.9.0", target: gnu)
        let spareURL = "https://dl.test/live-0.9.0-spare.gzl"
        let release = """
            {"repo": "github.com/gizlet/live", "tag": "v0.9.0", "version": "0.9.0", "status": "ready", "revision": 1, "packages": [
              {"file": "live.dmg", "target": "aarch64-apple-darwin", "tier": "full", "size": 3, "sha256": "\(sha)", "url": "https://dl.test/live.dmg"},
              {"file": "live.gzl", "target": "\(gnu)", "tier": "lite", "size": \(spare.count), "sha256": "\(sha256(of: spare))", "url": "\(spareURL)"}]}
            """
        let session = StubProtocol.session([
            "\(installURL)?target=\(gnu)&tier=lite&channel=dev&split=2": offer(handheldPackage(version: "0.9.1", target: gnu), version: "0.9.1", target: gnu),
            "https://store.test/api/v1/gizlets/github.com/gizlet/live/releases/v0.9.0": .init(status: 200, body: Data(release.utf8)),
            spareURL: .init(status: 200, body: spare),
        ])
        let newest = "https://dl.test/live-0.9.1-\(gnu).gzl"
        let newestDownloads = StubProtocol.requests.filter { $0.url?.absoluteString == newest }.count
        let pinned = try await cache.download(repo: "github.com/gizlet/live", tag: "v0.9.0", channel: .dev, site: site, session: session)
        #expect(pinned.version == "0.9.0" && pinned.channel == .dev && pinned.repositoryID == 901234567)
        #expect(try Data(contentsOf: try #require(pinned.url)) == spare)
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == newest }.count == newestDownloads)
        // The release the channel offers is downloaded as the channel's.
        let current = try await cache.download(repo: "github.com/gizlet/live", tag: "v0.9.1", channel: .dev, site: site, session: session)
        #expect(current.version == "0.9.1")
        // A release with no handheld package is none to install.
        let noHandheld = StoreRelease(repo: "github.com/gizlet/live", tag: "v0.8.0", version: "0.8.0", status: "ready",
                                      packages: [StorePackage(file: "live.dmg", target: "aarch64-apple-darwin", tier: "full", size: 3, sha256: sha, url: nil)])
        let offered = try JSONDecoder().decode(StoreOffer.self, from: offer(spare).body)
        #expect(HandheldCache.offer(offered, as: noHandheld, for: .r36) == nil)
    }

    /// The newest release dropped its handheld package, and only the row's older one has it: the
    /// app's repository and ID come from what the Store installs for another of the release's targets.
    @Test func downloadsAnOlderReleaseWhenOnlyItHasAHandheldPackage() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let older = handheldPackage(version: "0.8.0", target: gnu)
        let olderURL = "https://dl.test/live-0.8.0-only.gzl"
        let release = """
            {"repo": "github.com/gizlet/live", "tag": "v0.8.0", "version": "0.8.0", "status": "ready", "packages": [
              {"file": "live.dmg", "target": "aarch64-apple-darwin", "tier": "full", "size": 3, "sha256": "\(sha)", "url": "https://dl.test/live.dmg"},
              {"file": "live.gzl", "target": "\(gnu)", "tier": "lite", "size": \(older.count), "sha256": "\(sha256(of: older))", "url": "\(olderURL)"}]}
            """
        let session = StubProtocol.session([
            "\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": noGNU,
            "\(installURL)?target=\(CardTarget.musl)&tier=lite&channel=stable&split=2": noGNU,
            "\(installURL)?target=aarch64-apple-darwin&tier=full&channel=stable&split=2": offer(Data("mac".utf8), version: "0.9.0", target: "aarch64-apple-darwin"),
            "https://store.test/api/v1/gizlets/github.com/gizlet/live/releases/v0.8.0": .init(status: 200, body: Data(release.utf8)),
            olderURL: .init(status: 200, body: older),
        ])
        let pinned = try await cache.download(repo: "github.com/gizlet/live", tag: "v0.8.0", channel: .stable, site: site, session: session)
        #expect(pinned.id == "io.gizlet.live" && pinned.version == "0.8.0" && pinned.channel == .stable && pinned.repositoryID == 901234567)
        #expect(try Data(contentsOf: try #require(pinned.url)) == older)
    }

    /// A development-only gizlet whose newest build is only for macOS and whose spare is only for
    /// handhelds: the spare's targets share none with what the Store installs now, so the app's
    /// repository and ID come from the targets of the release its page shows.
    @Test func downloadsASpareWhoseTargetsTheNewestBuildDoesNotHave() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let spare = handheldPackage(version: "0.7.0", target: gnu)
        let spareURL = "https://dl.test/live-0.7.0-handheld-only.gzl"
        let release = """
            {"repo": "github.com/gizlet/live", "tag": "v0.7.0", "version": "0.7.0", "status": "ready", "packages": [
              {"file": "live.gzl", "target": "\(gnu)", "tier": "lite", "size": \(spare.count), "sha256": "\(sha256(of: spare))", "url": "\(spareURL)"}]}
            """
        let detail = #"{"repo": "github.com/gizlet/live", "id": "io.gizlet.live", "name": "Live", "kind": "app", "targets": ["aarch64-apple-darwin"], "tiers": ["full"]}"#
        let notFound = StubProtocol.Response(status: 404, body: Data(#"{"error": {"code": "not_found", "message": "no stable release"}}"#.utf8))
        let session = StubProtocol.session([
            "\(installURL)?target=\(gnu)&tier=lite&channel=dev&split=2": noGNU,
            "\(installURL)?target=\(CardTarget.musl)&tier=lite&channel=dev&split=2": noGNU,
            "https://store.test/api/v1/gizlets/github.com/gizlet/live/releases/v0.7.0": .init(status: 200, body: Data(release.utf8)),
            "https://store.test/api/v1/gizlets/github.com/gizlet/live": .init(status: 200, body: Data(detail.utf8)),
            "\(installURL)?target=\(gnu)&tier=full&channel=stable&split=2": notFound,
            "\(installURL)?target=\(gnu)&tier=full&channel=dev&split=2": noGNU,
            "\(installURL)?target=aarch64-apple-darwin&tier=full&channel=dev&split=2": offer(Data("mac".utf8), version: "0.7.1", target: "aarch64-apple-darwin"),
            spareURL: .init(status: 200, body: spare),
        ])
        let pinned = try await cache.download(repo: "github.com/gizlet/live", tag: "v0.7.0", channel: .dev, site: site, session: session)
        #expect(pinned.id == "io.gizlet.live" && pinned.version == "0.7.0" && pinned.channel == .dev && pinned.repositoryID == 901234567)
        #expect(try Data(contentsOf: try #require(pinned.url)) == spare)
    }

    /// A file a pending card change copies outlives a newer version, an unstar and a prune.
    @Test func keepsFilesPendingChangesCopy() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        var session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": offer(handheldPackage(version: "1.0.0", target: gnu), version: "1.0.0", target: gnu)])
        let old = try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        let pending = try #require(old.url)
        session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": offer(handheldPackage(version: "1.0.1", target: gnu), version: "1.0.1", target: gnu)])
        let new = try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        cache.removeOlderVersions(of: "io.gizlet.live", keeping: new, protecting: [pending])
        #expect(FileManager.default.fileExists(atPath: pending.path))
        #expect(FileManager.default.fileExists(atPath: pending.path + ".json"))
        cache.remove("io.gizlet.live", protecting: [pending])
        #expect(FileManager.default.fileExists(atPath: pending.path))
        #expect(!FileManager.default.fileExists(atPath: try #require(new.url).path))
        cache.prune(keeping: [], protecting: [pending])
        #expect(FileManager.default.fileExists(atPath: pending.path))
        // Once the change is written or dropped, it goes.
        cache.prune(keeping: [])
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("io.gizlet.live").path))
    }

    @Test func refusesADamagedDownloadOrAPackageThatIsNotTheApp() async throws {
        let directory = try temporaryDirectory()
        let cache = HandheldCache(directory: directory)
        let good = handheldPackage(version: "0.9.3", target: gnu)
        var response = offer(good, version: "0.9.3", target: gnu)
        var damaged = good
        damaged[damaged.count / 2] ^= 0xFF
        StubProtocol.responses["https://dl.test/live-0.9.3-\(gnu).gzl"] = .init(status: 200, body: damaged)
        var session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": response])
        await #expect(throws: DownloadError.checksumMismatch) { try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session) }
        // The Store's checksum matches, but the package inside is another app.
        let other = handheldPackage(id: "io.gizlet.other", version: "0.9.4", target: gnu)
        response = offer(other, version: "0.9.4", target: gnu)
        session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": response])
        await #expect(throws: HandheldPackageProblem.id(expected: "io.gizlet.live", found: "io.gizlet.other")) {
            try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session)
        }
        #expect(cache.package("io.gizlet.live") == nil)
    }

    @Test func saysWhenThereIsNoHandheldPackage() async throws {
        let cache = HandheldCache(directory: try temporaryDirectory())
        let session = StubProtocol.session([
            "\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": noGNU,
            "\(installURL)?target=\(CardTarget.musl)&tier=lite&channel=stable&split=2": noGNU,
        ])
        await #expect(throws: HandheldCacheError.noHandheldPackage) { try await cache.update(repo: "github.com/gizlet/live", channel: .stable, site: site, session: session) }
    }

    @Test func keepsStarredStoreRecordsWithTheirIcons() throws {
        let root = DataRoot(url: try temporaryDirectory())
        let favorites = FavoriteGizlets(root: root)
        var summary = try JSONDecoder().decode(StoreSummary.self, from: Data(#"{"repo": "github.com/gizlet/garden", "id": "io.gizlet.garden", "name": "Pixel Garden", "targets": ["aarch64-unknown-linux-gnu"], "tiers": ["full"]}"#.utf8))
        try favorites.save(FavoriteGizlet(summary, channel: .stable), for: summary.appID)
        try favorites.saveIcon(Data([1, 2, 3]), for: summary.appID)
        let record = try #require(favorites.all()["io.gizlet.garden"])
        #expect(record.handheld == false)
        #expect(record.needsFullTier)
        #expect(favorites.savedIcon("io.gizlet.garden") != nil)
        summary.tiers = ["lite", "full"]
        #expect(summary.hasHandheldPackage)
        favorites.remove("io.gizlet.garden")
        #expect(favorites.all().isEmpty)
        #expect(favorites.savedIcon("io.gizlet.garden") == nil)
    }

    /// Profile B uninstalls a Store gizlet only profile A stars: its repository
    /// and channel stay, so A's star still gets its handheld package.
    @Test func anotherProfilesStarKeepsTheStoreRecordOfAnUninstalledGizlet() throws {
        let directory = try temporaryDirectory()
        let root = DataRoot(url: directory)
        let profiles = Profiles(root: root)
        let a = try profiles.create(name: "A"), b = try profiles.create(name: "B")
        try ProfileStore(directory: profiles.directory(a.id)).save(ProfileSettings(favorites: ["dev.example.hello"]))
        try profiles.switchTo(b.id)
        #expect(!ProfileStore(directory: profiles.directory(b.id)).loadSettings().favorites.contains("dev.example.hello"))
        #expect(profiles.allFavorites() == ["dev.example.hello"])

        let app = try AppLibrary(root: root).install(write(makePackage(), to: directory))
        let origin = StoreOrigin(repo: "github.com/dev/hello", repositoryID: 7, version: "1.0.0", tag: "v1.0.0", sha256: sha, channel: .dev)
        let favorites = FavoriteGizlets(root: root)
        #expect(try favorites.keepStoreRecord(of: app, origin: origin, starred: profiles.allFavorites()))
        let record = try #require(favorites.all()["dev.example.hello"])
        #expect(record.repo == "github.com/dev/hello")
        #expect(record.channel == .dev)
        #expect(record.name == "Hello")
        // Starred nowhere, nothing is kept.
        #expect(try !favorites.keepStoreRecord(of: app, origin: origin, starred: ["io.gizlet.other"]))

        // A record kept from the Store keeps its fields and takes the install's channel.
        let other = FavoriteGizlets(root: DataRoot(url: try temporaryDirectory("\(#function)-store")))
        try other.save(FavoriteGizlet(repo: "github.com/dev/hello", name: "Hello from the Store", category: "game", channel: .stable, handheld: true),
                       for: "dev.example.hello")
        #expect(try other.keepStoreRecord(of: app, origin: origin, starred: ["dev.example.hello"]))
        let kept = try #require(other.all()["dev.example.hello"])
        #expect(kept.name == "Hello from the Store" && kept.category == "game" && kept.handheld == true)
        #expect(kept.channel == .dev)
    }
}

@Suite struct CardContentsTests {
    @Test func readsInfoResultsAndKeepsWhatItCannotRead() throws {
        let json = """
            {"free_bytes": 19542101196,
             "packages": [{"kind": "app", "id": "io.gizlet.hello", "manifest": {"id": "io.gizlet.hello", "name": "hello", "version": "0.1.0", "names": {"zh-CN": "你好"}}},
                          {"kind": "service", "id": "io.gizlet.tailscale", "manifest": {"schema": 2, "kind": "service", "version": "0.2.0-dev.14"}},
                          {"id": 7}],
             "origins": {"io.gizlet.tailscale": {"repo": "github.com/gizlet/tailscale", "category": "app", "repository_id": 5, "version": "0.2.0-dev.14", "tag": "t", "sha256": "s", "channel": "dev"},
                         "io.gizlet.bad": {"nope": true}},
             "info": {"schema": 1, "model": "R36S V30", "targets": ["aarch64-unknown-linux-gnu"], "tier": "lite", "base": "v0.5.0", "inbox": 1},
             "plan": null,
             "results": {"schema": 1, "plan": "20261207T093012Z-7f3a", "from": "Gizlet for macOS 0.2.0", "started": "2026-12-07T09:41:02Z", "finished": "2026-12-07T09:42:31Z",
                         "results": [{"op": "uninstall", "id": "io.gizlet.hello", "status": "done", "at": "x"},
                                     {"op": "install", "id": "io.gizlet.live", "version": "0.9.1", "status": "done", "at": "x"},
                                     {"op": "system", "tag": "v0.5.1", "status": "rejected", "code": "signature", "message": "bundle signature does not verify", "at": "x"}]},
             "inbox": [{"name": "results.json", "bytes": 512}],
             "profiles": [{"id": "0123456789abcdef", "name": "小明"}, {"id": "../etc", "name": "x"}]}
            """
        let contents = try JSONDecoder().decode(CardContents.self, from: Data(json.utf8))
        #expect(contents.freeBytes == 19542101196)
        #expect(contents.packages.map(\.id) == ["io.gizlet.hello", "io.gizlet.tailscale"])
        #expect(contents.packages[0].name(for: "zh-CN") == "你好")
        #expect(contents.packages[1].kind == .service)
        #expect(contents.origins.keys.sorted() == ["io.gizlet.tailscale"])
        #expect(contents.origins["io.gizlet.tailscale"]?.channel == .dev)
        #expect(contents.origins["io.gizlet.tailscale"]?.shortRepo == "gizlet/tailscale")
        #expect(contents.info?.base == "v0.5.0")
        #expect(contents.plan == nil && !contents.planUnreadable)
        let results = try #require(contents.results)
        #expect(results.done.count == 2)
        #expect(results.rejected.first?.code == "signature")
        #expect(results.date == ISO8601DateFormatter().date(from: "2026-12-07T09:42:31Z"))
        #expect(contents.profiles == [CardProfile(id: "0123456789abcdef", name: "小明")])
        #expect(contents.profiles[0].home == "profiles/0123456789abcdef/home")
        // An older system does not say whether it runs services as root.
        #expect(contents.info?.unprivileged == nil)
        // An older gizlet-card says neither what packages take nor which profile starts next.
        #expect(contents.installedBytes.isEmpty)
        #expect(contents.bootProfile == nil)
    }

    /// gizlet-card 0.2.0 says what each installed package takes and which profile boots next.
    @Test func readsWhatPackagesTakeAndTheBootProfile() throws {
        let json = """
            {"free_bytes": 100, "boot_profile": "0123456789abcdef",
             "packages": [{"kind": "app", "id": "io.gizlet.hello", "manifest": {"version": "0.1.0"}, "bytes": 45056},
                          {"kind": "app", "id": "io.gizlet.odd", "manifest": {"version": "1"}, "bytes": "many"}],
             "origins": {}, "info": null, "plan": null, "results": null, "inbox": [], "profiles": []}
            """
        let contents = try JSONDecoder().decode(CardContents.self, from: Data(json.utf8))
        #expect(contents.bootProfile == "0123456789abcdef")
        #expect(contents.packages.map(\.bytes) == [45056, nil])
        #expect(contents.installedBytes == ["io.gizlet.hello": 45056])
        let none = try JSONDecoder().decode(CardContents.self, from: Data(#"{"free_bytes": 1, "boot_profile": null}"#.utf8))
        #expect(none.bootProfile == nil)
    }

    /// gizlet-card 0.1.1 says what each inbox package takes unpacked; an older
    /// one, or a value this version cannot read, leaves the entry as it was.
    @Test func readsTheUnpackedSizesOfInboxPackages() throws {
        let json = """
            {"free_bytes": 1,
             "inbox": [{"name": "a.gzl", "bytes": 6000, "unpacked_bytes": 20000, "unpacked_entries": 3},
                       {"name": "b.gzl", "bytes": 6000},
                       {"name": "c.gzl", "bytes": 6000, "unpacked_bytes": "lots", "unpacked_entries": -1},
                       {"name": "system-v0.5.1", "bytes": 4096}]}
            """
        let contents = try JSONDecoder().decode(CardContents.self, from: Data(json.utf8))
        #expect(contents.inbox == [CardInboxEntry(name: "a.gzl", bytes: 6000, unpackedBytes: 20000, unpackedEntries: 3),
                                   CardInboxEntry(name: "b.gzl", bytes: 6000), CardInboxEntry(name: "c.gzl", bytes: 6000),
                                   CardInboxEntry(name: "system-v0.5.1", bytes: 4096)])
        // The sum in whole blocks, a block for each entry and one for the package's folder.
        #expect(contents.inbox[0].unpackedEstimate == 20480 + 4 * 4096)
        #expect(contents.inbox[1].unpackedEstimate == nil)
        #expect(CardInboxEntry(name: "a.gzl", bytes: 1, unpackedBytes: 5).unpackedEstimate == nil)
        // Nonsense from a damaged card saturates instead of overflowing.
        let huge = try #require(CardInboxEntry(name: "x.gzl", bytes: 1, unpackedBytes: .max, unpackedEntries: .max).unpackedEstimate)
        #expect(huge >= 1 << 52)
    }

    /// From the sum of its entries' sizes and their count, the estimate is
    /// never below what `HandheldPackage.inspect` counts for the same package.
    @Test func theCardsEstimateCoversWhatThisMacCounts() throws {
        let directory = try temporaryDirectory()
        let files = [ZipFile(name: "bin/live", data: Data(repeating: 7, count: 10_000), mode: 0o100755),
                     ZipFile(name: "share/a.txt", data: Data("a".utf8)), ZipFile(name: "share/b/c.txt", data: Data(repeating: 1, count: 4097))]
        let url = try write(makePackage(manifest: handheldManifest(), files: files), to: directory, name: "live.gzl")
        let package = try HandheldPackage.inspect(url, for: .r36)
        let zip = try ZipArchive(url: url)
        let entry = CardInboxEntry(name: package.inboxName, bytes: package.size, unpackedBytes: zip.entries.reduce(UInt64(0)) { $0 + $1.size },
                                   unpackedEntries: UInt64(zip.entries.count))
        let estimate = try #require(entry.unpackedEstimate)
        #expect(estimate >= package.unpackedBytes)
        #expect(estimate <= package.unpackedBytes + 4096 * UInt64(zip.entries.count + 1))
    }

    @Test func aPlanOfANewerSchemaIsKeptAsUnreadable() throws {
        let json = #"{"free_bytes": 1, "plan": {"schema": 4, "id": "x", "changes": []}}"#
        let contents = try JSONDecoder().decode(CardContents.self, from: Data(json.utf8))
        #expect(contents.plan == nil)
        #expect(contents.planUnreadable)
    }

    @Test func readsRuntimesWithInlineOriginAndDependentsSeparately() throws {
        let json = """
            {"free_bytes": 1000,
             "packages": [{"kind": "app", "id": "io.gizlet.game", "manifest": {"schema": 3, "kind": "app", "id": "io.gizlet.game", "name": "Game", "version": "1.0.0", "runner": "github.com/gizlet/love2d", "payload": "package.sqfs"}, "bytes": 4096},
                          {"kind": "runtime", "id": "io.gizlet.rt", "manifest": {"schema": 3, "kind": "runtime", "id": "io.gizlet.rt", "name": "Love2D", "version": "11.5.0"},
                           "bytes": 8192, "origin": {"repo": "gizlet.io/idy/rt", "repository_id": null, "channel": "dev", "version": "11.5.0"},
                           "dependents": ["io.gizlet.game"]}],
             "origins": {}, "inbox": [], "profiles": []}
            """
        let contents = try JSONDecoder().decode(CardContents.self, from: Data(json.utf8))
        #expect(contents.userPackages.map(\.id) == ["io.gizlet.game"])
        #expect(contents.runtimePackages.map(\.id) == ["io.gizlet.rt"])
        #expect(contents.runtimePackages.first?.dependents == ["io.gizlet.game"])
        #expect(contents.origin(for: "io.gizlet.rt")?.repo == "gizlet.io/idy/rt")
        #expect(contents.origin(for: "io.gizlet.rt")?.channel == .dev)
        #expect(contents.origin(for: "io.gizlet.rt")?.repositoryID == nil)

        let plan = try CardPlan.build([
            .install(StagedPackage(id: "io.gizlet.game", version: "1.0.0", kind: .app, file: "io.gizlet.game-1.0.0-aarch64-unknown-linux-gnu-lite.gzl",
                                   size: 10, sha256: String(repeating: "a", count: 64), unpackedBytes: 4096, source: nil, store: nil, favorite: false)),
            .install(StagedPackage(id: "io.gizlet.rt", version: "11.5.0", kind: .runtime, file: "io.gizlet.rt-11.5.0-aarch64-unknown-linux-gnu-lite.gzl",
                                   size: 20, sha256: String(repeating: "b", count: 64), unpackedBytes: 4096, source: nil,
                                   store: StoreReference(repo: "gizlet.io/idy/rt", repositoryID: nil, channel: .stable), favorite: false)),
        ], id: "p1", from: "t", created: Date())
        #expect(plan.plan?.changes.map(\.kind) == ["runtime", "app"])
    }
}

@Suite struct BootPartitionTests {
    /// A card's first 3 MiB: the MBR, then a FAT16 boot partition from 1 MiB
    /// with `features` and a two-cluster `gizlet.log`.
    static func card(features: String = "card-inbox\nother\n") -> Data {
        var disk = Data(count: 3 << 20)
        func put16(_ value: Int, _ offset: Int) { disk[offset] = UInt8(value & 0xFF); disk[offset + 1] = UInt8(value >> 8 & 0xFF) }
        func put32(_ value: UInt32, _ offset: Int) { for i in 0..<4 { disk[offset + i] = UInt8(value >> (8 * UInt32(i)) & 0xFF) } }
        put32(0x3633_5030, 440)
        disk[510] = 0x55
        disk[511] = 0xAA
        for (entry, type, start, count) in [(446, UInt8(0x0E), UInt32(2048), UInt32(2048)), (462, 0x83, 4096, 1024), (478, 0x83, 6144, 4096)] {
            disk[entry + 4] = type
            put32(start, entry + 8)
            put32(count, entry + 12)
        }
        let boot = 1 << 20
        put16(512, boot + 11); disk[boot + 13] = 4; put16(1, boot + 14); disk[boot + 16] = 2; put16(512, boot + 17); put16(2048, boot + 19); put16(16, boot + 22)
        let root = boot + 33 * 512
        let data = root + 512 * 32
        func longName(_ name: String, at offset: Int) {
            disk[offset] = 0x41
            disk[offset + 11] = 0x0F
            let units = Array(name.utf16) + [0] + Array(repeating: UInt16(0xFFFF), count: 13)
            for (i, position) in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30].enumerated() { put16(Int(units[i]), offset + position) }
        }
        func shortName(_ name: String, cluster: Int, size: Int, at offset: Int) {
            disk.replaceSubrange(offset..<(offset + 11), with: Data(name.utf8))
            disk[offset + 11] = 0x20
            put16(cluster, offset + 26)
            put32(UInt32(size), offset + 28)
        }
        // A volume label first, as mkfs writes one.
        shortName("GIZLETBOOT ", cluster: 0, size: 0, at: root)
        disk[root + 11] = 0x08
        let featureBytes = Data(features.utf8)
        longName("features", at: root + 32)
        shortName("FEATURES   ", cluster: 2, size: featureBytes.count, at: root + 64)
        disk.replaceSubrange((data)..<(data + featureBytes.count), with: featureBytes)
        var log = Data(String(repeating: "[    0.100000] filler line of the kernel log\n", count: 50).utf8)
        log.append(Data("[    0.000000] Machine model: Game Console R36S V30\n".utf8))
        longName("gizlet.log", at: root + 96)
        shortName("GIZLET  LOG", cluster: 3, size: log.count, at: root + 128)
        let cluster = 4 * 512
        disk.replaceSubrange((data + cluster)..<(data + cluster + log.count), with: log)
        let fat = boot + 512
        put16(0xFFFF, fat + 2 * 2)
        put16(4, fat + 3 * 2)
        put16(0xFFFF, fat + 4 * 2)
        return disk
    }

    @Test func readsTheLayoutAndBootFilesWithoutMounting() throws {
        let disk = Self.card()
        let read: (UInt64, Int) throws -> Data = { offset, count in disk.subdata(in: Int(offset)..<min(disk.count, Int(offset) + count)) }
        let layout = try CardLayout.read(read)
        #expect(layout.bootStart == 1 << 20)
        #expect(layout.dataStart == 6144 * 512)
        #expect(layout.dataBytes == 4096 * 512)
        let boot = try BootInfo.read(layout: layout, read)
        #expect(boot.features == ["card-inbox", "other"])
        #expect(boot.supportsInbox)
        #expect(boot.model == "R36S V30")
        #expect(boot.machineModel == "Game Console R36S V30")
        #expect(try FATRootReader.file("missing", partitionStart: layout.bootStart, partitionBytes: layout.bootBytes, read: read) == nil)
    }

    @Test func readsThroughADescriptorInWholeSectors() throws {
        let directory = try temporaryDirectory()
        let url = try write(Self.card(features: "\n"), to: directory, name: "card.img")
        let fd = open(url.path, O_RDONLY)
        defer { close(fd) }
        #expect(try readBytes(fd, at: 441, count: 3) == Data([0x50, 0x33, 0x36]))
        let layout = try CardLayout.read { try readBytes(fd, at: $0, count: $1) }
        let boot = try BootInfo.read(layout: layout) { try readBytes(fd, at: $0, count: $1) }
        #expect(!boot.supportsInbox)
        #expect(try readBytes(fd, at: UInt64(3 << 20) - 2, count: 10).count == 2)
    }

    @Test func refusesOtherCards() {
        var disk = Self.card()
        disk.replaceSubrange(440..<444, with: [0, 0, 0, 0])
        #expect(throws: FlashError.self) { try CardLayout.parse(mbr: disk.prefix(512)) }
        var badType = Self.card()
        badType[450] = 0x0b
        #expect(throws: FlashError.self) { try CardLayout.parse(mbr: badType.prefix(512)) }
        #expect(throws: FlashError.self) { try CardLayout.parse(mbr: Data(count: 512)) }
    }

    @Test func checksTheImagesUpdateModels() throws {
        func sector(_ text: String) -> Data { var data = Data(text.utf8); data.append(Data(count: 512 - data.count)); return data }
        let image = sector("GIZLET-UPDATE-MODELS-1\nGame Console R36S V30\nR36MAX2 (1024x768)\n")
        try UpdateModels.check(image: image, card: sector("old"), model: "Game Console R36S V30")
        try UpdateModels.check(image: image, card: image, model: nil)
        try UpdateModels.check(image: sector("no list"), card: sector("old"), model: nil)
        #expect(throws: FlashError.updateModel) { try UpdateModels.check(image: image, card: sector("old"), model: "Game Console R36S V20") }
        #expect(throws: FlashError.updateModel) { try UpdateModels.check(image: image, card: sector("old"), model: nil) }
        #expect(throws: FlashError.updateModel) { try UpdateModels.check(image: image, card: sector("old"), model: "GIZLET-UPDATE-MODELS-1") }
    }

    @Test func readsTheModelAndFeatures() {
        #expect(BootInfo.model(fromLog: Data("[    0.000000] Machine model: R36MAX2 (1024x768)\n".utf8)) == "R36MAX2 (1024x768)")
        #expect(BootInfo.machineModel(fromLog: Data("[    0.000000] Machine model: Game Console R36S V30\n".utf8)) == "Game Console R36S V30")
        #expect(BootInfo.model(fromLog: Data("Machine model: no timestamp\n".utf8)) == nil)
        #expect(BootInfo.features(Data("card-inbox\r\n# comment\n\n  x  \n".utf8)) == ["card-inbox", "x"])
    }

    @Test func parsesMultiSoCAndFutureCardLayouts() throws {
        for (signature, expected) in [
            (CardLayout.diskSignature, OSBoard.rk3326),
            (CardLayout.rk3566DiskSignature, OSBoard.rk3566),
            (CardLayout.h700DiskSignature, OSBoard.h700),
            (CardLayout.h700Lpddr3DiskSignature, OSBoard.h700Lpddr3),
            (CardLayout.a133DiskSignature, OSBoard.a133),
            (0x5256_3634, nil),
        ] as [(UInt32, OSBoard?)] {
            var disk = Self.card()
            for i in 0..<4 {
                disk[440 + i] = UInt8((signature >> (8 * UInt32(i))) & 0xFF)
            }
            let layout = try CardLayout.parse(mbr: disk.prefix(512))
            #expect(layout.diskSignature == signature)
            #expect(layout.board == expected)
        }
        #expect(OSBoard.h700.canonical == .h700)
        #expect(OSBoard.h700Lpddr3.canonical == .h700Lpddr3)
        #expect(OSBoard.h700.compatibleBoards == [.h700])
        #expect(OSBoard.h700Lpddr3.compatibleBoards == [.h700Lpddr3])
        #expect(OSBoard.h700.dtbFamily == .h700)
        #expect(OSBoard.h700Lpddr3.dtbFamily == .h700)
        #expect(OSBoard.h700.displayName == "H700 LPDDR4")
        #expect(OSBoard.h700Lpddr3.displayName == "H700 LPDDR3")
        #expect(CardLayout.sharesStartBoards(CardLayout.h700DiskSignature, CardLayout.h700Lpddr3DiskSignature))
        #expect(!CardLayout.sharesStartBoards(CardLayout.h700DiskSignature, CardLayout.a133DiskSignature))
    }

    @Test func detectsCardSoCFromBootPartitionSignalsAndIgnoresSymlinks() throws {
        // 1. dtbs/boards.json PARTUUID root (including mixed /dev/mmcblk1p2 + PARTUUID on RK3326).
        let a133Dir = try temporaryDirectory()
        let a133Dtbs = a133Dir.appendingPathComponent("dtbs", isDirectory: true)
        try FileManager.default.createDirectory(at: a133Dtbs, withIntermediateDirectories: true)
        try Data(#"{"schema_version":1,"supports_auto":false,"default_dtb":"sun50i-a133-trimui-brick-pro.dtb","boards":[{"id":"trimui-brick-pro","dtb":"sun50i-a133-trimui-brick-pro.dtb","name":"TRIMUI Brick Pro","hint":{},"root":"PARTUUID=41313333-02"}]}"#.utf8)
            .write(to: a133Dtbs.appendingPathComponent("boards.json"))
        #expect(BootInfo.read(volume: a133Dir).board == .a133)

        let rkCatalog = BoardCatalog(
            supportsAuto: true,
            defaultDTB: "r36s-v30.dtb",
            boards: [
                BoardOption(id: "r36-max2", dtb: "r36max-1024.dtb", name: "R36MAX2", root: "/dev/mmcblk1p2"),
                BoardOption(id: "r36s-v30", dtb: "r36s-v30.dtb", name: "R36S V30", root: "PARTUUID=36335030-02"),
            ]
        )
        #expect(rkCatalog.detectedBoard == .rk3326)

        let rk3566Catalog = BoardCatalog(
            supportsAuto: false,
            defaultDTB: "rg353v.dtb",
            boards: [
                BoardOption(id: "rg353v", dtb: "rg353v.dtb", name: "Anbernic RG353V", root: "PARTUUID=33353636-02"),
            ]
        )
        #expect(rk3566Catalog.detectedBoard == .rk3566)

        let h700Lpddr3Dir = try temporaryDirectory()
        let h700Lpddr3Dtbs = h700Lpddr3Dir.appendingPathComponent("dtbs", isDirectory: true)
        try FileManager.default.createDirectory(at: h700Lpddr3Dtbs, withIntermediateDirectories: true)
        try Data(#"{"schema_version":1,"supports_auto":false,"default_dtb":"sun50i-h700-anbernic-rg35xx-plus.dtb","boards":[{"id":"rg35xx-pro","dtb":"sun50i-h700-anbernic-rg35xx-pro.dtb","name":"Anbernic RG35XX Pro","hint":{},"root":"PARTUUID=48373033-02"}]}"#.utf8)
            .write(to: h700Lpddr3Dtbs.appendingPathComponent("boards.json"))
        try Data([0]).write(to: h700Lpddr3Dtbs.appendingPathComponent("sun50i-h700-anbernic-rg35xx-pro.dtb"))
        #expect(BootInfo.read(volume: h700Lpddr3Dir).board == .h700Lpddr3)

        // 2. Binary U-Boot header + ASCII PARTUUID in boot.scr.
        let bootScrDir = try temporaryDirectory()
        var scr = Data([0x27, 0x05, 0x19, 0x56, 0xFF, 0xFE, 0x00, 0x80])
        scr.append(Data("setenv gizlet_root PARTUUID=48373030-02\n".utf8))
        try scr.write(to: bootScrDir.appendingPathComponent("boot.scr"))
        #expect(BootInfo.read(volume: bootScrDir).board == .h700)

        let bootScrLpddr3Dir = try temporaryDirectory()
        var scrLpddr3 = Data([0x27, 0x05, 0x19, 0x56, 0xFF, 0xFE, 0x00, 0x80])
        scrLpddr3.append(Data("setenv gizlet_root PARTUUID=48373033-02\n".utf8))
        try scrLpddr3.write(to: bootScrLpddr3Dir.appendingPathComponent("boot.scr"))
        #expect(BootInfo.read(volume: bootScrLpddr3Dir).board == .h700Lpddr3)

        // 2b. Rootless H700 boards.json must not shadow an explicit LPDDR3 PARTUUID in boot.scr.
        let rootlessDir = try temporaryDirectory()
        let rootlessDtbs = rootlessDir.appendingPathComponent("dtbs", isDirectory: true)
        try FileManager.default.createDirectory(at: rootlessDtbs, withIntermediateDirectories: true)
        try Data(#"{"schema_version":1,"supports_auto":false,"default_dtb":"sun50i-h700-anbernic-rg35xx-plus.dtb","boards":[{"id":"rg35xx-pro","dtb":"sun50i-h700-anbernic-rg35xx-pro.dtb","name":"Anbernic RG35XX Pro","hint":{},"root":""}]}"#.utf8)
            .write(to: rootlessDtbs.appendingPathComponent("boards.json"))
        try Data([0]).write(to: rootlessDtbs.appendingPathComponent("sun50i-h700-anbernic-rg35xx-pro.dtb"))
        try scrLpddr3.write(to: rootlessDir.appendingPathComponent("boot.scr"))
        #expect(BootInfo.read(volume: rootlessDir).board == .h700Lpddr3)

        // 3. DTB filenames: dtbs/ takes precedence over root, conflicting SoCs yield nil.
        let dtbDir = try temporaryDirectory()
        let nested = dtbDir.appendingPathComponent("dtbs", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data([0]).write(to: nested.appendingPathComponent("sun50i-a133-trimui-brick-pro.dtb"))
        try Data([0]).write(to: dtbDir.appendingPathComponent("rk3326-r35s-linux.dtb"))
        #expect(BootInfo.read(volume: dtbDir).board == .a133)
        #expect(BootInfo.board(fromDTBNames: ["sun50i-a133-trimui-brick-pro.dtb", "sun50i-h700-anbernic-rg35xx-plus.dtb"]) == nil)

        // 4. Machine model fallback from gizlet.log.
        let logDir = try temporaryDirectory()
        try Data("[    0.000000] Machine model: TRIMUI Brick Pro\n".utf8).write(to: logDir.appendingPathComponent("gizlet.log"))
        #expect(BootInfo.read(volume: logDir).board == .a133)
        #expect(BootInfo.board(fromMachineModel: "Anbernic RG35XX Plus") == .h700)
        #expect(BootInfo.board(fromMachineModel: "Anbernic RG353V") == .rk3566)
        #expect(BootInfo.board(fromMachineModel: "Game Console R36S V30") == .rk3326)

        // 5. Symlinks on the boot volume are ignored (O_NOFOLLOW).
        let outside = try temporaryDirectory()
        let realScr = outside.appendingPathComponent("real-boot.scr")
        try Data("setenv gizlet_root PARTUUID=41313333-02\n".utf8).write(to: realScr)
        let symDir = try temporaryDirectory()
        try FileManager.default.createSymbolicLink(at: symDir.appendingPathComponent("boot.scr"), withDestinationURL: realScr)
        #expect(BootInfo.read(volume: symDir).board == nil)
    }

    @Test func decodesBoardCatalogSupportsAutoFlag() throws {
        let legacyJSON = #"{"schema_version":1,"default_dtb":"r36s-v30.dtb","boards":[{"id":"r36s-v30","dtb":"r36s-v30.dtb","name":"R36S V30","hint":{},"root":"PARTUUID=36335030-02"}]}"#
        let legacy = try JSONDecoder().decode(BoardCatalog.self, from: Data(legacyJSON.utf8))
        #expect(legacy.supportsAuto == true)
        #expect(legacy.defaultSelection == .auto)

        let manualJSON = #"{"schema_version":1,"supports_auto":false,"default_dtb":"sun50i-h700-anbernic-rg35xx-plus.dtb","boards":[{"id":"rg35xx-plus","dtb":"sun50i-h700-anbernic-rg35xx-plus.dtb","name":"Anbernic RG35XX Plus","hint":{},"root":"PARTUUID=48373030-02"}]}"#
        let manual = try JSONDecoder().decode(BoardCatalog.self, from: Data(manualJSON.utf8))
        #expect(manual.supportsAuto == false)
        #expect(manual.defaultSelection == .dtb("sun50i-h700-anbernic-rg35xx-plus.dtb"))
    }
}

@Suite struct HostFileTests {
    @Test func picksAFreeNameForAnExport() throws {
        let directory = try temporaryDirectory()
        #expect(availableName("a.txt", in: directory).lastPathComponent == "a.txt")
        try Data().write(to: directory.appendingPathComponent("a.txt"))
        try Data().write(to: directory.appendingPathComponent("a (2).txt"))
        #expect(availableName("a.txt", in: directory).lastPathComponent == "a (3).txt")
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("music"), withIntermediateDirectories: false)
        #expect(availableName("music", in: directory).lastPathComponent == "music (2)")
        try Data().write(to: directory.appendingPathComponent(".profile"))
        #expect(availableName(".profile", in: directory).lastPathComponent == ".profile (2)")
    }

    @Test func countsFilesInBlocksAndSkipsLinks() throws {
        let directory = try temporaryDirectory()
        let folder = directory.appendingPathComponent("songs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(count: 5000).write(to: folder.appendingPathComponent("a.mp3"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: URL(fileURLWithPath: "/System"))
        let file = directory.appendingPathComponent("b.txt")
        try Data(count: 1).write(to: file)
        #expect(hostBytes([folder, file]) == 4096 + 8192 + 4096)
    }
}

@Suite struct OSSystemBundleTests {
    let manifest = Data("""
        {"schema_version": 1, "tag": "v0.5.1", "boards": {},
         "ota": {"protocol": 2, "arch": "aarch64", "runtime_abi": 1,
                 "runtime": {"path": "runtime/gizlet-runtime-1.sqfs", "sha256": "\(String(repeating: "1", count: 64))", "bytes": 63995904},
                 "launcher": {"path": "launcher/gizlet-launcher-0.5.1.gizlet", "sha256": "\(String(repeating: "2", count: 64))", "bytes": 8151359}}}
        """.utf8)

    @Test func readsTheSignedRuntimeAndLauncher() throws {
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let bundle = try OSReleaseFeed(key: key).system(manifest: manifest, signature: signature, base: URL(string: "https://gizlet.io/assets/releases/v0.5.1/")!)
        #expect(bundle.tag == "v0.5.1")
        #expect(bundle.runtime.path == "runtime/gizlet-runtime-1.sqfs")
        #expect(bundle.launcher.bytes == 8151359)
        #expect(bundle.bytes > 63995904 + 8151359)
        let (otherKey, _) = try sshSign(Data("x".utf8), namespace: TrustedKeys.osReleaseNamespace)
        #expect(throws: FlashError.self) { try OSReleaseFeed(key: otherKey).system(manifest: manifest, signature: signature, base: URL(string: "https://gizlet.io/assets/releases/v0.5.1/")!) }
        #expect(throws: FlashError.self) { try OSReleaseFeed(key: key).system(manifest: manifest, signature: signature, base: URL(string: "https://gizlet.io/assets/releases/v0.5.0/")!) }
    }

    @Test func refusesPathsOutsideTheRelease() throws {
        let bad = Data(String(decoding: manifest, as: UTF8.self).replacingOccurrences(of: "runtime/gizlet-runtime-1.sqfs", with: "../x").utf8)
        let (key, signature) = try sshSign(bad, namespace: TrustedKeys.osReleaseNamespace)
        #expect(throws: FlashError.self) { try OSReleaseFeed(key: key).system(manifest: bad, signature: signature, base: URL(string: "https://gizlet.io/assets/releases/v0.5.1/")!) }
    }

    @Test func downloadsTheBundleBesideTheImages() async throws {
        let (key, signature) = try sshSign(manifest, namespace: TrustedKeys.osReleaseNamespace)
        let runtime = Data(repeating: 1, count: 3000), launcher = Data(repeating: 2, count: 2000)
        var text = String(decoding: manifest, as: UTF8.self)
        text = text.replacingOccurrences(of: String(repeating: "1", count: 64), with: sha256(of: runtime)).replacingOccurrences(of: "63995904", with: "3000")
        text = text.replacingOccurrences(of: String(repeating: "2", count: 64), with: sha256(of: launcher)).replacingOccurrences(of: "8151359", with: "2000")
        let signed = Data(text.utf8)
        let (key2, signature2) = try sshSign(signed, namespace: TrustedKeys.osReleaseNamespace)
        _ = (key, signature)
        let base = URL(string: "https://bundle.test/assets/releases/v0.5.1/")!
        let bundle = try OSReleaseFeed(key: key2).system(manifest: signed, signature: signature2, base: base)
        let session = StubProtocol.session([
            base.appendingPathComponent("runtime/gizlet-runtime-1.sqfs").absoluteString: .init(status: 200, body: runtime),
            base.appendingPathComponent("launcher/gizlet-launcher-0.5.1.gizlet").absoluteString: .init(status: 200, body: launcher),
        ])
        let root = try temporaryDirectory()
        let cache = OSBundleCache(root: root)
        // Two installs of one release at once: one downloads, the other waits and finds it complete.
        let runtimeURL = base.appendingPathComponent("runtime/gizlet-runtime-1.sqfs").absoluteString
        let before = StubProtocol.requests.filter { $0.url?.absoluteString == runtimeURL }.count
        async let one = cache.install(bundle, session: session)
        async let two = cache.install(bundle, session: session)
        let (folder, other) = try await (one, two)
        #expect(folder == other)
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == runtimeURL }.count == before + 1)
        #expect(cache.installed("v0.5.1")?.folder == folder)
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
        #expect(files == ["launcher", "launcher/gizlet-launcher-0.5.1.gizlet", "manifest.json", "manifest.json.sig", "runtime", "runtime/gizlet-runtime-1.sqfs"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("manifest.json")) == signed)
        // Checked before it goes on a card: as signed, then damaged and removed.
        try await cache.verify("v0.5.1", feed: OSReleaseFeed(key: key2))
        await #expect(throws: FlashError.self) { try await cache.verify("v0.5.1", feed: OSReleaseFeed(key: key)) }
        #expect(cache.installed("v0.5.1") == nil)
        _ = try await cache.install(bundle, session: session)
        try Data(repeating: 9, count: 3000).write(to: folder.appendingPathComponent("runtime/gizlet-runtime-1.sqfs"))
        await #expect(throws: FlashError.self) { try await cache.verify("v0.5.1", feed: OSReleaseFeed(key: key2)) }
        #expect(cache.installed("v0.5.1") == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        _ = try await cache.install(bundle, session: session)
        // Installing again with another release kept leaves both; the lock file stays.
        #expect(try await cache.install(bundle, keeping: ["v0.4.9"], session: session) == folder)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(".lock").path))
        #expect(cache.installed("v0.5.1") != nil)
    }
}

/// A scripted `gizlet-card serve`: it answers each request with the lines `answer` gives.
final class FakeCardTool: CardToolTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [[String: Any]] = []
    private var pending: [Data] = []
    private let available = DispatchSemaphore(value: 0)
    var answer: (_ request: [String: Any], _ id: Int) -> [String]
    private(set) var finished = false
    private(set) var terminated = false

    init(answer: @escaping (_ request: [String: Any], _ id: Int) -> [String]) {
        self.answer = answer
    }

    func send(_ line: Data) throws {
        guard !line.contains(0x0A) else { throw CardToolError(code: "protocol", message: "a request spans lines") }
        let request = try JSONSerialization.jsonObject(with: line) as! [String: Any]
        lock.withLock {
            requests.append(request)
            let lines = answer(request, request["id"] as! Int)
            for text in lines {
                pending.append(Data(text.utf8))
                available.signal()
            }
            // No answer: the helper's output ends.
            if lines.isEmpty { available.signal() }
        }
    }

    func receiveLine() throws -> Data? {
        available.wait()
        return lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
    }

    func finish() { finished = true }
    func terminate() { terminated = true }
}

@Suite struct CardToolClientTests {
    @Test func sendsOneRequestPerLineAndReadsItsResult() async throws {
        let tool = FakeCardTool { request, id in
            switch request["op"] as? String {
            case "open": [#"{"id":\#(id),"ok":true,"result":{"state":"recovered","writable":true,"free_bytes":123,"block_size":4096,"uuid":"cef58f4f-a7a3-40ac-9cb3-bd8d89aab65f"}}"#]
            case "ls": [#"{"id":\#(id),"ok":true,"result":{"entries":[{"name":"晴天.mp3","type":"file","bytes":5200000,"mtime":1796000000},{"name":"周杰伦","type":"dir","bytes":0,"mtime":1}]}}"#]
            default: [#"{"id":\#(id),"ok":false,"error":{"code":"invalid","message":"no"}}"#]
            }
        }
        let client = CardToolClient(transport: tool)
        let state = try await client.open()
        #expect(state == CardOpenState(state: "recovered", writable: true, freeBytes: 123, blockSize: 4096, uuid: "cef58f4f-a7a3-40ac-9cb3-bd8d89aab65f"))
        let entries = try await client.list("profiles/0123456789abcdef/home")
        #expect(entries.map(\.name) == ["晴天.mp3", "周杰伦"])
        #expect(entries[1].isDirectory)
        #expect(tool.requests.map { $0["op"] as? String } == ["open", "ls"])
        #expect(tool.requests.map { $0["id"] as? Int } == [1, 2])
        #expect(tool.requests[1]["path"] as? String == "profiles/0123456789abcdef/home")
    }

    @Test func passesOnProgressAndSkipsOtherRequestsEvents() async throws {
        let tool = FakeCardTool { _, id in [
            #"{"id":\#(id + 100),"ok":true,"result":{}}"#,
            #"{"id":\#(id),"progress":{"done":10,"total":40,"name":"x.gzl"}}"#,
            #"{"id":\#(id),"progress":{"done":40,"total":40,"name":"x.gzl"}}"#,
            #"{"id":\#(id),"ok":true,"result":{"written":1,"verified":true}}"#,
        ] }
        let client = CardToolClient(transport: tool)
        let seen = Seen()
        let plan = InboxPlan(id: "p", from: "f", created: "c", changes: [.uninstall("io.gizlet.hello", kind: .app)])
        let result = try await client.stage(plan: plan, files: [CardStageFile(name: "a.gzl", src: "/tmp/a.gzl", size: 3, sha256: sha)], dirs: []) { seen.add($0) }
        #expect(result == CardStageResult(written: 1, verified: true))
        #expect(seen.values.map(\.done) == [10, 40])
        #expect(seen.values.first?.fraction == 0.25)
        let request = try #require(tool.requests.first)
        #expect((request["plan"] as? [String: Any])?["id"] as? String == "p")
        #expect(((request["files"] as? [[String: Any]])?.first)?["src"] as? String == "/tmp/a.gzl")
        #expect((request["dirs"] as? [Any])?.isEmpty == true)
        // A null plan removes plan.json.
        _ = try await client.stage(plan: nil, files: [], dirs: [])
        #expect(tool.requests.last?["plan"] is NSNull)
        // Kept entries have no src at all.
        _ = try await client.stage(plan: plan, files: [CardStageFile(name: "a.gzl", src: nil, size: 3, sha256: sha)], dirs: [CardStageDirectory(name: "system-v0.5.1", src: nil)])
        let kept = try #require(tool.requests.last)
        #expect(((kept["files"] as? [[String: Any]])?.first).map { Set($0.keys) } == ["name", "size", "sha256"])
        #expect(((kept["dirs"] as? [[String: Any]])?.first).map { Set($0.keys) } == ["name"])
    }

    @Test func throwsTheHelpersErrors() async throws {
        let tool = FakeCardTool { request, id in
            switch request["op"] as? String {
            case "put":
                [#"{"id":\#(id),"ok":false,"error":{"code":"no_space","message":"no space","needed":2000,"free":1000}}"#]
            case "info":
                [#"{"id":\#(id),"ok":false,"error":{"code":"verify","message":"mismatch","offset":17397972992}}"#]
            default:
                []
            }
        }
        let client = CardToolClient(transport: tool)
        await #expect(throws: CardToolError(code: "no_space", message: "no space", needed: 2000, free: 1000)) {
            try await client.put(URL(fileURLWithPath: "/tmp/x"), into: "profiles/0123456789abcdef/home")
        }
        await #expect(throws: CardToolError(code: "verify", message: "mismatch", offset: 17397972992)) {
            try await client.info()
        }
        // The helper ended without answering.
        await #expect(throws: CardToolError.self) { try await client.check() }
        await #expect(throws: CardToolError.self) { try await client.check() }
    }

    @Test func closingEndsTheHelper() async throws {
        let tool = FakeCardTool { _, id in [#"{"id":\#(id),"ok":true,"result":{"check":{"ok":true,"problems":[]}}}"#] }
        let client = CardToolClient(transport: tool)
        let result = try await client.close()
        #expect(result.check == CardCheck(ok: true))
        #expect(tool.finished)
        await #expect(throws: CardToolError.self) { try await client.info() }
    }

    /// `install` and `uninstall` as contract §6 has them.
    @Test func installsAndUninstallsAnApp() async throws {
        let tool = FakeCardTool { request, id in
            switch request["op"] as? String {
            case "install": [#"{"id":\#(id),"progress":{"done":5,"total":10,"name":"bin/live"}}"#,
                             #"{"id":\#(id),"ok":true,"result":{"id":"io.gizlet.live","version":"0.9.1","files":3,"bytes":45056,"replaced":"0.9.0","starred":true}}"#]
            case "uninstall": [#"{"id":\#(id),"ok":true,"result":{"removed":false}}"#]
            default: [#"{"id":\#(id),"ok":false,"error":{"code":"invalid","message":"no"}}"#]
            }
        }
        let client = CardToolClient(transport: tool)
        let seen = Seen()
        let store = StoreReference(repo: "github.com/gizlet/live", repositoryID: 901234567, channel: .dev)
        let result = try await client.install(CardInstallRequest(source: .host(URL(fileURLWithPath: "/tmp/live.gzl")), size: 1234, sha256: sha,
                                                                 id: "io.gizlet.live", origin: store, favorite: true)) { seen.add($0) }
        #expect(result == CardInstallResult(id: "io.gizlet.live", version: "0.9.1", files: 3, bytes: 45056, replaced: "0.9.0", starred: true))
        #expect(seen.values.map(\.done) == [5])
        let request = try #require(tool.requests.first)
        #expect(request["src"] as? String == "/tmp/live.gzl")
        #expect(request["inbox"] == nil)
        #expect(request["size"] as? Int == 1234 && request["sha256"] as? String == sha && request["app"] as? String == "io.gizlet.live")
        // The request's own id is its number, which its answer carries.
        #expect(request["id"] as? Int == 1)
        #expect(request["favorite"] as? Bool == true)
        #expect(request["origin"] as? NSDictionary == ["repo": "github.com/gizlet/live", "repository_id": 901234567, "channel": "dev"] as NSDictionary)
        // From the inbox, a local file: no src, and a null origin.
        _ = try await client.install(CardInstallRequest(source: .inbox("io.gizlet.live-0.9.1-\(gnu)-lite.gzl"), size: 1234, sha256: sha,
                                                        id: "io.gizlet.live", origin: nil, favorite: false))
        let fromInbox = try #require(tool.requests.last)
        #expect(fromInbox["inbox"] as? String == "io.gizlet.live-0.9.1-\(gnu)-lite.gzl")
        #expect(fromInbox["src"] == nil)
        #expect(fromInbox["origin"] is NSNull)
        #expect(try await client.uninstall("io.gizlet.hello") == CardUninstallResult(removed: false))
        #expect(tool.requests.last?["app"] as? String == "io.gizlet.hello" && tool.requests.last?["op"] as? String == "uninstall")
    }

    @Test func refusesAnswersItCannotRead() async throws {
        let tool = FakeCardTool { _, id in ["not json", #"{"id":\#(id),"result":{}}"#] }
        let client = CardToolClient(transport: tool)
        await #expect(throws: CardToolError.self) { try await client.check() }
    }

    @Test func assetAddAndRemoveSpeakV06ProtocolAndGracefullyFlagOlderCardTool() async throws {
        let v06 = FakeCardTool { request, id in
            switch request["op"] as? String {
            case "asset_add":
                [#"{"id":\#(id),"ok":true,"result":{"id":"io.gizlet.sky","name":"voice","mount":"assets/voice","files":2,"bytes":8192,"replaced":false}}"#]
            case "asset_remove":
                [#"{"id":\#(id),"ok":true,"result":{"id":"io.gizlet.sky","name":"voice","removed":true,"files":2,"bytes":8192}}"#]
            default:
                [#"{"id":\#(id),"ok":false,"error":{"code":"invalid","message":"no"}}"#]
            }
        }
        let clientV06 = CardToolClient(transport: v06)
        let added = try await clientV06.assetAdd(CardAssetAddRequest(
            app: "io.gizlet.sky", name: "voice", mount: "assets/voice",
            size: 123, sha256: sha, source: .host(URL(fileURLWithPath: "/tmp/voice.gzla"))
        ))
        #expect(added == CardAssetAddResult(id: "io.gizlet.sky", name: "voice", mount: "assets/voice", files: 2, bytes: 8192, replaced: false))
        let addReq = try #require(v06.requests.first)
        #expect(addReq["op"] as? String == "asset_add")
        #expect(addReq["app"] as? String == "io.gizlet.sky")
        #expect(addReq["id"] as? Int == 1)
        let addAsset = try #require(addReq["asset"] as? [String: Any])
        #expect(addAsset["name"] as? String == "voice" && addAsset["mount"] as? String == "assets/voice" && addAsset["src"] as? String == "/tmp/voice.gzla")

        let removed = try await clientV06.assetRemove(app: "io.gizlet.sky", name: "voice")
        #expect(removed == CardAssetRemoveResult(id: "io.gizlet.sky", name: "voice", removed: true, files: 2, bytes: 8192))
        let remReq = try #require(v06.requests.last)
        #expect(remReq["op"] as? String == "asset_remove" && remReq["app"] as? String == "io.gizlet.sky" && remReq["name"] as? String == "voice")

        // Older v0.5.0 helper returning `unsupported` / `unknown operation` maps cleanly to `card_tool_upgrade_required`.
        let v05 = FakeCardTool { _, id in
            [#"{"id":\#(id),"ok":false,"error":{"code":"invalid","message":"unknown operation: asset_add"}}"#]
        }
        let clientV05 = CardToolClient(transport: v05)
        do {
            _ = try await clientV05.assetAdd(CardAssetAddRequest(
                app: "io.gizlet.sky", name: "voice", mount: "assets/voice",
                size: 123, sha256: sha, source: .host(URL(fileURLWithPath: "/tmp/voice.gzla"))
            ))
            Issue.record("expected card_tool_upgrade_required")
        } catch let error as CardToolError {
            #expect(error.code == "card_tool_upgrade_required")
        }
        do {
            _ = try await clientV05.assetRemove(app: "io.gizlet.sky", name: "voice")
            Issue.record("expected card_tool_upgrade_required")
        } catch let error as CardToolError {
            #expect(error.code == "card_tool_upgrade_required")
        }
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CardProgress] = []
    func add(_ progress: CardProgress) { lock.withLock { stored.append(progress) } }
    var values: [CardProgress] { lock.withLock { stored } }
}

/// Runs a stand-in for `gizlet-card` through the real process code: the card
/// descriptor as descriptor 3, `--offset`, the JSON lines over pipes, standard
/// error kept for the log, and a one-shot command.
@Suite struct CardToolProcessTests {
    static let script = """
        #!/usr/bin/env python3
        import json, os, sys
        args = sys.argv[1:]
        offset = int(args[args.index("--offset") + 1]) if "--offset" in args else 0
        command = args[-1]
        sys.stderr.write("stand-in started with %s\\n" % " ".join(args))
        sys.stderr.flush()
        if command == "grow":
            print(json.dumps({"ok": True, "result": {"grown": True, "sectors": 62521344, "blocks": 7729152}}))
            sys.exit(0)
        for line in sys.stdin:
            request = json.loads(line)
            rid, op = request["id"], request["op"]
            if op == "head":
                print(json.dumps({"id": rid, "progress": {"done": 1, "total": 2, "name": "x"}}))
                head = os.pread(3, 4, offset)
                os.pwrite(3, b"OK", offset + 4)
                print(json.dumps({"id": rid, "ok": True, "result": {"head": head.hex(), "fd": "--fd" in args}}))
            elif op == "close":
                print(json.dumps({"id": rid, "ok": True, "result": {"check": {"ok": True, "problems": []}}}))
                sys.stdout.flush()
                break
            else:
                print(json.dumps({"id": rid, "ok": False, "error": {"code": "invalid", "message": "unknown op " + op}}))
            sys.stdout.flush()
        """

    struct Head: Decodable { var head: String; var fd: Bool }

    func tool(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("gizlet-card")
        try Data(Self.script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func passesTheCardAsDescriptorThreeAndSpeaksJSONLines() async throws {
        let directory = try temporaryDirectory()
        let card = directory.appendingPathComponent("card.img")
        var bytes = Data(count: 8192)
        bytes.replaceSubrange(4096..<4100, with: Data([0xDE, 0xAD, 0xBE, 0xEF]))
        try bytes.write(to: card)
        let fd = open(card.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        let process = try CardToolProcess(tool: try tool(in: directory), device: .descriptor(fd), offset: 4096)
        let client = CardToolClient(transport: process)
        let seen = Seen()
        let head = try await client.call("head", [:], as: Head.self) { seen.add($0) }
        #expect(head.head == "deadbeef")
        #expect(head.fd)
        #expect(seen.values.map(\.done) == [1])
        await #expect(throws: CardToolError(code: "invalid", message: "unknown op nope")) { try await client.call("nope", [:], as: Head.self) }
        #expect(try await client.close().check?.ok == true)
        // It wrote through the descriptor it was given.
        #expect(try Data(contentsOf: card).subdata(in: 4100..<4102) == Data("OK".utf8))
        #expect(process.diagnostics.contains("--fd 3 --offset 4096 serve"))
    }

    @Test func runsAOneShotCommand() throws {
        let directory = try temporaryDirectory()
        let card = directory.appendingPathComponent("card.img")
        try Data(count: 512).write(to: card)
        let grown = try CardToolProcess.run(tool: try tool(in: directory), device: .path(card.path), command: ["grow"], as: CardGrowResult.self)
        #expect(grown == CardGrowResult(grown: true, sectors: 62521344, blocks: 7729152))
    }

    @Test func reportsAHelperThatCannotStart() {
        #expect(throws: CardToolError.self) {
            try CardToolProcess(tool: URL(fileURLWithPath: "/nonexistent/gizlet-card"), device: .path("/dev/null"), offset: nil)
        }
    }
}

@Suite(.serialized) struct SplitCardTests {
    let site = GizletSite(origin: URL(string: "https://store.test")!, isOverride: true, mirrors: .empty, preferences: SitePreferences(), location: nil)
    let installURL = "https://store.test/api/v1/gizlets/gizlet.io/alice/sky/install"

    @Test func encodesCardInstallAssetsAndInboxPlanSchemaTwo() throws {
        let codeData = Data("code".utf8)
        let assetData = Data("asset".utf8)
        let shaCode = sha256(of: codeData)
        let shaAsset = sha256(of: assetData)
        let dir = try temporaryDirectory()
        let codeURL = dir.appendingPathComponent("sky.gzl")
        let assetURL = dir.appendingPathComponent("io.gizlet.sky-assets-common.gzla")
        try codeData.write(to: codeURL)
        try assetData.write(to: assetURL)

        // 1. CardInstallRequest omits `assets` when empty, and encodes src/inbox/reuse when non-empty.
        let single = CardInstallRequest(source: .host(codeURL), size: 4, sha256: shaCode, id: "io.gizlet.sky", origin: nil, favorite: false)
        #expect(single.arguments["assets"] == nil)

        let split = CardInstallRequest(source: .host(codeURL), size: 4, sha256: shaCode, id: "io.gizlet.sky", origin: nil, favorite: true, assets: [
            CardInstallAsset(name: "common", mount: "assets", size: 5, sha256: shaAsset, source: .host(assetURL), reuse: false),
            CardInstallAsset(name: "audio", mount: "", size: 9, sha256: shaCode, source: nil, reuse: true),
            CardInstallAsset(name: "hd", mount: "assets/hd", size: 7, sha256: shaAsset, source: .inbox("io.gizlet.sky-assets-hd.gzla"), reuse: false),
        ])
        let wireAssets = try #require(split.arguments["assets"] as? [[String: Any]])
        #expect(wireAssets.count == 3)
        #expect(wireAssets[0]["name"] as? String == "common" && wireAssets[0]["mount"] as? String == "assets" && wireAssets[0]["src"] as? String == assetURL.path && wireAssets[0]["reuse"] == nil)
        #expect(wireAssets[1]["name"] as? String == "audio" && (wireAssets[1]["mount"] as? String ?? "") == "" && wireAssets[1]["reuse"] as? Bool == true && wireAssets[1]["src"] == nil)
        #expect(wireAssets[2]["inbox"] as? String == "io.gizlet.sky-assets-hd.gzla")

        // 2. InboxPlan emits schema 1 without assets and schema 2 with assets, and CardContents decodes schema 2.
        let singleStaged = StagedPackage(id: "io.gizlet.plain", version: "1.0.0", kind: .app, file: "plain.gzl",
                                         size: 4, sha256: shaCode, unpackedBytes: 4096, source: codeURL, store: nil, favorite: false)
        let builtSingle = try CardPlan.build([.install(singleStaged)], id: "p1", from: "t", created: Date())
        #expect(builtSingle.plan?.schema == InboxPlan.schema)

        let splitStaged = StagedPackage(id: "io.gizlet.sky", version: "1.1.0", kind: .app, file: "sky.gzl",
                                        size: 4, sha256: shaCode, unpackedBytes: 12288, source: codeURL, store: nil, favorite: true, assets: [
                                            StagedAsset(name: "common", mount: "assets", file: "io.gizlet.sky-assets-common.gzla",
                                                        size: 5, sha256: shaAsset, unpackedBytes: 4096, source: assetURL, reuse: false),
                                            StagedAsset(name: "audio", mount: "audio", file: "io.gizlet.sky-assets-audio.gzla",
                                                        size: 9, sha256: shaCode, unpackedBytes: 4096, source: nil, reuse: true),
                                        ])
        try CardPlan.checkSources([.install(splitStaged)])
        #expect(CardPlan.sources(of: [.install(splitStaged)]) == Set([codeURL, assetURL]))
        let builtSplit = try CardPlan.build([.install(splitStaged)], id: "p2", from: "t", created: Date())
        let plan = try #require(builtSplit.plan)
        #expect(plan.schema == InboxPlan.splitSchema)
        // Only the non-reused `.gzla` is staged into inbox files.
        #expect(builtSplit.files.map(\.name) == ["sky.gzl", "io.gizlet.sky-assets-common.gzla"])
        let changeAssets = try #require(plan.changes.first?.assets)
        #expect(changeAssets.count == 2)
        #expect(changeAssets[0].file == "io.gizlet.sky-assets-common.gzla" && changeAssets[0].reuse == nil)
        #expect(changeAssets[1].file == nil && changeAssets[1].reuse == true)

        // Round-trip schema 2 plan through CardContents + CardPlan.pending.
        let encodedPlan = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        let contentsJSON = """
            {"free_bytes": 33554432,
             "packages": [],
             "origins": {},
             "info": {"schema": 1, "model": "R36S", "targets": ["\(gnu)"], "tier": "lite", "base": "v0.10.0", "inbox": 2},
             "plan": \(encodedPlan),
             "inbox": [{"name": "sky.gzl", "bytes": 4}, {"name": "io.gizlet.sky-assets-common.gzla", "bytes": 5}],
             "profiles": []}
            """
        let contents = try JSONDecoder().decode(CardContents.self, from: Data(contentsJSON.utf8))
        #expect(contents.info?.inbox == 2)
        #expect(contents.plan?.schema == 2 && !contents.planUnreadable)
        let pending = CardPlan.pending(on: contents)
        #expect(pending.count == 1)
        if case .install(let pendingPkg) = pending[0] {
            #expect(pendingPkg.assets.count == 2)
            #expect(pendingPkg.assets[0].reuse == false && pendingPkg.assets[0].file == "io.gizlet.sky-assets-common.gzla")
            #expect(pendingPkg.assets[1].reuse == true)
        } else {
            Issue.record("expected install change")
        }

        // CardSpace accounts for staged .gzla and subtracts reused unpacked blocks on updates.
        let space = CardSpace.estimate(free: contents.freeBytes, changes: [.install(splitStaged)], inbox: contents.inbox, appsDirect: true)
        #expect(space.fits)
        // Two staged files (`sky.gzl` + `common.gzla`) take 2 × 4096-byte blocks; reused `audio` takes 0 stage bytes.
        let inboxSpace = CardSpace.estimate(free: contents.freeBytes, changes: [.install(splitStaged)], inbox: [], appsDirect: false)
        #expect(inboxSpace.fits && inboxSpace.stageBytes == 8192)

        // Regression: an unchanged 1 GiB asset compressed to 1 MiB with unknown unpacked size must NOT credit ~1 GiB as freed space.
        let bigReusedAsset = StagedAsset(name: "common", mount: "assets", file: "io.gizlet.big-assets-common.gzla",
                                         size: 1 << 20, sha256: shaAsset, unpackedBytes: 1 << 20,
                                         unpackedKnown: false, source: nil, reuse: true)
        let bigUpdate = StagedPackage(id: "io.gizlet.big", version: "1.1.0", kind: .app, file: "big.gzl",
                                      size: 1 << 20, sha256: shaCode, unpackedBytes: 2 << 20, source: codeURL,
                                      store: nil, favorite: false, assets: [bigReusedAsset])
        let secondApp = StagedPackage(id: "io.gizlet.second", version: "1.0.0", kind: .app, file: "second.gzl",
                                      size: 1 << 20, sha256: shaCode, unpackedBytes: 512 << 20, source: codeURL,
                                      store: nil, favorite: false)
        let installedSizes: [String: UInt64] = ["io.gizlet.big": 1 << 30]
        // Standalone code-only update (1 MiB net unpacked + 16 MiB reserve) fits in 32 MiB free.
        #expect(CardSpace.estimate(free: 32 << 20, changes: [.install(bigUpdate)], inbox: [], installed: installedSizes, appsDirect: true).fits)
        // Updating `big` + installing a 512 MiB app must NOT fit in 32 MiB free (neither direct nor inbox).
        #expect(!CardSpace.estimate(free: 32 << 20, changes: [.install(bigUpdate), .install(secondApp)], inbox: [], installed: installedSizes, appsDirect: true).fits)
        #expect(!CardSpace.estimate(free: 32 << 20, changes: [.install(bigUpdate), .install(secondApp)], inbox: [], installed: installedSizes, appsDirect: false).fits)
    }

    @Test func inspectsSplitHandheldBundleAndCachesAssetsByHash() async throws {
        let dir = try temporaryDirectory()
        let cache = HandheldCache(directory: dir.appendingPathComponent("cache", isDirectory: true))
        let assetBytes = makeAssetPack(id: "io.gizlet.sky", name: "common", mount: "assets",
                                       files: [ZipFile(name: "main.lua", data: Data("print('hi')\n".utf8))])
        let assetMeta = manifestAsset(for: assetBytes, name: "common", mount: "assets")

        // Runner entry living inside `.gzla` passes HandheldPackage + HandheldAssetPack bundle validation.
        let codeBytesV1 = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.sky", name: "Sky", version: "1.0.0", target: gnu,
                                        entry: "assets/main.lua", assets: [assetMeta],
                                        extra: #", "runner": "github.com/gizlet/love2d""#),
            files: []
        )
        let codeBytesV2 = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.sky", name: "Sky", version: "1.1.0", target: gnu,
                                        entry: "assets/main.lua", assets: [assetMeta],
                                        extra: #", "runner": "github.com/gizlet/love2d""#),
            files: [ZipFile(name: "readme.txt", data: Data("v2".utf8))]
        )
        let codeURL = try write(codeBytesV1, to: dir, name: "sky-v1.gzl")
        let assetURL = try write(assetBytes, to: dir, name: "io.gizlet.sky-assets-common.gzla")
        let checkedCode = try HandheldPackage.inspect(codeURL, for: .r36, expectedID: "io.gizlet.sky")
        let checkedAsset = try HandheldAssetPack.inspect(assetURL, expected: assetMeta, appID: "io.gizlet.sky")
        try HandheldAssetPack.validateSplitBundle(code: checkedCode, assets: ["common": checkedAsset])

        // Path collision between `.gzl` and `.gzla` is rejected by validateSplitBundle.
        let dupCode = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.sky", name: "Sky", version: "1.0.0", target: gnu,
                                        entry: "assets/main.lua", assets: [assetMeta],
                                        extra: #", "runner": "github.com/gizlet/love2d""#),
            files: [ZipFile(name: "assets/main.lua", data: Data("dup".utf8))]
        )
        let checkedDup = try HandheldPackage.inspect(try write(dupCode, to: dir, name: "dup.gzl"), for: .r36)
        #expect(throws: HandheldPackageProblem.self) {
            try HandheldAssetPack.validateSplitBundle(code: checkedDup, assets: ["common": checkedAsset])
        }

        // HandheldCache stores `.gzla` under `assets/<sha256>.gzla`, reuses across code updates (0 B),
        // honors `skipAssetSHAs`, and protects referenced assets during `prune`.
        let assetRemote = "https://dl.test/sky-assets-common.gzla"
        let v1Remote = "https://dl.test/sky-1.0.0.gzl"
        let v2Remote = "https://dl.test/sky-1.1.0.gzl"
        func splitOffer(version: String, code: Data, codeRemote: String) -> StubProtocol.Response {
            StubProtocol.responses[codeRemote] = .init(status: 200, body: code)
            StubProtocol.responses[assetRemote] = .init(status: 200, body: assetBytes)
            return .init(status: 200, body: Data("""
                {"repo": "gizlet.io/alice/sky", "repository_id": null, "id": "io.gizlet.sky", "name": "Sky", "kind": "app",
                 "version": "\(version)", "tag": "v\(version)",
                 "package": {"file": "sky.gzl", "target": "\(gnu)", "tier": "lite", "size": \(code.count), "sha256": "\(sha256(of: code))", "url": "\(codeRemote)",
                             "assets": [{"name": "common", "mount": "assets", "file": "io.gizlet.sky-assets-common.gzla", "size": \(assetMeta.size!), "sha256": "\(assetMeta.sha256!)", "url": "\(assetRemote)"}]}}
                """.utf8))
        }

        let beforeAsset = StubProtocol.requests.filter { $0.url?.absoluteString == assetRemote }.count
        var session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": splitOffer(version: "1.0.0", code: codeBytesV1, codeRemote: v1Remote)])
        let cached1 = try await cache.update(repo: "gizlet.io/alice/sky", channel: .stable, site: site, session: session)
        #expect(cached1.splitAssets.count == 1)
        #expect(cached1.totalSize == UInt64(codeBytesV1.count) + assetMeta.size!)
        #expect(cache.cachedAssetURL(for: cached1.splitAssets[0]) == cache.assetURL(sha256: assetMeta.sha256!))
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetRemote }.count == beforeAsset + 1)

        // Code-only update to 1.1.0 reuses cached `.gzla` by SHA-256 without re-downloading it (0 B)!
        session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": splitOffer(version: "1.1.0", code: codeBytesV2, codeRemote: v2Remote)])
        let cached2 = try await cache.update(repo: "gizlet.io/alice/sky", channel: .stable, site: site, session: session)
        #expect(cached2.version == "1.1.0")
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetRemote }.count == beforeAsset + 1)

        // Removing older version keeps the shared `.gzla` because 1.1.0 still references it; pruning all removes it unless protected.
        let cachedAssetPath = cache.assetURL(sha256: assetMeta.sha256!)
        cache.removeOlderVersions(of: "io.gizlet.sky", keeping: cached2)
        #expect(FileManager.default.fileExists(atPath: cachedAssetPath.path))
        cache.prune(keeping: [], protecting: [cachedAssetPath])
        #expect(FileManager.default.fileExists(atPath: cachedAssetPath.path))
        cache.prune(keeping: [])
        #expect(!FileManager.default.fileExists(atPath: cachedAssetPath.path))

        // Updating with `skipAssetSHAs` downloads only the code `.gzl` (0 B `.gzla` transfer).
        let skipped = try await cache.update(repo: "gizlet.io/alice/sky", channel: .stable, site: site, session: session, skipAssetSHAs: [assetMeta.sha256!])
        #expect(skipped.version == "1.1.0")
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetRemote }.count == beforeAsset + 1)
        #expect(!FileManager.default.fileExists(atPath: cachedAssetPath.path))

        // Regression: a corrupt same-size cached `.gzla` must NOT block a code update when `skipAssetSHAs`
        // skips that asset for on-card reuse; a subsequent non-skipped update repairs it cleanly.
        try FileManager.default.createDirectory(at: cache.assetsDirectory, withIntermediateDirectories: true)
        var corruptAsset = assetBytes
        corruptAsset[corruptAsset.count / 2] ^= 0xFF
        try corruptAsset.write(to: cachedAssetPath)
        let codeBytesV3 = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.sky", name: "Sky", version: "1.2.0", target: gnu,
                                        entry: "assets/main.lua", assets: [assetMeta],
                                        extra: #", "runner": "github.com/gizlet/love2d""#),
            files: [ZipFile(name: "readme.txt", data: Data("v3".utf8))]
        )
        let v3Remote = "https://dl.test/sky-1.2.0.gzl"
        session = StubProtocol.session(["\(installURL)?target=\(gnu)&tier=lite&channel=stable&split=2": splitOffer(version: "1.2.0", code: codeBytesV3, codeRemote: v3Remote)])
        let reusedDespiteCorruptCache = try await cache.update(repo: "gizlet.io/alice/sky", channel: .stable, site: site, session: session,
                                                               skipAssetSHAs: [assetMeta.sha256!])
        #expect(reusedDespiteCorruptCache.version == "1.2.0")
        #expect(FileManager.default.fileExists(atPath: try #require(reusedDespiteCorruptCache.url).path))
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetRemote }.count == beforeAsset + 1)

        // Without `skipAssetSHAs`, the same-size corrupt cached `.gzla` is detected and re-downloaded cleanly.
        let repaired = try await cache.update(repo: "gizlet.io/alice/sky", channel: .stable, site: site, session: session)
        #expect(repaired.version == "1.2.0")
        #expect(StubProtocol.requests.filter { $0.url?.absoluteString == assetRemote }.count == beforeAsset + 2)
        #expect(try Data(contentsOf: cachedAssetPath) == assetBytes)
    }

    @Test func buildsAndRoundTripsInboxPlanSchemaThreeForAssetAddAndRemove() throws {
        let dir = try temporaryDirectory()
        let dlcData = Data("dlc-bytes".utf8)
        let dlcSHA = sha256(of: dlcData)
        let dlcURL = dir.appendingPathComponent("io.gizlet.sky-assets-voice.gzla")
        try dlcData.write(to: dlcURL)

        let staged = StagedAsset(name: "voice", mount: "assets/voice", file: "io.gizlet.sky-assets-voice.gzla",
                                 size: UInt64(dlcData.count), sha256: dlcSHA, unpackedBytes: 4096,
                                 source: dlcURL, reuse: false)
        let changes: [CardChange] = [
            .assetAdd(appID: "io.gizlet.sky", asset: staged),
            .assetRemove(appID: "io.gizlet.sky", name: "music"),
        ]
        try CardPlan.checkSources(changes)
        #expect(CardPlan.sources(of: changes) == Set([dlcURL]))

        let built = try CardPlan.build(changes, id: "p3", from: "Gizlet for macOS test", created: Date())
        let plan = try #require(built.plan)
        #expect(plan.schema == InboxPlan.assetSlotsSchema)
        #expect(plan.changes.map(\.op) == ["asset_add", "asset_remove"])
        #expect(plan.changes[0].name == "voice" && plan.changes[0].mount == "assets/voice" && plan.changes[0].file == "io.gizlet.sky-assets-voice.gzla")
        #expect(plan.changes[1].name == "music" && plan.changes[1].id == "io.gizlet.sky")
        #expect(built.files.map(\.name) == ["io.gizlet.sky-assets-voice.gzla"])

        let encoded = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        let contentsJSON = """
            {"free_bytes": 33554432,
             "packages": [],
             "origins": {},
             "info": {"schema": 1, "model": "R36S", "targets": ["\(gnu)"], "tier": "lite", "base": "v0.11.0", "inbox": 3},
             "plan": \(encoded),
             "inbox": [{"name": "io.gizlet.sky-assets-voice.gzla", "bytes": \(dlcData.count)}],
             "profiles": []}
            """
        let contents = try JSONDecoder().decode(CardContents.self, from: Data(contentsJSON.utf8))
        #expect(contents.plan?.schema == 3 && !contents.planUnreadable)
        let pending = CardPlan.pending(on: contents)
        #expect(pending.count == 2)
        if case .assetAdd(let id, let asset) = pending[0] {
            #expect(id == "io.gizlet.sky" && asset.name == "voice" && asset.mount == "assets/voice")
        } else {
            Issue.record("expected assetAdd")
        }
        if case .assetRemove(let id, let name) = pending[1] {
            #expect(id == "io.gizlet.sky" && name == "music")
        } else {
            Issue.record("expected assetRemove")
        }

        let write = CardWrite.make(changes, onCard: [], cardPlan: nil)
        #expect(write.assetAdds.count == 1 && write.assetRemoves.count == 1)
        #expect(CardSpace.estimate(free: 33554432, changes: changes, inbox: [], appsDirect: true).fits)
    }
}
