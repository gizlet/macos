import Foundation

public enum PackageKind: String, Codable, Sendable {
    case app
    case service
    case runtime
}

/// One shared asset pack declared in a Schema 4 `manifest.json` (and stored in origins).
public struct ManifestAsset: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var mount: String
    public var size: UInt64
    public var sha256: String

    public init(name: String, mount: String = "", size: UInt64, sha256: String) {
        self.name = name
        self.mount = mount
        self.size = size
        self.sha256 = sha256
    }

    enum CodingKeys: String, CodingKey {
        case name, mount, size, sha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        mount = try c.decodeIfPresent(String.self, forKey: .mount) ?? ""
        size = try c.decode(UInt64.self, forKey: .size)
        sha256 = try c.decode(String.self, forKey: .sha256)
    }
}

/// Root `asset.json` inside a `.gzla` asset pack (Schema 1).
/// Strictly forbids `version`, `target`, `tier` and unknown keys; `mount` is optional and defaults to `""`.
public struct AssetMetadata: Codable, Equatable, Sendable {
    public var schema: Int
    public var id: String
    public var name: String
    public var mount: String

    public init(schema: Int = 1, id: String, name: String, mount: String = "") {
        self.schema = schema
        self.id = id
        self.name = name
        self.mount = mount
    }

    private static let allowedKeys: Set<String> = ["schema", "id", "name", "mount"]
    private static let forbiddenKeys: Set<String> = ["version", "target", "tier"]

    public static func parse(_ data: Data) throws -> AssetMetadata {
        guard let first = data.first(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }), first == UInt8(ascii: "{") else {
            throw PackageError.invalid("asset.json must be a JSON object")
        }
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw PackageError.invalid("asset.json cannot be read: \(error.localizedDescription)")
        }
        guard let object = raw as? [String: Any] else {
            throw PackageError.invalid("asset.json must be a JSON object")
        }
        for key in object.keys.sorted() {
            if forbiddenKeys.contains(key) {
                throw PackageError.invalid("asset.json must not contain \(key)")
            }
            if !allowedKeys.contains(key) {
                throw PackageError.invalid("asset.json has unexpected field \(key)")
            }
        }
        guard let schemaNum = object["schema"] as? NSNumber, CFGetTypeID(schemaNum) != CFBooleanGetTypeID(),
              schemaNum.doubleValue == Double(schemaNum.intValue) else {
            throw PackageError.invalid("asset.json must declare integer schema 1")
        }
        let schema = schemaNum.intValue
        guard schema == 1 else {
            throw PackageError.invalid("unsupported asset.json schema \(schema)")
        }
        guard let id = object["id"] as? String else {
            throw PackageError.invalid("asset.json is missing id")
        }
        guard isValidAppID(id) else {
            throw PackageError.invalid("asset.json id \(id) is not a valid app ID")
        }
        guard let name = object["name"] as? String else {
            throw PackageError.invalid("asset.json is missing name")
        }
        guard isValidAssetName(name) else {
            throw PackageError.invalid("asset.json name \(name) is invalid")
        }
        let mount: String
        if let rawMount = object["mount"], !(rawMount is NSNull) {
            guard let stringMount = rawMount as? String else {
                throw PackageError.invalid("asset.json mount must be a string")
            }
            mount = stringMount
        } else {
            mount = ""
        }
        if let problem = assetMountProblem(mount) {
            throw PackageError.invalid("asset.json mount \(mount) \(problem)")
        }
        return AssetMetadata(schema: schema, id: id, name: name, mount: mount)
    }
}

/// A package's `manifest.json`, as the build generates it from `gizlet.toml`.
/// See https://github.com/gizlet/gizlet/blob/main/docs/gizlet-toml.md#manifestjson
public struct Manifest: Codable, Equatable, Sendable {
    public static let maxAssets = 8
    public static let maxAssetPackBytes: UInt64 = 1 << 30
    public static let maxSplitUnpackedBytes: UInt64 = 4 << 30
    public static let maxCombinedEntries = 20_000

    public var schema: Int?
    public var declaredKind: String?
    public var id: String
    public var name: String
    public var names: [String: String]?
    public var version: String
    public var description: String?
    public var descriptions: [String: String]?
    public var color: String?
    public var runtime: Int?
    public var target: String
    public var tier: String
    public var entry: String?
    public var icon: String?
    /// The kernel capabilities a service asks for (`CAP_NET_ADMIN`,
    /// `CAP_NET_BIND_SERVICE`, `CAP_NET_RAW`), which a handheld that runs
    /// services without root gives it; the handheld refuses any other.
    public var capabilities: [String]?
    public var rootfs: String?
    public var runner: String?
    public var runtimes: [String]?
    public var args: [String]?
    public var payload: String?
    public var mountNames: [String]?
    public var platform: String?
    public var assets: [ManifestAsset]?

    enum CodingKeys: String, CodingKey {
        case schema, id, name, names, version, description, descriptions, color, runtime, target, tier, entry, icon, capabilities
        case rootfs, runner, runtimes, args, payload, platform, assets
        case declaredKind = "kind"
        case mountNames = "mount_names"
    }

    public var kind: PackageKind { PackageKind(rawValue: declaredKind ?? "") ?? .app }
    public var effectiveSchema: Int { schema ?? 1 }
    public var splitAssets: [ManifestAsset] { assets ?? [] }
    public var isSplit: Bool { !splitAssets.isEmpty }

    public var nonEmptyEntry: String? {
        guard let trimmed = entry?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return entry
    }

    /// Runtime dependencies in declared order (runner first, then runtimes), deduplicated.
    public var runtimeDependencies: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in ([runner].compactMap { $0 } + (runtimes ?? [])) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// Reads and checks a manifest: the schema and kind rules, a supported
    /// runtime, a reverse-DNS ID, the tier, a target triple and canonical paths.
    public static func parse(_ data: Data) throws -> Manifest {
        guard let first = data.first(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }), first == UInt8(ascii: "{") else {
            throw PackageError.invalid("manifest.json must be a JSON object")
        }
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: data)
        } catch {
            throw PackageError.invalid("manifest.json cannot be read: \(error.localizedDescription)")
        }
        try manifest.validate()
        return manifest
    }

    public func validate() throws {
        let effectiveSchema = schema ?? 1
        switch (effectiveSchema, declaredKind) {
        case (1, nil), (1, "app"?),
             (2, "app"?), (2, "service"?),
             (3, "app"?), (3, "service"?), (3, "runtime"?),
             (4, "app"?), (4, "service"?):
            break
        case (1, let kind?):
            throw PackageError.invalid("manifest schema 1 is always an app, but it has kind \(kind)")
        case (2, nil):
            throw PackageError.invalid("manifest schema 2 must name its kind (app or service)")
        case (3, nil):
            throw PackageError.invalid("manifest schema 3 must name its kind (app, service or runtime)")
        case (4, nil):
            throw PackageError.invalid("manifest schema 4 must name its kind (app or service)")
        case (2, "runtime"?):
            throw PackageError.invalid("kind runtime requires manifest schema 3")
        case (4, "runtime"?):
            throw PackageError.invalid("kind runtime cannot use manifest schema 4")
        case (2, let kind?), (3, let kind?), (4, let kind?):
            throw PackageError.invalid("unsupported package kind \(kind)")
        case (let schema, _):
            throw PackageError.invalid("unsupported manifest schema \(schema)")
        }
        if effectiveSchema < 4 {
            if assets != nil {
                throw PackageError.invalid("assets requires manifest schema 4")
            }
        } else {
            guard let assets, !assets.isEmpty else {
                throw PackageError.invalid("manifest schema 4 must declare at least one asset")
            }
            guard assets.count <= Self.maxAssets else {
                throw PackageError.invalid("manifest declares more than \(Self.maxAssets) assets")
            }
            var seenNames = Set<String>()
            for asset in assets {
                guard isValidAssetName(asset.name) else {
                    throw PackageError.invalid("asset name \(asset.name) is invalid")
                }
                guard seenNames.insert(asset.name).inserted else {
                    throw PackageError.invalid("duplicate asset name \(asset.name)")
                }
                if let problem = assetMountProblem(asset.mount) {
                    throw PackageError.invalid("asset \(asset.name) mount \(asset.mount) \(problem)")
                }
                guard asset.size > 0 && asset.size <= Self.maxAssetPackBytes else {
                    throw PackageError.invalid("asset \(asset.name) size is out of range")
                }
                guard isSHA256Hex(asset.sha256) else {
                    throw PackageError.invalid("asset \(asset.name) has an invalid sha256")
                }
            }
        }
        if let runtime, runtime != 1 {
            throw PackageError.invalid("unsupported Gizlet runtime \(runtime)")
        }
        for (field, value) in [("name", name), ("version", version)] where value.trimmingCharacters(in: .whitespaces).isEmpty {
            throw PackageError.invalid("manifest has no \(field)")
        }
        if let runner, let problem = runtimeSpecProblem(runner) {
            throw PackageError.invalid("runner \(runner) \(problem)")
        }
        let hasRunner = !(runner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if kind == .runtime {
            guard let rootfs, !rootfs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PackageError.invalid("\(id) is a runtime and must declare rootfs")
            }
            if let entry, !entry.isEmpty {
                if entry.trimmingCharacters(in: .whitespaces).isEmpty {
                    throw PackageError.invalid("manifest has no entry")
                }
                if let problem = relativePathProblem(entry) {
                    throw PackageError.invalid("entry \(entry) \(problem)")
                }
            }
        } else if kind == .app && effectiveSchema >= 3 && hasRunner {
            if let entry, !entry.isEmpty {
                if entry.trimmingCharacters(in: .whitespaces).isEmpty {
                    throw PackageError.invalid("manifest has no entry")
                }
                if let problem = relativePathProblem(entry) {
                    throw PackageError.invalid("entry \(entry) \(problem)")
                }
            }
        } else {
            guard let entry, !entry.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw PackageError.invalid("manifest has no entry")
            }
            if let problem = relativePathProblem(entry) {
                throw PackageError.invalid("entry \(entry) \(problem)")
            }
        }
        if let icon, let problem = relativePathProblem(icon) {
            throw PackageError.invalid("icon \(icon) \(problem)")
        }
        if let rootfs {
            if kind == .service {
                throw PackageError.invalid("\(id) is a service, which cannot have rootfs")
            }
            if let problem = relativePathProblem(rootfs) {
                throw PackageError.invalid("rootfs \(rootfs) \(problem)")
            }
        }
        if let payload {
            if kind != .app {
                throw PackageError.invalid("\(id) cannot declare payload")
            }
            if let problem = singleFilenameProblem(payload) {
                throw PackageError.invalid("payload \(payload) \(problem)")
            }
        }
        for dep in runtimes ?? [] {
            if let problem = runtimeSpecProblem(dep) {
                throw PackageError.invalid("runtime dependency \(dep) \(problem)")
            }
        }
        for mount in mountNames ?? [] {
            if let problem = singleFilenameProblem(mount) {
                throw PackageError.invalid("mount name \(mount) \(problem)")
            }
        }
        guard isValidAppID(id) else {
            throw PackageError.invalid("id \(id) must be reverse-DNS: lowercase letters, digits, '-' and '_' in dot-separated parts")
        }
        guard tier == "lite" || tier == "full" else {
            throw PackageError.invalid("tier \(tier) must be lite or full")
        }
        guard target.split(separator: "-").count >= 3 else {
            throw PackageError.invalid("target \(target) is not a target triple")
        }
    }

    /// The name in `language` (`zh-CN`, `en`), matching its primary subtag too.
    public func name(for language: String) -> String {
        localized(names ?? [:], language) ?? name
    }

    public func description(for language: String) -> String? {
        localized(descriptions ?? [:], language) ?? description
    }
}

/// The value for `language`, preferring the same Chinese script over a primary-subtag fallback.
public func localized(_ values: [String: String], _ language: String) -> String? {
    if let value = values[language] { return value }
    func primarySubtag(_ tag: String) -> Substring? {
        tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first
    }
    let primary = primarySubtag(language)
    let matches = values.sorted(by: { $0.key < $1.key }).filter { primarySubtag($0.key) == primary }
    if primary == "zh" {
        let script = ProfileSettings.Language.preferred(in: [language])
        if let match = matches.first(where: { ProfileSettings.Language.preferred(in: [$0.key]) == script }) {
            return match.value
        }
    }
    return matches.first?.value
}

public enum PackageError: Error, Equatable, LocalizedError {
    case invalid(String)
    case unsupported(String)
    case running(String)
    case notInstalled(String)
    case assetReuseInvalid(name: String, reason: String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let message): "Not a valid package: \(message)"
        case .unsupported(let message): message
        case .running(let id): "\(id) is running; quit it first"
        case .notInstalled(let id): "\(id) is not installed"
        case .assetReuseInvalid(let name, let reason): "Cannot reuse installed asset \(name): \(reason)"
        case .io(let message): message
        }
    }
}
