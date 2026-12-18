import Darwin
import Foundation

/// An error `gizlet-card` answered with, or one talking to it. The codes it
/// sends are `forbidden`, `not_found`, `exists`, `no_space`, `interrupted`,
/// `fs_errors`, `unsupported`, `checksum`, `verify`, `invalid` and `io`; this
/// side adds `protocol` (an answer it cannot read), `exited` (the helper ended)
/// and `missing`.
public struct CardToolError: Error, LocalizedError, Equatable, Sendable {
    public var code: String
    public var message: String
    /// With `no_space`: the bytes needed and the bytes free.
    public var needed: UInt64?
    public var free: UInt64?
    /// With `verify`: the byte offset on the card where read-back differed.
    public var offset: UInt64?

    public init(code: String, message: String, needed: UInt64? = nil, free: UInt64? = nil, offset: UInt64? = nil) {
        self.code = code
        self.message = message
        self.needed = needed
        self.free = free
        self.offset = offset
    }

    public var errorDescription: String? { message }

    public static let missing = CardToolError(code: "missing", message: "gizlet-card is not bundled with this build")
}

/// A `progress` event of the request being answered.
public struct CardProgress: Equatable, Sendable {
    public var done: UInt64
    public var total: UInt64
    public var name: String?

    public var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
}

/// Carries `gizlet-card serve`'s JSON lines: requests go out one per line, and
/// every event comes back as one line. `receiveLine` blocks; nil is the end of output.
public protocol CardToolTransport: AnyObject, Sendable {
    func send(_ line: Data) throws
    func receiveLine() throws -> Data?
    /// Ends the input, so the helper closes the card, and waits for it to exit.
    func finish()
    /// Stops the helper at once.
    func terminate()
}

// MARK: Results

/// `open`: the data filesystem's state. `interrupted` and `errors` are read-only.
public struct CardOpenState: Decodable, Equatable, Sendable {
    public var state: String
    public var writable: Bool
    public var freeBytes: UInt64
    public var blockSize: Int?
    public var uuid: String?

    enum CodingKeys: String, CodingKey {
        case state, writable, uuid
        case freeBytes = "free_bytes"
        case blockSize = "block_size"
    }

    public init(state: String, writable: Bool, freeBytes: UInt64, blockSize: Int? = 4096, uuid: String? = nil) {
        self.state = state
        self.writable = writable
        self.freeBytes = freeBytes
        self.blockSize = blockSize
        self.uuid = uuid
    }
}

/// `check`: whether the filesystem is consistent, with what is wrong when it is not.
public struct CardCheck: Decodable, Equatable, Sendable {
    public var ok: Bool
    public var problems: [String]

    public init(ok: Bool, problems: [String] = []) {
        self.ok = ok
        self.problems = problems
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decode(Bool.self, forKey: .ok)
        problems = try container.decodeIfPresent([String].self, forKey: .problems) ?? []
    }

    enum CodingKeys: String, CodingKey { case ok, problems }
}

/// One entry of a home folder, as `ls` lists it.
public struct CardFileEntry: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var type: String
    public var bytes: UInt64
    public var mtime: Int64

    public var isDirectory: Bool { type == "dir" }
    public var modified: Date { Date(timeIntervalSince1970: TimeInterval(mtime)) }

    public init(name: String, type: String, bytes: UInt64, mtime: Int64) {
        self.name = name
        self.type = type
        self.bytes = bytes
        self.mtime = mtime
    }
}

/// `get`: what was copied out.
public struct CardGetResult: Decodable, Equatable, Sendable {
    public var files: Int
    public var bytes: UInt64
    public var skipped: Int
}

/// `put`: what was copied in, and each item left out with why
/// (`link`, `special`, `too_long` or `system`).
public struct CardPutResult: Decodable, Equatable, Sendable {
    public struct Skipped: Decodable, Equatable, Sendable {
        public var path: String
        public var reason: String
    }

    public var files: Int
    public var bytes: UInt64
    public var skipped: [Skipped]
}

/// `stage`: the bytes it copied (kept entries count 0); everything named was read back.
public struct CardStageResult: Decodable, Equatable, Sendable {
    public var written: Int
    public var verified: Bool
}

/// `close`: the check run after the filesystem was marked valid again.
public struct CardCloseResult: Decodable, Equatable, Sendable {
    public var check: CardCheck?
}

/// `grow`: whether partition 3 now reaches the end of the card.
public struct CardGrowResult: Decodable, Equatable, Sendable {
    public var grown: Bool
    public var sectors: UInt64?
    public var blocks: UInt64?
}

/// One companion `.gzla` asset pack passed to `gizlet-card` `install` (Schema 4).
public struct CardInstallAsset: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// A `.gzla` file on this Mac (`"src"`).
        case host(URL)
        /// A `.gzla` file already staged in `device/inbox/` (`"inbox"`).
        case inbox(String)
    }

    public var name: String
    public var mount: String
    public var size: UInt64
    public var sha256: String
    public var source: Source?
    /// Ask `gizlet-card` to verify and hard-link the already-installed copy on the card (0 B transfer).
    public var reuse: Bool

    public init(name: String, mount: String = "", size: UInt64, sha256: String, source: Source? = nil, reuse: Bool = false) {
        self.name = name
        self.mount = mount
        self.size = size
        self.sha256 = sha256
        self.source = source
        self.reuse = reuse
    }

    var dictionary: [String: Any] {
        var object: [String: Any] = [
            "name": name,
            "mount": mount,
            "size": size,
            "sha256": sha256,
        ]
        if let source {
            switch source {
            case .host(let url): object["src"] = url.path
            case .inbox(let name): object["inbox"] = name
            }
        }
        if reuse {
            object["reuse"] = true
        }
        return object
    }
}

/// `install`: an app the helper put in `device/packages/apps/<id>/` as the
/// handheld's own installer does (contract §6), from a file on this Mac or one
/// already in `device/inbox/`, recording its Store origin and starring it.
public struct CardInstallRequest: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// A `.gzl` on this Mac.
        case host(URL)
        /// A package an earlier write left in `device/inbox/`, by its name there.
        case inbox(String)
    }

    public var source: Source
    public var size: UInt64
    public var sha256: String
    public var id: String
    /// The Store repository it comes from; nil for a local `.gzl`.
    public var origin: StoreReference?
    /// Whether to star it on the Home of the profile that boots next.
    public var favorite: Bool
    /// Companion `.gzla` asset packs for a Schema 4 split package; empty for Schemas 1–3.
    public var assets: [CardInstallAsset]

    public init(source: Source, size: UInt64, sha256: String, id: String, origin: StoreReference?, favorite: Bool,
                assets: [CardInstallAsset] = []) {
        self.source = source
        self.size = size
        self.sha256 = sha256
        self.id = id
        self.origin = origin
        self.favorite = favorite
        self.assets = assets
    }

    /// The argument naming the app in `install` and `uninstall`. Not `id`: in
    /// `serve`, a request's `id` is its number, which its answers carry.
    public static let appKey = "app"

    /// The request's arguments, as `install` takes them.
    var arguments: [String: Any] {
        var object: [String: Any] = ["size": size, "sha256": sha256, Self.appKey: id, "favorite": favorite]
        switch source {
        case .host(let url): object["src"] = url.path
        case .inbox(let name): object["inbox"] = name
        }
        object["origin"] = origin.map {
            ["repo": $0.repo, "repository_id": $0.repositoryID as Any? ?? NSNull(), "channel": $0.channel.rawValue] as [String: Any]
        } ?? NSNull()
        if !assets.isEmpty {
            object["assets"] = assets.map(\.dictionary)
        }
        return object
    }
}

/// `install`: the version installed, what it took, the version it replaced, and whether it was starred.
public struct CardInstallResult: Decodable, Equatable, Sendable {
    public var id: String
    public var version: String
    public var files: Int
    public var bytes: UInt64
    public var replaced: String?
    public var starred: Bool

    public init(id: String, version: String, files: Int, bytes: UInt64, replaced: String?, starred: Bool) {
        self.id = id
        self.version = version
        self.files = files
        self.bytes = bytes
        self.replaced = replaced
        self.starred = starred
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        version = try container.decode(String.self, forKey: .version)
        files = try container.decodeIfPresent(Int.self, forKey: .files) ?? 0
        bytes = try container.decodeIfPresent(UInt64.self, forKey: .bytes) ?? 0
        replaced = try container.decodeIfPresent(String.self, forKey: .replaced)
        starred = try container.decodeIfPresent(Bool.self, forKey: .starred) ?? false
    }

    enum CodingKeys: String, CodingKey { case id, version, files, bytes, replaced, starred }
}

/// `asset_add`: installs or replaces a single hosted `.gzla` asset pack on an installed card app (gizlet-card 0.6.0+).
public struct CardAssetAddRequest: Equatable, Sendable {
    public var app: String
    public var name: String
    public var mount: String
    public var size: UInt64
    public var sha256: String
    public var source: CardInstallAsset.Source

    public init(app: String, name: String, mount: String = "", size: UInt64, sha256: String, source: CardInstallAsset.Source) {
        self.app = app
        self.name = name
        self.mount = mount
        self.size = size
        self.sha256 = sha256
        self.source = source
    }

    var arguments: [String: Any] {
        var assetObj: [String: Any] = [
            "name": name,
            "mount": mount,
            "size": size,
            "sha256": sha256,
        ]
        switch source {
        case .host(let url): assetObj["src"] = url.path
        case .inbox(let file): assetObj["inbox"] = file
        }
        return [
            CardInstallRequest.appKey: app,
            "asset": assetObj,
        ]
    }
}

/// `asset_add` result from gizlet-card 0.6.0+.
public struct CardAssetAddResult: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var mount: String
    public var files: Int
    public var bytes: UInt64
    public var replaced: Bool

    public init(id: String, name: String, mount: String = "", files: Int, bytes: UInt64, replaced: Bool) {
        self.id = id
        self.name = name
        self.mount = mount
        self.files = files
        self.bytes = bytes
        self.replaced = replaced
    }

    enum CodingKeys: String, CodingKey { case id, name, mount, files, bytes, replaced }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        mount = try c.decodeIfPresent(String.self, forKey: .mount) ?? ""
        files = try c.decodeIfPresent(Int.self, forKey: .files) ?? 0
        bytes = try c.decodeIfPresent(UInt64.self, forKey: .bytes) ?? 0
        replaced = try c.decodeIfPresent(Bool.self, forKey: .replaced) ?? false
    }
}

/// `asset_remove` result from gizlet-card 0.6.0+.
public struct CardAssetRemoveResult: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var removed: Bool
    public var files: Int
    public var bytes: UInt64

    public init(id: String, name: String, removed: Bool, files: Int = 0, bytes: UInt64 = 0) {
        self.id = id
        self.name = name
        self.removed = removed
        self.files = files
        self.bytes = bytes
    }

    enum CodingKeys: String, CodingKey { case id, name, removed, files, bytes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        files = try c.decodeIfPresent(Int.self, forKey: .files) ?? 0
        bytes = try c.decodeIfPresent(UInt64.self, forKey: .bytes) ?? 0
    }
}

/// `uninstall`: whether the app was there to remove.
public struct CardUninstallResult: Decodable, Equatable, Sendable {
    public var removed: Bool
    public var gcRuntimes: [String]?

    enum CodingKeys: String, CodingKey {
        case removed
        case gcRuntimes = "gc_runtimes"
    }

    public init(removed: Bool, gcRuntimes: [String]? = nil) {
        self.removed = removed
        self.gcRuntimes = gcRuntimes
    }
}

/// A host file `stage` copies into `device/inbox/` under `name`; without
/// `src`, the file the inbox already has under that name, kept if it has this
/// size and SHA-256.
public struct CardStageFile: Encodable, Equatable, Sendable {
    public var name: String
    public var src: String?
    public var size: UInt64
    public var sha256: String

    public init(name: String, src: String?, size: UInt64, sha256: String) {
        self.name = name
        self.src = src
        self.size = size
        self.sha256 = sha256
    }
}

/// A host folder `stage` copies into `device/inbox/` under `name`; without
/// `src`, the folder the inbox already has under that name, kept as it is.
public struct CardStageDirectory: Encodable, Equatable, Sendable {
    public var name: String
    public var src: String?

    public init(name: String, src: String?) {
        self.name = name
        self.src = src
    }
}

// MARK: Client

/// Talks to one `gizlet-card serve`: one request at a time, each answered by
/// zero or more progress events and then its result or error.
public final class CardToolClient: @unchecked Sendable {
    private let transport: CardToolTransport
    private let queue = DispatchQueue(label: "io.gizlet.card-tool")
    private var nextID = 1
    private var ended = false
    /// The most an answer line may hold; `info` lists every package's manifest.
    static let lineLimit = 32 << 20

    public init(transport: CardToolTransport) {
        self.transport = transport
    }

    public func open() async throws -> CardOpenState {
        try await call("open", [:], as: CardOpenState.self)
    }

    public func info() async throws -> CardContents {
        try await call("info", [:], as: CardContents.self)
    }

    public func check() async throws -> CardCheck {
        try await call("check", [:], as: CardCheck.self)
    }

    /// Writes `files` and `dirs` into the inbox, then `plan` (nil removes
    /// `plan.json`), deletes what the plan no longer references and reads it all back.
    public func stage(plan: InboxPlan?, files: [CardStageFile], dirs: [CardStageDirectory],
                      progress: (@Sendable (CardProgress) -> Void)? = nil) async throws -> CardStageResult {
        let planObject: Any = try plan.map { try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode($0)) } ?? NSNull()
        let fileObjects = try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(files))
        let dirObjects = try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(dirs))
        return try await call("stage", ["plan": planObject, "files": fileObjects, "dirs": dirObjects], as: CardStageResult.self, progress: progress)
    }

    /// Installs a package on the card at once, as the handheld's installer would
    /// (gizlet-card 0.2.0 and later; runtimes since 0.4.0). Services go through the inbox instead.
    public func install(_ request: CardInstallRequest, progress: (@Sendable (CardProgress) -> Void)? = nil) async throws -> CardInstallResult {
        try await call("install", request.arguments, as: CardInstallResult.self, progress: progress)
    }

    /// Uninstalls a package on the card at once, keeping every profile's saves of it.
    public func uninstall(_ id: String, kind: PackageKind? = nil) async throws -> CardUninstallResult {
        var args: [String: Any] = [CardInstallRequest.appKey: id]
        if let kind { args["kind"] = kind.rawValue }
        return try await call("uninstall", args, as: CardUninstallResult.self)
    }

    /// Installs or replaces a single hosted `.gzla` DLC pack on an installed app (gizlet-card 0.6.0+).
    /// Translates `unsupported`/`invalid` unknown-op responses from older gizlet-card binaries (e.g. v0.5.0) into `card_tool_upgrade_required`.
    public func assetAdd(_ request: CardAssetAddRequest, progress: (@Sendable (CardProgress) -> Void)? = nil) async throws -> CardAssetAddResult {
        do {
            return try await call("asset_add", request.arguments, as: CardAssetAddResult.self, progress: progress)
        } catch let error as CardToolError where Self.isUnknownOperation(error) {
            throw CardToolError(code: "card_tool_upgrade_required",
                                message: "Managing individual DLC packs on a card requires gizlet-card 0.6.0 or later")
        }
    }

    /// Removes an optional hosted DLC pack from an installed app on the card (gizlet-card 0.6.0+).
    /// Translates `unsupported`/`invalid` unknown-op responses from older gizlet-card binaries (e.g. v0.5.0) into `card_tool_upgrade_required`.
    public func assetRemove(app id: String, name: String) async throws -> CardAssetRemoveResult {
        do {
            return try await call("asset_remove", [CardInstallRequest.appKey: id, "name": name], as: CardAssetRemoveResult.self)
        } catch let error as CardToolError where Self.isUnknownOperation(error) {
            throw CardToolError(code: "card_tool_upgrade_required",
                                message: "Removing individual DLC packs from a card requires gizlet-card 0.6.0 or later")
        }
    }

    private static func isUnknownOperation(_ error: CardToolError) -> Bool {
        guard error.code == "unsupported" || error.code == "invalid" else { return false }
        let msg = error.message.lowercased()
        return msg.contains("unknown operation") || msg.contains("unknown op")
    }

    public func list(_ path: String) async throws -> [CardFileEntry] {
        struct Listing: Decodable { var entries: [CardFileEntry] }
        return try await call("ls", ["path": path], as: Listing.self).entries
    }

    /// Copies `path` out to `destination`, which must not exist yet.
    public func get(_ path: String, to destination: URL, progress: (@Sendable (CardProgress) -> Void)? = nil) async throws -> CardGetResult {
        try await call("get", ["path": path, "dest": destination.path, "names": "macos"], as: CardGetResult.self, progress: progress)
    }

    /// Copies a host file or folder into the folder `path`.
    public func put(_ source: URL, into path: String, progress: (@Sendable (CardProgress) -> Void)? = nil) async throws -> CardPutResult {
        try await call("put", ["src": source.path, "path": path], as: CardPutResult.self, progress: progress)
    }

    public func remove(_ path: String) async throws {
        struct Empty: Decodable {}
        _ = try await call("rm", ["path": path], as: Empty.self)
    }

    /// Marks the filesystem valid again when this helper changed it, checks it and closes it.
    public func close() async throws -> CardCloseResult {
        let result = try await call("close", [:], as: CardCloseResult.self)
        queue.sync { ended = true }
        transport.finish()
        return result
    }

    /// Stops the helper without closing the filesystem.
    public func terminate() {
        transport.terminate()
    }

    /// Sends one request and waits for its answer, passing on its progress events.
    public func call<T: Decodable>(_ op: String, _ arguments: [String: Any], as type: T.Type,
                                   progress: (@Sendable (CardProgress) -> Void)? = nil) async throws -> T {
        var object = arguments
        object["op"] = op
        let request = UncheckedSendable(object)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async { [self] in
                do {
                    continuation.resume(returning: try exchange(request.value, as: T.self, progress: progress))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func exchange<T: Decodable>(_ request: [String: Any], as type: T.Type, progress: (@Sendable (CardProgress) -> Void)?) throws -> T {
        guard !ended else { throw CardToolError(code: "exited", message: "gizlet-card has closed the card") }
        let id = nextID
        nextID += 1
        var object = request
        object["id"] = id
        let line = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        do {
            try transport.send(line)
        } catch {
            throw CardToolError(code: "exited", message: "gizlet-card stopped before it was asked (\(error.localizedDescription))")
        }
        while true {
            guard let answer = try transport.receiveLine() else {
                ended = true
                throw CardToolError(code: "exited", message: "gizlet-card stopped before it answered")
            }
            guard answer.count <= Self.lineLimit,
                  let event = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else {
                throw CardToolError(code: "protocol", message: "gizlet-card sent an answer this version cannot read")
            }
            guard (event["id"] as? NSNumber)?.intValue == id else { continue }
            if let report = event["progress"] as? [String: Any] {
                progress?(CardProgress(done: (report["done"] as? NSNumber)?.uint64Value ?? 0,
                                       total: (report["total"] as? NSNumber)?.uint64Value ?? 0,
                                       name: report["name"] as? String))
                continue
            }
            return try Self.decode(event, as: type)
        }
    }

    /// The result of a response object (`{"ok":true,"result":…}`), or its error thrown.
    static func decode<T: Decodable>(_ event: [String: Any], as type: T.Type) throws -> T {
        guard let ok = event["ok"] as? Bool else {
            throw CardToolError(code: "protocol", message: "gizlet-card sent an answer without ok")
        }
        guard ok else {
            let error = event["error"] as? [String: Any] ?? [:]
            let offset = (error["offset"] as? NSNumber).flatMap { $0.int64Value >= 0 ? UInt64($0.int64Value) : nil }
            throw CardToolError(code: error["code"] as? String ?? "io", message: error["message"] as? String ?? "gizlet-card failed",
                                needed: (error["needed"] as? NSNumber)?.uint64Value, free: (error["free"] as? NSNumber)?.uint64Value,
                                offset: offset)
        }
        let result = event["result"] ?? [String: Any]()
        do {
            let data = try JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed])
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CardToolError(code: "protocol", message: "gizlet-card sent a result this version cannot read")
        }
    }
}

/// Moves a value this file builds and does not share across an isolation boundary.
struct UncheckedSendable<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

// MARK: Process

/// Runs the bundled `gizlet-card`, given the card as an inherited descriptor
/// (`--fd 3`, from `authopen`) or as a path, and speaks to it over pipes.
public final class CardToolProcess: CardToolTransport, @unchecked Sendable {
    public enum Device: Sendable {
        /// An open read/write descriptor, passed to the helper as descriptor 3.
        case descriptor(Int32)
        case path(String)
    }

    public let pid: pid_t
    private let input: Int32
    private let output: Int32
    private let errors: Int32
    private var buffer = Data()
    private let lock = NSLock()
    private var stderrTail = Data()
    private var exited = false
    private var exitStatus: Int32 = 0
    private let stderrDone = DispatchSemaphore(value: 0)

    /// The `gizlet-card` inside the app, beside its main executable.
    public static var bundled: URL? {
        Bundle.main.url(forAuxiliaryExecutable: "gizlet-card").flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }

    /// Starts `tool [--fd 3 | --device PATH] [--offset N] [--any-uuid] [--target-bytes N] ARGUMENTS…`.
    public init(tool: URL, device: Device, offset: UInt64?, anyUUID: Bool = false,
                targetBytes: UInt64? = nil, arguments: [String] = ["serve"]) throws {
        var options: [String] = []
        switch device {
        case .descriptor: options += ["--fd", "3"]
        case .path(let path): options += ["--device", path]
        }
        if let offset { options += ["--offset", String(offset)] }
        if anyUUID { options.append("--any-uuid") }
        if let targetBytes { options += ["--target-bytes", String(targetBytes)] }
        let argv = [tool.path] + options + arguments

        var stdinPipe: [Int32] = [-1, -1], stdoutPipe: [Int32] = [-1, -1], stderrPipe: [Int32] = [-1, -1]
        guard pipe(&stdinPipe) == 0 else { throw Self.posix("cannot start gizlet-card") }
        guard pipe(&stdoutPipe) == 0 else {
            stdinPipe.forEach { Darwin.close($0) }
            throw Self.posix("cannot start gizlet-card")
        }
        guard pipe(&stderrPipe) == 0 else {
            (stdinPipe + stdoutPipe).forEach { Darwin.close($0) }
            throw Self.posix("cannot start gizlet-card")
        }
        // This side's ends stay out of every other child the app starts.
        for fd in [stdinPipe[1], stdoutPipe[0], stderrPipe[0]] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Only the descriptors named below reach the helper.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], 2)
        // The card goes to descriptor 3. One numbered 3 or lower already is moved
        // out of the way first, so the dup clears its close-on-exec flag.
        var moved: Int32 = -1
        if case .descriptor(let fd) = device {
            if fd <= 3 { moved = fcntl(fd, F_DUPFD_CLOEXEC, 10) }
            posix_spawn_file_actions_adddup2(&actions, moved >= 0 ? moved : fd, 3)
        }
        defer { if moved >= 0 { Darwin.close(moved) } }
        let cArguments: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        let variables: [String] = ["PATH=/usr/bin:/bin", "LC_ALL=C"]
        let environment: [UnsafeMutablePointer<CChar>?] = variables.map { strdup($0) } + [nil]
        defer {
            cArguments.forEach { free($0) }
            environment.forEach { free($0) }
        }
        var child: pid_t = 0
        let status = posix_spawn(&child, tool.path, &actions, &attributes, cArguments, environment)
        Darwin.close(stdinPipe[0])
        Darwin.close(stdoutPipe[1])
        Darwin.close(stderrPipe[1])
        guard status == 0 else {
            [stdinPipe[1], stdoutPipe[0], stderrPipe[0]].forEach { Darwin.close($0) }
            throw CardToolError(code: "missing", message: "cannot start gizlet-card: \(String(cString: strerror(status)))")
        }
        pid = child
        input = stdinPipe[1]
        output = stdoutPipe[0]
        errors = stderrPipe[0]
        // A helper that exits must not make writing to its input kill the app.
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        let stderrFD = errors
        Thread.detachNewThread { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(stderrFD, &chunk, chunk.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                self?.appendStderr(Data(chunk[0..<count]))
            }
            // The reader owns its end: it is closed only once nothing reads it.
            Darwin.close(stderrFD)
            self?.stderrDone.signal()
        }
    }

    deinit {
        terminate()
        Darwin.close(output)
    }

    private static func posix(_ what: String) -> CardToolError {
        CardToolError(code: "io", message: "\(what): \(String(cString: strerror(errno)))")
    }

    private func appendStderr(_ data: Data) {
        lock.lock()
        stderrTail.append(data)
        if stderrTail.count > 16 << 10 { stderrTail = stderrTail.suffix(16 << 10) }
        lock.unlock()
    }

    /// The last 16 KiB the helper wrote to its standard error, for the log.
    public var diagnostics: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: stderrTail, as: UTF8.self)
    }

    public func send(_ line: Data) throws {
        var bytes = line
        bytes.append(0x0A)
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(input, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Self.posix("cannot reach gizlet-card")
                }
                offset += written
            }
        }
    }

    public func receiveLine() throws -> Data? {
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                return Data(line)
            }
            guard buffer.count <= CardToolClient.lineLimit else {
                throw CardToolError(code: "protocol", message: "gizlet-card sent an answer that is too long")
            }
            let count = read(output, &chunk, chunk.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw Self.posix("cannot read from gizlet-card")
            }
            if count == 0 {
                guard !buffer.isEmpty else { return nil }
                let rest = buffer
                buffer.removeAll()
                return rest
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    public func finish() {
        lock.lock()
        let first = !exited
        exited = true
        lock.unlock()
        guard first else { return }
        Darwin.close(input)
        waitForExit(seconds: 30)
    }

    public func terminate() {
        lock.lock()
        let first = !exited
        exited = true
        lock.unlock()
        guard first else { return }
        Darwin.close(input)
        kill(pid, SIGTERM)
        waitForExit(seconds: 5)
    }

    /// Waits for the helper to exit, killing it after `seconds`.
    private func waitForExit(seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid || (result < 0 && errno != EINTR) { break }
            if Date() > deadline {
                kill(pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                break
            }
            usleep(20_000)
        }
        exitStatus = status
    }

    /// Builds the CLI arguments for `gizlet-card grow`, optionally capping partition 3 at
    /// `targetBytes` (`gizlet-card` v0.7.0+ `--target-bytes` flag).
    public static func growArguments(device: Device, targetBytes: UInt64? = nil) -> [String] {
        var args: [String] = []
        switch device {
        case .descriptor: args += ["--fd", "3"]
        case .path(let path): args += ["--device", path]
        }
        if let targetBytes { args += ["--target-bytes", String(targetBytes)] }
        args.append("grow")
        return args
    }

    /// Runs one-shot `gizlet-card grow` on `device`, optionally capping partition 3 to `targetBytes`.
    public static func grow(tool: URL, device: Device, targetBytes: UInt64? = nil) throws -> CardGrowResult {
        try run(tool: tool, device: device, offset: nil, targetBytes: targetBytes, command: ["grow"], as: CardGrowResult.self)
    }

    /// Runs a one-shot command (`grow`) to its end and returns its result.
    public static func run<T: Decodable>(tool: URL, device: Device, offset: UInt64? = nil,
                                         targetBytes: UInt64? = nil, command: [String], as type: T.Type) throws -> T {
        let process = try CardToolProcess(tool: tool, device: device, offset: offset,
                                          targetBytes: targetBytes, arguments: command)
        Darwin.close(process.input)
        var last: [String: Any]?
        while let line = try process.receiveLine() {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if event["progress"] != nil { continue }
            last = event
        }
        process.lock.lock()
        process.exited = true
        process.lock.unlock()
        process.waitForExit(seconds: 600)
        _ = process.stderrDone.wait(timeout: .now() + 2)
        guard let last else {
            let detail = process.diagnostics.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CardToolError(code: "exited", message: "gizlet-card \(command.joined(separator: " ")) gave no answer\(detail.isEmpty ? "" : ": \(detail.suffix(400))")")
        }
        if last["ok"] != nil { return try CardToolClient.decode(last, as: type) }
        // A bare result object, from a one-shot command that prints only its result.
        return try CardToolClient.decode(["ok": exitedNormally(process.exitStatus), "result": last,
                                          "error": ["code": "io", "message": "gizlet-card \(command.joined(separator: " ")) failed"]], as: type)
    }
}

/// Whether a `waitpid` status is a normal exit with status 0.
private func exitedNormally(_ status: Int32) -> Bool { status & 0x7F == 0 && (status >> 8) & 0xFF == 0 }
