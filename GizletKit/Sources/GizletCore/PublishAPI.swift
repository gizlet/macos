import Foundation

// The unified publish API for both hosted (`gizlet.io/<owner>/<slug>`) and GitHub-linked
// (`github.com/<owner>/<repo>`) gizlets, as gizlet/gizlet's docs/hosted-publish.md describes it.

/// What `POST /api/v1/hosted/inspect` reads from a `gizlet.toml`, so the Launcher parses no TOML.
public struct HostedInspect: Decodable, Equatable, Sendable {
    public struct Asset: Decodable, Equatable, Hashable, Sendable {
        public var name: String
        public var kind: AssetKind
        public var mount: String
        public var download: Bool
        public var required: Bool
        public var generic: Bool
        public var title: String?
        public var titles: [String: String]?
        public var detect: [DetectRule]?
        public var file: String

        public init(name: String, kind: AssetKind = .dir, mount: String = "",
                    download: Bool = true, required: Bool = true, generic: Bool = false,
                    title: String? = nil, titles: [String: String]? = nil,
                    detect: [DetectRule]? = nil, file: String = "") {
            self.name = name
            self.kind = kind
            self.mount = mount
            self.download = download
            self.required = required
            self.generic = generic
            self.title = title
            self.titles = titles
            self.detect = detect
            self.file = file
        }

        enum CodingKeys: String, CodingKey {
            case name, kind, mount, download, required, generic, title, titles, detect, file
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            kind = try container.decodeIfPresent(AssetKind.self, forKey: .kind) ?? .dir
            mount = try container.decodeIfPresent(String.self, forKey: .mount) ?? ""
            download = try container.decodeIfPresent(Bool.self, forKey: .download) ?? true
            required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? true
            generic = try container.decodeIfPresent(Bool.self, forKey: .generic) ?? false
            title = try container.decodeIfPresent(String.self, forKey: .title)
            titles = try container.decodeIfPresent([String: String].self, forKey: .titles)
            detect = try container.decodeIfPresent([DetectRule].self, forKey: .detect)
            file = try container.decodeIfPresent(String.self, forKey: .file) ?? ""
        }

        public func displayTitle(for language: String) -> String {
            localized(titles ?? [:], language) ?? title ?? name
        }
    }

    public struct Package: Decodable, Equatable, Hashable, Sendable {
        public var target: String
        public var tier: String
        public var entry: String?
        /// `gizlet-os`, `windows`, `macos` or `web`.
        public var platform: String
        public var rootfs: String?
        public var runner: String?
        public var runtimes: [String]?
        public var args: [String]?
        public var payload: String?
        public var mountNames: [String]?
        /// Subset of `[[assets]]` names mounted by this package; nil or empty for non-split packages.
        public var assets: [String]?
        /// Schema version derived by `gizlet.toml` inspection (`4` or `5` when split).
        public var schema: Int?

        enum CodingKeys: String, CodingKey {
            case target, tier, entry, platform, rootfs, runner, runtimes, args, payload, assets, schema
            case mountNames = "mount_names"
        }

        public init(target: String, tier: String, entry: String? = nil, platform: String,
                    rootfs: String? = nil, runner: String? = nil, runtimes: [String]? = nil,
                    args: [String]? = nil, payload: String? = nil, mountNames: [String]? = nil,
                    assets: [String]? = nil, schema: Int? = nil) {
            self.target = target
            self.tier = tier
            self.entry = entry
            self.platform = platform
            self.rootfs = rootfs
            self.runner = runner
            self.runtimes = runtimes
            self.args = args
            self.payload = payload
            self.mountNames = mountNames
            self.assets = assets
            self.schema = schema
        }
    }

    public var appID: String
    public var name: String
    public var version: String?
    public var kind: String?
    public var category: String?
    public var platform: String?
    public var subcategories: [String]
    public var permissions: [String]
    public var hosted: String?
    /// Every repository path the file names (icon, cover, screenshots, about pages), each uploaded or reused with a build.
    public var files: [String]
    /// Shared `.gzla` asset packs declared via `[[assets]]` in `gizlet.toml`.
    public var assets: [Asset]
    public var packages: [Package]

    enum CodingKeys: String, CodingKey {
        case name, version, kind, category, platform, subcategories, tags, permissions, hosted, files, assets, packages
        case appID = "id"
    }

    public init(appID: String, name: String, version: String? = nil, kind: String? = nil, category: String? = nil,
                platform: String? = nil, hosted: String? = nil, files: [String] = [], assets: [Asset] = [], packages: [Package] = [],
                subcategories: [String] = [], permissions: [String] = []) {
        self.appID = appID
        self.name = name
        self.version = version
        self.kind = kind
        self.category = category
        self.platform = platform
        self.subcategories = subcategories
        self.permissions = permissions
        self.hosted = hosted
        self.files = files
        self.assets = assets
        self.packages = packages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appID = try container.decode(String.self, forKey: .appID)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? appID
        version = try container.decodeIfPresent(String.self, forKey: .version)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        let decodedSubcategories = try container.decodeIfPresent([String].self, forKey: .subcategories) ?? []
        let decodedTags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        subcategories = normalizeStoreIdentifiers(decodedSubcategories + decodedTags, lowercased: true)
        permissions = normalizeStoreIdentifiers(try container.decodeIfPresent([String].self, forKey: .permissions) ?? [], lowercased: false)
        hosted = try container.decodeIfPresent(String.self, forKey: .hosted)
        files = try container.decodeIfPresent([String].self, forKey: .files) ?? []
        assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
        packages = try container.decodeIfPresent([Package].self, forKey: .packages) ?? []
    }

    public var effectiveSubcategories: [String] { normalizeStoreIdentifiers(subcategories, lowercased: true) }
    public var declaredPermissions: [String] { normalizeStoreIdentifiers(permissions, lowercased: false) }
    public var isInstaller: Bool {
        guard kind != "service" && kind != "runtime" else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "installer" || effectiveSubcategories.contains("installer")
    }
    public var isLauncher: Bool {
        guard kind != "service" && kind != "runtime" else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "launcher" || effectiveSubcategories.contains("launcher")
    }
}

/// One of the caller's managed gizlets (hosted `gizlet.io/*` or GitHub `github.com/*`),
/// decoded from `GET /api/v1/me/gizlets` or `GET /api/v1/hosted`.
public struct HostedGizlet: Decodable, Equatable, Identifiable, Sendable {
    public var id: String { repo }
    public var repo: String
    public var owner: String
    public var slug: String
    public var appID: String
    public var name: String
    public var kind: String?
    public var category: String?
    public var platform: String?
    public var subcategories: [String]
    public var permissions: [String]
    public var iconURL: URL?
    public var version: String?
    public var nextBuild: Int?
    public var updatedAt: Date?
    public var stable: String?
    public var dev: String?
    public var github: String?
    public var gizletID: String?
    public var shareURL: URL?
    public var isHosted: Bool
    public var canManage: Bool

    enum CodingKeys: String, CodingKey {
        case repo, owner, slug, name, kind, category, platform, subcategories, tags, permissions, version, stable, dev, github, hosted, link
        case appID = "id"
        case iconURL = "icon_url"
        case deviceIconURL = "device_icon_url"
        case updatedAt = "updated_at"
        case stableTag = "stable_tag"
        case nextBuild = "next_build"
        case shareURL = "share_url"
        case boundGitHub = "bound_github"
        case gizletID = "gizlet_id"
        case canManage = "can_manage"
    }

    private struct LinkRef: Decodable { var id: String? }

    public init(repo: String, owner: String, slug: String, appID: String, name: String,
                kind: String? = nil, category: String? = nil, platform: String? = nil,
                iconURL: URL? = nil, version: String? = nil,
                nextBuild: Int? = nil, stable: String? = nil, dev: String? = nil, github: String? = nil,
                gizletID: String? = nil, shareURL: URL? = nil,
                isHosted: Bool? = nil, canManage: Bool = true,
                subcategories: [String] = [], permissions: [String] = []) {
        self.repo = repo
        self.owner = owner
        self.slug = slug
        self.appID = appID
        self.name = name
        self.kind = kind
        self.category = category
        self.platform = platform
        self.subcategories = subcategories
        self.permissions = permissions
        self.iconURL = iconURL
        self.version = version
        self.nextBuild = nextBuild
        self.stable = stable
        self.dev = dev
        self.github = github
        self.gizletID = gizletID
        self.shareURL = shareURL
        self.isHosted = isHosted ?? (StoreRepo(repo)?.isHosted ?? true)
        self.canManage = canManage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        let key = StoreRepo(repo)
        owner = try container.decodeIfPresent(String.self, forKey: .owner) ?? key?.owner ?? ""
        slug = try container.decodeIfPresent(String.self, forKey: .slug) ?? key?.name ?? ""
        appID = try container.decodeIfPresent(String.self, forKey: .appID) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? slug
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        let decodedSubcategories = try container.decodeIfPresent([String].self, forKey: .subcategories) ?? []
        let decodedTags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        subcategories = normalizeStoreIdentifiers(decodedSubcategories + decodedTags, lowercased: true)
        permissions = normalizeStoreIdentifiers(try container.decodeIfPresent([String].self, forKey: .permissions) ?? [], lowercased: false)
        iconURL = (try? container.decodeIfPresent(URL.self, forKey: .iconURL))
            ?? (try? container.decodeIfPresent(URL.self, forKey: .deviceIconURL))
        version = try container.decodeIfPresent(String.self, forKey: .version)
        nextBuild = try container.decodeIfPresent(Int.self, forKey: .nextBuild)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt).flatMap(parseServerDate)
        stable = try container.decodeIfPresent(String.self, forKey: .stableTag) ?? container.decodeIfPresent(String.self, forKey: .stable)
        dev = try container.decodeIfPresent(String.self, forKey: .dev)
        github = (try? container.decodeIfPresent(String.self, forKey: .github))
            ?? (try? container.decodeIfPresent(String.self, forKey: .boundGitHub))
        gizletID = (try? container.decodeIfPresent(String.self, forKey: .gizletID))
            ?? (try? container.decodeIfPresent(LinkRef.self, forKey: .link))?.id
        shareURL = try? container.decodeIfPresent(URL.self, forKey: .shareURL)
        isHosted = (try? container.decodeIfPresent(Bool.self, forKey: .hosted)) ?? (key?.isHosted ?? true)
        canManage = (try? container.decodeIfPresent(Bool.self, forKey: .canManage)) ?? true
    }

    public var effectiveGamePlatform: String? {
        guard kind != "service" && kind != "runtime" else { return nil }
        let normalized = platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (normalized?.isEmpty == false) ? normalized : StoreGamePlatform.native.rawValue
    }
    public var effectiveSubcategories: [String] { normalizeStoreIdentifiers(subcategories, lowercased: true) }
    public var declaredPermissions: [String] { normalizeStoreIdentifiers(permissions, lowercased: false) }
    public var isInstaller: Bool {
        guard kind != "service" && kind != "runtime" else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "installer" || effectiveSubcategories.contains("installer")
    }
    public var isLauncher: Bool {
        guard kind != "service" && kind != "runtime" else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "launcher" || effectiveSubcategories.contains("launcher")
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

/// One build or release of a gizlet, newest first in `HostedState.builds`.
public struct HostedBuild: Decodable, Equatable, Identifiable, Sendable {
    public struct Source: Decodable, Equatable, Sendable {
        /// `web`, `macos`, `windows`, `script`, `api-key`, `github-actions` or `github`.
        public var kind: String
        public var commit: String?

        public init(kind: String, commit: String? = nil) {
            self.kind = kind
            self.commit = commit
        }
    }

    public var id: String { tag }
    public var build: Int?
    public var tag: String
    public var version: String
    /// `dev` or `stable`.
    public var channel: String
    /// `uploading`, `checking`, `ready` or `failed`.
    public var status: String
    /// `pending`, `latest`, `spare`, `stable`, `previous_stable` or `failed`.
    public var role: String
    public var isStablePointer: Bool
    public var isPreviousStable: Bool
    public var promotable: Bool
    public var source: Source?
    public var platforms: [String]
    public var error: String?
    public var createdAt: String?
    /// Whether this build includes shared `.gzla` asset packs (used to show single-version GC notice on promote).
    public var hasAssets: Bool

    enum CodingKeys: String, CodingKey {
        case build, tag, version, channel, status, role, promotable, source, platforms, error
        case isStablePointer = "is_stable"
        case isPreviousStable = "is_previous_stable"
        case createdAt = "created_at"
        case hasAssets = "has_assets"
    }

    public init(build: Int?, tag: String, version: String, channel: String, status: String, role: String,
                isStablePointer: Bool? = nil, isPreviousStable: Bool? = nil, promotable: Bool = false,
                source: Source? = nil, platforms: [String] = [], error: String? = nil, createdAt: String? = nil,
                hasAssets: Bool = false) {
        self.build = build
        self.tag = tag
        self.version = version
        self.channel = channel
        self.status = status
        self.role = role
        self.isStablePointer = isStablePointer ?? (role == "stable")
        self.isPreviousStable = isPreviousStable ?? (role == "previous_stable")
        self.promotable = promotable
        self.source = source
        self.platforms = platforms
        self.error = error
        self.createdAt = createdAt
        self.hasAssets = hasAssets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        build = try container.decodeIfPresent(Int.self, forKey: .build)
        tag = try container.decode(String.self, forKey: .tag)
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? String(tag.dropFirst(tag.hasPrefix("v") ? 1 : 0))
        channel = try container.decodeIfPresent(String.self, forKey: .channel) ?? (version.contains("-") ? "dev" : "stable")
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "ready"
        role = try container.decodeIfPresent(String.self, forKey: .role) ?? ""
        isStablePointer = try container.decodeIfPresent(Bool.self, forKey: .isStablePointer) ?? (role == "stable")
        isPreviousStable = try container.decodeIfPresent(Bool.self, forKey: .isPreviousStable) ?? (role == "previous_stable")
        promotable = try container.decodeIfPresent(Bool.self, forKey: .promotable) ?? (status == "ready" && !isStablePointer)
        source = try? container.decodeIfPresent(Source.self, forKey: .source)
        platforms = try container.decodeIfPresent([String].self, forKey: .platforms) ?? []
        if let text = try? container.decodeIfPresent(String.self, forKey: .error) {
            error = text
        } else {
            struct Detail: Decodable { var message: String? }
            error = (try? container.decodeIfPresent(Detail.self, forKey: .error))?.message
        }
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        hasAssets = try container.decodeIfPresent(Bool.self, forKey: .hasAssets) ?? false
    }

    public var isStable: Bool { isStablePointer || role == "stable" }
    public var isPending: Bool { status == "uploading" || status == "checking" }
    public var isReady: Bool { status == "ready" }
    public var isFailed: Bool { status == "failed" }
    /// `X.Y.Z` of a `X.Y.Z-dev.N` version.
    public var baseVersion: String { String(version.prefix { $0 != "-" }) }
}

/// The whole state a publish console shows, from `GET H/manage`.
public struct HostedState: Decodable, Equatable, Sendable {
    public struct LatestArt: Decodable, Equatable, Sendable {
        public var path: String
        public var url: URL?
        public var sha256: String?
        public var size: UInt64?

        public init(path: String, url: URL? = nil, sha256: String? = nil, size: UInt64? = nil) {
            self.path = path
            self.url = url
            self.sha256 = sha256
            self.size = size
        }
    }

    public struct ReusableAsset: Decodable, Equatable, Hashable, Sendable {
        public var name: String
        public var mount: String
        public var file: String
        public var size: UInt64
        public var sha256: String

        public init(name: String, mount: String = "", file: String, size: UInt64, sha256: String) {
            self.name = name
            self.mount = mount
            self.file = file
            self.size = size
            self.sha256 = sha256
        }

        enum CodingKeys: String, CodingKey { case name, mount, file, size, sha256 }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            mount = try container.decodeIfPresent(String.self, forKey: .mount) ?? ""
            file = try container.decode(String.self, forKey: .file)
            size = try container.decode(UInt64.self, forKey: .size)
            sha256 = try container.decode(String.self, forKey: .sha256)
        }
    }

    public var kind: String
    public var canManage: Bool
    public var repo: String
    public var owner: String
    public var slug: String
    public var appID: String
    public var name: String
    public var gizletKind: String?
    public var category: String?
    public var platform: String?
    public var subcategories: [String]
    public var permissions: [String]
    public var runner: String?
    public var runtimes: [String]
    public var args: [String]
    public var payload: String?
    public var rootfs: String?
    public var mountNames: [String]
    public var repositoryID: UInt64?
    public var version: String
    public var nextBuild: Int
    public var stable: String?
    public var stableTag: String?
    public var previousStableTag: String?
    public var dev: String?
    public var github: HostedGitHub?
    public var shortLink: String?
    public var gizletID: String?
    public var shortURL: URL?
    public var shareURL: URL?
    public var visibility: String?
    public var visibilityReason: String?
    public var latestArt: [LatestArt]
    public var latestReusableAssets: [ReusableAsset]
    public var builds: [HostedBuild]

    enum CodingKeys: String, CodingKey {
        case kind, repo, owner, slug, name, category, platform, subcategories, tags, permissions, runner, runtimes, args, payload, rootfs, version, stable, dev, github, visibility, builds
        case gizletKind = "gizlet_kind"
        case mountNames = "mount_names"
        case canManage = "can_manage"
        case appID = "id"
        case repositoryID = "repository_id"
        case nextBuild = "next_build"
        case stableTag = "stable_tag"
        case previousStableTag = "previous_stable_tag"
        case shortLink = "short_link"
        case gizletID = "gizlet_id"
        case shortURL = "short_url"
        case shareURL = "share_url"
        case visibilityReason = "visibility_reason"
        case latestArt = "latest_art"
        case latestReusableAssets = "latest_reusable_assets"
    }

    public init(repo: String, appID: String, name: String, version: String = "0.1.0", nextBuild: Int, repositoryID: UInt64? = nil,
                stable: String? = nil, stableTag: String? = nil, previousStableTag: String? = nil, dev: String? = nil,
                github: HostedGitHub? = nil, shortLink: String? = nil, gizletID: String? = nil, shortURL: URL? = nil,
                shareURL: URL? = nil, visibility: String? = nil,
                visibilityReason: String? = nil, latestArt: [LatestArt] = [], latestReusableAssets: [ReusableAsset] = [],
                builds: [HostedBuild] = [], kind: String? = nil, canManage: Bool = true,
                gizletKind: String? = nil, category: String? = nil, platform: String? = nil,
                runner: String? = nil, runtimes: [String] = [], args: [String] = [],
                payload: String? = nil, rootfs: String? = nil, mountNames: [String] = [],
                subcategories: [String] = [], permissions: [String] = []) {
        self.repo = repo
        let key = StoreRepo(repo)
        self.kind = kind ?? (key?.isHosted == false ? "github" : "hosted")
        self.canManage = canManage
        owner = key?.owner ?? ""
        slug = key?.name ?? ""
        self.appID = appID
        self.name = name
        self.gizletKind = gizletKind
        self.category = category
        self.platform = platform
        self.subcategories = subcategories
        self.permissions = permissions
        self.runner = runner
        self.runtimes = runtimes
        self.args = args
        self.payload = payload
        self.rootfs = rootfs
        self.mountNames = mountNames
        self.version = version
        self.nextBuild = nextBuild
        self.repositoryID = repositoryID
        self.stable = stableTag ?? stable
        self.stableTag = stableTag ?? stable
        self.previousStableTag = previousStableTag
        self.dev = dev
        self.github = github
        self.shortLink = shortLink ?? gizletID
        self.gizletID = gizletID ?? shortLink
        self.shortURL = shortURL
        self.shareURL = shareURL
        self.visibility = visibility
        self.visibilityReason = visibilityReason
        self.latestArt = latestArt
        self.latestReusableAssets = latestReusableAssets
        self.builds = builds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        let key = StoreRepo(repo)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? (key?.isHosted == false ? "github" : "hosted")
        canManage = try container.decodeIfPresent(Bool.self, forKey: .canManage) ?? true
        owner = try container.decodeIfPresent(String.self, forKey: .owner) ?? key?.owner ?? ""
        slug = try container.decodeIfPresent(String.self, forKey: .slug) ?? key?.name ?? ""
        appID = try container.decodeIfPresent(String.self, forKey: .appID) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? slug
        gizletKind = try container.decodeIfPresent(String.self, forKey: .gizletKind)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        let decodedSubcategories = try container.decodeIfPresent([String].self, forKey: .subcategories) ?? []
        let decodedTags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        subcategories = normalizeStoreIdentifiers(decodedSubcategories + decodedTags, lowercased: true)
        permissions = normalizeStoreIdentifiers(try container.decodeIfPresent([String].self, forKey: .permissions) ?? [], lowercased: false)
        runner = try container.decodeIfPresent(String.self, forKey: .runner)
        runtimes = try container.decodeIfPresent([String].self, forKey: .runtimes) ?? []
        args = try container.decodeIfPresent([String].self, forKey: .args) ?? []
        payload = try container.decodeIfPresent(String.self, forKey: .payload)
        rootfs = try container.decodeIfPresent(String.self, forKey: .rootfs)
        mountNames = try container.decodeIfPresent([String].self, forKey: .mountNames) ?? []
        repositoryID = try container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "0.1.0"
        nextBuild = try container.decodeIfPresent(Int.self, forKey: .nextBuild) ?? 1
        let decodedStable = try container.decodeIfPresent(String.self, forKey: .stable)
        let decodedStableTag = try container.decodeIfPresent(String.self, forKey: .stableTag)
        stableTag = decodedStableTag ?? decodedStable
        stable = decodedStable ?? decodedStableTag
        previousStableTag = try container.decodeIfPresent(String.self, forKey: .previousStableTag)
        dev = try container.decodeIfPresent(String.self, forKey: .dev)
        github = try? container.decodeIfPresent(HostedGitHub.self, forKey: .github)
        let decodedShortLink = try container.decodeIfPresent(String.self, forKey: .shortLink)
        let decodedGizletID = try container.decodeIfPresent(String.self, forKey: .gizletID)
        shortLink = decodedShortLink ?? decodedGizletID
        gizletID = decodedGizletID ?? decodedShortLink
        shortURL = try? container.decodeIfPresent(URL.self, forKey: .shortURL)
        shareURL = try? container.decodeIfPresent(URL.self, forKey: .shareURL)
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        visibilityReason = try container.decodeIfPresent(String.self, forKey: .visibilityReason)
        latestArt = try container.decodeIfPresent([LatestArt].self, forKey: .latestArt) ?? []
        latestReusableAssets = try container.decodeIfPresent([ReusableAsset].self, forKey: .latestReusableAssets) ?? []
        builds = try container.decodeIfPresent([HostedBuild].self, forKey: .builds) ?? []
    }

    public var key: StoreRepo? { StoreRepo(repo) }
    public var isHosted: Bool { kind != "github" && (key?.isHosted ?? true) }
    public var effectiveGizletKind: String { gizletKind ?? "app" }
    public var effectiveGamePlatform: String? {
        guard effectiveGizletKind != "service" && effectiveGizletKind != "runtime" else { return nil }
        let normalized = platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (normalized?.isEmpty == false) ? normalized : StoreGamePlatform.native.rawValue
    }
    public var effectiveSubcategories: [String] { normalizeStoreIdentifiers(subcategories, lowercased: true) }
    public var declaredPermissions: [String] { normalizeStoreIdentifiers(permissions, lowercased: false) }
    public var isInstaller: Bool {
        guard effectiveGizletKind != "service" && effectiveGizletKind != "runtime" else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "installer" || effectiveSubcategories.contains("installer")
    }
    public var isLauncher: Bool {
        guard effectiveGizletKind != "service" && effectiveGizletKind != "runtime" else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "launcher" || effectiveSubcategories.contains("launcher")
    }
    public var reusableArtPaths: Set<String> { Set(latestArt.map(\.path)) }
    public var devBuilds: [HostedBuild] { builds.filter { !$0.isStablePointer } }
    public var stableBuilds: [HostedBuild] { builds.filter { $0.isStablePointer || $0.isPreviousStable } }
    /// The newest ready build on the dev channel.
    public var latestDev: HostedBuild? { builds.first { $0.role == "latest" } ?? builds.first(where: \.isReady) }
}

/// What `PUT /api/v1/me/gizlets/{repo}/link` answers.
public struct GizletLinkInfo: Decodable, Equatable, Sendable {
    public var id: String
    public var url: URL?
    public var repo: String
    public var shareURL: URL?

    enum CodingKeys: String, CodingKey {
        case id, url, repo
        case shareURL = "share_url"
    }

    public init(id: String, url: URL? = nil, repo: String, shareURL: URL? = nil) {
        self.id = id
        self.url = url
        self.repo = repo
        self.shareURL = shareURL
    }
}

/// Availability check result from `GET /api/v1/links/{id}`.
public enum GizletLinkAvailability: Equatable, Sendable {
    case available
    case mine(current: Bool)
    case taken
    case reserved
    case invalid(String)
}

/// Client-side format validation matching `gizlet/gizlet` `src/links.ts`.
public enum GizletLinkValidation {
    public static let maxLength = 32

    public enum Problem: Equatable, Sendable {
        case empty, tooShort(Int), tooLong, format
    }

    public static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func problem(for raw: String, minLength: Int = 6) -> Problem? {
        let id = normalize(raw)
        if id.isEmpty { return .empty }
        if id.count > maxLength { return .tooLong }
        if id.range(of: #"^[a-z](?:[a-z0-9]|-(?=[a-z0-9]))*$"#, options: .regularExpression) == nil { return .format }
        if id.count < minLength { return .tooShort(minLength) }
        return nil
    }
}

/// A store art file handed in when opening a build (Step 1): either fresh bytes or reused from the latest ready release.
public enum BuildArt: Encodable, Equatable, Sendable {
    case file(path: String, size: UInt64, sha256: String)
    case reuse(path: String)

    enum CodingKeys: String, CodingKey { case path, size, sha256, reuse }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .file(let path, let size, let sha256):
            try container.encode(path, forKey: .path)
            try container.encode(size, forKey: .size)
            try container.encode(sha256, forKey: .sha256)
        case .reuse(let path):
            try container.encode(path, forKey: .path)
            try container.encode(true, forKey: .reuse)
        }
    }
}

/// A shared `.gzla` asset pack handed in when opening a build (Step 1): either fresh bytes or reused from the latest ready release.
public enum BuildAsset: Encodable, Equatable, Sendable {
    case file(name: String, size: UInt64, sha256: String)
    case reuse(name: String)

    enum CodingKeys: String, CodingKey { case name, size, sha256, reuse }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .file(let name, let size, let sha256):
            try container.encode(name, forKey: .name)
            try container.encode(size, forKey: .size)
            try container.encode(sha256, forKey: .sha256)
        case .reuse(let name):
            try container.encode(name, forKey: .name)
            try container.encode(true, forKey: .reuse)
        }
    }
}

/// One resolved asset slot returned by Step 1 (`POST H/builds`) in `resolved_assets` (Schema 4 & 5).
public struct ResolvedBuildAsset: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var kind: AssetKind
    public var mount: String
    public var download: Bool
    public var required: Bool
    public var generic: Bool
    public var title: String?
    public var titles: [String: String]?
    public var detect: [DetectRule]?
    public var file: String
    public var size: UInt64?
    public var sha256: String?
    public var reused: Bool

    public init(name: String, kind: AssetKind = .dir, mount: String = "",
                download: Bool = true, required: Bool = true, generic: Bool = false,
                title: String? = nil, titles: [String: String]? = nil,
                detect: [DetectRule]? = nil, file: String = "",
                size: UInt64? = nil, sha256: String? = nil, reused: Bool = false) {
        self.name = name
        self.kind = kind
        self.mount = mount
        self.download = download
        self.required = required
        self.generic = generic
        self.title = title
        self.titles = titles
        self.detect = detect
        self.file = file
        self.size = size
        self.sha256 = sha256
        self.reused = reused
    }

    enum CodingKeys: String, CodingKey {
        case name, kind, mount, download, required, generic, title, titles, detect, file, size, sha256, reused
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decodeIfPresent(AssetKind.self, forKey: .kind) ?? .dir
        mount = try container.decodeIfPresent(String.self, forKey: .mount) ?? ""
        download = try container.decodeIfPresent(Bool.self, forKey: .download) ?? true
        required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? true
        generic = try container.decodeIfPresent(Bool.self, forKey: .generic) ?? false
        title = try container.decodeIfPresent(String.self, forKey: .title)
        titles = try container.decodeIfPresent([String: String].self, forKey: .titles)
        detect = try container.decodeIfPresent([DetectRule].self, forKey: .detect)
        file = try container.decodeIfPresent(String.self, forKey: .file) ?? ""
        size = try container.decodeIfPresent(UInt64.self, forKey: .size)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        reused = try container.decodeIfPresent(Bool.self, forKey: .reused) ?? false
    }

    public var manifestAsset: ManifestAsset {
        ManifestAsset(name: name, mount: mount, kind: kind, download: download, required: required,
                      generic: generic, title: title, titles: titles, detect: detect,
                      size: download ? size : nil, sha256: download ? sha256 : nil)
    }
}

/// A patched package registered in Step 2 (`PUT H/builds/{n}/packages`).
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

/// What Step 1 (`POST H/builds`) answers: build number, assigned version/tag, per-build `upload_token`,
/// and resolved/missing `.gzla` asset packs when `[[assets]]` is declared.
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
    public var uploadToken: String
    public var missingArt: [Blob]
    public var resolvedAssets: [ResolvedBuildAsset]
    public var missingAssets: [Blob]
    public var expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case build, version, tag, status
        case partSize = "part_size"
        case uploadToken = "upload_token"
        case missingArt = "missing_art"
        case resolvedAssets = "resolved_assets"
        case missingAssets = "missing_assets"
        case expiresAt = "expires_at"
    }

    public init(build: Int, version: String, tag: String, status: String = "reserved", partSize: UInt64,
                uploadToken: String, missingArt: [Blob] = [], resolvedAssets: [ResolvedBuildAsset] = [],
                missingAssets: [Blob] = [], expiresAt: String? = nil) {
        self.build = build
        self.version = version
        self.tag = tag
        self.status = status
        self.partSize = partSize
        self.uploadToken = uploadToken
        self.missingArt = missingArt
        self.resolvedAssets = resolvedAssets
        self.missingAssets = missingAssets
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        build = try container.decode(Int.self, forKey: .build)
        version = try container.decode(String.self, forKey: .version)
        tag = try container.decode(String.self, forKey: .tag)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "reserved"
        partSize = try container.decode(UInt64.self, forKey: .partSize)
        uploadToken = try container.decode(String.self, forKey: .uploadToken)
        missingArt = try container.decodeIfPresent([Blob].self, forKey: .missingArt) ?? []
        resolvedAssets = try container.decodeIfPresent([ResolvedBuildAsset].self, forKey: .resolvedAssets) ?? []
        missingAssets = try container.decodeIfPresent([Blob].self, forKey: .missingAssets) ?? []
        expiresAt = try container.decodeIfPresent(String.self, forKey: .expiresAt)
    }
}

/// What Step 2 (`PUT H/builds/{build}/packages`) answers: combined list of missing art & package blobs.
public struct RegisteredPackages: Decodable, Equatable, Sendable {
    public var build: Int?
    public var status: String?
    public var partSize: UInt64
    public var missing: [OpenedBuild.Blob]

    enum CodingKeys: String, CodingKey {
        case build, status, missing
        case partSize = "part_size"
    }

    public init(build: Int? = nil, status: String? = "uploading", partSize: UInt64, missing: [OpenedBuild.Blob]) {
        self.build = build
        self.status = status
        self.partSize = partSize
        self.missing = missing
    }
}

/// What Step 4 (`POST H/builds/{build}/submit`) answers.
public struct SubmittedBuild: Decodable, Equatable, Sendable {
    public var build: Int?
    public var tag: String
    public var version: String?
    public var status: String
    public var statusURL: URL?
    public var shareURL: URL?

    enum CodingKeys: String, CodingKey {
        case build, tag, version, status
        case statusURL = "status_url"
        case shareURL = "share_url"
    }
}

/// What `POST H/stable` answers synchronously (`200 OK`).
public struct StableRelease: Decodable, Equatable, Sendable {
    public var stable: String
    public var previousStable: String?
    public var version: String?
    public var status: String

    enum CodingKeys: String, CodingKey {
        case stable, tag, version, status
        case previousStable = "previous_stable"
    }

    public init(stable: String, previousStable: String? = nil, version: String? = nil, status: String = "ready") {
        self.stable = stable
        self.previousStable = previousStable
        self.version = version
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        stable = try container.decodeIfPresent(String.self, forKey: .stable) ?? container.decode(String.self, forKey: .tag)
        previousStable = try container.decodeIfPresent(String.self, forKey: .previousStable)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "ready"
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
    /// The sha256 of each blob still missing, with `409 incomplete` (from structured `[{sha256,size,parts}]` or `[sha256]`).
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

    /// Whether trying the same request again later may work: no connection, a timeout, rate-limit or server trouble.
    public var isTransient: Bool { code == Self.offline.code || status >= 500 || status == 408 || status == 425 || status == 429 }

    static func parse(_ data: Data, status: Int) -> PublishAPIError? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let code = object["error"] as? String {
            return PublishAPIError(status: status, code: code, message: object["error_description"] as? String ?? code)
        }
        guard let body = object["error"] as? [String: Any], let code = body["code"] as? String else { return nil }
        let rawMissing = body["missing"] ?? object["missing"]
        let missing: [String]
        if let strings = rawMissing as? [String] {
            missing = strings
        } else if let objects = rawMissing as? [[String: Any]] {
            missing = objects.compactMap { $0["sha256"] as? String }
        } else {
            missing = []
        }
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
    public static let clientName = GizletHTTP.clientName

    public var site: GizletSite
    public var api: URL
    public var token: String?
    var session: URLSession

    public init(site: GizletSite = .default, token: String? = nil, session: URLSession = GizletHTTP.session) {
        self.init(api: site.storeAPI, site: site, token: token, session: session)
    }

    public init(api: URL, site: GizletSite = .default, token: String? = nil, session: URLSession = GizletHTTP.session) {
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

    /// A ticket gizlet.io signs for one of the account's handhelds, for the nonce it gave.
    public func lanTicket(device id: String, nonce: String, name: String?) async throws -> String {
        guard id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil else {
            throw PublishAPIError(status: 400, code: "bad_device", message: "\(id) is not a device id")
        }
        struct Body: Encodable { var nonce: String; var name: String? }
        struct Answer: Decodable { var ticket: String }
        let answer: Answer = try await send("POST", "/v1/me/devices/\(id)/lan-ticket", body: Body(nonce: nonce, name: name))
        return answer.ticket
    }

    /// Signs out one of the account's devices (`DELETE /api/v1/me/devices/{id}`); its session ends at once.
    public func removeDevice(id: String) async throws {
        guard id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil else {
            throw PublishAPIError(status: 400, code: "bad_device", message: "\(id) is not a device id")
        }
        let _: Empty = try await send("DELETE", "/v1/me/devices/\(id)")
    }

    // MARK: Publishing (hosted & GitHub-linked)

    public func inspect(_ gizletToml: String) async throws -> HostedInspect {
        try await send("POST", "/v1/hosted/inspect", body: ["gizlet_toml": gizletToml])
    }

    public func hostedGizlets() async throws -> [HostedGizlet] {
        struct Answer: Decodable { var gizlets: [HostedGizlet] }
        let answer: Answer = try await send("GET", "/v1/hosted")
        return answer.gizlets.map(rewrite)
    }

    /// Lists both hosted (`gizlet.io/*`) and manageable GitHub (`github.com/*`) gizlets via `GET /api/v1/me/gizlets`,
    /// falling back to `GET /api/v1/hosted` when unavailable.
    public func managedGizlets() async throws -> [HostedGizlet] {
        struct Answer: Decodable { var gizlets: [HostedGizlet] }
        do {
            let answer: Answer = try await send("GET", "/v1/me/gizlets")
            return answer.gizlets.filter(\.canManage).map(rewrite)
        } catch let error as PublishAPIError where error.status == 404 || error.code == "scope" {
            return try await hostedGizlets()
        }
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
        try await send("GET", "\(path(key))/manage")
    }

    /// Step 1: Reserve build #N and receive per-build `upload_token` (and resolved `.gzla` assets if declared).
    public func openBuild(_ key: StoreRepo, gizletToml: String, art: [BuildArt], assets: [BuildAsset] = []) async throws -> OpenedBuild {
        struct Body: Encodable { var gizlet_toml: String; var art: [BuildArt]; var assets: [BuildAsset]? }
        return try await send("POST", "\(path(key))/builds",
                              body: Body(gizlet_toml: gizletToml, art: art, assets: assets.isEmpty ? nil : assets))
    }

    /// Step 2: Register final zero-copy patched package SHA-256s using `upload_token`.
    public func registerPackages(_ key: StoreRepo, build: Int, packages: [BuildPackage], uploadToken: String) async throws -> RegisteredPackages {
        struct Body: Encodable { var packages: [BuildPackage] }
        return try await send("PUT", "\(path(key))/builds/\(build)/packages", body: Body(packages: packages), bearer: uploadToken)
    }

    /// Step 3: Upload part `part` (from 1) of a missing blob using `upload_token` (120 s timeout).
    public func uploadPart(_ key: StoreRepo, build: Int, sha256: String, part: Int, data: Data, uploadToken: String,
                           progress: (@Sendable (Int64) -> Void)? = nil) async throws -> PartUpload {
        var request = try request("PUT", "\(path(key))/builds/\(build)/blobs/\(sha256)/\(part)", bearer: uploadToken)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        request.timeoutInterval = 120
        let (_, status) = try await perform(request, upload: data, progress: progress)
        return status == 201 ? .whole : .stored
    }

    /// Step 4: Submit the build for read-only verification using `upload_token` (or user token).
    public func submit(_ key: StoreRepo, build: Int, uploadToken: String? = nil) async throws -> SubmittedBuild {
        try await send("POST", "\(path(key))/builds/\(build)/submit", bearer: uploadToken)
    }

    /// Step 5: Synchronously point the `stable` channel at any ready release (`200 OK`).
    public func setStable(_ key: StoreRepo, tag: String) async throws -> StableRelease {
        try await send("POST", "\(path(key))/stable", body: ["tag": tag])
    }

    public func bindGitHub(_ key: StoreRepo, repo: String) async throws -> HostedGitHub {
        try await send("PUT", "\(try hostedOnlyPath(key))/github", body: ["repo": repo])
    }

    public func unbindGitHub(_ key: StoreRepo) async throws {
        let _: Empty = try await send("DELETE", "\(try hostedOnlyPath(key))/github")
    }

    public func githubRepos(matching words: String = "") async throws -> GitHubRepoList {
        try await send("GET", "/v1/me/github/repos", query: [URLQueryItem(name: "q", value: words.trimmingCharacters(in: .whitespacesAndNewlines))])
    }

    public func delete(_ key: StoreRepo, confirm slug: String) async throws {
        let _: Empty = try await send("DELETE", try hostedOnlyPath(key), body: ["confirm": slug])
    }

    // MARK: Gizlet ID (short links)

    /// Checks whether `id` can be claimed for `repo` via `GET /api/v1/links/{id}`.
    public func checkLink(_ rawID: String, for repo: String) async throws -> GizletLinkAvailability {
        let id = GizletLinkValidation.normalize(rawID)
        guard !id.isEmpty, let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return .invalid("bad_link")
        }
        let req = try request("GET", "/v1/links/\(encoded)")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.gizletData(for: req)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .timedOut,
                                             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff, .secureConnectionFailed].contains(error.code) {
            throw PublishAPIError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) {
            struct Resolved: Decodable { var repo: String; var current: Bool? }
            let resolved = try JSONDecoder().decode(Resolved.self, from: data)
            if resolved.repo.lowercased() == repo.lowercased() {
                return .mine(current: resolved.current ?? true)
            }
            return .taken
        }
        if status == 404 {
            if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let err = obj["error"] as? [String: Any],
               let available = err["available"] as? Bool {
                return available ? .available : .taken
            }
            return .taken
        }
        if status == 400, let apiError = PublishAPIError.parse(data, status: status) {
            if apiError.code == "reserved" { return .reserved }
            return .invalid(apiError.message)
        }
        throw PublishAPIError.parse(data, status: status) ?? PublishAPIError(status: status, code: "http_\(status)", message: "gizlet.io answered \(status)")
    }

    /// Sets or updates a gizlet's Gizlet ID (`PUT /api/v1/me/gizlets/{repo}/link`).
    public func setLink(_ key: StoreRepo, id: String) async throws -> GizletLinkInfo {
        try await send("PUT", "/v1/me/gizlets/\(key.key)/link", body: ["id": GizletLinkValidation.normalize(id)])
    }

    /// Removes a gizlet's Gizlet ID (`DELETE /api/v1/me/gizlets/{repo}/link`).
    public func removeLink(_ key: StoreRepo) async throws {
        let _: Empty = try await send("DELETE", "/v1/me/gizlets/\(key.key)/link")
    }

    // MARK: Requests

    private func path(_ key: StoreRepo) -> String {
        "/v1/gizlets/\(key.key)"
    }

    private func hostedOnlyPath(_ key: StoreRepo) throws -> String {
        guard key.isHosted else { throw PublishAPIError(status: 400, code: "bad_repo", message: "\(key) is not a hosted gizlet") }
        return "/v1/gizlets/\(key.key)"
    }

    private func rewrite(_ gizlet: HostedGizlet) -> HostedGizlet {
        var copy = gizlet
        copy.iconURL = copy.iconURL.map(site.assetURL(for:))
        return copy
    }

    private struct Empty: Decodable {}

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], bearer: String? = nil) throws -> URLRequest {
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
        if let auth = bearer ?? token, !auth.isEmpty {
            request.setValue("Bearer \(auth)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func send<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], bearer: String? = nil) async throws -> T {
        try await decode(perform(try request(method, path, query: query, bearer: bearer)))
    }

    private func send<T: Decodable, Body: Encodable>(_ method: String, _ path: String, body: Body, bearer: String? = nil) async throws -> T {
        var request = try request(method, path, bearer: bearer)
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
                (data, response) = try await session.gizletUpload(for: request, from: upload, delegate: progress.map(UploadProgress.init))
            } else {
                (data, response) = try await session.gizletData(for: request)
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

// MARK: Virtual LAN (gizlet.io Gateways)

/// A Virtual LAN the account owns (`role` `admin`) or joined (`member`), from `GET /api/v1/me/gateways`.
/// gizlet.io calls a LAN a Gateway.
public struct LanGateway: Decodable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var ownerUserID: String
    public var ownerHandle: String?
    public var ownerName: String
    /// `admin` (the owner) or `member`.
    public var role: String
    /// Set for the owner only.
    public var joinCode: String?
    public var acceptApplies: Bool
    public var maxDevices: Int
    public var memberCount: Int
    /// People waiting for the owner's approval; 0 for members.
    public var pendingCount: Int
    /// Some computer sent a host heartbeat within the last 2 minutes.
    public var online: Bool

    public var isOwner: Bool { role == "admin" }

    enum CodingKeys: String, CodingKey {
        case id, name, role, online
        case ownerUserID = "owner_user_id"
        case ownerHandle = "owner_handle"
        case ownerName = "owner_name"
        case joinCode = "join_code"
        case acceptApplies = "accept_applies"
        case maxDevices = "max_devices"
        case memberCount = "member_count"
        case pendingCount = "pending_count"
    }

    public init(id: String, name: String, ownerUserID: String = "", ownerHandle: String? = nil, ownerName: String = "", role: String = "admin",
                joinCode: String? = nil, acceptApplies: Bool = true, maxDevices: Int = 8, memberCount: Int = 1, pendingCount: Int = 0, online: Bool = false) {
        self.id = id
        self.name = name
        self.ownerUserID = ownerUserID
        self.ownerHandle = ownerHandle
        self.ownerName = ownerName
        self.role = role
        self.joinCode = joinCode
        self.acceptApplies = acceptApplies
        self.maxDevices = maxDevices
        self.memberCount = memberCount
        self.pendingCount = pendingCount
        self.online = online
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        ownerUserID = try c.decodeIfPresent(String.self, forKey: .ownerUserID) ?? ""
        ownerHandle = try c.decodeIfPresent(String.self, forKey: .ownerHandle)
        ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "member"
        joinCode = try c.decodeIfPresent(String.self, forKey: .joinCode)
        acceptApplies = try c.decodeIfPresent(Bool.self, forKey: .acceptApplies) ?? false
        maxDevices = try c.decodeIfPresent(Int.self, forKey: .maxDevices) ?? 0
        memberCount = try c.decodeIfPresent(Int.self, forKey: .memberCount) ?? 0
        pendingCount = try c.decodeIfPresent(Int.self, forKey: .pendingCount) ?? 0
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
    }
}

/// Someone invited the account into their LAN.
public struct LanInvite: Decodable, Equatable, Sendable, Identifiable {
    public var gatewayID: String
    public var gatewayName: String
    public var ownerUserID: String
    public var ownerHandle: String?
    public var ownerName: String
    public var invitedByHandle: String?
    public var online: Bool

    public var id: String { gatewayID }

    enum CodingKeys: String, CodingKey {
        case online
        case gatewayID = "gateway_id"
        case gatewayName = "gateway_name"
        case ownerUserID = "owner_user_id"
        case ownerHandle = "owner_handle"
        case ownerName = "owner_name"
        case invitedByHandle = "invited_by_handle"
    }

    public init(gatewayID: String, gatewayName: String, ownerUserID: String = "", ownerHandle: String? = nil, ownerName: String = "", invitedByHandle: String? = nil, online: Bool = false) {
        self.gatewayID = gatewayID
        self.gatewayName = gatewayName
        self.ownerUserID = ownerUserID
        self.ownerHandle = ownerHandle
        self.ownerName = ownerName
        self.invitedByHandle = invitedByHandle
        self.online = online
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gatewayID = try c.decode(String.self, forKey: .gatewayID)
        gatewayName = try c.decodeIfPresent(String.self, forKey: .gatewayName) ?? gatewayID
        ownerUserID = try c.decodeIfPresent(String.self, forKey: .ownerUserID) ?? ""
        ownerHandle = try c.decodeIfPresent(String.self, forKey: .ownerHandle)
        ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName) ?? ""
        invitedByHandle = try c.decodeIfPresent(String.self, forKey: .invitedByHandle)
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
    }
}

/// The account asked to join someone's LAN and waits for the owner's approval.
public struct LanApplication: Decodable, Equatable, Sendable, Identifiable {
    public var gatewayID: String
    public var gatewayName: String
    public var ownerUserID: String
    public var ownerHandle: String?
    public var ownerName: String

    public var id: String { gatewayID }

    enum CodingKeys: String, CodingKey {
        case gatewayID = "gateway_id"
        case gatewayName = "gateway_name"
        case ownerUserID = "owner_user_id"
        case ownerHandle = "owner_handle"
        case ownerName = "owner_name"
    }

    public init(gatewayID: String, gatewayName: String, ownerUserID: String = "", ownerHandle: String? = nil, ownerName: String = "") {
        self.gatewayID = gatewayID
        self.gatewayName = gatewayName
        self.ownerUserID = ownerUserID
        self.ownerHandle = ownerHandle
        self.ownerName = ownerName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gatewayID = try c.decode(String.self, forKey: .gatewayID)
        gatewayName = try c.decodeIfPresent(String.self, forKey: .gatewayName) ?? gatewayID
        ownerUserID = try c.decodeIfPresent(String.self, forKey: .ownerUserID) ?? ""
        ownerHandle = try c.decodeIfPresent(String.self, forKey: .ownerHandle)
        ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName) ?? ""
    }
}

/// The account's LANs, the invites waiting for it and the requests it sent.
public struct LanGatewayList: Decodable, Equatable, Sendable {
    public var gateways: [LanGateway]
    public var invites: [LanInvite]
    public var applications: [LanApplication]

    enum CodingKeys: String, CodingKey { case gateways, invites, applications }

    public init(gateways: [LanGateway] = [], invites: [LanInvite] = [], applications: [LanApplication] = []) {
        self.gateways = gateways
        self.invites = invites
        self.applications = applications
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gateways = try c.decodeIfPresent([LanGateway].self, forKey: .gateways) ?? []
        invites = try c.decodeIfPresent([LanInvite].self, forKey: .invites) ?? []
        applications = try c.decodeIfPresent([LanApplication].self, forKey: .applications) ?? []
    }
}

/// One person in a LAN the account owns.
public struct LanMember: Decodable, Equatable, Sendable, Identifiable {
    public var userID: String
    public var handle: String?
    public var name: String
    /// `admin` (the owner) or `member`.
    public var role: String
    /// `pending_admin` (asked to join), `pending_user` (invited, not accepted yet), `active` or `kicked`.
    public var status: String

    public var id: String { userID }

    enum CodingKeys: String, CodingKey {
        case handle, name, role, status
        case userID = "user_id"
    }

    public init(userID: String, handle: String? = nil, name: String = "", role: String = "member", status: String = "active") {
        self.userID = userID
        self.handle = handle
        self.name = name
        self.role = role
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = try c.decode(String.self, forKey: .userID)
        handle = try c.decodeIfPresent(String.self, forKey: .handle)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "member"
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
    }
}

/// What asking to join with a join code did: joined right away (`active`) or waits for the owner (`pending_admin`).
public struct LanApplyResult: Decodable, Equatable, Sendable {
    public var gatewayID: String
    public var gatewayName: String
    public var status: String

    enum CodingKeys: String, CodingKey {
        case status
        case gatewayID = "gateway_id"
        case gatewayName = "gateway_name"
    }

    public init(gatewayID: String, gatewayName: String, status: String) {
        self.gatewayID = gatewayID
        self.gatewayName = gatewayName
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gatewayID = try c.decodeIfPresent(String.self, forKey: .gatewayID) ?? ""
        gatewayName = try c.decodeIfPresent(String.self, forKey: .gatewayName) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending_admin"
    }
}

/// A change to a LAN's settings (`PATCH /api/v1/gateways/{id}`); nil fields stay as they are.
public struct LanGatewayChange: Encodable, Equatable, Sendable {
    public var name: String?
    public var acceptApplies: Bool?
    public var maxDevices: Int?
    public var resetJoinCode: Bool?

    enum CodingKeys: String, CodingKey {
        case name
        case acceptApplies = "accept_applies"
        case maxDevices = "max_devices"
        case resetJoinCode = "reset_join_code"
    }

    public init(name: String? = nil, acceptApplies: Bool? = nil, maxDevices: Int? = nil, resetJoinCode: Bool? = nil) {
        self.name = name
        self.acceptApplies = acceptApplies
        self.maxDevices = maxDevices
        self.resetJoinCode = resetJoinCode
    }
}

/// The account's Virtual LANs, managed the same way the website's account page does.
extension PublishClient {
    public func lanGateways() async throws -> LanGatewayList {
        try await send("GET", "/v1/me/gateways")
    }

    public func createLanGateway(name: String) async throws -> LanGateway {
        try await send("POST", "/v1/gateways", body: ["name": name])
    }

    /// Asks to join someone's LAN with its join code.
    public func applyToLanGateway(joinCode: String) async throws -> LanApplyResult {
        try await send("POST", "/v1/gateways/apply", body: ["join_code": joinCode.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    public func updateLanGateway(_ id: String, _ change: LanGatewayChange) async throws -> LanGateway {
        try await send("PATCH", try lanPath(id), body: change)
    }

    public func deleteLanGateway(_ id: String) async throws {
        let _: Empty = try await send("DELETE", try lanPath(id))
    }

    public func lanGatewayMembers(_ id: String) async throws -> [LanMember] {
        struct Answer: Decodable { var members: [LanMember] }
        let answer: Answer = try await send("GET", "\(try lanPath(id))/members")
        return answer.members
    }

    public func inviteToLanGateway(_ id: String, handle: String) async throws {
        let bare = handle.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let _: Empty = try await send("POST", "\(try lanPath(id))/invite", body: ["handle": bare])
    }

    /// The owner approves someone who asked to join; the account accepts an invite to it with its own user id.
    public func approveLanMember(_ id: String, userID: String) async throws {
        let _: Empty = try await send("POST", "\(try lanPath(id))/members/\(try lanSegment(userID))/approve", body: [String: String]())
    }

    /// The owner removes a member, rejects a request or cancels an invite; with its own user id the
    /// account leaves, declines an invite or withdraws its request. With `status`, only while the
    /// membership still has it, which gizlet.io checks with the removal itself: otherwise it removes
    /// nobody and answers `status_changed`, so an invite accepted or a request approved meanwhile is
    /// not turned into removing a member.
    public func removeLanMember(_ id: String, userID: String, status: String? = nil) async throws {
        let query = status.map { [URLQueryItem(name: "status", value: $0)] } ?? []
        let _: Empty = try await send("DELETE", "\(try lanPath(id))/members/\(try lanSegment(userID))", query: query)
    }

    private func lanPath(_ id: String) throws -> String {
        "/v1/gateways/\(try lanSegment(id))"
    }

    private func lanSegment(_ id: String) throws -> String {
        guard id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil else {
            throw PublishAPIError(status: 400, code: "bad_id", message: "\(id) is not an id")
        }
        return id
    }
}
