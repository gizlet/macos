import Foundation

/// A build being uploaded: what `POST H/builds` + `PUT H/builds/{n}/packages` reserved,
/// the local file (and optional zero-copy target version for `.gzl` packages) of each
/// missing blob, the per-build `upload_token`, and the parts sent so far. Kept in
/// `publish.json` after every part, so an interrupted upload resumes where it stopped
/// across restarts until the build expires (24 hours).
public struct PendingUpload: Codable, Equatable, Sendable {
    public struct Blob: Codable, Equatable, Sendable {
        public var sha256: String
        /// Final uploaded size (the patched ZIP size when `targetVersion != nil`).
        public var size: UInt64
        /// Original on-disk size when `targetVersion != nil`, to detect mid-upload edits.
        public var sourceSize: UInt64?
        public var parts: Int
        public var file: String
        /// `gizlet-os`, `windows`, `macos`, `web`, `assets` for `.gzla` packs, or `files` for store art.
        public var platform: String
        /// Non-nil for `.gzl` packages whose `manifest.json` + `CHECKSUMS` are zero-copy patched to this version.
        public var targetVersion: String?
        /// Resolved Schema 4 assets stamped into `manifest.json` during zero-copy patching (for resumable uploads).
        public var resolvedAssets: [ManifestAsset]?
        /// The source file's modification date when it was prepared; a file changed since is refused.
        public var modified: Date
        public var done: [Int]

        enum CodingKeys: String, CodingKey {
            case sha256, size, parts, file, platform, modified, done
            case sourceSize = "source_size"
            case targetVersion = "target_version"
            case resolvedAssets = "resolved_assets"
        }

        public init(sha256: String, size: UInt64, sourceSize: UInt64? = nil, parts: Int, file: String, platform: String,
                    targetVersion: String? = nil, resolvedAssets: [ManifestAsset]? = nil, modified: Date, done: [Int] = []) {
            self.sha256 = sha256
            self.size = size
            self.sourceSize = sourceSize
            self.parts = parts
            self.file = file
            self.platform = platform
            self.targetVersion = targetVersion
            self.resolvedAssets = resolvedAssets?.isEmpty == true ? nil : resolvedAssets
            self.modified = modified
            self.done = done
        }

        public var isWhole: Bool { Set(done).isSuperset(of: 1...max(parts, 1)) }

        /// The bytes of the parts sent.
        public func sentBytes(partSize: UInt64) -> UInt64 {
            Set(done).reduce(0) { $0 + UInt64(PartPlan.range(part: $1, size: size, partSize: partSize).count) }
        }
    }

    /// A local `.gzl` package saved with a Step 1 build reservation until Step 2 (`PUT .../packages`) finishes.
    public struct ReservedPackage: Codable, Equatable, Sendable {
        public var target: String
        public var tier: String
        public var platform: String
        public var file: String
        public var sourceSize: UInt64
        public var modified: Date
        /// Subset of `[[assets]]` names mounted by this package.
        public var assetNames: [String]

        enum CodingKeys: String, CodingKey {
            case target, tier, platform, file, modified
            case sourceSize = "source_size"
            case assetNames = "assets"
        }

        public init(target: String, tier: String, platform: String, file: String, sourceSize: UInt64, modified: Date,
                    assetNames: [String] = []) {
            self.target = target
            self.tier = tier
            self.platform = platform
            self.file = file
            self.sourceSize = sourceSize
            self.modified = modified
            self.assetNames = assetNames
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            target = try container.decode(String.self, forKey: .target)
            tier = try container.decode(String.self, forKey: .tier)
            platform = try container.decode(String.self, forKey: .platform)
            file = try container.decode(String.self, forKey: .file)
            sourceSize = try container.decode(UInt64.self, forKey: .sourceSize)
            modified = try container.decode(Date.self, forKey: .modified)
            assetNames = try container.decodeIfPresent([String].self, forKey: .assetNames) ?? []
        }
    }

    /// A local `.gzla` asset pack saved with a Step 1 build reservation until Step 2 finishes.
    public struct ReservedAsset: Codable, Equatable, Sendable {
        public var name: String
        public var mount: String
        public var file: String
        public var size: UInt64
        public var sha256: String
        public var modified: Date

        public init(name: String, mount: String = "", file: String, size: UInt64, sha256: String, modified: Date) {
            self.name = name
            self.mount = mount
            self.file = file
            self.size = size
            self.sha256 = sha256
            self.modified = modified
        }
    }

    /// A local store art file saved with a Step 1 build reservation until Step 2 finishes.
    public struct ReservedFile: Codable, Equatable, Sendable {
        public var path: String
        public var file: String
        public var size: UInt64
        public var sha256: String
        public var modified: Date

        public init(path: String, file: String, size: UInt64, sha256: String, modified: Date) {
            self.path = path
            self.file = file
            self.size = size
            self.sha256 = sha256
            self.modified = modified
        }
    }

    public var repo: String
    public var build: Int
    public var tag: String
    public var version: String
    public var partSize: UInt64
    public var uploadToken: String
    public var expiresAt: String?
    /// The scan's fingerprint, to tell a later scan with nothing changed.
    public var fingerprint: String
    /// Each platform's packages and the store files, with their bytes in all, for progress, including what the server already had.
    public var totals: [String: UInt64]
    public var blobs: [Blob]
    public var submitted: Bool
    /// False between Step 1 (`POST .../builds`) and Step 2 (`PUT .../packages`) so a failure or restart resumes the same build.
    public var packagesRegistered: Bool
    public var reservedPackages: [ReservedPackage]
    public var reservedFiles: [ReservedFile]
    public var reservedAssets: [ReservedAsset]
    /// Authoritative `resolved_assets` returned by Step 1 (`POST .../builds`), persisted across restarts.
    public var resolvedAssets: [ResolvedBuildAsset]

    enum CodingKeys: String, CodingKey {
        case repo, build, tag, version, fingerprint, totals, blobs, submitted
        case partSize = "part_size"
        case uploadToken = "upload_token"
        case expiresAt = "expires_at"
        case packagesRegistered = "packages_registered"
        case reservedPackages = "reserved_packages"
        case reservedFiles = "reserved_files"
        case reservedAssets = "reserved_assets"
        case resolvedAssets = "resolved_assets"
    }

    public init(repo: String, build: Int, tag: String, version: String, partSize: UInt64, uploadToken: String = "",
                expiresAt: String?, fingerprint: String, totals: [String: UInt64], blobs: [Blob], submitted: Bool = false,
                packagesRegistered: Bool = true, reservedPackages: [ReservedPackage] = [], reservedFiles: [ReservedFile] = [],
                reservedAssets: [ReservedAsset] = [], resolvedAssets: [ResolvedBuildAsset] = []) {
        self.repo = repo
        self.build = build
        self.tag = tag
        self.version = version
        self.partSize = partSize
        self.uploadToken = uploadToken
        self.expiresAt = expiresAt
        self.fingerprint = fingerprint
        self.totals = totals
        self.blobs = blobs
        self.submitted = submitted
        self.packagesRegistered = packagesRegistered
        self.reservedPackages = reservedPackages
        self.reservedFiles = reservedFiles
        self.reservedAssets = reservedAssets
        self.resolvedAssets = resolvedAssets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        build = try container.decode(Int.self, forKey: .build)
        tag = try container.decode(String.self, forKey: .tag)
        version = try container.decode(String.self, forKey: .version)
        partSize = try container.decode(UInt64.self, forKey: .partSize)
        uploadToken = try container.decodeIfPresent(String.self, forKey: .uploadToken) ?? ""
        expiresAt = try container.decodeIfPresent(String.self, forKey: .expiresAt)
        fingerprint = try container.decode(String.self, forKey: .fingerprint)
        totals = try container.decode([String: UInt64].self, forKey: .totals)
        blobs = try container.decode([Blob].self, forKey: .blobs)
        submitted = try container.decodeIfPresent(Bool.self, forKey: .submitted) ?? false
        packagesRegistered = try container.decodeIfPresent(Bool.self, forKey: .packagesRegistered) ?? true
        reservedPackages = try container.decodeIfPresent([ReservedPackage].self, forKey: .reservedPackages) ?? []
        reservedFiles = try container.decodeIfPresent([ReservedFile].self, forKey: .reservedFiles) ?? []
        reservedAssets = try container.decodeIfPresent([ReservedAsset].self, forKey: .reservedAssets) ?? []
        resolvedAssets = try container.decodeIfPresent([ResolvedBuildAsset].self, forKey: .resolvedAssets) ?? []
    }

    /// Returns the ordered subset of `resolvedAssets` to stamp into a package's Schema 4 `manifest.json`.
    public func resolvedManifestAssets(for assetNames: [String]) -> [ManifestAsset] {
        guard !assetNames.isEmpty else { return [] }
        let byName = Dictionary(uniqueKeysWithValues: resolvedAssets.map { ($0.name, $0.manifestAsset) })
        return assetNames.compactMap { byName[$0] }
    }

    /// Persists a Step 1 reservation immediately so a transient failure or restart before Step 2 resumes this same build.
    public init(reserving opened: OpenedBuild, repo: String, scan: ProjectScan) {
        var totals: [String: UInt64] = [:]
        for pkg in scan.packages { totals[pkg.platform, default: 0] += pkg.size }
        for asset in scan.assets { totals["assets", default: 0] += asset.size }
        for file in scan.files { totals["files", default: 0] += file.size }
        self.init(
            repo: repo, build: opened.build, tag: opened.tag, version: opened.version, partSize: opened.partSize,
            uploadToken: opened.uploadToken, expiresAt: opened.expiresAt, fingerprint: scan.fingerprint,
            totals: totals, blobs: [], submitted: false, packagesRegistered: false,
            reservedPackages: scan.packages.map {
                ReservedPackage(target: $0.target, tier: $0.tier, platform: $0.platform, file: $0.url.path,
                                sourceSize: $0.size, modified: $0.modified, assetNames: $0.assetNames)
            },
            reservedFiles: scan.files.map {
                ReservedFile(path: $0.path, file: $0.url.path, size: $0.size, sha256: $0.sha256, modified: $0.modified)
            },
            reservedAssets: scan.assets.map {
                ReservedAsset(name: $0.name, mount: $0.mount, file: $0.url.path, size: $0.size, sha256: $0.sha256, modified: $0.modified)
            },
            resolvedAssets: opened.resolvedAssets
        )
    }

    /// Finalizes a Step 1 reservation once Step 2 (`PUT .../packages`) returns the missing blobs.
    public func completingRegistration(_ registered: RegisteredPackages,
                                       patchedPackages: [(package: ReservedPackage, patched: PatchedZip)]) throws -> PendingUpload {
        let nextPartSize = registered.partSize > 0 ? registered.partSize : partSize
        var nextBlobs: [Blob] = []
        for missing in registered.missing where !nextBlobs.contains(where: { $0.sha256 == missing.sha256 }) {
            if let match = patchedPackages.first(where: { $0.patched.sha256 == missing.sha256 }) {
                let size = missing.size ?? match.patched.size
                let subset = resolvedManifestAssets(for: match.package.assetNames)
                nextBlobs.append(Blob(
                    sha256: missing.sha256,
                    size: size,
                    sourceSize: match.package.sourceSize,
                    parts: max(missing.parts, PartPlan.count(size: size, partSize: nextPartSize)),
                    file: match.package.file,
                    platform: match.package.platform,
                    targetVersion: version,
                    resolvedAssets: subset.isEmpty ? nil : subset,
                    modified: match.package.modified
                ))
            } else if let asset = reservedAssets.first(where: { $0.sha256 == missing.sha256 }) {
                let size = missing.size ?? asset.size
                nextBlobs.append(Blob(
                    sha256: missing.sha256,
                    size: size,
                    sourceSize: nil,
                    parts: max(missing.parts, PartPlan.count(size: size, partSize: nextPartSize)),
                    file: asset.file,
                    platform: "assets",
                    targetVersion: nil,
                    modified: asset.modified
                ))
            } else if let file = reservedFiles.first(where: { $0.sha256 == missing.sha256 }) {
                let size = missing.size ?? file.size
                nextBlobs.append(Blob(
                    sha256: missing.sha256,
                    size: size,
                    sourceSize: nil,
                    parts: max(missing.parts, PartPlan.count(size: size, partSize: nextPartSize)),
                    file: file.file,
                    platform: "files",
                    targetVersion: nil,
                    modified: file.modified
                ))
            } else {
                throw PublishAPIError(status: 0, code: "bad_answer", message: "gizlet.io asked for a file that was not handed in")
            }
        }
        var nextTotals: [String: UInt64] = [:]
        for item in patchedPackages { nextTotals[item.package.platform, default: 0] += item.patched.size }
        for asset in reservedAssets { nextTotals["assets", default: 0] += asset.size }
        for file in reservedFiles { nextTotals["files", default: 0] += file.size }
        return PendingUpload(
            repo: repo, build: build, tag: tag, version: version, partSize: nextPartSize,
            uploadToken: uploadToken, expiresAt: expiresAt, fingerprint: fingerprint,
            totals: nextTotals, blobs: nextBlobs, submitted: false, packagesRegistered: true,
            resolvedAssets: resolvedAssets
        )
    }

    /// Creates a pending upload from Step 1 (`opened`), Step 2 (`registered`), the local `scan`, and zero-copy patched packages.
    public init(opened: OpenedBuild, registered: RegisteredPackages, repo: String, scan: ProjectScan,
                patchedPackages: [(package: ProjectPackage, patched: PatchedZip)]) throws {
        let partSize = registered.partSize > 0 ? registered.partSize : opened.partSize
        let resolvedByName = Dictionary(uniqueKeysWithValues: opened.resolvedAssets.map { ($0.name, $0.manifestAsset) })
        var blobs: [Blob] = []
        for missing in registered.missing where !blobs.contains(where: { $0.sha256 == missing.sha256 }) {
            if let match = patchedPackages.first(where: { $0.patched.sha256 == missing.sha256 }) {
                let size = missing.size ?? match.patched.size
                let subset = match.package.assetNames.compactMap { resolvedByName[$0] }
                blobs.append(Blob(
                    sha256: missing.sha256,
                    size: size,
                    sourceSize: match.package.size,
                    parts: max(missing.parts, PartPlan.count(size: size, partSize: partSize)),
                    file: match.package.url.path,
                    platform: match.package.platform,
                    targetVersion: opened.version,
                    resolvedAssets: subset.isEmpty ? nil : subset,
                    modified: match.package.modified
                ))
            } else if let asset = scan.assets.first(where: { $0.sha256 == missing.sha256 }) {
                let size = missing.size ?? asset.size
                blobs.append(Blob(
                    sha256: missing.sha256,
                    size: size,
                    sourceSize: nil,
                    parts: max(missing.parts, PartPlan.count(size: size, partSize: partSize)),
                    file: asset.url.path,
                    platform: "assets",
                    targetVersion: nil,
                    modified: asset.modified
                ))
            } else if let file = scan.files.first(where: { $0.sha256 == missing.sha256 }) {
                let size = missing.size ?? file.size
                blobs.append(Blob(
                    sha256: missing.sha256,
                    size: size,
                    sourceSize: nil,
                    parts: max(missing.parts, PartPlan.count(size: size, partSize: partSize)),
                    file: file.url.path,
                    platform: "files",
                    targetVersion: nil,
                    modified: file.modified
                ))
            } else {
                throw PublishAPIError(status: 0, code: "bad_answer", message: "gizlet.io asked for a file that was not handed in")
            }
        }
        var totals: [String: UInt64] = [:]
        for item in patchedPackages { totals[item.package.platform, default: 0] += item.patched.size }
        for asset in scan.assets { totals["assets", default: 0] += asset.size }
        for file in scan.files { totals["files", default: 0] += file.size }
        self.init(repo: repo, build: opened.build, tag: opened.tag, version: opened.version, partSize: partSize,
                  uploadToken: opened.uploadToken, expiresAt: opened.expiresAt, fingerprint: scan.fingerprint,
                  totals: totals, blobs: blobs, resolvedAssets: opened.resolvedAssets)
    }

    public var key: StoreRepo? { StoreRepo(repo) }
    public var isUploaded: Bool { blobs.allSatisfy(\.isWhole) }
    public var expiry: Date? { expiresAt.flatMap(parseServerDate) }
    public func isExpired(now: Date = Date()) -> Bool { expiry.map { $0 <= now } ?? false }

    /// The bytes still to send.
    public var remainingBytes: UInt64 { blobs.reduce(0) { $0 + $1.size - $1.sentBytes(partSize: partSize) } }
    public var missingBytes: UInt64 { blobs.reduce(0) { $0 + $1.size } }

    /// How far each platform is, from 0 to 1, counting what the server already had as sent.
    public func fractions(inFlight: [String: UInt64] = [:]) -> [String: Double] {
        var fractions: [String: Double] = [:]
        for (platform, total) in totals {
            let mine = blobs.filter { $0.platform == platform }
            let missing = mine.reduce(UInt64(0)) { $0 + $1.size }
            let sent = mine.reduce(UInt64(0)) { $0 + $1.sentBytes(partSize: partSize) } + (inFlight[platform] ?? 0)
            fractions[platform] = total == 0 ? 1 : min(1, Double(total - min(total, missing) + min(sent, missing)) / Double(total))
        }
        return fractions
    }

    /// Marks blobs the server says are missing as not sent, so they are sent again.
    public mutating func resend(_ missing: [String]) {
        for index in blobs.indices where missing.contains(blobs[index].sha256) { blobs[index].done = [] }
    }
}

/// How a blob is split: every part but the last is exactly `part_size` bytes.
public enum PartPlan {
    public static func count(size: UInt64, partSize: UInt64) -> Int {
        guard partSize > 0, size > 0 else { return 1 }
        return Int((size + partSize - 1) / partSize)
    }

    /// The bytes of part `part`, from 1.
    public static func range(part: Int, size: UInt64, partSize: UInt64) -> Range<UInt64> {
        guard part >= 1, partSize > 0 else { return 0..<0 }
        let start = min(size, UInt64(part - 1) * partSize)
        return start..<min(size, start + partSize)
    }

    /// Reads part `part` of `blob`, using zero-copy `PatchedZip` when `targetVersion` is set,
    /// failing if the source file changed since it was prepared.
    public static func read(part: Int, of blob: PendingUpload.Blob, partSize: UInt64, patched: PatchedZip? = nil) throws -> Data {
        let url = URL(fileURLWithPath: blob.file)
        let range = range(part: part, size: blob.size, partSize: partSize)
        if let targetVersion = blob.targetVersion {
            guard let info = ProjectScanner.info(url),
                  (blob.sourceSize == nil || info.size == blob.sourceSize),
                  abs(info.modified.timeIntervalSince(blob.modified)) < 0.001
            else {
                throw PublishProjectError.fileChanged(url.lastPathComponent)
            }
            let zip = try patched ?? PatchedZip.open(url: url, targetVersion: targetVersion, resolvedAssets: blob.resolvedAssets)
            guard zip.sha256 == blob.sha256, zip.size == blob.size else {
                throw PublishProjectError.fileChanged(url.lastPathComponent)
            }
            return try zip.read(offset: range.lowerBound, length: Int(range.count))
        }
        guard let info = ProjectScanner.info(url), info.size == blob.size, abs(info.modified.timeIntervalSince(blob.modified)) < 0.001 else {
            throw PublishProjectError.fileChanged(url.lastPathComponent)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: range.lowerBound)
        let data = try handle.read(upToCount: Int(range.count)) ?? Data()
        guard data.count == range.count else { throw PublishProjectError.fileChanged(url.lastPathComponent) }
        return data
    }
}

/// Thread-safe accumulator for tracking concurrent in-flight byte progress per platform.
private final class InFlightTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var bytesByPart: [String: (platform: String, bytes: UInt64)] = [:]

    func update(partKey: String, platform: String, bytes: UInt64) -> UInt64 {
        lock.withLock {
            if bytes == 0 {
                bytesByPart.removeValue(forKey: partKey)
            } else {
                bytesByPart[partKey] = (platform, bytes)
            }
            return bytesByPart.values.reduce(0) { $0 + ($1.platform == platform ? $1.bytes : 0) }
        }
    }
}

/// Sends the parts of a build concurrently (up to `maxConcurrency` parts at once, default 3)
/// using the per-build `upload_token`, and submits it.
public struct BuildUploader: Sendable {
    public static let defaultConcurrency = 3

    public var client: PublishClient
    /// Maximum number of concurrent part uploads (default 3).
    public var maxConcurrency: Int
    /// How long to wait before each retry of a part that failed for a passing reason.
    public var retryDelays: [TimeInterval]
    var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(client: PublishClient, maxConcurrency: Int = BuildUploader.defaultConcurrency,
                retryDelays: [TimeInterval] = [2, 4, 8, 16],
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.client = client
        self.maxConcurrency = max(1, maxConcurrency)
        self.retryDelays = retryDelays
        self.sleep = sleep
    }

    private struct WorkItem: Sendable {
        var blobIndex: Int
        var blob: PendingUpload.Blob
        var part: Int
        var patched: PatchedZip?
    }

    /// Sends every part of `upload` not sent yet with up to `maxConcurrency` (default 3) concurrent
    /// uploads, retrying transient errors with exponential backoff. Calls `saved` after every
    /// completed part so progress survives interruptions.
    @discardableResult
    public func sendParts(_ upload: PendingUpload, preloadedZips: [String: PatchedZip] = [:],
                          saved: @Sendable (PendingUpload) async -> Void = { _ in },
                          sending: @escaping @Sendable (String, UInt64) -> Void = { _, _ in }) async throws -> PendingUpload {
        guard let key = upload.key else { throw PublishAPIError(status: 400, code: "bad_repo", message: "\(upload.repo) is not a valid gizlet key") }
        var upload = upload
        var zipCache = preloadedZips
        var work: [WorkItem] = []

        for index in upload.blobs.indices {
            let blob = upload.blobs[index]
            let doneSet = Set(blob.done)
            let pendingParts = (1...max(blob.parts, 1)).filter { !doneSet.contains($0) }
            guard !pendingParts.isEmpty else { continue }
            var patched: PatchedZip?
            if let targetVersion = blob.targetVersion {
                if let cached = zipCache[blob.sha256] {
                    patched = cached
                } else {
                    let url = URL(fileURLWithPath: blob.file)
                    guard let info = ProjectScanner.info(url),
                          (blob.sourceSize == nil || info.size == blob.sourceSize),
                          abs(info.modified.timeIntervalSince(blob.modified)) < 0.001
                    else {
                        throw PublishProjectError.fileChanged(url.lastPathComponent)
                    }
                    let opened = try PatchedZip.open(url: url, targetVersion: targetVersion, resolvedAssets: blob.resolvedAssets)
                    guard opened.sha256 == blob.sha256, opened.size == blob.size else {
                        throw PublishProjectError.fileChanged(url.lastPathComponent)
                    }
                    zipCache[blob.sha256] = opened
                    patched = opened
                }
            }
            for part in pendingParts {
                work.append(WorkItem(blobIndex: index, blob: blob, part: part, patched: patched))
            }
        }
        guard !work.isEmpty else { return upload }

        let tracker = InFlightTracker()
        let client = self.client
        let retryDelays = self.retryDelays
        let sleep = self.sleep
        let buildNumber = upload.build
        let partSize = upload.partSize
        let uploadToken = upload.uploadToken

        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            var nextIdx = 0
            let limit = min(maxConcurrency, work.count)

            func enqueue(_ item: WorkItem) {
                group.addTask {
                    let data = try PartPlan.read(part: item.part, of: item.blob, partSize: partSize, patched: item.patched)
                    let partKey = "\(item.blob.sha256):\(item.part)"
                    let platform = item.blob.platform
                    var attempt = 0
                    while true {
                        try Task.checkCancellation()
                        do {
                            _ = try await client.uploadPart(key, build: buildNumber, sha256: item.blob.sha256, part: item.part,
                                                            data: data, uploadToken: uploadToken) { sent in
                                let total = tracker.update(partKey: partKey, platform: platform, bytes: UInt64(max(0, sent)))
                                sending(platform, total)
                            }
                            let remaining = tracker.update(partKey: partKey, platform: platform, bytes: 0)
                            sending(platform, remaining)
                            return (item.blobIndex, item.part)
                        } catch let error as PublishAPIError where error.isTransient && attempt < retryDelays.count {
                            let remaining = tracker.update(partKey: partKey, platform: platform, bytes: 0)
                            sending(platform, remaining)
                            try await sleep(retryDelays[attempt])
                            attempt += 1
                        } catch {
                            let remaining = tracker.update(partKey: partKey, platform: platform, bytes: 0)
                            sending(platform, remaining)
                            throw error
                        }
                    }
                }
            }

            while nextIdx < limit {
                enqueue(work[nextIdx])
                nextIdx += 1
            }
            while let (blobIndex, part) = try await group.next() {
                if !upload.blobs[blobIndex].done.contains(part) {
                    upload.blobs[blobIndex].done.append(part)
                    upload.blobs[blobIndex].done.sort()
                }
                await saved(upload)
                if nextIdx < work.count {
                    enqueue(work[nextIdx])
                    nextIdx += 1
                }
            }
        }
        return upload
    }

    /// Sends what is left and submits the build. When the server says blobs are
    /// still missing (`409 incomplete`), only those blobs are sent again, twice at most.
    public func finish(_ upload: PendingUpload, preloadedZips: [String: PatchedZip] = [:],
                       saved: @Sendable (PendingUpload) async -> Void = { _ in },
                       sending: @escaping @Sendable (String, UInt64) -> Void = { _, _ in }) async throws -> (PendingUpload, SubmittedBuild) {
        guard let key = upload.key else { throw PublishAPIError(status: 400, code: "bad_repo", message: "\(upload.repo) is not a valid gizlet key") }
        var upload = upload
        var retries = 0
        while true {
            upload = try await sendParts(upload, preloadedZips: preloadedZips, saved: saved, sending: sending)
            do {
                let submitted = try await submitting(key, build: upload.build, uploadToken: upload.uploadToken)
                upload.submitted = true
                await saved(upload)
                return (upload, submitted)
            } catch let error as PublishAPIError where error.code == "incomplete" && !error.missing.isEmpty && retries < 2 {
                retries += 1
                upload.resend(error.missing)
                await saved(upload)
            }
        }
    }

    private func submitting(_ key: StoreRepo, build: Int, uploadToken: String) async throws -> SubmittedBuild {
        var attempt = 0
        while true {
            do {
                return try await client.submit(key, build: build, uploadToken: uploadToken.isEmpty ? nil : uploadToken)
            } catch let error as PublishAPIError where error.isTransient && attempt < retryDelays.count {
                try await sleep(retryDelays[attempt])
                attempt += 1
            }
        }
    }
}

/// What the publish console keeps on this Mac, in `device/settings/publish.json`:
/// each gizlet's project folder, the last build uploaded from it, and its upload in progress.
public struct PublishSettings: Codable, Equatable, Sendable {
    public struct Project: Codable, Equatable, Sendable {
        public var folder: String
        /// The last build opened from this Mac, and what it held.
        public var lastBuild: Int?
        public var lastFingerprint: String?
        /// The sha256 of each store file of that build, to tell when they have not changed.
        public var lastFiles: [String]?

        enum CodingKeys: String, CodingKey {
            case folder
            case lastBuild = "last_build"
            case lastFingerprint = "last_fingerprint"
            case lastFiles = "last_files"
        }

        public init(folder: String, lastBuild: Int? = nil, lastFingerprint: String? = nil, lastFiles: [String]? = nil) {
            self.folder = folder
            self.lastBuild = lastBuild
            self.lastFingerprint = lastFingerprint
            self.lastFiles = lastFiles
        }
    }

    /// By key, `gizlet.io/<owner>/<slug>` or `github.com/<owner>/<repo>`.
    public var projects: [String: Project]
    /// The gizlet shown last.
    public var selected: String?
    /// Uploads not finished yet, by key: one per gizlet, each going on where it stopped.
    public var uploads: [String: PendingUpload]

    public init(projects: [String: Project] = [:], selected: String? = nil, uploads: [String: PendingUpload] = [:]) {
        self.projects = projects
        self.selected = selected
        self.uploads = uploads
    }

    enum CodingKeys: String, CodingKey { case projects, selected, uploads }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = (try? container.decodeIfPresent([String: Project].self, forKey: .projects)) ?? [:]
        selected = try? container.decodeIfPresent(String.self, forKey: .selected)
        let uploads = (try? container.decodeIfPresent([String: PendingUpload].self, forKey: .uploads)) ?? [:]
        self.uploads = Dictionary(uploads.values.map { ($0.repo, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public static func fileURL(in root: DataRoot) -> URL { root.settings.appendingPathComponent("publish.json") }

    public static func load(from root: DataRoot) -> PublishSettings {
        guard let data = try? Data(contentsOf: fileURL(in: root)) else { return PublishSettings() }
        return (try? JSONDecoder().decode(PublishSettings.self, from: data)) ?? PublishSettings()
    }

    public func save(to root: DataRoot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try writeAtomically(try encoder.encode(self), to: Self.fileURL(in: root))
    }

    public func folder(for key: String) -> URL? {
        projects[key].map { URL(fileURLWithPath: $0.folder, isDirectory: true) }
    }
}
