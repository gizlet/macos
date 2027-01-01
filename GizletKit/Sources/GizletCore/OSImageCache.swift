import Foundation

public struct OSImageCache: Sendable {
    private struct Receipt: Codable {
        let file: UUID
        let tag: String
        let size: UInt64
        let sha256: String
        let isGizletR36S: Bool

        func image(in folder: URL) -> PreparedImage {
            PreparedImage(url: folder.appendingPathComponent("\(file.uuidString).img"), size: size,
                          sha256: sha256, isGizletR36S: isGizletR36S, releaseTag: tag)
        }
    }

    let root: URL
    let session: URLSession

    public init(root: URL, session: URLSession = GizletHTTP.session) {
        self.root = root
        self.session = session
    }

    private func receipt(in folder: URL) -> Receipt? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("current.json")),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              OSReleaseVersion(receipt.tag)?.tag == receipt.tag, receipt.size > 0, isSHA256Hex(receipt.sha256) else { return nil }
        return receipt
    }

    public func installed() -> [OSBoard: PreparedImage] {
        let files = FileManager.default
        var installed: [OSBoard: PreparedImage] = [:]
        for vendor in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] {
            let folder = root.appendingPathComponent(vendor)
            for model in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] {
                let boardFolder = folder.appendingPathComponent(model)
                guard let board = OSBoard(vendor: vendor, model: model),
                      var image = receipt(in: boardFolder)?.image(in: boardFolder),
                      let attributes = try? files.attributesOfItem(atPath: image.url.path),
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      attributes[.size] as? UInt64 == image.size else { continue }
                // Receipts cached by older versions before multi-SoC support marked non-RK3326 images false.
                if !image.isGizletR36S, ImagePreparer.looksLikeGizletOS(image.url) {
                    image.isGizletR36S = true
                }
                installed[board] = image
            }
        }
        return installed
    }

    public func discard(_ board: OSBoard, ifMatching image: PreparedImage) throws {
        let folder = root.appendingPathComponent(board.id, isDirectory: true)
        // Compare stable image identity rather than `isGizletR36S`, which `installed()` may heal in memory for legacy receipts.
        guard let current = receipt(in: folder)?.image(in: folder),
              current.url == image.url,
              current.size == image.size,
              current.sha256 == image.sha256,
              current.releaseTag == image.releaseTag else { return }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("current.json"))
        try? FileManager.default.removeItem(at: image.url)
    }

    /// Removes the board's cached image, receipt, orphaned `.img` files, and any staged `.incoming` download.
    /// Acquires `.install.lock` non-blocking so deletion never races an active install.
    public func remove(_ board: OSBoard) throws {
        let files = FileManager.default
        let folder = root.appendingPathComponent(board.id, isDirectory: true)
        guard files.fileExists(atPath: folder.path) else { return }
        let lock = open(folder.appendingPathComponent(".install.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EBUSY) }
        var firstError: Error?
        let entries = try files.contentsOfDirectory(atPath: folder.path)
        for name in entries where name != ".install.lock" {
            let item = folder.appendingPathComponent(name)
            do {
                if name == "current.json" || name == ".incoming" || name.hasSuffix(".img") {
                    try files.removeItem(at: item)
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let firstError { throw firstError }
    }

    /// Removes any staged `.incoming` files for `board` without touching the installed image.
    public func removeIncoming(_ board: OSBoard) {
        let files = FileManager.default
        let folder = root.appendingPathComponent(board.id, isDirectory: true)
        guard files.fileExists(atPath: folder.path) else { return }
        let lock = open(folder.appendingPathComponent(".install.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }
        try? files.removeItem(at: folder.appendingPathComponent(".incoming", isDirectory: true))
    }

    public func install(_ release: OSImageRelease, for board: OSBoard, previousDownloads: URL? = nil,
                        progress: @escaping @Sendable (PreparePhase, UInt64, UInt64?) -> Void) async throws -> PreparedImage {
        let files = FileManager.default
        let folder = root.appendingPathComponent(board.id, isDirectory: true)
        let identifier = UUID()
        guard OSReleaseVersion(release.tag)?.tag == release.tag, relativePathProblem(release.fileName) == nil else {
            throw FlashError.release("invalid release image location")
        }
        try files.ensureDirectory(folder)
        let lock = open(folder.appendingPathComponent(".install.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EBUSY) }
        let staging = folder.appendingPathComponent(".incoming", isDirectory: true)
        if board == .r36s, let previousDownloads {
            let relative = "\(release.tag)/\(release.fileName)"
            let candidate = previousDownloads.appendingPathComponent(relative)
            if files.fileExists(atPath: candidate.path) {
                let destination = staging.appendingPathComponent(relative)
                try files.ensureDirectory(destination.deletingLastPathComponent())
                try? files.linkItem(at: candidate, to: destination)
            }
        }
        let prepared = try await ImagePreparer(cache: staging, session: session).prepare(.release(release), progress: progress)
        if Task.isCancelled {
            try? files.removeItem(at: prepared.url)
            throw CancellationError()
        }
        let next = Receipt(file: identifier, tag: release.tag, size: prepared.size, sha256: prepared.sha256, isGizletR36S: prepared.isGizletR36S)
        let image = next.image(in: folder)
        let previous = receipt(in: folder)?.image(in: folder)
        try files.moveItem(at: prepared.url, to: image.url)
        do {
            try writeAtomically(JSONEncoder().encode(next), to: folder.appendingPathComponent("current.json"))
        } catch {
            try? files.removeItem(at: image.url)
            throw error
        }
        if let previous { try? files.removeItem(at: previous.url) }
        try? files.removeItem(at: staging)
        return image
    }
}
