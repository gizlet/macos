import Foundation

/// A Store gizlet's key. A GitHub gizlet, published by its repository's
/// Actions, is `github.com/<owner>/<repo>`; a hosted gizlet, uploaded to
/// gizlet.io by its developer, is `gizlet.io/<owner>/<slug>`. A hosted key's
/// host is always `gizlet.io`, on a mirror too: it names the gizlet, not where
/// it is fetched from, so installed origins and updates keep it unchanged.
public struct StoreRepo: Hashable, Sendable, CustomStringConvertible {
    public enum Host: String, Sendable {
        case github = "github.com"
        case hosted = "gizlet.io"
    }

    public let host: Host
    public let owner: String
    public let name: String

    /// Parses `<host>/<owner>/<name>`; nil for any other host or a part GitHub's names do not allow.
    public init?(_ key: String) {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, let host = Host(rawValue: String(parts[0])),
              Self.isValidName(parts[1]), Self.isValidName(parts[2])
        else { return nil }
        self.host = host
        owner = String(parts[1])
        name = String(parts[2])
    }

    /// A hosted gizlet's key, stored in lower case as the server keeps it.
    public init?(hosted owner: String, slug: String) {
        self.init("\(Host.hosted.rawValue)/\(owner.lowercased())/\(slug.lowercased())")
    }

    public var key: String { "\(host.rawValue)/\(owner)/\(name)" }
    public var description: String { key }
    public var isHosted: Bool { host == .hosted }

    /// `owner/repo` for a GitHub gizlet; a hosted one keeps its whole key, so the two never read alike.
    public var shortName: String { isHosted ? key : "\(owner)/\(name)" }

    /// `owner/repo` or `slug` as GitHub names them: ASCII letters, digits, `.`, `_` and `-`,
    /// 1 to 100 characters, not `.` or `..`.
    static func isValidName<S: StringProtocol>(_ part: S) -> Bool {
        !part.isEmpty && part.utf8.count <= 100 && part != "." && part != ".."
            && part.utf8.allSatisfy { byte in
                (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2E || byte == 0x5F || byte == 0x2D
            }
    }

    /// Whether `slug` may name a new hosted gizlet; it is stored in lower case.
    public static func isValidSlug(_ slug: String) -> Bool { isValidName(slug) }

    /// A key as shown beside an app: `owner/repo` for GitHub, the whole key otherwise.
    public static func shortName(of key: String) -> String { StoreRepo(key)?.shortName ?? key }
}
