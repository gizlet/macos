import Foundation

public enum PackageKind: String, Codable, Sendable {
    case app
    case service
    case runtime
}

/// Resource shape of an `[[assets]]` slot (`"dir"` default or `"file"` for single-file ROMs / `.zip`).
public enum AssetKind: String, Codable, Equatable, Hashable, Sendable {
    case dir
    case file
}

/// A JSON string or array of strings (`DetectCheck.equals` accepts both forms).
public enum DetectLiteralSet: Codable, Equatable, Hashable, Sendable {
    case single(String)
    case multiple([String])

    public var values: [String] {
        switch self {
        case .single(let s): [s]
        case .multiple(let list): list
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let single = try? container.decode(String.self) {
            self = .single(single)
        } else {
            self = .multiple(try container.decode([String].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .single(let s): try container.encode(s)
        case .multiple(let list): try container.encode(list)
        }
    }
}

/// One O(1) read-only verification check inside `[[assets.detect]].checks`.
public struct DetectCheck: Codable, Equatable, Hashable, Sendable {
    public static let defaultHeadBytes = 4096
    public static let maxHeadBytes = 65_536
    public static let maxOffset: UInt64 = 1 << 20
    public static let maxLiteralBytes = 64
    public static let maxEqualsItems = 16
    public static let maxZipEntries = 8
    public static let maxHeadSHA256 = 16

    /// Required in `dir` mode (must appear in rule's `files`); forbidden in `file` mode.
    public var file: String?
    public var minBytes: UInt64?
    public var maxBytes: UInt64?
    public var offset: UInt64?
    public var equals: DetectLiteralSet?
    public var contains: String?
    public var headBytes: Int?
    public var zipEntries: [String]?
    public var headSHA256: [String]?

    public init(file: String? = nil, minBytes: UInt64? = nil, maxBytes: UInt64? = nil,
                offset: UInt64? = nil, equals: DetectLiteralSet? = nil, contains: String? = nil,
                headBytes: Int? = nil, zipEntries: [String]? = nil, headSHA256: [String]? = nil) {
        self.file = file
        self.minBytes = minBytes
        self.maxBytes = maxBytes
        self.offset = offset
        self.equals = equals
        self.contains = contains
        self.headBytes = headBytes
        self.zipEntries = zipEntries
        self.headSHA256 = headSHA256
    }

    enum CodingKeys: String, CodingKey {
        case file, offset, equals, contains
        case minBytes = "min_bytes"
        case maxBytes = "max_bytes"
        case headBytes = "head_bytes"
        case zipEntries = "zip_entries"
        case headSHA256 = "head_sha256"
    }

    public var effectiveHeadBytes: Int {
        min(Self.maxHeadBytes, max(1, headBytes ?? Self.defaultHeadBytes))
    }

    public func validate(kind: AssetKind, ruleFiles: [String], context: String) throws {
        if kind == .file {
            if file != nil {
                throw PackageError.invalid("\(context).file is only allowed when kind = \"dir\"")
            }
        } else {
            guard let file, isValidDetectPath(file) else {
                throw PackageError.invalid("\(context).file must be a canonical relative path listed in files")
            }
            guard ruleFiles.contains(file) else {
                throw PackageError.invalid("\(context).file \(file) must appear in the rule's files list")
            }
        }

        var hasCondition = false
        if let minBytes, let maxBytes, minBytes > maxBytes {
            throw PackageError.invalid("\(context).min_bytes exceeds max_bytes")
        }
        if minBytes != nil || maxBytes != nil { hasCondition = true }

        if offset != nil || equals != nil {
            guard let offset, let equals else {
                throw PackageError.invalid("\(context): offset and equals must be specified together")
            }
            guard offset <= Self.maxOffset else {
                throw PackageError.invalid("\(context).offset exceeds \(Self.maxOffset)")
            }
            let vals = equals.values
            guard !vals.isEmpty, vals.count <= Self.maxEqualsItems else {
                throw PackageError.invalid("\(context).equals must have 1..\(Self.maxEqualsItems) values")
            }
            for item in vals {
                guard !item.isEmpty, item.utf8.count <= Self.maxLiteralBytes else {
                    throw PackageError.invalid("\(context).equals item must be 1..\(Self.maxLiteralBytes) UTF-8 bytes")
                }
            }
            hasCondition = true
        }

        if let contains {
            guard !contains.isEmpty, contains.utf8.count <= Self.maxLiteralBytes else {
                throw PackageError.invalid("\(context).contains must be 1..\(Self.maxLiteralBytes) UTF-8 bytes")
            }
            if let headBytes {
                guard headBytes >= 1, headBytes <= Self.maxHeadBytes else {
                    throw PackageError.invalid("\(context).head_bytes must be between 1 and \(Self.maxHeadBytes)")
                }
            }
            hasCondition = true
        } else if headBytes != nil {
            throw PackageError.invalid("\(context).head_bytes requires contains")
        }

        if let zipEntries {
            guard !zipEntries.isEmpty, zipEntries.count <= Self.maxZipEntries else {
                throw PackageError.invalid("\(context).zip_entries must have 1..\(Self.maxZipEntries) entries")
            }
            for entry in zipEntries where !isValidDetectPath(entry) {
                throw PackageError.invalid("\(context).zip_entries has invalid path \(entry)")
            }
            hasCondition = true
        }

        if let headSHA256 {
            guard !headSHA256.isEmpty, headSHA256.count <= Self.maxHeadSHA256 else {
                throw PackageError.invalid("\(context).head_sha256 must have 1..\(Self.maxHeadSHA256) hashes")
            }
            for digest in headSHA256 where !isSHA256Hex(digest) {
                throw PackageError.invalid("\(context).head_sha256 has invalid hash \(digest)")
            }
            hasCondition = true
        }

        guard hasCondition else {
            throw PackageError.invalid("\(context) must specify at least one condition")
        }
    }
}

/// One declarative local detection rule (`[[assets.detect]]`).
public struct DetectRule: Codable, Equatable, Hashable, Sendable {
    public static let maxRules = 4
    public static let maxDirs = 8
    public static let maxFiles = 16
    public static let maxExclude = 8
    public static let maxExtensions = 8
    public static let maxSHA256 = 16
    public static let maxChecks = 4

    public var steamAppID: UInt64?
    public var dirs: [String]?
    public var files: [String]?
    public var exclude: [String]?
    public var root: String?
    public var extensions: [String]?
    public var sha256: [String]?
    public var checks: [DetectCheck]?

    public init(steamAppID: UInt64? = nil, dirs: [String]? = nil, files: [String]? = nil,
                exclude: [String]? = nil, root: String? = nil, extensions: [String]? = nil,
                sha256: [String]? = nil, checks: [DetectCheck]? = nil) {
        self.steamAppID = steamAppID
        self.dirs = dirs
        self.files = files
        self.exclude = exclude
        self.root = root
        self.extensions = extensions
        self.sha256 = sha256
        self.checks = checks
    }

    enum CodingKeys: String, CodingKey {
        case dirs, files, exclude, root, extensions, sha256, checks
        case steamAppID = "steam_app_id"
    }

    public func validate(kind: AssetKind, generic: Bool = false, context: String) throws {
        switch kind {
        case .dir:
            if extensions != nil { throw PackageError.invalid("\(context).extensions is only allowed when kind = \"file\"") }
            if sha256 != nil { throw PackageError.invalid("\(context).sha256 is only allowed when kind = \"file\"") }
            if let steamAppID, steamAppID == 0 {
                throw PackageError.invalid("\(context).steam_app_id must be a positive integer")
            }
            if let dirs {
                guard dirs.count <= Self.maxDirs else { throw PackageError.invalid("\(context).dirs exceeds \(Self.maxDirs)") }
                for dir in dirs where !isValidDetectDirName(dir) {
                    throw PackageError.invalid("\(context).dirs has invalid name \(dir)")
                }
            }
            guard let files, !files.isEmpty, files.count <= Self.maxFiles else {
                throw PackageError.invalid("\(context).files must have 1..\(Self.maxFiles) paths")
            }
            for file in files where !isValidDetectPath(file) {
                throw PackageError.invalid("\(context).files has invalid path \(file)")
            }
            if let exclude {
                guard exclude.count <= Self.maxExclude else { throw PackageError.invalid("\(context).exclude exceeds \(Self.maxExclude)") }
                for path in exclude where !isValidDetectPath(path) {
                    throw PackageError.invalid("\(context).exclude has invalid path \(path)")
                }
            }
            if let root, !root.isEmpty, !isValidDetectPath(root) {
                throw PackageError.invalid("\(context).root \(root) is invalid")
            }
            if let checks {
                guard checks.count <= Self.maxChecks else { throw PackageError.invalid("\(context).checks exceeds \(Self.maxChecks)") }
                for (index, check) in checks.enumerated() {
                    try check.validate(kind: .dir, ruleFiles: files, context: "\(context).checks[\(index)]")
                }
            }
        case .file:
            if steamAppID != nil { throw PackageError.invalid("\(context).steam_app_id is only allowed when kind = \"dir\"") }
            if files != nil { throw PackageError.invalid("\(context).files is only allowed when kind = \"dir\"") }
            if let root, !root.isEmpty { throw PackageError.invalid("\(context).root is only allowed when kind = \"dir\"") }
            if generic {
                if sha256 != nil { throw PackageError.invalid("\(context).sha256 is not allowed when generic = true") }
                if let dirs {
                    guard dirs.count <= Self.maxDirs else { throw PackageError.invalid("\(context).dirs exceeds \(Self.maxDirs)") }
                    for dir in dirs where !isValidDetectDirName(dir) {
                        throw PackageError.invalid("\(context).dirs has invalid name \(dir)")
                    }
                }
                if let exclude {
                    guard exclude.count <= Self.maxExclude else { throw PackageError.invalid("\(context).exclude exceeds \(Self.maxExclude)") }
                    for path in exclude where !isValidDetectPath(path) {
                        throw PackageError.invalid("\(context).exclude has invalid path \(path)")
                    }
                }
            } else {
                if dirs != nil { throw PackageError.invalid("\(context).dirs is only allowed when kind = \"dir\"") }
                if exclude != nil { throw PackageError.invalid("\(context).exclude is only allowed when kind = \"dir\"") }
                if let sha256 {
                    guard !sha256.isEmpty, sha256.count <= Self.maxSHA256 else {
                        throw PackageError.invalid("\(context).sha256 must have 1..\(Self.maxSHA256) hashes")
                    }
                    for digest in sha256 where !isSHA256Hex(digest) {
                        throw PackageError.invalid("\(context).sha256 has invalid hash \(digest)")
                    }
                }
            }
            guard let extensions, !extensions.isEmpty, extensions.count <= Self.maxExtensions else {
                throw PackageError.invalid("\(context).extensions must have 1..\(Self.maxExtensions) extensions")
            }
            for ext in extensions where !isValidDetectExtension(ext) {
                throw PackageError.invalid("\(context).extensions has invalid extension \(ext)")
            }
            if let checks {
                guard checks.count <= Self.maxChecks else { throw PackageError.invalid("\(context).checks exceeds \(Self.maxChecks)") }
                for (index, check) in checks.enumerated() {
                    try check.validate(kind: .file, ruleFiles: [], context: "\(context).checks[\(index)]")
                }
            }
        }
    }
}

/// One asset slot declared in a Schema 4 or Schema 5 `manifest.json` (and stored in origins for hosted packs).
public struct ManifestAsset: Codable, Equatable, Hashable, Sendable {
    public static let maxTitleLength = 80

    public var name: String
    public var mount: String
    public var kind: AssetKind
    public var download: Bool
    public var required: Bool
    public var generic: Bool
    public var title: String?
    public var titles: [String: String]?
    public var detect: [DetectRule]?
    public var size: UInt64?
    public var sha256: String?

    public init(name: String, mount: String = "", kind: AssetKind = .dir, download: Bool = true, required: Bool = true,
                generic: Bool = false, title: String? = nil, titles: [String: String]? = nil, detect: [DetectRule]? = nil,
                size: UInt64? = nil, sha256: String? = nil) {
        self.name = name
        self.mount = mount
        self.kind = kind
        self.download = download
        self.required = required
        self.generic = generic
        self.title = title
        self.titles = titles?.isEmpty == true ? nil : titles
        self.detect = detect?.isEmpty == true ? nil : detect
        self.size = size
        self.sha256 = sha256
    }

    enum CodingKeys: String, CodingKey {
        case name, mount, kind, download, required, generic, title, titles, detect, size, sha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        mount = try c.decodeIfPresent(String.self, forKey: .mount) ?? ""
        kind = try c.decodeIfPresent(AssetKind.self, forKey: .kind) ?? .dir
        download = try c.decodeIfPresent(Bool.self, forKey: .download) ?? true
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? true
        generic = try c.decodeIfPresent(Bool.self, forKey: .generic) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title)
        let decodedTitles = try c.decodeIfPresent([String: String].self, forKey: .titles)
        titles = decodedTitles?.isEmpty == true ? nil : decodedTitles
        let decodedDetect = try c.decodeIfPresent([DetectRule].self, forKey: .detect)
        detect = decodedDetect?.isEmpty == true ? nil : decodedDetect
        size = try c.decodeIfPresent(UInt64.self, forKey: .size)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        if !usesSchema5 {
            try c.encode(mount, forKey: .mount)
            if let size { try c.encode(size, forKey: .size) }
            if let sha256 { try c.encode(sha256, forKey: .sha256) }
            return
        }
        if let title, !title.isEmpty { try c.encode(title, forKey: .title) }
        if let titles, !titles.isEmpty { try c.encode(titles, forKey: .titles) }
        try c.encode(kind, forKey: .kind)
        try c.encode(mount, forKey: .mount)
        try c.encode(download, forKey: .download)
        try c.encode(required, forKey: .required)
        if generic { try c.encode(true, forKey: .generic) }
        if let detect, !detect.isEmpty { try c.encode(detect, forKey: .detect) }
        if download {
            if let size { try c.encode(size, forKey: .size) }
            if let sha256 { try c.encode(sha256, forKey: .sha256) }
        }
    }

    /// Whether this slot uses any Schema 5 feature beyond Schema 4 defaults.
    public var usesSchema5: Bool {
        kind != .dir || !download || !required || generic || (title != nil && !title!.isEmpty)
            || !(titles?.isEmpty ?? true) || !(detect?.isEmpty ?? true)
    }

    /// Whether this slot can be locally mounted (`download = false` or declares `detect`).
    public var isLocalMountable: Bool {
        !download || !(detect?.isEmpty ?? true)
    }

    /// Localized title for UI, falling back to `title` and then `name`.
    public func displayTitle(for language: String) -> String {
        if let local = localized(titles ?? [:], language), !local.isEmpty { return local }
        if let title, !title.isEmpty { return title }
        return name
    }

    /// Whether `other` refers to the exact same hosted `.gzla` pack (`name`, `mount`, `size`, `sha256`).
    public func matchesHostedPack(_ other: ManifestAsset) -> Bool {
        download && other.download && name == other.name && mount == other.mount
            && size != nil && size == other.size && sha256 != nil && sha256 == other.sha256
    }

    /// Compact hosted origin representation (`name`, `mount`, `size`, `sha256`) for `origins.json` / xattr.
    public var hostedOriginRecord: ManifestAsset? {
        guard download, let size, let sha256 else { return nil }
        return ManifestAsset(name: name, mount: mount, size: size, sha256: sha256)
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
    /// Gizlet OS app permissions declared in `gizlet.toml` (`apps.read`,
    /// `apps.launch`, `assets.scan`, `store.install`, etc.). Unknown future
    /// permission IDs are preserved so older Launchers do not reject newer packages.
    public var permissions: [String]?
    public var rootfs: String?
    public var runner: String?
    public var runtimes: [String]?
    public var args: [String]?
    public var payload: String?
    public var mountNames: [String]?
    public var platform: String?
    public var assets: [ManifestAsset]?

    enum CodingKeys: String, CodingKey {
        case schema, id, name, names, version, description, descriptions, color, runtime, target, tier, entry, icon, capabilities, permissions
        case rootfs, runner, runtimes, args, payload, platform, assets
        case declaredKind = "kind"
        case mountNames = "mount_names"
    }

    public var kind: PackageKind { PackageKind(rawValue: declaredKind ?? "") ?? .app }
    /// Declared app permissions, trimmed and deduplicated in declared order.
    public var declaredPermissions: [String] { normalizeStoreIdentifiers(permissions ?? [], lowercased: false) }
    public var effectiveSchema: Int { schema ?? 1 }
    public var splitAssets: [ManifestAsset] { assets ?? [] }
    public var isSplit: Bool { !splitAssets.isEmpty }
    public var hostedAssets: [ManifestAsset] { splitAssets.filter(\.download) }
    public var requiredHostedAssets: [ManifestAsset] { splitAssets.filter { $0.download && $0.required } }
    public var optionalHostedAssets: [ManifestAsset] { splitAssets.filter { $0.download && !$0.required } }
    public var localOnlyAssets: [ManifestAsset] { splitAssets.filter { !$0.download } }

    /// Whether `entry` resolves to a `download = false` slot's `mount` (exact match for `kind = "file"`,
    /// or inside `mount` for `kind = "dir"`). Used when `runner` is set and `payload` is nil.
    public func entryInLocalAsset(_ entry: String) -> Bool {
        let foldedEntry = foldPackagePath(entry)
        for asset in splitAssets where !asset.download {
            switch asset.kind {
            case .file:
                if !asset.mount.isEmpty && foldedEntry == foldPackagePath(asset.mount) { return true }
            case .dir:
                if asset.mount.isEmpty || foldedEntry.hasPrefix(foldPackagePath(asset.mount) + "/") { return true }
            }
        }
        return false
    }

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
             (4, "app"?), (4, "service"?),
             (5, "app"?), (5, "service"?):
            break
        case (1, let kind?):
            throw PackageError.invalid("manifest schema 1 is always an app, but it has kind \(kind)")
        case (2, nil):
            throw PackageError.invalid("manifest schema 2 must name its kind (app or service)")
        case (3, nil):
            throw PackageError.invalid("manifest schema 3 must name its kind (app, service or runtime)")
        case (4, nil):
            throw PackageError.invalid("manifest schema 4 must name its kind (app or service)")
        case (5, nil):
            throw PackageError.invalid("manifest schema 5 must name its kind (app or service)")
        case (2, "runtime"?):
            throw PackageError.invalid("kind runtime requires manifest schema 3")
        case (4, "runtime"?), (5, "runtime"?):
            throw PackageError.invalid("kind runtime cannot use manifest schema \(effectiveSchema)")
        case (2, let kind?), (3, let kind?), (4, let kind?), (5, let kind?):
            throw PackageError.invalid("unsupported package kind \(kind)")
        case (let schema, _):
            throw PackageError.invalid("unsupported manifest schema \(schema)")
        }
        if effectiveSchema < 4 {
            if assets != nil {
                throw PackageError.invalid("assets requires manifest schema 4 or 5")
            }
        } else {
            guard let assets, !assets.isEmpty else {
                throw PackageError.invalid("manifest schema \(effectiveSchema) must declare at least one asset")
            }
            guard assets.count <= Self.maxAssets else {
                throw PackageError.invalid("manifest declares more than \(Self.maxAssets) assets")
            }
            var seenNames = Set<String>()
            var localMountable: [ManifestAsset] = []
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
                if effectiveSchema == 4 {
                    guard !asset.usesSchema5 else {
                        throw PackageError.invalid("asset \(asset.name) uses Schema 5 fields in a Schema 4 manifest")
                    }
                    guard let size = asset.size, size > 0 && size <= Self.maxAssetPackBytes else {
                        throw PackageError.invalid("asset \(asset.name) size is out of range")
                    }
                    guard let sha256 = asset.sha256, isSHA256Hex(sha256) else {
                        throw PackageError.invalid("asset \(asset.name) has an invalid sha256")
                    }
                } else {
                    if asset.kind == .file && asset.download {
                        throw PackageError.invalid("asset \(asset.name) with kind \"file\" must set download = false")
                    }
                    if asset.kind == .file && asset.mount.isEmpty {
                        throw PackageError.invalid("asset \(asset.name) with kind \"file\" requires a non-empty mount")
                    }
                    if let title = asset.title {
                        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, title.count <= ManifestAsset.maxTitleLength else {
                            throw PackageError.invalid("asset \(asset.name) title must be 1..\(ManifestAsset.maxTitleLength) characters")
                        }
                    }
                    if let titles = asset.titles {
                        for (lang, value) in titles {
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !lang.isEmpty, !trimmed.isEmpty, value.count <= ManifestAsset.maxTitleLength else {
                                throw PackageError.invalid("asset \(asset.name) titles[\(lang)] is invalid")
                            }
                        }
                    }
                    if asset.download {
                        guard let size = asset.size, size > 0 && size <= Self.maxAssetPackBytes else {
                            throw PackageError.invalid("asset \(asset.name) size is out of range")
                        }
                        guard let sha256 = asset.sha256, isSHA256Hex(sha256) else {
                            throw PackageError.invalid("asset \(asset.name) has an invalid sha256")
                        }
                    } else {
                        if asset.size != nil || asset.sha256 != nil {
                            throw PackageError.invalid("asset \(asset.name) with download = false must not declare size or sha256")
                        }
                    }
                    if asset.generic {
                        let genericCount = assets.filter(\.generic).count
                        guard genericCount == 1 else {
                            throw PackageError.invalid("at most one asset slot may set generic = true")
                        }
                        guard kind == .app else {
                            throw PackageError.invalid("asset \(asset.name) generic = true is only allowed for apps")
                        }
                        let plat = platform?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard !plat.isEmpty, plat.lowercased() != "native" else {
                            throw PackageError.invalid("asset \(asset.name) generic = true requires a non-native platform")
                        }
                        guard asset.kind == .file, !asset.download, asset.required else {
                            throw PackageError.invalid("asset \(asset.name) generic = true requires kind = \"file\", download = false, required = true")
                        }
                        guard let detect = asset.detect, !detect.isEmpty else {
                            throw PackageError.invalid("asset \(asset.name) generic = true requires at least one detect rule")
                        }
                        guard !(runner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) else {
                            throw PackageError.invalid("asset \(asset.name) generic = true requires runner")
                        }
                        guard entry == asset.mount else {
                            throw PackageError.invalid("asset \(asset.name) entry must match generic mount \(asset.mount)")
                        }
                        guard rootfs == nil, payload == nil else {
                            throw PackageError.invalid("asset \(asset.name) generic = true must not declare rootfs or payload")
                        }
                    }
                    if let detect = asset.detect {
                        guard detect.count <= DetectRule.maxRules else {
                            throw PackageError.invalid("asset \(asset.name) declares more than \(DetectRule.maxRules) detect rules")
                        }
                        for (index, rule) in detect.enumerated() {
                            try rule.validate(kind: asset.kind, generic: asset.generic, context: "assets[\(asset.name)].detect[\(index)]")
                        }
                    }
                    if asset.isLocalMountable {
                        for other in localMountable where assetMountsOverlap(other.mount, asset.mount) {
                            throw PackageError.invalid("local asset mounts \(other.name) (\(other.mount)) and \(asset.name) (\(asset.mount)) overlap")
                        }
                        localMountable.append(asset)
                    }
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
    case assetRequired(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let message): "Not a valid package: \(message)"
        case .unsupported(let message): message
        case .running(let id): "\(id) is running; quit it first"
        case .notInstalled(let id): "\(id) is not installed"
        case .assetReuseInvalid(let name, let reason): "Cannot reuse installed asset \(name): \(reason)"
        case .assetRequired(let name): "Asset \(name) is required and cannot be removed"
        case .io(let message): message
        }
    }
}
