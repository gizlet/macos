import Foundation

/// A Gizlet OS release's offline system update: its signed `manifest.json`
/// and `.sig`, and the Runtime and Launcher files `ota.runtime.path` and
/// `ota.launcher.path` name, laid out as under `<site>/assets/releases/<tag>/`.
/// A handheld verifies the signature and every file again before it installs them.
public struct OSSystemBundle: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public var path: String
        public var sha256: String
        public var bytes: UInt64
    }

    public var tag: String
    public var manifest: Data
    public var signature: String
    public var base: URL
    public var runtime: File
    public var launcher: File

    /// What the folder takes on a card, in 4 KiB blocks.
    public var bytes: UInt64 {
        roundUpToBlock(UInt64(manifest.count)) + roundUpToBlock(UInt64(signature.utf8.count))
            + roundUpToBlock(runtime.bytes) + roundUpToBlock(launcher.bytes) + 4 * 4096
    }
}

/// The system update of each downloaded image's release, kept beside the
/// images in `device/launcher/os-bundles/<tag>/` so "Update System" works
/// offline. `<tag>.json` beside the folder says it is complete; the folder
/// holds only what goes on the card.
public struct OSBundleCache: Sendable {
    struct Receipt: Codable {
        var tag: String
        var bytes: UInt64
    }

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private func receipt(_ tag: String) -> URL { root.appendingPathComponent("\(tag).json") }

    /// The complete folder of release `tag`, with what it takes on a card.
    public func installed(_ tag: String) -> (folder: URL, bytes: UInt64)? {
        guard OSReleaseVersion(tag)?.tag == tag else { return nil }
        let folder = root.appendingPathComponent(tag, isDirectory: true)
        guard let data = try? Data(contentsOf: receipt(tag)), let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.tag == tag, FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) else { return nil }
        return (folder, receipt.bytes)
    }

    /// Downloads the bundle's files, checking each against the signed manifest,
    /// and keeps it as the only bundle besides those of `keeping`. Installs and
    /// pruning hold the cache's lock, across processes too: a second install of
    /// the same release waits, then finds it complete.
    public func install(_ bundle: OSSystemBundle, keeping: Set<String> = [], session: URLSession = GizletHTTP.session,
                        progress: @escaping @Sendable (UInt64, UInt64?) -> Void = { _, _ in }) async throws -> URL {
        if let existing = installed(bundle.tag) { return existing.folder }
        let lock = try await acquireLock()
        defer { releaseLock(lock) }
        if let existing = installed(bundle.tag) {
            prune(keeping: keeping.union([bundle.tag]))
            return existing.folder
        }
        let fm = FileManager.default
        let staging = root.appendingPathComponent(".incoming-\(bundle.tag)", isDirectory: true)
        try fm.ensureDirectory(staging)
        try bundle.manifest.write(to: staging.appendingPathComponent("manifest.json"))
        try Data(bundle.signature.utf8).write(to: staging.appendingPathComponent("manifest.json.sig"))
        let total = bundle.runtime.bytes + bundle.launcher.bytes
        var before: UInt64 = 0
        for file in [bundle.runtime, bundle.launcher] {
            let offset = before
            try await Downloader(session: session).download(bundle.base.appendingPathComponent(file.path), to: staging.appendingPathComponent(file.path),
                                                          size: file.bytes, sha256: file.sha256) { done, _ in progress(offset + done, total) }
            before += file.bytes
        }
        // Partial downloads of a file are kept beside it until they finish; none is left now.
        for file in [bundle.runtime, bundle.launcher] {
            try? fm.removeItem(at: staging.appendingPathComponent(file.path + ".part"))
        }
        let folder = root.appendingPathComponent(bundle.tag, isDirectory: true)
        try Task.checkCancellation()
        try? fm.removeItem(at: receipt(bundle.tag))
        try? fm.removeItem(at: folder)
        try fm.moveItem(at: staging, to: folder)
        try writeAtomically(JSONEncoder().encode(Receipt(tag: bundle.tag, bytes: bundle.bytes)), to: receipt(bundle.tag))
        prune(keeping: keeping.union([bundle.tag]))
        return folder
    }

    /// Checks the bundle of `tag` on this Mac as a handheld will before it is
    /// put on a card: the manifest's signature, and the Runtime's and
    /// Launcher's sizes and SHA-256. A damaged bundle is removed, so the next
    /// Update System downloads it again.
    public func verify(_ tag: String, feed: OSReleaseFeed) async throws {
        guard let installed = installed(tag) else { throw FlashError.release("the system update of \(tag) is not on this Mac; choose Update System again") }
        let folder = installed.folder
        do {
            let manifest = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
            let signature = try String(contentsOf: folder.appendingPathComponent("manifest.json.sig"), encoding: .utf8)
            let bundle = try feed.system(manifest: manifest, signature: signature, base: URL(fileURLWithPath: folder.path, isDirectory: true))
            for file in [bundle.runtime, bundle.launcher] {
                let url = folder.appendingPathComponent(file.path)
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular, attributes[.size] as? UInt64 == file.bytes,
                      try sha256(of: url) == file.sha256 else { throw FlashError.release("\(file.path) does not match the signed manifest") }
            }
        } catch {
            let lock = try await acquireLock()
            defer { releaseLock(lock) }
            try? FileManager.default.removeItem(at: receipt(tag))
            try? FileManager.default.removeItem(at: folder)
            throw FlashError.release("the downloaded system update of \(tag) is damaged and was removed; choose Update System again to download it (\(error.localizedDescription))")
        }
    }

    /// Removes cached bundles not in `keeping` without waiting if another install holds the lock.
    public func pruneUnused(keeping: Set<String>) {
        guard let descriptor = tryAcquireLock() else { return }
        defer { releaseLock(descriptor) }
        prune(keeping: keeping)
    }

    /// Removes the bundles not in `kept`, receipt first, and what an install cut short left. Called with the lock held.
    private func prune(keeping kept: Set<String>) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name != Self.lockName {
            let tag = name.hasSuffix(".json") ? String(name.dropLast(5)) : name
            guard !kept.contains(tag) else { continue }
            if !name.hasSuffix(".json") { try? fm.removeItem(at: receipt(tag)) }
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
    }

    static let lockName = ".lock"

    private func tryAcquireLock() -> Int32? {
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        let descriptor = open(root.appendingPathComponent(Self.lockName).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Takes the cache's lock, waiting for another install without blocking a thread.
    private func acquireLock() async throws -> Int32 {
        try FileManager.default.ensureDirectory(root)
        let descriptor = open(root.appendingPathComponent(Self.lockName).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else {
                let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                close(descriptor)
                throw error
            }
            do {
                try await Task.sleep(nanoseconds: 100_000_000)
            } catch {
                close(descriptor)
                throw error
            }
        }
        return descriptor
    }

    private func releaseLock(_ descriptor: Int32) {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
