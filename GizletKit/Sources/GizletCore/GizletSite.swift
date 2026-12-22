import Darwin
import Foundation

/// The official mirror table discovered from the `sites.gizlet.io` TXT record.
public struct SiteMirrorTable: Equatable, Sendable {
    public let discovered: Bool
    public let rawText: String
    /// Lowercase 2-letter region code -> lowercase mirror domain (empty string means default host).
    public let domains: [String: String]

    public static let empty = SiteMirrorTable(discovered: false, rawText: "", domains: [:])

    public init(discovered: Bool, rawText: String, domains: [String: String]) {
        self.discovered = discovered
        self.rawText = rawText
        self.domains = domains
    }

    /// Parses comma-, semicolon-, or newline-separated `code: domain` pairs.
    public static func parse(_ text: String) -> SiteMirrorTable? {
        var domains: [String: String] = [:]
        for rawEntry in text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" || $0 == "\r\n" }) {
            let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.isEmpty { continue }
            guard let colon = entry.firstIndex(of: ":") else { return nil }
            let code = entry[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard code.utf8.count == 2, code.utf8.allSatisfy({ (97...122).contains($0) }) else {
                return nil
            }
            let domainPart = String(entry[entry.index(after: colon)...])
            guard let domain = GizletSite.validateDomainEntry(domainPart) else { return nil }
            guard domains[code] == nil else { return nil }
            domains[code] = domain
        }
        return SiteMirrorTable(discovered: true, rawText: text, domains: domains)
    }

    /// Parses a DoH `application/dns-json` response for `sites.gizlet.io` TXT records.
    public static func parseDoHResponse(_ data: Data) -> SiteMirrorTable? {
        struct Answer: Decodable {
            var name: String
            var type: Int
            var data: String
        }
        struct Response: Decodable {
            var status: Int
            var truncated: Bool
            var answers: [Answer]

            enum CodingKeys: String, CodingKey {
                case status = "Status"
                case truncated = "TC"
                case answers = "Answer"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                status = try container.decode(Int.self, forKey: .status)
                truncated = try container.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
                answers = try container.decodeIfPresent([Answer].self, forKey: .answers) ?? []
            }
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.status == 0, !response.truncated
        else { return nil }

        let matching = response.answers.filter { answer in
            guard answer.type == 16 else { return false }
            var name = answer.name[...]
            while name.last == "." { name = name.dropLast() }
            return name.lowercased() == GizletSite.txtHost
        }
        guard matching.count == 1 else { return nil }
        guard let text = parseTXTPresentation(matching[0].data) else { return nil }
        return parse(text)
    }

    /// Joins DNS presentation-format quoted TXT strings (e.g. `"cn: giz" "let.cc"`).
    private static func parseTXTPresentation(_ record: String) -> String? {
        guard record.hasPrefix("\"") else { return record }
        var output = ""
        var remaining = record[...]
        while remaining.hasPrefix("\"") {
            let afterOpen = remaining.dropFirst()
            guard let close = afterOpen.firstIndex(of: "\"") else { return nil }
            output.append(contentsOf: afterOpen[..<close])
            remaining = afterOpen[afterOpen.index(after: close)...]
            while let first = remaining.first, first.isWhitespace {
                remaining = remaining.dropFirst()
            }
        }
        guard remaining.isEmpty else { return nil }
        return output
    }

    /// The official host for `region`, falling back to `gizlet.io`.
    public func host(for region: String?) -> String {
        if let code = region?.lowercased(), let host = domains[code], !host.isEmpty {
            return host
        }
        return GizletSite.defaultHost
    }

    /// Whether `host` is `gizlet.io` or listed in this official mirror table.
    public func isOfficial(_ host: String) -> Bool {
        let lowered = host.lowercased()
        if lowered == GizletSite.defaultHost { return true }
        return !lowered.isEmpty && domains.values.contains(lowered)
    }

    /// All official hosts: `gizlet.io` first, followed by sorted unique mirrors.
    public var hosts: [String] {
        let others = Set(domains.values.filter { !$0.isEmpty && $0 != GizletSite.defaultHost }).sorted()
        return [GizletSite.defaultHost] + others
    }

    public static func fileURL(in root: DataRoot) -> URL {
        root.settings.appendingPathComponent("mirrors.txt")
    }

    /// Reads the cached mirror table if present, valid, and at most 32 KiB.
    public static func read(from root: DataRoot, now: Date = Date()) -> (table: SiteMirrorTable, fresh: Bool)? {
        let url = fileURL(in: root)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: GizletSite.maxMirrorsBytes + 1),
              data.count <= GizletSite.maxMirrorsBytes,
              let text = String(bytes: data, encoding: .utf8),
              let table = parse(text)
        else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        let fresh: Bool
        if let modified {
            let age = now.timeIntervalSince(modified)
            fresh = age >= 0 && age < GizletSite.mirrorsMaxAge
        } else {
            fresh = false
        }
        return (table, fresh)
    }

    public static func cached(from root: DataRoot) -> SiteMirrorTable {
        read(from: root)?.table ?? .empty
    }
}

/// Device-wide site preferences stored in `<root.device>/settings/site.json`.
public struct SitePreferences: Codable, Equatable, Sendable {
    public var region: String?
    public var mirror: String?

    public init(region: String? = nil, mirror: String? = nil) {
        self.region = region
        self.mirror = mirror
    }

    public static func fileURL(in root: DataRoot) -> URL {
        root.settings.appendingPathComponent("site.json")
    }

    /// Parses `site.json`, validating fields and ignoring unknown keys.
    public static func parse(_ data: Data) -> SitePreferences {
        guard var decoded = try? JSONDecoder().decode(SitePreferences.self, from: data) else {
            return SitePreferences()
        }
        decoded.normalize()
        return decoded
    }

    /// Loads device-wide preferences without migrating legacy mirror files.
    public static func load(from root: DataRoot) -> SitePreferences {
        guard let data = try? Data(contentsOf: fileURL(in: root)) else {
            return SitePreferences()
        }
        return parse(data)
    }

    public func save(to root: DataRoot) throws {
        var normalized = self
        normalized.normalize()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try writeAtomically(try encoder.encode(normalized), to: Self.fileURL(in: root))
    }

    public func effectiveRegion(detected: SiteLocation?) -> String? {
        region ?? detected?.region
    }

    private mutating func normalize() {
        region = region.flatMap { code -> String? in
            let lowered = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return GizletSite.isKnownRegion(lowered) ? lowered : nil
        }
        mirror = mirror.flatMap { GizletSite.validateDomain($0) }
    }
}

/// Cached public IP region detection result in `<root.device>/settings/site-location.json`.
public struct SiteLocation: Codable, Equatable, Sendable {
    public var ip: String?
    public var region: String?
    public var network: UInt64
    public var complete: Bool
    public var checkedAt: Date

    public init(ip: String?, region: String?, network: UInt64, complete: Bool, checkedAt: Date) {
        self.ip = ip
        self.region = region
        self.network = network
        self.complete = complete
        self.checkedAt = checkedAt
    }

    public static func fileURL(in root: DataRoot) -> URL {
        root.settings.appendingPathComponent("site-location.json")
    }

    /// Whether this cached result still holds for `network` at `now`.
    public func holds(on network: UInt64, now: Date = Date()) -> Bool {
        guard self.network == network else { return false }
        let age = now.timeIntervalSince(checkedAt)
        let ttl = complete ? GizletSite.locationMaxAge : GizletSite.locationRetryInterval
        return age >= 0 && age < ttl
    }

    public static func load(from root: DataRoot) -> SiteLocation? {
        guard let data = try? Data(contentsOf: fileURL(in: root)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard var decoded = try? decoder.decode(SiteLocation.self, from: data) else { return nil }
        decoded.ip = decoded.ip.flatMap { GizletSite.isValidIPAddress($0) ? $0 : nil }
        decoded.region = decoded.region.flatMap { code -> String? in
            let lowered = code.lowercased()
            return (lowered.utf8.count == 2 && lowered.utf8.allSatisfy { (97...122).contains($0) }) ? lowered : nil
        }
        return decoded
    }

    public func save(to root: DataRoot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        try writeAtomically(try encoder.encode(self), to: Self.fileURL(in: root))
    }
}

/// A parsed public IP + ISO region response from a geolocation provider.
public struct SiteAddress: Equatable, Sendable {
    public var ip: String?
    public var region: String?

    public init(ip: String? = nil, region: String? = nil) {
        self.ip = ip
        self.region = region
    }

    public var isComplete: Bool { ip != nil && region != nil }

    var completenessRank: Int {
        (ip != nil ? 2 : 0) + (region != nil ? 1 : 0)
    }
}

/// The resolved first-party Gizlet site used by Store, Launcher updates, and OS image releases.
public struct GizletSite: Equatable, Sendable {
    public static let defaultHost = "gizlet.io"
    public static let canonicalOrigin = URL(string: "https://gizlet.io")!
    public static let txtHost = "sites.gizlet.io"
    public static let mirrorOverrideEnvKey = "GIZLET_MIRROR"

    public static let mirrorsMaxAge: TimeInterval = 60 * 60
    public static let locationMaxAge: TimeInterval = 60 * 60
    public static let locationRetryInterval: TimeInterval = 30
    public static let maxMirrorsBytes = 32_768

    public static let dohResolvers: [URL] = [
        URL(string: "https://doh.pub/dns-query?name=sites.gizlet.io&type=TXT")!,
        URL(string: "https://cloudflare-dns.com/dns-query?name=sites.gizlet.io&type=TXT")!,
    ]
    public static let ipipURL = URL(string: "https://myip.ipip.net/json")!
    public static let myipURL = URL(string: "https://api.myip.la/en?json")!

    /// Normalized `(scheme, host, port)` tuple for exact origin comparisons.
    public struct Origin: Equatable, Hashable, Sendable {
        public let scheme: String
        public let host: String
        public let port: Int

        public init?(url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host?.lowercased(), !host.isEmpty
            else { return nil }
            self.scheme = scheme
            self.host = host
            self.port = url.port ?? (scheme == "https" ? 443 : 80)
        }
    }

    public let origin: URL
    public let isOverride: Bool
    public let mirrors: SiteMirrorTable
    public let preferences: SitePreferences
    public let location: SiteLocation?

    public static let `default` = GizletSite(
        origin: canonicalOrigin,
        isOverride: false,
        mirrors: .empty,
        preferences: SitePreferences(),
        location: nil
    )

    public init(origin: URL, isOverride: Bool, mirrors: SiteMirrorTable, preferences: SitePreferences, location: SiteLocation?) {
        self.origin = origin
        self.isOverride = isOverride
        self.mirrors = mirrors
        self.preferences = preferences
        self.location = location
    }

    /// Effective 2-letter lowercase region code (manual preference or detected IP region).
    public var effectiveRegion: String? {
        preferences.effectiveRegion(detected: location)
    }

    public var host: String {
        origin.host?.lowercased() ?? Self.defaultHost
    }

    /// What Settings shows as the effective site: full origin when overridden by `GIZLET_MIRROR`, else host.
    public var displaySite: String {
        isOverride ? origin.absoluteString : host
    }

    public var storeAPI: URL {
        origin.appendingPathComponent("api")
    }

    public var updateFeedURL: URL {
        origin.appendingPathComponent("assets/macos/latest.json")
    }

    public var updateReleasesURL: URL {
        origin.appendingPathComponent("assets/macos/releases", isDirectory: true)
    }

    public var osReleaseLatestURL: URL {
        origin.appendingPathComponent("api/v1/os/releases/latest")
    }

    /// Rewrites `https://<official>/assets/...` to `<current-site-origin>/assets/...`.
    public func assetURL(for url: URL) -> URL {
        guard url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443,
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              mirrors.isOfficial(host),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.percentEncodedPath.hasPrefix("/assets/"),
              let target = URLComponents(url: origin, resolvingAgainstBaseURL: false)
        else { return url }
        var rewritten = components
        rewritten.scheme = target.scheme
        rewritten.host = target.host
        rewritten.port = target.port
        return rewritten.url ?? url
    }

    /// Strictly requires HTTPS unless `GIZLET_MIRROR` uses `http://` and `url` matches that exact origin.
    public func allows(_ url: URL) -> Bool {
        guard let target = Origin(url: url) else { return false }
        if target.scheme == "https" { return true }
        if target.scheme == "http", isOverride, let overrideOrigin = Origin(url: origin) {
            return overrideOrigin == target
        }
        return false
    }

    /// Extracts normalized `scheme://host[:port]` from `url`, without path/query/fragment.
    static func originURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty
        else { return nil }
        let hostText = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let portText = url.port.map { ":\($0)" } ?? ""
        return URL(string: "\(scheme)://\(hostText)\(portText)")
    }

    // MARK: Resolution

    /// Resolves the active site from environment override, saved preferences, mirror table, and IP location.
    public static func resolve(
        mirrors: SiteMirrorTable,
        preferences: SitePreferences,
        location: SiteLocation?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> GizletSite {
        if let override = mirrorOverride(environment: environment) {
            return GizletSite(origin: override, isOverride: true, mirrors: mirrors, preferences: preferences, location: location)
        }
        let host: String
        if let pinned = preferences.mirror, mirrors.isOfficial(pinned) {
            host = pinned
        } else {
            host = mirrors.host(for: preferences.effectiveRegion(detected: location))
        }
        let origin = URL(string: "https://\(host)") ?? canonicalOrigin
        return GizletSite(origin: origin, isOverride: false, mirrors: mirrors, preferences: preferences, location: location)
    }

    // MARK: GIZLET_MIRROR override

    public static func mirrorOverride(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let value = environment[mirrorOverrideEnvKey] else { return nil }
        return parseMirrorOverride(value)
    }

    /// Accepts any valid `http://` or `https://` origin (optional port, optional single trailing `/`,
    /// no path/query/fragment/userinfo), lowercasing scheme & host and stripping any trailing `/`.
    public static func parseMirrorOverride(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("?"),
              !trimmed.contains("#"),
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) })
        else { return nil }

        guard let schemeRange = trimmed.range(of: "://") else { return nil }
        let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }

        var authority = trimmed[schemeRange.upperBound...]
        if authority.hasSuffix("/") {
            authority = authority.dropLast()
        }
        guard !authority.isEmpty,
              !authority.contains("/"),
              !authority.contains("@"),
              !authority.hasSuffix(":")
        else { return nil }

        let hostPart: Substring
        let port: Int?
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            let inner = String(authority[authority.index(after: authority.startIndex)..<close])
            guard isValidIPv6(inner) else { return nil }
            hostPart = authority[...close]
            let rest = authority[authority.index(after: close)...]
            if rest.isEmpty {
                port = nil
            } else if rest.hasPrefix(":") {
                let digits = rest.dropFirst()
                guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let value = Int(digits), (1...65535).contains(value)
                else { return nil }
                port = value
            } else {
                return nil
            }
        } else if let colon = authority.lastIndex(of: ":") {
            let candidate = authority[..<colon]
            let digits = authority[authority.index(after: colon)...]
            guard !candidate.isEmpty, !candidate.contains(":"),
                  !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(digits), (1...65535).contains(value)
            else { return nil }
            hostPart = candidate
            port = value
        } else {
            hostPart = authority
            port = nil
        }

        let normalizedHost = hostPart.lowercased()
        if !normalizedHost.hasPrefix("[") {
            guard isValidOriginHost(normalizedHost) else { return nil }
        }
        let portSuffix = port.map { ":\($0)" } ?? ""
        return URL(string: "\(scheme)://\(normalizedHost)\(portSuffix)")
    }

    private static func isValidOriginHost(_ host: String) -> Bool {
        if isValidIPv4(host) { return true }
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy(isValidDNSLabel),
              let last = labels.last,
              last.utf8.contains(where: { (97...122).contains($0) })
        else { return false }
        return true
    }

    // MARK: Domain & IP validation

    /// Validates a non-empty official mirror domain (requires at least one `.` and non-numeric TLD).
    public static func validateDomain(_ input: String) -> String? {
        guard let domain = validateDomainEntry(input), !domain.isEmpty else { return nil }
        return domain
    }

    /// Validates a mirror table entry domain; empty string is accepted as meaning default host.
    static func validateDomainEntry(_ input: String) -> String? {
        let domain = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if domain.isEmpty { return "" }
        guard domain.utf8.count <= 253, domain.contains(".") else { return nil }
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy(isValidDNSLabel),
              let last = labels.last,
              last.utf8.contains(where: { (97...122).contains($0) })
        else { return nil }
        return domain
    }

    private static func isValidDNSLabel(_ label: Substring) -> Bool {
        guard !label.isEmpty, label.utf8.count <= 63,
              !label.hasPrefix("-"), !label.hasSuffix("-")
        else { return false }
        return label.utf8.allSatisfy { byte in
            (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
        }
    }

    public static func isValidIPAddress(_ string: String) -> Bool {
        isValidIPv4(string) || isValidIPv6(string)
    }

    private static func isValidIPv4(_ string: String) -> Bool {
        guard !string.isEmpty, !string.contains("\0"),
              string.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 })
        else { return false }
        var addr = in_addr()
        return string.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }

    private static func isValidIPv6(_ string: String) -> Bool {
        guard !string.isEmpty, !string.contains("\0"),
              string.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte) || byte == 58 || byte == 46
              })
        else { return false }
        var addr = in6_addr()
        return string.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
    }

    // MARK: ISO territories & IP geolocation parsing

    /// All 2-letter ISO territory codes recognized by macOS Foundation, sorted lowercase.
    public static let knownRegionCodes: [String] = {
        Locale.Region.isoRegions
            .map(\.identifier)
            .filter { $0.utf8.count == 2 && $0.utf8.allSatisfy { (65...90).contains($0) } }
            .map { $0.lowercased() }
            .sorted()
    }()

    private static let knownRegionSet: Set<String> = Set(knownRegionCodes)

    public static func isKnownRegion(_ code: String) -> Bool {
        knownRegionSet.contains(code.lowercased())
    }

    private static let zhHansNameToCode: [String: String] = {
        let locale = Locale(identifier: "zh-Hans")
        var map: [String: String] = [:]
        for code in knownRegionCodes {
            if let name = locale.localizedString(forRegionCode: code.uppercased()) {
                map[name] = code
            }
        }
        return map
    }()

    private static let englishNameToCode: [String: String] = {
        let locale = Locale(identifier: "en")
        var map: [String: String] = [:]
        for code in knownRegionCodes {
            if let name = locale.localizedString(forRegionCode: code.uppercased()) {
                map[name.lowercased()] = code
            }
        }
        return map
    }()

    private static func chinaRegionCode(_ name: String) -> String? {
        switch name {
        case "香港", "中国香港", "香港特别行政区", "中国香港特别行政区": "hk"
        case "澳门", "中国澳门", "澳门特别行政区", "中国澳门特别行政区": "mo"
        case "台湾", "中国台湾", "台湾省", "中国台湾省": "tw"
        default: nil
        }
    }

    /// Maps an IPIP.NET Chinese or English territory name to a lowercase 2-letter ISO region code.
    public static func ipipRegionCode(for name: String) -> String? {
        if let code = chinaRegionCode(name) { return code }
        switch name {
        case "中国", "中国大陆": return "cn"
        case "波黑", "波斯尼亚和黑塞哥维那": return "ba"
        case "刚果民主共和国", "刚果(金)", "刚果（金）": return "cd"
        case "刚果共和国", "刚果(布)", "刚果（布）": return "cg"
        case "多米尼加", "多米尼加共和国": return "do"
        case "马其顿", "北马其顿": return "mk"
        case "巴勒斯坦", "巴勒斯坦领土": return "ps"
        case "英属印度洋领地": return "io"
        default: break
        }
        switch name.lowercased() {
        case "china", "china mainland": return "cn"
        case "hong kong sar china", "hong kong": return "hk"
        case "macao sar china", "macao", "macau": return "mo"
        case "british indian ocean territory": return "io"
        case "south georgia & south sandwich islands": return "gs"
        default: break
        }
        return zhHansNameToCode[name] ?? englishNameToCode[name.lowercased()]
    }

    /// Parses an IPIP.NET JSON response (`https://myip.ipip.net/json`).
    public static func parseIpipResponse(_ data: Data) -> SiteAddress? {
        struct Payload: Decodable {
            var ip: String?
            var location: [String]

            enum CodingKeys: String, CodingKey { case ip, location }
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                ip = try container.decodeIfPresent(String.self, forKey: .ip)
                location = try container.decodeIfPresent([String].self, forKey: .location) ?? []
            }
        }
        struct Response: Decodable {
            var ret: String
            var data: Payload?
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              response.ret == "ok",
              let payload = response.data
        else { return nil }

        let ip = payload.ip.flatMap { isValidIPAddress($0) ? $0 : nil }
        let first = payload.location.first.flatMap(cleanCountryName)
        let region: String?
        if first == "中国", payload.location.count > 1,
           let special = chinaRegionCode(payload.location[1].trimmingCharacters(in: .whitespacesAndNewlines)) {
            region = special
        } else {
            region = first.flatMap(ipipRegionCode(for:))
        }
        return SiteAddress(ip: ip, region: region)
    }

    /// Parses a MyIP.LA JSON response (`https://api.myip.la/en?json`).
    public static func parseMyIpResponse(_ data: Data) -> SiteAddress? {
        struct Location: Decodable {
            var country_code: String?
        }
        struct Response: Decodable {
            var ip: String?
            var location: Location?
        }

        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let ip = response.ip.flatMap { isValidIPAddress($0) ? $0 : nil }
        let region = response.location?.country_code.flatMap { code -> String? in
            let lowered = code.lowercased()
            return (lowered.utf8.count == 2 && lowered.utf8.allSatisfy { (97...122).contains($0) }) ? lowered : nil
        }
        return SiteAddress(ip: ip, region: region)
    }

    private static func cleanCountryName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return trimmed
    }

    /// Races two IP geolocation lookups in parallel; the first complete answer wins immediately,
    /// cancelling the slower one, and falls back to the most complete partial answer if neither is complete.
    public static func raceAddresses(
        _ first: @escaping @Sendable () async -> SiteAddress?,
        _ second: @escaping @Sendable () async -> SiteAddress?
    ) async -> SiteAddress {
        await withTaskGroup(of: SiteAddress?.self) { group in
            group.addTask { await first() }
            group.addTask { await second() }

            var fallback = SiteAddress()
            for await candidate in group {
                guard let address = candidate else { continue }
                if address.isComplete {
                    group.cancelAll()
                    return address
                }
                if address.completenessRank > fallback.completenessRank {
                    fallback = address
                }
            }
            return fallback
        }
    }

    // MARK: Network interface fingerprint

    /// Deterministic hash of active non-loopback network interfaces and addresses, used to invalidate
    /// `site-location.json` when the Mac switches networks.
    public static func currentNetworkKey() -> UInt64 {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let head = pointer else { return 0 }
        defer { freeifaddrs(head) }

        var entries: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr
            else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let name = String(cString: current.pointee.ifa_name)
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(addr.pointee.sa_len)
            if getnameinfo(addr, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                entries.append("\(name)/\(family)/\(String(cString: buffer))")
            }
        }
        entries.sort()
        // FNV-1a 64-bit hash (deterministic across process launches).
        var hash: UInt64 = 14_695_981_039_346_656_037
        for entry in entries {
            for byte in entry.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            hash ^= 0x0A
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}

/// Loads, caches, refreshes, and persists device-wide Gizlet site selection.
public struct SiteResolver: Sendable {
    public let root: DataRoot
    public let environment: [String: String]
    let session: URLSession
    let networkKeyProvider: @Sendable () -> UInt64
    let now: @Sendable () -> Date

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    public init(
        root: DataRoot,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        session: URLSession? = nil,
        networkKey: @escaping @Sendable () -> UInt64 = { GizletSite.currentNetworkKey() },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.root = root
        self.environment = environment
        self.session = session ?? Self.defaultSession
        self.networkKeyProvider = networkKey
        self.now = now
    }

    /// Synchronously resolves the best currently cached site without hitting the network.
    public func cached() -> GizletSite {
        let preferences = SitePreferences.load(from: root)
        let mirrors = SiteMirrorTable.cached(from: root)
        GizletMirrorIP.shared.registerMirrors(mirrors)
        let network = networkKeyProvider()
        let saved = SiteLocation.load(from: root)
        let location = saved?.network == network ? saved : nil
        return GizletSite.resolve(mirrors: mirrors, preferences: preferences, location: location, environment: environment)
    }

    /// True on first launch or when no cached site/location describes this network yet,
    /// so startup should wait for one short-timeout detection before hitting the Store or updates.
    public func needsInitialDetection() -> Bool {
        if GizletSite.mirrorOverride(environment: environment) != nil { return false }
        let preferences = SitePreferences.load(from: root)
        let mirrors = SiteMirrorTable.cached(from: root)
        if !mirrors.discovered { return true }
        if let pinned = preferences.mirror, mirrors.isOfficial(pinned) { return false }
        if preferences.region != nil { return false }
        let network = networkKeyProvider()
        guard let location = SiteLocation.load(from: root), location.network == network else { return true }
        return false
    }

    /// True when the disk cache is missing, expired, or from another network.
    public func needsRefresh() -> Bool {
        if GizletSite.mirrorOverride(environment: environment) != nil { return false }
        let timestamp = now()
        let mirrorsFresh = SiteMirrorTable.read(from: root, now: timestamp)?.fresh ?? false
        let network = networkKeyProvider()
        guard let location = SiteLocation.load(from: root), location.holds(on: network, now: timestamp) else { return true }
        return !(mirrorsFresh || !location.complete)
    }

    /// Refreshes the mirror table (via DoH) and public IP region (racing IPIP.NET and MyIP.LA),
    /// reusing fresh disk caches unless `force` is true, and keeping the last good mirror list offline.
    public func refresh(force: Bool = false) async -> GizletSite {
        if GizletSite.mirrorOverride(environment: environment) != nil {
            return cached()
        }
        let network = networkKeyProvider()
        let timestamp = now()
        let diskMirrors = SiteMirrorTable.read(from: root, now: timestamp)
        let cachedMirrors = diskMirrors?.table ?? .empty
        let mirrorsFresh = diskMirrors?.fresh ?? false

        if !force, let location = SiteLocation.load(from: root), location.holds(on: network, now: timestamp) {
            if mirrorsFresh || !location.complete {
                let preferences = SitePreferences.load(from: root)
                return GizletSite.resolve(mirrors: cachedMirrors, preferences: preferences, location: location, environment: environment)
            }
        }

        async let mirrorsTask: (SiteMirrorTable, Bool) = {
            if !force, mirrorsFresh {
                return (cachedMirrors, true)
            }
            if let discovered = await discoverMirrors() {
                try? writeAtomically(Data(discovered.rawText.utf8), to: SiteMirrorTable.fileURL(in: root))
                return (discovered, true)
            }
            return (cachedMirrors, false)
        }()

        async let addressTask: SiteAddress = detectAddress()

        let previousLocation = SiteLocation.load(from: root)
        let sameNetworkPrevious = previousLocation?.network == network ? previousLocation : nil
        let ((mirrors, mirrorsCurrent), address) = await (mirrorsTask, addressTask)
        GizletMirrorIP.shared.registerMirrors(mirrors)
        // When offline on a new or transient network (neither IP nor region resolved), keep the last
        // known location until connectivity returns so the active site does not flap to the default host.
        let fallbackPrevious = (address.ip == nil && address.region == nil) ? previousLocation : sameNetworkPrevious
        let location = SiteLocation(
            ip: address.ip ?? fallbackPrevious?.ip,
            region: address.region ?? fallbackPrevious?.region,
            network: network,
            complete: address.ip != nil && address.region != nil && mirrorsCurrent,
            checkedAt: now()
        )
        try? location.save(to: root)
        let preferences = SitePreferences.load(from: root)
        return GizletSite.resolve(mirrors: mirrors, preferences: preferences, location: location, environment: environment)
    }

    /// Saves updated device-wide preferences and returns the newly resolved site.
    public func savePreferences(_ preferences: SitePreferences) throws -> GizletSite {
        try preferences.save(to: root)
        return cached()
    }

    /// Discovers the official mirror table by querying DoH resolvers in order.
    public func discoverMirrors() async -> SiteMirrorTable? {
        for url in GizletSite.dohResolvers {
            if let data = await fetch(url, accept: "application/dns-json"),
               let table = SiteMirrorTable.parseDoHResponse(data) {
                return table
            }
        }
        return nil
    }

    /// Races IPIP.NET and MyIP.LA in parallel for the public IP and ISO region code.
    public func detectAddress() async -> SiteAddress {
        await GizletSite.raceAddresses(
            {
                guard let data = await fetch(GizletSite.ipipURL, accept: "application/json") else { return nil }
                return GizletSite.parseIpipResponse(data)
            },
            {
                guard let data = await fetch(GizletSite.myipURL, accept: "application/json") else { return nil }
                return GizletSite.parseMyIpResponse(data)
            }
        )
    }

    private func fetch(_ url: URL, accept: String) async -> Data? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  http.url?.scheme?.lowercased() == "https",
                  data.count <= GizletSite.maxMirrorsBytes
            else { return nil }
            return data
        } catch {
            return nil
        }
    }
}
