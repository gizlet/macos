import Foundation

// The publish API of hosted gizlets, as gizlet/gizlet's docs/hosted-publish.md
// describes it. `H` below is `/api/v1/gizlets/gizlet.io/<owner>/<slug>`.

/// What `POST /api/v1/hosted/inspect` reads from a `gizlet.toml`, so the Launcher parses no TOML.
public struct HostedInspect: Decodable, Equatable, Sendable {
    public struct Package: Decodable, Equatable, Hashable, Sendable {
        public var target: String
        public var tier: String
        public var entry: String?
        /// `gizlet-os`, `windows`, `macos` or `web`.
        public var platform: String

        public init(target: String, tier: String, entry: String? = nil, platform: String) {
            self.target = target
            self.tier = tier
            self.entry = entry
            self.platform = platform
        }
    }

    public var appID: String
    public var name: String
    public var version: String?
    public var kind: String?
    public var hosted: String?
    /// Every repository path the file names (icon, cover, screenshots, about pages), each uploaded with a build.
    public var files: [String]
    public var packages: [Package]

    enum CodingKeys: String, CodingKey {
        case name, version, kind, hosted, files, packages
        case appID = "id"
    }

    public init(appID: String, name: String, version: String? = nil, kind: String? = nil, hosted: String? = nil, files: [String] = [], packages: [Package] = []) {
        self.appID = appID
        self.name = name
        self.version = version
        self.kind = kind
        self.hosted = hosted
        self.files = files
        self.packages = packages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appID = try container.decode(String.self, forKey: .appID)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? appID
        version = try container.decodeIfPresent(String.self, forKey: .version)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        hosted = try container.decodeIfPresent(String.self, forKey: .hosted)
        files = try container.decodeIfPresent([String].self, forKey: .files) ?? []
        packages = try container.decodeIfPresent([Package].self, forKey: .packages) ?? []
    }
}

/// One of the caller's hosted gizlets, as `GET /api/v1/hosted` lists them.
public struct HostedGizlet: Decodable, Equatable, Identifiable, Sendable {
    public var id: String { repo }
    public var repo: String
    public var owner: String
    public var slug: String
    public var appID: String
    public var name: String
    public var iconURL: URL?
    public var version: String?
    public var nextBuild: Int?
    public var stable: String?
    public var dev: String?
    public var github: String?
    public var shareURL: URL?

    enum CodingKeys: String, CodingKey {
        case repo, owner, slug, name, version, stable, dev, github
        case appID = "id"
        case iconURL = "icon_url"
        case nextBuild = "next_build"
        case shareURL = "share_url"
    }

    public init(repo: String, owner: String, slug: String, appID: String, name: String, iconURL: URL? = nil, version: String? = nil,
                nextBuild: Int? = nil, stable: String? = nil, dev: String? = nil, github: String? = nil, shareURL: URL? = nil) {
        self.repo = repo
        self.owner = owner
        self.slug = slug
        self.appID = appID
        self.name = name
        self.iconURL = iconURL
        self.version = version
        self.nextBuild = nextBuild
        self.stable = stable
        self.dev = dev
        self.github = github
        self.shareURL = shareURL
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        let key = StoreRepo(repo)
        owner = try container.decodeIfPresent(String.self, forKey: .owner) ?? key?.owner ?? ""
        slug = try container.decodeIfPresent(String.self, forKey: .slug) ?? key?.name ?? ""
        appID = try container.decodeIfPresent(String.self, forKey: .appID) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? slug
        iconURL = try? container.decodeIfPresent(URL.self, forKey: .iconURL)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        nextBuild = try container.decodeIfPresent(Int.self, forKey: .nextBuild)
        stable = try container.decodeIfPresent(String.self, forKey: .stable)
        dev = try container.decodeIfPresent(String.self, forKey: .dev)
        github = try container.decodeIfPresent(String.self, forKey: .github)
        shareURL = try? container.decodeIfPresent(URL.self, forKey: .shareURL)
    }
}

/// The GitHub repository a hosted gizlet is bound to.
public struct HostedGitHub: Decodable, Equatable, Sendable {
    public var repo: String
    public var repositoryID: UInt64?
    public var isPrivate: Bool
    public var boundBy: String?
    public var boundAt: String?

    enum CodingKeys: String, CodingKey {
        case repo, github
        case repositoryID = "repository_id"
        case isPrivate = "private"
        case boundBy = "bound_by"
        case boundAt = "bound_at"
    }

    public init(repo: String, repositoryID: UInt64? = nil, isPrivate: Bool = false, boundBy: String? = nil, boundAt: String? = nil) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.isPrivate = isPrivate
        self.boundBy = boundBy
        self.boundAt = boundAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decodeIfPresent(String.self, forKey: .repo) ?? container.decode(String.self, forKey: .github)
        repositoryID = try container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        boundBy = try container.decodeIfPresent(String.self, forKey: .boundBy)
        boundAt = try container.decodeIfPresent(String.self, forKey: .boundAt)
    }

    /// `owner/repo`, without `github.com/`.
    public var shortName: String { StoreRepo.shortName(of: repo) }

    /// When it was bound, when the server said.
    public var boundDate: Date? { boundAt.flatMap(parseServerDate) }
}

/// One build of a hosted gizlet, newest first in `HostedState.builds`.
public struct HostedBuild: Decodable, Equatable, Identifiable, Sendable {
    public struct Source: Decodable, Equatable, Sendable {
        /// `web`, `macos`, `windows`, `script`, `api-key` or `github-actions`.
        public var kind: String
        public var commit: String?

        public init(kind: String, commit: String? = nil) {
            self.kind = kind
            self.commit = commit
        }
    }

    public var id: String { "\(channel):\(tag)" }
    public var build: Int
    public var tag: String
    public var version: String
    /// `dev` or `stable`.
    public var channel: String
    /// `uploading`, `checking`, `ready` or `failed`.
    public var status: String
    /// `pending`, `latest`, `spare`, `stable`, `previous_stable` or `failed`.
    public var role: String
    public var promotable: Bool
    public var source: Source?
    public var platforms: [String]
    public var error: String?
    public var createdAt: String?

    enum CodingKeys: String, CodingKey {
        case build, tag, version, channel, status, role, promotable, source, platforms, error
        case createdAt = "created_at"
    }

    public init(build: Int, tag: String, version: String, channel: String, status: String, role: String, promotable: Bool = false,
                source: Source? = nil, platforms: [String] = [], error: String? = nil, createdAt: String? = nil) {
        self.build = build
        self.tag = tag
        self.version = version
        self.channel = channel
        self.status = status
        self.role = role
        self.promotable = promotable
        self.source = source
        self.platforms = platforms
        self.error = error
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        build = try container.decode(Int.self, forKey: .build)
        tag = try container.decode(String.self, forKey: .tag)
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? String(tag.dropFirst(tag.hasPrefix("v") ? 1 : 0))
        channel = try container.decodeIfPresent(String.self, forKey: .channel) ?? (version.contains("-") ? "dev" : "stable")
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "ready"
        role = try container.decodeIfPresent(String.self, forKey: .role) ?? ""
        promotable = try container.decodeIfPresent(Bool.self, forKey: .promotable) ?? false
        source = try? container.decodeIfPresent(Source.self, forKey: .source)
        platforms = try container.decodeIfPresent([String].self, forKey: .platforms) ?? []
        // A failed check's reason; a server that sends it as an object gives its message.
        if let text = try? container.decodeIfPresent(String.self, forKey: .error) {
            error = text
        } else {
            struct Detail: Decodable { var message: String? }
            error = (try? container.decodeIfPresent(Detail.self, forKey: .error))?.message
        }
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
    }

    public var isStable: Bool { channel == "stable" }
    public var isPending: Bool { status == "uploading" || status == "checking" }
    public var isReady: Bool { status == "ready" }
    public var isFailed: Bool { status == "failed" }
    /// `X.Y.Z` of a `X.Y.Z-dev.N` version.
    public var baseVersion: String { String(version.prefix { $0 != "-" }) }
}

/// The whole state a publish console shows, from `GET H/builds`.
public struct HostedState: Decodable, Equatable, Sendable {
    public var repo: String
    public var owner: String
    public var slug: String
    public var appID: String
    public var name: String
    public var repositoryID: UInt64?
    /// The next stable version, `X.Y.Z`.
    public var version: String
    public var nextBuild: Int
    public var stable: String?
    public var dev: String?
    public var github: HostedGitHub?
    public var shortLink: String?
    public var shareURL: URL?
    public var visibility: String?
    public var visibilityReason: String?
    public var builds: [HostedBuild]

    enum CodingKeys: String, CodingKey {
        case repo, owner, slug, name, version, stable, dev, github, visibility, builds
        case appID = "id"
        case repositoryID = "repository_id"
        case nextBuild = "next_build"
        case shortLink = "short_link"
        case shareURL = "share_url"
        case visibilityReason = "visibility_reason"
    }

    public init(repo: String, appID: String, name: String, version: String, nextBuild: Int, repositoryID: UInt64? = nil, stable: String? = nil,
                dev: String? = nil, github: HostedGitHub? = nil, shortLink: String? = nil, shareURL: URL? = nil, visibility: String? = nil,
                visibilityReason: String? = nil, builds: [HostedBuild] = []) {
        self.repo = repo
        let key = StoreRepo(repo)
        owner = key?.owner ?? ""
        slug = key?.name ?? ""
        self.appID = appID
        self.name = name
        self.version = version
        self.nextBuild = nextBuild
        self.repositoryID = repositoryID
        self.stable = stable
        self.dev = dev
        self.github = github
        self.shortLink = shortLink
        self.shareURL = shareURL
        self.visibility = visibility
        self.visibilityReason = visibilityReason
        self.builds = builds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        let key = StoreRepo(repo)
        owner = try container.decodeIfPresent(String.self, forKey: .owner) ?? key?.owner ?? ""
        slug = try container.decodeIfPresent(String.self, forKey: .slug) ?? key?.name ?? ""
        appID = try container.decodeIfPresent(String.self, forKey: .appID) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? slug
        repositoryID = try container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "0.1.0"
        nextBuild = try container.decodeIfPresent(Int.self, forKey: .nextBuild) ?? 1
        stable = try container.decodeIfPresent(String.self, forKey: .stable)
        dev = try container.decodeIfPresent(String.self, forKey: .dev)
        github = try? container.decodeIfPresent(HostedGitHub.self, forKey: .github)
        shortLink = try container.decodeIfPresent(String.self, forKey: .shortLink)
        shareURL = try? container.decodeIfPresent(URL.self, forKey: .shareURL)
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        visibilityReason = try container.decodeIfPresent(String.self, forKey: .visibilityReason)
        builds = try container.decodeIfPresent([HostedBuild].self, forKey: .builds) ?? []
    }

    public var key: StoreRepo? { StoreRepo(repo) }
    public var devBuilds: [HostedBuild] { builds.filter { !$0.isStable } }
    public var stableBuilds: [HostedBuild] { builds.filter(\.isStable) }
    /// The newest ready development build, which the dev channel installs.
    public var latestDev: HostedBuild? { devBuilds.first { $0.role == "latest" } ?? devBuilds.first(where: \.isReady) }
    /// A stable release being written and checked: the stable entry the server lists as `pending`.
    public var stableInProgress: HostedBuild? { stableBuilds.first { $0.role == "pending" || $0.isPending } }
}

/// A file or package handed in when a build is opened.
public struct BuildFile: Codable, Equatable, Sendable {
    public var path: String
    public var size: UInt64
    public var sha256: String

    public init(path: String, size: UInt64, sha256: String) {
        self.path = path
        self.size = size
        self.sha256 = sha256
    }
}

public struct BuildPackage: Codable, Equatable, Sendable {
    public var target: String
    public var tier: String
    public var size: UInt64
    public var sha256: String

    public init(target: String, tier: String, size: UInt64, sha256: String) {
        self.target = target
        self.tier = tier
        self.size = size
        self.sha256 = sha256
    }
}

/// What `POST H/builds` answers: the build number, and what this gizlet does not have stored yet.
public struct OpenedBuild: Decodable, Equatable, Sendable {
    public struct Blob: Decodable, Equatable, Sendable {
        public var sha256: String
        public var size: UInt64?
        public var parts: Int

        public init(sha256: String, size: UInt64? = nil, parts: Int) {
            self.sha256 = sha256
            self.size = size
            self.parts = parts
        }
    }

    public var build: Int
    public var version: String
    public var tag: String
    public var status: String
    public var partSize: UInt64
    public var missing: [Blob]
    public var expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case build, version, tag, status, missing
        case partSize = "part_size"
        case expiresAt = "expires_at"
    }

    public init(build: Int, version: String, tag: String, status: String = "uploading", partSize: UInt64, missing: [Blob], expiresAt: String? = nil) {
        self.build = build
        self.version = version
        self.tag = tag
        self.status = status
        self.partSize = partSize
        self.missing = missing
        self.expiresAt = expiresAt
    }
}

/// What `POST H/builds/{build}/submit` answers.
public struct SubmittedBuild: Decodable, Equatable, Sendable {
    public var build: Int?
    public var tag: String
    public var status: String
    public var statusURL: URL?
    public var shareURL: URL?

    enum CodingKeys: String, CodingKey {
        case build, tag, status
        case statusURL = "status_url"
        case shareURL = "share_url"
    }
}

/// What `POST H/stable` answers.
public struct StableRelease: Decodable, Equatable, Sendable {
    public var tag: String
    public var status: String
    public var from: String?
    public var nextVersion: String?

    enum CodingKeys: String, CodingKey {
        case tag, status, from
        case nextVersion = "next_version"
    }
}

/// What `PUT H/version` answers.
public struct HostedVersion: Decodable, Equatable, Sendable {
    public var version: String
    public var nextBuild: Int?

    enum CodingKeys: String, CodingKey {
        case version
        case nextBuild = "next_build"
    }
}

/// The repositories of the account's linked GitHub login, for binding one.
public struct GitHubRepoList: Decodable, Equatable, Sendable {
    public struct Repo: Decodable, Equatable, Identifiable, Sendable {
        public var id: String { repo }
        /// `owner/repo`.
        public var repo: String
        public var permission: String?
        public var isPrivate: Bool
        public var bindable: Bool
        /// `permission`, `app_not_installed`, `taken` or `store_gizlet`.
        public var reason: String?
        public var boundTo: String?

        enum CodingKeys: String, CodingKey {
            case repo, permission, bindable, reason
            case isPrivate = "private"
            case boundTo = "bound_to"
        }

        public init(repo: String, permission: String? = nil, isPrivate: Bool = false, bindable: Bool, reason: String? = nil, boundTo: String? = nil) {
            self.repo = repo
            self.permission = permission
            self.isPrivate = isPrivate
            self.bindable = bindable
            self.reason = reason
            self.boundTo = boundTo
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            repo = try container.decode(String.self, forKey: .repo)
            permission = try container.decodeIfPresent(String.self, forKey: .permission)
            isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
            bindable = try container.decodeIfPresent(Bool.self, forKey: .bindable) ?? false
            reason = try container.decodeIfPresent(String.self, forKey: .reason)
            boundTo = try container.decodeIfPresent(String.self, forKey: .boundTo)
        }
    }

    public var linked: Bool
    public var login: String?
    public var repos: [Repo]

    public init(linked: Bool, login: String? = nil, repos: [Repo] = []) {
        self.linked = linked
        self.login = login
        self.repos = repos
    }

    enum CodingKeys: String, CodingKey { case linked, login, repos }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        linked = try container.decodeIfPresent(Bool.self, forKey: .linked) ?? false
        login = try container.decodeIfPresent(String.self, forKey: .login)
        repos = try container.decodeIfPresent([Repo].self, forKey: .repos) ?? []
    }
}

/// An answer of the publish API that is not a success: `{"error": {"code", "message", …}}`,
/// or RFC 8628's `{"error": "authorization_pending"}` from the device flow.
public struct PublishAPIError: Error, LocalizedError, Equatable {
    public var status: Int
    public var code: String
    public var message: String
    /// The sha256 of each blob still missing, with `incomplete`.
    public var missing: [String]
    /// Where to install the Gizlet GitHub App, with `app_not_installed`.
    public var installURL: URL?

    public init(status: Int, code: String, message: String, missing: [String] = [], installURL: URL? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.missing = missing
        self.installURL = installURL
    }

    public var errorDescription: String? { message }
    public static let offline = PublishAPIError(status: 0, code: "offline", message: "gizlet.io cannot be reached; check the connection")

    /// Whether trying the same request again later may work: no connection, a timeout or the server's own trouble.
    public var isTransient: Bool { code == Self.offline.code || status >= 500 || status == 408 }

    static func parse(_ data: Data, status: Int) -> PublishAPIError? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let code = object["error"] as? String {
            return PublishAPIError(status: status, code: code, message: object["error_description"] as? String ?? code)
        }
        guard let body = object["error"] as? [String: Any], let code = body["code"] as? String else { return nil }
        let missing = (body["missing"] ?? object["missing"]) as? [String] ?? []
        let install = (body["install_url"] ?? object["install_url"]) as? String
        return PublishAPIError(status: status, code: code, message: body["message"] as? String ?? code, missing: missing,
                               installURL: install.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil })
    }
}

/// The answer to one uploaded part.
public enum PartUpload: Equatable, Sendable {
    /// 204: the blob still has parts missing.
    case stored
    /// 201: the blob is whole.
    case whole
}

/// The gizlet.io publish API at `<site>/api/v1`, signed in with the device
/// flow's `gizlet-desktop` token. Requests go to the current site, as the
/// Store's do, and say they come from the macOS Launcher.
public struct PublishClient: Sendable {
    public static let deviceClientID = "gizlet-desktop"
    /// `X-Gizlet-Client`, so builds record where they came from.
    public static let clientName = "macos"

    public var site: GizletSite
    public var api: URL
    public var token: String?
    var session: URLSession

    public init(site: GizletSite = .default, token: String? = nil, session: URLSession = .shared) {
        self.init(api: site.storeAPI, site: site, token: token, session: session)
    }

    public init(api: URL, site: GizletSite = .default, token: String? = nil, session: URLSession = .shared) {
        self.site = site
        self.api = api
        self.token = token
        self.session = session
    }

    public func signedIn(_ token: String?) -> PublishClient {
        var copy = self
        copy.token = token
        return copy
    }

    // MARK: Account

    public func deviceCode() async throws -> DeviceCode {
        try await send("POST", "/v1/auth/device/code", body: ["client_id": Self.deviceClientID])
    }

    /// One poll of the device flow: the token once the user allowed the code, else the error the server gave.
    public func deviceToken(_ deviceCode: String) async throws -> String {
        struct Answer: Decodable { var access_token: String }
        let answer: Answer = try await send("POST", "/v1/auth/device/token", body: [
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": deviceCode, "client_id": Self.deviceClientID,
        ])
        return answer.access_token
    }

    public func me() async throws -> GizletAccount {
        try await send("GET", "/v1/me")
    }

    // MARK: Handhelds

    /// The devices signed in to the account: handhelds, computers and tools.
    public func devices() async throws -> [AccountDevice] {
        struct Answer: Decodable { var devices: [AccountDevice] }
        let answer: Answer = try await send("GET", "/v1/me/devices")
        return answer.devices
    }

    /// A ticket gizlet.io signs for one of the account's handhelds, for the nonce it gave: the handheld
    /// trades it for a session. `name` is how the handheld lists this computer.
    public func lanTicket(device id: String, nonce: String, name: String?) async throws -> String {
        guard id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil else {
            throw PublishAPIError(status: 400, code: "bad_device", message: "\(id) is not a device id")
        }
        struct Body: Encodable { var nonce: String; var name: String? }
        struct Answer: Decodable { var ticket: String }
        let answer: Answer = try await send("POST", "/v1/me/devices/\(id)/lan-ticket", body: Body(nonce: nonce, name: name))
        return answer.ticket
    }

    // MARK: Hosted gizlets

    public func inspect(_ gizletToml: String) async throws -> HostedInspect {
        try await send("POST", "/v1/hosted/inspect", body: ["gizlet_toml": gizletToml])
    }

    public func hostedGizlets() async throws -> [HostedGizlet] {
        struct Answer: Decodable { var gizlets: [HostedGizlet] }
        let answer: Answer = try await send("GET", "/v1/hosted")
        return answer.gizlets.map(rewrite)
    }

    public struct NewGizlet: Encodable, Sendable {
        public var slug: String
        public var id: String
        public var name: String?
        public var version: String?

        public init(slug: String, id: String, name: String? = nil, version: String? = nil) {
            self.slug = slug
            self.id = id
            self.name = name
            self.version = version
        }
    }

    public func create(_ gizlet: NewGizlet) async throws -> HostedState {
        try await send("POST", "/v1/hosted", body: gizlet)
    }

    public func state(_ key: StoreRepo) async throws -> HostedState {
        try await send("GET", "\(try path(key))/builds")
    }

    public func openBuild(_ key: StoreRepo, gizletToml: String, files: [BuildFile], packages: [BuildPackage]) async throws -> OpenedBuild {
        struct Body: Encodable { var gizlet_toml: String; var files: [BuildFile]; var packages: [BuildPackage] }
        return try await send("POST", "\(try path(key))/builds", body: Body(gizlet_toml: gizletToml, files: files, packages: packages))
    }

    /// Uploads part `part` (from 1) of a missing blob as the raw body.
    public func uploadPart(_ key: StoreRepo, sha256: String, part: Int, data: Data,
                           progress: (@Sendable (Int64) -> Void)? = nil) async throws -> PartUpload {
        var request = try request("PUT", "\(try path(key))/blobs/\(sha256)/\(part)")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        request.timeoutInterval = 120
        let (_, status) = try await perform(request, upload: data, progress: progress)
        return status == 201 ? .whole : .stored
    }

    public func submit(_ key: StoreRepo, build: Int) async throws -> SubmittedBuild {
        try await send("POST", "\(try path(key))/builds/\(build)/submit")
    }

    public func publishStable(_ key: StoreRepo, build: Int) async throws -> StableRelease {
        try await send("POST", "\(try path(key))/stable", body: ["build": build])
    }

    public func setVersion(_ key: StoreRepo, version: String) async throws -> HostedVersion {
        try await send("PUT", "\(try path(key))/version", body: ["version": version])
    }

    public func bindGitHub(_ key: StoreRepo, repo: String) async throws -> HostedGitHub {
        try await send("PUT", "\(try path(key))/github", body: ["repo": repo])
    }

    public func unbindGitHub(_ key: StoreRepo) async throws {
        let _: Empty = try await send("DELETE", "\(try path(key))/github")
    }

    public func githubRepos(matching words: String = "") async throws -> GitHubRepoList {
        try await send("GET", "/v1/me/github/repos", query: [URLQueryItem(name: "q", value: words.trimmingCharacters(in: .whitespacesAndNewlines))])
    }

    public func delete(_ key: StoreRepo, confirm slug: String) async throws {
        let _: Empty = try await send("DELETE", try path(key), body: ["confirm": slug])
    }

    // MARK: Requests

    private func path(_ key: StoreRepo) throws -> String {
        guard key.isHosted else { throw PublishAPIError(status: 400, code: "bad_repo", message: "\(key) is not a hosted gizlet") }
        return "/v1/gizlets/\(key.key)"
    }

    private func rewrite(_ gizlet: HostedGizlet) -> HostedGizlet {
        var copy = gizlet
        copy.iconURL = copy.iconURL.map(site.assetURL(for:))
        return copy
    }

    private struct Empty: Decodable {}

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        var components = URLComponents(url: api.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url, site.allows(url) else {
            throw PublishAPIError(status: 0, code: "bad_url", message: "The gizlet.io URL is not allowed")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.clientName, forHTTPHeaderField: "X-Gizlet-Client")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await decode(perform(try request(method, path, query: query)))
    }

    private func send<T: Decodable, Body: Encodable>(_ method: String, _ path: String, body: Body) async throws -> T {
        var request = try request(method, path)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await decode(perform(request))
    }

    private func decode<T: Decodable>(_ answer: (Data, Int)) throws -> T {
        if T.self == Empty.self { return Empty() as! T }
        do {
            return try JSONDecoder().decode(T.self, from: answer.0)
        } catch {
            throw PublishAPIError(status: answer.1, code: "bad_answer", message: "gizlet.io sent an answer this version cannot read")
        }
    }

    private func perform(_ request: URLRequest, upload: Data? = nil, progress: (@Sendable (Int64) -> Void)? = nil) async throws -> (Data, Int) {
        let data: Data
        let response: URLResponse
        do {
            if let upload {
                (data, response) = try await session.upload(for: request, from: upload, delegate: progress.map(UploadProgress.init))
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .timedOut,
                                             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .secureConnectionFailed].contains(error.code) {
            throw PublishAPIError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw PublishAPIError.parse(data, status: status) ?? PublishAPIError(status: status, code: "http_\(status)", message: "gizlet.io answered \(status)")
        }
        return (data, status)
    }
}

/// Reports the bytes of one part sent so far.
private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @Sendable (Int64) -> Void

    init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        report(totalBytesSent)
    }
}

/// An ISO 8601 date the server sent, with or without fractional seconds.
public func parseServerDate(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: text)
}
