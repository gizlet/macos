import Darwin
import Foundation

/// The launcher's data folder, laid out as on a Gizlet OS card: `device/` holds
/// what every profile shares and `profiles/` one folder per local profile.
///
/// | Path | Holds |
/// | --- | --- |
/// | `device/packages/apps/<id>/` | An installed app, shared by every profile |
/// | `device/shared/<id>/` | An app's writable content shared by every profile |
/// | `device/settings/` | Device-wide settings and site selection cache |
/// | `device/store/` | Store origins, downloads and the art cache |
/// | `device/current-profile` | The ID of the profile in use |
/// | `device/launcher/` | The Launcher's own update downloads |
/// | `profiles/<id>/` | One profile: `profile.ini`, `launcher/` and `apps/<app-id>/` |
public struct DataRoot: Sendable, Equatable {
    public let url: URL

    public init(url: URL) {
        self.url = url.standardizedFileURL
    }

    /// `GIZLET_PREFIX` when set, else `~/Library/Application Support/Gizlet`.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> DataRoot {
        if let prefix = environment["GIZLET_PREFIX"], !prefix.isEmpty {
            return DataRoot(url: URL(fileURLWithPath: prefix, isDirectory: true))
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return DataRoot(url: support.appendingPathComponent("Gizlet", isDirectory: true))
    }

    public var device: URL { url.appendingPathComponent("device", isDirectory: true) }
    public var settings: URL { device.appendingPathComponent("settings", isDirectory: true) }
    public var apps: URL { device.appendingPathComponent("packages/apps", isDirectory: true) }
    public var services: URL { device.appendingPathComponent("packages/services", isDirectory: true) }
    public var store: URL { device.appendingPathComponent("store", isDirectory: true) }
    public var userAssets: URL { device.appendingPathComponent("user-assets", isDirectory: true) }
    public var appCaches: URL { device.appendingPathComponent("cache/apps", isDirectory: true) }
    public var launcher: URL { device.appendingPathComponent("launcher", isDirectory: true) }
    public var profiles: URL { url.appendingPathComponent("profiles", isDirectory: true) }
    public var currentProfileFile: URL { device.appendingPathComponent("current-profile") }

    public var assetIndexFile: URL { store.appendingPathComponent("asset-index.json") }
    public var assetBindingsFile: URL { store.appendingPathComponent("asset-bindings.json") }
    public var assetRootsFile: URL { store.appendingPathComponent("asset-roots.json") }
    public var assetRulesFile: URL { store.appendingPathComponent("asset-rules.json") }
    public var platformsFile: URL { store.appendingPathComponent("platforms.json") }

    public func romCacheDirectory(for appID: String) -> URL {
        appCaches.appendingPathComponent(appID, isDirectory: true).appendingPathComponent("rom-cache", isDirectory: true)
    }

    public func userAssetDirectory(for appID: String, slot: String) -> URL {
        userAssets.appendingPathComponent(appID, isDirectory: true).appendingPathComponent(slot, isDirectory: true)
    }

    /// Creates `GIZLET_SHARED_DIR` under the configured prefix. Open each directory
    /// without following links before creating its child, including on a relaunch.
    public func prepareSharedDirectory(for appID: String) throws -> URL {
        guard isValidAppID(appID) else { throw PackageError.invalid("Invalid app ID") }
        try FileManager.default.ensureDirectory(url)
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        var parent = open(url.path, flags)
        guard parent >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(parent) }
        var directory = url
        for component in ["device", "shared", appID] {
            guard mkdirat(parent, component, 0o700) == 0 || errno == EEXIST else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let child = openat(parent, component, flags | O_NOFOLLOW)
            guard child >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            close(parent)
            parent = child
            directory.appendPathComponent(component, isDirectory: true)
        }
        return directory
    }
}

extension FileManager {
    func ensureDirectory(_ url: URL) throws {
        try createDirectory(at: url, withIntermediateDirectories: true)
    }
}

/// Writes `data` beside `url` and renames it into place, so readers see the old or the new file.
func writeAtomically(_ data: Data, to url: URL) throws {
    try FileManager.default.ensureDirectory(url.deletingLastPathComponent())
    try data.write(to: url, options: .atomic)
}
