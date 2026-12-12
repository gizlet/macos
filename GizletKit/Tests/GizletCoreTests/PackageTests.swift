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
}
