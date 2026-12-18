import CryptoKit
import Darwin
import Foundation

/// Where one declared `.gzla` asset pack comes from when installing a Schema 4 package.
public enum AssetPackSource: Equatable, Sendable {
    /// Unpack from a local `.gzla` archive (validated against `ManifestAsset.size` & `sha256`).
    case archive(URL)
    /// Reuse the already-installed copy under `device/packages/apps/<id>` via APFS `clonefile`
    /// after verifying every file against `.gizlet/assets/<name>.CHECKSUMS`.
    case reuse
}

/// An installed app.
public struct InstalledApp: Identifiable, Equatable, Sendable {
    public var id: String { manifest.id }
    public var directory: URL
    public var manifest: Manifest
    public var installedAt: Date
    let originRecord: AppOriginRecord

    public var entry: URL { directory.appendingPathComponent(manifest.nonEmptyEntry ?? "") }
    public var usesGameHost: Bool { manifest.nonEmptyEntry?.hasSuffix(".wasm") == true }
    public var icon: URL? { manifest.icon.map { directory.appendingPathComponent($0) } }
}

enum AppOriginRecord: Equatable, Sendable {
    case legacy
    case recorded(StoreOrigin?)

    private static let attribute = "io.gizlet.store-origin"
    private static let sizeLimit = 64 << 10

    static func read(from directory: URL) -> AppOriginRecord {
        switch bytes(from: directory) {
        case .none: .legacy
        case .some(let data): .recorded(data.flatMap { try? JSONDecoder().decode(StoreOrigin.self, from: $0) })
        }
    }

    /// The record's JSON object, with the fields this version does not know.
    static func fields(from directory: URL) -> [String: Any]? {
        guard case .some(.some(let data)) = bytes(from: directory) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// nil without the attribute; `.some(nil)` when it cannot be read.
    private static func bytes(from directory: URL) -> Data?? {
        let count = getxattr(directory.path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        if count == -1 && errno == ENOATTR { return .none }
        guard count > 0, count <= sizeLimit else { return .some(nil) }
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { buffer in
            getxattr(directory.path, attribute, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW)
        }
        return .some(read == count ? data : nil)
    }

    /// Writes `origin`, keeping the fields of `previous` (the record it replaces)
    /// that this version does not know, so a newer Launcher's additions survive.
    static func write(_ origin: StoreOrigin?, to directory: URL, keeping previous: [String: Any]? = nil) throws {
        var data = try JSONEncoder().encode(origin)
        if origin != nil, var merged = previous {
            for key in StoreOrigin.CodingKeys.allCases { merged.removeValue(forKey: key.rawValue) }
            if !merged.isEmpty, let known = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                merged.merge(known) { $1 }
                data = try JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys])
            }
        }
        guard data.count <= sizeLimit else { throw PackageError.invalid("the app source record is too large") }
        try data.withUnsafeBytes { buffer in
            guard setxattr(directory.path, attribute, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }
}

/// The apps installed under `device/packages/apps`, shared by every profile.
/// Installing unpacks beside the installed version and swaps folders only when
/// the package is complete; uninstalling leaves every profile's saves.
public final class AppLibrary: @unchecked Sendable {
    public static let maxManifestBytes: UInt64 = 64 << 10
    public static let maxChecksumsBytes: UInt64 = 4 << 20
    public static let maxUnpackedBytes: UInt64 = 8 << 30

    public let root: DataRoot
    public let platform: Platform
    private let lock = NSLock()

    public init(root: DataRoot, platform: Platform = .current) {
        self.root = root
        self.platform = platform
    }

    /// Installed apps by name. Folders without a readable manifest, and staging leftovers, are skipped.
    public func list() -> [InstalledApp] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.apps.path) else { return [] }
        return names.filter { isValidAppID($0) }.compactMap { load($0) }.sorted {
            $0.manifest.name.localizedStandardCompare($1.manifest.name) == .orderedAscending
        }
    }

    public func app(_ id: String) -> InstalledApp? {
        isValidAppID(id) ? load(id) : nil
    }

    private func load(_ id: String) -> InstalledApp? {
        let directory = root.apps.appendingPathComponent(id, isDirectory: true)
        let manifestURL = directory.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL), let manifest = try? Manifest.parse(data), manifest.id == id else {
            return nil
        }
        let date = (try? manifestURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return InstalledApp(directory: directory, manifest: manifest, installedAt: date, originRecord: AppOriginRecord.read(from: directory))
    }

    /// Reads a package's manifest without unpacking it.
    public func peek(_ package: URL) throws -> Manifest {
        try Self.readManifest(of: package)
    }

    /// Reads and checks the manifest of any package, for any target, without unpacking it.
    public static func readManifest(of package: URL) throws -> Manifest {
        let zip = try ZipArchive(url: package)
        guard let entry = zip.entry(named: "manifest.json") else { throw PackageError.invalid("no manifest.json") }
        return try Manifest.parse(zip.read(entry, limit: Self.maxManifestBytes))
    }

    /// Why this Mac cannot install a package with `manifest`; nil when it can.
    public func compatibilityProblem(_ manifest: Manifest) -> String? {
        if manifest.kind == .service {
            return "\(manifest.name) is a background service; services run on Gizlet OS handhelds"
        }
        if manifest.kind == .runtime {
            return "\(manifest.name) is a shared runtime; runtimes run on Gizlet OS handhelds"
        }
        if manifest.runner != nil || manifest.rootfs != nil || manifest.payload != nil || manifest.nonEmptyEntry == nil {
            return "\(manifest.name) requires Gizlet OS handheld runtimes"
        }
        if !platform.runs(target: manifest.target, tier: manifest.tier) {
            return "\(manifest.name) is built for \(manifest.target) (\(manifest.tier)); this Mac runs \(platform.targets.joined(separator: ", "))"
        }
        return nil
    }

    /// Installs or updates the app in `package`, after checking its zip
    /// directory, every file against `CHECKSUMS`, its manifest and that this
    /// Mac runs its entry. For Schema 4 split packages without explicit `assets`,
    /// sibling `<id>-assets-<name>.gzla` files beside `package` (or verified
    /// already-installed assets) are used automatically. `expectedID` guards a
    /// Store install against a package that names another app. `isRunning`
    /// refuses to replace an app that is open.
    @discardableResult
    public func install(_ package: URL, expectedID: String? = nil, isRunning: (String) -> Bool = { _ in false }) throws -> InstalledApp {
        try install(package, assets: nil, expectedID: expectedID, origin: nil, isRunning: isRunning)
    }

    /// Sorted names of hosted `.gzla` asset slots currently installed on disk under `.gizlet/assets/<name>.CHECKSUMS`.
    public func installedHostedAssets(of id: String) -> [String] {
        guard isValidAppID(id) else { return [] }
        let dir = root.apps.appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent(".gizlet/assets", isDirectory: true)
        guard isRealDirectory(dir), let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return []
        }
        return names.compactMap { name -> String? in
            guard name.hasSuffix(".CHECKSUMS") else { return nil }
            let stem = String(name.dropLast(".CHECKSUMS".count))
            guard isValidAssetName(stem) else { return nil }
            let fileURL = dir.appendingPathComponent(name)
            var st = stat()
            guard lstat(fileURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
            return stem
        }.sorted()
    }

    /// Installs or updates a package with explicit `.gzla` asset sources (archive paths or reuse).
    @discardableResult
    public func install(_ package: URL, assets: [String: AssetPackSource], locallyBoundSlots: Set<String> = [],
                        expectedID: String? = nil, isRunning: (String) -> Bool = { _ in false }) throws -> InstalledApp {
        try install(package, assets: assets, locallyBoundSlots: locallyBoundSlots, expectedID: expectedID, origin: nil, isRunning: isRunning)
    }

    /// Whether the currently installed copy of `id` holds a verified, intact copy
    /// of `asset` that can be zero-copy cloned on update (0 B download).
    public func canReuseAsset(id: String, asset: ManifestAsset) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (try? verifyReusableAsset(id: id, declared: asset)) != nil
    }

    func install(_ package: URL, assets: [String: AssetPackSource]? = nil, locallyBoundSlots: Set<String> = [],
                 expectedID: String?, origin: StoreOrigin?, keeping previous: [String: Any]? = nil,
                 isRunning: (String) -> Bool) throws -> InstalledApp {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try fm.ensureDirectory(root.apps)
        let staging = root.apps.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let manifest = try unpack(package, assets: assets, locallyBoundSlots: locallyBoundSlots, into: staging)
        if let expectedID, manifest.id != expectedID {
            throw PackageError.invalid("the package is \(manifest.id), not \(expectedID)")
        }
        if let problem = compatibilityProblem(manifest) { throw PackageError.unsupported(problem) }
        guard let entryRel = manifest.nonEmptyEntry else {
            throw PackageError.unsupported("\(manifest.name) requires Gizlet OS handheld runtimes")
        }
        let entry = staging.appendingPathComponent(entryRel)
        let format = ExecutableFormat.of(entry)
        if entryRel.hasSuffix(".wasm") {
            guard format == .hostedGame, try entry.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max <= 4 << 20 else {
                throw PackageError.unsupported("Invalid hosted game module")
            }
        } else if format == .hostedGame {
            throw PackageError.unsupported("A hosted game entry must end in .wasm")
        }
        switch format {
        case .hostedGame:
            break
        case .script:
            break
        case .machO(let cpuTypes):
            guard let wanted = Platform.cpuType(of: manifest.target), cpuTypes.contains(wanted) else {
                throw PackageError.unsupported("\(entryRel) is not an executable for \(manifest.target)")
            }
        case .other:
            throw PackageError.unsupported("\(entryRel) is not a macOS executable")
        }
        if isRunning(manifest.id) { throw PackageError.running(manifest.id) }
        try AppOriginRecord.write(origin, to: staging, keeping: previous)

        let destination = root.apps.appendingPathComponent(manifest.id, isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            AssetMounter.unmountAll(in: destination)
            _ = try fm.replaceItemAt(destination, withItemAt: staging, options: [.usingNewMetadataOnly])
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.appendingPathComponent("manifest.json").path)
        guard let installed = load(manifest.id) else { throw PackageError.io("\(manifest.id) did not install") }
        reconcileAssetRulesAfterInstall(installed)
        return installed
    }

    /// Rewrites where an installed app came from, in place, keeping the fields of
    /// `previous` this version does not know.
    func setOrigin(_ origin: StoreOrigin, for id: String, keeping previous: [String: Any]?) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let app = load(id) else { throw PackageError.notInstalled(id) }
        try AppOriginRecord.write(origin, to: app.directory, keeping: previous)
    }

    /// Removes an installed app. Profiles keep their `apps/<id>/` folders.
    /// Safely unmounts any managed local symlinks/clones first; never touches original disk files.
    public func uninstall(_ id: String, isRunning: (String) -> Bool = { _ in false }) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let app = load(id) else { throw PackageError.notInstalled(id) }
        if isRunning(id) { throw PackageError.running(id) }
        AssetMounter.unmountAll(in: app.directory)
        let fm = FileManager.default
        let doomed = root.apps.appendingPathComponent(".removing-\(UUID().uuidString)", isDirectory: true)
        try fm.moveItem(at: app.directory, to: doomed)
        try? fm.removeItem(at: doomed)
        reconcileAssetRulesAfterUninstall(id)
    }

    private func reconcileAssetRulesAfterInstall(_ installed: InstalledApp) {
        guard let result = try? AssetRulesCache(root: root).upsertInstalledRules(for: installed) else { return }
        if result.migratedFromLegacy {
            var keepIDs = AssetRulesCache.installedPackageIDs(in: root)
            keepIDs.insert(installed.id)
            for entry in result.rules.entries { keepIDs.insert(entry.id) }
            _ = try? LocalAssetStore(root: root).pruneIndex(keepingAppIDs: keepIDs)
        }
    }

    private func reconcileAssetRulesAfterUninstall(_ id: String) {
        guard let result = try? AssetRulesCache(root: root).removeInstalledRules(for: id) else { return }
        if result.migratedFromLegacy {
            var keepIDs = AssetRulesCache.installedPackageIDs(in: root)
            for entry in result.rules.entries { keepIDs.insert(entry.id) }
            _ = try? LocalAssetStore(root: root).pruneIndex(keepingAppIDs: keepIDs)
        } else if !result.rules.entries.contains(where: { $0.id == id }) {
            _ = try? LocalAssetStore(root: root).pruneIndex(removingAppID: id)
        }
    }

    /// Installs or replaces a single hosted (`download = true`) `.gzla` DLC pack into an already-installed app.
    public func installAsset(_ gzlaURL: URL, name: String, for id: String,
                             isRunning: (String) -> Bool = { _ in false }) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let app = load(id) else { throw PackageError.notInstalled(id) }
        if isRunning(id) { throw PackageError.running(id) }
        guard let declared = app.manifest.splitAssets.first(where: { $0.name == name }) else {
            throw PackageError.invalid("unknown asset \(name)")
        }
        guard declared.download, let expectedSize = declared.size, let expectedSHA = declared.sha256 else {
            throw PackageError.invalid("asset \(name) is not a downloadable asset pack")
        }

        // Unmount all managed local symlinks/clones (including empty-mount or ancestor local mounts)
        // and restore any stashed hosted slots before mutating files in `app.directory`.
        AssetMounter.unmountAll(in: app.directory)

        // Build existing path claims from code CHECKSUMS, other installed hosted assets, and download=false mounts.
        var claims = PackagePathClaims()
        var totalEntries = 0
        var totalUnpacked: UInt64 = 0
        if let codeSumsData = try? readRegularFileNoFollow(app.directory.appendingPathComponent("CHECKSUMS"), limit: Self.maxChecksumsBytes),
           let codeSumsText = String(data: codeSumsData, encoding: .utf8) {
            for line in codeSumsText.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                if let sep = line.range(of: "  ") {
                    let rel = String(line[sep.upperBound...])
                    try claims.claim(rel, isDirectory: false)
                    totalEntries += 1
                    var st = stat()
                    if lstat(app.directory.appendingPathComponent(rel).path, &st) == 0 {
                        totalUnpacked += UInt64(max(0, st.st_size))
                    }
                }
            }
        }
        for other in app.manifest.splitAssets where other.name != name {
            if !other.download && !other.mount.isEmpty {
                try claims.claimReservedLocalMount(other.mount, kind: other.kind)
                continue
            }
            let otherSumsURL = app.directory.appendingPathComponent(".gizlet/assets/\(other.name).CHECKSUMS")
            if let data = try? readRegularFileNoFollow(otherSumsURL, limit: Self.maxChecksumsBytes),
               let text = String(data: data, encoding: .utf8),
               let parsed = try? parseStrictAssetChecksums(text, context: "\(other.name).CHECKSUMS") {
                for rel in parsed.keys where rel != "asset.json" {
                    let mounted = joinAssetMount(other.mount, rel)
                    try claims.claim(mounted, isDirectory: false)
                    totalEntries += 1
                    var st = stat()
                    if lstat(app.directory.appendingPathComponent(mounted).path, &st) == 0 {
                        totalUnpacked += UInt64(max(0, st.st_size))
                    }
                }
            }
        }

        // Validate and extract into a temporary staging folder inside the same volume first.
        let fm = FileManager.default
        let staging = root.apps.appendingPathComponent(".asset-staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }

        try unpackAssetArchive(gzlaURL, declared: declared, appID: id, into: staging,
                               claims: &claims, totalEntries: &totalEntries, totalUnpacked: &totalUnpacked)

        // Move staged asset files into `app.directory` (zero-copy same-volume rename).
        let stagedSumsURL = staging.appendingPathComponent(".gizlet/assets/\(name).CHECKSUMS")
        let stagedDirsURL = staging.appendingPathComponent(".gizlet/assets/\(name).DIRS")
        let stagedSumsBytes = try Data(contentsOf: stagedSumsURL)
        let stagedDirsBytes = (try? Data(contentsOf: stagedDirsURL)) ?? Data()
        let newHashes = try parseStrictAssetChecksums(String(decoding: stagedSumsBytes, as: UTF8.self), context: "\(name).CHECKSUMS")
        let newDirList = String(decoding: stagedDirsBytes, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }

        // Pre-validate every ancestor and destination component without following symlinks BEFORE deleting previous files.
        if !declared.mount.isEmpty {
            try verifyNoSymlinkChain(relativePath: declared.mount, in: app.directory, leafMustBeDirectory: true)
        }
        for rel in newDirList {
            let mounted = joinAssetMount(declared.mount, rel)
            try verifyNoSymlinkChain(relativePath: mounted, in: app.directory, leafMustBeDirectory: true)
        }
        for rel in newHashes.keys.sorted() where rel != "asset.json" {
            let mounted = joinAssetMount(declared.mount, rel)
            try verifyNoSymlinkChain(relativePath: mounted, in: app.directory, leafMustBeDirectory: false)
        }

        // Remove any previously installed files of this same slot before placing new ones.
        try removeAssetFilesLocked(declared: declared, in: app.directory, codeAndOtherPaths: [])

        if !declared.mount.isEmpty {
            _ = try ensureRealDirectoryChain(relativePath: declared.mount, in: app.directory)
        }
        for rel in newDirList {
            let mounted = joinAssetMount(declared.mount, rel)
            _ = try ensureRealDirectoryChain(relativePath: mounted, in: app.directory)
        }
        for rel in newHashes.keys.sorted() where rel != "asset.json" {
            let mounted = joinAssetMount(declared.mount, rel)
            let src = staging.appendingPathComponent(mounted)
            let parentRel = (mounted as NSString).deletingLastPathComponent
            if !parentRel.isEmpty && parentRel != "." {
                _ = try ensureRealDirectoryChain(relativePath: parentRel, in: app.directory)
            }
            let dst = app.directory.appendingPathComponent(mounted)
            var dstStat = stat()
            if lstat(dst.path, &dstStat) == 0 {
                guard (dstStat.st_mode & S_IFMT) == S_IFREG else {
                    throw PackageError.invalid("refusing to overwrite non-regular file or symlink at \(mounted)")
                }
                guard unlink(dst.path) == 0 else {
                    throw PackageError.io("cannot replace \(mounted): \(String(cString: strerror(errno)))")
                }
            }
            guard rename(src.path, dst.path) == 0 else {
                throw PackageError.io("cannot move \(mounted): \(String(cString: strerror(errno)))")
            }
        }
        try writeArchivedAssetChecksums(stagedSumsBytes, dirs: stagedDirsBytes, name: name, into: app.directory)

        // Update StoreOrigin.assets in xattr if this app came from the Store.
        if case .recorded(var origin?) = AppOriginRecord.read(from: app.directory) {
            let previousFields = AppOriginRecord.fields(from: app.directory)
            var originAssets = origin.assets ?? []
            originAssets.removeAll { $0.name == name }
            originAssets.append(ManifestAsset(name: name, mount: declared.mount, size: expectedSize, sha256: expectedSHA))
            let order = Dictionary(uniqueKeysWithValues: app.manifest.splitAssets.enumerated().map { ($1.name, $0) })
            originAssets.sort { (order[$0.name] ?? Int.max) < (order[$1.name] ?? Int.max) }
            origin.assets = originAssets
            try AppOriginRecord.write(origin, to: app.directory, keeping: previousFields)
        }
    }

    /// Removes an optional (`required = false`, `download = true`) hosted DLC from an installed app
    /// using `.gizlet/assets/<name>.CHECKSUMS`, keeping the base app, other assets, and all saves intact.
    public func removeAsset(named name: String, from id: String,
                            isRunning: (String) -> Bool = { _ in false }) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let app = load(id) else { throw PackageError.notInstalled(id) }
        if isRunning(id) { throw PackageError.running(id) }
        guard let declared = app.manifest.splitAssets.first(where: { $0.name == name }) else {
            throw PackageError.invalid("unknown asset \(name)")
        }
        guard declared.download else {
            throw PackageError.invalid("asset \(name) is a local asset, not a downloadable pack")
        }
        guard !declared.required else {
            throw PackageError.assetRequired(name)
        }

        // Unmount all managed local symlinks/clones and restore any stashed hosted files before removing files.
        AssetMounter.unmountAll(in: app.directory)

        // Collect protected paths from code CHECKSUMS and other installed hosted assets so we never delete them.
        var protectedPaths = Set<String>()
        if let codeSumsData = try? readRegularFileNoFollow(app.directory.appendingPathComponent("CHECKSUMS"), limit: Self.maxChecksumsBytes),
           let codeSumsText = String(data: codeSumsData, encoding: .utf8) {
            for line in codeSumsText.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                if let sep = line.range(of: "  ") {
                    protectedPaths.insert(foldPackagePath(String(line[sep.upperBound...])))
                }
            }
        }
        for other in app.manifest.splitAssets where other.name != name && other.download {
            let otherSumsURL = app.directory.appendingPathComponent(".gizlet/assets/\(other.name).CHECKSUMS")
            if let data = try? readRegularFileNoFollow(otherSumsURL, limit: Self.maxChecksumsBytes),
               let text = String(data: data, encoding: .utf8),
               let parsed = try? parseStrictAssetChecksums(text, context: "\(other.name).CHECKSUMS") {
                for rel in parsed.keys where rel != "asset.json" {
                    protectedPaths.insert(foldPackagePath(joinAssetMount(other.mount, rel)))
                }
            }
        }

        try removeAssetFilesLocked(declared: declared, in: app.directory, codeAndOtherPaths: protectedPaths)

        // Update StoreOrigin.assets once removal succeeded cleanly.
        if case .recorded(var origin?) = AppOriginRecord.read(from: app.directory) {
            let previousFields = AppOriginRecord.fields(from: app.directory)
            if var originAssets = origin.assets {
                originAssets.removeAll { $0.name == name }
                origin.assets = originAssets.isEmpty ? nil : originAssets
                try AppOriginRecord.write(origin, to: app.directory, keeping: previousFields)
            }
        }
    }

    private func removeAssetFilesLocked(declared: ManifestAsset, in appDir: URL, codeAndOtherPaths: Set<String>) throws {
        let assetsDir = appDir.appendingPathComponent(".gizlet/assets", isDirectory: true)
        let sumsURL = assetsDir.appendingPathComponent("\(declared.name).CHECKSUMS")
        let dirsURL = assetsDir.appendingPathComponent("\(declared.name).DIRS")
        let fm = FileManager.default

        if let sumsData = try? readRegularFileNoFollow(sumsURL, limit: Self.maxChecksumsBytes),
           let sumsText = String(data: sumsData, encoding: .utf8) {
            let parsed = try parseStrictAssetChecksums(sumsText, context: "\(declared.name).CHECKSUMS")
            let appRoot = appDir.standardizedFileURL.path + "/"
            var verifiedTargets: [URL] = []
            for rel in parsed.keys.sorted() where rel != "asset.json" {
                let mounted = joinAssetMount(declared.mount, rel)
                guard !isGizletReservedPath(mounted), !hasManifestBasename(mounted) else {
                    throw PackageError.invalid("forbidden path \(mounted) in \(declared.name).CHECKSUMS")
                }
                guard !codeAndOtherPaths.contains(foldPackagePath(mounted)) else {
                    throw PackageError.invalid("\(mounted) is owned by another package")
                }
                guard try verifyNoSymlinkAncestors(relativePath: mounted, in: appDir) else { continue }
                let target = appDir.appendingPathComponent(mounted)
                guard target.standardizedFileURL.path.hasPrefix(appRoot) else {
                    throw PackageError.invalid("\(mounted) escapes package directory")
                }
                verifiedTargets.append(target)
            }
            for target in verifiedTargets {
                var st = stat()
                if lstat(target.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
                    unlink(target.path)
                    pruneEmptyAssetParents(of: target, stoppingAt: appDir)
                }
            }
        }

        if let dirsData = try? readRegularFileNoFollow(dirsURL, limit: Self.maxChecksumsBytes),
           let dirsText = String(data: dirsData, encoding: .utf8) {
            let appRoot = appDir.standardizedFileURL.path + "/"
            let dirs = dirsText.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
                .sorted { $0.count > $1.count } // deepest first
            for rel in dirs where relativePathProblem(rel) == nil {
                let mounted = joinAssetMount(declared.mount, rel)
                guard try verifyNoSymlinkAncestors(relativePath: mounted, in: appDir) else { continue }
                let target = appDir.appendingPathComponent(mounted)
                guard target.standardizedFileURL.path.hasPrefix(appRoot), isRealDirectory(target) else { continue }
                if rmdir(target.path) == 0 {
                    pruneEmptyAssetParents(of: target, stoppingAt: appDir)
                }
            }
        }

        try? fm.removeItem(at: sumsURL)
        try? fm.removeItem(at: dirsURL)
    }

    private func pruneEmptyAssetParents(of item: URL, stoppingAt appDir: URL) {
        pruneEmptyRealParents(of: item, stoppingAt: appDir)
    }

    /// Removes staging folders a crash left behind.
    public func sweep() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.apps.path)) ?? []
            where name.hasPrefix(".staging-") || name.hasPrefix(".removing-") || name.hasPrefix(".asset-staging-") {
            try? fm.removeItem(at: root.apps.appendingPathComponent(name))
        }
    }

    /// Extracts `package` (and any Schema 4/5 `.gzla` asset packs) into the new folder
    /// `destination`, checks every file against `CHECKSUMS` and returns its manifest.
    func unpack(_ package: URL, assets: [String: AssetPackSource]? = nil, locallyBoundSlots: Set<String> = [],
                into destination: URL) throws -> Manifest {
        let zip = try ZipArchive(url: package)
        guard let manifestEntry = zip.entry(named: "manifest.json") else { throw PackageError.invalid("no manifest.json") }
        guard manifestEntry.size <= Self.maxManifestBytes else { throw PackageError.invalid("manifest.json is larger than 64 KiB") }
        guard let checksumsEntry = zip.entry(named: "CHECKSUMS") else { throw PackageError.invalid("no CHECKSUMS") }
        guard checksumsEntry.size <= Self.maxChecksumsBytes else { throw PackageError.invalid("CHECKSUMS is larger than 4 MiB") }

        let manifest = try Manifest.parse(zip.read(manifestEntry, limit: Self.maxManifestBytes))
        let codeTotal = zip.entries.reduce(UInt64(0)) { $0 + $1.size }
        if manifest.isSplit {
            guard zip.entries.count <= Manifest.maxCombinedEntries else {
                throw PackageError.invalid("combined package has more than \(Manifest.maxCombinedEntries) files")
            }
            guard codeTotal <= Manifest.maxSplitUnpackedBytes else {
                throw PackageError.invalid("combined package unpacks to more than 4 GiB")
            }
            for entry in zip.entries where isGizletReservedPath(entry.name) {
                throw PackageError.invalid("package writes to reserved .gizlet/ directory at \(entry.name)")
            }
        } else {
            guard codeTotal <= Self.maxUnpackedBytes else { throw PackageError.invalid("larger than 8 GiB unpacked") }
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        var sums: [String: String] = [:]
        var codeRegularFiles = Set<String>()
        var pathClaims = PackagePathClaims()
        for entry in zip.entries {
            if manifest.isSplit {
                try pathClaims.claim(entry.name, isDirectory: entry.isDirectory)
            }
            let path = destination.appendingPathComponent(entry.name, isDirectory: entry.isDirectory)
            // Names are canonical and relative, but the resolved path must still stay inside.
            guard path.standardizedFileURL.path.hasPrefix(destination.standardizedFileURL.path + "/") else {
                throw PackageError.invalid("\(entry.name) is outside the package")
            }
            if entry.isDirectory {
                try fm.createDirectory(at: path, withIntermediateDirectories: true)
                continue
            }
            codeRegularFiles.insert(foldPackagePath(entry.name))
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: entry.isExecutable ? 0o755 : 0o644]) else {
                throw PackageError.io("cannot create \(entry.name)")
            }
            let out = try FileHandle(forWritingTo: path)
            var hasher = SHA256()
            do {
                try zip.extract(entry) { piece in
                    hasher.update(bufferPointer: piece)
                    try out.write(contentsOf: Data(piece))
                }
                try out.close()
            } catch {
                try? out.close()
                throw error
            }
            sums[entry.name] = hasher.finalize().hex
        }

        let listed = String(decoding: try Data(contentsOf: destination.appendingPathComponent("CHECKSUMS")), as: UTF8.self)
        try verifyChecksums(listed, actual: sums)

        var totalEntries = zip.entries.count
        var totalUnpacked = codeTotal

        if manifest.isSplit {
            // Reserve non-empty download=false mounts so neither code nor .gzla writes into them.
            for slot in manifest.splitAssets where !slot.download && !slot.mount.isEmpty {
                try pathClaims.claimReservedLocalMount(slot.mount, kind: slot.kind)
            }
            if let explicit = assets {
                let byName = Dictionary(uniqueKeysWithValues: manifest.splitAssets.map { ($0.name, $0) })
                for key in explicit.keys.sorted() {
                    guard let declared = byName[key] else {
                        throw PackageError.invalid("unexpected asset pack \(key)")
                    }
                    guard declared.download else {
                        throw PackageError.invalid("asset \(key) has download = false and does not take a .gzla pack")
                    }
                }
                if manifest.effectiveSchema == 4 {
                    let declaredNames = Set(manifest.splitAssets.map(\.name))
                    if let missing = declaredNames.subtracting(explicit.keys).sorted().first {
                        throw PackageError.invalid("missing asset pack \(missing)")
                    }
                } else {
                    for slot in manifest.requiredHostedAssets where explicit[slot.name] == nil && !locallyBoundSlots.contains(slot.name) {
                        throw PackageError.invalid("missing asset pack \(slot.name)")
                    }
                }
            }
            let siblingFolder = package.deletingLastPathComponent()
            for asset in manifest.splitAssets where asset.download {
                let source: AssetPackSource?
                if let explicit = assets {
                    source = explicit[asset.name]
                } else {
                    let sibling = siblingFolder.appendingPathComponent(assetPackFileName(id: manifest.id, name: asset.name))
                    if fm.fileExists(atPath: sibling.path) {
                        source = .archive(sibling)
                    } else if (try? verifyReusableAsset(id: manifest.id, declared: asset)) != nil {
                        source = .reuse
                    } else if manifest.effectiveSchema == 4 || (asset.required && !locallyBoundSlots.contains(asset.name)) {
                        throw PackageError.invalid("missing asset pack \(assetPackFileName(id: manifest.id, name: asset.name))")
                    } else {
                        source = nil
                    }
                }
                guard let source else { continue }
                switch source {
                case .archive(let gzlaURL):
                    try unpackAssetArchive(gzlaURL, declared: asset, appID: manifest.id, into: destination,
                                           claims: &pathClaims, totalEntries: &totalEntries, totalUnpacked: &totalUnpacked)
                case .reuse:
                    try reuseInstalledAsset(declared: asset, appID: manifest.id, into: destination,
                                            claims: &pathClaims, totalEntries: &totalEntries, totalUnpacked: &totalUnpacked)
                }
            }
            if let rootfs = manifest.rootfs, !codeRegularFiles.contains(foldPackagePath(rootfs)) {
                throw PackageError.invalid("rootfs \(rootfs) must be inside the code package")
            }
            if let payload = manifest.payload, !codeRegularFiles.contains(foldPackagePath(payload)) {
                throw PackageError.invalid("payload \(payload) must be inside the code package")
            }
        } else if let explicit = assets, !explicit.isEmpty {
            throw PackageError.invalid("unexpected asset packs for non-split package")
        }

        if let entryRel = manifest.nonEmptyEntry, manifest.kind != .runtime && manifest.payload == nil {
            let hasRunner = !(manifest.runner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if manifest.isSplit && !hasRunner && !codeRegularFiles.contains(foldPackagePath(entryRel)) {
                throw PackageError.invalid("native entry \(entryRel) must be inside the code package")
            }
            let entry = destination.appendingPathComponent(entryRel)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: entry.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
            } else if !(hasRunner && manifest.effectiveSchema >= 5 && manifest.entryInLocalAsset(entryRel)) {
                throw PackageError.invalid("no entry file \(entryRel)")
            }
        } else if manifest.kind == .app && (manifest.runner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) && manifest.payload == nil {
            throw PackageError.invalid("missing entry")
        }
        return manifest
    }

    private func unpackAssetArchive(_ gzlaURL: URL, declared: ManifestAsset, appID: String, into destination: URL,
                                    claims: inout PackagePathClaims, totalEntries: inout Int, totalUnpacked: inout UInt64) throws {
        guard declared.download, let expectedSize = declared.size, let expectedSHA = declared.sha256 else {
            throw PackageError.invalid("asset \(declared.name) is not a downloadable asset pack")
        }
        var st = stat()
        guard lstat(gzlaURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) is not a regular file")
        }
        let actualSize = UInt64(st.st_size)
        guard actualSize > 0, actualSize <= Manifest.maxAssetPackBytes, actualSize == expectedSize else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) has the wrong size (\(actualSize) bytes, expected \(expectedSize))")
        }
        let actualDigest = try sha256RegularNoFollow(gzlaURL)
        guard actualDigest.sha256 == expectedSHA else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) does not match its checksum")
        }

        let zip = try ZipArchive(url: gzlaURL)
        let nextEntries = totalEntries + zip.entries.count
        guard nextEntries <= Manifest.maxCombinedEntries else {
            throw PackageError.invalid("combined package has more than \(Manifest.maxCombinedEntries) files")
        }
        let packUnpacked = zip.entries.reduce(UInt64(0)) { acc, entry in
            acc.addingReportingOverflow(entry.size).overflow ? UInt64.max : acc + entry.size
        }
        let (nextUnpacked, overflow) = totalUnpacked.addingReportingOverflow(packUnpacked)
        guard !overflow, nextUnpacked <= Manifest.maxSplitUnpackedBytes else {
            throw PackageError.invalid("combined package unpacks to more than 4 GiB")
        }

        guard let assetMetaEntry = zip.entry(named: "asset.json") else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) has no asset.json")
        }
        guard assetMetaEntry.size <= Self.maxManifestBytes else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) asset.json is larger than 64 KiB")
        }
        guard let checksumsEntry = zip.entry(named: "CHECKSUMS") else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) has no CHECKSUMS")
        }
        guard checksumsEntry.size <= Self.maxChecksumsBytes else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) CHECKSUMS is larger than 4 MiB")
        }

        let assetMetaBytes = try zip.read(assetMetaEntry, limit: Self.maxManifestBytes)
        let meta = try AssetMetadata.parse(assetMetaBytes)
        guard meta.id == appID else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) asset.json has id \(meta.id), expected \(appID)")
        }
        guard meta.name == declared.name else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) asset.json has name \(meta.name), expected \(declared.name)")
        }
        guard meta.mount == declared.mount else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) asset.json has mount \(meta.mount), expected \(declared.mount)")
        }

        let checksumsBytes = try zip.read(checksumsEntry, limit: Self.maxChecksumsBytes)
        guard let checksumsText = String(data: checksumsBytes, encoding: .utf8) else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent) CHECKSUMS is not valid UTF-8")
        }
        let expectedHashes = try parseStrictAssetChecksums(checksumsText, context: gzlaURL.lastPathComponent)

        var regularNames = Set<String>()
        for entry in zip.entries {
            if hasManifestBasename(entry.name) {
                throw PackageError.invalid("\(gzlaURL.lastPathComponent) contains forbidden manifest.json at \(entry.name)")
            }
            if isGizletReservedPath(entry.name) {
                throw PackageError.invalid("\(gzlaURL.lastPathComponent) writes to reserved .gizlet/ directory at \(entry.name)")
            }
            if !entry.isDirectory && entry.name != "CHECKSUMS" {
                regularNames.insert(entry.name)
            }
            if entry.name == "asset.json" || entry.name == "CHECKSUMS" {
                continue
            }
            let mounted = joinAssetMount(declared.mount, entry.name)
            if isGizletReservedPath(mounted) || hasManifestBasename(mounted) {
                throw PackageError.invalid("\(gzlaURL.lastPathComponent) mounts forbidden path \(mounted)")
            }
            try claims.claim(mounted, isDirectory: entry.isDirectory)
        }

        // Exact 1:1 coverage between CHECKSUMS and regular files (including asset.json, excluding CHECKSUMS).
        guard Set(expectedHashes.keys) == regularNames else {
            let missingInChecksums = regularNames.subtracting(expectedHashes.keys).sorted()
            if let first = missingInChecksums.first {
                throw PackageError.invalid("\(gzlaURL.lastPathComponent): \(first) is not listed in CHECKSUMS")
            }
            let missingInZip = Set(expectedHashes.keys).subtracting(regularNames).sorted()
            throw PackageError.invalid("\(gzlaURL.lastPathComponent): \(missingInZip.first ?? "") is listed in CHECKSUMS but missing")
        }
        let assetMetaHash = SHA256.hash(data: assetMetaBytes).hex
        guard expectedHashes["asset.json"] == assetMetaHash else {
            throw PackageError.invalid("\(gzlaURL.lastPathComponent): asset.json does not match its checksum")
        }

        let fm = FileManager.default
        let destRoot = destination.standardizedFileURL.path + "/"
        var explicitDirs = Set<String>()
        for entry in zip.entries {
            if entry.name == "asset.json" || entry.name == "CHECKSUMS" { continue }
            let mounted = joinAssetMount(declared.mount, entry.name)
            let path = destination.appendingPathComponent(mounted, isDirectory: entry.isDirectory)
            guard path.standardizedFileURL.path.hasPrefix(destRoot) else {
                throw PackageError.invalid("\(mounted) is outside the package")
            }
            if entry.isDirectory {
                explicitDirs.insert(entry.name)
                try fm.createDirectory(at: path, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: path.path, contents: nil, attributes: [.posixPermissions: entry.isExecutable ? 0o755 : 0o644]) else {
                throw PackageError.io("cannot create \(mounted)")
            }
            let out = try FileHandle(forWritingTo: path)
            var hasher = SHA256()
            do {
                try zip.extract(entry) { piece in
                    hasher.update(bufferPointer: piece)
                    try out.write(contentsOf: Data(piece))
                }
                try out.close()
            } catch {
                try? out.close()
                throw error
            }
            let actual = hasher.finalize().hex
            guard expectedHashes[entry.name] == actual else {
                throw PackageError.invalid("\(gzlaURL.lastPathComponent): \(entry.name) does not match its checksum")
            }
        }

        let sortedDirs = explicitDirs.sorted()
        let dirsBytes = Data((sortedDirs.isEmpty ? "" : sortedDirs.joined(separator: "\n") + "\n").utf8)
        try writeArchivedAssetChecksums(checksumsBytes, dirs: dirsBytes, name: declared.name, into: destination)
        totalEntries = nextEntries
        totalUnpacked = nextUnpacked
    }

    private struct VerifiedReusableAsset {
        struct FileEntry {
            var mounted: String
            var isExecutable: Bool
        }
        var checksumsBytes: Data
        var dirsBytes: Data
        var files: [FileEntry]
        var directories: [String]
        var entryCount: Int
        var totalBytes: UInt64
    }

    private func verifyReusableAsset(id: String, declared: ManifestAsset) throws -> VerifiedReusableAsset {
        func fail(_ reason: String) -> PackageError {
            .assetReuseInvalid(name: declared.name, reason: reason)
        }
        let oldDir = root.apps.appendingPathComponent(id, isDirectory: true)
        var st = stat()
        guard lstat(oldDir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw fail("installed package folder is missing")
        }
        let oldManifestURL = oldDir.appendingPathComponent("manifest.json")
        let oldManifestData: Data
        do {
            oldManifestData = try readRegularFileNoFollow(oldManifestURL, limit: Self.maxManifestBytes)
        } catch {
            throw fail("installed manifest.json cannot be read")
        }
        guard declared.download, declared.size != nil, declared.sha256 != nil else {
            throw fail("asset \(declared.name) is not a hosted pack")
        }
        guard let oldManifest = try? Manifest.parse(oldManifestData),
              oldManifest.id == id,
              oldManifest.effectiveSchema == 4 || oldManifest.effectiveSchema == 5,
              oldManifest.splitAssets.contains(where: { $0.matchesHostedPack(declared) }) else {
            throw fail("installed manifest does not match asset \(declared.name)")
        }
        if case .recorded(let oldOrigin?) = AppOriginRecord.read(from: oldDir),
           let originAssets = oldOrigin.assets,
           !originAssets.contains(where: { $0.matchesHostedPack(declared) }) {
            throw fail("installed origin does not match asset \(declared.name)")
        }

        let gizletDir = oldDir.appendingPathComponent(".gizlet", isDirectory: true)
        let assetsDir = gizletDir.appendingPathComponent("assets", isDirectory: true)
        guard isRealDirectory(gizletDir), isRealDirectory(assetsDir) else {
            throw fail("missing .gizlet/assets directory")
        }
        guard !AssetMounter.hasStash(slotName: declared.name, in: oldDir) else {
            throw fail("asset \(declared.name) is currently overridden by a local mount")
        }
        let sumsURL = assetsDir.appendingPathComponent("\(declared.name).CHECKSUMS")
        let checksumsBytes: Data
        do {
            checksumsBytes = try readRegularFileNoFollow(sumsURL, limit: Self.maxChecksumsBytes)
        } catch {
            throw fail("missing or unreadable .gizlet/assets/\(declared.name).CHECKSUMS")
        }
        guard let checksumsText = String(data: checksumsBytes, encoding: .utf8) else {
            throw fail(".gizlet/assets/\(declared.name).CHECKSUMS is not valid UTF-8")
        }
        let expectedHashes: [String: String]
        do {
            expectedHashes = try parseStrictAssetChecksums(checksumsText, context: "\(declared.name).CHECKSUMS")
        } catch let error as PackageError {
            throw fail(error.localizedDescription)
        }
        guard expectedHashes["asset.json"] != nil else {
            throw fail("CHECKSUMS does not list asset.json")
        }

        var files: [VerifiedReusableAsset.FileEntry] = []
        var totalBytes = UInt64(checksumsBytes.count)
        for (rel, expectedSum) in expectedHashes.sorted(by: { $0.key < $1.key }) {
            if rel == "asset.json" { continue }
            let mounted = joinAssetMount(declared.mount, rel)
            if isGizletReservedPath(mounted) || hasManifestBasename(mounted) {
                throw fail("forbidden mounted path \(mounted) in CHECKSUMS")
            }
            // Walk every path component with lstat so symlinks are never traversed.
            let components = mounted.split(separator: "/").map(String.init)
            var current = oldDir
            for component in components.dropLast() {
                current = current.appendingPathComponent(component, isDirectory: true)
                guard isRealDirectory(current) else {
                    throw fail("invalid or symlinked directory along \(mounted)")
                }
            }
            current = current.appendingPathComponent(components.last ?? "")
            let verified: RegularFileDigest
            do {
                verified = try sha256RegularNoFollow(current)
            } catch {
                throw fail("missing or non-regular file \(mounted)")
            }
            guard verified.sha256 == expectedSum else {
                throw fail("\(mounted) failed SHA-256 verification")
            }
            let (nextBytes, overflow) = totalBytes.addingReportingOverflow(verified.size)
            guard !overflow, nextBytes <= Manifest.maxSplitUnpackedBytes else {
                throw fail("reused asset exceeds 4 GiB limit")
            }
            totalBytes = nextBytes
            guard files.count < Manifest.maxCombinedEntries else {
                throw fail("reused asset exceeds \(Manifest.maxCombinedEntries) entries")
            }
            files.append(.init(mounted: mounted, isExecutable: verified.isExecutable))
        }

        // Read and verify explicit directory entries persisted alongside CHECKSUMS in `.gizlet/assets/<name>.DIRS`,
        // so empty asset directories (e.g. `cache/`) are preserved across code-only updates.
        let dirsURL = assetsDir.appendingPathComponent("\(declared.name).DIRS")
        let dirsBytes: Data
        do {
            dirsBytes = try readRegularFileNoFollow(dirsURL, limit: Self.maxChecksumsBytes)
        } catch {
            throw fail("missing or unreadable .gizlet/assets/\(declared.name).DIRS")
        }
        guard let dirsText = String(data: dirsBytes, encoding: .utf8) else {
            throw fail(".gizlet/assets/\(declared.name).DIRS is not valid UTF-8")
        }
        var directories: [String] = []
        var seenDirs = Set<String>()
        for rawLine in dirsText.split(whereSeparator: \.isNewline) {
            let rel = String(rawLine)
            if rel.isEmpty { continue }
            guard relativePathProblem(rel) == nil else {
                throw fail("invalid directory entry \(rel) in \(declared.name).DIRS")
            }
            let mounted = joinAssetMount(declared.mount, rel)
            if isGizletReservedPath(mounted) || hasManifestBasename(mounted) {
                throw fail("forbidden mounted directory \(mounted) in \(declared.name).DIRS")
            }
            guard seenDirs.insert(foldPackagePath(mounted)).inserted else { continue }
            var current = oldDir
            for component in mounted.split(separator: "/").map(String.init) {
                current = current.appendingPathComponent(component, isDirectory: true)
                guard isRealDirectory(current) else {
                    throw fail("missing or non-directory \(mounted)")
                }
            }
            guard files.count + directories.count < Manifest.maxCombinedEntries else {
                throw fail("reused asset exceeds \(Manifest.maxCombinedEntries) entries")
            }
            directories.append(mounted)
        }

        // When this asset owns a non-empty mount without an ancestor or equal sibling mount,
        // reject any unexpected extra files or symlinks under `<oldDir>/<mount>` (allowing files
        // owned by code `.gzl` CHECKSUMS and strict child mounts of other declared assets).
        if !declared.mount.isEmpty {
            let foldedMount = foldPackagePath(declared.mount)
            let mountPrefix = foldedMount + "/"
            let sharedWithAncestorOrSame = oldManifest.splitAssets.contains { other in
                guard other.name != declared.name else { return false }
                if other.mount.isEmpty { return true }
                let otherFolded = foldPackagePath(other.mount)
                return otherFolded == foldedMount || foldedMount.hasPrefix(otherFolded + "/")
            }
            if !sharedWithAncestorOrSame {
                let childMounts = oldManifest.splitAssets
                    .filter { $0.name != declared.name }
                    .map { foldPackagePath($0.mount) }
                    .filter { $0.hasPrefix(mountPrefix) }
                var allowedFiles = Set(files.map { foldPackagePath($0.mounted) })
                if let codeSumsData = try? readRegularFileNoFollow(oldDir.appendingPathComponent("CHECKSUMS"), limit: Self.maxChecksumsBytes),
                   let codeSumsText = String(data: codeSumsData, encoding: .utf8) {
                    for line in codeSumsText.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                        if let sep = line.range(of: "  ") {
                            allowedFiles.insert(foldPackagePath(String(line[sep.upperBound...])))
                        }
                    }
                }
                var mountURL = oldDir
                var mountExists = true
                for part in declared.mount.split(separator: "/").map(String.init) {
                    mountURL = mountURL.appendingPathComponent(part, isDirectory: true)
                    var partStat = stat()
                    if lstat(mountURL.path, &partStat) == 0 {
                        guard (partStat.st_mode & S_IFMT) == S_IFDIR else {
                            throw fail("invalid or symlinked directory along \(declared.mount)")
                        }
                    } else if errno == ENOENT {
                        mountExists = false
                        break
                    } else {
                        throw fail("cannot inspect \(declared.mount)")
                    }
                }
                if mountExists {
                    try checkNoExtraUnderMount(mountURL, relativePrefix: declared.mount,
                                               allowedFiles: allowedFiles, childMounts: childMounts,
                                               assetName: declared.name)
                }
            }
        }

        return VerifiedReusableAsset(checksumsBytes: checksumsBytes, dirsBytes: dirsBytes,
                                     files: files, directories: directories,
                                     entryCount: files.count + directories.count + 2, totalBytes: totalBytes)
    }

    private func checkNoExtraUnderMount(_ directory: URL, relativePrefix: String, allowedFiles: Set<String>,
                                        childMounts: [String], assetName: String) throws {
        func fail(_ reason: String) -> PackageError {
            .assetReuseInvalid(name: assetName, reason: reason)
        }
        guard isRealDirectory(directory) else {
            throw fail("\(relativePrefix) is not a directory")
        }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            throw fail("cannot read \(relativePrefix)")
        }
        for name in names {
            let childRel = "\(relativePrefix)/\(name)"
            let childFolded = foldPackagePath(childRel)
            if childMounts.contains(childFolded) { continue }
            let childURL = directory.appendingPathComponent(name)
            var st = stat()
            guard lstat(childURL.path, &st) == 0 else {
                throw fail("cannot inspect \(childRel)")
            }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK {
                throw fail("unexpected symlink \(childRel) under mount")
            } else if type == S_IFDIR {
                try checkNoExtraUnderMount(childURL, relativePrefix: childRel,
                                           allowedFiles: allowedFiles, childMounts: childMounts,
                                           assetName: assetName)
            } else if type == S_IFREG {
                if !allowedFiles.contains(childFolded) {
                    throw fail("unexpected extra file \(childRel) under mount")
                }
            } else {
                throw fail("unexpected special entry \(childRel) under mount")
            }
        }
    }

    private func reuseInstalledAsset(declared: ManifestAsset, appID: String, into destination: URL,
                                     claims: inout PackagePathClaims, totalEntries: inout Int, totalUnpacked: inout UInt64) throws {
        let verified = try verifyReusableAsset(id: appID, declared: declared)
        let nextEntries = totalEntries + verified.entryCount
        guard nextEntries <= Manifest.maxCombinedEntries else {
            throw PackageError.invalid("combined package has more than \(Manifest.maxCombinedEntries) files")
        }
        let (nextUnpacked, overflow) = totalUnpacked.addingReportingOverflow(verified.totalBytes)
        guard !overflow, nextUnpacked <= Manifest.maxSplitUnpackedBytes else {
            throw PackageError.invalid("combined package unpacks to more than 4 GiB")
        }
        for dir in verified.directories {
            try claims.claim(dir, isDirectory: true)
        }
        for file in verified.files {
            try claims.claim(file.mounted, isDirectory: false)
        }

        let oldDir = root.apps.appendingPathComponent(appID, isDirectory: true)
        let fm = FileManager.default
        let destRoot = destination.standardizedFileURL.path + "/"
        for dir in verified.directories {
            let dstDir = destination.appendingPathComponent(dir, isDirectory: true)
            guard dstDir.standardizedFileURL.path.hasPrefix(destRoot) else {
                throw PackageError.invalid("\(dir) is outside the package")
            }
            try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        }
        for file in verified.files {
            let src = oldDir.appendingPathComponent(file.mounted)
            let dst = destination.appendingPathComponent(file.mounted)
            guard dst.standardizedFileURL.path.hasPrefix(destRoot) else {
                throw PackageError.invalid("\(file.mounted) is outside the package")
            }
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try cloneOrCopyRegularFile(from: src, to: dst, isExecutable: file.isExecutable)
        }
        try writeArchivedAssetChecksums(verified.checksumsBytes, dirs: verified.dirsBytes, name: declared.name, into: destination)
        totalEntries = nextEntries
        totalUnpacked = nextUnpacked
    }

    private func writeArchivedAssetChecksums(_ data: Data, dirs: Data, name: String, into destination: URL) throws {
        let dir = destination.appendingPathComponent(".gizlet/assets", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sumsPath = dir.appendingPathComponent("\(name).CHECKSUMS")
        try data.write(to: sumsPath, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sumsPath.path)
        let dirsPath = dir.appendingPathComponent("\(name).DIRS")
        try dirs.write(to: dirsPath, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dirsPath.path)
    }
}

/// Tracks regular file and directory claims across code `.gzl` and all mounted `.gzla` packs
/// (folded with `foldPackagePath`) to enforce entry-level disjointness and forbid file-vs-directory
/// ancestor collisions while allowing nested mounts and shared directories.
struct PackagePathClaims {
    private var files = Set<String>()
    private var directories = Set<String>()
    private var reservedLocalDirs = Set<String>()

    mutating func claimReservedLocalMount(_ mount: String, kind: AssetKind) throws {
        guard !mount.isEmpty else { return }
        let folded = foldPackagePath(mount)
        switch kind {
        case .file:
            try claim(mount, isDirectory: false)
        case .dir:
            if files.contains(folded) || directories.contains(folded) {
                throw PackageError.invalid("local asset mount \(mount) conflicts with package files")
            }
            var ancestor = Substring(folded)
            while let slash = ancestor.lastIndex(of: "/") {
                ancestor = ancestor[..<slash]
                if files.contains(String(ancestor)) {
                    throw PackageError.invalid("local asset mount \(mount) conflicts with package file \(ancestor)")
                }
            }
            let prefix = folded + "/"
            if files.contains(where: { $0.hasPrefix(prefix) }) || directories.contains(where: { $0.hasPrefix(prefix) }) {
                throw PackageError.invalid("package files conflict with local asset mount \(mount)")
            }
            reservedLocalDirs.insert(folded)
        }
    }

    mutating func claim(_ path: String, isDirectory: Bool) throws {
        let folded = foldPackagePath(path)
        for reserved in reservedLocalDirs {
            if folded == reserved || folded.hasPrefix(reserved + "/") {
                throw PackageError.invalid("\(path) conflicts with local asset mount \(reserved)")
            }
        }
        var ancestor = Substring(folded)
        while let slash = ancestor.lastIndex(of: "/") {
            ancestor = ancestor[..<slash]
            let parent = String(ancestor)
            if files.contains(parent) {
                throw PackageError.invalid("\(parent) is both a file and a folder")
            }
            directories.insert(parent)
        }
        if isDirectory {
            if files.contains(folded) {
                throw PackageError.invalid("\(path) is both a file and a folder")
            }
            directories.insert(folded)
        } else {
            if files.contains(folded) {
                throw PackageError.invalid("\(path) appears in more than one package")
            }
            if directories.contains(folded) {
                throw PackageError.invalid("\(path) is both a file and a folder")
            }
            if reservedLocalDirs.contains(where: { $0.hasPrefix(folded + "/") }) {
                throw PackageError.invalid("\(path) conflicts with local asset mount")
            }
            files.insert(folded)
        }
    }
}

private struct RegularFileDigest {
    var sha256: String
    var size: UInt64
    var isExecutable: Bool
}

func isRealDirectory(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
}

/// Validates every strict ancestor directory of `relativePath` under `rootDir` via `lstat`,
/// throwing if any existing ancestor is a symlink or non-directory. Returns `false` if an ancestor does not exist.
func verifyNoSymlinkAncestors(relativePath: String, in rootDir: URL) throws -> Bool {
    guard relativePathProblem(relativePath) == nil else {
        throw PackageError.invalid("invalid relative path \(relativePath)")
    }
    let components = relativePath.split(separator: "/").map(String.init)
    guard components.count > 1 else { return true }
    var current = rootDir
    var seen: [String] = []
    for part in components.dropLast() {
        seen.append(part)
        current = current.appendingPathComponent(part, isDirectory: true)
        var st = stat()
        if lstat(current.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw PackageError.invalid("refusing to traverse symlink or non-directory \(seen.joined(separator: "/"))")
            }
        } else if errno == ENOENT {
            return false
        } else {
            throw PackageError.io("cannot inspect \(seen.joined(separator: "/")): \(String(cString: strerror(errno)))")
        }
    }
    return true
}

/// Validates every existing component along `relativePath` under `rootDir` via `lstat`, refusing symlinks at
/// any ancestor or leaf (and refusing non-directories for ancestors, or for the leaf when `leafMustBeDirectory` is true).
func verifyNoSymlinkChain(relativePath: String, in rootDir: URL, leafMustBeDirectory: Bool) throws {
    guard relativePathProblem(relativePath) == nil else {
        throw PackageError.invalid("invalid relative path \(relativePath)")
    }
    let components = relativePath.split(separator: "/").map(String.init)
    var current = rootDir
    var seen: [String] = []
    for (idx, part) in components.enumerated() {
        seen.append(part)
        let isLeaf = idx == components.count - 1
        current = current.appendingPathComponent(part, isDirectory: !isLeaf || leafMustBeDirectory)
        var st = stat()
        if lstat(current.path, &st) == 0 {
            let mode = st.st_mode & S_IFMT
            if !isLeaf || leafMustBeDirectory {
                guard mode == S_IFDIR else {
                    throw PackageError.invalid("refusing to traverse symlink or non-directory \(seen.joined(separator: "/"))")
                }
            } else {
                guard mode == S_IFREG else {
                    throw PackageError.invalid("refusing to overwrite symlink or non-regular file \(seen.joined(separator: "/"))")
                }
            }
        } else if errno == ENOENT {
            return
        } else {
            throw PackageError.io("cannot inspect \(seen.joined(separator: "/")): \(String(cString: strerror(errno)))")
        }
    }
}

/// Ensures every component of `relativePath` under `rootDir` exists as a real (non-symlink) directory.
func ensureRealDirectoryChain(relativePath: String, in rootDir: URL) throws -> URL {
    guard !relativePath.isEmpty else { return rootDir }
    guard relativePathProblem(relativePath) == nil else {
        throw PackageError.invalid("invalid directory path \(relativePath)")
    }
    var current = rootDir
    var seen: [String] = []
    for part in relativePath.split(separator: "/").map(String.init) {
        seen.append(part)
        current = current.appendingPathComponent(part, isDirectory: true)
        var st = stat()
        if lstat(current.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw PackageError.invalid("refusing to traverse symlink or non-directory \(seen.joined(separator: "/"))")
            }
        } else if errno == ENOENT {
            if mkdir(current.path, 0o755) != 0 && errno != EEXIST {
                throw PackageError.io("cannot create directory \(seen.joined(separator: "/")): \(String(cString: strerror(errno)))")
            }
            guard isRealDirectory(current) else {
                throw PackageError.invalid("refusing to traverse symlink or non-directory \(seen.joined(separator: "/"))")
            }
        } else {
            throw PackageError.io("cannot inspect \(seen.joined(separator: "/")): \(String(cString: strerror(errno)))")
        }
    }
    return current
}

/// Prunes empty real directories upward from `item`'s parent, stopping before `stopDir` or `.gizlet`,
/// using `lstat` + `rmdir(2)` so symlinks and non-empty directories are never touched.
func pruneEmptyRealParents(of item: URL, stoppingAt stopDir: URL) {
    let stopPath = stopDir.standardizedFileURL.path
    var parent = item.deletingLastPathComponent().standardizedFileURL
    while parent.path.hasPrefix(stopPath + "/") {
        if parent.lastPathComponent == ".gizlet" { break }
        guard isRealDirectory(parent) else { break }
        guard rmdir(parent.path) == 0 else { break }
        parent = parent.deletingLastPathComponent().standardizedFileURL
    }
}

func readRegularFileNoFollow(_ url: URL, limit: UInt64) throws -> Data {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
        throw PackageError.invalid("\(url.lastPathComponent) is not a regular file")
    }
    guard UInt64(st.st_size) <= limit else {
        throw PackageError.invalid("\(url.lastPathComponent) is too large")
    }
    var data = Data()
    data.reserveCapacity(Int(st.st_size))
    var buffer = [UInt8](repeating: 0, count: 64 << 10)
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n == 0 { break }
        if n < 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if UInt64(data.count + n) > limit {
            throw PackageError.invalid("\(url.lastPathComponent) is too large")
        }
        data.append(buffer, count: n)
    }
    return data
}

private func sha256RegularNoFollow(_ url: URL) throws -> RegularFileDigest {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
        throw PackageError.invalid("\(url.lastPathComponent) is not a regular file")
    }
    var hasher = SHA256()
    var buffer = [UInt8](repeating: 0, count: 64 << 10)
    var total: UInt64 = 0
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n == 0 { break }
        if n < 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        buffer.withUnsafeBytes { raw in
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: n))
        }
        total += UInt64(n)
    }
    return RegularFileDigest(sha256: hasher.finalize().hex, size: total, isExecutable: (st.st_mode & 0o111) != 0)
}

/// Zero-copy APFS clone via `clonefile(src, dst, CLONE_NOFOLLOW)`, falling back to a regular
/// byte copy when cloning is unsupported (e.g. cross-device `EXDEV` or non-APFS volume).
func cloneOrCopyRegularFile(from src: URL, to dst: URL, isExecutable: Bool) throws {
    let mode: mode_t = isExecutable ? 0o755 : 0o644
    if clonefile(src.path, dst.path, UInt32(CLONE_NOFOLLOW)) == 0 {
        _ = chmod(dst.path, mode)
        return
    }
    let cloneErr = errno
    let shouldFallback = [EXDEV, ENOTSUP, EOPNOTSUPP, ENOSYS, EACCES, EPERM, EINVAL].contains(cloneErr)
    guard shouldFallback else {
        throw PackageError.io("cannot clone \(src.lastPathComponent): \(String(cString: strerror(cloneErr)))")
    }
    let srcFD = open(src.path, O_RDONLY | O_NOFOLLOW)
    guard srcFD >= 0 else {
        throw PackageError.io("cannot open \(src.lastPathComponent): \(String(cString: strerror(errno)))")
    }
    defer { close(srcFD) }
    var st = stat()
    guard fstat(srcFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
        throw PackageError.io("\(src.lastPathComponent) is not a regular file")
    }
    let dstFD = open(dst.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
    guard dstFD >= 0 else {
        throw PackageError.io("cannot create \(dst.lastPathComponent): \(String(cString: strerror(errno)))")
    }
    defer { close(dstFD) }
    var buffer = [UInt8](repeating: 0, count: 64 << 10)
    while true {
        let n = read(srcFD, &buffer, buffer.count)
        if n == 0 { break }
        if n < 0 {
            if errno == EINTR { continue }
            throw PackageError.io("cannot read \(src.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        var written = 0
        while written < n {
            let w = buffer.withUnsafeBytes { raw in
                write(dstFD, raw.baseAddress!.advanced(by: written), n - written)
            }
            if w < 0 {
                if errno == EINTR { continue }
                throw PackageError.io("cannot write \(dst.lastPathComponent): \(String(cString: strerror(errno)))")
            }
            written += w
        }
    }
    _ = fchmod(dstFD, mode)
}

/// Strictly parses a `.gzla` `CHECKSUMS` file (`<64-hex-lower>  <relpath>`).
func parseStrictAssetChecksums(_ text: String, context: String) throws -> [String: String] {
    var result: [String: String] = [:]
    var seenFolded = Set<String>()
    for line in text.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
        guard let separator = line.range(of: "  ") else {
            throw PackageError.invalid("\(context): bad CHECKSUMS line \(line)")
        }
        let sum = String(line[..<separator.lowerBound])
        let path = String(line[separator.upperBound...])
        guard isSHA256Hex(sum) else {
            throw PackageError.invalid("\(context): invalid sha256 digest \(sum) in CHECKSUMS")
        }
        if let problem = relativePathProblem(path) {
            throw PackageError.invalid("\(context): CHECKSUMS path \(path) \(problem)")
        }
        if hasManifestBasename(path) || isGizletReservedPath(path) || path == "CHECKSUMS" {
            throw PackageError.invalid("\(context): forbidden path \(path) in CHECKSUMS")
        }
        guard seenFolded.insert(foldPackagePath(path)).inserted else {
            throw PackageError.invalid("\(context): \(path) is listed twice in CHECKSUMS")
        }
        result[path] = sum
    }
    return result
}

/// Checks a package's files against its `CHECKSUMS` (`<sha256>  <path>` lines):
/// every file but `CHECKSUMS` listed once, with its digest. `actual` maps each
/// file's path to its SHA-256.
func verifyChecksums(_ listed: String, actual: [String: String]) throws {
    var sums = actual
    sums.removeValue(forKey: "CHECKSUMS")
    var unchecked = sums
    for line in listed.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
        guard let separator = line.range(of: "  ") else { throw PackageError.invalid("bad CHECKSUMS line \(line)") }
        let sum = line[..<separator.lowerBound].lowercased()
        let path = String(line[separator.upperBound...])
        if let digest = unchecked.removeValue(forKey: path) {
            guard digest == sum else { throw PackageError.invalid("\(path) does not match its checksum") }
        } else if sums[path] != nil {
            throw PackageError.invalid("\(path) is listed twice in CHECKSUMS")
        } else {
            throw PackageError.invalid("\(path) is listed in CHECKSUMS but missing")
        }
    }
    if let path = unchecked.keys.sorted().first { throw PackageError.invalid("\(path) is not listed in CHECKSUMS") }
}
