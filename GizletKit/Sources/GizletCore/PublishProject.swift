import Foundation

/// Why a project folder cannot be uploaded as it is.
public enum PublishProjectError: Error, Equatable, LocalizedError {
    /// The folder has no `gizlet.toml`.
    case noGizletToml(String)
    /// A file changed after it was scanned, so what was handed in no longer matches it.
    case fileChanged(String)
    /// The folder is gone or cannot be read.
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .noGizletToml(let folder): "\(folder) has no gizlet.toml"
        case .fileChanged(let path): "\(path) changed after it was scanned; scan again"
        case .unreadable(let detail): detail
        }
    }
}

/// A project's `gizlet.toml`. The Launcher parses no TOML: the server's
/// `inspect` reads it. The one change it makes is the `hosted` line.
public enum GizletToml {
    public static let fileName = "gizlet.toml"

    public static func url(in folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    public static func read(in folder: URL) throws -> String {
        let file = url(in: folder)
        guard FileManager.default.fileExists(atPath: file.path) else { throw PublishProjectError.noGizletToml(folder.path) }
        do {
            return try String(contentsOf: file, encoding: .utf8)
        } catch {
            throw PublishProjectError.unreadable("\(file.path) cannot be read as UTF-8 text")
        }
    }

    /// Writes `hosted = "<key>"` into the project's `gizlet.toml`, keeping everything else.
    public static func writeHosted(_ key: String, in folder: URL) throws {
        let text = try read(in: folder)
        let updated = settingHosted(key, in: text)
        guard updated != text else { return }
        do {
            try Data(updated.utf8).write(to: url(in: folder), options: .atomic)
        } catch {
            throw PublishProjectError.unreadable("\(url(in: folder).path) cannot be written: \(error.localizedDescription)")
        }
    }

    /// `text` with the top-level key `hosted = "<key>"`: a top-level `hosted` that is
    /// there gets the new value; otherwise the line goes after the last top-level
    /// key, before the first `[table]`, as a key below a table header belongs to that
    /// table. Strings, comments and values over several lines are skipped as such,
    /// so a `[` inside them is never taken for a table.
    public static func settingHosted(_ key: String, in text: String) -> String {
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: "\n")
        let carriage = newline == "\r\n" ? "\r" : ""
        let line = "hosted = \"\(key)\"" + carriage

        var scanner = Scanner()
        var lastStatementEnd: Int?
        var hosted: (start: Int, end: Int)?
        var statementStart: Int?
        var statementIsHosted = false
        for (index, content) in lines.enumerated() {
            if scanner.atStatementStart {
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("[") { break }
                if !trimmed.isEmpty && !trimmed.hasPrefix("#") {
                    statementStart = index
                    statementIsHosted = isHostedKey(trimmed)
                }
            }
            scanner.scan(content)
            if scanner.atStatementStart, let start = statementStart {
                lastStatementEnd = index
                if statementIsHosted && hosted == nil { hosted = (start, index) }
                statementStart = nil
                statementIsHosted = false
            }
        }
        if let hosted {
            lines.replaceSubrange(hosted.start...hosted.end, with: [line])
        } else if let end = lastStatementEnd {
            lines.insert(line, at: end + 1)
        } else {
            lines.insert(line, at: 0)
        }
        return lines.joined(separator: "\n")
    }

    /// Whether a top-level statement sets `hosted` (bare or quoted).
    private static func isHostedKey(_ statement: String) -> Bool {
        for quoted in ["hosted", "\"hosted\"", "'hosted'"] where statement.hasPrefix(quoted) {
            if statement.dropFirst(quoted.count).trimmingCharacters(in: .whitespaces).hasPrefix("=") { return true }
        }
        return false
    }

    /// Follows TOML's strings, comments and brackets line by line, to tell where a statement ends.
    private struct Scanner {
        var multiBasic = false
        var multiLiteral = false
        var depth = 0

        var atStatementStart: Bool { !multiBasic && !multiLiteral && depth == 0 }

        mutating func scan(_ line: String) {
            let characters = Array(line)
            var index = 0
            func starts(_ token: String) -> Bool {
                let token = Array(token)
                return index + token.count <= characters.count && Array(characters[index..<index + token.count]) == token
            }
            while index < characters.count {
                let character = characters[index]
                if multiBasic {
                    if character == "\\" { index += 2; continue }
                    if starts("\"\"\"") { multiBasic = false; index += 3; continue }
                    index += 1
                } else if multiLiteral {
                    if starts("'''") { multiLiteral = false; index += 3; continue }
                    index += 1
                } else if character == "#" {
                    return
                } else if starts("\"\"\"") {
                    multiBasic = true
                    index += 3
                } else if starts("'''") {
                    multiLiteral = true
                    index += 3
                } else if character == "\"" {
                    index += 1
                    while index < characters.count && characters[index] != "\"" {
                        index += characters[index] == "\\" ? 2 : 1
                    }
                    index += 1
                } else if character == "'" {
                    index += 1
                    while index < characters.count && characters[index] != "'" { index += 1 }
                    index += 1
                } else {
                    if character == "[" || character == "{" { depth += 1 }
                    if character == "]" || character == "}" { depth = max(0, depth - 1) }
                    index += 1
                }
            }
        }
    }
}

/// A store file `gizlet.toml` names, found in the project.
public struct ProjectFile: Equatable, Sendable {
    public var path: String
    public var url: URL
    public var size: UInt64
    public var sha256: String
    /// When it was modified as it was hashed; a file changed since is not sent.
    public var modified: Date
}

/// The package a project has for one `[[packages]]` entry: the newest `.gzl` of its target and tier.
public struct ProjectPackage: Equatable, Sendable {
    public var url: URL
    public var target: String
    public var tier: String
    /// `gizlet-os`, `windows`, `macos` or `web`, from `inspect`.
    public var platform: String
    public var size: UInt64
    public var sha256: String
    public var modified: Date
}

/// A `.gzl` found in the packages folder, by its `manifest.json`.
public struct FoundPackage: Equatable, Sendable {
    public var url: URL
    public var target: String
    public var tier: String
    public var size: UInt64
    public var modified: Date
}

/// What a project folder holds for a build: its `gizlet.toml`, the store files
/// it names and the newest package for each `[[packages]]` entry.
public struct ProjectScan: Equatable, Sendable {
    public var folder: URL
    public var packageFolder: URL
    public var gizletToml: String
    public var inspect: HostedInspect
    public var files: [ProjectFile]
    /// Store art paths absent locally that will be reused from the previous ready release.
    public var reusedFiles: [String]
    public var packages: [ProjectPackage]
    public var missingPackages: [HostedInspect.Package]
    public var missingFiles: [String]

    /// Whether everything `gizlet.toml` lists is there (or reusable from the previous release), so it can be uploaded.
    public var isComplete: Bool { missingPackages.isEmpty && missingFiles.isEmpty }
    public var totalBytes: UInt64 { files.reduce(0) { $0 + $1.size } + packages.reduce(0) { $0 + $1.size } }

    public var buildArt: [BuildArt] {
        files.map { BuildArt.file(path: $0.path, size: $0.size, sha256: $0.sha256) }
            + reusedFiles.map { BuildArt.reuse(path: $0) }
    }
    public var buildPackages: [BuildPackage] { packages.map { BuildPackage(target: $0.target, tier: $0.tier, size: $0.size, sha256: $0.sha256) } }

    /// Names what would be uploaded: equal fingerprints mean nothing changed since that build.
    public var fingerprint: String {
        let lines = ["toml \(sha256(of: Data(gizletToml.utf8)))"]
            + files.map { "file \($0.path) \($0.sha256)" }.sorted()
            + reusedFiles.map { "reuse \($0)" }.sorted()
            + packages.map { "package \($0.target) \($0.tier) \($0.sha256)" }.sorted()
        return sha256(of: Data(lines.joined(separator: "\n").utf8))
    }

    /// The local file holding `sha256`, to upload it.
    public func file(for sha256: String) -> URL? {
        packages.first { $0.sha256 == sha256 }?.url ?? files.first { $0.sha256 == sha256 }?.url
    }

    /// What a blob is, for progress: a package's platform, or `files` for store files.
    public func platform(for sha256: String) -> String {
        packages.first { $0.sha256 == sha256 }?.platform ?? "files"
    }
}

/// Reads a project folder for a build. Hashes are kept by path, size and
/// modification date, so scanning again only hashes what changed.
public final class ProjectScanner: @unchecked Sendable {
    private let lock = NSLock()
    private var hashes: [String: (size: UInt64, modified: Date, sha256: String)] = [:]

    public init() {}

    /// `dist/` when the project has one, else the project folder itself.
    public static func packageFolder(in folder: URL) -> URL {
        let dist = folder.appendingPathComponent("dist", isDirectory: true)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: dist.path, isDirectory: &isDirectory) && isDirectory.boolValue ? dist : folder
    }

    /// The `.gzl` files directly in `folder` whose manifest reads, the newest
    /// (by modification date) for each target and tier.
    public static func newestPackages(in folder: URL) -> [FoundPackage] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        var newest: [String: FoundPackage] = [:]
        for url in items where url.pathExtension.lowercased() == "gzl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let manifest = try? AppLibrary.readManifest(of: url)
            else { continue }
            let found = FoundPackage(url: url, target: manifest.target, tier: manifest.tier, size: UInt64(values.fileSize ?? 0),
                                     modified: values.contentModificationDate ?? .distantPast)
            let slot = "\(found.target)\n\(found.tier)"
            if let current = newest[slot], current.modified > found.modified || (current.modified == found.modified && current.url.lastPathComponent > found.url.lastPathComponent) {
                continue
            }
            newest[slot] = found
        }
        return newest.values.sorted { ($0.target, $0.tier) < ($1.target, $1.tier) }
    }

    /// Scans `folder` against what `inspect` read from its `gizlet.toml`, reading only the exact
    /// store art paths named in `gizlet.toml` (reusing any missing path listed in `reusableArt`)
    /// and the `.gzl` files in `dist/` (or `folder`). Never recursively walks the project folder.
    public func scan(folder: URL, gizletToml: String, inspect: HostedInspect, reusableArt: Set<String> = [],
                     hashed: (@Sendable (UInt64) -> Void)? = nil) throws -> ProjectScan {
        var done: UInt64 = 0
        var files: [ProjectFile] = []
        var reusedFiles: [String] = []
        var missingFiles: [String] = []
        // A store file is public once uploaded: one reached through a link out of the project is not taken.
        let base = folder.resolvingSymlinksInPath().path + "/"
        for path in inspect.files {
            let url = folder.appendingPathComponent(path)
            guard relativePathProblem(path) == nil else {
                missingFiles.append(path)
                continue
            }
            if url.resolvingSymlinksInPath().path.hasPrefix(base), let info = Self.info(url) {
                let sha = try hash(url, size: info.size, modified: info.modified) { done += $0; hashed?(done) }
                files.append(ProjectFile(path: path, url: url, size: info.size, sha256: sha, modified: info.modified))
            } else if reusableArt.contains(path) {
                reusedFiles.append(path)
            } else {
                missingFiles.append(path)
            }
        }
        let packageFolder = Self.packageFolder(in: folder)
        let found = Self.newestPackages(in: packageFolder)
        var packages: [ProjectPackage] = []
        var missingPackages: [HostedInspect.Package] = []
        for wanted in inspect.packages {
            guard let package = found.first(where: { $0.target == wanted.target && $0.tier == wanted.tier }) else {
                missingPackages.append(wanted)
                continue
            }
            let sha = try hash(package.url, size: package.size, modified: package.modified) { done += $0; hashed?(done) }
            packages.append(ProjectPackage(url: package.url, target: package.target, tier: package.tier, platform: wanted.platform,
                                           size: package.size, sha256: sha, modified: package.modified))
        }
        return ProjectScan(folder: folder, packageFolder: packageFolder, gizletToml: gizletToml, inspect: inspect, files: files,
                           reusedFiles: reusedFiles, packages: packages, missingPackages: missingPackages, missingFiles: missingFiles)
    }

    public static func info(_ url: URL) -> (size: UInt64, modified: Date)? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true
        else { return nil }
        return (UInt64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
    }

    private func hash(_ url: URL, size: UInt64, modified: Date, progress: (UInt64) -> Void) throws -> String {
        if let known = lock.withLock({ hashes[url.path] }), known.size == size, known.modified == modified {
            progress(size)
            return known.sha256
        }
        var last: Int64 = 0
        let sha: String
        do {
            sha = try withoutActuallyEscaping(progress) { progress in
                try GizletCore.sha256(of: url) { total in
                    progress(UInt64(total - last))
                    last = total
                }
            }
        } catch {
            throw PublishProjectError.unreadable("\(url.path) cannot be read: \(error.localizedDescription)")
        }
        lock.withLock { hashes[url.path] = (size, modified, sha) }
        return sha
    }
}
