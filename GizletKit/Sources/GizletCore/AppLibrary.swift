import CryptoKit
import Darwin
import Foundation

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
    /// Mac runs its entry. `expectedID` guards a Store install against a
    /// package that names another app. `isRunning` refuses to replace an app
    /// that is open.
    @discardableResult
    public func install(_ package: URL, expectedID: String? = nil, isRunning: (String) -> Bool = { _ in false }) throws -> InstalledApp {
        try install(package, expectedID: expectedID, origin: nil, isRunning: isRunning)
    }

    func install(_ package: URL, expectedID: String?, origin: StoreOrigin?, keeping previous: [String: Any]? = nil,
                 isRunning: (String) -> Bool) throws -> InstalledApp {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try fm.ensureDirectory(root.apps)
        let staging = root.apps.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let manifest = try unpack(package, into: staging)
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
            _ = try fm.replaceItemAt(destination, withItemAt: staging, options: [.usingNewMetadataOnly])
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.appendingPathComponent("manifest.json").path)
        guard let installed = load(manifest.id) else { throw PackageError.io("\(manifest.id) did not install") }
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
    public func uninstall(_ id: String, isRunning: (String) -> Bool = { _ in false }) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let app = load(id) else { throw PackageError.notInstalled(id) }
        if isRunning(id) { throw PackageError.running(id) }
        let fm = FileManager.default
        let doomed = root.apps.appendingPathComponent(".removing-\(UUID().uuidString)", isDirectory: true)
        try fm.moveItem(at: app.directory, to: doomed)
        try? fm.removeItem(at: doomed)
    }

    /// Removes staging folders a crash left behind.
    public func sweep() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.apps.path)) ?? [] where name.hasPrefix(".staging-") || name.hasPrefix(".removing-") {
            try? fm.removeItem(at: root.apps.appendingPathComponent(name))
        }
    }

    /// Extracts `package` into the new folder `destination`, checks every file
    /// against `CHECKSUMS` and returns its manifest.
    func unpack(_ package: URL, into destination: URL) throws -> Manifest {
        let zip = try ZipArchive(url: package)
        let total = zip.entries.reduce(UInt64(0)) { $0 + $1.size }
        guard total <= Self.maxUnpackedBytes else { throw PackageError.invalid("larger than 8 GiB unpacked") }
        guard let manifestEntry = zip.entry(named: "manifest.json") else { throw PackageError.invalid("no manifest.json") }
        guard manifestEntry.size <= Self.maxManifestBytes else { throw PackageError.invalid("manifest.json is larger than 64 KiB") }
        guard let checksumsEntry = zip.entry(named: "CHECKSUMS") else { throw PackageError.invalid("no CHECKSUMS") }
        guard checksumsEntry.size <= Self.maxChecksumsBytes else { throw PackageError.invalid("CHECKSUMS is larger than 4 MiB") }

        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        var sums: [String: String] = [:]
        for entry in zip.entries {
            let path = destination.appendingPathComponent(entry.name, isDirectory: entry.isDirectory)
            // Names are canonical and relative, but the resolved path must still stay inside.
            guard path.standardizedFileURL.path.hasPrefix(destination.standardizedFileURL.path + "/") else {
                throw PackageError.invalid("\(entry.name) is outside the package")
            }
            if entry.isDirectory {
                try fm.createDirectory(at: path, withIntermediateDirectories: true)
                continue
            }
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

        let manifest = try Manifest.parse(Data(contentsOf: destination.appendingPathComponent("manifest.json")))
        if let entryRel = manifest.nonEmptyEntry, manifest.kind != .runtime && manifest.payload == nil {
            let entry = destination.appendingPathComponent(entryRel)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: entry.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                throw PackageError.invalid("no entry file \(entryRel)")
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
        } else if manifest.kind == .app && (manifest.runner?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) && manifest.payload == nil {
            throw PackageError.invalid("missing entry")
        }
        return manifest
    }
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
