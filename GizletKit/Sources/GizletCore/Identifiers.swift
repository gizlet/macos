import Foundation

/// A package ID: reverse-DNS, at least two dot-separated parts of lowercase
/// letters, digits, `-` and `_`, at most 128 bytes. A device keeps saves under it.
public func isValidAppID(_ id: String) -> Bool {
    let parts = id.split(separator: ".", omittingEmptySubsequences: false)
    guard id.utf8.count <= 128, parts.count >= 2 else { return false }
    return parts.allSatisfy { part in
        !part.isEmpty && part.utf8.allSatisfy { byte in
            (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2D || byte == 0x5F
        }
    }
}

/// Why `name` is not a canonical relative path inside a package: `/`-separated,
/// no empty, `.` or `..` parts, no backslash, NUL or `:`; nil when it is one.
public func relativePathProblem(_ name: String) -> String? {
    if name.isEmpty { return "is empty" }
    if name.hasPrefix("/") || name.contains("\\") || name.contains("\0") || name.contains(":") {
        return "is not a relative path"
    }
    if name.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
        return "has an empty, . or .. part"
    }
    return nil
}

/// Why `name` is not a plain file name directly inside a package root; nil when it is.
public func singleFilenameProblem(_ name: String) -> String? {
    if name.isEmpty { return "is empty" }
    if name == "." || name == ".." || name.contains("/") || name.contains("\\") || name.contains("\0")
        || name.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) {
        return "is not a file name"
    }
    return nil
}

/// Why `spec` is not a valid runtime dependency identifier or Store repo slug; nil when valid.
public func runtimeSpecProblem(_ spec: String) -> String? {
    let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "is empty" }
    if isValidAppID(trimmed) || StoreRepo(trimmed) != nil { return nil }
    if trimmed.utf8.count > 512 ||
       trimmed.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) ||
       trimmed.contains("\\") ||
       trimmed.contains("?") ||
       trimmed.contains("#") ||
       trimmed.hasPrefix("/") {
        return "is invalid"
    }
    if trimmed.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
        return "has an empty, . or .. part"
    }
    return nil
}

/// Lowercase hexadecimal SHA-256.
public func isSHA256Hex(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
}

/// An asset pack name: 1–32 ASCII bytes matching `^[a-z0-9][a-z0-9._-]{0,31}$`,
/// with no `..` substring.
public func isValidAssetName(_ name: String) -> Bool {
    let bytes = Array(name.utf8)
    guard (1...32).contains(bytes.count), !name.contains("..") else { return false }
    let first = bytes[0]
    guard (0x61...0x7A).contains(first) || (0x30...0x39).contains(first) else { return false }
    return bytes.dropFirst().allSatisfy { b in
        (0x61...0x7A).contains(b) || (0x30...0x39).contains(b) || b == 0x2E || b == 0x5F || b == 0x2D
    }
}

/// Whether `path` sits inside the reserved top-level `.gizlet/` directory (case-insensitive).
public func isGizletReservedPath(_ path: String) -> Bool {
    path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first?.lowercased() == ".gizlet"
}

/// Whether `path`'s final segment is `manifest.json` (case-insensitive).
public func hasManifestBasename(_ path: String) -> Bool {
    path.split(separator: "/").last?.lowercased() == "manifest.json"
}

/// Why `mount` is not a valid asset mount path; nil when valid.
/// Empty string `""` mounts at the app root. Non-empty mounts must be a normalized
/// relative POSIX path (<= 200 UTF-8 bytes, no control chars) outside `.gizlet/`.
public func assetMountProblem(_ mount: String) -> String? {
    if mount.isEmpty { return nil }
    if mount.utf8.count > 200 { return "is longer than 200 bytes" }
    if mount.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) { return "contains control characters" }
    if let problem = relativePathProblem(mount) { return problem }
    if isGizletReservedPath(mount) { return "cannot mount inside .gizlet/" }
    return nil
}

public func isValidAssetMount(_ mount: String) -> Bool {
    assetMountProblem(mount) == nil
}

/// Canonical `.gzla` file name for an app's split asset pack (`<id>-assets-<name>.gzla`).
public func assetPackFileName(id: String, name: String) -> String {
    "\(id)-assets-\(name).gzla"
}

/// Joins an asset mount prefix (possibly empty) with a relative path inside the `.gzla`.
public func joinAssetMount(_ mount: String, _ relativePath: String) -> String {
    mount.isEmpty ? relativePath : "\(mount)/\(relativePath)"
}

/// Canonical macOS path fold (NFD + lowercase), matching `ZipArchive` duplicate/collision checks.
public func foldPackagePath(_ path: String) -> String {
    path.decomposedStringWithCanonicalMapping.lowercased()
}

/// Whether two normalized asset mount paths overlap (identical, either empty, or one is an ancestor of the other).
public func assetMountsOverlap(_ a: String, _ b: String) -> Bool {
    if a.isEmpty || b.isEmpty { return true }
    let fa = foldPackagePath(a)
    let fb = foldPackagePath(b)
    return fa == fb || fa.hasPrefix(fb + "/") || fb.hasPrefix(fa + "/")
}

/// Environment variable name for a slot (`GIZLET_ASSET_<UPPER_SNAKE_NAME>_PATH`).
public func assetEnvironmentVariableName(for slotName: String) -> String {
    let mapped = slotName.utf8.map { byte -> Character in
        if (0x61...0x7A).contains(byte) { return Character(UnicodeScalar(byte - 32)) }
        if (0x41...0x5A).contains(byte) || (0x30...0x39).contains(byte) { return Character(UnicodeScalar(byte)) }
        return "_"
    }
    return "GIZLET_ASSET_\(String(mapped))_PATH"
}

/// Valid lowercase dot-prefixed extension for `[[assets.detect]].extensions` (e.g. `.gba`, `.iso`).
public func isValidDetectExtension(_ ext: String) -> Bool {
    let bytes = Array(ext.utf8)
    guard bytes.count >= 2, bytes.count <= 17, bytes[0] == 0x2E, !ext.contains(".."), !ext.hasSuffix(".") else {
        return false
    }
    let second = bytes[1]
    guard (0x61...0x7A).contains(second) || (0x30...0x39).contains(second) else { return false }
    return bytes.dropFirst(2).allSatisfy { b in
        (0x61...0x7A).contains(b) || (0x30...0x39).contains(b) || b == 0x2E || b == 0x5F || b == 0x2B || b == 0x2D
    }
}

/// Valid single-segment directory name for `[[assets.detect]].dirs` (spaces allowed, e.g. `"GTA San Andreas"`).
public func isValidDetectDirName(_ name: String) -> Bool {
    guard !name.isEmpty, name.count <= 200, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
    guard name != ".", name != ".." else { return false }
    return !name.utf8.contains(where: { $0 == 0x2F || $0 == 0x5C || $0 == 0x3A || $0 < 0x20 || $0 == 0x7F })
}

/// Valid normalized relative POSIX path for `[[assets.detect]]` (`files`, `exclude`, `root`, `zip_entries`).
public func isValidDetectPath(_ path: String) -> Bool {
    guard path.utf8.count <= 200, !path.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else { return false }
    return relativePathProblem(path) == nil
}
