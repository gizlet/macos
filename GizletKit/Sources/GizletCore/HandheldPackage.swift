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

    /// Reads and checks `url` without unpacking it to disk.
    public static func inspect(_ url: URL, for card: CardTarget, expectedID: String? = nil) throws -> HandheldPackage {
        let zip: ZipArchive
        do {
            zip = try ZipArchive(url: url)
        } catch let error as PackageError {
            throw HandheldPackageProblem.invalid(error.detail)
        }
        do {
            let total = zip.entries.reduce(UInt64(0)) { $0 + $1.size }
            guard total <= AppLibrary.maxUnpackedBytes else { throw PackageError.invalid("larger than 8 GiB unpacked") }
            guard let manifestEntry = zip.entry(named: "manifest.json") else { throw PackageError.invalid("no manifest.json") }
            guard let checksumsEntry = zip.entry(named: "CHECKSUMS") else { throw PackageError.invalid("no CHECKSUMS") }
            let manifest = try Manifest.parse(zip.read(manifestEntry, limit: AppLibrary.maxManifestBytes))
            let listed = String(decoding: try zip.read(checksumsEntry, limit: AppLibrary.maxChecksumsBytes), as: UTF8.self)
            if let rootfs = manifest.rootfs, zip.entry(named: rootfs) == nil {
                throw PackageError.invalid("no rootfs file \(rootfs)")
            }
            if let payload = manifest.payload, zip.entry(named: payload) == nil {
                throw PackageError.invalid("no payload file \(payload)")
            }
            if let entry = manifest.nonEmptyEntry, manifest.kind != .runtime && manifest.payload == nil {
                guard zip.entry(named: entry) != nil else { throw PackageError.invalid("no entry file \(entry)") }
            }
            if let expectedID, manifest.id != expectedID { throw HandheldPackageProblem.id(expected: expectedID, found: manifest.id) }
            guard card.targets.contains(manifest.target) else { throw HandheldPackageProblem.target(manifest.target) }
            guard card.runs(target: manifest.target, tier: manifest.tier) else { throw HandheldPackageProblem.tier }
            var sums: [String: String] = [:]
            var unpacked: UInt64 = 0
            for entry in zip.entries {
                unpacked += entry.isDirectory ? 4096 : roundUpToBlock(entry.size)
                guard !entry.isDirectory else { continue }
                var hasher = SHA256()
                try zip.extract(entry) { hasher.update(bufferPointer: $0) }
                sums[entry.name] = hasher.finalize().hex
            }
            try verifyChecksums(listed, actual: sums)
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
            return HandheldPackage(url: url, manifest: manifest, size: size, sha256: try GizletCore.sha256(of: url), unpackedBytes: unpacked + 4096)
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
        }
    }
}
