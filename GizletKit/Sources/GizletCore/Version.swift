import Foundation

/// A `MAJOR.MINOR.PATCH` release version, as the `vMAJOR.MINOR.PATCH` tags name them.
public struct ReleaseVersion: Comparable, CustomStringConvertible, Sendable, Hashable {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init?(_ text: String) {
        let text = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard !part.isEmpty, part.count <= 9, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  part == "0" || !part.hasPrefix("0") else { return nil }
            return Int(part)
        }
        guard numbers.count == 3 else { return nil }
        (major, minor, patch) = (numbers[0], numbers[1], numbers[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }
    public var tag: String { "v\(description)" }

    public static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// Which Gizlet OS release track an image or update comes from.
public enum OSReleaseChannel: String, Codable, CaseIterable, Hashable, Sendable {
    case stable, dev
}

/// Identifies a single Gizlet OS image slot: a target board plus its release track (`stable` or `dev`).
public struct OSImageTrack: Hashable, Sendable {
    public let board: OSBoard
    public let channel: OSReleaseChannel

    public init(board: OSBoard, channel: OSReleaseChannel = .stable) {
        self.board = board
        self.channel = channel
    }
}

/// A Gizlet OS release version: `MAJOR.MINOR.PATCH` (stable) or `MAJOR.MINOR.PATCH-dev.N` (dev).
/// Orders as SemVer and `gizlet/os` `release-rules` order them:
/// `0.43.5 < 0.43.6-dev.2 < 0.43.6-dev.10 < 0.43.6`.
public struct OSReleaseVersion: Comparable, CustomStringConvertible, Sendable, Hashable {
    public var major: Int
    public var minor: Int
    public var patch: Int
    /// Non-nil for `-dev.N` development builds; `nil` for stable releases.
    public var devBuild: Int?

    public var isDev: Bool { devBuild != nil }
    public var channel: OSReleaseChannel { isDev ? .dev : .stable }

    public init?(_ text: String) {
        let stripped = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let corePart: Substring
        let devPart: Substring?
        if let range = stripped.range(of: "-dev.") {
            corePart = stripped[..<range.lowerBound]
            devPart = stripped[range.upperBound...]
        } else if stripped.contains("-") {
            return nil
        } else {
            corePart = stripped[...]
            devPart = nil
        }
        func parseNumber(_ part: Substring) -> Int? {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                  part == "0" || !part.hasPrefix("0") else { return nil }
            return Int(part)
        }
        let parts = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let maj = parseNumber(parts[0]),
              let min = parseNumber(parts[1]),
              let pat = parseNumber(parts[2]) else { return nil }
        let build: Int?
        if let devPart {
            guard let parsed = parseNumber(devPart) else { return nil }
            build = parsed
        } else {
            build = nil
        }
        (major, minor, patch, devBuild) = (maj, min, pat, build)
    }

    public var description: String {
        if let devBuild { return "\(major).\(minor).\(patch)-dev.\(devBuild)" }
        return "\(major).\(minor).\(patch)"
    }

    public var tag: String { "v\(description)" }

    public static func < (lhs: OSReleaseVersion, rhs: OSReleaseVersion) -> Bool {
        if (lhs.major, lhs.minor, lhs.patch) != (rhs.major, rhs.minor, rhs.patch) {
            return (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
        }
        switch (lhs.devBuild, rhs.devBuild) {
        case (nil, nil), (nil, _?): return false
        case (_?, nil): return true
        case let (a?, b?): return a < b
        }
    }
}

/// A gizlet's version, ordered as the Gizlet Store orders them (`compareVersions` in
/// gizlet/gizlet `src/schema.ts`): any number of numeric core parts, then SemVer
/// prerelease precedence, so 1.2.3 < 1.2.4-dev.2 < 1.2.4-dev.10 < 1.2.4. A leading
/// `v` and build metadata (`+...`) are ignored; missing or non-numeric core parts count as 0.
public enum GizletVersion {
    /// -1, 0 or 1 as `a` ranks below, with or above `b`.
    public static func compare(_ a: String, _ b: String) -> Int {
        let x = split(a), y = split(b)
        for i in 0..<max(x.core.count, y.core.count) {
            let d = compareNumbers(i < x.core.count ? x.core[i] : "0", i < y.core.count ? y.core[i] : "0")
            if d != 0 { return d }
        }
        // A release ranks above its prereleases.
        guard let p = x.pre, let q = y.pre else { return x.pre == nil && y.pre == nil ? 0 : x.pre != nil ? -1 : 1 }
        for i in 0..<max(p.count, q.count) {
            guard i < p.count, i < q.count else { return i < p.count ? 1 : -1 }
            let (s, t) = (p[i], q[i])
            if s == t { continue }
            let (sn, tn) = (isDigits(s), isDigits(t))
            // Numeric identifiers compare as numbers and rank below alphanumeric ones.
            if sn && tn {
                let d = compareNumbers(s, t)
                return d != 0 ? d : utf16Order(s, t)
            }
            if sn != tn { return sn ? -1 : 1 }
            return utf16Order(s, t)
        }
        return 0
    }

    /// Whether `version` is on the Store's `dev` channel: it has a prerelease part.
    public static func isPrerelease(_ version: String) -> Bool { split(version).pre != nil }

    /// The core parts as digit strings (each the number `parseInt` reads, or "0") and the prerelease identifiers.
    private static func split(_ version: String) -> (core: [Substring], pre: [Substring]?) {
        var text = Substring(version)
        if text.hasPrefix("v") { text = text.dropFirst() }
        text = text.prefix { $0 != "+" }
        let dash = text.firstIndex(of: "-")
        let core = dash.map { text[..<$0] } ?? text
        let pre = dash.map { text[text.index(after: $0)...].split(separator: ".", omittingEmptySubsequences: false) }
        return (core.split(separator: ".", omittingEmptySubsequences: false).map(leadingNumber), pre)
    }

    /// The leading decimal digits of a part, after any spaces, as `Number.parseInt` reads them; "0" for none.
    private static func leadingNumber(_ part: Substring) -> Substring {
        let digits = part.drop { $0 == " " || $0 == "\t" }.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? "0" : digits
    }

    private static func isDigits(_ text: Substring) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    /// Compares two strings of decimal digits by value, at any length.
    private static func compareNumbers(_ a: Substring, _ b: Substring) -> Int {
        let a = a.drop { $0 == "0" }, b = b.drop { $0 == "0" }
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        return a == b ? 0 : a < b ? -1 : 1
    }

    /// JavaScript's `<` on strings: UTF-16 code unit order.
    private static func utf16Order(_ a: Substring, _ b: Substring) -> Int {
        a.utf16.elementsEqual(b.utf16) ? 0 : a.utf16.lexicographicallyPrecedes(b.utf16) ? -1 : 1
    }
}
