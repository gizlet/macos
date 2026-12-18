import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

@Suite(.serialized) @MainActor struct AssetsModelTests {
    private func makeIsolatedModel(_ root: DataRoot) -> AppModel {
        let model = englishModel(root)
        model.assetsModel.discoverSteamApps = { [:] }
        model.assetsModel.discoverSteamLibraries = { [] }
        model.assetsModel.discoverCardVolumes = { [] }
        return model
    }

    @Test func scanNowIsOfflineDoesNotMatchRemovedHardcodedRulesAndSurfacesExternalRepoMatches() async throws {
        let root = try scratchRoot()
        let fm = FileManager.default

        // Create a scan folder containing files matching the 3 previously hardcoded offline rules,
        // plus one file matching an explicit external schema-2 rule and one with empty repo.
        let scanDir = root.url.appendingPathComponent("ScanMedia", isDirectory: true)
        let gtaDir = scanDir.appendingPathComponent("gtasa", isDirectory: true)
        try fm.createDirectory(at: gtaDir.appendingPathComponent("assets/Fonts", isDirectory: true), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: gtaDir.appendingPathComponent("libGTASA.so"))
        try Data("x".utf8).write(to: gtaDir.appendingPathComponent("CINFO.BIN"))
        try Data("x".utf8).write(to: gtaDir.appendingPathComponent("assets/Fonts/GTALICENSE-REGULAR.TTF"))

        var gba = Data(repeating: 0, count: 512)
        gba.replaceSubrange(160..<172, with: Data("CASTLEVANIA2".utf8))
        gba.replaceSubrange(172..<176, with: Data("A2CE".utf8))
        try gba.write(to: scanDir.appendingPathComponent("aria.gba"))

        var psp = Data(repeating: 0, count: 65_536)
        psp.replaceSubrange(1024..<1034, with: Data("ULJM-05066".utf8))
        try psp.write(to: scanDir.appendingPathComponent("mhp.iso"))

        var customRom = Data(repeating: 0, count: 512)
        customRom.replaceSubrange(160..<168, with: Data("CUSTOM01".utf8))
        try customRom.write(to: scanDir.appendingPathComponent("custom.gba"))

        var noRepoRom = Data(repeating: 0, count: 512)
        noRepoRom.replaceSubrange(160..<168, with: Data("NOREPO01".utf8))
        try noRepoRom.write(to: scanDir.appendingPathComponent("norepo.gba"))

        // 1. Seed schema 1 + legacy .etag + stale unmounted index entry.
        try fm.createDirectory(at: root.store, withIntermediateDirectories: true)
        let legacyETag = root.store.appendingPathComponent("asset-rules.etag")
        try Data(#"{"schema":1,"entries":[]}"#.utf8).write(to: root.assetRulesFile)
        try Data("\"legacy\"".utf8).write(to: legacyETag)
        let rawStore = LocalAssetStore(root: root)
        try rawStore.saveIndex(AssetIndex(volumes: [
            "path:/Volumes/STALE": AssetIndex.Volume(root: "/Volumes/STALE", scannedAt: 1, matches: [
                "io.gizlet.stale": ["rom": [AssetMatch(path: "/Volumes/STALE/s.gba", ruleIndex: 0)]],
            ])
        ]))

        let model = makeIsolatedModel(root)
        let assets = model.assetsModel!
        assets.addCustomRoot(scanDir)

        // With no rules installed and no external entries, none of the 3 legacy hardcoded games match.
        await assets.scanNow()
        #expect(!model.isRefreshingSite)
        #expect(assets.scanError == nil)
        #expect(!fm.fileExists(atPath: legacyETag.path))
        #expect(assets.store.rulesCache.loadCached().schema == 2)
        #expect(assets.store.rulesCache.loadCached().entries.isEmpty)
        #expect(assets.lastScanReport?.matchedSlots == 0)
        #expect(assets.index.volumes["path:/Volumes/STALE"]?.matches.isEmpty == true)
        #expect(assets.discoveredUninstalledApps.isEmpty)

        // 2. Add schema-2 external rules: one with non-empty `repo`, one with empty `repo`.
        let extRules = AssetRules(entries: [
            AssetRuleEntry(
                source: .external,
                repo: "gizlet.io/alice/custom",
                id: "io.gizlet.custom",
                name: "Custom Game",
                names: ["zh-CN": "自定义游戏"],
                asset: "rom",
                kind: .file,
                mount: "rom/custom.gba",
                detect: [DetectRule(extensions: [".gba"], checks: [DetectCheck(offset: 160, equals: .single("CUSTOM01"))])]
            ),
            AssetRuleEntry(
                source: .external,
                repo: "",
                id: "io.gizlet.norepo",
                name: "No Repo",
                asset: "rom",
                kind: .file,
                mount: "rom/norepo.gba",
                detect: [DetectRule(extensions: [".gba"], checks: [DetectCheck(offset: 160, equals: .single("NOREPO01"))])]
            ),
        ])
        try assets.store.rulesCache.save(extRules)

        await assets.scanNow()
        #expect(assets.lastScanReport?.matchedSlots == 2)
        #expect(assets.rules.entries.count == 2)

        // Only the uninstalled rule with non-empty `repo` is surfaced to install from Store.
        let discovered = assets.discoveredUninstalledApps
        #expect(discovered.count == 1)
        #expect(discovered[0].id == "io.gizlet.custom")
        #expect(discovered[0].repo == "gizlet.io/alice/custom")
        #expect(discovered[0].displayName(for: "zh-CN") == "自定义游戏")

        // Opening in Store navigates to Discover and pushes a StoreSummary for that repo.
        model.section = .settings
        model.storeModel.query = "stale"
        assets.openInStore(discovered[0])
        #expect(model.section == .discover)
        #expect(model.storeModel.query.isEmpty)
        #expect(model.storeModel.path.count == 1)
        #expect(model.storeModel.path[0].repo == "gizlet.io/alice/custom")
        #expect(model.storeModel.path[0].appID == "io.gizlet.custom")
    }

    @Test func scanNowReadsReadOnlyFourPartitionCardInMemoryWithoutWriting() async throws {
        let root = try scratchRoot()
        let fm = FileManager.default
        let cardURL = root.url.appendingPathComponent("GIZLETDATA", isDirectory: true)
        let cardRoot = DataRoot(url: cardURL)
        try fm.createDirectory(at: cardRoot.store, withIntermediateDirectories: true)

        let cardAppDir = cardURL.appendingPathComponent("apps/io.gizlet.cardrom", isDirectory: true)
        try fm.createDirectory(at: cardAppDir, withIntermediateDirectories: true)
        let manifest = #"{"schema":5,"kind":"app","id":"io.gizlet.cardrom","name":"Card ROM","version":"1.0.0","target":"aarch64-unknown-linux-gnu","tier":"lite","entry":"run","assets":[{"name":"rom","mount":"rom/c.gba","kind":"file","download":false,"required":true,"detect":[{"extensions":[".gba"],"checks":[{"offset":160,"equals":"CARDROM1"}]}]}]}"#
        try Data(manifest.utf8).write(to: cardAppDir.appendingPathComponent("manifest.json"))
        try Data(#"{"io.gizlet.cardrom":{"repo":"gizlet.io/alice/cardrom"}}"#.utf8).write(to: cardRoot.store.appendingPathComponent("origins.json"))

        let romsDir = cardURL.appendingPathComponent("roms", isDirectory: true)
        try fm.createDirectory(at: romsDir, withIntermediateDirectories: true)
        var rom = Data(repeating: 0, count: 512)
        rom.replaceSubrange(160..<168, with: Data("CARDROM1".utf8))
        try rom.write(to: romsDir.appendingPathComponent("card.gba"))

        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cardRoot.store.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cardRoot.device.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cardURL.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cardURL.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cardRoot.device.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cardRoot.store.path)
        }

        let model = makeIsolatedModel(root)
        let assets = model.assetsModel!
        assets.addCustomRoot(cardURL)
        await assets.scanNow()

        #expect(assets.scanError == nil)
        #expect(assets.lastScanReport?.matchedSlots == 1)
        // Desktop's own asset-rules.json stays untouched (card rules are reconciled in memory only).
        #expect(assets.store.rulesCache.loadCached().entries.isEmpty)
        // Card stays completely untouched (no asset-rules.json or lockfile created on the read-only card).
        #expect(!fm.fileExists(atPath: cardRoot.assetRulesFile.path))
        #expect(!fm.fileExists(atPath: cardRoot.store.appendingPathComponent("asset-rules.lock").path))
        // Matched uninstalled app from card is surfaced with its repo.
        #expect(assets.discoveredUninstalledApps.map(\.repo) == ["gizlet.io/alice/cardrom"])
    }

    @Test func reconcileRulesHealsManuallyDeletedAppAndPrunesIndex() throws {
        let root = try scratchRoot()
        let fm = FileManager.default
        let cache = AssetRulesCache(root: root)
        let store = LocalAssetStore(root: root)

        try cache.save(AssetRules(entries: [
            AssetRuleEntry(source: .installed, repo: "gizlet.io/a/gone", id: "io.gizlet.gone", name: "Gone", asset: "rom", kind: .file, mount: "rom/g.gba", detect: [DetectRule(extensions: [".gba"])]),
            AssetRuleEntry(source: .external, repo: "gizlet.io/a/keep", id: "io.gizlet.keep", name: "Keep", asset: "rom", kind: .file, mount: "rom/k.gba", detect: [DetectRule(extensions: [".gba"])]),
        ]))
        try store.saveIndex(AssetIndex(volumes: [
            "path:/Volumes/V": AssetIndex.Volume(root: "/Volumes/V", scannedAt: 1, matches: [
                "io.gizlet.gone": ["rom": [AssetMatch(path: "/Volumes/V/g.gba", ruleIndex: 0)]],
                "io.gizlet.keep": ["rom": [AssetMatch(path: "/Volumes/V/k.gba", ruleIndex: 0)]],
            ])
        ]))
        let legacyETag = root.store.appendingPathComponent("asset-rules.etag")
        try Data("\"old\"".utf8).write(to: legacyETag)

        let model = makeIsolatedModel(root)
        model.assetsModel.reconcileRules()

        #expect(!fm.fileExists(atPath: legacyETag.path))
        #expect(cache.loadCached().entries.map { "\($0.id)|\($0.source.rawValue)" } == ["io.gizlet.keep|external"])
        #expect(store.loadIndex().volumes["path:/Volumes/V"]?.matches["io.gizlet.gone"] == nil)
        #expect(store.loadIndex().volumes["path:/Volumes/V"]?.matches["io.gizlet.keep"] != nil)
        #expect(store.manualScanCount == 0)
    }
}
