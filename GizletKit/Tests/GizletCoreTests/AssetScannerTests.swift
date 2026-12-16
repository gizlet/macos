import CryptoKit
import Foundation
import Testing
@testable import GizletCore

@Suite struct AssetScannerTests {
    @Test func ahoCorasickMatchesMultipleOverlappingAndBinaryPatterns() {
        let trie = AhoCorasickTrie(patterns: [
            Data("ULJM-05066".utf8),
            Data("0506".utf8),
            Data([0x00, 0xFF, 0xAB, 0xCD]),
            Data("CASTLE".utf8),
        ])
        #expect(!trie.isEmpty)

        var payload = Data(repeating: 0x20, count: 128)
        payload.replaceSubrange(16..<26, with: Data("ULJM-05066".utf8))
        payload.replaceSubrange(64..<68, with: Data([0x00, 0xFF, 0xAB, 0xCD]))

        let hits = trie.matchedPatternIDs(in: payload)
        #expect(hits == [0, 1, 2])
        #expect(AhoCorasickTrie(patterns: []).matchedPatternIDs(in: payload).isEmpty)
    }

    @Test func compiledRuleTreeMatchesOffsetTablesSha256And64KiBAhoCorasick() throws {
        let dir = try temporaryDirectory()
        let roms = dir.appendingPathComponent("roms", isDirectory: true)
        try FileManager.default.createDirectory(at: roms, withIntermediateDirectories: true)

        // 1. GBA ROM: offset 0xA0 ("CASTLEVANIA2") + offset 0xAC in ["A2CE", "A2CJ", "A2CP"], uppercase extension `.GBA`
        var gbaBytes = Data(repeating: 0, count: 512)
        gbaBytes.replaceSubrange(0xA0..<(0xA0 + 12), with: Data("CASTLEVANIA2".utf8))
        gbaBytes.replaceSubrange(0xAC..<(0xAC + 4), with: Data("A2CJ".utf8))
        let gbaURL = roms.appendingPathComponent("AriaOfSorrow.GBA")
        try gbaBytes.write(to: gbaURL)

        // 2. NES ROM: matched by exact file_size + sha256 (O(1) sha256_by_size bucket)
        let nesBytes = Data("NES\u{1A}".utf8) + Data(repeating: 0x42, count: 4092)
        let nesSHA = sha256(of: nesBytes)
        let nesURL = roms.appendingPathComponent("Contra.nes")
        try nesBytes.write(to: nesURL)

        // Wrong-size NES file must not match sha256_by_size
        let wrongSizeNes = roms.appendingPathComponent("Other.nes")
        try Data(repeating: 0x11, count: 1024).write(to: wrongSizeNes)

        // 3. PSP ISO: matched by 64 KiB Aho-Corasick single pass (`contains: "ULJM-05066"`, `head_bytes: 65536`)
        var pspBytes = Data(repeating: 0, count: 80_000)
        pspBytes.replaceSubrange(32_768..<(32_768 + 10), with: Data("ULJM-05066".utf8))
        let pspURL = roms.appendingPathComponent("MHP.iso")
        try pspBytes.write(to: pspURL)

        // PSP ISO with marker PAST 64 KiB must NOT match
        var latePspBytes = Data(repeating: 0, count: 80_000)
        latePspBytes.replaceSubrange(70_000..<(70_000 + 10), with: Data("ULJM-05066".utf8))
        let latePspURL = roms.appendingPathComponent("TooLate.iso")
        try latePspBytes.write(to: latePspURL)

        let entries: [StoreAssetRuleEntry] = [
            StoreAssetRuleEntry(
                repo: "gizlet.io/test/gba", id: "io.gizlet.gba", name: "Aria", asset: "rom",
                kind: .file, mount: "rom/game.gba", required: true, download: false,
                detect: [DetectRule(
                    extensions: [".gba"],
                    checks: [
                        DetectCheck(offset: 0xA0, equals: .single("CASTLEVANIA2")),
                        DetectCheck(offset: 0xAC, equals: .multiple(["A2CE", "A2CJ", "A2CP"])),
                    ]
                )]
            ),
            StoreAssetRuleEntry(
                repo: "gizlet.io/test/nes", id: "io.gizlet.nes", name: "Contra", asset: "rom",
                kind: .file, mount: "rom/contra.nes", required: true, download: false,
                detect: [DetectRule(
                    extensions: [".nes"],
                    sha256: [nesSHA],
                    checks: [DetectCheck(minBytes: UInt64(nesBytes.count), maxBytes: UInt64(nesBytes.count))]
                )]
            ),
            StoreAssetRuleEntry(
                repo: "gizlet.io/test/psp", id: "io.gizlet.psp", name: "MHP", asset: "rom",
                kind: .file, mount: "rom/mhp.iso", required: true, download: false,
                detect: [DetectRule(
                    extensions: [".iso", ".cso"],
                    checks: [DetectCheck(contains: "ULJM-05066", headBytes: 65_536)]
                )]
            ),
        ]

        let tree = CompiledRuleTree(entries: entries)
        let (volumes, report) = AssetScanner.scan(roots: [roms], tree: tree, homeDirectory: "/nonexistent-home")
        #expect(report.scannedVolumes == 1)
        #expect(report.matchedSlots == 3)

        let allMatches = volumes.values.flatMap { vol in
            vol.matches.flatMap { appID, bySlot in
                bySlot.flatMap { slot, list in list.map { (appID, slot, $0) } }
            }
        }
        #expect(allMatches.contains { $0.0 == "io.gizlet.gba" && $0.2.path == gbaURL.standardizedFileURL.path })
        #expect(allMatches.contains { $0.0 == "io.gizlet.nes" && $0.2.path == nesURL.standardizedFileURL.path })
        #expect(allMatches.contains { $0.0 == "io.gizlet.psp" && $0.2.path == pspURL.standardizedFileURL.path })
        #expect(!allMatches.contains { $0.2.path == latePspURL.standardizedFileURL.path })
    }

    @Test func steamVDFAndACFFastPathAndDirAnchorRootExcludeZipEntries() throws {
        let dir = try temporaryDirectory()
        let steamRoot = dir.appendingPathComponent("Steam", isDirectory: true)
        let steamapps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        let secondLib = dir.appendingPathComponent("ExternalSteam", isDirectory: true)
        let secondSteamapps = secondLib.appendingPathComponent("steamapps", isDirectory: true)
        let gameDir = secondSteamapps.appendingPathComponent("common/Balatro", isDirectory: true)
        try FileManager.default.createDirectory(at: steamapps.appendingPathComponent("common", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)

        let vdf = """
        "libraryfolders"
        {
            "0"
            {
                "path"      "\(steamRoot.path)"
                "apps"
                {
                    "400"   "12345"
                }
            }
            "1"
            {
                "path"      "\(secondLib.path)"
                "apps"
                {
                    "2379780" "67890"
                }
            }
        }
        """
        try Data(vdf.utf8).write(to: steamapps.appendingPathComponent("libraryfolders.vdf"))

        let acf = """
        "AppState"
        {
            "appid"         "2379780"
            "name"          "Balatro"
            "installdir"    "Balatro"
        }
        """
        try Data(acf.utf8).write(to: secondSteamapps.appendingPathComponent("appmanifest_2379780.acf"))

        // Create SFX-like Balatro.exe with appended ZIP containing `main.lua` and `game.lua`
        var sfx = Data("MZ-FAKE-PE-HEADER-STUB".utf8)
        let loveZip = makeZip([
            ZipFile(name: "main.lua", data: Data("print('balatro')".utf8)),
            ZipFile(name: "game.lua", data: Data("return {}".utf8)),
        ])
        sfx.append(loveZip)
        try sfx.write(to: gameDir.appendingPathComponent("Balatro.exe"))

        // Also create a non-Steam directory game with `root: "data"` and an excluded directory
        let customRoot = dir.appendingPathComponent("Games", isDirectory: true)
        let goodGame = customRoot.appendingPathComponent("RPG/MyRPG", isDirectory: true)
        let excludedGame = customRoot.appendingPathComponent("RPG/MyRPG_Demo", isDirectory: true)
        try FileManager.default.createDirectory(at: goodGame.appendingPathComponent("data", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: excludedGame.appendingPathComponent("data", isDirectory: true), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: goodGame.appendingPathComponent("data/world.pak"))
        try Data("x".utf8).write(to: goodGame.appendingPathComponent("unique_anchor.dat"))
        try Data("x".utf8).write(to: excludedGame.appendingPathComponent("data/world.pak"))
        try Data("x".utf8).write(to: excludedGame.appendingPathComponent("unique_anchor.dat"))
        try Data("demo".utf8).write(to: excludedGame.appendingPathComponent("DEMO.flag"))

        // Verify VDF/ACF parsing
        let libs = SteamLibraryReader.libraryCommonDirectories(steamRoot: steamRoot)
        #expect(libs.count == 2)
        let steamApps = SteamLibraryReader.installedApps(steamRoot: steamRoot)
        #expect(steamApps[2_379_780]?.installDirectory.standardizedFileURL == gameDir.standardizedFileURL)
        #expect(steamApps[2_379_780]?.name == "Balatro")

        let entries: [StoreAssetRuleEntry] = [
            StoreAssetRuleEntry(
                repo: "gizlet.io/test/balatro", id: "io.gizlet.balatro", name: "Balatro", asset: "gamedata",
                kind: .dir, mount: "", required: true, download: false,
                detect: [DetectRule(
                    steamAppID: 2_379_780,
                    dirs: ["Balatro"],
                    files: ["Balatro.exe"],
                    checks: [DetectCheck(file: "Balatro.exe", zipEntries: ["main.lua", "game.lua"])]
                )]
            ),
            StoreAssetRuleEntry(
                repo: "gizlet.io/test/rpg", id: "io.gizlet.rpg", name: "RPG", asset: "data",
                kind: .dir, mount: "data", required: true, download: false,
                detect: [DetectRule(
                    files: ["unique_anchor.dat", "data/world.pak"],
                    exclude: ["DEMO.flag"],
                    root: "data"
                )]
            ),
        ]

        let tree = CompiledRuleTree(entries: entries)
        // Even if we ONLY pass `customRoot` as a walk root, `steamApps` O(1) fast path still finds Balatro!
        let (volumes, report) = AssetScanner.scan(roots: [customRoot], tree: tree, steamApps: steamApps, homeDirectory: "/nonexistent-home")
        #expect(report.matchedSlots == 2)

        let balatroHits = volumes.values.flatMap { $0.matches["io.gizlet.balatro"]?["gamedata"] ?? [] }
        #expect(balatroHits.count == 1)
        #expect(balatroHits[0].path == gameDir.standardizedFileURL.path)

        let rpgHits = volumes.values.flatMap { $0.matches["io.gizlet.rpg"]?["data"] ?? [] }
        #expect(rpgHits.count == 1)
        #expect(rpgHits[0].path == goodGame.standardizedFileURL.path)
        #expect(rpgHits[0].root == "data")
        #expect(rpgHits[0].resolvedDirectoryPath == goodGame.appendingPathComponent("data").standardizedFileURL.path)
    }

    @Test func transparentZipSingleRomInspectionAndSafetyRejections() throws {
        let dir = try temporaryDirectory()
        let roms = dir.appendingPathComponent("zip-roms", isDirectory: true)
        try FileManager.default.createDirectory(at: roms, withIntermediateDirectories: true)

        // 1. Valid single-ROM `.zip` (with __MACOSX junk ignored and uppercase `.GBA` inside)
        var gbaBytes = Data(repeating: 0, count: 512)
        gbaBytes.replaceSubrange(0xA0..<(0xA0 + 12), with: Data("CASTLEVANIA2".utf8))
        gbaBytes.replaceSubrange(0xAC..<(0xAC + 4), with: Data("A2CE".utf8))
        let validZip = makeZip([
            ZipFile(name: "__MACOSX/._Aria.GBA", data: Data("apple-double".utf8)),
            ZipFile(name: "Aria.GBA", data: gbaBytes),
        ])
        let validZipURL = roms.appendingPathComponent("Aria.zip")
        try validZip.write(to: validZipURL)
        let mtimeBefore = try FileManager.default.attributesOfItem(atPath: validZipURL.path)[.modificationDate] as? Date

        // 2. Multi-ROM `.zip` -> must be rejected
        let multiZip = makeZip([
            ZipFile(name: "One.gba", data: gbaBytes),
            ZipFile(name: "Two.gba", data: gbaBytes),
        ])
        try multiZip.write(to: roms.appendingPathComponent("Multi.zip"))

        // 3. Nested `.zip` -> must be rejected
        let nestedZip = makeZip([
            ZipFile(name: "inner.zip", data: validZip),
            ZipFile(name: "Aria.gba", data: gbaBytes),
        ])
        try nestedZip.write(to: roms.appendingPathComponent("Nested.zip"))

        // 4. Symlink inside `.zip` -> must be rejected
        let symlinkZip = makeZip([
            ZipFile(name: "Aria.gba", data: gbaBytes, mode: 0o120777),
        ])
        try symlinkZip.write(to: roms.appendingPathComponent("Symlink.zip"))

        // 5. Encrypted entry flag (bit 0) -> must be rejected
        var encryptedZip = makeZip([ZipFile(name: "Aria.gba", data: gbaBytes)])
        // Flip GP bit 0 in central directory entry (search for PK\x01\x02)
        if let cdRange = encryptedZip.range(of: Data([0x50, 0x4B, 0x01, 0x02])) {
            encryptedZip[cdRange.lowerBound + 8] |= 0x01
        }
        try encryptedZip.write(to: roms.appendingPathComponent("Encrypted.zip"))

        // 6. Zip bomb > 64 MiB declared uncompressed size -> must be rejected without expanding!
        var bombZip = makeZip([ZipFile(name: "Bomb.gba", data: gbaBytes)])
        if let cdRange = bombZip.range(of: Data([0x50, 0x4B, 0x01, 0x02])) {
            let huge: UInt32 = 70 << 20 // 70 MiB > 64 MiB limit
            bombZip[cdRange.lowerBound + 24] = UInt8(huge & 0xFF)
            bombZip[cdRange.lowerBound + 25] = UInt8((huge >> 8) & 0xFF)
            bombZip[cdRange.lowerBound + 26] = UInt8((huge >> 16) & 0xFF)
            bombZip[cdRange.lowerBound + 27] = UInt8((huge >> 24) & 0xFF)
        }
        try bombZip.write(to: roms.appendingPathComponent("Bomb.zip"))

        let entries: [StoreAssetRuleEntry] = [
            StoreAssetRuleEntry(
                repo: "gizlet.io/test/gba", id: "io.gizlet.gba", name: "Aria", asset: "rom",
                kind: .file, mount: "rom/game.gba", required: true, download: false,
                detect: [DetectRule(
                    extensions: [".gba"],
                    checks: [
                        DetectCheck(offset: 0xA0, equals: .single("CASTLEVANIA2")),
                        DetectCheck(offset: 0xAC, equals: .multiple(["A2CE", "A2CJ", "A2CP"])),
                    ]
                )]
            )
        ]

        let tree = CompiledRuleTree(entries: entries)
        let (volumes, _) = AssetScanner.scan(roots: [roms], tree: tree, homeDirectory: "/nonexistent-home")
        let hits = volumes.values.flatMap { $0.matches["io.gizlet.gba"]?["rom"] ?? [] }
        #expect(hits.count == 1)
        #expect(hits[0].path == validZipURL.standardizedFileURL.path)
        #expect(hits[0].zipEntry == "Aria.GBA")

        // Verify source `.zip` was NEVER mutated
        let mtimeAfter = try FileManager.default.attributesOfItem(atPath: validZipURL.path)[.modificationDate] as? Date
        #expect(mtimeBefore == mtimeAfter)
        #expect(try Data(contentsOf: validZipURL) == validZip)
    }

    @Test func sensitiveDirectoriesAndSymlinksAreHardExcluded() throws {
        let fakeHome = "/Users/tester"
        for blocked in [
            "/", "/System", "/System/Library", "/etc", "/private/etc", "/usr", "/usr/local",
            "/private", fakeHome,
            "\(fakeHome)/.ssh", "\(fakeHome)/.gnupg", "\(fakeHome)/.aws", "\(fakeHome)/.kube",
            "\(fakeHome)/Library/Keychains",
            "/tmp/project/node_modules", "/tmp/project/.git",
        ] {
            #expect(AssetPathPolicy.problem(for: URL(fileURLWithPath: blocked), homeDirectory: fakeHome) != nil,
                    "Expected \(blocked) to be rejected")
        }
        #expect(AssetPathPolicy.problem(for: URL(fileURLWithPath: "\(fakeHome)/Games/ROMs"), homeDirectory: fakeHome) == nil)

        // Verify scanner never traverses `.ssh` / `node_modules` / `.git` or follows symlinks!
        let dir = try temporaryDirectory()
        let root = dir.appendingPathComponent("scan-root", isDirectory: true)
        let outside = dir.appendingPathComponent("outside-secret", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".ssh", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("node_modules/pkg", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git/objects", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let nesBytes = Data("NES\u{1A}".utf8) + Data(repeating: 0x55, count: 512)
        let nesSHA = sha256(of: nesBytes)
        try nesBytes.write(to: root.appendingPathComponent(".ssh/secret.nes"))
        try nesBytes.write(to: root.appendingPathComponent("node_modules/pkg/hidden.nes"))
        try nesBytes.write(to: root.appendingPathComponent(".git/objects/hidden.nes"))
        try nesBytes.write(to: outside.appendingPathComponent("linked.nes"))

        // Symlinked dir and symlinked file inside scan-root pointing outside (plus self-loop)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link-dir"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.nes"), withDestinationURL: outside.appendingPathComponent("linked.nes"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)

        let entries: [StoreAssetRuleEntry] = [
            StoreAssetRuleEntry(
                repo: "gizlet.io/test/nes", id: "io.gizlet.nes", name: "NES", asset: "rom",
                kind: .file, mount: "rom/game.nes", required: true, download: false,
                detect: [DetectRule(extensions: [".nes"], sha256: [nesSHA],
                                    checks: [DetectCheck(minBytes: UInt64(nesBytes.count), maxBytes: UInt64(nesBytes.count))])]
            )
        ]
        let (volumes, _) = AssetScanner.scan(roots: [root], tree: CompiledRuleTree(entries: entries), homeDirectory: "/nonexistent-home")
        let hits = volumes.values.flatMap { $0.matches["io.gizlet.nes"]?["rom"] ?? [] }
        #expect(hits.isEmpty)
    }
}
