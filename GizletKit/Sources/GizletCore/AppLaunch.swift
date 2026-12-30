import Foundation

/// A fully prepared launch invocation for an installed Gizlet app: executable,
/// arguments, working directory, and Gizlet environment variables.
public struct PreparedAppLaunch: Equatable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var directory: URL
    public var environment: [String: String]

    public init(executable: URL, arguments: [String], directory: URL, environment: [String: String]) {
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
    }
}

/// Builds the canonical runtime environment, shared/save folders, and Schema 4/5
/// asset mounts for launching an installed app. Shared by both `Gizlet.app`
/// (`GizletUI`) and the standalone `GizletBridge` CLI.
public enum AppLaunch {
    /// Launcher-internal variables that must never leak into launched apps.
    static let strippedKeys: [String] = [
        "GIZLET_PREFIX",
        "GIZLET_MIRROR",
        "GIZLET_STUN_SERVERS",
        "GIZLET_PAGE",
        "GIZLET_INPUT_CONFIG",
        "GIZLET_VIRTUAL_INPUT",
        "GIZLET_BACKGROUND_MODE",
        "GIZLET_HEADLESS",
        "GIZLET_FRAME_OUT",
        "GIZLET_TIME_SCALE",
        "GIZLET_TARGET_FPS",
        "GIZLET_STEP_MODE",
        "GIZLET_MAX_FRAMES",
    ]

    /// Resolves a profile's language choice into the canonical `GIZLET_LANG` tag.
    public static func languageTag(
        for language: ProfileSettings.Language,
        preferred: [String] = Locale.preferredLanguages
    ) -> String {
        let resolved = language == .system ? ProfileSettings.Language.preferred(in: preferred) : language
        return resolved == .system ? "en" : resolved.rawValue
    }

    /// Prepares directories, Schema 4/5 local asset mounts, environment variables,
    /// and executable/arguments for launching `app` under `profile`.
    public static func prepare(
        app: InstalledApp,
        profile: Profile,
        library: AppLibrary,
        profileStore: ProfileStore,
        assetStore: LocalAssetStore,
        languageTag: String,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        includeInputConfig: Bool = true,
        extraEnvironment: [String: String] = [:],
        gameHostURL: () throws -> URL
    ) throws -> PreparedAppLaunch {
        let shared = try library.root.prepareSharedDirectory(for: app.id)
        let saves = profileStore.saveDirectory(for: app.id)
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)

        var environment = baseEnvironment
        for key in Array(environment.keys) where key == "GIZLET_ASSETS_JSON" || key.hasPrefix("GIZLET_ASSET_") {
            environment.removeValue(forKey: key)
        }
        for key in strippedKeys {
            environment.removeValue(forKey: key)
        }

        environment["GIZLET_APP_ID"] = app.id
        environment["GIZLET_APP_DIR"] = app.directory.path
        environment["GIZLET_SHARED_DIR"] = shared.path
        environment["GIZLET_SAVE_DIR"] = saves.path
        environment["GIZLET_LANG"] = languageTag
        environment["GIZLET_SWAP_AB"] = "0"
        environment["GIZLET_PROFILE_ID"] = profile.id

        if includeInputConfig, let path = profileStore.inputConfigPath {
            environment["GIZLET_INPUT_CONFIG"] = path
        }

        if !app.manifest.splitAssets.isEmpty {
            let hostedInstalled = Set(library.installedHostedAssets(of: app.id))
            let assetPlan = try AssetMounter.prepareLaunch(
                app: app,
                store: assetStore,
                installedHostedAssets: hostedInstalled,
                language: languageTag
            )
            for (key, value) in assetPlan.environment {
                environment[key] = value
            }
        }

        for (key, value) in extraEnvironment {
            environment[key] = value
        }

        if app.usesGameHost {
            let host = try gameHostURL()
            return PreparedAppLaunch(
                executable: host,
                arguments: [app.entry.path],
                directory: host.deletingLastPathComponent(),
                environment: environment
            )
        }

        return PreparedAppLaunch(
            executable: app.entry,
            arguments: [],
            directory: app.directory,
            environment: environment
        )
    }
}
