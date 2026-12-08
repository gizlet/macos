import Foundation

/// A build being uploaded: what `POST H/builds` opened, the local file of each
/// missing blob and the parts sent so far. It is kept in `publish.json` after
/// every part, so an upload cut short goes on where it stopped, also after the
/// Launcher restarts, until the build expires (24 hours after it was opened).
public struct PendingUpload: Codable, Equatable, Sendable {
    public struct Blob: Codable, Equatable, Sendable {
        public var sha256: String
        public var size: UInt64
        public var parts: Int
        public var file: String
        /// `gizlet-os`, `windows`, `macos`, `web`, or `files` for store files.
        public var platform: String
        /// The file's modification date when it was scanned; a file changed since is not sent.
        public var modified: Date
        public var done: [Int]

        public init(sha256: String, size: UInt64, parts: Int, file: String, platform: String, modified: Date, done: [Int] = []) {
            self.sha256 = sha256
            self.size = size
            self.parts = parts
            self.file = file
            self.platform = platform
            self.modified = modified
            self.done = done
        }

        public var isWhole: Bool { Set(done).isSuperset(of: 1...max(parts, 1)) }

        /// The bytes of the parts sent.
        public func sentBytes(partSize: UInt64) -> UInt64 {
            Set(done).reduce(0) { $0 + UInt64(PartPlan.range(part: $1, size: size, partSize: partSize).count) }
        }
    }

    public var repo: String
    public var build: Int
    public var tag: String
    public var version: String
    public var partSize: UInt64
    public var expiresAt: String?
    /// The scan's fingerprint, to tell a later scan with nothing changed.
    public var fingerprint: String
    /// Each platform's packages and the store files, with their bytes in all, for progress, including what the server already had.
    public var totals: [String: UInt64]
    public var blobs: [Blob]
    public var submitted: Bool

    enum CodingKeys: String, CodingKey {
        case repo, build, tag, version, fingerprint, totals, blobs, submitted
        case partSize = "part_size"
        case expiresAt = "expires_at"
    }

    public init(repo: String, build: Int, tag: String, version: String, partSize: UInt64, expiresAt: String?, fingerprint: String,
                totals: [String: UInt64], blobs: [Blob], submitted: Bool = false) {
        self.repo = repo
        self.build = build
        self.tag = tag
        self.version = version
        self.partSize = partSize
        self.expiresAt = expiresAt
        self.fingerprint = fingerprint
        self.totals = totals
        self.blobs = blobs
        self.submitted = submitted
    }

    /// The upload of a build just opened for `scan`.
    public init(opened: OpenedBuild, repo: String, scan: ProjectScan) throws {
        var blobs: [Blob] = []
        for missing in opened.missing where !blobs.contains(where: { $0.sha256 == missing.sha256 }) {
            guard let file = scan.file(for: missing.sha256) else {
                throw PublishAPIError(status: 0, code: "bad_answer", message: "gizlet.io asked for a file that was not handed in")
            }
            let size = missing.size ?? scan.packages.first { $0.sha256 == missing.sha256 }?.size ?? scan.files.first { $0.sha256 == missing.sha256 }?.size ?? 0
            // The date the file had when it was hashed, so one changed since is refused rather than sent under the old hash.
            let modified = scan.packages.first { $0.sha256 == missing.sha256 }?.modified ?? scan.files.first { $0.sha256 == missing.sha256 }?.modified ?? .distantPast
            blobs.append(Blob(sha256: missing.sha256, size: size, parts: max(missing.parts, PartPlan.count(size: size, partSize: opened.partSize)),
                              file: file.path, platform: scan.platform(for: missing.sha256), modified: modified))
        }
        var totals: [String: UInt64] = [:]
        for package in scan.packages { totals[package.platform, default: 0] += package.size }
        for file in scan.files { totals["files", default: 0] += file.size }
        self.init(repo: repo, build: opened.build, tag: opened.tag, version: opened.version, partSize: opened.partSize,
                  expiresAt: opened.expiresAt, fingerprint: scan.fingerprint, totals: totals, blobs: blobs)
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

    /// Reads part `part` of `file`, failing if the file changed since it was scanned.
    public static func read(part: Int, of blob: PendingUpload.Blob, partSize: UInt64) throws -> Data {
        let url = URL(fileURLWithPath: blob.file)
        guard let info = ProjectScanner.info(url), info.size == blob.size, abs(info.modified.timeIntervalSince(blob.modified)) < 0.001 else {
            throw PublishProjectError.fileChanged(url.lastPathComponent)
        }
        let range = range(part: part, size: blob.size, partSize: partSize)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: range.lowerBound)
        let data = try handle.read(upToCount: Int(range.count)) ?? Data()
        guard data.count == range.count else { throw PublishProjectError.fileChanged(url.lastPathComponent) }
        return data
    }
}

/// Sends the parts of a build and submits it.
public struct BuildUploader: Sendable {
    public var client: PublishClient
    /// How long to wait before each retry of a part that failed for a passing reason.
    public var retryDelays: [TimeInterval]
    var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(client: PublishClient, retryDelays: [TimeInterval] = [2, 5, 15],
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.client = client
        self.retryDelays = retryDelays
        self.sleep = sleep
    }

    /// Sends every part of `upload` not sent yet, one at a time, retrying a part
    /// that failed for a passing reason (no connection, a timeout, the server's
    /// trouble) after each of `retryDelays`. `saved` gets the upload after each
    /// part, in order, to keep it; `sending` the bytes of the part in flight. When the
    /// retries run out the error is thrown, and what was sent stays sent.
    @discardableResult
    public func sendParts(_ upload: PendingUpload, saved: @Sendable (PendingUpload) async -> Void = { _ in },
                          sending: @escaping @Sendable (String, UInt64) -> Void = { _, _ in }) async throws -> PendingUpload {
        guard let key = upload.key else { throw PublishAPIError(status: 400, code: "bad_repo", message: "\(upload.repo) is not a hosted gizlet") }
        var upload = upload
        for index in upload.blobs.indices {
            let blob = upload.blobs[index]
            for part in 1...max(blob.parts, 1) where !upload.blobs[index].done.contains(part) {
                let data = try PartPlan.read(part: part, of: blob, partSize: upload.partSize)
                var attempt = 0
                while true {
                    try Task.checkCancellation()
                    do {
                        let platform = blob.platform
                        _ = try await client.uploadPart(key, sha256: blob.sha256, part: part, data: data) { sent in sending(platform, UInt64(max(0, sent))) }
                        break
                    } catch let error as PublishAPIError where error.isTransient && attempt < retryDelays.count {
                        sending(blob.platform, 0)
                        try await sleep(retryDelays[attempt])
                        attempt += 1
                    }
                }
                sending(blob.platform, 0)
                upload.blobs[index].done.append(part)
                await saved(upload)
            }
        }
        return upload
    }

    /// Sends what is left and submits the build. When the server says blobs are
    /// still missing (`incomplete`), they are sent again, twice at most.
    public func finish(_ upload: PendingUpload, saved: @Sendable (PendingUpload) async -> Void = { _ in },
                       sending: @escaping @Sendable (String, UInt64) -> Void = { _, _ in }) async throws -> (PendingUpload, SubmittedBuild) {
        guard let key = upload.key else { throw PublishAPIError(status: 400, code: "bad_repo", message: "\(upload.repo) is not a hosted gizlet") }
        var upload = upload
        var retries = 0
        while true {
            upload = try await sendParts(upload, saved: saved, sending: sending)
            do {
                let submitted = try await submitting(key, build: upload.build)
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

    private func submitting(_ key: StoreRepo, build: Int) async throws -> SubmittedBuild {
        var attempt = 0
        while true {
            do {
                return try await client.submit(key, build: build)
            } catch let error as PublishAPIError where error.isTransient && attempt < retryDelays.count {
                try await sleep(retryDelays[attempt])
                attempt += 1
            }
        }
    }
}

/// What the publish console keeps on this Mac, in `device/settings/publish.json`:
/// each hosted gizlet's project folder, the last build uploaded from it, and its
/// upload in progress.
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

    /// By key, `gizlet.io/<owner>/<slug>`.
    public var projects: [String: Project]
    /// The hosted gizlet shown last.
    public var selected: String?
    /// Uploads not finished yet, by key: one per hosted gizlet, each going on where it stopped.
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
        // Each kept under its own key, whatever the file says.
        let uploads = (try? container.decodeIfPresent([String: PendingUpload].self, forKey: .uploads)) ?? [:]
        self.uploads = Dictionary(uploads.values.map { ($0.repo, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public static func fileURL(in root: DataRoot) -> URL { root.settings.appendingPathComponent("publish.json") }

    public static func load(from root: DataRoot) -> PublishSettings {
        guard let data = try? Data(contentsOf: fileURL(in: root)) else { return PublishSettings() }
        return (try? JSONDecoder().decode(PublishSettings.self, from: data)) ?? PublishSettings()
    }

    public func save(to root: DataRoot) throws {
        // Dates stay numbers, exact to the fraction of a second, as files' modification dates are compared.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try writeAtomically(try encoder.encode(self), to: Self.fileURL(in: root))
    }

    public func folder(for key: String) -> URL? {
        projects[key].map { URL(fileURLWithPath: $0.folder, isDirectory: true) }
    }
}
