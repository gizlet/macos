import Darwin
import Foundation
@testable import GizletCore
import Testing

@Suite struct AppLaunchTests {
    @Test func preparesCanonicalEnvironmentAndStripsLauncherKeys() throws {
        let dir = try temporaryDirectory()
        let root = DataRoot(url: dir)
        let library = AppLibrary(root: root)
        let profiles = Profiles(root: root)
        let profile = try profiles.current()
        let profileStore = ProfileStore(directory: profiles.directory(profile.id))
        let assetStore = LocalAssetStore(root: root)

        var custom = InputMapping.defaults
        custom.keyboard[4] = ["Space"]
        try profileStore.save(custom)

        let appDir = root.apps.appendingPathComponent("dev.example.launch", isDirectory: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let manifest = Manifest(
            schema: 2,
            id: "dev.example.launch",
            name: "Launch Test",
            version: "1.0.0",
            target: "aarch64-apple-darwin",
            tier: "full",
            entry: "bin/game"
        )
        let app = InstalledApp(directory: appDir, manifest: manifest, installedAt: Date(), originRecord: .legacy)

        let baseEnv: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "GIZLET_PREFIX": "/stale",
            "GIZLET_MIRROR": "https://example.invalid",
            "GIZLET_VIRTUAL_INPUT": "/stale/vpad",
            "GIZLET_BACKGROUND_MODE": "1",
            "GIZLET_ASSETS_JSON": "{}",
            "GIZLET_ASSET_OLD_PATH": "/old",
        ]

        let userPlan = try AppLaunch.prepare(
            app: app,
            profile: profile,
            library: library,
            profileStore: profileStore,
            assetStore: assetStore,
            languageTag: "zh-CN",
            baseEnvironment: baseEnv,
            includeInputConfig: true,
            extraEnvironment: ["EXTRA_KEY": "1"],
            gameHostURL: { URL(fileURLWithPath: "/unused") }
        )

        #expect(userPlan.executable == app.entry)
        #expect(userPlan.directory == app.directory)
        #expect(userPlan.arguments.isEmpty)
        #expect(userPlan.environment["GIZLET_APP_ID"] == "dev.example.launch")
        #expect(userPlan.environment["GIZLET_APP_DIR"] == app.directory.path)
        #expect(userPlan.environment["GIZLET_LANG"] == "zh-CN")
        #expect(userPlan.environment["GIZLET_SWAP_AB"] == "0")
        #expect(userPlan.environment["GIZLET_PROFILE_ID"] == profile.id)
        #expect(userPlan.environment["GIZLET_INPUT_CONFIG"] == profileStore.inputFile.path)
        #expect(userPlan.environment["EXTRA_KEY"] == "1")
        #expect(userPlan.environment["GIZLET_PREFIX"] == nil)
        #expect(userPlan.environment["GIZLET_MIRROR"] == nil)
        #expect(userPlan.environment["GIZLET_VIRTUAL_INPUT"] == nil)
        #expect(userPlan.environment["GIZLET_BACKGROUND_MODE"] == nil)
        #expect(userPlan.environment["GIZLET_ASSETS_JSON"] == nil)
        #expect(userPlan.environment["GIZLET_ASSET_OLD_PATH"] == nil)

        // Bridge mode omits user input config and injects virtual input + background mode.
        let bridgePlan = try AppLaunch.prepare(
            app: app,
            profile: profile,
            library: library,
            profileStore: profileStore,
            assetStore: assetStore,
            languageTag: "en",
            baseEnvironment: baseEnv,
            includeInputConfig: false,
            extraEnvironment: [
                "GIZLET_VIRTUAL_INPUT": "/tmp/vpad.bin",
                "GIZLET_BACKGROUND_MODE": "1",
            ],
            gameHostURL: { URL(fileURLWithPath: "/unused") }
        )
        #expect(bridgePlan.environment["GIZLET_INPUT_CONFIG"] == nil)
        #expect(bridgePlan.environment["GIZLET_VIRTUAL_INPUT"] == "/tmp/vpad.bin")
        #expect(bridgePlan.environment["GIZLET_BACKGROUND_MODE"] == "1")
    }

    @Test func spawnsProcessWithRedirectedStdoutPipe() throws {
        var fds: [Int32] = [-1, -1]
        #expect(Darwin.pipe(&fds) == 0)
        let pid = try ProcessGroup.spawn(
            URL(fileURLWithPath: "/bin/echo"),
            arguments: ["-n", "GZFR-PIPE-OK"],
            environment: ["PATH": "/bin:/usr/bin"],
            directory: URL(fileURLWithPath: "/"),
            stdout: fds[1]
        )
        #expect(pid > 0)
        Darwin.close(fds[1])
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 64)
        while true {
            let n = Darwin.read(fds[0], &buf, buf.count)
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
        }
        Darwin.close(fds[0])
        #expect(String(decoding: data, as: UTF8.self) == "GZFR-PIPE-OK")
    }

    @Test func spawnResetsIgnoredTerminationSignals() throws {
        let dir = try temporaryDirectory()
        let marker = dir.appendingPathComponent("term-caught")
        let ready = dir.appendingPathComponent("ready")

        // Mimic GizletBridge ignoring SIGTERM for DispatchSource signal handling.
        let previous = signal(SIGTERM, SIG_IGN)
        defer { _ = signal(SIGTERM, previous) }

        let script = """
        trap 'echo CAUGHT > "\(marker.path)"; exit 0' TERM
        echo READY > "\(ready.path)"
        while true; do sleep 0.1; done
        """
        let pid = try ProcessGroup.spawn(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            environment: ["PATH": "/bin:/usr/bin"],
            directory: dir
        )
        defer { _ = kill(-pid, SIGKILL) }

        let readyDeadline = Date().addingTimeInterval(2.0)
        while !FileManager.default.fileExists(atPath: ready.path), Date() < readyDeadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(FileManager.default.fileExists(atPath: ready.path))

        #expect(kill(-pid, SIGTERM) == 0)

        let caughtDeadline = Date().addingTimeInterval(2.0)
        while !FileManager.default.fileExists(atPath: marker.path), Date() < caughtDeadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        let text = try? String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(text == "CAUGHT")
    }
}
