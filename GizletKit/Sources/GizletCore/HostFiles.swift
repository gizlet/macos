import Darwin
import Foundation

/// What files and folders take on a card: regular files in 4 KiB blocks, a
/// block per folder; links and special files are left out, as copies skip them.
public func hostBytes(_ urls: [URL]) -> UInt64 {
    var total: UInt64 = 0
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
    func add(_ values: URLResourceValues) {
        if values.isRegularFile == true {
            total += roundUpToBlock(UInt64(values.fileSize ?? 0))
        } else if values.isDirectory == true {
            total += 4096
        }
    }
    for url in urls {
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
        add(values)
        guard values.isDirectory == true else { continue }
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [])
        while let item = walker?.nextObject() as? URL {
            guard let values = try? item.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
            add(values)
        }
    }
    return total
}

/// `name` in `directory`, or `name (2).ext`, `name (3).ext`… when it is taken.
public func availableName(_ name: String, in directory: URL) -> URL {
    let first = directory.appendingPathComponent(name)
    guard FileManager.default.fileExists(atPath: first.path) else { return first }
    let ext = (name as NSString).pathExtension
    // A name that is only an extension (".profile") has none.
    let hasExtension = !ext.isEmpty && name.count > ext.count + 1
    let base = hasExtension ? (name as NSString).deletingPathExtension : name
    let suffix = hasExtension ? ".\(ext)" : ""
    var number = 2
    while true {
        let candidate = directory.appendingPathComponent("\(base) (\(number))\(suffix)")
        if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        number += 1
    }
}

/// One regular local file scheduled for transfer, with its POSIX relative destination path.
public struct HostTransferFile: Equatable, Sendable {
    public var localURL: URL
    public var relativePath: String
    public var size: UInt64

    public init(localURL: URL, relativePath: String, size: UInt64) {
        self.localURL = localURL
        self.relativePath = relativePath
        self.size = size
    }
}

/// An input or descendant skipped while scanning local files and folders.
public struct HostTransferSkipped: Equatable, Sendable {
    public var relativePath: String
    public var reason: String

    public init(relativePath: String, reason: String) {
        self.relativePath = relativePath
        self.reason = reason
    }
}

/// Error raised when a folder tree exceeds `HostTransferPlan.maxDepth` or cannot be enumerated.
public enum HostTransferScanError: Error, Equatable, LocalizedError {
    case tooDeep(String)

    public var errorDescription: String? {
        switch self {
        case .tooDeep(let path):
            return "Folders are nested more than \(HostTransferPlan.maxDepth) levels deep: \(path)"
        }
    }
}

/// Deterministic scan of mixed local files and folders for remote handheld uploads and offline TF card copies.
/// Mirrors `gizlet-card`'s safety rules: uses `lstat` so symlinks are never followed, skips OS metadata junk
/// (`._*`, `.DS_Store`, `Thumbs.db`, `desktop.ini`) and invalid POSIX names, guards against deep nesting,
/// deduplicates overlapping parent/child inputs, and emits only maximal leaf empty directories.
public struct HostTransferPlan: Equatable, Sendable {
    public static let maxDepth = 256

    public static let reasonLink = "link"
    public static let reasonSpecial = "special"
    public static let reasonSystem = "system"
    public static let reasonTooLong = "too_long"
    public static let reasonInvalid = "invalid"

    public var roots: [URL]
    public var files: [HostTransferFile]
    public var emptyDirectories: [String]
    public var totalBytes: UInt64
    public var skipped: [HostTransferSkipped]

    public var isEmpty: Bool { files.isEmpty && emptyDirectories.isEmpty }

    public init(
        roots: [URL],
        files: [HostTransferFile],
        emptyDirectories: [String],
        totalBytes: UInt64,
        skipped: [HostTransferSkipped]
    ) {
        self.roots = roots
        self.files = files
        self.emptyDirectories = emptyDirectories
        self.totalBytes = totalBytes
        self.skipped = skipped
    }

    /// Matches OS metadata junk filtered by `gizlet-card`.
    public static func isSystemJunk(_ name: String) -> Bool {
        name.hasPrefix("._")
            || name == ".DS_Store"
            || name.caseInsensitiveCompare("Thumbs.db") == .orderedSame
            || name.caseInsensitiveCompare("desktop.ini") == .orderedSame
    }

    /// Returns `nil` when `name` is a valid single POSIX segment within 255 UTF-8 bytes,
    /// or the skip reason (`reasonInvalid` / `reasonTooLong`) otherwise.
    public static func validateSegment(_ name: String) -> String? {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains("\0") {
            return reasonInvalid
        }
        if name.utf8.count > 255 {
            return reasonTooLong
        }
        return nil
    }

    /// Scans `urls` (files and/or folders) into a deterministic `HostTransferPlan`.
    public static func build(from urls: [URL]) throws -> HostTransferPlan {
        let roots = normalizeRoots(urls)
        var files: [HostTransferFile] = []
        var emptyDirs: [String] = []
        var skipped: [HostTransferSkipped] = []
        var totalBytes: UInt64 = 0

        for root in roots {
            try Task.checkCancellation()
            let name = root.lastPathComponent
            guard !name.isEmpty, name != "/" else { continue }
            _ = try scanPath(
                url: root,
                name: name,
                relativePath: name,
                depth: 0,
                files: &files,
                emptyDirs: &emptyDirs,
                skipped: &skipped,
                totalBytes: &totalBytes
            )
        }

        return HostTransferPlan(
            roots: roots,
            files: files,
            emptyDirectories: emptyDirs,
            totalBytes: totalBytes,
            skipped: skipped
        )
    }

    /// Canonicalizes the parent path (so `/var` and `/private/var` compare equal) without resolving
    /// a symlink at the leaf component itself, so `lstat` still detects dropped symlinks.
    private static func canonicalPathPreservingLeaf(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        let rawPath = standardized.path
        if rawPath == "/" { return "/" }
        let trimmed = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        let leaf = (trimmed as NSString).lastPathComponent
        let parent = (trimmed as NSString).deletingLastPathComponent
        let resolvedParent = URL(fileURLWithPath: parent).resolvingSymlinksInPath().path
        if resolvedParent == "/" { return "/" + leaf }
        return resolvedParent + "/" + leaf
    }

    private static func isNonLinkDirectory(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func normalizeRoots(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var raw: [(url: URL, canonical: String, isDir: Bool)] = []
        for url in urls where url.isFileURL {
            let canonical = canonicalPathPreservingLeaf(url)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            let isDir = isNonLinkDirectory(atPath: canonical)
            raw.append((URL(fileURLWithPath: canonical, isDirectory: isDir), canonical, isDir))
        }

        let dirPrefixes = raw.filter(\.isDir).map { $0.canonical.hasSuffix("/") ? $0.canonical : $0.canonical + "/" }
        var result: [URL] = []
        result.reserveCapacity(raw.count)
        for item in raw {
            let contained = dirPrefixes.contains { prefix in
                item.canonical.count > prefix.count && item.canonical.hasPrefix(prefix)
            }
            if !contained {
                result.append(item.url)
            }
        }
        return result
    }

    /// Scans `url` and returns `true` if it contributed at least one regular file or non-empty child.
    private static func scanPath(
        url: URL,
        name: String,
        relativePath: String,
        depth: Int,
        files: inout [HostTransferFile],
        emptyDirs: inout [String],
        skipped: inout [HostTransferSkipped],
        totalBytes: inout UInt64
    ) throws -> Bool {
        try Task.checkCancellation()
        if isSystemJunk(name) {
            skipped.append(HostTransferSkipped(relativePath: relativePath, reason: reasonSystem))
            return false
        }
        if let reason = validateSegment(name) {
            skipped.append(HostTransferSkipped(relativePath: relativePath, reason: reason))
            return false
        }
        if depth > maxDepth {
            throw HostTransferScanError.tooDeep(relativePath)
        }

        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            return false
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            skipped.append(HostTransferSkipped(relativePath: relativePath, reason: reasonLink))
            return false
        }
        if fileType == S_IFREG {
            let size = UInt64(max(0, st.st_size))
            files.append(HostTransferFile(localURL: url, relativePath: relativePath, size: size))
            totalBytes &+= size
            return true
        }
        if fileType != S_IFDIR {
            skipped.append(HostTransferSkipped(relativePath: relativePath, reason: reasonSpecial))
            return false
        }

        let childNames = try listDirectoryNames(atPath: url.path)
        let children: [(name: String, url: URL, isDir: Bool)] = childNames.map { childName in
            let childURL = url.appendingPathComponent(childName)
            var childStat = stat()
            let isDir = lstat(childURL.path, &childStat) == 0 && (childStat.st_mode & S_IFMT) == S_IFDIR
            return (childName, childURL, isDir)
        }.sorted { lhs, rhs in
            if lhs.isDir != rhs.isDir { return lhs.isDir }
            let ci = lhs.name.caseInsensitiveCompare(rhs.name)
            if ci != .orderedSame { return ci == .orderedAscending }
            return lhs.name < rhs.name
        }

        var hasAnyChildContribution = false
        var hasValidSubdir = false
        for child in children {
            try Task.checkCancellation()
            let childRel = "\(relativePath)/\(child.name)"
            if child.isDir && !isSystemJunk(child.name) && validateSegment(child.name) == nil {
                hasValidSubdir = true
            }
            if try scanPath(
                url: child.url,
                name: child.name,
                relativePath: childRel,
                depth: depth + 1,
                files: &files,
                emptyDirs: &emptyDirs,
                skipped: &skipped,
                totalBytes: &totalBytes
            ) {
                hasAnyChildContribution = true
            }
        }

        if !hasAnyChildContribution && !hasValidSubdir {
            emptyDirs.append(relativePath)
        }
        return hasAnyChildContribution
    }

    /// Reads raw POSIX directory entries (`opendir`/`readdir`) so AppleDouble (`._*`) files are visible
    /// and explicitly accounted for in `skipped`, matching `gizlet-card` identically across APFS/exFAT/SMB.
    private static func listDirectoryNames(atPath path: String) throws -> [String] {
        guard let dir = opendir(path) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        return names
    }
}
