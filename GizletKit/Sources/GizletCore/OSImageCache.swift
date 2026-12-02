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

    public init(root: URL, session: URLSession = .shared) {
        self.root = root
        self.session = session
    }

    private func receipt(in folder: URL) -> Receipt? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("current.json")),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              ReleaseVersion(receipt.tag)?.tag == receipt.tag, receipt.size > 0, isSHA256Hex(receipt.sha256) else { return nil }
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
                      let image = receipt(in: boardFolder)?.image(in: boardFolder),
                      let attributes = try? files.attributesOfItem(atPath: image.url.path),
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      attributes[.size] as? UInt64 == image.size else { continue }
                installed[board] = image
            }
        }
        return installed
    }

    public func discard(_ board: OSBoard, ifMatching image: PreparedImage) throws {
        let folder = root.appendingPathComponent(board.id, isDirectory: true)
        guard receipt(in: folder)?.image(in: folder) == image else { return }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("current.json"))
        try? FileManager.default.removeItem(at: image.url)
    }

    public func install(_ release: OSImageRelease, for board: OSBoard, previousDownloads: URL? = nil,
                        progress: @escaping @Sendable (PreparePhase, UInt64, UInt64?) -> Void) async throws -> PreparedImage {
        let files = FileManager.default
        let folder = root.appendingPathComponent(board.id, isDirectory: true)
        let identifier = UUID()
        guard ReleaseVersion(release.tag)?.tag == release.tag, relativePathProblem(release.fileName) == nil else {
            throw FlashError.release("invalid release image location")
        }
        try files.ensureDirectory(folder)
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? files.removeItem(at: staging) }
        if board == .r36s, let previousDownloads {
            let relative = "\(release.tag)/\(release.fileName)"
            let candidate = previousDownloads.appendingPathComponent(relative)
            if files.fileExists(atPath: candidate.path) {
                let destination = staging.appendingPathComponent(relative)
                try files.ensureDirectory(destination.deletingLastPathComponent())
                try? files.linkItem(at: candidate, to: destination)
            }
        }
        let pending = folder.appendingPathComponent(".partial-\(release.tag)")
        let stagedFolder = staging.appendingPathComponent(release.tag)
        let partial = stagedFolder.appendingPathComponent(release.fileName).appendingPathExtension("part")
        try files.ensureDirectory(stagedFolder)
        if files.fileExists(atPath: pending.path) { try? files.moveItem(at: pending, to: partial) }
        let prepared: PreparedImage
        do {
            prepared = try await ImagePreparer(cache: staging, session: session).prepare(.release(release), progress: progress)
        } catch {
            if files.fileExists(atPath: partial.path) { try? files.moveItem(at: partial, to: pending) }
            throw error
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
        return image
    }
}
