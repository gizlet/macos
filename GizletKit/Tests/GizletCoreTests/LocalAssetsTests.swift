import Darwin
import Foundation
import Testing
@testable import GizletCore

@Suite struct LocalAssetsTests {
    private func makeLocalSlotManifest(id: String = "io.gizlet.demo", version: String = "1.0.0",
                                       assets: [ManifestAsset], extra: String = "") -> Manifest {
        let json = splitManifestJSON(id: id, name: "Demo", version: version, entry: "bin/hello", assets: assets, extra: extra)
        return try! Manifest.parse(Data(json.utf8))
    }

    @Test func manualOnlyZeroAutoScanAndPreservesManualAndUnpackedBindings() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        let scanRoot = dir.appendingPathComponent("MyGames", isDirectory: true)
        let gameDir = scanRoot.appendingPathComponent("GameData", isDirectory: true)
        let manualDir = dir.appendingPathComponent("CustomManualData", isDirectory: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: manualDir, withIntermediateDirectories: true)
        try Data("auto-file".utf8).write(to: gameDir.appendingPathComponent("anchor_unique.dat"))
        try Data("manual-file".utf8).write(to: manualDir.appendingPathComponent("anchor_unique.dat"))

        let slot = ManifestAsset(
            name: "gamedata", mount: "data", kind: .dir, download: false, required: true,
            title: "Game Data",
            detect: [DetectRule(dirs: ["GameData"], files: ["anchor_unique.dat"])]
        )
        let pkgBytes = makePackage(manifest: splitManifestJSON(id: "io.gizlet.local", version: "1.0.0", assets: [slot]))
        let pkgURL = try write(pkgBytes, to: dir, name: "local.gzl")
        let installed = try library.install(pkgURL, isRunning: { _ in false })

        // 1. STRICT INVARIANT: autoBindFromCache does ZERO disk traversal!
        let beforeScan = try store.autoBindFromCache(for: installed.manifest)
        #expect(beforeScan.isEmpty)
        #expect(store.manualScanCount == 0)
        #expect(store.status(for: installed.id, slot: slot, installedHostedAssets: []) == .missing)

        // 2. Manual scan populates asset-index.json (keyed by volume UUID or path) and auto-binds!
        let entries = store.rulesCache.mergedRuleEntries(installedApps: [installed])
        let report = try store.scanManually(roots: [scanRoot], entries: entries, installedApps: [installed], homeDirectory: "/nonexistent-home")
        #expect(store.manualScanCount == 1)
        #expect(report.matchedSlots == 1)
        let index = store.loadIndex()
        #expect(index.volumes.count == 1)
        if let volKey = index.volumes.keys.first {
            #expect(volKey.hasPrefix("uuid:") || volKey.hasPrefix("path:"))
        }
        if case .auto(let autoBinding) = store.status(for: installed.id, slot: slot, installedHostedAssets: []) {
            #expect(autoBinding.path == gameDir.standardizedFileURL.path)
        } else {
            Issue.record("expected .auto status after manual scan")
        }

        // 3. Explicit manual binding overrides auto and is NEVER overwritten by a later manual rebuild!
        _ = try store.setManualBinding(appID: installed.id, slot: slot, url: manualDir, homeDirectory: "/nonexistent-home")
        _ = try store.scanManually(roots: [scanRoot], entries: entries, installedApps: [installed], homeDirectory: "/nonexistent-home")
        #expect(store.manualScanCount == 2)
        if case .manual(let binding) = store.status(for: installed.id, slot: slot, installedHostedAssets: []) {
            #expect(binding.path == manualDir.standardizedFileURL.path)
        } else {
            Issue.record("manual binding must NOT be overwritten by scan rebuild")
        }

        // 4. Imported archive (`mode = .unpacked`) is ALSO never overwritten by a later manual rebuild!
        let archiveZip = makeZip([ZipFile(name: "anchor_unique.dat", data: Data("imported".utf8))])
        let archiveURL = try write(archiveZip, to: dir, name: "import.zip")
        let unpackedBinding = try store.importArchive(appID: installed.id, slot: slot, archiveURL: archiveURL)
        #expect(unpackedBinding.mode == .unpacked)
        _ = try store.scanManually(roots: [scanRoot], entries: entries, installedApps: [installed], homeDirectory: "/nonexistent-home")
        if case .unpacked(let binding) = store.status(for: installed.id, slot: slot, installedHostedAssets: []) {
            #expect(binding.path == root.userAssetDirectory(for: installed.id, slot: slot.name).path)
        } else {
            Issue.record("unpacked binding must NOT be overwritten by scan rebuild")
        }

        // Unbinding an unpacked slot cleans up device/user-assets/<id>/<slot> but NEVER touches the original archive!
        try store.unbind(appID: installed.id, slot: slot.name, packageDir: installed.directory)
        #expect(!FileManager.default.fileExists(atPath: root.userAssetDirectory(for: installed.id, slot: slot.name).path))
        #expect(FileManager.default.fileExists(atPath: archiveURL.path))
    }

    @Test func apfsClonefileIsolatesWritesAndSymlinkUnbindNeverTouchesSource() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        let sourceDir = dir.appendingPathComponent("OriginalGameData", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let origFile = sourceDir.appendingPathComponent("level1.dat")
        try Data("pristine-original".utf8).write(to: origFile)

        let dirSlot = ManifestAsset(
            name: "gamedata", mount: "assets", kind: .dir, download: false, required: true, title: "Game Data"
        )
        let pkgBytes = makePackage(manifest: splitManifestJSON(id: "io.gizlet.cow", version: "1.0.0", assets: [dirSlot]))
        let pkgURL = try write(pkgBytes, to: dir, name: "cow.gzl")
        let app = try library.install(pkgURL, isRunning: { _ in false })

        _ = try store.setManualBinding(appID: app.id, slot: dirSlot, url: sourceDir, homeDirectory: "/nonexistent-home")

        // 1. Same-APFS mount uses clonefile(2) CoW so writes inside `<pkg_dir>/assets` NEVER alter original source!
        let plan = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        let mountedDir = app.directory.appendingPathComponent("assets")
        #expect(plan.environment["GIZLET_ASSET_GAMEDATA_PATH"] == mountedDir.path)
        #expect(plan.environment["GIZLET_ASSETS_JSON"]?.contains("\"gamedata\"") == true)
        #expect(try Data(contentsOf: mountedDir.appendingPathComponent("level1.dat")) == Data("pristine-original".utf8))

        let onAPFS = AssetMounter.isSameAPFSVolume(sourceDir, app.directory)
        if onAPFS {
            #expect(AssetMounter.activeMount(slotName: "gamedata", in: app.directory)?.strategy == .clonefile)
            // Mutate file inside mounted CoW clone & add a new runtime temp file: original must remain untouched!
            try Data("mutated-by-game".utf8).write(to: mountedDir.appendingPathComponent("level1.dat"))
            try Data("temp".utf8).write(to: mountedDir.appendingPathComponent("runtime.tmp"))
            #expect(try Data(contentsOf: origFile) == Data("pristine-original".utf8))
            #expect(!FileManager.default.fileExists(atPath: sourceDir.appendingPathComponent("runtime.tmp").path))
        }

        // Unbind removes clone inside `<pkg_dir>`, original source remains completely untouched!
        try store.unbind(appID: app.id, slot: dirSlot.name, packageDir: app.directory)
        #expect(!FileManager.default.fileExists(atPath: mountedDir.path))
        #expect(try Data(contentsOf: origFile) == Data("pristine-original".utf8))

        // 2. Cross-volume / forced symlink strategy creates a symlink and unbind ONLY unlinks it!
        _ = try store.setManualBinding(appID: app.id, slot: dirSlot, url: sourceDir, homeDirectory: "/nonexistent-home")
        let symPlan = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [],
                                                     language: "en", forceSymlinkForTesting: true)
        #expect(symPlan.environment["GIZLET_ASSET_GAMEDATA_PATH"] == mountedDir.path)
        #expect(AssetMounter.activeMount(slotName: "gamedata", in: app.directory)?.strategy == .symlink)
        var st = stat()
        #expect(lstat(mountedDir.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK)

        try store.unbind(appID: app.id, slot: dirSlot.name, packageDir: app.directory)
        #expect(lstat(mountedDir.path, &st) != 0)
        #expect(try Data(contentsOf: origFile) == Data("pristine-original".utf8))
    }

    @Test func zipRomCacheExtractsSingleEntryKeepsLatestOneAndHandlesOfflineRecovery() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        let roms = dir.appendingPathComponent("ROMs", isDirectory: true)
        try FileManager.default.createDirectory(at: roms, withIntermediateDirectories: true)

        var romBytesV1 = Data(repeating: 0, count: 512)
        romBytesV1.replaceSubrange(0xA0..<(0xA0 + 12), with: Data("CASTLEVANIA2".utf8))
        let zipV1 = makeZip([ZipFile(name: "Aria.gba", data: romBytesV1)])
        let zipURL = roms.appendingPathComponent("Aria.zip")
        try zipV1.write(to: zipURL)

        let romSlot = ManifestAsset(
            name: "rom-file", mount: "rom/game.gba", kind: .file, download: false, required: true,
            title: "GBA ROM",
            detect: [DetectRule(extensions: [".gba"], checks: [DetectCheck(offset: 0xA0, equals: .single("CASTLEVANIA2"))])]
        )
        let pkgBytes = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.aria", version: "1.0.0", entry: "bin/hello", assets: [romSlot]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        )
        let pkgURL = try write(pkgBytes, to: dir, name: "aria.gzl")
        let app = try library.install(pkgURL, isRunning: { _ in false })

        // Missing required slot refuses launch cleanly
        #expect(throws: LocalAssetError.missingRequired(appID: app.id, slot: "rom-file", title: "GBA ROM")) {
            _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        }

        // Bind `.zip` ROM manually -> extracts to rom-cache and symlinks `<pkg_dir>/rom/game.gba`
        let binding = try store.setManualBinding(appID: app.id, slot: romSlot, url: zipURL, homeDirectory: "/nonexistent-home")
        #expect(binding.zipEntry == "Aria.gba")

        let plan1 = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        let mountedRom = app.directory.appendingPathComponent("rom/game.gba")
        #expect(plan1.environment["GIZLET_ASSET_ROM_FILE_PATH"] == mountedRom.path)
        #expect(try Data(contentsOf: mountedRom) == romBytesV1)

        let slotCacheDir = root.romCacheDirectory(for: app.id).appendingPathComponent("rom-file", isDirectory: true)
        let cachedFiles1 = try FileManager.default.contentsOfDirectory(atPath: slotCacheDir.path)
        #expect(cachedFiles1.count == 1)
        #expect(cachedFiles1[0].hasSuffix(".gba"))

        // Update source `.zip` (different content/size) -> rom-cache extracts new entry and evicts old one (keeps latest 1!)
        var romBytesV2 = Data(repeating: 1, count: 768)
        romBytesV2.replaceSubrange(0xA0..<(0xA0 + 12), with: Data("CASTLEVANIA2".utf8))
        try makeZip([ZipFile(name: "Aria.gba", data: romBytesV2)]).write(to: zipURL)
        _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        let cachedFiles2 = try FileManager.default.contentsOfDirectory(atPath: slotCacheDir.path)
        #expect(cachedFiles2.count == 1)
        #expect(cachedFiles2[0] != cachedFiles1[0])
        #expect(try Data(contentsOf: mountedRom) == romBytesV2)

        // Disconnect / remove source `.zip` -> status becomes `.offline`, launch throws `.offlineRequired`
        let parked = dir.appendingPathComponent("Aria.zip.parked")
        try FileManager.default.moveItem(at: zipURL, to: parked)
        if case .offline = store.status(for: app.id, slot: romSlot, installedHostedAssets: []) {
            // expected
        } else {
            Issue.record("expected .offline when bound file disappears")
        }
        do {
            _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
            Issue.record("expected LocalAssetError.offlineRequired")
        } catch let error as LocalAssetError {
            if case .offlineRequired(let appID, let slot, _, _) = error {
                #expect(appID == app.id && slot == "rom-file")
            } else {
                Issue.record("unexpected LocalAssetError: \(error)")
            }
        }

        // Reconnect source `.zip` -> recovers automatically without re-scanning!
        try FileManager.default.moveItem(at: parked, to: zipURL)
        if case .manual = store.status(for: app.id, slot: romSlot, installedHostedAssets: []) {
            // expected
        } else {
            Issue.record("expected .manual recovery when file returns")
        }
    }

    @Test func assetRulesSchema2DecodingValidationAndNoHardcodedFallback() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let cache = AssetRulesCache(root: root)

        // 1. Missing file returns empty schema-2 rules (NO hardcoded offline fallback rules!).
        let missing = cache.loadCached()
        #expect(missing.schema == 2)
        #expect(missing.entries.isEmpty)

        // 2. Decoding JSON without `schema` yields schema == 0 (NOT 2).
        let noSchema = try JSONDecoder().decode(AssetRules.self, from: Data(#"{"entries":[]}"#.utf8))
        #expect(noSchema.schema == 0)

        // 3. `generated_at` decode alias and `updated_at` encode key; missing `source` defaults to `.external` and encodes explicitly.
        let aliasJSON = Data("""
            {"schema":2,"generated_at":"2026-12-19T01:02:03Z","entries":[
              {"repo":"gizlet.io/a/b","id":"io.gizlet.b","name":"B","names":{"zh-CN":"乙"},"asset":"rom","kind":"file","mount":"rom/b.gba","required":true,"download":false,
               "detect":[{"extensions":[".gba"],"checks":[{"offset":160,"equals":"TESTROM"}]}]}
            ]}
            """.utf8)
        let decoded = try JSONDecoder().decode(AssetRules.self, from: aliasJSON)
        #expect(decoded.schema == 2)
        #expect(decoded.updatedAt == "2026-12-19T01:02:03Z")
        #expect(decoded.entries.count == 1)
        #expect(decoded.entries[0].source == .external)
        #expect(decoded.entries[0].displayName(for: "zh-CN") == "乙")

        let encoded = try JSONEncoder.sorted.encode(decoded)
        let encodedObj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(encodedObj["schema"] as? Int == 2)
        #expect(encodedObj["updated_at"] as? String == "2026-12-19T01:02:03Z")
        #expect(encodedObj["generated_at"] == nil)
        let encodedEntries = try #require(encodedObj["entries"] as? [[String: Any]])
        #expect(encodedEntries[0]["source"] as? String == "external")

        // 4. Rejects schema != 2, missing schema, and corrupt JSON (never returning hardcoded rules).
        try FileManager.default.createDirectory(at: root.store, withIntermediateDirectories: true)
        let invalidPayloads = [
            #"{"entries":[{"id":"io.gizlet.x","asset":"rom"}]}"#,
            #"{"schema":0,"entries":[{"id":"io.gizlet.x","asset":"rom"}]}"#,
            #"{"schema":1,"entries":[{"id":"io.gizlet.x","asset":"rom"}]}"#,
            #"{"schema":3,"entries":[{"id":"io.gizlet.x","asset":"rom"}]}"#,
            #"{not valid json"#,
            #"{"schema":"2","entries":[]}"#,
        ]
        for payload in invalidPayloads {
            try Data(payload.utf8).write(to: root.assetRulesFile)
            let loaded = cache.loadCached()
            #expect(loaded.schema == 2)
            #expect(loaded.entries.isEmpty)
        }
    }

    @Test func assetRulesSyncMigratesPreservesExternalSortsDeletesETagAndSkipsNoOpWrite() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let cache = AssetRulesCache(root: root)
        let fm = FileManager.default
        let legacyETag = root.store.appendingPathComponent("asset-rules.etag")

        try fm.createDirectory(at: root.store, withIntermediateDirectories: true)
        // Seed legacy schema: 1 file + legacy asset-rules.etag.
        let legacyV1 = Data("""
            {"schema":1,"generated_at":"2026-12-17T00:00:00Z","entries":[
              {"repo":"gizlet.io/old/game","id":"io.gizlet.old","name":"Old","asset":"rom","kind":"file","mount":"rom/old.gba","detect":[{"extensions":[".gba"]}]}
            ]}
            """.utf8)
        try legacyV1.write(to: root.assetRulesFile)
        try Data("\"v1-etag\"".utf8).write(to: legacyETag)

        // Install a Schema 4 app (must be excluded), a Schema 5 app without detect (excluded), and a Schema 5 app with detect (included).
        let s4Pack = makeAssetPack(id: "io.gizlet.s4", name: "base", mount: "base", files: [ZipFile(name: "a.bin", data: Data("a".utf8))])
        let s4URL = try write(s4Pack, to: dir, name: "s4.gzla")
        let s4Pkg = try write(makePackage(manifest: splitManifestJSON(id: "io.gizlet.s4", version: "1.0.0", assets: [manifestAsset(for: s4Pack, name: "base", mount: "base")])), to: dir, name: "s4.gzl")
        let s5NoDetectSlot = ManifestAsset(name: "data", mount: "data", kind: .dir, download: false, required: true)
        let s5NoDetectPkg = try write(makePackage(manifest: splitManifestJSON(id: "io.gizlet.nodetect", version: "1.0.0", assets: [s5NoDetectSlot])), to: dir, name: "nodetect.gzl")
        let s5DetectSlot = ManifestAsset(name: "rom", mount: "rom/g.gba", kind: .file, download: false, required: true,
                                         detect: [DetectRule(extensions: [".gba"], checks: [DetectCheck(offset: 0xA0, equals: .single("NEWGAME"))])])
        let s5DetectPkg = try write(makePackage(manifest: splitManifestJSON(id: "io.gizlet.s5z", name: "Z Game", version: "1.0.0", assets: [s5DetectSlot])), to: dir, name: "s5z.gzl")

        // Pre-seed asset-index.json with a stale app and an installed app before migration.
        let store = LocalAssetStore(root: root)
        try store.saveIndex(AssetIndex(volumes: [
            "path:/Volumes/OLD": AssetIndex.Volume(root: "/Volumes/OLD", scannedAt: 1, matches: [
                "io.gizlet.old": ["rom": [AssetMatch(path: "/Volumes/OLD/old.gba", ruleIndex: 0)]],
                "io.gizlet.s4": ["base": [AssetMatch(path: "/Volumes/OLD/s4", ruleIndex: 0)]],
            ])
        ]))

        // Installing s4 migrates schema 1 -> 2, removes legacy .etag, discards old v1 entries, and prunes io.gizlet.old from asset-index.json while keeping installed io.gizlet.s4.
        let appS4 = try library.install(s4Pkg, assets: ["base": .archive(s4URL)])
        #expect(!fm.fileExists(atPath: legacyETag.path))
        let afterS4 = cache.loadCached()
        #expect(afterS4.schema == 2)
        #expect(afterS4.entries.isEmpty)
        let idxAfterMigrate = store.loadIndex()
        #expect(idxAfterMigrate.volumes["path:/Volumes/OLD"]?.matches["io.gizlet.old"] == nil)
        #expect(idxAfterMigrate.volumes["path:/Volumes/OLD"]?.matches["io.gizlet.s4"] != nil)

        let appNoDetect = try library.install(s5NoDetectPkg)
        let appDetect = try library.install(s5DetectPkg)
        #expect(cache.loadCached().entries.map(\.id) == ["io.gizlet.s5z"])

        // Add external rules (including one overlapping (io.gizlet.s5z, rom) and one without explicit `source`).
        let extJSON = Data("""
            {"schema":2,"updated_at":"2026-12-19T00:00:00Z","entries":[
              {"repo":"gizlet.io/ext/override","id":"io.gizlet.s5z","name":"Ext Override","asset":"rom","kind":"file","mount":"rom/ext.gba","detect":[{"extensions":[".gba"],"checks":[{"offset":160,"equals":"EXTOLD"}]}]},
              {"source":"external","repo":"gizlet.io/ext/alpha","id":"io.gizlet.alpha","name":"Alpha","asset":"rom","kind":"file","mount":"rom/a.gba","detect":[{"extensions":[".gba"]}]}
            ]}
            """.utf8)
        try extJSON.write(to: root.assetRulesFile)
        try Data("\"stale-etag\"".utf8).write(to: legacyETag)

        let t1 = Date(timeIntervalSince1970: 1_797_638_400)
        let r1 = try cache.syncLocalRules(installedApps: [appS4, appNoDetect, appDetect], now: t1)
        #expect(r1.didWrite)
        #expect(r1.didRemoveLegacyETag)
        #expect(!fm.fileExists(atPath: legacyETag.path))
        // Deterministic ordering: (id, asset, source) with `.installed` before `.external`.
        #expect(r1.rules.entries.map { "\($0.id)|\($0.asset)|\($0.source.rawValue)" } == [
            "io.gizlet.alpha|rom|external",
            "io.gizlet.s5z|rom|installed",
            "io.gizlet.s5z|rom|external",
        ])

        // Effective scan entries: `.installed` overrides `.external` for the same (id, asset).
        let effective = AssetRulesCache.effectiveEntries(from: r1.rules.entries)
        #expect(effective.map { "\($0.id)|\($0.source.rawValue)" } == [
            "io.gizlet.alpha|external",
            "io.gizlet.s5z|installed",
        ])
        #expect(effective[1].detect == s5DetectSlot.detect)

        // Calling sync again with identical state does NOT rewrite disk or bump `updated_at`.
        let beforeBytes = try Data(contentsOf: root.assetRulesFile)
        let t2 = Date(timeIntervalSince1970: 1_797_642_000)
        let r2 = try cache.syncLocalRules(installedApps: [appS4, appNoDetect, appDetect], now: t2)
        #expect(!r2.didWrite)
        #expect(!r2.didRemoveLegacyETag)
        #expect(r2.rules.updatedAt == r1.rules.updatedAt)
        #expect(try Data(contentsOf: root.assetRulesFile) == beforeBytes)

        // If a leftover `.etag` appears on an unchanged schema 2 file, it is removed without rewriting `asset-rules.json`.
        try Data("\"leftover\"".utf8).write(to: legacyETag)
        let r3 = try cache.syncLocalRules(installedApps: [appS4, appNoDetect, appDetect], now: t2)
        #expect(r3.didRemoveLegacyETag)
        #expect(!fm.fileExists(atPath: legacyETag.path))
        #expect(!r3.didWrite)
    }

    @Test func assetRulesIncludesServicesAndAppLibraryLifecycleUpdatesAndPrunesIndex() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)
        let cache = store.rulesCache
        let fm = FileManager.default

        // 1. Place a Schema 5 service on disk + origins.json and verify `syncLocalRules()` includes it.
        let svcDir = root.services.appendingPathComponent("io.gizlet.svc", isDirectory: true)
        try fm.createDirectory(at: svcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.store, withIntermediateDirectories: true)
        let svcSlot = ManifestAsset(name: "data", mount: "data", kind: .dir, download: false, required: true,
                                    detect: [DetectRule(dirs: ["SvcData"], files: ["svc.bin"])])
        let svcManifest = splitManifestJSON(id: "io.gizlet.svc", name: "Svc", kind: "service", version: "1.0.0", assets: [svcSlot])
        try Data(svcManifest.utf8).write(to: svcDir.appendingPathComponent("manifest.json"))
        try Data(#"{"io.gizlet.svc":{"repo":"gizlet.io/alice/svc"}}"#.utf8).write(to: root.store.appendingPathComponent("origins.json"))

        try cache.syncLocalRules()
        let synced = cache.loadCached()
        #expect(synced.entries.count == 1)
        #expect(synced.entries[0].id == "io.gizlet.svc")
        #expect(synced.entries[0].source == .installed)
        #expect(synced.entries[0].repo == "gizlet.io/alice/svc")

        // 2. Install two Schema 5 apps: `io.gizlet.keepext` (also gets an external rule) and `io.gizlet.dropme` (installed only).
        let slotA = ManifestAsset(name: "rom", mount: "rom/a.gba", kind: .file, download: false, required: true,
                                  detect: [DetectRule(extensions: [".gba"])])
        let pkgA1 = try write(makePackage(manifest: splitManifestJSON(id: "io.gizlet.keepext", version: "1.0.0", assets: [slotA])), to: dir, name: "a1.gzl")
        let pkgB1 = try write(makePackage(manifest: splitManifestJSON(id: "io.gizlet.dropme", version: "1.0.0", assets: [slotA])), to: dir, name: "b1.gzl")
        let originA = StoreOrigin(repo: "gizlet.io/alice/keepext", repositoryID: nil, version: "1.0.0", tag: "v1.0.0", sha256: sha256(of: Data("x".utf8)))
        _ = try library.install(pkgA1, assets: nil, expectedID: "io.gizlet.keepext", origin: originA, isRunning: { _ in false })
        _ = try library.install(pkgB1, isRunning: { _ in false })

        // Verify installed entries carry repo for Store installs and "" for local .gzl installs.
        let installedEntries = cache.loadCached().entries
        #expect(installedEntries.first(where: { $0.id == "io.gizlet.keepext" })?.repo == "gizlet.io/alice/keepext")
        #expect(installedEntries.first(where: { $0.id == "io.gizlet.dropme" })?.repo == "")

        // Add an external rule for `io.gizlet.keepext`.
        var current = cache.loadCached()
        current.entries.append(AssetRuleEntry(source: .external, repo: "gizlet.io/ext/keepext", id: "io.gizlet.keepext", name: "KeepExt", asset: "rom", kind: .file, mount: "rom/a.gba", detect: [DetectRule(extensions: [".gba"])]))
        try cache.save(current)

        // Seed asset-index.json for both apps.
        try store.saveIndex(AssetIndex(volumes: [
            "path:/Volumes/ROM": AssetIndex.Volume(root: "/Volumes/ROM", scannedAt: 1, matches: [
                "io.gizlet.keepext": ["rom": [AssetMatch(path: "/Volumes/ROM/a.gba", ruleIndex: 0)]],
                "io.gizlet.dropme": ["rom": [AssetMatch(path: "/Volumes/ROM/b.gba", ruleIndex: 0)]],
            ])
        ]))

        // 3. Updating `io.gizlet.keepext` to remove `detect` drops its `.installed` entry while keeping `.external`.
        let slotANoDetect = ManifestAsset(name: "rom", mount: "rom/a.gba", kind: .file, download: false, required: true)
        let pkgA2 = try write(makePackage(manifest: splitManifestJSON(id: "io.gizlet.keepext", version: "2.0.0", assets: [slotANoDetect])), to: dir, name: "a2.gzl")
        _ = try library.install(pkgA2, isRunning: { _ in false })
        let keepExtEntries = cache.loadCached().entries.filter { $0.id == "io.gizlet.keepext" }
        #expect(keepExtEntries.count == 1)
        #expect(keepExtEntries[0].source == .external)

        // 4. Uninstall both apps: `keepext` retains its external rule and asset-index match; `dropme` is pruned from both!
        try library.uninstall("io.gizlet.keepext")
        try library.uninstall("io.gizlet.dropme")
        let afterUninstall = cache.loadCached().entries
        #expect(afterUninstall.contains { $0.id == "io.gizlet.keepext" && $0.source == .external })
        #expect(!afterUninstall.contains { $0.id == "io.gizlet.dropme" })
        let idxAfterUninstall = store.loadIndex()
        #expect(idxAfterUninstall.volumes["path:/Volumes/ROM"]?.matches["io.gizlet.keepext"] != nil)
        #expect(idxAfterUninstall.volumes["path:/Volumes/ROM"]?.matches["io.gizlet.dropme"] == nil)
    }

    @Test func readOnlyFourPartitionCardReconcilesInMemoryWithoutWriting() throws {
        let dir = try temporaryDirectory()
        let cardURL = dir.appendingPathComponent("GIZLETDATA", isDirectory: true)
        let cardRoot = DataRoot(url: cardURL)
        let fm = FileManager.default

        // 4-partition card: `device/store/asset-rules.json` with an external rule and a stale installed rule,
        // plus a Schema 5 app installed directly under `apps/<id>/manifest.json`.
        try fm.createDirectory(at: cardRoot.store, withIntermediateDirectories: true)
        let rulesJSON = Data("""
            {"schema":2,"updated_at":"2026-12-19T00:00:00Z","entries":[
              {"source":"installed","repo":"","id":"io.gizlet.stale","name":"Stale","asset":"rom","kind":"file","mount":"rom/s.gba","detect":[{"extensions":[".gba"]}]},
              {"source":"external","repo":"gizlet.io/ext/only","id":"io.gizlet.extonly","name":"Ext","asset":"rom","kind":"file","mount":"rom/e.gba","detect":[{"extensions":[".gba"]}]}
            ]}
            """.utf8)
        try rulesJSON.write(to: cardRoot.assetRulesFile)

        let cardAppDir = cardURL.appendingPathComponent("apps/io.gizlet.oncard", isDirectory: true)
        try fm.createDirectory(at: cardAppDir, withIntermediateDirectories: true)
        let slot = ManifestAsset(name: "rom", mount: "rom/c.gba", kind: .file, download: false, required: true,
                                 detect: [DetectRule(extensions: [".gba"], checks: [DetectCheck(offset: 0xA0, equals: .single("CARDGAME"))])])
        let manifest = splitManifestJSON(id: "io.gizlet.oncard", name: "On Card", version: "1.0.0",
                                         target: "aarch64-unknown-linux-gnu", assets: [slot])
        try Data(manifest.utf8).write(to: cardAppDir.appendingPathComponent("manifest.json"))
        try Data(#"{"io.gizlet.oncard":{"repo":"gizlet.io/alice/oncard"}}"#.utf8).write(to: cardRoot.store.appendingPathComponent("origins.json"))

        // Lock down permissions so any attempted write or lockfile creation fails.
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cardRoot.store.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cardRoot.device.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cardURL.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cardURL.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cardRoot.device.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cardRoot.store.path)
        }

        let cache = AssetRulesCache(root: cardRoot)
        let reconciled = cache.reconcileInMemory(includeCardLayoutApps: true)
        #expect(reconciled.schema == 2)
        #expect(reconciled.entries.map { "\($0.id)|\($0.source.rawValue)|\($0.repo)" } == [
            "io.gizlet.extonly|external|gizlet.io/ext/only",
            "io.gizlet.oncard|installed|gizlet.io/alice/oncard",
        ])
        #expect(!fm.fileExists(atPath: cardRoot.store.appendingPathComponent("asset-rules.lock").path))

        // `syncOrReconcileInMemory` falls back cleanly to in-memory reconciliation without crashing on read-only paths.
        if geteuid() != 0 {
            let fallback = cache.syncOrReconcileInMemory(installedApps: [])
            #expect(fallback.usedInMemoryFallback)
            #expect(!fallback.didWrite)
            #expect(fallback.rules.entries.map(\.id) == ["io.gizlet.extonly"])
            #expect(!fm.fileExists(atPath: cardRoot.store.appendingPathComponent("asset-rules.lock").path))
        }
    }

    @Test("Regression P1 #1: DLC install and removal never follow local asset symlinks or unmanaged ancestor symlinks")
    func dlcInstallAndRemoveNeverFollowLocalAssetSymlinks() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        // User's external local folder has `data/orig.pak` and `data/dlc/user_file.txt`.
        let userLocalDir = dir.appendingPathComponent("ExternalGame", isDirectory: true)
        try FileManager.default.createDirectory(at: userLocalDir.appendingPathComponent("data/dlc", isDirectory: true), withIntermediateDirectories: true)
        let userOrigPak = userLocalDir.appendingPathComponent("data/orig.pak")
        let userDlcFile = userLocalDir.appendingPathComponent("data/dlc/user_file.txt")
        try Data("user-orig-pak".utf8).write(to: userOrigPak)
        try Data("user-untouched".utf8).write(to: userDlcFile)

        // Optional hosted DLC mounted at `data/dlc` containing `voice.ogg` and `user_file.txt` (same relative name!).
        let dlcPack = makeAssetPack(id: "io.gizlet.symlinkguard", name: "dlc", mount: "data/dlc", files: [
            ZipFile(name: "voice.ogg", data: Data("dlc-voice".utf8)),
            ZipFile(name: "user_file.txt", data: Data("dlc-version".utf8)),
        ])
        let dlcURL = try write(dlcPack, to: dir, name: "io.gizlet.symlinkguard-assets-dlc.gzla")

        let localSlot = ManifestAsset(name: "base_local", mount: "", kind: .dir, download: false, required: false, title: "Base Local")
        let dlcSlot = ManifestAsset(name: "dlc", mount: "data/dlc", kind: .dir, download: true, required: false,
                                    title: "DLC", size: UInt64(dlcPack.count), sha256: sha256(of: dlcPack))
        let pkgBytes = makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.symlinkguard", version: "1.0.0", entry: "bin/hello",
                                        assets: [localSlot, dlcSlot]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        )
        let pkgURL = try write(pkgBytes, to: dir, name: "symlinkguard.gzl")
        let app = try library.install(pkgURL, assets: [:], isRunning: { _ in false })

        // Bind local dir at mount "" and mount via forced symlink -> `<pkg_dir>/data` becomes symlink to user's `data/`.
        _ = try store.setManualBinding(appID: app.id, slot: localSlot, url: userLocalDir, homeDirectory: "/nonexistent-home")
        _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en", forceSymlinkForTesting: true)
        let pkgDataDir = app.directory.appendingPathComponent("data")
        var st = stat()
        #expect(lstat(pkgDataDir.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK)

        // 1. Installing hosted DLC unmounts managed local symlinks first and writes strictly inside real `<pkg_dir>/data/dlc`.
        try library.installAsset(dlcURL, name: "dlc", for: app.id)
        #expect(lstat(pkgDataDir.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR)
        #expect(try Data(contentsOf: app.directory.appendingPathComponent("data/dlc/voice.ogg")) == Data("dlc-voice".utf8))
        // User's original directory MUST be completely untouched!
        #expect(!FileManager.default.fileExists(atPath: userLocalDir.appendingPathComponent("data/dlc/voice.ogg").path))
        #expect(try Data(contentsOf: userOrigPak) == Data("user-orig-pak".utf8))
        #expect(try Data(contentsOf: userDlcFile) == Data("user-untouched".utf8))

        // 2. Re-launching overlays local `data/orig.pak` alongside hosted `data/dlc/voice.ogg` without symlink-replacing `data`.
        _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: ["dlc"], language: "en", forceSymlinkForTesting: true)
        #expect(lstat(pkgDataDir.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR)
        #expect(FileManager.default.fileExists(atPath: app.directory.appendingPathComponent("data/orig.pak").path))
        #expect(try Data(contentsOf: app.directory.appendingPathComponent("data/dlc/voice.ogg")) == Data("dlc-voice".utf8))

        // 3. Removing hosted DLC cleanly removes only hosted files and NEVER touches user's original directory!
        try library.removeAsset(named: "dlc", from: app.id)
        #expect(!FileManager.default.fileExists(atPath: app.directory.appendingPathComponent("data/dlc/voice.ogg").path))
        #expect(try Data(contentsOf: userOrigPak) == Data("user-orig-pak".utf8))
        #expect(try Data(contentsOf: userDlcFile) == Data("user-untouched".utf8))

        // 4. Unmanaged symlink at `<pkg_dir>/data` is refused by BOTH installAsset and removeAsset without following it!
        try FileManager.default.createSymbolicLink(atPath: pkgDataDir.path, withDestinationPath: userLocalDir.appendingPathComponent("data").path)
        #expect(throws: PackageError.self) {
            try library.installAsset(dlcURL, name: "dlc", for: app.id)
        }
        #expect(!FileManager.default.fileExists(atPath: userLocalDir.appendingPathComponent("data/dlc/voice.ogg").path))
        #expect(try Data(contentsOf: userDlcFile) == Data("user-untouched".utf8))

        // Plant fake CHECKSUMS referencing `user_file.txt` under unmanaged symlink `data` -> removeAsset MUST throw and NOT delete user's file!
        let fakeSums = "\(sha256(of: Data("{}".utf8)))  asset.json\n\(sha256(of: Data("user-untouched".utf8)))  user_file.txt\n"
        try FileManager.default.createDirectory(at: app.directory.appendingPathComponent(".gizlet/assets", isDirectory: true), withIntermediateDirectories: true)
        try Data(fakeSums.utf8).write(to: app.directory.appendingPathComponent(".gizlet/assets/dlc.CHECKSUMS"))
        #expect(throws: PackageError.self) {
            try library.removeAsset(named: "dlc", from: app.id)
        }
        #expect(try Data(contentsOf: userDlcFile) == Data("user-untouched".utf8))
    }

    @Test("Regression P1 #2: local override of an installed hosted slot stashes hosted files cleanly (non-empty and empty mount) and unbind restores them")
    func hostedToLocalOverrideStashesHostedFilesAndUnbindRestoresThem() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        // --- Case A: Non-empty mount (`assets/data`) ---
        let hostedPackA = makeAssetPack(id: "io.gizlet.override.a", name: "gamedata", mount: "assets/data", files: [
            ZipFile(name: "world.pak", data: Data("HOSTED-WORLD-A".utf8)),
            ZipFile(name: "sub/extra.bin", data: Data("HOSTED-SUB-A".utf8)),
        ])
        let hostedURLA = try write(hostedPackA, to: dir, name: "override-a.gzla")
        let slotA = ManifestAsset(
            name: "gamedata", mount: "assets/data", kind: .dir, download: true, required: true,
            title: "Game Data",
            detect: [DetectRule(files: ["world.pak"])],
            size: UInt64(hostedPackA.count), sha256: sha256(of: hostedPackA)
        )
        let pkgA = try write(makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.override.a", version: "1.0.0", entry: "bin/hello", assets: [slotA]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        ), to: dir, name: "override-a.gzl")
        let appA = try library.install(pkgA, assets: ["gamedata": .archive(hostedURLA)])
        #expect(try Data(contentsOf: appA.directory.appendingPathComponent("assets/data/world.pak")) == Data("HOSTED-WORLD-A".utf8))
        #expect(library.canReuseAsset(id: appA.id, asset: slotA))

        let localDirA = dir.appendingPathComponent("LocalOverrideA", isDirectory: true)
        try FileManager.default.createDirectory(at: localDirA, withIntermediateDirectories: true)
        try Data("LOCAL-WORLD-A".utf8).write(to: localDirA.appendingPathComponent("world.pak"))

        _ = try store.setManualBinding(appID: appA.id, slot: slotA, url: localDirA, homeDirectory: "/nonexistent-home")
        if case .manual = store.status(for: appA.id, slot: slotA, installedHostedAssets: ["gamedata"]) {} else {
            Issue.record("expected .manual status to take priority over hosted")
        }

        // Launch 1 & Launch 2 both succeed and serve LOCAL files while hosted files are stashed.
        let planA1 = try AssetMounter.prepareLaunch(app: appA, store: store, installedHostedAssets: ["gamedata"], language: "en")
        #expect(planA1.slots.first?.mode == "manual")
        #expect(AssetMounter.hasStash(slotName: "gamedata", in: appA.directory))
        #expect(!library.canReuseAsset(id: appA.id, asset: slotA))
        #expect(try Data(contentsOf: appA.directory.appendingPathComponent("assets/data/world.pak")) == Data("LOCAL-WORLD-A".utf8))
        #expect(!FileManager.default.fileExists(atPath: appA.directory.appendingPathComponent("assets/data/sub/extra.bin").path))

        let planA2 = try AssetMounter.prepareLaunch(app: appA, store: store, installedHostedAssets: ["gamedata"], language: "en")
        #expect(planA2.slots.first?.mode == "manual")
        #expect(try Data(contentsOf: appA.directory.appendingPathComponent("assets/data/world.pak")) == Data("LOCAL-WORLD-A".utf8))

        // Unbind removes local override and restores hosted files 100% intact (and never touches user's localDirA)!
        try store.unbind(appID: appA.id, slot: "gamedata", packageDir: appA.directory)
        #expect(!AssetMounter.hasStash(slotName: "gamedata", in: appA.directory))
        #expect(store.status(for: appA.id, slot: slotA, installedHostedAssets: ["gamedata"]) == .hosted)
        #expect(try Data(contentsOf: appA.directory.appendingPathComponent("assets/data/world.pak")) == Data("HOSTED-WORLD-A".utf8))
        #expect(try Data(contentsOf: appA.directory.appendingPathComponent("assets/data/sub/extra.bin")) == Data("HOSTED-SUB-A".utf8))
        #expect(library.canReuseAsset(id: appA.id, asset: slotA))
        #expect(try Data(contentsOf: localDirA.appendingPathComponent("world.pak")) == Data("LOCAL-WORLD-A".utf8))

        // --- Case B: Empty mount (`""`) ---
        let hostedPackB = makeAssetPack(id: "io.gizlet.override.b", name: "rootdata", mount: "", files: [
            ZipFile(name: "content/level.dat", data: Data("HOSTED-LEVEL-B".utf8)),
        ])
        let hostedURLB = try write(hostedPackB, to: dir, name: "override-b.gzla")
        let slotB = ManifestAsset(
            name: "rootdata", mount: "", kind: .dir, download: true, required: true,
            title: "Root Data",
            detect: [DetectRule(files: ["content/level.dat"])],
            size: UInt64(hostedPackB.count), sha256: sha256(of: hostedPackB)
        )
        let pkgB = try write(makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.override.b", version: "1.0.0", entry: "bin/hello", assets: [slotB]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        ), to: dir, name: "override-b.gzl")
        let appB = try library.install(pkgB, assets: ["rootdata": .archive(hostedURLB)])
        #expect(try Data(contentsOf: appB.directory.appendingPathComponent("content/level.dat")) == Data("HOSTED-LEVEL-B".utf8))

        let localDirB = dir.appendingPathComponent("LocalOverrideB", isDirectory: true)
        try FileManager.default.createDirectory(at: localDirB.appendingPathComponent("content", isDirectory: true), withIntermediateDirectories: true)
        try Data("LOCAL-LEVEL-B".utf8).write(to: localDirB.appendingPathComponent("content/level.dat"))

        _ = try store.setManualBinding(appID: appB.id, slot: slotB, url: localDirB, homeDirectory: "/nonexistent-home")
        _ = try AssetMounter.prepareLaunch(app: appB, store: store, installedHostedAssets: ["rootdata"], language: "en")
        #expect(AssetMounter.hasStash(slotName: "rootdata", in: appB.directory))
        // Empty-mount override serves LOCAL `content/level.dat` while keeping code `bin/hello` intact!
        #expect(try Data(contentsOf: appB.directory.appendingPathComponent("content/level.dat")) == Data("LOCAL-LEVEL-B".utf8))
        #expect(FileManager.default.fileExists(atPath: appB.directory.appendingPathComponent("bin/hello").path))

        // Unbind restores hosted `content/level.dat` cleanly!
        try store.unbind(appID: appB.id, slot: "rootdata", packageDir: appB.directory)
        #expect(!AssetMounter.hasStash(slotName: "rootdata", in: appB.directory))
        #expect(try Data(contentsOf: appB.directory.appendingPathComponent("content/level.dat")) == Data("HOSTED-LEVEL-B".utf8))
        #expect(try Data(contentsOf: localDirB.appendingPathComponent("content/level.dat")) == Data("LOCAL-LEVEL-B".utf8))
    }

    @Test("Regression P2 #1: APFS clone is invalidated when replacement archive is imported into the same slot path")
    func apfsCloneInvalidatesWhenReplacementArchiveIsImported() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        let slot = ManifestAsset(name: "gamedata", mount: "assets/data", kind: .dir, download: false, required: true, title: "Game Data")
        let pkgURL = try write(makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.cloneinv", version: "1.0.0", entry: "bin/hello", assets: [slot]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        ), to: dir, name: "cloneinv.gzl")
        let app = try library.install(pkgURL, assets: [:])

        let zipV1 = try write(makeZip([
            ZipFile(name: "ver.txt", data: Data("v1".utf8)),
            ZipFile(name: "only_v1.dat", data: Data("old".utf8)),
        ]), to: dir, name: "v1.zip")
        let zipV2 = try write(makeZip([
            ZipFile(name: "ver.txt", data: Data("v2".utf8)),
            ZipFile(name: "only_v2.dat", data: Data("new".utf8)),
        ]), to: dir, name: "v2.zip")

        // 1. Import v1 archive and launch -> creates APFS clone (or symlink) pointing at user-assets/<id>/gamedata.
        let b1 = try store.importArchive(appID: app.id, slot: slot, archiveURL: zipV1)
        _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        #expect(try Data(contentsOf: app.directory.appendingPathComponent("assets/data/ver.txt")) == Data("v1".utf8))
        #expect(FileManager.default.fileExists(atPath: app.directory.appendingPathComponent("assets/data/only_v1.dat").path))

        // 2. Import replacement v2 archive at the EXACT same `user-assets/<id>/gamedata` path (without passing packageDir).
        let b2 = try store.importArchive(appID: app.id, slot: slot, archiveURL: zipV2)
        #expect(b1.path == b2.path)

        // 3. Next launch MUST detect the replaced source stamp, tear down the old APFS clone, and expose v2!
        _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        #expect(try Data(contentsOf: app.directory.appendingPathComponent("assets/data/ver.txt")) == Data("v2".utf8))
        #expect(FileManager.default.fileExists(atPath: app.directory.appendingPathComponent("assets/data/only_v2.dat").path))
        #expect(!FileManager.default.fileExists(atPath: app.directory.appendingPathComponent("assets/data/only_v1.dat").path))
    }

    @Test("Regression P2: APFS clone refreshes when a nested file inside the source directory is modified in place")
    func apfsCloneRefreshesWhenNestedFileIsModifiedInPlace() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        let sourceDir = dir.appendingPathComponent("LocalGame", isDirectory: true)
        let nestedDir = sourceDir.appendingPathComponent("sub/deep", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("config.ini")
        try Data("version=1".utf8).write(to: nestedFile)

        let slot = ManifestAsset(name: "gamedata", mount: "assets/data", kind: .dir, download: false, required: true, title: "Game Data")
        let pkgURL = try write(makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.nestedinv", version: "1.0.0", entry: "bin/hello", assets: [slot]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        ), to: dir, name: "nestedinv.gzl")
        let app = try library.install(pkgURL, assets: [:])

        _ = try store.setManualBinding(appID: app.id, slot: slot, url: sourceDir, homeDirectory: "/nonexistent-home")
        _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        let mountedNested = app.directory.appendingPathComponent("assets/data/sub/deep/config.ini")
        #expect(try Data(contentsOf: mountedNested) == Data("version=1".utf8))

        // Overwrite the nested file in place (same inode/size, bumping mtime strictly forward) without touching top-level `sourceDir`.
        let handle = try FileHandle(forWritingTo: nestedFile)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data("version=2".utf8))
        try handle.close()
        let futureDate = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: nestedFile.path)

        // Next launch MUST detect the nested file modification via recursive sourceStamp and refresh the APFS clone!
        _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        #expect(try Data(contentsOf: mountedNested) == Data("version=2".utf8))
    }

    @Test("Regression P2 #2: volume UUID mismatch marks removable binding offline even when another card has the same path")
    func volumeUUIDMismatchMarksRemovableBindingOffline() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)
        let store = LocalAssetStore(root: root)

        let romFile = dir.appendingPathComponent("game.gba")
        try Data("GBA-CARD-A".utf8).write(to: romFile)

        let slot = ManifestAsset(name: "rom", mount: "rom/game.gba", kind: .file, download: false, required: true, title: "GBA ROM")
        let pkgURL = try write(makePackage(
            manifest: splitManifestJSON(id: "io.gizlet.voluuid", version: "1.0.0", entry: "bin/hello", assets: [slot]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        ), to: dir, name: "voluuid.gzl")
        let app = try library.install(pkgURL, assets: [:])

        let realBinding = try store.setManualBinding(appID: app.id, slot: slot, url: romFile, homeDirectory: "/nonexistent-home")
        #expect(LocalAssetStore.isBindingOnline(realBinding))
        if case .manual = store.status(for: app.id, slot: slot, installedHostedAssets: []) {} else {
            Issue.record("expected .manual with matching volume identity")
        }

        // Simulate swapping in a different TF card at the same path by changing the recorded volume UUID.
        let wrongCardBinding = AssetBinding(
            mode: .manual,
            kind: .file,
            volume: "uuid:00000000-0000-0000-0000-000000000000",
            path: romFile.path
        )
        #expect(!LocalAssetStore.isBindingOnline(wrongCardBinding))
        var bindings = store.loadBindings()
        bindings.apps[app.id, default: [:]][slot.name] = wrongCardBinding
        try store.saveBindings(bindings)

        if case .offline = store.status(for: app.id, slot: slot, installedHostedAssets: []) {} else {
            Issue.record("expected .offline when volume UUID mismatches")
        }
        #expect(throws: LocalAssetError.offlineRequired(appID: app.id, slot: "rom", title: "GBA ROM", path: romFile.path)) {
            _ = try AssetMounter.prepareLaunch(app: app, store: store, installedHostedAssets: [], language: "en")
        }

        // `path:` fallback and `nil`-volume (`unpacked`) bindings remain online normally.
        #expect(LocalAssetStore.isBindingOnline(AssetBinding(mode: .auto, kind: .file, volume: "path:\(dir.path)", path: romFile.path)))
        #expect(LocalAssetStore.isBindingOnline(AssetBinding(mode: .unpacked, kind: .file, volume: nil, path: romFile.path)))
    }
}
