import CryptoKit
import Foundation

/// What a handheld runs: its target triples and tier, from the card's
/// `device/info.json`, or an R36's when the card has none.
public struct CardTarget: Equatable, Sendable {
    public static let gnu = "aarch64-unknown-linux-gnu"
    public static let musl = "aarch64-unknown-linux-musl"
    /// The R36S and R36MAX2: glibc or static musl packages, `lite` tier.
    public static let r36 = CardTarget(targets: [gnu, musl], tier: "lite")

    public var targets: [String]
    public var tier: String

    public init(targets: [String], tier: String) {
        self.targets = targets
        self.tier = tier
    }

    public init(info: CardDeviceInfo?) {
        let targets = info?.targets?.filter { !$0.isEmpty } ?? []
        self.targets = targets.isEmpty ? Self.r36.targets : targets
        self.tier = info?.tier == "full" ? "full" : "lite"
    }

    /// The platform the Store is asked for this handheld's packages with.
    public var platform: Platform { Platform(targets: targets, tier: tier) }

    public func runs(target: String, tier: String) -> Bool {
        targets.contains(target) && (tier == "lite" || tier == self.tier)
    }
}

/// Why a package cannot go on the card, checked as the handheld's installer checks it.
public enum HandheldPackageProblem: Error, Equatable, LocalizedError {
    /// The zip, `manifest.json` or `CHECKSUMS` is wrong.
    case invalid(String)
    case target(String)
    case tier
    case id(expected: String, found: String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let detail): "Not a valid package: \(detail)"
        case .target(let target): "Built for \(target), which this handheld does not run"
        case .tier: "Needs a full-tier device"
        case .id(let expected, let found): "The package is \(found), not \(expected)"
        }
    }
}

/// A `.gzl` checked for a handheld: the zip rules, every file against
/// `CHECKSUMS`, the manifest, and its target, tier and ID.
public struct HandheldPackage: Equatable, Sendable {
    public var url: URL
    public var manifest: Manifest
    public var size: UInt64
    public var sha256: String
    /// What its files take once unpacked, in 4 KiB blocks.
    public var unpackedBytes: UInt64

    /// The name the Store gives the release asset, and the inbox gives the file:
    /// `<id>-<version>-<target>-<tier>.gzl`.
    public var inboxName: String { Self.fileName(id: manifest.id, version: manifest.version, target: manifest.target, tier: manifest.tier) }

    public static func fileName(id: String, version: String, target: String, tier: String) -> String {
        "\(id)-\(version)-\(target)-\(tier).gzl"
    }

    /// Reads and checks `url` without unpacking it to disk, optionally reporting monotonic `0...1` verification progress.
    public static func inspect(_ url: URL, for card: CardTarget, expectedID: String? = nil,
                               progress: (@Sendable (Double) -> Void)? = nil) throws -> HandheldPackage {
        let zip: ZipArchive
        do {
            zip = try ZipArchive(url: url)
        } catch let error as PackageError {
            throw HandheldPackageProblem.invalid(error.detail)
        }
        do {
            guard let manifestEntry = zip.entry(named: "manifest.json") else { throw PackageError.invalid("no manifest.json") }
            guard let checksumsEntry = zip.entry(named: "CHECKSUMS") else { throw PackageError.invalid("no CHECKSUMS") }
            let manifest = try Manifest.parse(zip.read(manifestEntry, limit: AppLibrary.maxManifestBytes))
            let total = zip.entries.reduce(UInt64(0)) { $0 + $1.size }
            if manifest.isSplit {
                guard zip.entries.count <= Manifest.maxCombinedEntries else {
                    throw PackageError.invalid("combined package has more than \(Manifest.maxCombinedEntries) files")
                }
                guard total <= Manifest.maxSplitUnpackedBytes else {
                    throw PackageError.invalid("combined package unpacks to more than 4 GiB")
                }
                for entry in zip.entries where isGizletReservedPath(entry.name) {
                    throw PackageError.invalid("package writes to reserved .gizlet/ directory at \(entry.name)")
                }
            } else {
                guard total <= AppLibrary.maxUnpackedBytes else { throw PackageError.invalid("larger than 8 GiB unpacked") }
            }
            let listed = String(decoding: try zip.read(checksumsEntry, limit: AppLibrary.maxChecksumsBytes), as: UTF8.self)
            if let rootfs = manifest.rootfs, zip.entry(named: rootfs) == nil {
                throw PackageError.invalid("no rootfs file \(rootfs)")
            }
            if let payload = manifest.payload, zip.entry(named: payload) == nil {
                throw PackageError.invalid("no payload file \(payload)")
            }
            if let entry = manifest.nonEmptyEntry, manifest.kind != .runtime && manifest.payload == nil {
                let hasRunner = !(manifest.runner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                let entryInLocal = manifest.effectiveSchema >= 5 && manifest.entryInLocalAsset(entry)
                if !(manifest.isSplit && hasRunner) && !entryInLocal {
                    guard zip.entry(named: entry) != nil else { throw PackageError.invalid("no entry file \(entry)") }
                }
            }
            if let expectedID, manifest.id != expectedID { throw HandheldPackageProblem.id(expected: expectedID, found: manifest.id) }
            guard card.targets.contains(manifest.target) else { throw HandheldPackageProblem.target(manifest.target) }
            guard card.runs(target: manifest.target, tier: manifest.tier) else { throw HandheldPackageProblem.tier }
            var sums: [String: String] = [:]
            var unpacked: UInt64 = 0
            let totalEntryBytes = max(total, 1)
            var hashedBytes: UInt64 = 0
            var nextReport: UInt64 = 256 << 10
            for entry in zip.entries {
                unpacked += entry.isDirectory ? 4096 : roundUpToBlock(entry.size)
                guard !entry.isDirectory else { continue }
                var hasher = SHA256()
                try zip.extract(entry) { buf in
                    hasher.update(bufferPointer: buf)
                    hashedBytes += UInt64(buf.count)
                    if let progress, hashedBytes >= nextReport {
                        progress(0.8 * min(1, Double(hashedBytes) / Double(totalEntryBytes)))
                        nextReport = hashedBytes + (256 << 10)
                    }
                }
                sums[entry.name] = hasher.finalize().hex
            }
            progress?(0.85)
            try verifyChecksums(listed, actual: sums)
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
            let outerSHA = try GizletCore.sha256(of: url)
            progress?(1.0)
            return HandheldPackage(url: url, manifest: manifest, size: size, sha256: outerSHA, unpackedBytes: unpacked + 4096)
        } catch let error as PackageError {
            throw HandheldPackageProblem.invalid(error.detail)
        }
    }
}

/// A verified `.gzla` companion asset pack (Schema 1) for a handheld package.
public struct HandheldAssetPack: Equatable, Sendable {
    public var url: URL
    public var metadata: AssetMetadata
    public var size: UInt64
    public var sha256: String
    /// What its mounted files (and `.gizlet/assets/<name>.CHECKSUMS`) take once unpacked, in 4 KiB blocks.
    public var unpackedBytes: UInt64
    public var rawUnpackedBytes: UInt64
    public var entryCount: Int

    /// Reads and checks a `.gzla` file against its declared `ManifestAsset` and app ID without unpacking to disk.
    public static func inspect(_ url: URL, expected: ManifestAsset, appID: String,
                               progress: (@Sendable (Double) -> Void)? = nil) throws -> HandheldAssetPack {
        guard expected.download, let expectedSize = expected.size, let expectedSHA = expected.sha256 else {
            throw HandheldPackageProblem.invalid("asset \(expected.name) is not a downloadable pack")
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else {
            throw HandheldPackageProblem.invalid("\(url.lastPathComponent) is not a regular file")
        }
        let size = (attributes?[.size] as? UInt64) ?? 0
        guard size > 0, size <= Manifest.maxAssetPackBytes, size == expectedSize else {
            throw HandheldPackageProblem.invalid("\(url.lastPathComponent) has the wrong size (\(size) bytes, expected \(expectedSize))")
        }
        let actualSHA = try GizletCore.sha256(of: url)
        guard actualSHA == expectedSHA else {
            throw HandheldPackageProblem.invalid("\(url.lastPathComponent) does not match its checksum")
        }
        progress?(0.3)
        let zip: ZipArchive
        do {
            zip = try ZipArchive(url: url)
        } catch let error as PackageError {
            throw HandheldPackageProblem.invalid(error.detail)
        }
        do {
            guard zip.entries.count <= Manifest.maxCombinedEntries else {
                throw PackageError.invalid("combined package has more than \(Manifest.maxCombinedEntries) files")
            }
            let rawUnpacked = zip.entries.reduce(UInt64(0)) { acc, entry in
                acc.addingReportingOverflow(entry.size).overflow ? UInt64.max : acc + entry.size
            }
            guard rawUnpacked <= Manifest.maxSplitUnpackedBytes else {
                throw PackageError.invalid("combined package unpacks to more than 4 GiB")
            }
            guard let metaEntry = zip.entry(named: "asset.json") else {
                throw PackageError.invalid("\(url.lastPathComponent) has no asset.json")
            }
            guard let checksumsEntry = zip.entry(named: "CHECKSUMS") else {
                throw PackageError.invalid("\(url.lastPathComponent) has no CHECKSUMS")
            }
            let metaBytes = try zip.read(metaEntry, limit: AppLibrary.maxManifestBytes)
            let meta = try AssetMetadata.parse(metaBytes)
            guard meta.id == appID else {
                throw PackageError.invalid("\(url.lastPathComponent) asset.json has id \(meta.id), expected \(appID)")
            }
            guard meta.name == expected.name else {
                throw PackageError.invalid("\(url.lastPathComponent) asset.json has name \(meta.name), expected \(expected.name)")
            }
            guard meta.mount == expected.mount else {
                throw PackageError.invalid("\(url.lastPathComponent) asset.json has mount \(meta.mount), expected \(expected.mount)")
            }
            let checksumsBytes = try zip.read(checksumsEntry, limit: AppLibrary.maxChecksumsBytes)
            guard let checksumsText = String(data: checksumsBytes, encoding: .utf8) else {
                throw PackageError.invalid("\(url.lastPathComponent) CHECKSUMS is not valid UTF-8")
            }
            let expectedHashes = try parseStrictAssetChecksums(checksumsText, context: url.lastPathComponent)
            var sums: [String: String] = [:]
            var unpacked: UInt64 = roundUpToBlock(UInt64(checksumsBytes.count))
            let totalEntryBytes = max(rawUnpacked, 1)
            var hashedBytes: UInt64 = 0
            var nextReport: UInt64 = 256 << 10
            for entry in zip.entries {
                if hasManifestBasename(entry.name) {
                    throw PackageError.invalid("\(url.lastPathComponent) contains forbidden manifest.json at \(entry.name)")
                }
                if isGizletReservedPath(entry.name) {
                    throw PackageError.invalid("\(url.lastPathComponent) writes to reserved .gizlet/ directory at \(entry.name)")
                }
                if entry.name != "asset.json" && entry.name != "CHECKSUMS" {
                    let mounted = joinAssetMount(expected.mount, entry.name)
                    if isGizletReservedPath(mounted) || hasManifestBasename(mounted) {
                        throw PackageError.invalid("\(url.lastPathComponent) mounts forbidden path \(mounted)")
                    }
                    unpacked += entry.isDirectory ? 4096 : roundUpToBlock(entry.size)
                }
                guard !entry.isDirectory else { continue }
                var hasher = SHA256()
                try zip.extract(entry) { buf in
                    hasher.update(bufferPointer: buf)
                    hashedBytes += UInt64(buf.count)
                    if let progress, hashedBytes >= nextReport {
                        progress(0.3 + 0.7 * min(1, Double(hashedBytes) / Double(totalEntryBytes)))
                        nextReport = hashedBytes + (256 << 10)
                    }
                }
                let actual = hasher.finalize().hex
                if entry.name != "CHECKSUMS" {
                    sums[entry.name] = actual
                }
            }
            progress?(1.0)
            guard Set(expectedHashes.keys) == Set(sums.keys) else {
                let missing = Set(sums.keys).subtracting(expectedHashes.keys).sorted().first
                if let missing {
                    throw PackageError.invalid("\(url.lastPathComponent): \(missing) is not listed in CHECKSUMS")
                }
                let extra = Set(expectedHashes.keys).subtracting(sums.keys).sorted().first ?? ""
                throw PackageError.invalid("\(url.lastPathComponent): \(extra) is listed in CHECKSUMS but missing")
            }
            for (path, digest) in sums where expectedHashes[path] != digest {
                throw PackageError.invalid("\(url.lastPathComponent): \(path) does not match its checksum")
            }
            return HandheldAssetPack(url: url, metadata: meta, size: size, sha256: actualSHA,
                                     unpackedBytes: unpacked, rawUnpackedBytes: rawUnpacked, entryCount: zip.entries.count)
        } catch let error as PackageError {
            throw HandheldPackageProblem.invalid(error.detail)
        }
    }

    /// Validates cross-package constraints across a Schema 4 `.gzl` and its available `.gzla` packs:
    /// combined 20,000 entries / 4 GiB limits, entry-level + file-vs-dir ancestor disjointness,
    /// and runner `entry` presence when all assets are supplied.
    public static func validateSplitBundle(code: HandheldPackage, assets: [String: HandheldAssetPack]) throws {
        guard code.manifest.isSplit else { return }
        do {
            let codeZip = try ZipArchive(url: code.url)
            var totalEntries = codeZip.entries.count
            var totalUnpacked = codeZip.entries.reduce(UInt64(0)) { $0 + $1.size }
            var claims = PackagePathClaims()
            var regularMounted = Set<String>()
            for entry in codeZip.entries {
                try claims.claim(entry.name, isDirectory: entry.isDirectory)
                if !entry.isDirectory { regularMounted.insert(foldPackagePath(entry.name)) }
            }
            for declared in code.manifest.localOnlyAssets where !declared.mount.isEmpty {
                try claims.claim(declared.mount, isDirectory: declared.kind == .dir)
            }
            var allHostedPresent = true
            for declared in code.manifest.hostedAssets {
                guard let pack = assets[declared.name] else {
                    if declared.required { allHostedPresent = false }
                    continue
                }
                totalEntries += pack.entryCount
                guard totalEntries <= Manifest.maxCombinedEntries else {
                    throw PackageError.invalid("combined package has more than \(Manifest.maxCombinedEntries) files")
                }
                let (nextUnpacked, overflow) = totalUnpacked.addingReportingOverflow(pack.rawUnpackedBytes)
                guard !overflow, nextUnpacked <= Manifest.maxSplitUnpackedBytes else {
                    throw PackageError.invalid("combined package unpacks to more than 4 GiB")
                }
                totalUnpacked = nextUnpacked
                let assetZip = try ZipArchive(url: pack.url)
                for entry in assetZip.entries where entry.name != "asset.json" && entry.name != "CHECKSUMS" {
                    let mounted = joinAssetMount(declared.mount, entry.name)
                    try claims.claim(mounted, isDirectory: entry.isDirectory)
                    if !entry.isDirectory { regularMounted.insert(foldPackagePath(mounted)) }
                }
            }
            if allHostedPresent, let entryRel = code.manifest.nonEmptyEntry,
               code.manifest.kind != .runtime && code.manifest.payload == nil {
                let entryInLocal = code.manifest.effectiveSchema >= 5 && code.manifest.entryInLocalAsset(entryRel)
                if !entryInLocal {
                    guard regularMounted.contains(foldPackagePath(entryRel)) else {
                        throw PackageError.invalid("no entry file \(entryRel)")
                    }
                }
            }
        } catch let error as PackageError {
            throw HandheldPackageProblem.invalid(error.detail)
        }
    }
}

extension PackageError {
    /// The message without the "Not a valid package" lead.
    var detail: String {
        switch self {
        case .invalid(let message), .unsupported(let message), .io(let message): message
        case .running(let id), .notInstalled(let id): id
        case .assetReuseInvalid(let name, let reason): "cannot reuse asset \(name): \(reason)"
        case .assetRequired(let name): "asset \(name) is required and cannot be removed"
        }
    }
}
