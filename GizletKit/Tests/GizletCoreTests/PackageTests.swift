import Foundation
@testable import GizletCore
import Testing

@Suite struct ManifestTests {
    @Test func readsSchemaOneAndTwoApps() throws {
        let one = try Manifest.parse(Data(manifestJSON().utf8))
        #expect(one.kind == .app)
        let two = try Manifest.parse(Data(manifestJSON(extra: #", "kind": "app", "schema": 2"#).replacingOccurrences(of: #""schema": 1, "#, with: "").utf8))
        #expect(two.kind == .app)
    }

    @Test func refusesBadManifests() {
        let bad = [
            #"[1]"#,
            #"{"schema": 3, "id": "a.b", "name": "x", "version": "1", "target": "a-b-c", "tier": "lite", "entry": "x"}"#,
            #"{"schema": 2, "id": "a.b", "name": "x", "version": "1", "target": "a-b-c", "tier": "lite", "entry": "x"}"#,
            #"{"schema": 1, "kind": "service", "id": "a.b", "name": "x", "version": "1", "target": "a-b-c", "tier": "lite", "entry": "x"}"#,
            manifestJSON(id: "Hello.World"),
            manifestJSON(id: "hello"),
            manifestJSON(tier: "max"),
            manifestJSON(target: "darwin"),
            manifestJSON(entry: "../escape"),
            manifestJSON(entry: "/bin/sh"),
            manifestJSON(extra: #", "runtime": 2"#),
            manifestJSON(name: " "),
        ]
        for text in bad {
            #expect(throws: PackageError.self, "\(text)") { try Manifest.parse(Data(text.utf8)) }
        }
    }

    /// A service's capabilities (gizlet.toml `capabilities`), read for the confirmation.
    @Test func readsCapabilities() throws {
        let service = manifestJSON(extra: #", "kind": "service", "schema": 2, "capabilities": ["CAP_NET_ADMIN"]"#)
            .replacingOccurrences(of: #""schema": 1, "#, with: "")
        #expect(try Manifest.parse(Data(service.utf8)).capabilities == ["CAP_NET_ADMIN"])
        #expect(try Manifest.parse(Data(manifestJSON().utf8)).capabilities == nil)
    }

    @Test func readsSchemaThreeRuntimesAndRunnerApps() throws {
        let runtime = try Manifest.parse(Data("""
            {"schema": 3, "kind": "runtime", "id": "io.gizlet.runtime.love2d", "name": "Love2D",
             "version": "11.5.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite",
             "rootfs": "runtime.sqfs", "platform": "r36s"}
            """.utf8))
        #expect(runtime.kind == .runtime)
        #expect(runtime.nonEmptyEntry == nil)
        #expect(runtime.rootfs == "runtime.sqfs")
        #expect(runtime.runtimeDependencies.isEmpty)

        let game = try Manifest.parse(Data("""
            {"schema": 3, "kind": "app", "id": "io.gizlet.game", "name": "Game",
             "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite",
             "runner": "github.com/gizlet/love2d-runtime", "runtimes": ["io.gizlet.runtime.sdl2", "github.com/gizlet/love2d-runtime"],
             "payload": "package.sqfs", "mount_names": ["saves", "assets"], "args": ["--fullscreen"]}
            """.utf8))
        #expect(game.kind == .app)
        #expect(game.runner == "github.com/gizlet/love2d-runtime")
        #expect(game.payload == "package.sqfs")
        #expect(game.mountNames == ["saves", "assets"])
        #expect(game.runtimeDependencies == ["github.com/gizlet/love2d-runtime", "io.gizlet.runtime.sdl2"])

        let relativeRootfs = try Manifest.parse(Data("""
            {"schema": 3, "kind": "runtime", "id": "io.gizlet.rt.rel", "name": "Rel",
             "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite",
             "rootfs": "dir/rt.sqfs"}
            """.utf8))
        #expect(relativeRootfs.rootfs == "dir/rt.sqfs")

        let bad = [
            #"{"schema": 2, "kind": "runtime", "id": "io.gizlet.rt", "name": "RT", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "rootfs": "rt.sqfs"}"#,
            #"{"schema": 3, "kind": "app", "id": "io.gizlet.a", "name": "A", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite"}"#,
            #"{"schema": 3, "kind": "runtime", "id": "io.gizlet.rt", "name": "RT", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite"}"#,
            #"{"schema": 3, "kind": "runtime", "id": "io.gizlet.rt", "name": "RT", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "rootfs": "../rt.sqfs"}"#,
            #"{"schema": 3, "kind": "service", "id": "io.gizlet.svc", "name": "S", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "entry": "bin/s", "rootfs": "rt.sqfs"}"#,
            #"{"schema": 3, "kind": "runtime", "id": "io.gizlet.rt", "name": "RT", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "rootfs": "rt.sqfs", "payload": "p.sqfs"}"#,
            #"{"schema": 3, "kind": "app", "id": "io.gizlet.a", "name": "A", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "runner": "github.com/gizlet/love2d", "payload": "dir/pkg.sqfs"}"#,
            #"{"schema": 3, "kind": "app", "id": "io.gizlet.a", "name": "A", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "runner": "github.com/gizlet/love2d", "entry": "   "}"#,
            #"{"schema": 3, "kind": "runtime", "id": "io.gizlet.rt", "name": "RT", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "rootfs": "rt.sqfs", "entry": "   "}"#,
            #"{"schema": 3, "kind": "app", "id": "io.gizlet.a", "name": "A", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "runner": "../evil"}"#,
            #"{"schema": 3, "kind": "app", "id": "io.gizlet.a", "name": "A", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "runner": "github.com/org/repo?q=1"}"#,
            #"{"schema": 3, "kind": "app", "id": "io.gizlet.a", "name": "A", "version": "1.0.0", "target": "aarch64-unknown-linux-gnu", "tier": "lite", "runner": "a//b"}"#,
        ]
        for json in bad {
            #expect(throws: PackageError.self) { try Manifest.parse(Data(json.utf8)) }
        }
    }

    @Test func localizesNamesByPrimarySubtag() throws {
        let manifest = try Manifest.parse(Data(manifestJSON(extra: #", "names": {"zh-CN": "你好"}"#).utf8))
        #expect(manifest.name(for: "zh-CN") == "你好")
        #expect(manifest.name(for: "zh-Hans") == "你好")
        #expect(manifest.name(for: "en") == "Hello")
    }

    @Test func checksIDsAndPaths() {
        #expect(isValidAppID("io.gizlet.rocket-snail"))
        #expect(!isValidAppID("io..gizlet"))
        #expect(!isValidAppID("io.Gizlet"))
        #expect(relativePathProblem("bin/a") == nil)
        for bad in ["", "/a", "a//b", "a/./b", "a/../b", "a\\b", "C:/a"] {
            #expect(relativePathProblem(bad) != nil, "\(bad)")
        }
        #expect(runtimeSpecProblem("github.com/gizlet/love2d") == nil)
        #expect(runtimeSpecProblem("io.gizlet.rt.love2d") == nil)
        for bad in ["", "   ", "/abs", "a//b", "a/./b", "../evil", "github.com/org/repo?x=1", "a#frag", "a\\b"] {
            #expect(runtimeSpecProblem(bad) != nil, "\(bad)")
        }
    }

    @Test func checksHandheldAppRootfsStillRequiresEntryFile() throws {
        let directory = try temporaryDirectory()
        let rootfsMissingEntry = makePackage(
            manifest: #"{"schema":2,"kind":"app","id":"io.gizlet.rfs","name":"RFS","version":"1.0.0","target":"aarch64-unknown-linux-gnu","tier":"lite","entry":"bin/app","rootfs":"dir/root.sqfs"}"#,
            files: [ZipFile(name: "dir/root.sqfs", data: Data("sqfs".utf8))]
        )
        #expect(throws: HandheldPackageProblem.invalid("no entry file bin/app")) {
            _ = try HandheldPackage.inspect(write(rootfsMissingEntry, to: directory, name: "missing-entry.gzl"), for: .r36)
        }
        let runtimeValid = makePackage(
            manifest: #"{"schema":3,"kind":"runtime","id":"io.gizlet.rt","name":"RT","version":"1.0.0","target":"aarch64-unknown-linux-gnu","tier":"lite","rootfs":"dir/root.sqfs"}"#,
            files: [ZipFile(name: "dir/root.sqfs", data: Data("sqfs".utf8))]
        )
        let inspected = try HandheldPackage.inspect(write(runtimeValid, to: directory, name: "runtime.gzl"), for: .r36)
        #expect(inspected.manifest.kind == .runtime)
    }
}

@Suite struct LibraryTests {
    @Test func hostedEntriesRequireBinaryWasm() throws {
        let directory = try temporaryDirectory()
        let library = AppLibrary(root: DataRoot(url: directory))
        let manifest = manifestJSON(entry: "game.wasm")
        let script = makePackage(manifest: manifest, files: [ZipFile(name: "game.wasm", data: helloScript)])
        #expect(throws: PackageError.self) { try library.install(write(script, to: directory)) }
        let wasm = Data([0, 97, 115, 109, 1, 0, 0, 0])
        let installed = try library.install(write(makePackage(manifest: manifest, files: [ZipFile(name: "game.wasm", data: wasm)]), to: directory))
        #expect(installed.usesGameHost)
    }

    @Test func installsListsAndRunsAPackage() throws {
        let directory = try temporaryDirectory()
        let library = AppLibrary(root: DataRoot(url: directory.appendingPathComponent("data")))
        let installed = try library.install(write(makePackage(), to: directory))
        #expect(installed.id == "dev.example.hello")
        #expect(library.list().map(\.id) == ["dev.example.hello"])
        let mode = try FileManager.default.attributesOfItem(atPath: installed.entry.path)[.posixPermissions] as? Int
        #expect(mode == 0o755)
        let output = try runTool(installed.entry.path, [])
        #expect(String(decoding: output, as: UTF8.self) == "hello \n")
    }

    @Test func acceptsAMachOEntryForThisMac() throws {
        let directory = try temporaryDirectory()
        let library = AppLibrary(root: DataRoot(url: directory))
        let binary = try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true"))
        _ = try library.install(write(makePackage(files: [ZipFile(name: "bin/hello", data: binary, mode: 0o100755)]), to: directory))
        #expect(library.app("dev.example.hello") != nil)
    }

    @Test func refusesPackagesThisMacCannotRun() throws {
        let directory = try temporaryDirectory()
        let library = AppLibrary(root: DataRoot(url: directory.appendingPathComponent("data")))
        let elf = Data([0x7F, 0x45, 0x4C, 0x46, 2, 1, 1, 0] + [UInt8](repeating: 0, count: 56))
        let cases: [(Data, String)] = [
            (makePackage(manifest: manifestJSON(target: "aarch64-unknown-linux-gnu")), "built for"),
            (makePackage(manifest: manifestJSON(extra: #", "kind": "service", "schema": 2"#).replacingOccurrences(of: #""schema": 1, "#, with: "")), "service"),
            (makePackage(files: [ZipFile(name: "bin/hello", data: elf, mode: 0o100755)]), "not a macOS executable"),
        ]
        for (package, message) in cases {
            let error = #expect(throws: PackageError.self) { try library.install(write(package, to: directory)) }
            #expect(error?.localizedDescription.contains(message) == true, "\(String(describing: error))")
        }
        #expect(library.list().isEmpty)
    }

    @Test func refusesUnsafeOrDamagedPackages() throws {
        let directory = try temporaryDirectory()
        let library = AppLibrary(root: DataRoot(url: directory.appendingPathComponent("data")))
        let hello = ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)
        let cases: [(Data, String)] = [
            (makePackage(files: [hello, ZipFile(name: "../evil", data: Data("x".utf8))]), "evil"),
            (makePackage(files: [hello, ZipFile(name: "link", data: Data("bin/hello".utf8), mode: 0o120777)]), "link"),
            (makePackage(files: [hello, ZipFile(name: "BIN/HELLO", data: Data("x".utf8))]), "twice"),
            (makePackage(files: [hello, ZipFile(name: "setuid", data: Data("x".utf8), mode: 0o104755)]), "setuid"),
            (makePackage(files: [hello, ZipFile(name: "Cafe\u{301}", data: Data("x".utf8)), ZipFile(name: "Caf\u{e9}", data: Data("y".utf8))]), "twice"),
            (makePackage(files: [hello, ZipFile(name: "bin/hello/x", data: Data("x".utf8))]), "both a file and a folder"),
            (makePackage(checksums: "\(String(repeating: "0", count: 64))  bin/hello\n"), "checksum"),
            (makePackage(checksums: ""), "not listed"),
            (makeZip([ZipFile(name: "manifest.json", data: Data(manifestJSON().utf8))]), "CHECKSUMS"),
            (makeZip([ZipFile(name: "manifest.json", data: Data(manifestJSON().utf8))], unicodeExtra: true), "renamed"),
            (Data("not a zip".utf8), "zip"),
        ]
        for (package, message) in cases {
            let error = #expect(throws: PackageError.self) { try library.install(write(package, to: directory)) }
            #expect(error?.localizedDescription.contains(message) == true, "expected \(message): \(String(describing: error))")
        }
        #expect(library.list().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.root.apps.path).isEmpty)
    }

    @Test func updatesAndUninstallKeepSharedContentAndEveryProfilesSaves() throws {
        let directory = try temporaryDirectory()
        let root = DataRoot(url: directory.appendingPathComponent("data"))
        let library = AppLibrary(root: root)
        let profiles = Profiles(root: root)
        let first = try profiles.current()
        let second = try profiles.create(name: "Second")
        let installed = try library.install(write(makePackage(), to: directory))
        let shared = try root.prepareSharedDirectory(for: installed.id)
        let book = shared.appendingPathComponent("book.pdf")
        try Data("shared".utf8).write(to: book)
        for profile in [first, second] {
            let saves = ProfileStore(directory: profiles.directory(profile.id)).saveDirectory(for: "dev.example.hello")
            try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
            try Data(profile.id.utf8).write(to: saves.appendingPathComponent("save.dat"))
        }
        #expect(throws: PackageError.running("dev.example.hello")) {
            try library.install(write(makePackage(manifest: manifestJSON(version: "2.0.0")), to: directory), isRunning: { _ in true })
        }
        let updated = try library.install(write(makePackage(manifest: manifestJSON(version: "2.0.0")), to: directory))
        #expect(updated.manifest.version == "2.0.0")
        try library.uninstall("dev.example.hello")
        #expect(library.app("dev.example.hello") == nil)
        #expect(try Data(contentsOf: book) == Data("shared".utf8))
        for profile in [first, second] {
            let save = ProfileStore(directory: profiles.directory(profile.id)).saveDirectory(for: "dev.example.hello").appendingPathComponent("save.dat")
            #expect(try Data(contentsOf: save) == Data(profile.id.utf8))
        }
    }

    @Test func refusesAPackageNamingAnotherApp() throws {
        let directory = try temporaryDirectory()
        let library = AppLibrary(root: DataRoot(url: directory.appendingPathComponent("data")))
        #expect(throws: PackageError.self) { try library.install(write(makePackage(), to: directory), expectedID: "dev.example.other") }
        let runtime = makePackage(manifest: #"{"schema":3,"kind":"runtime","id":"io.gizlet.rt","name":"RT","version":"1.0.0","target":"\#(hostTarget)","tier":"lite","rootfs":"rt.sqfs"}"#,
                                  files: [ZipFile(name: "rt.sqfs", data: Data("sqfs".utf8))])
        #expect(throws: PackageError.self) { try library.install(write(runtime, to: directory, name: "rt.gzl")) }
    }

    @Test func readsATruncatedUniversalHeaderSafely() throws {
        let directory = try temporaryDirectory()
        for bytes in [[0xCA, 0xFE, 0xBA, 0xBE], [0xCA, 0xFE, 0xBA, 0xBF, 0, 0], [0xCA, 0xFE, 0xBA, 0xBE, 0, 0, 0, 2]] as [[UInt8]] {
            let file = try write(Data(bytes), to: directory, name: "fat")
            #expect(ExecutableFormat.of(file) == .other)
        }
    }

    @Test func readsUniversalBinaries() throws {
        let format = ExecutableFormat.of(URL(fileURLWithPath: "/usr/bin/true"))
        guard case .machO(let types) = format else { Issue.record("not Mach-O: \(format)"); return }
        #expect(types.contains(Platform.cpuType(of: hostTarget)!))
    }

    @Test func validatesSchemaFourManifestAndAssetMetadata() throws {
        let fakeHash = String(repeating: "a", count: 64)
        let validAsset = ManifestAsset(name: "common", mount: "assets", size: 128, sha256: fakeHash)
        let parsed = try Manifest.parse(Data(splitManifestJSON(assets: [validAsset]).utf8))
        #expect(parsed.effectiveSchema == 4 && parsed.isSplit && parsed.splitAssets == [validAsset])

        // Schema 4 service is allowed too.
        let svc = try Manifest.parse(Data(splitManifestJSON(kind: "service", assets: [validAsset]).utf8))
        #expect(svc.kind == .service && svc.isSplit)

        // Schema 4 forbids runtime, empty assets, >8 assets, duplicate names, invalid names/mounts, and assets on schema < 4.
        let badManifests = [
            splitManifestJSON(kind: "runtime", entry: nil, assets: [validAsset], extra: #", "rootfs": "r.sqfs""#),
            splitManifestJSON(assets: []),
            splitManifestJSON(assets: (0..<9).map { ManifestAsset(name: "a\($0)", mount: "m\($0)", size: 10, sha256: fakeHash) }),
            splitManifestJSON(assets: [validAsset, validAsset]),
            splitManifestJSON(assets: [ManifestAsset(name: "BadName", mount: "assets", size: 10, sha256: fakeHash)]),
            splitManifestJSON(assets: [ManifestAsset(name: "common", mount: ".gizlet/x", size: 10, sha256: fakeHash)]),
            splitManifestJSON(assets: [ManifestAsset(name: "common", mount: "../escape", size: 10, sha256: fakeHash)]),
            splitManifestJSON(assets: [ManifestAsset(name: "common", mount: String(repeating: "a", count: 201), size: 10, sha256: fakeHash)]),
            splitManifestJSON(assets: [ManifestAsset(name: "common", mount: "assets", size: 0, sha256: fakeHash)]),
            splitManifestJSON(assets: [ManifestAsset(name: "common", mount: "assets", size: 10, sha256: "not-a-sha")]),
            #"{"schema": 3, "kind": "app", "id": "dev.example.hello", "name": "Hello", "version": "1.0.0", "target": "\#(hostTarget)", "tier": "lite", "entry": "bin/hello", "assets": [{"name": "common", "mount": "assets", "size": 10, "sha256": "\#(fakeHash)"}]}"#,
        ]
        for json in badManifests {
            #expect(throws: PackageError.self) { try Manifest.parse(Data(json.utf8)) }
        }

        // AssetMetadata accepts optional mount (defaulting to "") and strictly forbids version/target/tier/unknown keys.
        let withMount = try AssetMetadata.parse(Data(#"{"schema": 1, "id": "dev.example.hello", "name": "common", "mount": "assets/hd"}"#.utf8))
        #expect(withMount == AssetMetadata(schema: 1, id: "dev.example.hello", name: "common", mount: "assets/hd"))
        let defaultMount = try AssetMetadata.parse(Data(#"{"schema": 1, "id": "dev.example.hello", "name": "common"}"#.utf8))
        #expect(defaultMount.mount == "")
        for badMeta in [
            #"{"schema": 2, "id": "dev.example.hello", "name": "common"}"#,
            #"{"schema": 1, "id": "dev.example.hello", "name": "common", "version": "1.0.0"}"#,
            #"{"schema": 1, "id": "dev.example.hello", "name": "common", "target": "aarch64-apple-darwin"}"#,
            #"{"schema": 1, "id": "dev.example.hello", "name": "common", "tier": "lite"}"#,
            #"{"schema": 1, "id": "dev.example.hello", "name": "common", "extra": true}"#,
            #"{"schema": 1, "id": "dev.example.hello", "name": "common", "mount": ".gizlet/sub"}"#,
        ] {
            #expect(throws: PackageError.self) { try AssetMetadata.parse(Data(badMeta.utf8)) }
        }
    }

    @Test func installsReusesAndValidatesSchemaFourSplitPackages() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir.appendingPathComponent("data", isDirectory: true))
        let library = AppLibrary(root: root)

        let commonData = makeAssetPack(id: "dev.example.split", name: "common", mount: "assets",
                                       files: [ZipFile(name: "bg.png", data: Data("v1-bg".utf8)),
                                               ZipFile(name: "sub/sfx.wav", data: Data("wav".utf8)),
                                               ZipFile(name: "cache/", data: Data(), mode: 0o040755)])
        let hdData = makeAssetPack(id: "dev.example.split", name: "hd", mount: "assets/hd",
                                   files: [ZipFile(name: "hi.png", data: Data("hd-bytes".utf8))])
        let commonAsset = manifestAsset(for: commonData, name: "common", mount: "assets")
        let hdAsset = manifestAsset(for: hdData, name: "hd", mount: "assets/hd")

        // 1. Fresh sideload automatically discovers sibling `<id>-assets-<name>.gzla` (including nested mounts!).
        let sideloadDir = dir.appendingPathComponent("sideload", isDirectory: true)
        try FileManager.default.createDirectory(at: sideloadDir, withIntermediateDirectories: true)
        _ = try write(commonData, to: sideloadDir, name: "dev.example.split-assets-common.gzla")
        _ = try write(hdData, to: sideloadDir, name: "dev.example.split-assets-hd.gzla")
        let v1Code = makePackage(manifest: splitManifestJSON(id: "dev.example.split", version: "1.0.0", assets: [commonAsset, hdAsset]))
        let v1URL = try write(v1Code, to: sideloadDir, name: "split-1.0.0.gzl")

        let installedV1 = try library.install(v1URL)
        #expect(installedV1.manifest.effectiveSchema == 4)
        #expect(try Data(contentsOf: installedV1.directory.appendingPathComponent("assets/bg.png")) == Data("v1-bg".utf8))
        #expect(try Data(contentsOf: installedV1.directory.appendingPathComponent("assets/hd/hi.png")) == Data("hd-bytes".utf8))
        // Archived CHECKSUMS live under `.gizlet/assets/`, never inside `<mount>`.
        #expect(FileManager.default.fileExists(atPath: installedV1.directory.appendingPathComponent(".gizlet/assets/common.CHECKSUMS").path))
        #expect(FileManager.default.fileExists(atPath: installedV1.directory.appendingPathComponent(".gizlet/assets/hd.CHECKSUMS").path))
        #expect(!FileManager.default.fileExists(atPath: installedV1.directory.appendingPathComponent("assets/asset.json").path))
        #expect(!FileManager.default.fileExists(atPath: installedV1.directory.appendingPathComponent("assets/CHECKSUMS").path))
        #expect(library.canReuseAsset(id: "dev.example.split", asset: commonAsset))
        #expect(library.canReuseAsset(id: "dev.example.split", asset: hdAsset))

        // 2. Code-only update via `.reuse` clones unchanged assets cleanly without needing `.gzla` files.
        let v2Dir = dir.appendingPathComponent("v2", isDirectory: true)
        try FileManager.default.createDirectory(at: v2Dir, withIntermediateDirectories: true)
        let v2Code = makePackage(manifest: splitManifestJSON(id: "dev.example.split", version: "1.1.0", assets: [commonAsset, hdAsset]),
                                 files: [ZipFile(name: "bin/hello", data: Data("#!/bin/sh\necho v2\n".utf8), mode: 0o100755)])
        let v2URL = try write(v2Code, to: v2Dir, name: "split-1.1.0.gzl")
        let installedV2 = try library.install(v2URL, assets: ["common": .reuse, "hd": .reuse])
        #expect(installedV2.manifest.version == "1.1.0")
        #expect(try Data(contentsOf: installedV2.directory.appendingPathComponent("assets/bg.png")) == Data("v1-bg".utf8))
        #expect(try Data(contentsOf: installedV2.directory.appendingPathComponent("assets/hd/hi.png")) == Data("hd-bytes".utf8))
        // Explicit empty directory (`cache/`) is preserved across code-only reuse updates, and deleting it invalidates reuse.
        var isCacheDir: ObjCBool = false
        let cacheDir = installedV2.directory.appendingPathComponent("assets/cache")
        #expect(FileManager.default.fileExists(atPath: cacheDir.path, isDirectory: &isCacheDir) && isCacheDir.boolValue)
        try FileManager.default.removeItem(at: cacheDir)
        #expect(!library.canReuseAsset(id: "dev.example.split", asset: commonAsset))
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        #expect(library.canReuseAsset(id: "dev.example.split", asset: commonAsset))

        // 3. Tampering (extra file, modified file, or symlink under mount) invalidates reuse.
        let extraFile = installedV2.directory.appendingPathComponent("assets/intruder.txt")
        try Data("bad".utf8).write(to: extraFile)
        #expect(!library.canReuseAsset(id: "dev.example.split", asset: commonAsset))
        #expect(throws: PackageError.self) {
            try library.install(v2URL, assets: ["common": .reuse, "hd": .reuse])
        }
        try FileManager.default.removeItem(at: extraFile)
        #expect(library.canReuseAsset(id: "dev.example.split", asset: commonAsset))

        try Data("corrupted".utf8).write(to: installedV2.directory.appendingPathComponent("assets/bg.png"))
        #expect(!library.canReuseAsset(id: "dev.example.split", asset: commonAsset))
        do {
            _ = try library.install(v2URL, assets: ["common": .reuse, "hd": .reuse])
            Issue.record("expected assetReuseInvalid")
        } catch PackageError.assetReuseInvalid(let name, _) {
            #expect(name == "common")
        }

        // 4. Rejects entry-level collisions (including case-folded), file-vs-dir ancestor collision,
        //    manifest.json / .gizlet/ inside .gzla, and native entry living inside .gzla.
        let collidingAsset = makeAssetPack(id: "dev.example.col", name: "a", mount: "bin",
                                           files: [ZipFile(name: "HELLO", data: Data("dup".utf8))])
        let colURL = try write(collidingAsset, to: dir, name: "col.gzla")
        let colCode = makePackage(manifest: splitManifestJSON(id: "dev.example.col", assets: [manifestAsset(for: collidingAsset, name: "a", mount: "bin")]))
        #expect(throws: PackageError.self) {
            try library.install(try write(colCode, to: dir, name: "col.gzl"), assets: ["a": .archive(colURL)])
        }

        let dirConflictAsset = makeAssetPack(id: "dev.example.dircol", name: "a", mount: "",
                                             files: [ZipFile(name: "bin/hello/child.txt", data: Data("x".utf8))])
        let dirColURL = try write(dirConflictAsset, to: dir, name: "dircol.gzla")
        let dirColCode = makePackage(manifest: splitManifestJSON(id: "dev.example.dircol", assets: [manifestAsset(for: dirConflictAsset, name: "a", mount: "")]))
        #expect(throws: PackageError.self) {
            try library.install(try write(dirColCode, to: dir, name: "dircol.gzl"), assets: ["a": .archive(dirColURL)])
        }

        let badManifestInGzla = makeAssetPack(id: "dev.example.bm", name: "a", mount: "assets",
                                              files: [ZipFile(name: "manifest.json", data: Data("{}".utf8))])
        let bmURL = try write(badManifestInGzla, to: dir, name: "bm.gzla")
        let bmCode = makePackage(manifest: splitManifestJSON(id: "dev.example.bm", assets: [manifestAsset(for: badManifestInGzla, name: "a", mount: "assets")]))
        #expect(throws: PackageError.self) {
            try library.install(try write(bmCode, to: dir, name: "bm.gzl"), assets: ["a": .archive(bmURL)])
        }

        let gizletInGzla = makeAssetPack(id: "dev.example.gz", name: "a", mount: "",
                                         files: [ZipFile(name: ".gizlet/evil", data: Data("x".utf8))])
        let gzURL = try write(gizletInGzla, to: dir, name: "gz.gzla")
        let gzCode = makePackage(manifest: splitManifestJSON(id: "dev.example.gz", assets: [manifestAsset(for: gizletInGzla, name: "a", mount: "")]))
        #expect(throws: PackageError.self) {
            try library.install(try write(gzCode, to: dir, name: "gz.gzl"), assets: ["a": .archive(gzURL)])
        }

        // Native entry cannot live inside `.gzla`, whereas a runner `entry` CAN live inside `.gzla` during unpack.
        let entryInAsset = makeAssetPack(id: "dev.example.ent", name: "a", mount: "assets",
                                         files: [ZipFile(name: "main.lua", data: Data("print(1)\n".utf8))])
        let entURL = try write(entryInAsset, to: dir, name: "ent.gzla")
        let nativeEntCode = makePackage(manifest: splitManifestJSON(id: "dev.example.ent", entry: "assets/main.lua",
                                                                    assets: [manifestAsset(for: entryInAsset, name: "a", mount: "assets")]),
                                        files: [])
        #expect(throws: PackageError.self) {
            try library.unpack(try write(nativeEntCode, to: dir, name: "native-ent.gzl"), assets: ["a": .archive(entURL)],
                               into: dir.appendingPathComponent("unpack-native", isDirectory: true))
        }
        let runnerEntCode = makePackage(manifest: splitManifestJSON(id: "dev.example.ent", entry: "assets/main.lua",
                                                                    assets: [manifestAsset(for: entryInAsset, name: "a", mount: "assets")],
                                                                    extra: #", "runner": "github.com/gizlet/love2d""#),
                                        files: [])
        let unpackedRunner = try library.unpack(try write(runnerEntCode, to: dir, name: "runner-ent.gzl"), assets: ["a": .archive(entURL)],
                                                into: dir.appendingPathComponent("unpack-runner", isDirectory: true))
        #expect(unpackedRunner.runner == "github.com/gizlet/love2d")
    }

    @Test("Schema 5 manifest validation, runner entry in local slot, and optional DLC install/remove lifecycle")
    func schemaFiveManifestValidationAndOptionalDLCLifecycle() throws {
        let dir = try temporaryDirectory()
        let library = AppLibrary(root: DataRoot(url: dir.appendingPathComponent("root", isDirectory: true)))

        // 1. MAX_ASSETS = 8 accepted in Schema 5; 9 slots rejected.
        let eightSlots = (1...8).map { idx in
            ManifestAsset(name: "slot\(idx)", mount: "slots/s\(idx)", kind: .dir, download: false, required: false)
        }
        let eightManifest = try Manifest.parse(Data(splitManifestJSON(id: "dev.example.s5max", assets: eightSlots).utf8))
        #expect(eightManifest.schema == 5 && eightManifest.splitAssets.count == 8)

        let nineSlots = eightSlots + [ManifestAsset(name: "slot9", mount: "slots/s9", kind: .dir, download: false, required: false)]
        #expect(throws: PackageError.self) {
            _ = try Manifest.parse(Data(splitManifestJSON(id: "dev.example.s5nine", assets: nineSlots).utf8))
        }

        // 2. Schema 4 rejects Schema 5-only fields (download: false, required: false, kind: file).
        let s4BadJSON = #"{"schema": 4, "id": "dev.example.s4bad", "name": "Bad", "version": "1.0.0", "target": "\#(hostTarget)", "tier": "lite", "entry": "bin/hello", "assets": [{"name": "rom", "mount": "rom.gba", "kind": "file", "download": false, "required": false}]}"#
        #expect(throws: PackageError.self) {
            _ = try Manifest.parse(Data(s4BadJSON.utf8))
        }

        // 2b. Schema 5 rejects `kind: "file"` with `download: true` (`.gzla` Schema 1 is strictly a directory archive).
        let fileHostedJSON = #"{"schema": 5, "id": "dev.example.filehosted", "name": "Bad", "version": "1.0.0", "target": "\#(hostTarget)", "tier": "lite", "entry": "bin/hello", "assets": [{"name": "rom", "mount": "rom/game.gba", "kind": "file", "download": true, "required": true, "size": 128, "sha256": "\#(String(repeating: "a", count: 64))"}]}"#
        #expect(throws: PackageError.self) {
            _ = try Manifest.parse(Data(fileHostedJSON.utf8))
        }

        // 3. Runner + entry pointing into a download=false slot without payload unpacks cleanly.
        let romSlot = ManifestAsset(name: "rom", mount: "roms/game.gba", kind: .file, download: false, required: true,
                                    title: "Game ROM", titles: ["zh-CN": "游戏 ROM"])
        let runnerLocalManifest = splitManifestJSON(
            id: "dev.example.gba", name: "GBA Runner", version: "1.0.0",
            entry: "roms/game.gba", assets: [romSlot],
            extra: #", "runner": "github.com/gizlet/mgba""#
        )
        let runnerLocalPkg = try write(makePackage(manifest: runnerLocalManifest, files: []), to: dir, name: "gba.gzl")
        let unpacked = try library.unpack(runnerLocalPkg, assets: [:], into: dir.appendingPathComponent("unpack-gba", isDirectory: true))
        #expect(unpacked.schema == 5 && unpacked.runner == "github.com/gizlet/mgba")
        #expect(romSlot.displayTitle(for: "zh-CN") == "游戏 ROM")
        #expect(romSlot.displayTitle(for: "en") == "Game ROM")

        // 4. Optional hosted DLC lifecycle: install base without optional DLC -> installAsset -> removeAsset.
        let basePack = makeAssetPack(id: "dev.example.dlc", name: "base", mount: "assets/base",
                                     files: [ZipFile(name: "tiles.bin", data: Data("tiles".utf8))])
        let voicePack = makeAssetPack(id: "dev.example.dlc", name: "voice", mount: "assets/voice",
                                      files: [ZipFile(name: "jp.ogg", data: Data("ogg-bytes".utf8))])
        let baseURL = try write(basePack, to: dir, name: "dev.example.dlc-assets-base.gzla")
        let voiceURL = try write(voicePack, to: dir, name: "dev.example.dlc-assets-voice.gzla")
        let baseSlot = ManifestAsset(name: "base", mount: "assets/base", kind: .dir, download: true, required: true,
                                     size: UInt64(basePack.count), sha256: sha256(of: basePack))
        let voiceSlot = ManifestAsset(name: "voice", mount: "assets/voice", kind: .dir, download: true, required: false,
                                      title: "Voice Pack", size: UInt64(voicePack.count), sha256: sha256(of: voicePack))
        let localSlot = ManifestAsset(name: "custom", mount: "assets/custom", kind: .dir, download: false, required: false)
        let codeBytes = makePackage(
            manifest: splitManifestJSON(id: "dev.example.dlc", name: "DLC App", version: "1.0.0",
                                        assets: [baseSlot, voiceSlot, localSlot]),
            files: [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        )
        let codeURL = try write(codeBytes, to: dir, name: "dlc.gzl")

        let installed = try library.install(codeURL, assets: ["base": .archive(baseURL)])
        #expect(library.installedHostedAssets(of: installed.id) == ["base"])
        #expect(FileManager.default.fileExists(atPath: installed.directory.appendingPathComponent("assets/base/tiles.bin").path))
        #expect(!FileManager.default.fileExists(atPath: installed.directory.appendingPathComponent("assets/voice/jp.ogg").path))

        // Install optional DLC after base install.
        try library.installAsset(voiceURL, name: "voice", for: installed.id)
        #expect(library.installedHostedAssets(of: installed.id) == ["base", "voice"])
        #expect(FileManager.default.fileExists(atPath: installed.directory.appendingPathComponent("assets/voice/jp.ogg").path))

        // Refuses to remove required slot.
        #expect(throws: PackageError.assetRequired("base")) {
            try library.removeAsset(named: "base", from: installed.id)
        }

        // Removing optional DLC deletes its files & archived CHECKSUMS while keeping base intact.
        try library.removeAsset(named: "voice", from: installed.id)
        #expect(library.installedHostedAssets(of: installed.id) == ["base"])
        #expect(!FileManager.default.fileExists(atPath: installed.directory.appendingPathComponent("assets/voice/jp.ogg").path))
        #expect(!FileManager.default.fileExists(atPath: installed.directory.appendingPathComponent(".gizlet/assets/voice.CHECKSUMS").path))
        #expect(FileManager.default.fileExists(atPath: installed.directory.appendingPathComponent("assets/base/tiles.bin").path))
    }

    @Test func genericRomDescriptorManifestValidation() throws {
        let validJSON = """
        {
          "schema": 5,
          "kind": "app",
          "runtime": 1,
          "id": "io.gizlet.platform.nes",
          "name": "NES ROM Runner",
          "version": "0.1.0",
          "platform": "nes",
          "target": "aarch64-unknown-linux-gnu",
          "tier": "lite",
          "runner": "github.com/gizlet/runtime-rag",
          "args": ["--core", "nestopia"],
          "entry": "rom/game.nes",
          "assets": [{
            "name": "rom",
            "mount": "rom/game.nes",
            "kind": "file",
            "download": false,
            "required": true,
            "generic": true,
            "detect": [{
              "extensions": [".nes", ".unf"],
              "dirs": ["nes", "fc"],
              "exclude": ["bios.nes", "bios/disksys.rom"]
            }]
          }]
        }
        """
        let manifest = try Manifest.parse(Data(validJSON.utf8))
        let slot = try #require(manifest.assets?.first)
        #expect(slot.generic == true)
        #expect(slot.usesSchema5 == true)
        #expect(slot.detect?.first?.dirs == ["nes", "fc"])
        #expect(slot.detect?.first?.exclude == ["bios.nes", "bios/disksys.rom"])

        // Non-generic file slot rejects dirs/exclude.
        let badNonGeneric = validJSON.replacingOccurrences(of: #""generic": true,"#, with: #""generic": false,"#)
        #expect(throws: PackageError.self) {
            _ = try Manifest.parse(Data(badNonGeneric.utf8))
        }

        // Native platform rejected for generic descriptor.
        let badNative = validJSON.replacingOccurrences(of: #""platform": "nes""#, with: #""platform": "native""#)
        #expect(throws: PackageError.self) {
            _ = try Manifest.parse(Data(badNative.utf8))
        }

        // sha256 rejected on generic descriptor.
        let badSHA = validJSON.replacingOccurrences(
            of: #""exclude": ["bios.nes", "bios/disksys.rom"]"#,
            with: #""sha256": ["\#(String(repeating: "a", count: 64))"]"#
        )
        #expect(throws: PackageError.self) {
            _ = try Manifest.parse(Data(badSHA.utf8))
        }

        // Publish Console ResolvedBuildAsset preserves `generic: true` and PatchedZip stamps it into manifest.json.
        let resolvedJSON = """
        {
          "name": "rom",
          "kind": "file",
          "mount": "rom/game.nes",
          "download": false,
          "required": true,
          "generic": true,
          "detect": [{"extensions": [".nes"], "dirs": ["nes"], "exclude": ["bios.nes"]}]
        }
        """
        let resolved = try JSONDecoder().decode(ResolvedBuildAsset.self, from: Data(resolvedJSON.utf8))
        #expect(resolved.generic == true)
        #expect(resolved.manifestAsset.generic == true)
        #expect(resolved.manifestAsset.detect?.first?.dirs == ["nes"])
        #expect(resolved.manifestAsset.detect?.first?.exclude == ["bios.nes"])

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-generic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let baseManifest = """
        {"schema":5,"kind":"app","runtime":1,"id":"io.gizlet.platform.nes","name":"NES ROM Runner","version":"0.1.0","platform":"nes","target":"aarch64-unknown-linux-gnu","tier":"lite","runner":"github.com/gizlet/runtime-rag","args":["--core","nestopia"],"entry":"rom/game.nes"}
        """
        let baseURL = try write(makePackage(manifest: baseManifest, files: []), to: dir, name: "nes.gzl")
        let patched = try PatchedZip.open(url: baseURL, targetVersion: "0.1.0-dev.1", resolvedAssets: [resolved.manifestAsset])
        let outURL = dir.appendingPathComponent("nes-patched.gzl")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: outURL)
        var offset: UInt64 = 0
        while offset < patched.size {
            let chunk = try patched.read(offset: offset, length: Int(min(65_536, patched.size - offset)))
            if chunk.isEmpty { break }
            try fh.write(contentsOf: chunk)
            offset += UInt64(chunk.count)
        }
        try fh.close()
        let patchedManifest = try AppLibrary.readManifest(of: outURL)
        #expect(patchedManifest.version == "0.1.0-dev.1")
        #expect(patchedManifest.assets?.first?.generic == true)
        #expect(patchedManifest.assets?.first?.detect?.first?.dirs == ["nes"])
    }
}
