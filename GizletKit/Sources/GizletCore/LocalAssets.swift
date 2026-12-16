import CryptoKit
import Darwin
import Foundation

// MARK: - Persistent Index & Binding Models

/// `device/store/asset-index.json` (Schema 1), keyed by volume UUID (`uuid:<UUID>` or `path:<root>`).
public struct AssetIndex: Codable, Equatable, Sendable {
    public static let currentSchema = 1

    public struct Volume: Codable, Equatable, Sendable {
        public var label: String?
        public var root: String
        public var scannedAt: Int64
        /// `[appID: [slotName: [AssetMatch]]]`
        public var matches: [String: [String: [AssetMatch]]]

        public init(label: String? = nil, root: String, scannedAt: Int64, matches: [String: [String: [AssetMatch]]] = [:]) {
            self.label = label
            self.root = root
            self.scannedAt = scannedAt
            self.matches = matches
        }

        enum CodingKeys: String, CodingKey {
            case label, root, matches
            case scannedAt = "scanned_at"
        }
    }

    public var schema: Int
    public var volumes: [String: Volume]

    public init(schema: Int = AssetIndex.currentSchema, volumes: [String: Volume] = [:]) {
        self.schema = schema
        self.volumes = volumes
    }

    /// All cached matches for `(appID, slotName)` across all volumes, returned with their owning volume key.
    public func matches(appID: String, slot: String) -> [(volumeKey: String, match: AssetMatch)] {
        var result: [(String, AssetMatch)] = []
        for volumeKey in volumes.keys.sorted() {
            if let list = volumes[volumeKey]?.matches[appID]?[slot] {
                for match in list {
                    result.append((volumeKey, match))
                }
            }
        }
        return result
    }
}

/// How a local asset slot was bound in `device/store/asset-bindings.json`.
public enum AssetBindingMode: String, Codable, Equatable, Hashable, Sendable {
    /// Bound automatically from `asset-index.json` cache (updated on manual re-scan).
    case auto
    /// Explicitly chosen by the user (highest priority; NEVER overwritten by re-scan).
    case manual
    /// Imported and unpacked from a local `.zip` / `.gzla` into `device/user-assets/<id>/<slot>/`
    /// (NEVER overwritten by re-scan).
    case unpacked
}

/// One persisted local binding in `device/store/asset-bindings.json`.
public struct AssetBinding: Codable, Equatable, Hashable, Sendable {
    public var mode: AssetBindingMode
    public var kind: AssetKind
    public var volume: String?
    public var path: String
    public var root: String?
    public var zipEntry: String?

    public init(mode: AssetBindingMode, kind: AssetKind, volume: String? = nil,
                path: String, root: String? = nil, zipEntry: String? = nil) {
        self.mode = mode
        self.kind = kind
        self.volume = volume
        self.path = path
        self.root = root?.isEmpty == true ? nil : root
        self.zipEntry = zipEntry?.isEmpty == true ? nil : zipEntry
    }

    enum CodingKeys: String, CodingKey {
        case mode, kind, volume, path, root
        case zipEntry = "zip_entry"
    }

    /// The resolved filesystem path for mounting (appending `root` subpath for directories).
    public var resolvedSourceURL: URL {
        let base = URL(fileURLWithPath: path, isDirectory: kind == .dir)
        guard kind == .dir, let root, !root.isEmpty else { return base }
        return base.appendingPathComponent(root, isDirectory: true).standardizedFileURL
    }

    /// Human-readable display path (shows `<zip> ▸ <entry>` for `.zip` ROM bindings).
    public var displayPath: String {
        if let zipEntry, !zipEntry.isEmpty {
            return "\(path) ▸ \(zipEntry)"
        }
        if kind == .dir, let root, !root.isEmpty {
            return resolvedSourceURL.path
        }
        return path
    }
}

/// `device/store/asset-bindings.json` (Schema 1), stored outside `<pkg_dir>` so hot updates preserve bindings.
public struct AssetBindings: Codable, Equatable, Sendable {
    public static let currentSchema = 1

    public var schema: Int
    /// `[appID: [slotName: AssetBinding]]`
    public var apps: [String: [String: AssetBinding]]

    public init(schema: Int = AssetBindings.currentSchema, apps: [String: [String: AssetBinding]] = [:]) {
        self.schema = schema
        self.apps = apps
    }

    public func binding(appID: String, slot: String) -> AssetBinding? {
        apps[appID]?[slot]
    }
}

/// Effective runtime/UI status of one `ManifestAsset` slot on an installed app.
public enum AssetSlotStatus: Equatable, Sendable {
    case hosted
    case auto(AssetBinding)
    case manual(AssetBinding)
    case unpacked(AssetBinding)
    case offline(AssetBinding)
    case missing

    public var isReady: Bool {
        switch self {
        case .hosted, .auto, .manual, .unpacked: true
        case .offline, .missing: false
        }
    }

    public var binding: AssetBinding? {
        switch self {
        case .auto(let b), .manual(let b), .unpacked(let b), .offline(let b): b
        case .hosted, .missing: nil
        }
    }
}

/// Errors raised while binding, importing, or mounting local assets.
public enum LocalAssetError: Error, Equatable, LocalizedError {
    case forbiddenPath(String)
    case symlinkRejected(String)
    case wrongKind(expected: AssetKind, path: String)
    case invalidArchive(String)
    case missingRequired(appID: String, slot: String, title: String)
    case offlineRequired(appID: String, slot: String, title: String, path: String)
    case mountFailed(String)

    public var errorDescription: String? {
        switch self {
        case .forbiddenPath(let detail): detail
        case .symlinkRejected(let path): "Symbolic links cannot be bound directly: \(path)"
        case .wrongKind(let expected, let path):
            expected == .dir ? "\(path) is not a folder" : "\(path) is not a regular file"
        case .invalidArchive(let detail): "Cannot import archive: \(detail)"
        case .missingRequired(_, _, let title): "Missing required local asset: \(title)"
        case .offlineRequired(_, _, let title, let path): "Required local asset \(title) is offline (\(path)); connect its drive or TF card"
        case .mountFailed(let detail): "Cannot prepare local asset: \(detail)"
        }
    }
}

// MARK: - Asset Rules Cache (with ETag & Offline Fallback)

/// Caches `GET /api/v1/asset-rules.json` locally under `device/store/` with `ETag` conditional refresh,
/// bundled offline fallback rules, and merging with all locally installed apps' `manifest.json` rules.
public final class AssetRulesCache: @unchecked Sendable {
    public let root: DataRoot
    private let lock = NSLock()

    /// Offline bundled fallback rules so stock-card / Steam scanning works even before first network contact.
    public static let bundledFallback = StoreAssetRules(
        schema: 1,
        generatedAt: "2026-12-17T00:00:00Z",
        entries: [
            StoreAssetRuleEntry(
                repo: "github.com/gizlet/pm-gta-sa",
                id: "io.gizlet.pm-gta-sa",
                name: "Grand Theft Auto: San Andreas",
                names: ["zh-CN": "侠盗猎车手：圣安地列斯"],
                asset: "gamedata",
                kind: .dir,
                mount: "",
                required: true,
                download: false,
                detect: [
                    DetectRule(
                        dirs: ["gtasa", "gtasa_zh", "GTA San Andreas"],
                        files: ["libGTASA.so", "CINFO.BIN", "assets/Fonts/GTALICENSE-REGULAR.TTF"]
                    )
                ]
            ),
            StoreAssetRuleEntry(
                repo: "gizlet.io/gizlet/castlevania-aria-of-sorrow",
                id: "io.gizlet.s.castlevania-aria-of-sorrow",
                name: "Castlevania: Aria of Sorrow",
                names: ["zh-CN": "恶魔城：晓月圆舞曲"],
                asset: "rom",
                kind: .file,
                mount: "rom/castlevania-aria-of-sorrow.gba",
                required: true,
                download: false,
                detect: [
                    DetectRule(
                        extensions: [".gba"],
                        checks: [
                            DetectCheck(offset: 160, equals: .single("CASTLEVANIA2")),
                            DetectCheck(offset: 172, equals: .multiple(["A2CE", "A2CJ", "A2CP"])),
                        ]
                    )
                ]
            ),
            StoreAssetRuleEntry(
                repo: "gizlet.io/gizlet/monster-hunter-portable",
                id: "io.gizlet.s.monster-hunter-portable",
                name: "Monster Hunter Portable",
                names: ["zh-CN": "怪物猎人携带版"],
                asset: "rom",
                kind: .file,
                mount: "rom/game.iso",
                required: true,
                download: false,
                detect: [
                    DetectRule(
                        extensions: [".iso", ".cso", ".chd"],
                        checks: [
                            DetectCheck(contains: "ULJM-05066", headBytes: 65_536)
                        ]
                    )
                ]
            ),
        ]
    )

    public init(root: DataRoot) {
        self.root = root
    }

    public func cachedETag() -> String? {
        lock.withLock {
            guard let text = try? String(contentsOf: root.assetRulesETagFile, encoding: .utf8) else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// Loads cached `asset-rules.json` from disk, falling back to the bundled offline snapshot.
    public func loadCached() -> StoreAssetRules {
        lock.withLock {
            if let data = try? Data(contentsOf: root.assetRulesFile),
               let decoded = try? JSONDecoder().decode(StoreAssetRules.self, from: data),
               decoded.schema == 1 {
                return decoded
            }
            return Self.bundledFallback
        }
    }

    public func save(_ rules: StoreAssetRules, etag: String?) throws {
        try lock.withLock {
            try writeAtomically(JSONEncoder.sorted.encode(rules), to: root.assetRulesFile)
            if let etag, !etag.isEmpty {
                try writeAtomically(Data(etag.utf8), to: root.assetRulesETagFile)
            }
        }
    }

    /// Refreshes cached rules from the Store using `If-None-Match` -> `304`, returning the active rules.
    /// On network failure, throws so caller can fall back to `loadCached()` if desired.
    @discardableResult
    public func refresh(using client: StoreClient) async throws -> StoreAssetRules {
        let currentETag = cachedETag()
        let result = try await client.assetRules(ifNoneMatch: currentETag)
        switch result {
        case .notModified(let etag):
            if let etag, etag != currentETag {
                try? lock.withLock { try writeAtomically(Data(etag.utf8), to: root.assetRulesETagFile) }
            }
            return loadCached()
        case .updated(let rules, let etag):
            try save(rules, etag: etag)
            return rules
        }
    }

    /// Merges remote/cached rules with any `detect` rules declared in locally installed apps' manifests
    /// (installed manifests override or supplement remote entries for the same `(id, asset)`).
    public func mergedRuleEntries(installedApps: [InstalledApp], remoteRules: StoreAssetRules? = nil) -> [StoreAssetRuleEntry] {
        let base = (remoteRules ?? loadCached()).entries
        var result: [StoreAssetRuleEntry] = []
        var installedKeys = Set<String>()

        for app in installedApps {
            for slot in app.manifest.splitAssets {
                guard let detect = slot.detect, !detect.isEmpty else { continue }
                let key = "\(app.id)\0\(slot.name)"
                installedKeys.insert(key)
                result.append(StoreAssetRuleEntry(
                    repo: "",
                    id: app.id,
                    name: app.manifest.name,
                    names: app.manifest.names,
                    asset: slot.name,
                    kind: slot.kind,
                    mount: slot.mount,
                    required: slot.required,
                    download: slot.download,
                    detect: detect
                ))
            }
        }
        for entry in base where !entry.detect.isEmpty {
            let key = "\(entry.id)\0\(entry.asset)"
            if !installedKeys.contains(key) {
                result.append(entry)
            }
        }
        return result
    }
}

// MARK: - LocalAssetStore (Index, Bindings, Custom Roots, User-Assets)

/// Manages `asset-index.json`, `asset-bindings.json`, `asset-roots.json`, and `user-assets/` outside `<pkg_dir>`.
/// STRICT INVARIANT: Never performs automatic disk traversal. Scanning happens ONLY when the user explicitly
/// calls `scanManually(...)`.
public final class LocalAssetStore: @unchecked Sendable {
    public static let maxImportUnpackedBytes: UInt64 = 4 << 30
    public static let maxImportEntries = 20_000

    public let root: DataRoot
    public let rulesCache: AssetRulesCache
    private let lock = NSLock()
    /// Exposed counter for unit tests to verify zero automatic disk scans ever occurred.
    public private(set) var manualScanCount = 0

    public init(root: DataRoot) {
        self.root = root
        self.rulesCache = AssetRulesCache(root: root)
    }

    // MARK: Persistence

    public func loadIndex() -> AssetIndex {
        lock.withLock { loadIndexUnlocked() }
    }

    public func saveIndex(_ index: AssetIndex) throws {
        try lock.withLock { try saveIndexUnlocked(index) }
    }

    public func loadBindings() -> AssetBindings {
        lock.withLock { loadBindingsUnlocked() }
    }

    public func saveBindings(_ bindings: AssetBindings) throws {
        try lock.withLock { try saveBindingsUnlocked(bindings) }
    }

    /// User-added custom scan roots (`device/store/asset-roots.json`).
    public func customScanRoots() -> [URL] {
        lock.withLock { loadCustomRootsUnlocked() }
    }

    @discardableResult
    public func addCustomScanRoot(_ url: URL, homeDirectory: String = NSHomeDirectory()) throws -> [URL] {
        let standardized = url.standardizedFileURL
        if let problem = AssetPathPolicy.problem(for: standardized, homeDirectory: homeDirectory) {
            throw LocalAssetError.forbiddenPath(problem)
        }
        if AssetPathPolicy.isSymlink(standardized) {
            throw LocalAssetError.symlinkRejected(standardized.path)
        }
        guard AssetPathPolicy.isDirectoryNoFollow(standardized) else {
            throw LocalAssetError.wrongKind(expected: .dir, path: standardized.path)
        }
        return try lock.withLock {
            var current = loadCustomRootsUnlocked()
            if !current.contains(where: { $0.path.lowercased() == standardized.path.lowercased() }) {
                current.append(standardized)
                try saveCustomRootsUnlocked(current)
            }
            return current
        }
    }

    @discardableResult
    public func removeCustomScanRoot(_ url: URL) throws -> [URL] {
        let target = url.standardizedFileURL.path.lowercased()
        return try lock.withLock {
            var current = loadCustomRootsUnlocked()
            current.removeAll { $0.path.lowercased() == target }
            try saveCustomRootsUnlocked(current)
            return current
        }
    }

    private func loadIndexUnlocked() -> AssetIndex {
        guard let data = try? Data(contentsOf: root.assetIndexFile),
              let decoded = try? JSONDecoder().decode(AssetIndex.self, from: data),
              decoded.schema == AssetIndex.currentSchema else {
            return AssetIndex()
        }
        return decoded
    }

    private func saveIndexUnlocked(_ index: AssetIndex) throws {
        try writeAtomically(JSONEncoder.sorted.encode(index), to: root.assetIndexFile)
    }

    private func loadBindingsUnlocked() -> AssetBindings {
        guard let data = try? Data(contentsOf: root.assetBindingsFile),
              let decoded = try? JSONDecoder().decode(AssetBindings.self, from: data),
              decoded.schema == AssetBindings.currentSchema else {
            return AssetBindings()
        }
        return decoded
    }

    private func saveBindingsUnlocked(_ bindings: AssetBindings) throws {
        try writeAtomically(JSONEncoder.sorted.encode(bindings), to: root.assetBindingsFile)
    }

    private func loadCustomRootsUnlocked() -> [URL] {
        guard let data = try? Data(contentsOf: root.assetRootsFile),
              let paths = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
    }

    private func saveCustomRootsUnlocked(_ urls: [URL]) throws {
        let paths = urls.map(\.path)
        try writeAtomically(JSONEncoder.sorted.encode(paths), to: root.assetRootsFile)
    }

    // MARK: Cache-Only Lookup (Zero Disk Traversal!)

    /// Consults ONLY the existing `asset-index.json` cache (0 disk traversal!) and creates `auto` bindings
    /// for unbound slots of `manifest` that have a currently online cached hit.
    /// NEVER overwrites `manual` or `unpacked` bindings, and NEVER scans disk.
    @discardableResult
    public func autoBindFromCache(for manifest: Manifest) throws -> [String: AssetBinding] {
        guard !manifest.splitAssets.isEmpty else { return [:] }
        return try lock.withLock {
            let index = loadIndexUnlocked()
            var bindings = loadBindingsUnlocked()
            var appBindings = bindings.apps[manifest.id] ?? [:]
            var changed = false

            for slot in manifest.splitAssets {
                if let existing = appBindings[slot.name],
                   existing.mode == .manual || existing.mode == .unpacked {
                    continue
                }
                if let existing = appBindings[slot.name], existing.mode == .auto, Self.isBindingOnline(existing) {
                    continue
                }
                let candidates = index.matches(appID: manifest.id, slot: slot.name)
                if let online = candidates.first(where: { candidate in
                    let candidateBinding = AssetBinding(
                        mode: .auto,
                        kind: slot.kind,
                        volume: candidate.volumeKey,
                        path: candidate.match.path,
                        root: candidate.match.root,
                        zipEntry: candidate.match.zipEntry
                    )
                    return Self.isBindingOnline(candidateBinding)
                }) {
                    appBindings[slot.name] = AssetBinding(
                        mode: .auto,
                        kind: slot.kind,
                        volume: online.volumeKey,
                        path: online.match.path,
                        root: online.match.root,
                        zipEntry: online.match.zipEntry
                    )
                    changed = true
                }
            }
            if changed {
                bindings.apps[manifest.id] = appBindings
                try saveBindingsUnlocked(bindings)
            }
            return appBindings
        }
    }

    /// Returns whether `asset-index.json` already contains an online cached match for `(appID, slot)`
    /// (zero disk traversal; only checks `lstat` on the cached path itself).
    public func cachedMatch(for appID: String, slot: String, kind: AssetKind) -> AssetBinding? {
        let index = loadIndex()
        for (volumeKey, match) in index.matches(appID: appID, slot: slot) {
            let candidate = AssetBinding(mode: .auto, kind: kind, volume: volumeKey,
                                         path: match.path, root: match.root, zipEntry: match.zipEntry)
            if Self.isBindingOnline(candidate) {
                return candidate
            }
        }
        return nil
    }

    // MARK: Manual Scan Rebuild

    /// Runs a manual scan over `roots` (plus optional Steam apps) using `entries`, updates ONLY the scanned
    /// volumes in `asset-index.json`, and refreshes `auto` bindings for all installed apps without EVER
    /// overwriting `manual` or `unpacked` bindings.
    public func scanManually(
        roots: [URL],
        entries: [StoreAssetRuleEntry],
        installedApps: [InstalledApp],
        steamApps: [UInt64: SteamInstalledApp] = [:],
        now: Date = Date(),
        homeDirectory: String = NSHomeDirectory()
    ) throws -> AssetScanReport {
        let tree = CompiledRuleTree(entries: entries)
        let (scannedVolumes, report) = AssetScanner.scan(
            roots: roots,
            tree: tree,
            steamApps: steamApps,
            now: now,
            homeDirectory: homeDirectory
        )
        try applyScanResults(scannedVolumes, installedApps: installedApps, entries: entries)
        return report
    }

    /// Merges `scannedVolumes` into `asset-index.json` (preserving unmounted volumes' cached entries)
    /// and updates `auto` bindings without touching `manual` or `unpacked` bindings.
    public func applyScanResults(
        _ scannedVolumes: [String: AssetIndex.Volume],
        installedApps: [InstalledApp],
        entries: [StoreAssetRuleEntry]
    ) throws {
        try lock.withLock {
            manualScanCount += 1
            var index = loadIndexUnlocked()
            for (volKey, volData) in scannedVolumes {
                index.volumes[volKey] = volData
            }
            try saveIndexUnlocked(index)

            var bindings = loadBindingsUnlocked()
            var slotKinds: [String: [String: AssetKind]] = [:]
            for entry in entries {
                slotKinds[entry.id, default: [:]][entry.asset] = entry.kind
            }
            for app in installedApps {
                for slot in app.manifest.splitAssets {
                    slotKinds[app.id, default: [:]][slot.name] = slot.kind
                }
            }

            // Collect all known (appID, slot) pairs from installed apps + scanned matches.
            var allPairs: [(appID: String, slot: String, kind: AssetKind)] = []
            var seenPairs = Set<String>()
            for app in installedApps {
                for slot in app.manifest.splitAssets {
                    let key = "\(app.id)\0\(slot.name)"
                    if seenPairs.insert(key).inserted {
                        allPairs.append((app.id, slot.name, slot.kind))
                    }
                }
            }
            for vol in index.volumes.values {
                for (appID, bySlot) in vol.matches {
                    for slotName in bySlot.keys {
                        let key = "\(appID)\0\(slotName)"
                        if seenPairs.insert(key).inserted {
                            let kind = slotKinds[appID]?[slotName] ?? .dir
                            allPairs.append((appID, slotName, kind))
                        }
                    }
                }
            }

            for (appID, slotName, kind) in allPairs {
                var appMap = bindings.apps[appID] ?? [:]
                if let existing = appMap[slotName],
                   existing.mode == .manual || existing.mode == .unpacked {
                    // STRICT INVARIANT: rebuild NEVER overwrites manual or unpacked bindings!
                    continue
                }
                let hits = index.matches(appID: appID, slot: slotName)
                if let chosen = hits.first(where: { hit in
                    let candidate = AssetBinding(mode: .auto, kind: kind, volume: hit.volumeKey,
                                                 path: hit.match.path, root: hit.match.root, zipEntry: hit.match.zipEntry)
                    return Self.isBindingOnline(candidate)
                }) {
                    appMap[slotName] = AssetBinding(
                        mode: .auto,
                        kind: kind,
                        volume: chosen.volumeKey,
                        path: chosen.match.path,
                        root: chosen.match.root,
                        zipEntry: chosen.match.zipEntry
                    )
                    bindings.apps[appID] = appMap
                } else if let existing = appMap[slotName], existing.mode == .auto,
                          let volKey = existing.volume, scannedVolumes[volKey] != nil {
                    // The scanned volume no longer holds this auto match; drop stale auto binding.
                    appMap.removeValue(forKey: slotName)
                    if appMap.isEmpty { bindings.apps.removeValue(forKey: appID) }
                    else { bindings.apps[appID] = appMap }
                }
            }
            try saveBindingsUnlocked(bindings)
        }
    }

    // MARK: Manual Binding, Archive Import & Safe Unbind

    /// Explicitly binds `(appID, slot)` to a local folder, regular file, or `.zip` ROM (`mode = .manual`).
    /// When `packageDir` is supplied, also invalidates any previous managed mount for `slot`.
    @discardableResult
    public func setManualBinding(
        appID: String,
        slot: ManifestAsset,
        url: URL,
        zipEntry: String? = nil,
        packageDir: URL? = nil,
        homeDirectory: String = NSHomeDirectory()
    ) throws -> AssetBinding {
        guard isValidAppID(appID), isValidAssetName(slot.name) else {
            throw LocalAssetError.forbiddenPath("Invalid app ID or slot name")
        }
        let standardized = url.standardizedFileURL
        if let problem = AssetPathPolicy.problem(for: standardized, homeDirectory: homeDirectory) {
            throw LocalAssetError.forbiddenPath(problem)
        }
        if AssetPathPolicy.isSymlink(standardized) {
            throw LocalAssetError.symlinkRejected(standardized.path)
        }

        var resolvedZipEntry = zipEntry
        switch slot.kind {
        case .dir:
            guard AssetPathPolicy.isDirectoryNoFollow(standardized) else {
                throw LocalAssetError.wrongKind(expected: .dir, path: standardized.path)
            }
        case .file:
            guard AssetPathPolicy.isRegularFileNoFollow(standardized) else {
                throw LocalAssetError.wrongKind(expected: .file, path: standardized.path)
            }
            if resolvedZipEntry == nil && lowercaseExtension(of: standardized.lastPathComponent) == ".zip" {
                let allowedExts = Set((slot.detect ?? []).flatMap { $0.extensions ?? [] }.map { $0.lowercased() })
                if !allowedExts.isEmpty {
                    guard let entry = RomZipInspector.findSingleRomEntry(in: standardized, allowedExtensions: allowedExts) else {
                        throw LocalAssetError.invalidArchive("\(standardized.lastPathComponent) does not contain a single matching ROM file")
                    }
                    resolvedZipEntry = entry.name
                } else if let cd = try? RomZipInspector.readCentralDirectory(of: standardized) {
                    let regularEntries = cd.entries.filter {
                        !$0.isDirectory && !$0.isEncrypted && !$0.isSymlink
                            && !$0.name.hasPrefix("__MACOSX/")
                            && !($0.name.split(separator: "/").last?.hasPrefix("._") == true)
                    }
                    if regularEntries.count == 1, regularEntries[0].size > 0, regularEntries[0].size <= RomZipInspector.maxRomBytes {
                        resolvedZipEntry = regularEntries[0].name
                    }
                }
            }
        }

        let vol = AssetScanner.volumeIdentity(for: standardized)
        let binding = AssetBinding(
            mode: .manual,
            kind: slot.kind,
            volume: vol.key,
            path: standardized.path,
            root: nil,
            zipEntry: resolvedZipEntry
        )
        try lock.withLock {
            var bindings = loadBindingsUnlocked()
            bindings.apps[appID, default: [:]][slot.name] = binding
            try saveBindingsUnlocked(bindings)
        }
        if let packageDir {
            try? AssetMounter.unmountSlot(slotName: slot.name, in: packageDir)
        }
        return binding
    }

    /// Imports a local `.zip` or `.gzla` archive into `device/user-assets/<appID>/<slot>/` (`mode = .unpacked`).
    /// Never modifies original files; when `packageDir` is supplied, invalidates any previous managed mount
    /// so the next launch freshly mounts the newly imported contents.
    @discardableResult
    public func importArchive(
        appID: String,
        slot: ManifestAsset,
        archiveURL: URL,
        packageDir: URL? = nil
    ) throws -> AssetBinding {
        guard isValidAppID(appID), isValidAssetName(slot.name) else {
            throw LocalAssetError.invalidArchive("invalid app ID or slot name")
        }
        guard AssetPathPolicy.isRegularFileNoFollow(archiveURL) else {
            throw LocalAssetError.invalidArchive("\(archiveURL.lastPathComponent) is not a regular file")
        }

        let cd: RomZipInspector.CentralDirectory
        do {
            cd = try RomZipInspector.readCentralDirectory(of: archiveURL)
        } catch {
            throw LocalAssetError.invalidArchive(error.localizedDescription)
        }
        guard cd.entries.count <= Self.maxImportEntries else {
            throw LocalAssetError.invalidArchive("archive has more than \(Self.maxImportEntries) entries")
        }

        let isGZLA = lowercaseExtension(of: archiveURL.lastPathComponent) == ".gzla"
        var totalUnpacked: UInt64 = 0
        for entry in cd.entries {
            if entry.isEncrypted { throw LocalAssetError.invalidArchive("encrypted archive entries are not supported") }
            if entry.isSymlink { throw LocalAssetError.invalidArchive("symbolic links in archives are not allowed") }
            if entry.name.isEmpty { continue }
            if entry.name.hasPrefix("__MACOSX/") || entry.name.split(separator: "/").last?.hasPrefix("._") == true {
                continue
            }
            if relativePathProblem(entry.name) != nil {
                throw LocalAssetError.invalidArchive("unsafe entry path \(entry.name)")
            }
            if !entry.isDirectory {
                guard entry.method == 0 || entry.method == 8 else {
                    throw LocalAssetError.invalidArchive("unsupported compression method for \(entry.name)")
                }
                let (next, overflow) = totalUnpacked.addingReportingOverflow(entry.size)
                guard !overflow, next <= Self.maxImportUnpackedBytes else {
                    throw LocalAssetError.invalidArchive("archive unpacks to more than 4 GiB")
                }
                totalUnpacked = next
            }
        }

        let fm = FileManager.default
        try fm.ensureDirectory(root.userAssets)
        let dest = root.userAssetDirectory(for: appID, slot: slot.name)
        let staging = dest.deletingLastPathComponent().appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        if slot.kind == .file {
            // Single-file import from .zip: extract the single matching ROM file into user-assets/<appID>/<slot>/<filename>.
            let allowed = Set((slot.detect ?? []).flatMap { $0.extensions ?? [] }.map { $0.lowercased() })
            let targetEntry: RomZipInspector.Entry
            if !allowed.isEmpty {
                guard let found = RomZipInspector.findSingleRomEntry(in: archiveURL, allowedExtensions: allowed) else {
                    throw LocalAssetError.invalidArchive("archive does not contain a single matching ROM file")
                }
                targetEntry = found
            } else {
                let candidates = cd.entries.filter {
                    !$0.isDirectory && !$0.name.hasPrefix("__MACOSX/")
                        && !($0.name.split(separator: "/").last?.hasPrefix("._") == true)
                        && !(isGZLA && ($0.name == "asset.json" || $0.name == "CHECKSUMS"))
                }
                guard candidates.count == 1, candidates[0].size > 0, candidates[0].size <= RomZipInspector.maxRomBytes else {
                    throw LocalAssetError.invalidArchive("expected a single file inside archive")
                }
                targetEntry = candidates[0]
            }
            let fileName = URL(fileURLWithPath: targetEntry.name).lastPathComponent
            guard singleFilenameProblem(fileName) == nil else {
                throw LocalAssetError.invalidArchive("invalid entry name \(fileName)")
            }
            let outURL = staging.appendingPathComponent(fileName)
            guard fm.createFile(atPath: outURL.path, contents: nil, attributes: [.posixPermissions: 0o644]) else {
                throw LocalAssetError.invalidArchive("cannot create \(fileName)")
            }
            let outHandle = try FileHandle(forWritingTo: outURL)
            do {
                try RomZipInspector.extractEntry(targetEntry, from: archiveURL, maxBytes: RomZipInspector.maxRomBytes, requireExactSize: true) { piece in
                    try outHandle.write(contentsOf: Data(piece))
                }
                try outHandle.close()
            } catch {
                try? outHandle.close()
                throw LocalAssetError.invalidArchive(error.localizedDescription)
            }
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: staging, to: dest)
            let finalFile = dest.appendingPathComponent(fileName)
            let binding = AssetBinding(mode: .unpacked, kind: .file, volume: nil, path: finalFile.path)
            try lock.withLock {
                var bindings = loadBindingsUnlocked()
                bindings.apps[appID, default: [:]][slot.name] = binding
                try saveBindingsUnlocked(bindings)
            }
            if let packageDir {
                try? AssetMounter.unmountSlot(slotName: slot.name, in: packageDir)
            }
            return binding
        }

        // Directory import: unpack all entries (stripping asset.json / CHECKSUMS for .gzla).
        let stagingRoot = staging.standardizedFileURL.path + "/"
        for entry in cd.entries {
            if entry.name.isEmpty { continue }
            if entry.name.hasPrefix("__MACOSX/") || entry.name.split(separator: "/").last?.hasPrefix("._") == true {
                continue
            }
            if isGZLA && (entry.name == "asset.json" || entry.name == "CHECKSUMS") { continue }
            let targetURL = staging.appendingPathComponent(entry.name, isDirectory: entry.isDirectory)
            guard targetURL.standardizedFileURL.path.hasPrefix(stagingRoot) else {
                throw LocalAssetError.invalidArchive("entry \(entry.name) escapes target directory")
            }
            if entry.isDirectory {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: targetURL.path, contents: nil, attributes: [.posixPermissions: 0o644]) else {
                throw LocalAssetError.invalidArchive("cannot create \(entry.name)")
            }
            let outHandle = try FileHandle(forWritingTo: targetURL)
            do {
                try extractUnboundedEntry(entry, from: archiveURL, maxRemaining: Self.maxImportUnpackedBytes) { piece in
                    try outHandle.write(contentsOf: Data(piece))
                }
                try outHandle.close()
            } catch {
                try? outHandle.close()
                throw LocalAssetError.invalidArchive(error.localizedDescription)
            }
        }
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.moveItem(at: staging, to: dest)

        let binding = AssetBinding(mode: .unpacked, kind: .dir, volume: nil, path: dest.path)
        try lock.withLock {
            var bindings = loadBindingsUnlocked()
            bindings.apps[appID, default: [:]][slot.name] = binding
            try saveBindingsUnlocked(bindings)
        }
        if let packageDir {
            try? AssetMounter.unmountSlot(slotName: slot.name, in: packageDir)
        }
        return binding
    }

    /// Removes the local binding for `(appID, slot)` and unmounts any managed clone/symlink inside `packageDir`.
    /// Deletes `device/user-assets/<appID>/<slot>/` ONLY when `mode == .unpacked`.
    /// NEVER deletes original user disk files!
    public func unbind(appID: String, slot: String, packageDir: URL? = nil) throws {
        if let packageDir {
            try AssetMounter.unmountSlot(slotName: slot, in: packageDir)
        }
        try lock.withLock {
            var bindings = loadBindingsUnlocked()
            guard var appMap = bindings.apps[appID], let removed = appMap.removeValue(forKey: slot) else {
                return
            }
            if appMap.isEmpty {
                bindings.apps.removeValue(forKey: appID)
            } else {
                bindings.apps[appID] = appMap
            }
            try saveBindingsUnlocked(bindings)

            if removed.mode == .unpacked {
                let userSlotDir = root.userAssetDirectory(for: appID, slot: slot)
                if FileManager.default.fileExists(atPath: userSlotDir.path) {
                    try? FileManager.default.removeItem(at: userSlotDir)
                }
            }
        }
    }

    // MARK: Status Resolution

    /// Checks whether `binding`'s target currently exists on disk (using `lstat`, never following leaf symlinks)
    /// and, when `binding.volume` records a volume UUID (`uuid:<UUID>`), verifies the mounted volume at that path
    /// still has the exact recorded UUID so swapping another removable card at `/Volumes/EASYROMS` is marked offline.
    public static func isBindingOnline(_ binding: AssetBinding) -> Bool {
        let targetURL: URL
        switch binding.kind {
        case .dir:
            targetURL = binding.resolvedSourceURL
            guard AssetPathPolicy.isDirectoryNoFollow(targetURL) else { return false }
        case .file:
            targetURL = URL(fileURLWithPath: binding.path)
            guard AssetPathPolicy.isRegularFileNoFollow(targetURL) else { return false }
        }
        if let expectedVolume = binding.volume, expectedVolume.hasPrefix("uuid:") {
            let expectedUUID = String(expectedVolume.dropFirst("uuid:".count))
            guard !expectedUUID.isEmpty,
                  let values = try? targetURL.resourceValues(forKeys: [.volumeUUIDStringKey]),
                  let actualUUID = values.volumeUUIDString, !actualUUID.isEmpty,
                  actualUUID.caseInsensitiveCompare(expectedUUID) == .orderedSame else {
                return false
            }
        }
        return true
    }

    /// Computes effective slot status for an installed app.
    /// Priority: `manual` / `unpacked` override hosted; otherwise hosted if installed; otherwise `auto`; else `missing`.
    public func status(for appID: String, slot: ManifestAsset, installedHostedAssets: Set<String>) -> AssetSlotStatus {
        let bindings = loadBindings()
        if let binding = bindings.binding(appID: appID, slot: slot.name) {
            let online = Self.isBindingOnline(binding)
            if binding.mode == .manual {
                return online ? .manual(binding) : .offline(binding)
            }
            if binding.mode == .unpacked {
                return online ? .unpacked(binding) : .offline(binding)
            }
            if installedHostedAssets.contains(slot.name) {
                return .hosted
            }
            return online ? .auto(binding) : .offline(binding)
        }
        if installedHostedAssets.contains(slot.name) {
            return .hosted
        }
        return .missing
    }

    private func extractUnboundedEntry(_ entry: RomZipInspector.Entry, from url: URL, maxRemaining: UInt64,
                                       sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard entry.size <= maxRemaining else {
            throw PackageError.invalid("\(entry.name) exceeds archive limit")
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw PackageError.io("cannot open \(url.lastPathComponent)") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw PackageError.invalid("\(url.lastPathComponent) is not a regular file")
        }
        let fileLength = UInt64(st.st_size)
        guard entry.localOffset + 30 <= fileLength else { throw PackageError.invalid("damaged local header") }
        var local = Data(count: 30)
        _ = local.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, 30, off_t(entry.localOffset)) }
        guard local.u32(0) == 0x0403_4B50 else { throw PackageError.invalid("damaged local header") }
        let dataStart = entry.localOffset + 30 + UInt64(local.u16(26)) + UInt64(local.u16(28))
        guard dataStart + entry.compressedSize <= fileLength else { throw PackageError.invalid("truncated zip data") }

        var produced: UInt64 = 0
        try withoutActuallyEscaping(sink) { escapingSink in
            let handlePiece: (UnsafeRawBufferPointer) throws -> Void = { piece in
                guard UInt64(piece.count) <= entry.size - produced else {
                    throw PackageError.invalid("\(entry.name) exceeded declared size")
                }
                produced += UInt64(piece.count)
                try escapingSink(piece)
            }
            let inflater = entry.method == 8 ? try Inflater() : nil
            var offset = dataStart
            var remaining = entry.compressedSize
            var buf = [UInt8](repeating: 0, count: 64 << 10)
            while remaining > 0 {
                let take = Int(min(remaining, UInt64(buf.count)))
                let n = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, take, off_t(offset)) }
                guard n > 0 else { throw PackageError.invalid("unexpected EOF") }
                offset += UInt64(n)
                remaining -= UInt64(n)
                let slice = Data(buf[0..<n])
                if let inflater {
                    try inflater.feed(slice, final: remaining == 0, handlePiece)
                } else {
                    try slice.withUnsafeBytes { try handlePiece($0) }
                }
            }
            if let inflater, !inflater.finished {
                try inflater.feed(Data(), final: true, handlePiece)
            }
            guard produced == entry.size else {
                throw PackageError.invalid("\(entry.name) size mismatch")
            }
        }
    }
}

// MARK: - Runtime Mounting & .zip ROM Cache

/// Metadata recorded in `<pkg_dir>/.gizlet/mounts/<slot>.json` so unbind/update/uninstall
/// ONLY ever removes managed symlinks or CoW clones and NEVER touches original source files.
public struct ManagedAssetMount: Codable, Equatable, Sendable {
    public enum Strategy: String, Codable, Equatable, Sendable {
        case clonefile
        case symlink
    }

    public var slot: String
    public var strategy: Strategy
    public var sourcePath: String
    /// Device + inode + mtime stamp of `sourcePath` when cloned/mounted, so replacement imports at the same path invalidate stale APFS clones.
    public var sourceStamp: String?
    /// Paths relative to `<pkg_dir>` created by this mount (single path for non-empty mount, or child entries for empty mount).
    public var mountedRelativePaths: [String]
}

/// Prepared asset environment & resolved paths returned before launching an app on macOS.
public struct LaunchAssetPlan: Equatable, Sendable {
    public struct ResolvedSlot: Codable, Equatable, Sendable {
        public var name: String
        public var kind: AssetKind
        public var mount: String
        public var path: String
        public var mode: String
    }

    public var slots: [ResolvedSlot]
    public var environment: [String: String]
}

/// Prepares macOS runtime mounts (`clonefile(2)` CoW on same APFS volume, symlink cross-volume or for files,
/// single-entry `.zip` ROM cache extraction) and builds `GIZLET_ASSETS_JSON` + `GIZLET_ASSET_<NAME>_PATH`.
public enum AssetMounter {
    private static let mountsSubdir = ".gizlet/mounts"
    private static let stashedSubdir = ".gizlet/stashed"
    private static let maxChecksumsBytes: UInt64 = 4 << 20

    private struct StashedHostedAsset: Codable, Equatable, Sendable {
        var slot: String
        var mount: String
        var files: [String]
        var dirs: [String]
    }

    /// Checks whether `source` and `destinationParent` reside on the same APFS volume.
    public static func isSameAPFSVolume(_ source: URL, _ destinationParent: URL) -> Bool {
        var srcFS = statfs()
        var dstFS = statfs()
        guard statfs(source.path, &srcFS) == 0, statfs(destinationParent.path, &dstFS) == 0 else {
            return false
        }
        guard srcFS.f_fsid.val.0 == dstFS.f_fsid.val.0 && srcFS.f_fsid.val.1 == dstFS.f_fsid.val.1 else {
            return false
        }
        let fsType = withUnsafeBytes(of: dstFS.f_fstypename) { raw -> String in
            guard let ptr = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
            return String(cString: ptr).lowercased()
        }
        return fsType == "apfs"
    }

    /// Streams `zipEntry` from `zipURL` into `device/cache/apps/<appID>/rom-cache/<slot>/<sha256><ext>` (max 64 MiB),
    /// evicting older cached files for that slot so at most 1 cached ROM is kept per slot.
    public static func ensureZipRomCache(
        zipURL: URL,
        zipEntry: String,
        appID: String,
        slotName: String,
        root: DataRoot
    ) throws -> URL {
        guard isValidAppID(appID), isValidAssetName(slotName) else {
            throw LocalAssetError.mountFailed("invalid app ID or slot name")
        }
        var st = stat()
        guard lstat(zipURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw LocalAssetError.mountFailed("\(zipURL.lastPathComponent) is not available")
        }
        let mtimeNS = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        let keyMaterial = "\(zipURL.standardizedFileURL.path)\0\(zipEntry)\0\(st.st_size)\0\(mtimeNS)"
        let hash = SHA256.hash(data: Data(keyMaterial.utf8)).hex
        let ext = lowercaseExtension(of: zipEntry)
        let safeExt = isValidDetectExtension(ext) ? ext : ".rom"

        let slotCacheDir = root.romCacheDirectory(for: appID).appendingPathComponent(slotName, isDirectory: true)
        let target = slotCacheDir.appendingPathComponent("\(hash)\(safeExt)")
        let fm = FileManager.default
        if AssetPathPolicy.isRegularFileNoFollow(target) {
            return target
        }

        let cd = try RomZipInspector.readCentralDirectory(of: zipURL)
        guard let entry = cd.entries.first(where: { !$0.isDirectory && $0.name == zipEntry }) else {
            throw LocalAssetError.mountFailed("entry \(zipEntry) not found inside \(zipURL.lastPathComponent)")
        }
        guard !entry.isEncrypted, !entry.isSymlink, entry.size > 0, entry.size <= RomZipInspector.maxRomBytes else {
            throw LocalAssetError.mountFailed("entry \(zipEntry) exceeds 64 MiB or is unsafe")
        }

        try fm.ensureDirectory(slotCacheDir)
        let tmp = slotCacheDir.appendingPathComponent(".\(hash).tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o644]) else {
            throw LocalAssetError.mountFailed("cannot create rom-cache file")
        }
        let handle = try FileHandle(forWritingTo: tmp)
        do {
            try RomZipInspector.extractEntry(entry, from: zipURL, maxBytes: RomZipInspector.maxRomBytes, requireExactSize: true) { piece in
                try handle.write(contentsOf: Data(piece))
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw LocalAssetError.mountFailed(error.localizedDescription)
        }
        _ = chmod(tmp.path, 0o444) // Read-only cache file.
        if fm.fileExists(atPath: target.path) {
            try? fm.removeItem(at: target)
        }
        try fm.moveItem(at: tmp, to: target)

        // Keep only the latest 1 cached ROM for this slot.
        if let existing = try? fm.contentsOfDirectory(atPath: slotCacheDir.path) {
            for name in existing where name != target.lastPathComponent {
                let stale = slotCacheDir.appendingPathComponent(name)
                _ = chmod(stale.path, 0o644)
                try? fm.removeItem(at: stale)
            }
        }
        return target
    }

    /// Prepares all local asset mounts for `app` before launch and builds the runtime environment variables.
    /// - Parameter forceSymlinkForTesting: internal hook to test cross-volume symlink behavior on a single-volume APFS machine.
    public static func prepareLaunch(
        app: InstalledApp,
        store: LocalAssetStore,
        installedHostedAssets: Set<String>,
        language: String = "en",
        forceSymlinkForTesting: Bool = false
    ) throws -> LaunchAssetPlan {
        guard !app.manifest.splitAssets.isEmpty else {
            return LaunchAssetPlan(slots: [], environment: [:])
        }
        var resolvedSlots: [LaunchAssetPlan.ResolvedSlot] = []
        var env: [String: String] = [:]

        for slot in app.manifest.splitAssets {
            let status = store.status(for: app.id, slot: slot, installedHostedAssets: installedHostedAssets)
            let displayTitle = slot.displayTitle(for: language)

            switch status {
            case .missing:
                if slot.required {
                    throw LocalAssetError.missingRequired(appID: app.id, slot: slot.name, title: displayTitle)
                }
                try? unmountSlot(slotName: slot.name, in: app.directory)
                continue

            case .offline(let binding):
                if slot.required {
                    throw LocalAssetError.offlineRequired(appID: app.id, slot: slot.name, title: displayTitle, path: binding.displayPath)
                }
                try? unmountSlot(slotName: slot.name, in: app.directory)
                continue

            case .hosted:
                try? unmountSlot(slotName: slot.name, in: app.directory)
                let mountedPath = slot.mount.isEmpty
                    ? app.directory.path
                    : app.directory.appendingPathComponent(slot.mount).path
                resolvedSlots.append(.init(name: slot.name, kind: slot.kind, mount: slot.mount, path: mountedPath, mode: "hosted"))
                env[assetEnvironmentVariableName(for: slot.name)] = mountedPath

            case .auto(let binding), .manual(let binding), .unpacked(let binding):
                let actualSourceURL: URL
                if slot.kind == .file, let zipEntry = binding.zipEntry, !zipEntry.isEmpty {
                    actualSourceURL = try ensureZipRomCache(
                        zipURL: URL(fileURLWithPath: binding.path),
                        zipEntry: zipEntry,
                        appID: app.id,
                        slotName: slot.name,
                        root: store.root
                    )
                } else {
                    actualSourceURL = binding.resolvedSourceURL
                }

                let mountedURL = try mountSlot(
                    slot: slot,
                    sourceURL: actualSourceURL,
                    in: app.directory,
                    forceSymlink: forceSymlinkForTesting
                )
                resolvedSlots.append(.init(
                    name: slot.name,
                    kind: slot.kind,
                    mount: slot.mount,
                    path: mountedURL.path,
                    mode: binding.mode.rawValue
                ))
                env[assetEnvironmentVariableName(for: slot.name)] = mountedURL.path
            }
        }

        if !resolvedSlots.isEmpty {
            let data = try JSONEncoder.sorted.encode(resolvedSlots)
            env["GIZLET_ASSETS_JSON"] = String(decoding: data, as: UTF8.self)
        }
        return LaunchAssetPlan(slots: resolvedSlots, environment: env)
    }

    /// Mounts `sourceURL` at `<packageDir>/<slot.mount>` using CoW `clonefile(2)` (for same-APFS `dir`) or symlink.
    /// Records the mount in `<packageDir>/.gizlet/mounts/<slot>.json` for safe unmount.
    @discardableResult
    public static func mountSlot(
        slot: ManifestAsset,
        sourceURL: URL,
        in packageDir: URL,
        forceSymlink: Bool = false
    ) throws -> URL {
        let fm = FileManager.default
        let mountRecordURL = mountRecordFile(slotName: slot.name, in: packageDir)
        let currentStamp = sourceStamp(for: sourceURL)

        // Reuse existing managed mount only when source path (and for APFS clones, source inode/mtime stamp) still matches.
        if let existing = readMountRecord(at: mountRecordURL), existing.sourcePath == sourceURL.path {
            if !slot.mount.isEmpty {
                let target = packageDir.appendingPathComponent(slot.mount)
                var st = stat()
                if lstat(target.path, &st) == 0 {
                    if existing.strategy == .symlink, (st.st_mode & S_IFMT) == S_IFLNK,
                       (try? fm.destinationOfSymbolicLink(atPath: target.path)) == sourceURL.path {
                        return target
                    }
                    if existing.strategy == .clonefile, (st.st_mode & S_IFMT) == S_IFDIR,
                       existing.sourceStamp != nil, existing.sourceStamp == currentStamp {
                        return target
                    }
                }
            }
        }

        // Clean any previous managed mount for this slot first (NEVER touching source files).
        try unmountSlot(slotName: slot.name, in: packageDir)

        // If this slot currently has hosted `.gzla` files installed at `slot.mount`, stash them cleanly
        // into `<packageDir>/.gizlet/stashed/<slot.name>/` (same-volume zero-copy rename) so the local
        // override takes effect and unbinding can restore the hosted files intact.
        try stashHostedSlotIfPresent(slot: slot, in: packageDir)

        if slot.mount.isEmpty {
            // Empty mount ("") for a dir slot: mount non-colliding entries from `sourceURL` into `packageDir`.
            guard slot.kind == .dir, AssetPathPolicy.isDirectoryNoFollow(sourceURL) else {
                throw LocalAssetError.mountFailed("empty mount requires a directory source")
            }
            let useClone = !forceSymlink && isSameAPFSVolume(sourceURL, packageDir)
            var mountedRel: [String] = []
            try mountDirectoryOverlay(sourceDir: sourceURL, targetDir: packageDir, relativePrefix: "",
                                      skipRootReserved: true, useClone: useClone, depth: 0, mounted: &mountedRel)
            let record = ManagedAssetMount(
                slot: slot.name,
                strategy: useClone ? .clonefile : .symlink,
                sourcePath: sourceURL.path,
                sourceStamp: currentStamp,
                mountedRelativePaths: mountedRel.sorted()
            )
            try writeMountRecord(record, to: mountRecordURL)
            return packageDir
        }

        let targetURL = packageDir.appendingPathComponent(slot.mount, isDirectory: slot.kind == .dir)
        let parentRel = (slot.mount as NSString).deletingLastPathComponent
        let targetParent = (!parentRel.isEmpty && parentRel != ".")
            ? try ensureRealDirectoryChain(relativePath: parentRel, in: packageDir)
            : packageDir

        // If a stale symlink exists at targetURL (e.g. left from a crash), unlink it safely.
        var existingStat = stat()
        if lstat(targetURL.path, &existingStat) == 0 {
            let mode = existingStat.st_mode & S_IFMT
            if mode == S_IFLNK {
                unlink(targetURL.path)
            } else if mode == S_IFDIR && slot.kind == .dir {
                // Target directory still exists (e.g. shared with code files or a child slot mount):
                // mount non-colliding entries of `sourceURL` inside `targetURL`.
                let useClone = !forceSymlink && isSameAPFSVolume(sourceURL, targetURL)
                var mountedRel: [String] = []
                try mountDirectoryOverlay(sourceDir: sourceURL, targetDir: targetURL, relativePrefix: slot.mount,
                                          skipRootReserved: false, useClone: useClone, depth: 0, mounted: &mountedRel)
                let record = ManagedAssetMount(
                    slot: slot.name,
                    strategy: useClone ? .clonefile : .symlink,
                    sourcePath: sourceURL.path,
                    sourceStamp: currentStamp,
                    mountedRelativePaths: mountedRel.sorted()
                )
                try writeMountRecord(record, to: mountRecordURL)
                return targetURL
            } else {
                throw LocalAssetError.mountFailed("\(slot.mount) already exists inside package directory")
            }
        }

        let strategy: ManagedAssetMount.Strategy
        if slot.kind == .dir && !forceSymlink && isSameAPFSVolume(sourceURL, targetParent) {
            if clonefile(sourceURL.path, targetURL.path, UInt32(CLONE_NOFOLLOW)) == 0 {
                strategy = .clonefile
            } else {
                try fm.createSymbolicLink(atPath: targetURL.path, withDestinationPath: sourceURL.path)
                strategy = .symlink
            }
        } else {
            try fm.createSymbolicLink(atPath: targetURL.path, withDestinationPath: sourceURL.path)
            strategy = .symlink
        }

        let record = ManagedAssetMount(
            slot: slot.name,
            strategy: strategy,
            sourcePath: sourceURL.path,
            sourceStamp: currentStamp,
            mountedRelativePaths: [slot.mount]
        )
        try writeMountRecord(record, to: mountRecordURL)
        return targetURL
    }

    /// Computes a deterministic recursive SHA-256 stamp over `url` (`relPath`, mode, dev, ino, size, mtime —
    /// never following symlinks, safely bounded) so modifying ANY nested file in place or replacing an imported
    /// archive at the same path invalidates previously created independent APFS clones.
    private static func sourceStamp(for url: URL) -> String? {
        var rootStat = stat()
        guard lstat(url.path, &rootStat) == 0 else { return nil }
        let rootMode = rootStat.st_mode & S_IFMT
        if rootMode != S_IFDIR {
            return "\(rootMode):\(rootStat.st_dev):\(rootStat.st_ino):\(rootStat.st_size):\(rootStat.st_mtimespec.tv_sec).\(rootStat.st_mtimespec.tv_nsec)"
        }

        // Bounded recursive metadata walk (never following symlinks).
        // If a tree exceeds the bound, return nil so the caller conservatively refreshes the CoW clone.
        let maxEntries = 50_000
        let maxDepth = 32
        var entries: [String] = [
            ".\0\(rootMode)\0\(rootStat.st_dev):\(rootStat.st_ino):\(rootStat.st_size):\(rootStat.st_mtimespec.tv_sec).\(rootStat.st_mtimespec.tv_nsec)"
        ]
        var stack: [(url: URL, rel: String, depth: Int)] = [(url, "", 0)]
        let fm = FileManager.default
        while let current = stack.popLast() {
            guard current.depth <= maxDepth else { return nil }
            guard let names = try? fm.contentsOfDirectory(atPath: current.url.path) else { return nil }
            for name in names.sorted() {
                let childURL = current.url.appendingPathComponent(name)
                let childRel = current.rel.isEmpty ? name : "\(current.rel)/\(name)"
                var st = stat()
                guard lstat(childURL.path, &st) == 0 else { return nil }
                let mode = st.st_mode & S_IFMT
                entries.append("\(childRel)\0\(mode)\0\(st.st_dev):\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)")
                guard entries.count <= maxEntries else { return nil }
                if mode == S_IFDIR {
                    stack.append((childURL, childRel, current.depth + 1))
                }
            }
        }
        entries.sort()
        var hasher = SHA256()
        for line in entries {
            hasher.update(data: Data(line.utf8))
            hasher.update(data: Data([0x0A]))
        }
        return "tree:\(hasher.finalize().hex)"
    }

    /// Recursively overlays non-colliding entries from `sourceDir` into `targetDir` without following symlinks
    /// or overwriting existing code/other-slot files.
    private static func mountDirectoryOverlay(
        sourceDir: URL,
        targetDir: URL,
        relativePrefix: String,
        skipRootReserved: Bool,
        useClone: Bool,
        depth: Int,
        mounted: inout [String]
    ) throws {
        guard depth <= 16 else { return }
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(atPath: sourceDir.path)
        for name in items {
            if skipRootReserved && depth == 0 && (name == ".gizlet" || name == "manifest.json" || name == "CHECKSUMS") {
                continue
            }
            let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let srcChild = sourceDir.appendingPathComponent(name)
            let dstChild = targetDir.appendingPathComponent(name)
            var srcStat = stat()
            guard lstat(srcChild.path, &srcStat) == 0 else { continue }
            let srcType = srcStat.st_mode & S_IFMT
            if srcType == S_IFLNK { continue } // Never follow or re-expose symlinks inside user folders.

            var dstStat = stat()
            if lstat(dstChild.path, &dstStat) == 0 {
                if (dstStat.st_mode & S_IFMT) == S_IFDIR && srcType == S_IFDIR {
                    try mountDirectoryOverlay(sourceDir: srcChild, targetDir: dstChild, relativePrefix: rel,
                                              skipRootReserved: false, useClone: useClone, depth: depth + 1, mounted: &mounted)
                }
                continue
            }
            if useClone && clonefile(srcChild.path, dstChild.path, UInt32(CLONE_NOFOLLOW)) == 0 {
                mounted.append(rel)
                continue
            }
            try fm.createSymbolicLink(atPath: dstChild.path, withDestinationPath: srcChild.path)
            mounted.append(rel)
        }
    }

    /// Safely removes ONLY the managed symlink (`unlink`) or CoW clone created for `slotName` inside `packageDir`,
    /// and restores any stashed hosted files for `slotName` back into `packageDir`.
    /// NEVER follows symlinks and NEVER deletes original source files on disk!
    public static func unmountSlot(slotName: String, in packageDir: URL) throws {
        let recordURL = mountRecordFile(slotName: slotName, in: packageDir)
        let pkgRoot = packageDir.standardizedFileURL.path + "/"
        let fm = FileManager.default

        if let record = readMountRecord(at: recordURL) {
            for rel in record.mountedRelativePaths {
                guard relativePathProblem(rel) == nil, !isGizletReservedPath(rel) else { continue }
                guard (try? verifyNoSymlinkAncestors(relativePath: rel, in: packageDir)) == true else { continue }
                let target = packageDir.appendingPathComponent(rel)
                guard target.standardizedFileURL.path.hasPrefix(pkgRoot) else { continue }
                var st = stat()
                guard lstat(target.path, &st) == 0 else { continue }
                let type = st.st_mode & S_IFMT
                if type == S_IFLNK {
                    // Unlink symlink only — NEVER touch target.
                    unlink(target.path)
                } else if record.strategy == .clonefile && (type == S_IFDIR || type == S_IFREG) {
                    // Managed CoW clone inside `<pkg_dir>` — independent copy, safe to remove.
                    try? fm.removeItem(at: target)
                }
                pruneEmptyParents(of: target, stoppingAt: packageDir)
            }
            try? fm.removeItem(at: recordURL)
        }

        try restoreStashedHostedSlot(slotName: slotName, in: packageDir)
    }

    /// Safely unmounts all managed asset slots inside `packageDir` and restores any stashed hosted files
    /// (called before uninstall, hot update, or hosted DLC install/remove).
    public static func unmountAll(in packageDir: URL) {
        let dir = packageDir.appendingPathComponent(mountsSubdir, isDirectory: true)
        if let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for name in names where name.hasSuffix(".json") {
                let slot = String(name.dropLast(".json".count))
                try? unmountSlot(slotName: slot, in: packageDir)
            }
        }
        let stashRoot = packageDir.appendingPathComponent(stashedSubdir, isDirectory: true)
        if let stashedNames = try? FileManager.default.contentsOfDirectory(atPath: stashRoot.path) {
            for slot in stashedNames where isValidAssetName(slot) {
                try? restoreStashedHostedSlot(slotName: slot, in: packageDir)
            }
        }
    }

    /// Whether hosted files for `slotName` are currently stashed while a local override is active.
    public static func hasStash(slotName: String, in packageDir: URL) -> Bool {
        AssetPathPolicy.isRegularFileNoFollow(stashMetadataFile(slotName: slotName, in: packageDir))
    }

    /// Reads the currently active managed mount record for `slotName` in `packageDir` (for inspection/tests).
    public static func activeMount(slotName: String, in packageDir: URL) -> ManagedAssetMount? {
        readMountRecord(at: mountRecordFile(slotName: slotName, in: packageDir))
    }

    private static func stashDirectory(slotName: String, in packageDir: URL) -> URL {
        packageDir.appendingPathComponent(stashedSubdir, isDirectory: true).appendingPathComponent(slotName, isDirectory: true)
    }

    private static func stashMetadataFile(slotName: String, in packageDir: URL) -> URL {
        stashDirectory(slotName: slotName, in: packageDir).appendingPathComponent("stash.json")
    }

    private static func stashHostedSlotIfPresent(slot: ManifestAsset, in packageDir: URL) throws {
        guard isValidAssetName(slot.name) else { return }
        if hasStash(slotName: slot.name, in: packageDir) { return }

        let assetsDir = packageDir.appendingPathComponent(".gizlet/assets", isDirectory: true)
        let sumsURL = assetsDir.appendingPathComponent("\(slot.name).CHECKSUMS")
        guard let sumsData = try? readRegularFileNoFollow(sumsURL, limit: maxChecksumsBytes),
              let sumsText = String(data: sumsData, encoding: .utf8),
              let parsed = try? parseStrictAssetChecksums(sumsText, context: "\(slot.name).CHECKSUMS") else {
            return
        }

        // Collect files owned by code CHECKSUMS and other hosted slots so we never stash them.
        var protected = Set<String>()
        if let codeData = try? readRegularFileNoFollow(packageDir.appendingPathComponent("CHECKSUMS"), limit: maxChecksumsBytes),
           let codeText = String(data: codeData, encoding: .utf8) {
            for line in codeText.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                if let sep = line.range(of: "  ") {
                    protected.insert(String(line[sep.upperBound...]).lowercased())
                }
            }
        }
        if let manifestData = try? readRegularFileNoFollow(packageDir.appendingPathComponent("manifest.json"), limit: 64 << 10),
           let manifest = try? Manifest.parse(manifestData) {
            for other in manifest.splitAssets where other.name != slot.name && other.download {
                let otherSumsURL = assetsDir.appendingPathComponent("\(other.name).CHECKSUMS")
                if let data = try? readRegularFileNoFollow(otherSumsURL, limit: maxChecksumsBytes),
                   let text = String(data: data, encoding: .utf8),
                   let otherParsed = try? parseStrictAssetChecksums(text, context: "\(other.name).CHECKSUMS") {
                    for rel in otherParsed.keys where rel != "asset.json" {
                        protected.insert(joinAssetMount(other.mount, rel).lowercased())
                    }
                }
            }
        }

        let stashDir = stashDirectory(slotName: slot.name, in: packageDir)
        let filesRoot = stashDir.appendingPathComponent("files", isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: stashDir.path) {
            try? fm.removeItem(at: stashDir)
        }
        try fm.createDirectory(at: filesRoot, withIntermediateDirectories: true)

        var movedFiles: [String] = []
        var removedDirs: [String] = []
        let pkgRoot = packageDir.standardizedFileURL.path + "/"

        do {
            for rel in parsed.keys.sorted() where rel != "asset.json" {
                let mounted = joinAssetMount(slot.mount, rel)
                guard relativePathProblem(mounted) == nil, !isGizletReservedPath(mounted),
                      !protected.contains(mounted.lowercased()) else { continue }
                guard try verifyNoSymlinkAncestors(relativePath: mounted, in: packageDir) else { continue }
                let src = packageDir.appendingPathComponent(mounted)
                guard src.standardizedFileURL.path.hasPrefix(pkgRoot) else { continue }
                var st = stat()
                guard lstat(src.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }

                let parentRel = (mounted as NSString).deletingLastPathComponent
                if !parentRel.isEmpty && parentRel != "." {
                    _ = try ensureRealDirectoryChain(relativePath: parentRel, in: filesRoot)
                }
                let dst = filesRoot.appendingPathComponent(mounted)
                guard rename(src.path, dst.path) == 0 else {
                    throw LocalAssetError.mountFailed("cannot stash hosted file \(mounted): \(String(cString: strerror(errno)))")
                }
                movedFiles.append(mounted)
                pruneEmptyParents(of: src, stoppingAt: packageDir)
            }

            let dirsURL = assetsDir.appendingPathComponent("\(slot.name).DIRS")
            if let dirsData = try? readRegularFileNoFollow(dirsURL, limit: maxChecksumsBytes),
               let dirsText = String(data: dirsData, encoding: .utf8) {
                let dirs = dirsText.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
                    .sorted { $0.count > $1.count }
                for rel in dirs where relativePathProblem(rel) == nil {
                    let mounted = joinAssetMount(slot.mount, rel)
                    guard !isGizletReservedPath(mounted),
                          (try? verifyNoSymlinkAncestors(relativePath: mounted, in: packageDir)) == true else { continue }
                    let target = packageDir.appendingPathComponent(mounted)
                    guard target.standardizedFileURL.path.hasPrefix(pkgRoot), isRealDirectory(target) else { continue }
                    if rmdir(target.path) == 0 {
                        removedDirs.append(mounted)
                        pruneEmptyParents(of: target, stoppingAt: packageDir)
                    }
                }
            }

            if !slot.mount.isEmpty {
                let mountURL = packageDir.appendingPathComponent(slot.mount, isDirectory: true)
                if isRealDirectory(mountURL), rmdir(mountURL.path) == 0 {
                    if !removedDirs.contains(slot.mount) { removedDirs.append(slot.mount) }
                    pruneEmptyParents(of: mountURL, stoppingAt: packageDir)
                }
            }

            let record = StashedHostedAsset(slot: slot.name, mount: slot.mount, files: movedFiles, dirs: removedDirs)
            try writeAtomically(JSONEncoder.sorted.encode(record), to: stashMetadataFile(slotName: slot.name, in: packageDir))
        } catch {
            // Rollback partially stashed files so hosted state stays intact on error.
            for mounted in movedFiles {
                let stashedSrc = filesRoot.appendingPathComponent(mounted)
                let parentRel = (mounted as NSString).deletingLastPathComponent
                if !parentRel.isEmpty && parentRel != "." {
                    _ = try? ensureRealDirectoryChain(relativePath: parentRel, in: packageDir)
                }
                let origDst = packageDir.appendingPathComponent(mounted)
                _ = rename(stashedSrc.path, origDst.path)
            }
            try? fm.removeItem(at: stashDir)
            throw error
        }
    }

    private static func restoreStashedHostedSlot(slotName: String, in packageDir: URL) throws {
        guard isValidAssetName(slotName) else { return }
        let metaURL = stashMetadataFile(slotName: slotName, in: packageDir)
        guard let data = try? readRegularFileNoFollow(metaURL, limit: maxChecksumsBytes),
              let stash = try? JSONDecoder().decode(StashedHostedAsset.self, from: data) else {
            return
        }
        let stashDir = stashDirectory(slotName: slotName, in: packageDir)
        let filesRoot = stashDir.appendingPathComponent("files", isDirectory: true)
        let pkgRoot = packageDir.standardizedFileURL.path + "/"

        for dirRel in stash.dirs.sorted(by: { $0.count < $1.count }) where relativePathProblem(dirRel) == nil && !isGizletReservedPath(dirRel) {
            _ = try ensureRealDirectoryChain(relativePath: dirRel, in: packageDir)
        }

        for mounted in stash.files {
            guard relativePathProblem(mounted) == nil, !isGizletReservedPath(mounted) else { continue }
            let src = filesRoot.appendingPathComponent(mounted)
            var srcStat = stat()
            guard lstat(src.path, &srcStat) == 0, (srcStat.st_mode & S_IFMT) == S_IFREG else { continue }
            let parentRel = (mounted as NSString).deletingLastPathComponent
            if !parentRel.isEmpty && parentRel != "." {
                _ = try ensureRealDirectoryChain(relativePath: parentRel, in: packageDir)
            }
            let dst = packageDir.appendingPathComponent(mounted)
            guard dst.standardizedFileURL.path.hasPrefix(pkgRoot) else { continue }
            var dstStat = stat()
            if lstat(dst.path, &dstStat) == 0 {
                let mode = dstStat.st_mode & S_IFMT
                if mode == S_IFLNK || mode == S_IFREG {
                    unlink(dst.path)
                } else {
                    throw LocalAssetError.mountFailed("cannot restore hosted file \(mounted): destination is not a file")
                }
            }
            guard rename(src.path, dst.path) == 0 else {
                throw LocalAssetError.mountFailed("cannot restore hosted file \(mounted): \(String(cString: strerror(errno)))")
            }
        }

        try? FileManager.default.removeItem(at: stashDir)
        let stashRoot = packageDir.appendingPathComponent(stashedSubdir, isDirectory: true)
        if isRealDirectory(stashRoot) {
            _ = rmdir(stashRoot.path)
        }
    }

    private static func mountRecordFile(slotName: String, in packageDir: URL) -> URL {
        packageDir.appendingPathComponent(mountsSubdir, isDirectory: true).appendingPathComponent("\(slotName).json")
    }

    private static func readMountRecord(at url: URL) -> ManagedAssetMount? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ManagedAssetMount.self, from: data)
    }

    private static func writeMountRecord(_ record: ManagedAssetMount, to url: URL) throws {
        try writeAtomically(JSONEncoder.sorted.encode(record), to: url)
    }

    private static func pruneEmptyParents(of item: URL, stoppingAt packageDir: URL) {
        pruneEmptyRealParents(of: item, stoppingAt: packageDir)
    }
}
