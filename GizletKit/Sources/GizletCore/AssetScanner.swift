import CoreFoundation
import CryptoKit
import Darwin
import Foundation

// MARK: - Sensitive Path Policy & Symlink Safety

/// Enforces hard-excluded system/credential directories and symlink safety (`lstat` / `O_NOFOLLOW`)
/// for both manual disk scanning and manual per-slot binding.
public enum AssetPathPolicy {
    /// Directory basenames that are never scanned or bound anywhere in a path.
    public static let forbiddenBasenamesLower: Set<String> = [
        ".ssh", ".gnupg", ".aws", ".kube", "keychains",
        "node_modules", ".git", "$recycle.bin", ".trash",
    ]

    /// Exact absolute paths that can never be selected as a scan root or binding target.
    private static let forbiddenExactPaths: Set<String> = [
        "/", "/system", "/etc", "/private/etc", "/usr", "/private",
        "/var", "/private/var", "/dev", "/bin", "/sbin", "/proc", "/sys",
        "/volumes", "/applications", "/library",
    ]

    /// System path prefixes under which nothing may be scanned or bound.
    private static let forbiddenPrefixes: [String] = [
        "/system/", "/etc/", "/private/etc/", "/usr/", "/dev/",
        "/bin/", "/sbin/", "/proc/", "/sys/",
        "/private/var/root", "/private/var/db", "/var/root", "/var/db",
    ]

    /// Returns a human-readable problem if `url` is forbidden by the sensitive-directory policy; nil when allowed.
    public static func problem(for url: URL, homeDirectory: String = NSHomeDirectory()) -> String? {
        let rawPath = normalizePath(url.standardizedFileURL.path)
        if let p = pathProblem(rawPath, homeDirectory: homeDirectory) { return p }
        // Also inspect the canonical target path if the path exists (catching `/etc` -> `/private/etc` etc.)
        // while still disallowing leaf symlinks separately where appropriate.
        let resolved = normalizePath(url.resolvingSymlinksInPath().path)
        if resolved != rawPath, let p = pathProblem(resolved, homeDirectory: homeDirectory) { return p }
        return nil
    }

    /// Returns true if a single directory entry name should be skipped during recursive traversal.
    public static func isForbiddenDirectoryName(_ name: String) -> Bool {
        forbiddenBasenamesLower.contains(name.lowercased())
    }

    private static func normalizePath(_ path: String) -> String {
        if path.count > 1 && path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }

    private static func pathProblem(_ path: String, homeDirectory: String) -> String? {
        guard path.hasPrefix("/") else { return "path must be absolute" }
        let lower = path.lowercased()
        if forbiddenExactPaths.contains(lower) {
            return "\(path) is a protected system directory"
        }
        for prefix in forbiddenPrefixes {
            if lower == prefix.dropLast() || lower.hasPrefix(prefix) {
                return "\(path) is inside a protected system directory"
            }
        }
        let home = normalizePath(URL(fileURLWithPath: homeDirectory).standardizedFileURL.path).lowercased()
        let homeResolved = normalizePath(URL(fileURLWithPath: homeDirectory).resolvingSymlinksInPath().path).lowercased()
        if lower == home || lower == homeResolved {
            return "home directory root cannot be scanned or bound directly; choose a subfolder"
        }
        let parts = path.split(separator: "/").map { String($0).lowercased() }
        for part in parts where forbiddenBasenamesLower.contains(part) {
            return "\(path) contains restricted directory \(part)"
        }
        return nil
    }

    /// True iff `url` is a symbolic link according to `lstat`.
    public static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// True iff `url` exists as a non-symlink regular file.
    public static func isRegularFileNoFollow(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    /// True iff `url` exists as a non-symlink directory.
    public static func isDirectoryNoFollow(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }
}

// MARK: - Pure Swift Aho-Corasick Multi-Pattern Trie

/// Byte-level Aho-Corasick automaton for single-pass multi-pattern literal matching
/// over the first 64 KiB of ROMs and anchor files (zero external dependencies).
public final class AhoCorasickTrie: Sendable {
    private struct Node: Sendable {
        var next: [UInt8: Int] = [:]
        var fail: Int = 0
        var outputs: [Int] = []
    }

    private let nodes: [Node]
    public let patternCount: Int

    public init(patterns: [Data]) {
        var built = [Node()]
        var count = 0
        for (patternID, pattern) in patterns.enumerated() {
            guard !pattern.isEmpty else { continue }
            var state = 0
            for byte in pattern {
                if let existing = built[state].next[byte] {
                    state = existing
                } else {
                    let nextState = built.count
                    built.append(Node())
                    built[state].next[byte] = nextState
                    state = nextState
                }
            }
            built[state].outputs.append(patternID)
            count += 1
        }

        // BFS to build failure links and propagate output lists.
        var queue: [Int] = []
        queue.reserveCapacity(built.count)
        for (_, child) in built[0].next {
            built[child].fail = 0
            queue.append(child)
        }
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for (byte, child) in built[current].next {
                var fallback = built[current].fail
                while fallback != 0 && built[fallback].next[byte] == nil {
                    fallback = built[fallback].fail
                }
                let failTarget = built[fallback].next[byte] ?? 0
                built[child].fail = failTarget
                if !built[failTarget].outputs.isEmpty {
                    built[child].outputs.append(contentsOf: built[failTarget].outputs)
                }
                queue.append(child)
            }
        }
        self.nodes = built
        self.patternCount = count
    }

    public var isEmpty: Bool { patternCount == 0 }

    /// Runs a single pass over `data` and invokes `onMatch(patternID, endOffset)` for every match.
    /// `endOffset` is the 1-based byte offset immediately after the matched pattern.
    public func search(_ data: Data, onMatch: (Int, Int) -> Void) {
        guard !isEmpty, !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            search(raw, onMatch: onMatch)
        }
    }

    public func search(_ bytes: UnsafeRawBufferPointer, onMatch: (Int, Int) -> Void) {
        guard !isEmpty, !bytes.isEmpty else { return }
        var state = 0
        for index in 0..<bytes.count {
            let byte = bytes[index]
            while state != 0 && nodes[state].next[byte] == nil {
                state = nodes[state].fail
            }
            state = nodes[state].next[byte] ?? 0
            if !nodes[state].outputs.isEmpty {
                let endPos = index + 1
                for patternID in nodes[state].outputs {
                    onMatch(patternID, endPos)
                }
            }
        }
    }

    /// Convenience returning the unique pattern IDs matched anywhere in `data`.
    public func matchedPatternIDs(in data: Data) -> Set<Int> {
        var found = Set<Int>()
        search(data) { patternID, _ in found.insert(patternID) }
        return found
    }
}

// MARK: - Steam VDF / ACF Parser

/// One installed Steam app discovered from `appmanifest_<id>.acf`.
public struct SteamInstalledApp: Equatable, Sendable {
    public var appID: UInt64
    public var name: String?
    public var installDirectory: URL

    public init(appID: UInt64, name: String? = nil, installDirectory: URL) {
        self.appID = appID
        self.name = name
        self.installDirectory = installDirectory
    }
}

/// Discovers macOS Steam libraries from `libraryfolders.vdf` and installed games from `appmanifest_*.acf`.
public enum SteamLibraryReader {
    /// Standard Steam data folder on macOS.
    public static func defaultSteamRoot(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
    }

    /// Parses Valve KeyValues (VDF/ACF) text into nested dictionaries (`[String: Any]` where values are `String` or `[String: Any]`).
    public static func parseVDF(_ text: String) -> [String: Any] {
        let tokens = tokenizeVDF(text)
        var index = 0
        return parseVDFObject(tokens: tokens, index: &index)
    }

    /// Returns all existing `<library>/steamapps/common` directories listed in `libraryfolders.vdf`
    /// (plus `<steamRoot>/steamapps/common` when present).
    public static func libraryCommonDirectories(steamRoot: URL = defaultSteamRoot()) -> [URL] {
        let steamapps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        var seen = Set<String>()
        var result: [URL] = []

        func appendCommon(of libraryRoot: URL) {
            let common = libraryRoot.appendingPathComponent("steamapps/common", isDirectory: true).standardizedFileURL
            guard AssetPathPolicy.isDirectoryNoFollow(common) else { return }
            if seen.insert(common.path.lowercased()).inserted {
                result.append(common)
            }
        }

        appendCommon(of: steamRoot)
        let vdfURL = steamapps.appendingPathComponent("libraryfolders.vdf")
        if let text = try? String(contentsOf: vdfURL, encoding: .utf8) {
            for lib in parseLibraryPaths(fromVDF: text) {
                appendCommon(of: lib)
            }
        }
        return result
    }

    /// Extracts all library root paths from `libraryfolders.vdf` text (handles both modern `"path"` objects and legacy numeric string entries).
    public static func parseLibraryPaths(fromVDF text: String) -> [URL] {
        let root = parseVDF(text)
        guard let libraries = (root["libraryfolders"] as? [String: Any])
            ?? (root["LibraryFolders"] as? [String: Any]) else { return [] }
        var seen = Set<String>()
        var urls: [URL] = []
        for (key, value) in libraries.sorted(by: { $0.key < $1.key }) {
            guard key.allSatisfy(\.isNumber) else { continue }
            let rawPath: String?
            if let dict = value as? [String: Any] {
                rawPath = dict["path"] as? String
            } else if let str = value as? String {
                rawPath = str
            } else {
                rawPath = nil
            }
            guard let rawPath, !rawPath.isEmpty else { continue }
            let url = URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
            if seen.insert(url.path.lowercased()).inserted {
                urls.append(url)
            }
        }
        return urls
    }

    /// Parses one `appmanifest_<id>.acf` file and resolves its install directory under `<steamapps>/common/<installdir>`.
    public static func parseAppManifest(_ text: String, steamappsDirectory: URL) -> SteamInstalledApp? {
        let root = parseVDF(text)
        guard let state = (root["AppState"] as? [String: Any]) ?? (root["appstate"] as? [String: Any]) else {
            return nil
        }
        guard let rawID = (state["appid"] as? String) ?? (state["AppID"] as? String),
              let appID = UInt64(rawID), appID > 0,
              let installDir = state["installdir"] as? String,
              !installDir.isEmpty,
              isValidDetectDirName(installDir) else {
            return nil
        }
        let dir = steamappsDirectory
            .appendingPathComponent("common", isDirectory: true)
            .appendingPathComponent(installDir, isDirectory: true)
            .standardizedFileURL
        return SteamInstalledApp(appID: appID, name: state["name"] as? String, installDirectory: dir)
    }

    /// Reads all `appmanifest_*.acf` entries across the given Steam library roots (or default macOS Steam libraries).
    public static func installedApps(steamRoot: URL = defaultSteamRoot()) -> [UInt64: SteamInstalledApp] {
        var libraryRoots: [URL] = [steamRoot]
        let vdfURL = steamRoot.appendingPathComponent("steamapps/libraryfolders.vdf")
        if let text = try? String(contentsOf: vdfURL, encoding: .utf8) {
            libraryRoots.append(contentsOf: parseLibraryPaths(fromVDF: text))
        }
        return installedApps(inLibraryRoots: libraryRoots)
    }

    /// Reads all `appmanifest_*.acf` entries in explicit Steam library root directories.
    public static func installedApps(inLibraryRoots libraryRoots: [URL]) -> [UInt64: SteamInstalledApp] {
        var result: [UInt64: SteamInstalledApp] = [:]
        var seenSteamapps = Set<String>()
        for libraryRoot in libraryRoots {
            let steamapps = libraryRoot.appendingPathComponent("steamapps", isDirectory: true).standardizedFileURL
            guard seenSteamapps.insert(steamapps.path.lowercased()).inserted else { continue }
            guard AssetPathPolicy.isDirectoryNoFollow(steamapps) else { continue }
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: steamapps.path)) ?? []
            for name in entries where name.hasPrefix("appmanifest_") && name.hasSuffix(".acf") {
                let acfURL = steamapps.appendingPathComponent(name)
                guard AssetPathPolicy.isRegularFileNoFollow(acfURL),
                      let text = try? String(contentsOf: acfURL, encoding: .utf8),
                      let app = parseAppManifest(text, steamappsDirectory: steamapps),
                      AssetPathPolicy.isDirectoryNoFollow(app.installDirectory) else { continue }
                result[app.appID] = app
            }
        }
        return result
    }

    private enum VDFToken {
        case string(String)
        case openBrace
        case closeBrace
    }

    private static func tokenizeVDF(_ text: String) -> [VDFToken] {
        var tokens: [VDFToken] = []
        let chars = Array(text.unicodeScalars)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == " " || c == "\t" || c == "\r" || c == "\n" {
                i += 1
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                i += 2
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "{" {
                tokens.append(.openBrace)
                i += 1
                continue
            }
            if c == "}" {
                tokens.append(.closeBrace)
                i += 1
                continue
            }
            if c == "\"" {
                i += 1
                var str = String.UnicodeScalarView()
                while i < chars.count && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < chars.count {
                        let next = chars[i + 1]
                        switch next {
                        case "n": str.append("\n")
                        case "t": str.append("\t")
                        case "\\": str.append("\\")
                        case "\"": str.append("\"")
                        default: str.append(next)
                        }
                        i += 2
                    } else {
                        str.append(chars[i])
                        i += 1
                    }
                }
                if i < chars.count && chars[i] == "\"" { i += 1 }
                tokens.append(.string(String(str)))
                continue
            }
            // Unquoted token
            var str = String.UnicodeScalarView()
            while i < chars.count {
                let u = chars[i]
                if u == " " || u == "\t" || u == "\r" || u == "\n" || u == "{" || u == "}" || u == "\"" { break }
                str.append(u)
                i += 1
            }
            if !str.isEmpty { tokens.append(.string(String(str))) }
        }
        return tokens
    }

    private static func parseVDFObject(tokens: [VDFToken], index: inout Int) -> [String: Any] {
        var dict: [String: Any] = [:]
        while index < tokens.count {
            switch tokens[index] {
            case .closeBrace:
                index += 1
                return dict
            case .openBrace:
                index += 1
            case .string(let key):
                index += 1
                guard index < tokens.count else { return dict }
                switch tokens[index] {
                case .string(let value):
                    index += 1
                    dict[key] = value
                case .openBrace:
                    index += 1
                    dict[key] = parseVDFObject(tokens: tokens, index: &index)
                case .closeBrace:
                    return dict
                }
            }
        }
        return dict
    }
}

// MARK: - Transparent .zip ROM & zip_entries Inspector

/// Central-directory-only `.zip` reader for stock-card single-ROM inspection and `zip_entries` checks.
/// Never mutates source `.zip` archives; defends against zip bombs, symlinks, encrypted entries, and nested `.zip`.
public enum RomZipInspector {
    /// Maximum uncompressed size allowed for single-ROM `.zip` inspection and full SHA-256 hashing (64 MiB).
    public static let maxRomBytes: UInt64 = 64 << 20
    private static let maxDirectoryBytes: UInt64 = 16 << 20
    private static let maxEntries = 65_535

    public struct Entry: Equatable, Sendable {
        public var name: String
        public var method: UInt16
        public var flags: UInt16
        public var compressedSize: UInt64
        public var size: UInt64
        public var localOffset: UInt64
        public var isDirectory: Bool
        public var isSymlink: Bool
        public var isEncrypted: Bool
    }

    public struct CentralDirectory: Sendable {
        public var entries: [Entry]
        public var fileLength: UInt64
    }

    /// Reads only EOCD + Central Directory of `url` using `O_RDONLY | O_NOFOLLOW`.
    /// Supports SFX-prefixed archives (such as `Balatro.exe` / Love2D fused binaries) and GBK/UTF-8 names.
    public static func readCentralDirectory(of url: URL) throws -> CentralDirectory {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw PackageError.io("cannot open \(url.lastPathComponent)")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw PackageError.invalid("\(url.lastPathComponent) is not a regular file")
        }
        let fileLength = UInt64(st.st_size)
        guard fileLength >= 22 else {
            throw PackageError.invalid("\(url.lastPathComponent) is not a zip archive")
        }
        let tailLen = Int(min(fileLength, 22 + 0xFFFF))
        let tailOffset = fileLength - UInt64(tailLen)
        let tail = try preadExact(fd: fd, offset: tailOffset, count: tailLen)
        var eocdPos = -1
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            if tail.u32(i) == 0x0605_4B50 && i + 22 + Int(tail.u16(i + 20)) == tail.count {
                eocdPos = i
                break
            }
        }
        guard eocdPos >= 0 else {
            throw PackageError.invalid("\(url.lastPathComponent) has no zip directory")
        }
        let disk = tail.u16(eocdPos + 4)
        let cdDisk = tail.u16(eocdPos + 6)
        let countDisk = tail.u16(eocdPos + 8)
        let count = tail.u16(eocdPos + 10)
        let declaredCDSize = UInt64(tail.u32(eocdPos + 12))
        let declaredCDOffset = UInt64(tail.u32(eocdPos + 16))
        guard disk == 0, cdDisk == 0, countDisk == count else {
            throw PackageError.invalid("split archives are not supported")
        }
        guard count != 0xFFFF, declaredCDSize != 0xFFFF_FFFF, declaredCDOffset != 0xFFFF_FFFF else {
            throw PackageError.invalid("ZIP64 is not supported")
        }
        guard Int(count) <= maxEntries, declaredCDSize <= maxDirectoryBytes else {
            throw PackageError.invalid("zip directory exceeds limits")
        }
        let eocdAbs = tailOffset + UInt64(eocdPos)
        guard declaredCDSize <= eocdAbs else {
            throw PackageError.invalid("damaged zip directory")
        }
        // Handle SFX prefix (e.g. Love2D fused into `.exe`): actual CD ends right at EOCD.
        let actualCDOffset: UInt64
        let sfxDelta: UInt64
        if declaredCDOffset + declaredCDSize <= eocdAbs {
            // Prefer exact declared offset if signature matches; otherwise check SFX-shifted offset.
            let candidate = try preadExact(fd: fd, offset: declaredCDOffset, count: min(4, Int(declaredCDSize)))
            if candidate.count == 4 && candidate.u32(0) == 0x0201_4B50 {
                actualCDOffset = declaredCDOffset
                sfxDelta = 0
            } else if eocdAbs >= declaredCDSize && eocdAbs - declaredCDSize >= declaredCDOffset {
                actualCDOffset = eocdAbs - declaredCDSize
                sfxDelta = actualCDOffset - declaredCDOffset
            } else {
                actualCDOffset = declaredCDOffset
                sfxDelta = 0
            }
        } else {
            throw PackageError.invalid("damaged zip directory")
        }

        let cd = try preadExact(fd: fd, offset: actualCDOffset, count: Int(declaredCDSize))
        var entries: [Entry] = []
        entries.reserveCapacity(Int(count))
        var pos = 0
        for _ in 0..<Int(count) {
            guard pos + 46 <= cd.count, cd.u32(pos) == 0x0201_4B50 else {
                throw PackageError.invalid("damaged zip central directory")
            }
            let madeBy = cd.u16(pos + 4)
            let flags = cd.u16(pos + 8)
            let method = cd.u16(pos + 10)
            let compressed = UInt64(cd.u32(pos + 20))
            let size = UInt64(cd.u32(pos + 24))
            let nameLen = Int(cd.u16(pos + 28))
            let extraLen = Int(cd.u16(pos + 30))
            let commentLen = Int(cd.u16(pos + 32))
            let external = cd.u32(pos + 38)
            let localOff = UInt64(cd.u32(pos + 42))
            let end = pos + 46 + nameLen + extraLen + commentLen
            guard end <= cd.count else { throw PackageError.invalid("damaged zip central directory") }
            guard compressed != 0xFFFF_FFFF, size != 0xFFFF_FFFF, localOff != 0xFFFF_FFFF else {
                throw PackageError.invalid("ZIP64 is not supported")
            }
            let rawName = cd.subdata(in: (pos + 46)..<(pos + 46 + nameLen))
            pos = end

            let decodedName = decodeZipEntryName(rawName, utf8Flag: (flags & 0x800) != 0)
            let isDirName = decodedName.hasSuffix("/")
            let cleanName = isDirName ? String(decodedName.dropLast()) : decodedName
            let mode = (madeBy >> 8) == 3 ? (external >> 16) : 0
            let fileType = mode & 0o170000
            let isSymlink = fileType == 0o120000
            let isDir = isDirName || fileType == 0o040000
            let isEncrypted = (flags & 0x41) != 0
            entries.append(Entry(
                name: cleanName,
                method: method,
                flags: flags,
                compressedSize: compressed,
                size: size,
                localOffset: localOff + sfxDelta,
                isDirectory: isDir,
                isSymlink: isSymlink,
                isEncrypted: isEncrypted
            ))
        }
        return CentralDirectory(entries: entries, fileLength: fileLength)
    }

    /// Finds the single valid ROM entry inside `url` matching one of `allowedExtensions` (lowercase dot-prefixed).
    /// Returns nil if encrypted, contains symlinks, contains nested `.zip`, has 0 or >1 matching entries,
    /// has path traversal, or exceeds 64 MiB uncompressed.
    public static func findSingleRomEntry(in url: URL, allowedExtensions: Set<String>) -> Entry? {
        guard let cd = try? readCentralDirectory(of: url) else { return nil }
        var matched: Entry?
        for entry in cd.entries {
            if entry.isEncrypted || entry.isSymlink { return nil }
            if entry.isDirectory { continue }
            // Ignore macOS AppleDouble / __MACOSX junk entries.
            if entry.name.hasPrefix("__MACOSX/") || entry.name.split(separator: "/").last?.hasPrefix("._") == true {
                continue
            }
            if relativePathProblem(entry.name) != nil { return nil }
            let ext = lowercaseExtension(of: entry.name)
            if ext == ".zip" { return nil } // Reject nested .zip archives.
            if allowedExtensions.contains(ext) {
                if matched != nil { return nil } // Must be strictly a single matching ROM.
                guard entry.size > 0, entry.size <= maxRomBytes else { return nil }
                guard entry.method == 0 || entry.method == 8 else { return nil }
                matched = entry
            }
        }
        return matched
    }

    /// Returns true iff `url` is a valid ZIP (or SFX ZIP) containing every normalized relative path in `requiredEntries`.
    public static func containsZipEntries(_ requiredEntries: [String], in url: URL) -> Bool {
        guard let cd = try? readCentralDirectory(of: url) else { return false }
        let present = Set(cd.entries.map { foldPackagePath($0.name) })
        return requiredEntries.allSatisfy { present.contains(foldPackagePath($0)) }
    }

    /// Streams up to `maxBytes` uncompressed bytes from `entry` inside `url` (bounded against zip bombs!).
    /// If `requireExactSize` is true, verifies that the total uncompressed output equals `entry.size`
    /// and never exceeds `min(entry.size, maxRomBytes)`.
    public static func extractEntry(_ entry: Entry, from url: URL, maxBytes: UInt64? = nil,
                                    requireExactSize: Bool = true,
                                    sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard !entry.isEncrypted, !entry.isSymlink, !entry.isDirectory else {
            throw PackageError.invalid("zip entry \(entry.name) is not a readable regular file")
        }
        guard entry.method == 0 || entry.method == 8 else {
            throw PackageError.invalid("zip entry \(entry.name) uses unsupported method \(entry.method)")
        }
        guard entry.size <= maxRomBytes else {
            throw PackageError.invalid("zip entry \(entry.name) exceeds 64 MiB limit")
        }
        let hardLimit = min(entry.size, maxBytes ?? maxRomBytes)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw PackageError.io("cannot open \(url.lastPathComponent)") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw PackageError.invalid("\(url.lastPathComponent) is not a regular file")
        }
        let fileLength = UInt64(st.st_size)
        guard entry.localOffset + 30 <= fileLength else {
            throw PackageError.invalid("damaged local header for \(entry.name)")
        }
        let local = try preadExact(fd: fd, offset: entry.localOffset, count: 30)
        guard local.u32(0) == 0x0403_4B50 else {
            throw PackageError.invalid("damaged local header for \(entry.name)")
        }
        let nameLen = UInt64(local.u16(26))
        let extraLen = UInt64(local.u16(28))
        let dataStart = entry.localOffset + 30 + nameLen + extraLen
        guard dataStart + entry.compressedSize <= fileLength else {
            throw PackageError.invalid("truncated zip data for \(entry.name)")
        }

        var produced: UInt64 = 0
        var stoppedEarly = false
        try withoutActuallyEscaping(sink) { escapingSink in
            let handlePiece: (UnsafeRawBufferPointer) throws -> Void = { piece in
                if stoppedEarly { return }
                let remainingAllowed = hardLimit >= produced ? hardLimit - produced : 0
                if requireExactSize {
                    // Any output beyond declared entry.size is a zip bomb / corrupt entry.
                    guard UInt64(piece.count) <= entry.size - produced else {
                        throw PackageError.invalid("zip entry \(entry.name) exceeded declared size")
                    }
                }
                if UInt64(piece.count) <= remainingAllowed {
                    produced += UInt64(piece.count)
                    try escapingSink(piece)
                    if !requireExactSize && produced >= hardLimit {
                        stoppedEarly = true
                    }
                } else {
                    if remainingAllowed > 0 {
                        let slice = UnsafeRawBufferPointer(start: piece.baseAddress, count: Int(remainingAllowed))
                        produced += remainingAllowed
                        try escapingSink(slice)
                    }
                    stoppedEarly = true
                }
            }

            let inflater = entry.method == 8 ? try Inflater() : nil
            var offset = dataStart
            var remaining = entry.compressedSize
            while remaining > 0 && !stoppedEarly {
                let take = Int(min(remaining, 64 << 10))
                let chunk = try preadExact(fd: fd, offset: offset, count: take)
                offset += UInt64(chunk.count)
                remaining -= UInt64(chunk.count)
                if let inflater {
                    try inflater.feed(chunk, final: remaining == 0, handlePiece)
                } else {
                    try chunk.withUnsafeBytes { try handlePiece($0) }
                }
            }
            if requireExactSize {
                if let inflater, !inflater.finished {
                    try inflater.feed(Data(), final: true, handlePiece)
                }
                guard produced == entry.size else {
                    throw PackageError.invalid("zip entry \(entry.name) size mismatch")
                }
            }
        }
    }

    /// Reads up to `limit` leading bytes of `entry` inside `url`.
    public static func readPrefix(of entry: Entry, from url: URL, limit: UInt64) throws -> Data {
        var out = Data()
        out.reserveCapacity(Int(min(entry.size, limit)))
        try extractEntry(entry, from: url, maxBytes: limit, requireExactSize: false) { piece in
            out.append(contentsOf: piece)
        }
        return out
    }

    /// Computes SHA-256 of `entry` inside `url` (bounded at 64 MiB, verifying exact declared size).
    public static func sha256(of entry: Entry, in url: URL) throws -> String {
        var hasher = SHA256()
        try extractEntry(entry, from: url, maxBytes: maxRomBytes, requireExactSize: true) { piece in
            hasher.update(bufferPointer: piece)
        }
        return hasher.finalize().hex
    }

    private static func decodeZipEntryName(_ raw: Data, utf8Flag: Bool) -> String {
        if utf8Flag, let utf8 = String(data: raw, encoding: .utf8) { return utf8 }
        if let utf8 = String(data: raw, encoding: .utf8) { return utf8 }
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gb = String(data: raw, encoding: String.Encoding(rawValue: gbEncoding)) { return gb }
        return String(data: raw, encoding: .isoLatin1) ?? String(decoding: raw, as: UTF8.self)
    }

    private static func preadExact(fd: Int32, offset: UInt64, count: Int) throws -> Data {
        if count == 0 { return Data() }
        var data = Data(count: count)
        var total = 0
        try data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            while total < count {
                let n = pread(fd, base.advanced(by: total), count - total, off_t(offset) + off_t(total))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw PackageError.io("read failed: \(String(cString: strerror(errno)))")
                }
                if n == 0 {
                    throw PackageError.invalid("unexpected end of file")
                }
                total += n
            }
        }
        return data
    }
}

/// Returns the lowercase dot-prefixed extension of `filename` (e.g. `".gba"`), or `""` when none.
public func lowercaseExtension(of filename: String) -> String {
    let base = filename.split(separator: "/").last.map(String.init) ?? filename
    guard let dot = base.lastIndex(of: "."), dot != base.startIndex else { return "" }
    return String(base[dot...]).lowercased()
}

// MARK: - CompiledRuleTree

/// Reference to one rule inside `CompiledRuleTree`.
public struct CompiledRuleRef: Equatable, Hashable, Sendable {
    public var entryIndex: Int
    public var ruleIndex: Int
}

/// In-memory compiled dispatch tree built once before a manual scan (~2-5 ms) to avoid O(files x rules) linear scanning.
public final class CompiledRuleTree: Sendable {
    public struct OffsetTable: Sendable {
        public let offset: UInt64
        public let length: Int
        public let byBytes: [Data: [CompiledRuleRef]]
    }

    public struct FileBucket: Sendable {
        public let ext: String
        public let offsetTables: [OffsetTable]
        public let sha256BySize: [UInt64?: [String: [CompiledRuleRef]]]
        public let headAC: AhoCorasickTrie
        public let acPatternTargets: [(maxEnd: Int, refs: [CompiledRuleRef])]
        public let headSHA256Map: [String: [CompiledRuleRef]]
        public let fallbackRules: [CompiledRuleRef]
        public let maxOffsetReadEnd: UInt64
        public let needsHeadRead: Bool
        public let needsFullSHA256: Bool
    }

    public struct AnchorTarget: Sendable {
        public let ref: CompiledRuleRef
        public let relativePath: String
        public let parentDepth: Int
    }

    public struct DirIndex: Sendable {
        public let steamMap: [UInt64: [CompiledRuleRef]]
        public let dirNameMap: [String: [CompiledRuleRef]]
        public let anchorMap: [String: [AnchorTarget]]
    }

    public let entries: [StoreAssetRuleEntry]
    public let fileBuckets: [String: FileBucket]
    public let fileExtensions: Set<String>
    public let dirIndex: DirIndex

    public init(entries: [StoreAssetRuleEntry]) {
        self.entries = entries

        // Partition rules into file buckets and dir index.
        var fileRuleRefsByExt: [String: [CompiledRuleRef]] = [:]
        var steamMap: [UInt64: [CompiledRuleRef]] = [:]
        var dirNameMap: [String: [CompiledRuleRef]] = [:]
        var dirRuleRefs: [CompiledRuleRef] = []

        for (ei, entry) in entries.enumerated() {
            for (ri, rule) in entry.detect.enumerated() {
                let ref = CompiledRuleRef(entryIndex: ei, ruleIndex: ri)
                switch entry.kind {
                case .file:
                    for ext in rule.extensions ?? [] {
                        fileRuleRefsByExt[ext.lowercased(), default: []].append(ref)
                    }
                case .dir:
                    dirRuleRefs.append(ref)
                    if let appID = rule.steamAppID, appID > 0 {
                        steamMap[appID, default: []].append(ref)
                    }
                    for dirName in rule.dirs ?? [] {
                        dirNameMap[dirName.lowercased(), default: []].append(ref)
                    }
                }
            }
        }

        // Build FileBuckets.
        var buckets: [String: FileBucket] = [:]
        for (ext, refs) in fileRuleRefsByExt {
            struct OffsetKey: Hashable { var offset: UInt64; var length: Int }
            var offsetGroups: [OffsetKey: [Data: [CompiledRuleRef]]] = [:]
            var sha256BySize: [UInt64?: [String: [CompiledRuleRef]]] = [:]
            var acPatterns: [Data] = []
            var acTargets: [(maxEnd: Int, refs: [CompiledRuleRef])] = []
            var acKeyToIndex: [String: Int] = [:]
            var headSHA256Map: [String: [CompiledRuleRef]] = [:]
            var fallbackRules: [CompiledRuleRef] = []
            var maxOffsetEnd: UInt64 = 0
            var needsHead = false
            var needsSHA = false

            for ref in refs {
                let rule = entries[ref.entryIndex].detect[ref.ruleIndex]
                let checks = rule.checks ?? []
                var indexed = false

                // 1) Fixed-offset O(1) dispatch table (e.g. GBA 0xAC, GB 0x134, SNES 0x7FC0).
                if let offsetCheck = checks.first(where: { $0.offset != nil && $0.equals != nil }),
                   let offset = offsetCheck.offset, let equals = offsetCheck.equals {
                    for literal in equals.values {
                        let bytes = Data(literal.utf8)
                        let key = OffsetKey(offset: offset, length: bytes.count)
                        offsetGroups[key, default: [:]][bytes, default: []].append(ref)
                        maxOffsetEnd = max(maxOffsetEnd, offset + UInt64(bytes.count))
                    }
                    indexed = true
                }

                // 2) Exact-size -> SHA-256 O(1) table (e.g. NES small ROMs <= 64 MiB).
                if !indexed, let hashes = rule.sha256, !hashes.isEmpty {
                    let exactSize: UInt64? = checks.compactMap { chk -> UInt64? in
                        if let mn = chk.minBytes, let mx = chk.maxBytes, mn == mx { return mn }
                        return nil
                    }.first
                    for digest in hashes {
                        sha256BySize[exactSize, default: [:]][digest.lowercased(), default: []].append(ref)
                    }
                    needsSHA = true
                    indexed = true
                }

                // 3) head_64K Aho-Corasick multi-pattern trie (e.g. PSP/PS1 Disc IDs).
                if !indexed, let containsCheck = checks.first(where: { $0.contains != nil }),
                   let literal = containsCheck.contains {
                    let maxEnd = containsCheck.effectiveHeadBytes
                    let key = "\(maxEnd)\0\(literal)"
                    if let idx = acKeyToIndex[key] {
                        acTargets[idx].refs.append(ref)
                    } else {
                        let idx = acPatterns.count
                        acKeyToIndex[key] = idx
                        acPatterns.append(Data(literal.utf8))
                        acTargets.append((maxEnd: maxEnd, refs: [ref]))
                    }
                    needsHead = true
                    indexed = true
                }

                // 4) head_sha256 O(1) map.
                if !indexed, let headHashCheck = checks.first(where: { !($0.headSHA256?.isEmpty ?? true) }),
                   let digests = headHashCheck.headSHA256 {
                    for digest in digests {
                        headSHA256Map[digest.lowercased(), default: []].append(ref)
                    }
                    needsHead = true
                    indexed = true
                }

                if !indexed {
                    fallbackRules.append(ref)
                }
            }

            let tables = offsetGroups
                .sorted { ($0.key.offset, $0.key.length) < ($1.key.offset, $1.key.length) }
                .map { OffsetTable(offset: $0.key.offset, length: $0.key.length, byBytes: $0.value) }
            let ac = AhoCorasickTrie(patterns: acPatterns)
            buckets[ext] = FileBucket(
                ext: ext,
                offsetTables: tables,
                sha256BySize: sha256BySize,
                headAC: ac,
                acPatternTargets: acTargets,
                headSHA256Map: headSHA256Map,
                fallbackRules: fallbackRules,
                maxOffsetReadEnd: maxOffsetEnd,
                needsHeadRead: needsHead,
                needsFullSHA256: needsSHA
            )
        }

        // Build rarest-filename anchor inverted map for directory rules.
        var basenameFrequency: [String: Int] = [:]
        for ref in dirRuleRefs {
            let files = entries[ref.entryIndex].detect[ref.ruleIndex].files ?? []
            var seenInRule = Set<String>()
            for rel in files {
                let base = (rel.split(separator: "/").last.map(String.init) ?? rel).lowercased()
                if seenInRule.insert(base).inserted {
                    basenameFrequency[base, default: 0] += 1
                }
            }
        }
        var anchorMap: [String: [AnchorTarget]] = [:]
        for ref in dirRuleRefs {
            let files = entries[ref.entryIndex].detect[ref.ruleIndex].files ?? []
            guard !files.isEmpty else { continue }
            // Choose the globally rarest basename (tie-break: longer path, then lexicographical).
            let rarest = files.min { a, b in
                let ba = (a.split(separator: "/").last.map(String.init) ?? a).lowercased()
                let bb = (b.split(separator: "/").last.map(String.init) ?? b).lowercased()
                let fa = basenameFrequency[ba] ?? Int.max
                let fb = basenameFrequency[bb] ?? Int.max
                if fa != fb { return fa < fb }
                if a.count != b.count { return a.count > b.count }
                return a < b
            }!
            let components = rarest.split(separator: "/")
            let base = String(components.last ?? Substring(rarest)).lowercased()
            let parentDepth = max(0, components.count - 1)
            anchorMap[base, default: []].append(AnchorTarget(ref: ref, relativePath: rarest, parentDepth: parentDepth))
        }

        self.fileBuckets = buckets
        self.fileExtensions = Set(buckets.keys)
        self.dirIndex = DirIndex(steamMap: steamMap, dirNameMap: dirNameMap, anchorMap: anchorMap)
    }

    public var isEmpty: Bool { fileBuckets.isEmpty && dirIndex.anchorMap.isEmpty && dirIndex.steamMap.isEmpty }
}

// MARK: - Manual Disk / Steam / TF Card Scanner

/// A single detected match recorded in `asset-index.json`.
public struct AssetMatch: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var root: String?
    public var zipEntry: String?
    public var ruleIndex: Int

    public init(path: String, root: String? = nil, zipEntry: String? = nil, ruleIndex: Int = 0) {
        self.path = path
        self.root = root?.isEmpty == true ? nil : root
        self.zipEntry = zipEntry?.isEmpty == true ? nil : zipEntry
        self.ruleIndex = ruleIndex
    }

    enum CodingKeys: String, CodingKey {
        case path, root
        case zipEntry = "zip_entry"
        case ruleIndex = "rule_index"
    }

    /// Resolved source path for directories (appending `root` subpath when non-empty).
    public var resolvedDirectoryPath: String {
        guard let root, !root.isEmpty else { return path }
        return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(root, isDirectory: true).standardizedFileURL.path
    }
}

/// Summary of one completed manual scan run.
public struct AssetScanReport: Equatable, Sendable {
    public var scannedVolumes: Int
    public var filesInspected: Int
    public var directoriesVisited: Int
    public var matchedSlots: Int
    public var durationSeconds: Double

    public init(scannedVolumes: Int = 0, filesInspected: Int = 0, directoriesVisited: Int = 0,
                matchedSlots: Int = 0, durationSeconds: Double = 0) {
        self.scannedVolumes = scannedVolumes
        self.filesInspected = filesInspected
        self.directoriesVisited = directoriesVisited
        self.matchedSlots = matchedSlots
        self.durationSeconds = durationSeconds
    }
}

/// Purely manual disk/Steam/TF-card scanner driven by an in-memory `CompiledRuleTree`.
/// NEVER invoked automatically at startup, volume mount, or app installation.
public enum AssetScanner {
    public static let maxTraversalDepth = 5
    private static let prioritySubdirs = ["ports", "games", "roms"]

    /// Volume identity key (`uuid:<UUID>` when the volume exposes a UUID, else `path:<standardizedRoot>`).
    public static func volumeIdentity(for url: URL) -> (key: String, label: String?) {
        let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeLocalizedNameKey, .volumeNameKey])
        let label = values?.volumeLocalizedName ?? values?.volumeName
        if let uuid = values?.volumeUUIDString, !uuid.isEmpty {
            return ("uuid:\(uuid)", label)
        }
        return ("path:\(url.standardizedFileURL.path)", label)
    }

    /// Suggests currently mounted stock-card reader volumes (e.g. `/Volumes/EASYROMS`, `/Volumes/EEROMS`).
    public static func detectedCardReaderVolumes(volumesRoot: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true)) -> [URL] {
        let knownNames: Set<String> = ["easyroms", "eeroms", "roms", "games", "tf2"]
        let items = (try? FileManager.default.contentsOfDirectory(atPath: volumesRoot.path)) ?? []
        return items.compactMap { name -> URL? in
            guard knownNames.contains(name.lowercased()) else { return nil }
            let url = volumesRoot.appendingPathComponent(name, isDirectory: true)
            guard AssetPathPolicy.isDirectoryNoFollow(url), AssetPathPolicy.problem(for: url) == nil else { return nil }
            return url
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Scans the specified explicit `roots` (plus optional `steamApps` O(1) direct lookups) using `tree`.
    /// Returns per-volume match tables keyed by volume UUID (`uuid:<UUID>` or `path:<root>`).
    public static func scan(
        roots: [URL],
        tree: CompiledRuleTree,
        steamApps: [UInt64: SteamInstalledApp] = [:],
        now: Date = Date(),
        homeDirectory: String = NSHomeDirectory()
    ) -> (volumes: [String: AssetIndex.Volume], report: AssetScanReport) {
        let start = Date()
        var volumes: [String: AssetIndex.Volume] = [:]
        var filesInspected = 0
        var directoriesVisited = 0

        let timestamp = Int64(now.timeIntervalSince1970)
        var verifiedDirCache = Set<String>() // "\(dirPath)\0\(entryIdx):\(ruleIdx)"

        func recordMatch(volumeKey: String, volumeLabel: String?, volumeRoot: String,
                         ref: CompiledRuleRef, match: AssetMatch) {
            let entry = tree.entries[ref.entryIndex]
            var vol = volumes[volumeKey] ?? AssetIndex.Volume(label: volumeLabel, root: volumeRoot, scannedAt: timestamp, matches: [:])
            var bySlot = vol.matches[entry.id] ?? [:]
            var list = bySlot[entry.asset] ?? []
            if !list.contains(match) {
                list.append(match)
            }
            bySlot[entry.asset] = list
            vol.matches[entry.id] = bySlot
            volumes[volumeKey] = vol
        }

        // Phase 1: O(1) Steam appmanifest fast path.
        if !steamApps.isEmpty && !tree.dirIndex.steamMap.isEmpty {
            for (steamID, refs) in tree.dirIndex.steamMap {
                guard let installed = steamApps[steamID] else { continue }
                let dirURL = installed.installDirectory
                guard AssetPathPolicy.problem(for: dirURL, homeDirectory: homeDirectory) == nil,
                      AssetPathPolicy.isDirectoryNoFollow(dirURL) else { continue }
                let vol = volumeIdentity(for: dirURL)
                let volRoot = dirURL.deletingLastPathComponent().path
                for ref in refs {
                    let cacheKey = "\(dirURL.path)\0\(ref.entryIndex):\(ref.ruleIndex)"
                    guard verifiedDirCache.insert(cacheKey).inserted else { continue }
                    let rule = tree.entries[ref.entryIndex].detect[ref.ruleIndex]
                    if verifyDirectoryRule(rule, at: dirURL) {
                        recordMatch(volumeKey: vol.key, volumeLabel: vol.label, volumeRoot: volRoot, ref: ref,
                                    match: AssetMatch(path: dirURL.path, root: rule.root, ruleIndex: ref.ruleIndex))
                    }
                }
            }
        }

        // Deduplicate & sanitize explicit scan roots.
        var cleanRoots: [URL] = []
        var seenRoots = Set<String>()
        for rawRoot in roots {
            let standardized = rawRoot.standardizedFileURL
            guard AssetPathPolicy.problem(for: standardized, homeDirectory: homeDirectory) == nil,
                  AssetPathPolicy.isDirectoryNoFollow(standardized) else { continue }
            if seenRoots.insert(standardized.path.lowercased()).inserted {
                cleanRoots.append(standardized)
            }
        }

        for rootURL in cleanRoots {
            let vol = volumeIdentity(for: rootURL)
            // Ensure scanned volume appears in `volumes` even when 0 matches were found (so stale matches on this volume clear!).
            if volumes[vol.key] == nil {
                volumes[vol.key] = AssetIndex.Volume(label: vol.label, root: rootURL.path, scannedAt: timestamp, matches: [:])
            }
            let rootPath = rootURL.path

            func tryDirRule(_ ref: CompiledRuleRef, at dirURL: URL) {
                let path = dirURL.standardizedFileURL.path
                guard path == rootPath || path.hasPrefix(rootPath + "/") else { return }
                let cacheKey = "\(path)\0\(ref.entryIndex):\(ref.ruleIndex)"
                guard verifiedDirCache.insert(cacheKey).inserted else { return }
                let rule = tree.entries[ref.entryIndex].detect[ref.ruleIndex]
                if verifyDirectoryRule(rule, at: dirURL) {
                    recordMatch(volumeKey: vol.key, volumeLabel: vol.label, volumeRoot: rootPath, ref: ref,
                                match: AssetMatch(path: path, root: rule.root, ruleIndex: ref.ruleIndex))
                }
            }

            // Phase 2: Priority probe for `dirs` directly under scan root and `ports/`/`games/`/`roms/`.
            if !tree.dirIndex.dirNameMap.isEmpty {
                var probeParents: [URL] = [rootURL]
                for sub in prioritySubdirs {
                    let candidate = rootURL.appendingPathComponent(sub, isDirectory: true)
                    if AssetPathPolicy.isDirectoryNoFollow(candidate) {
                        probeParents.append(candidate)
                    }
                }
                for parent in probeParents {
                    if let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) {
                        for name in names where !AssetPathPolicy.isForbiddenDirectoryName(name) {
                            if let refs = tree.dirIndex.dirNameMap[name.lowercased()] {
                                let subURL = parent.appendingPathComponent(name, isDirectory: true)
                                guard AssetPathPolicy.isDirectoryNoFollow(subURL) else { continue }
                                for ref in refs { tryDirRule(ref, at: subURL) }
                            }
                        }
                    }
                }
            }

            // Phase 3: Single bounded depth-5 walk (never following symlinks, skipping sensitive dirs).
            var stack: [(url: URL, depth: Int)] = [(rootURL, 0)]
            while let current = stack.popLast() {
                directoriesVisited += 1
                let dirURL = current.url
                let dirNameLower = dirURL.lastPathComponent.lowercased()
                if let refs = tree.dirIndex.dirNameMap[dirNameLower] {
                    for ref in refs { tryDirRule(ref, at: dirURL) }
                }

                guard let names = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path) else { continue }
                for name in names {
                    if AssetPathPolicy.isForbiddenDirectoryName(name) { continue }
                    let childURL = dirURL.appendingPathComponent(name)
                    var st = stat()
                    guard lstat(childURL.path, &st) == 0 else { continue }
                    let modeType = st.st_mode & S_IFMT
                    if modeType == S_IFLNK { continue } // Strictly never follow symlinks.
                    if modeType == S_IFDIR {
                        if current.depth < maxTraversalDepth {
                            stack.append((childURL, current.depth + 1))
                        }
                    } else if modeType == S_IFREG {
                        filesInspected += 1
                        let fileSize = UInt64(st.st_size)
                        let lowerName = name.lowercased()

                        // 3a) Directory rarest-anchor file match.
                        if let anchors = tree.dirIndex.anchorMap[lowerName] {
                            for anchor in anchors {
                                var candidateDir = dirURL
                                var ok = true
                                for _ in 0..<anchor.parentDepth {
                                    candidateDir = candidateDir.deletingLastPathComponent()
                                    if candidateDir.path.count < rootPath.count {
                                        ok = false
                                        break
                                    }
                                }
                                if ok && (candidateDir.path == rootPath || candidateDir.path.hasPrefix(rootPath + "/")) {
                                    // Fast suffix check before running full directory verification.
                                    let relFromCandidate = String(childURL.path.dropFirst(candidateDir.path.count + 1))
                                    if relFromCandidate.lowercased() == anchor.relativePath.lowercased() {
                                        tryDirRule(anchor.ref, at: candidateDir)
                                    }
                                }
                            }
                        }

                        // 3b) File branch: direct extension match or transparent `.zip` single-ROM inspection.
                        let ext = lowercaseExtension(of: name)
                        if let bucket = tree.fileBuckets[ext] {
                            let matchedRefs = matchRegularFile(url: childURL, size: fileSize, bucket: bucket, tree: tree)
                            for ref in matchedRefs {
                                recordMatch(volumeKey: vol.key, volumeLabel: vol.label, volumeRoot: rootPath, ref: ref,
                                            match: AssetMatch(path: childURL.path, ruleIndex: ref.ruleIndex))
                            }
                        } else if ext == ".zip", !tree.fileExtensions.isEmpty {
                            if let zipEntry = RomZipInspector.findSingleRomEntry(in: childURL, allowedExtensions: tree.fileExtensions) {
                                let innerExt = lowercaseExtension(of: zipEntry.name)
                                if let bucket = tree.fileBuckets[innerExt] {
                                    let matchedRefs = matchZipRomEntry(zipURL: childURL, entry: zipEntry, bucket: bucket, tree: tree)
                                    for ref in matchedRefs {
                                        recordMatch(volumeKey: vol.key, volumeLabel: vol.label, volumeRoot: rootPath, ref: ref,
                                                    match: AssetMatch(path: childURL.path, zipEntry: zipEntry.name, ruleIndex: ref.ruleIndex))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let matchedSlots = volumes.values.reduce(0) { acc, vol in
            acc + vol.matches.values.reduce(0) { $0 + $1.count }
        }
        let report = AssetScanReport(
            scannedVolumes: volumes.count,
            filesInspected: filesInspected,
            directoriesVisited: directoriesVisited,
            matchedSlots: matchedSlots,
            durationSeconds: Date().timeIntervalSince(start)
        )
        return (volumes, report)
    }

    // MARK: File & Directory Verification Helpers

    private final class FileByteSource {
        enum Backing {
            case regular(URL, UInt64)
            case zip(URL, RomZipInspector.Entry)
        }

        let backing: Backing
        private var cachedHead: Data?
        private var cachedPrefix: Data?
        private var cachedSHA256: String?
        private var cachedHeadSHA256: String?

        init(regular url: URL, size: UInt64) {
            backing = .regular(url, size)
        }

        init(zip url: URL, entry: RomZipInspector.Entry) {
            backing = .zip(url, entry)
        }

        var size: UInt64 {
            switch backing {
            case .regular(_, let s): s
            case .zip(_, let e): e.size
            }
        }

        func head64K() -> Data? {
            if let cachedHead { return cachedHead }
            let want = Int(min(size, UInt64(DetectCheck.maxHeadBytes)))
            let data: Data?
            switch backing {
            case .regular(let url, _):
                data = readRegularRangeNoFollow(url, offset: 0, count: want)
            case .zip(let url, let entry):
                data = try? RomZipInspector.readPrefix(of: entry, from: url, limit: UInt64(want))
            }
            cachedHead = data
            return data
        }

        func readRange(offset: UInt64, count: Int) -> Data? {
            guard count >= 0, offset + UInt64(count) <= size else { return nil }
            if offset + UInt64(count) <= UInt64(DetectCheck.maxHeadBytes), let head = head64K() {
                let start = Int(offset)
                guard start + count <= head.count else { return nil }
                return head.subdata(in: start..<(start + count))
            }
            switch backing {
            case .regular(let url, _):
                return readRegularRangeNoFollow(url, offset: offset, count: count)
            case .zip(let url, let entry):
                let end = offset + UInt64(count)
                guard end <= DetectCheck.maxOffset + UInt64(DetectCheck.maxLiteralBytes) else { return nil }
                if let prefix = cachedPrefix, UInt64(prefix.count) >= end {
                    return prefix.subdata(in: Int(offset)..<Int(end))
                }
                guard let prefix = try? RomZipInspector.readPrefix(of: entry, from: url, limit: end),
                      UInt64(prefix.count) >= end else { return nil }
                cachedPrefix = prefix
                return prefix.subdata(in: Int(offset)..<Int(end))
            }
        }

        func headSHA256() -> String? {
            if let cachedHeadSHA256 { return cachedHeadSHA256 }
            guard let head = head64K() else { return nil }
            let digest = SHA256.hash(data: head).hex
            cachedHeadSHA256 = digest
            return digest
        }

        func fullSHA256() -> String? {
            if let cachedSHA256 { return cachedSHA256 }
            guard size <= RomZipInspector.maxRomBytes else { return nil }
            let digest: String?
            switch backing {
            case .regular(let url, _):
                digest = sha256RegularFileNoFollow(url, maxBytes: RomZipInspector.maxRomBytes)
            case .zip(let url, let entry):
                digest = try? RomZipInspector.sha256(of: entry, in: url)
            }
            cachedSHA256 = digest
            return digest
        }

        func hasZipEntries(_ entries: [String]) -> Bool {
            switch backing {
            case .regular(let url, _):
                return RomZipInspector.containsZipEntries(entries, in: url)
            case .zip:
                return false
            }
        }
    }

    private static func matchRegularFile(url: URL, size: UInt64, bucket: CompiledRuleTree.FileBucket,
                                         tree: CompiledRuleTree) -> [CompiledRuleRef] {
        let source = FileByteSource(regular: url, size: size)
        return dispatchFileBucket(source: source, bucket: bucket, tree: tree)
    }

    private static func matchZipRomEntry(zipURL: URL, entry: RomZipInspector.Entry, bucket: CompiledRuleTree.FileBucket,
                                         tree: CompiledRuleTree) -> [CompiledRuleRef] {
        let source = FileByteSource(zip: zipURL, entry: entry)
        return dispatchFileBucket(source: source, bucket: bucket, tree: tree)
    }

    private static func dispatchFileBucket(source: FileByteSource, bucket: CompiledRuleTree.FileBucket,
                                           tree: CompiledRuleTree) -> [CompiledRuleRef] {
        var candidates: [CompiledRuleRef] = []
        var seen = Set<CompiledRuleRef>()
        func addCandidate(_ ref: CompiledRuleRef) {
            if seen.insert(ref).inserted { candidates.append(ref) }
        }

        // 1) Fixed-offset O(1) lookup tables.
        for table in bucket.offsetTables {
            guard let slice = source.readRange(offset: table.offset, count: table.length) else { continue }
            if let refs = table.byBytes[slice] {
                for ref in refs { addCandidate(ref) }
            }
        }

        // 2) Size-bucketed SHA-256 O(1) lookup (only hashes <= 64 MiB files when size matches or wildcard bucket exists).
        if bucket.needsFullSHA256 && source.size <= RomZipInspector.maxRomBytes {
            let exactMap = bucket.sha256BySize[source.size]
            let wildMap = bucket.sha256BySize[nil]
            if exactMap != nil || wildMap != nil, let digest = source.fullSHA256() {
                if let refs = exactMap?[digest] { for ref in refs { addCandidate(ref) } }
                if let refs = wildMap?[digest] { for ref in refs { addCandidate(ref) } }
            }
        }

        // 3) Single-pass 64 KiB Aho-Corasick + head_sha256 lookup.
        if bucket.needsHeadRead, let head = source.head64K() {
            if !bucket.headAC.isEmpty {
                bucket.headAC.search(head) { patternID, endPos in
                    let target = bucket.acPatternTargets[patternID]
                    if endPos <= target.maxEnd {
                        for ref in target.refs { addCandidate(ref) }
                    }
                }
            }
            if !bucket.headSHA256Map.isEmpty, let digest = source.headSHA256(),
               let refs = bucket.headSHA256Map[digest] {
                for ref in refs { addCandidate(ref) }
            }
        }

        // 4) Fallback rules (e.g. min_bytes/max_bytes/zip_entries only).
        for ref in bucket.fallbackRules { addCandidate(ref) }

        // Verify all remaining checks on each candidate rule.
        return candidates.filter { ref in
            let rule = tree.entries[ref.entryIndex].detect[ref.ruleIndex]
            return verifyFileRule(rule, source: source)
        }
    }

    private static func verifyFileRule(_ rule: DetectRule, source: FileByteSource) -> Bool {
        if let hashes = rule.sha256, !hashes.isEmpty {
            guard source.size <= RomZipInspector.maxRomBytes,
                  let digest = source.fullSHA256(),
                  hashes.contains(where: { $0.lowercased() == digest }) else { return false }
        }
        for check in rule.checks ?? [] {
            if !verifyCheck(check, source: source) { return false }
        }
        return true
    }

    /// Public so manual-binding verification can also test a candidate directory against a `DetectRule`.
    public static func verifyDirectoryRule(_ rule: DetectRule, at directory: URL) -> Bool {
        guard AssetPathPolicy.isDirectoryNoFollow(directory) else { return false }
        guard let requiredFiles = rule.files, !requiredFiles.isEmpty else { return false }

        // Reject if any excluded relative path exists (case-insensitive, O_NOFOLLOW).
        for excluded in rule.exclude ?? [] {
            if resolveCaseInsensitiveRelative(excluded, under: directory) != nil {
                return false
            }
        }

        // All required files must exist as non-empty regular files (no symlinks).
        var resolvedFiles: [String: (url: URL, size: UInt64)] = [:]
        for rel in requiredFiles {
            guard let match = resolveCaseInsensitiveRegularFile(rel, under: directory), match.size > 0 else {
                return false
            }
            resolvedFiles[rel] = match
        }

        // Verify `root` subpath exists as a real directory if specified.
        if let root = rule.root, !root.isEmpty {
            guard let rootURL = resolveCaseInsensitiveDirectory(root, under: directory),
                  AssetPathPolicy.isDirectoryNoFollow(rootURL) else {
                return false
            }
        }

        // Verify optional O(1) checks on required files (reusing one FileByteSource per file).
        var sources: [String: FileByteSource] = [:]
        for check in rule.checks ?? [] {
            guard let rel = check.file, let info = resolvedFiles[rel] else { return false }
            let source = sources[rel] ?? {
                let s = FileByteSource(regular: info.url, size: info.size)
                sources[rel] = s
                return s
            }()
            if !verifyCheck(check, source: source) { return false }
        }
        return true
    }

    private static func verifyCheck(_ check: DetectCheck, source: FileByteSource) -> Bool {
        if let minBytes = check.minBytes, source.size < minBytes { return false }
        if let maxBytes = check.maxBytes, source.size > maxBytes { return false }
        if let offset = check.offset, let equals = check.equals {
            let matched = equals.values.contains { literal in
                let expected = Data(literal.utf8)
                guard let actual = source.readRange(offset: offset, count: expected.count) else { return false }
                return actual == expected
            }
            if !matched { return false }
        }
        if let literal = check.contains {
            guard let head = source.head64K() else { return false }
            let limit = min(head.count, check.effectiveHeadBytes)
            let needle = Data(literal.utf8)
            guard head.prefix(limit).range(of: needle) != nil else { return false }
        }
        if let zipEntries = check.zipEntries, !zipEntries.isEmpty {
            if !source.hasZipEntries(zipEntries) { return false }
        }
        if let headHashes = check.headSHA256, !headHashes.isEmpty {
            guard let digest = source.headSHA256(),
                  headHashes.contains(where: { $0.lowercased() == digest }) else { return false }
        }
        return true
    }

    // MARK: Case-Insensitive No-Follow Path Resolution

    private static func resolveCaseInsensitiveRelative(_ relativePath: String, under root: URL) -> URL? {
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return nil }
        var current = root
        for (idx, part) in components.enumerated() {
            let direct = current.appendingPathComponent(part)
            var st = stat()
            if lstat(direct.path, &st) == 0 {
                let type = st.st_mode & S_IFMT
                if type == S_IFLNK { return nil }
                if idx + 1 < components.count && type != S_IFDIR { return nil }
                current = direct
                continue
            }
            // Case-insensitive directory listing fallback (handles case-sensitive APFS volumes).
            guard let siblings = try? FileManager.default.contentsOfDirectory(atPath: current.path),
                  let found = siblings.first(where: { $0.lowercased() == part.lowercased() }) else {
                return nil
            }
            let next = current.appendingPathComponent(found)
            guard lstat(next.path, &st) == 0 else { return nil }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK { return nil }
            if idx + 1 < components.count && type != S_IFDIR { return nil }
            current = next
        }
        return current
    }

    private static func resolveCaseInsensitiveRegularFile(_ relativePath: String, under root: URL) -> (url: URL, size: UInt64)? {
        guard let url = resolveCaseInsensitiveRelative(relativePath, under: root) else { return nil }
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return (url, UInt64(st.st_size))
    }

    private static func resolveCaseInsensitiveDirectory(_ relativePath: String, under root: URL) -> URL? {
        guard let url = resolveCaseInsensitiveRelative(relativePath, under: root) else { return nil }
        return AssetPathPolicy.isDirectoryNoFollow(url) ? url : nil
    }

    private static func readRegularRangeNoFollow(_ url: URL, offset: UInt64, count: Int) -> Data? {
        guard count >= 0 else { return nil }
        if count == 0 { return Data() }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard offset + UInt64(count) <= UInt64(st.st_size) else { return nil }
        var data = Data(count: count)
        var total = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while total < count {
                let n = pread(fd, base.advanced(by: total), count - total, off_t(offset) + off_t(total))
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { break }
                total += n
            }
            return total == count
        }
        return ok ? data : nil
    }

    private static func sha256RegularFileNoFollow(_ url: URL, maxBytes: UInt64) -> String? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, UInt64(st.st_size) <= maxBytes else { return nil }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        var total: UInt64 = 0
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            total += UInt64(n)
            if total > maxBytes { return nil }
            buffer.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: n))
            }
        }
        return hasher.finalize().hex
    }
}
