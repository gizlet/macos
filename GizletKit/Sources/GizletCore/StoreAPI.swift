import Foundation

/// The Store's two update channels. A release whose version has a prerelease part
/// (`0.2.3-dev.44`) is on `dev`; one without is `stable`. Requests that name no
/// channel get `stable`. A value this version does not know reads as `stable`.
public enum StoreChannel: String, Codable, CaseIterable, Hashable, Sendable {
    case stable, dev

    public init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(StoreChannel.init(rawValue:)) ?? .stable
    }
}

/// The newest release on each channel, as a gizlet's page and the lists asked
/// with `channel=dev` describe them. `dev` is only there while a development
/// release is newer than every stable one; `stable` is nil until one is published.
public struct StoreChannels: Codable, Hashable, Sendable {
    public struct Release: Codable, Hashable, Sendable {
        public var version: String
        public var tag: String?

        public init(version: String, tag: String? = nil) {
            self.version = version
            self.tag = tag
        }
    }

    public var stable: Release?
    public var dev: Release?

    public init(stable: Release? = nil, dev: Release? = nil) {
        self.stable = stable
        self.dev = dev
    }

    /// The version each channel installs: `dev` is the highest release, the stable one when no development release is newer.
    public func version(on channel: StoreChannel) -> String? {
        switch channel {
        case .stable: stable?.version
        case .dev: (dev ?? stable)?.version
        }
    }
}

/// Supported runtime platforms for `kind = "app"` (games and apps) in Store Schema 3. Legacy apps with `platform == nil` default to `.native`.
public enum StoreGamePlatform: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case native, port, portmaster, nes, snes, gb, gba, pce, wswan, psp, dc, naomi, atomiswave
    public var id: String { rawValue }

    /// Whether this platform is shown in visible Store filter chips/pickers.
    /// `.portmaster` stays in the enum for decoding and badge display on legacy packages, but is retired from Store filters.
    public var isShownInStoreFilter: Bool { self != .portmaster }

    /// Visible platforms shown in Store filter bars/pickers (excludes retired `.portmaster`).
    public static let storeFilterCases: [StoreGamePlatform] = allCases.filter(\.isShownInStoreFilter)
}

/// Known Gizlet OS app permissions declared in `gizlet.toml` and `manifest.json`.
public enum StoreAppPermission: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case appsRead = "apps.read"
    case appsLaunch = "apps.launch"
    case statusRead = "status.read"
    case systemOpen = "system.open"
    case deviceControl = "device.control"
    case fsExternal = "fs.external"
    case savesManage = "saves.manage"
    case packagesManage = "packages.manage"
    case assetsScan = "assets.scan"
    case storeInstall = "store.install"

    public var id: String { rawValue }
}

func normalizeStoreIdentifiers(_ values: [String], lowercased: Bool) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in values {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        let key = trimmed.lowercased()
        if seen.insert(key).inserted {
            result.append(lowercased ? key : trimmed)
        }
    }
    return result
}

/// A gizlet as the Store lists it.
public struct StoreSummary: Codable, Identifiable, Hashable, Sendable {
    public var id: String { repo }
    public var repo: String
    public var appID: String
    public var name: String
    public var names: [String: String]?
    public var description: String?
    public var descriptions: [String: String]?
    public var kind: String?
    public var category: String?
    public var platform: String?
    public var tags: [String]?
    public var subcategories: [String]?
    public var permissions: [String]?
    public var color: String?
    public var iconURL: URL?
    public var coverURL: URL?
    public var version: String?
    public var tag: String?
    public var targets: [String]?
    public var tiers: [String]?
    public var downloads: Int?
    public var visibility: String?
    public var hero: Bool?
    public var requiresLocalAssets: Bool?
    public var shareURL: URL?
    /// Each channel's newest release; nil from a Store that does not know channels.
    public var channels: StoreChannels?

    public init(repo: String, appID: String, name: String, names: [String: String]? = nil,
                description: String? = nil, descriptions: [String: String]? = nil,
                kind: String? = nil, category: String? = nil, platform: String? = nil,
                tags: [String]? = nil, color: String? = nil, iconURL: URL? = nil, coverURL: URL? = nil,
                version: String? = nil, tag: String? = nil, targets: [String]? = nil, tiers: [String]? = nil,
                downloads: Int? = nil, visibility: String? = nil, hero: Bool? = nil, shareURL: URL? = nil,
                channels: StoreChannels? = nil, subcategories: [String]? = nil, permissions: [String]? = nil,
                requiresLocalAssets: Bool? = nil) {
        self.repo = repo
        self.appID = appID
        self.name = name
        self.names = names
        self.description = description
        self.descriptions = descriptions
        self.kind = kind
        self.category = category
        self.platform = platform
        self.tags = tags
        self.subcategories = subcategories
        self.permissions = permissions
        self.color = color
        self.iconURL = iconURL
        self.coverURL = coverURL
        self.version = version
        self.tag = tag
        self.targets = targets
        self.tiers = tiers
        self.downloads = downloads
        self.visibility = visibility
        self.hero = hero
        self.requiresLocalAssets = requiresLocalAssets
        self.shareURL = shareURL
        self.channels = channels
    }

    enum CodingKeys: String, CodingKey {
        case repo, name, names, description, descriptions, kind, category, platform, tags, subcategories, permissions, color, version, tag, targets, tiers, downloads, visibility, hero, channels
        case appID = "id"
        case iconURL = "icon_url"
        case coverURL = "cover_url"
        case shareURL = "share_url"
        case requiresLocalAssets = "requires_local_assets"
    }

    public func name(for language: String) -> String { localized(names ?? [:], language) ?? name }
    public func description(for language: String) -> String? { localized(descriptions ?? [:], language) ?? description }

    /// Whether this gizlet is a shared runtime package (hidden from normal Store browsing).
    public var isRuntime: Bool { kind == "runtime" }

    /// Whether this gizlet requires user-supplied local assets (e.g. ROMs or game files not
    /// distributed by the Store) and therefore belongs in My ROMs rather than Store discovery.
    public var isLocalAssetsOnly: Bool { requiresLocalAssets == true }

    /// Canonical subcategory IDs reported by the Store (from `subcategories` and/or `tags`), lowercased and deduplicated in order.
    public var effectiveSubcategories: [String] {
        normalizeStoreIdentifiers((subcategories ?? []) + (tags ?? []), lowercased: true)
    }

    /// Gizlet OS app permissions declared by this gizlet (e.g. `apps.read`, `assets.scan`, `store.install`), deduplicated in order.
    public var declaredPermissions: [String] {
        normalizeStoreIdentifiers(permissions ?? [], lowercased: false)
    }

    /// Whether this gizlet is a handheld-only Store installer (`subcategories = ["installer"]`).
    public var isInstaller: Bool {
        guard kind != "service" && !isRuntime else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "installer" || effectiveSubcategories.contains("installer")
    }

    /// Whether this gizlet is a custom home launcher (`subcategories = ["launcher"]`).
    public var isLauncher: Bool {
        guard kind != "service" && !isRuntime else { return false }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cat == "launcher" || effectiveSubcategories.contains("launcher")
    }

    /// Effective platform string for foreground apps (`kind = "app"`, both games and apps); legacy items with `nil` default to `"native"`.
    public var effectiveGamePlatform: String? {
        guard kind != "service" && !isRuntime else { return nil }
        let normalized = platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (normalized?.isEmpty == false) ? normalized : StoreGamePlatform.native.rawValue
    }

    public var gamePlatform: StoreGamePlatform? {
        effectiveGamePlatform.flatMap(StoreGamePlatform.init(rawValue:))
    }

    /// Whether the gizlet has development releases only, no stable one yet.
    public var isDevOnly: Bool { channels.map { $0.stable == nil && $0.dev != nil } ?? false }

    /// The channel a new install uses: `stable`, or `dev` for a gizlet that has only development releases.
    public var installChannel: StoreChannel { isDevOnly ? .dev : .stable }

    /// Whether this Mac has a package to run among the release's targets.
    public func runs(on platform: Platform) -> Bool {
        let tiers = tiers ?? ["lite"]
        return (targets ?? []).contains { target in tiers.contains { platform.runs(target: target, tier: $0) } }
    }
}

/// One asset slot referenced by a Schema 4 or Schema 5 `StorePackage`.
public struct StoreAsset: Codable, Hashable, Sendable {
    public var name: String
    public var mount: String
    public var kind: AssetKind
    public var download: Bool
    public var required: Bool
    public var generic: Bool
    public var title: String?
    public var titles: [String: String]?
    public var detect: [DetectRule]?
    public var file: String?
    public var size: UInt64?
    public var sha256: String?
    public var url: URL?

    public init(name: String, mount: String = "", kind: AssetKind = .dir, download: Bool = true, required: Bool = true,
                generic: Bool = false, title: String? = nil, titles: [String: String]? = nil, detect: [DetectRule]? = nil,
                file: String? = nil, size: UInt64? = nil, sha256: String? = nil, url: URL? = nil) {
        self.name = name
        self.mount = mount
        self.kind = kind
        self.download = download
        self.required = required
        self.generic = generic
        self.title = title
        self.titles = titles?.isEmpty == true ? nil : titles
        self.detect = detect?.isEmpty == true ? nil : detect
        self.file = file
        self.size = size
        self.sha256 = sha256
        self.url = url
    }

    enum CodingKeys: String, CodingKey {
        case name, mount, kind, download, required, generic, title, titles, detect, file, size, sha256, url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        mount = try container.decodeIfPresent(String.self, forKey: .mount) ?? ""
        kind = try container.decodeIfPresent(AssetKind.self, forKey: .kind) ?? .dir
        download = try container.decodeIfPresent(Bool.self, forKey: .download) ?? true
        required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? true
        generic = try container.decodeIfPresent(Bool.self, forKey: .generic) ?? false
        title = try container.decodeIfPresent(String.self, forKey: .title)
        let decodedTitles = try container.decodeIfPresent([String: String].self, forKey: .titles)
        titles = decodedTitles?.isEmpty == true ? nil : decodedTitles
        let decodedDetect = try container.decodeIfPresent([DetectRule].self, forKey: .detect)
        detect = decodedDetect?.isEmpty == true ? nil : decodedDetect
        file = try container.decodeIfPresent(String.self, forKey: .file)
        size = try container.decodeIfPresent(UInt64.self, forKey: .size)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        url = try container.decodeIfPresent(URL.self, forKey: .url)
    }

    public func displayTitle(for language: String) -> String {
        if let local = localized(titles ?? [:], language), !local.isEmpty { return local }
        if let title, !title.isEmpty { return title }
        return name
    }

    public var manifestAsset: ManifestAsset {
        ManifestAsset(name: name, mount: mount, kind: kind, download: download, required: required,
                      generic: generic, title: title, titles: titles, detect: detect,
                      size: download ? size : nil, sha256: download ? sha256 : nil)
    }
}

public struct StorePackage: Codable, Hashable, Sendable {
    public var file: String
    public var target: String
    public var tier: String
    public var size: UInt64?
    public var sha256: String?
    public var url: URL?
    public var rootfs: String?
    public var runner: String?
    public var runtimes: [String]?
    public var args: [String]?
    public var payload: String?
    public var mountNames: [String]?
    public var assets: [StoreAsset]?

    enum CodingKeys: String, CodingKey {
        case file, target, tier, size, sha256, url, rootfs, runner, runtimes, args, payload, assets
        case mountNames = "mount_names"
    }

    public init(file: String, target: String, tier: String, size: UInt64? = nil, sha256: String? = nil, url: URL? = nil,
                rootfs: String? = nil, runner: String? = nil, runtimes: [String]? = nil, args: [String]? = nil,
                payload: String? = nil, mountNames: [String]? = nil, assets: [StoreAsset]? = nil) {
        self.file = file
        self.target = target
        self.tier = tier
        self.size = size
        self.sha256 = sha256
        self.url = url
        self.rootfs = rootfs
        self.runner = runner
        self.runtimes = runtimes
        self.args = args
        self.payload = payload
        self.mountNames = mountNames
        self.assets = assets
    }

    public var splitAssets: [StoreAsset] { assets ?? [] }
    public var hostedAssets: [StoreAsset] { splitAssets.filter(\.download) }
    public var requiredHostedAssets: [StoreAsset] { splitAssets.filter { $0.download && $0.required } }
    public var optionalHostedAssets: [StoreAsset] { splitAssets.filter { $0.download && !$0.required } }
    public var requiresLocalAssets: Bool { splitAssets.contains { !$0.download && $0.required } }

    /// Total download size of code package plus all required hosted `.gzla` asset packs.
    public var totalSize: UInt64? {
        guard let size else { return nil }
        return requiredHostedAssets.reduce(size) { $0 + ($1.size ?? 0) }
    }
}

public struct StoreControl: Codable, Hashable, Sendable {
    public var button: String
    public var action: String
    public var actions: [String: String]?

    public func action(for language: String) -> String { localized(actions ?? [:], language) ?? action }
}

/// A curated MP4 gameplay preview clip attached to a gizlet's Store detail page.
public struct StoreVideo: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var url: URL
    public var filename: String?
    public var sha256: String?
    public var contentType: String?
    public var size: UInt64?
    public var title: String?
    public var tag: String?
    public var source: String?
    public var durationMS: Int?
    public var width: Int?
    public var height: Int?
    public var sortOrder: Int?

    public init(id: String, url: URL, filename: String? = nil, sha256: String? = nil,
                contentType: String? = "video/mp4", size: UInt64? = nil, title: String? = nil,
                tag: String? = nil, source: String? = nil, durationMS: Int? = nil,
                width: Int? = nil, height: Int? = nil, sortOrder: Int? = nil) {
        self.id = id
        self.url = url
        self.filename = filename
        self.sha256 = sha256
        self.contentType = contentType
        self.size = size
        self.title = title
        self.tag = tag
        self.source = source
        self.durationMS = durationMS
        self.width = width
        self.height = height
        self.sortOrder = sortOrder
    }

    enum CodingKeys: String, CodingKey {
        case id, url, filename, sha256, size, title, tag, source, width, height
        case contentType = "content_type"
        case durationMS = "duration_ms"
        case sortOrder = "sort_order"
    }

    /// Official store previews are standardized on MP4 (H.264).
    public var isMP4: Bool {
        if let contentType, !contentType.isEmpty {
            return contentType.lowercased() == "video/mp4"
        }
        return url.pathExtension.lowercased() == "mp4"
    }
}

/// A gizlet's page.
public struct StoreDetail: Codable, Hashable, Sendable {
    public var summary: StoreSummary
    public var owner: String?
    public var screenshots: [URL]
    public var videoURL: URL?
    public var videos: [StoreVideo]
    public var controls: [StoreControl]
    public var packages: [StorePackage]
    public var aboutURLs: [String: URL]
    public var githubURL: URL?
    public var license: String?

    enum CodingKeys: String, CodingKey {
        case owner, screenshots, videos, controls, packages, license
        case videoURL = "video_url"
        case aboutURLs = "about_urls"
        case githubURL = "github_url"
    }

    public init(from decoder: Decoder) throws {
        summary = try StoreSummary(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        owner = try container.decodeIfPresent(String.self, forKey: .owner)
        screenshots = try container.decodeIfPresent([URL].self, forKey: .screenshots) ?? []
        videoURL = try container.decodeIfPresent(URL.self, forKey: .videoURL)
        videos = try container.decodeIfPresent([StoreVideo].self, forKey: .videos) ?? []
        controls = try container.decodeIfPresent([StoreControl].self, forKey: .controls) ?? []
        packages = try container.decodeIfPresent([StorePackage].self, forKey: .packages) ?? []
        aboutURLs = try container.decodeIfPresent([String: URL].self, forKey: .aboutURLs) ?? [:]
        githubURL = try container.decodeIfPresent(URL.self, forKey: .githubURL)
        license = try container.decodeIfPresent(String.self, forKey: .license)
    }

    /// Valid MP4 preview clips in display order, falling back to `video_url` if `videos` is omitted.
    public var mp4Videos: [StoreVideo] {
        let filtered = videos.filter(\.isMP4)
        if !filtered.isEmpty { return filtered }
        if let videoURL, videoURL.pathExtension.lowercased() == "mp4" {
            return [StoreVideo(id: "primary", url: videoURL)]
        }
        return []
    }

    public func encode(to encoder: Encoder) throws {
        try summary.encode(to: encoder)
    }

    /// The package this Mac would install, in the order of its targets.
    public func package(for platform: Platform) -> StorePackage? {
        for target in platform.targets {
            if let package = packages.first(where: { $0.target == target && $0.tier == platform.tier }) ?? packages.first(where: { $0.target == target && $0.tier == "lite" }) {
                return package
            }
        }
        return nil
    }
}

public struct StoreSection: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var titles: [String: String]?
    public var gizlets: [StoreSummary]

    public init(id: String, title: String, titles: [String: String]? = nil, gizlets: [StoreSummary]) {
        self.id = id
        self.title = title
        self.titles = titles
        self.gizlets = gizlets
    }

    public func title(for language: String) -> String { localized(titles ?? [:], language) ?? title }
}

public struct StoreFeatured: Codable, Hashable, Sendable {
    public var hero: [StoreSummary]
    public var sections: [StoreSection]

    public init(hero: [StoreSummary] = [], sections: [StoreSection] = []) {
        self.hero = hero
        self.sections = sections
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hero = try container.decodeIfPresent([StoreSummary].self, forKey: .hero) ?? []
        sections = try container.decodeIfPresent([StoreSection].self, forKey: .sections) ?? []
    }
}

/// A shared runtime dependency returned alongside a Store offer or update status.
public struct StoreRuntimePackage: Codable, Hashable, Sendable {
    public var repo: String
    public var repositoryID: UInt64?
    public var id: String
    public var version: String
    public var tag: String?
    public var url: URL?
    public var sha256: String?
    public var size: UInt64?
    public var channel: StoreChannel?

    enum CodingKeys: String, CodingKey {
        case repo, id, version, tag, url, sha256, size, channel
        case repositoryID = "repository_id"
    }

    public init(repo: String, repositoryID: UInt64? = nil, id: String, version: String, tag: String? = nil,
                url: URL? = nil, sha256: String? = nil, size: UInt64? = nil, channel: StoreChannel? = nil) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.id = id
        self.version = version
        self.tag = tag
        self.url = url
        self.sha256 = sha256
        self.size = size
        self.channel = channel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        repositoryID = try container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        id = try container.decode(String.self, forKey: .id)
        version = try container.decode(String.self, forKey: .version)
        tag = try container.decodeIfPresent(String.self, forKey: .tag)
        url = try container.decodeIfPresent(URL.self, forKey: .url)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        size = try container.decodeIfPresent(UInt64.self, forKey: .size)
        channel = try container.decodeIfPresent(StoreChannel.self, forKey: .channel)
    }
}

/// What `install` answers: the package to download, with GitHub's repository id.
public struct StoreOffer: Codable, Hashable, Sendable {
    public var repo: String
    public var repositoryID: UInt64?
    public var appID: String
    public var name: String
    public var kind: String
    public var version: String
    public var tag: String
    public var package: StorePackage
    public var runtimes: [StoreRuntimePackage]

    enum CodingKeys: String, CodingKey {
        case repo, name, kind, version, tag, package, runtimes
        case repositoryID = "repository_id"
        case appID = "id"
    }

    public init(repo: String, repositoryID: UInt64? = nil, appID: String, name: String, kind: String, version: String,
                tag: String, package: StorePackage, runtimes: [StoreRuntimePackage] = []) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.appID = appID
        self.name = name
        self.kind = kind
        self.version = version
        self.tag = tag
        self.package = package
        self.runtimes = runtimes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        repositoryID = try container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        appID = try container.decode(String.self, forKey: .appID)
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decode(String.self, forKey: .kind)
        version = try container.decode(String.self, forKey: .version)
        tag = try container.decode(String.self, forKey: .tag)
        package = try container.decode(StorePackage.self, forKey: .package)
        runtimes = try container.decodeIfPresent([StoreRuntimePackage].self, forKey: .runtimes) ?? []
    }
}

/// One release of a gizlet (`/v1/gizlets/{repo}/releases/{tag}`): its packages for every target.
public struct StoreRelease: Codable, Hashable, Sendable {
    public var repo: String
    public var tag: String
    public var version: String
    /// `ready` once its checks passed.
    public var status: String
    public var packages: [StorePackage]

    public init(repo: String, tag: String, version: String, status: String, packages: [StorePackage]) {
        self.repo = repo
        self.tag = tag
        self.version = version
        self.status = status
        self.packages = packages
    }
}

/// What `/v1/updates` says about one installed app.
public struct StoreUpdateStatus: Codable, Hashable, Sendable {
    public var repo: String
    public var repositoryID: UInt64?
    public var appID: String
    public var installed: String
    public var status: String
    public var version: String?
    public var tag: String?
    public var kind: String?
    public var package: StorePackage?
    /// The channel the answer is for, echoed from the request.
    public var channel: StoreChannel?
    /// Set when the update is older than what is installed: a development release
    /// replaced by the stable one after switching back to `stable`.
    public var downgrade: Bool?
    public var platform: String?
    public var requiresLocalAssets: Bool?
    public var runtimes: [StoreRuntimePackage]

    enum CodingKeys: String, CodingKey {
        case repo, installed, status, version, tag, kind, package, channel, downgrade, platform, runtimes
        case repositoryID = "repository_id"
        case appID = "id"
        case requiresLocalAssets = "requires_local_assets"
    }

    public init(repo: String, repositoryID: UInt64? = nil, appID: String, installed: String, status: String,
                version: String? = nil, tag: String? = nil, kind: String? = nil, package: StorePackage? = nil,
                channel: StoreChannel? = nil, downgrade: Bool? = nil, platform: String? = nil,
                runtimes: [StoreRuntimePackage] = [], requiresLocalAssets: Bool? = nil) {
        self.repo = repo
        self.repositoryID = repositoryID
        self.appID = appID
        self.installed = installed
        self.status = status
        self.version = version
        self.tag = tag
        self.kind = kind
        self.package = package
        self.channel = channel
        self.downgrade = downgrade
        self.platform = platform
        self.requiresLocalAssets = requiresLocalAssets
        self.runtimes = runtimes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        repositoryID = try container.decodeIfPresent(UInt64.self, forKey: .repositoryID)
        appID = try container.decode(String.self, forKey: .appID)
        installed = try container.decode(String.self, forKey: .installed)
        status = try container.decode(String.self, forKey: .status)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        tag = try container.decodeIfPresent(String.self, forKey: .tag)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        package = try container.decodeIfPresent(StorePackage.self, forKey: .package)
        channel = try container.decodeIfPresent(StoreChannel.self, forKey: .channel)
        downgrade = try container.decodeIfPresent(Bool.self, forKey: .downgrade)
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        requiresLocalAssets = try container.decodeIfPresent(Bool.self, forKey: .requiresLocalAssets)
        runtimes = try container.decodeIfPresent([StoreRuntimePackage].self, forKey: .runtimes) ?? []
    }

    public var hasUpdate: Bool { status == "update" && package != nil }

    /// Whether installing the update goes back to an older version.
    public var isDowngrade: Bool {
        downgrade == true || version.map { GizletVersion.compare($0, installed) < 0 } == true
    }
}

public struct StoreAPIError: Error, LocalizedError, Equatable {
    public var status: Int
    public var code: String
    public var message: String

    public var errorDescription: String? { message }
    public static let offline = StoreAPIError(status: 0, code: "offline", message: "The Gizlet Store cannot be reached; check the connection")
}

/// The Gizlet Store's public API at `<site>/api/v1`.
public struct StoreClient: Sendable {
    public static let defaultAPI = URL(string: "https://gizlet.io/api")!
    public var site: GizletSite
    public var api: URL
    public var platform: Platform
    var session: URLSession

    public init(site: GizletSite = .default, platform: Platform = .current, session: URLSession = GizletHTTP.session) {
        self.site = site
        self.api = site.storeAPI
        self.platform = platform
        self.session = session
    }

    public init(api: URL, site: GizletSite = .default, platform: Platform = .current, session: URLSession = GizletHTTP.session) {
        self.site = site
        self.api = api
        self.platform = platform
        self.session = session
    }

    /// The whole catalog of apps and games, not only what this Mac runs: the
    /// launcher marks each with whether it has a Mac package, so gizlets made
    /// for handhelds still show (and show up the moment a Mac package lands).
    /// `channel=dev` lists gizlets with only development releases too, and gives
    /// every card its `channels`; `hosted=1` lists hosted gizlets
    /// (`gizlet.io/<owner>/<slug>`), which this Launcher installs.
    private var catalogQuery: [URLQueryItem] {
        [URLQueryItem(name: "kind", value: "app")] + listingQuery
    }

    private var listingQuery: [URLQueryItem] {
        [URLQueryItem(name: "channel", value: StoreChannel.dev.rawValue),
         URLQueryItem(name: "hosted", value: "1"), URLQueryItem(name: "split", value: "2")]
    }

    /// Fetches DB-configured platforms (`GET /v1/platforms`) with conditional `If-None-Match`.
    public func platforms(ifNoneMatch: String? = nil) async throws -> StorePlatformFetchResult {
        struct WirePlatforms: Decodable { var platforms: [StorePlatform] }
        var request = URLRequest(url: api.appendingPathComponent("/v1/platforms"))
        guard let url = request.url, site.allows(url) else {
            throw StoreAPIError(status: 0, code: "bad_url", message: "The Gizlet Store URL is not allowed")
        }
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag = ifNoneMatch?.trimmingCharacters(in: .whitespacesAndNewlines), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.gizletData(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .timedOut, .dnsLookupFailed].contains(error.code) {
            throw StoreAPIError.offline
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 304 { return .notModified }
        if status == 404 || status == 405 { return .unsupported }
        guard (200..<300).contains(status) else {
            if let failure = try? JSONDecoder().decode(APIFailure.self, from: data) {
                throw StoreAPIError(status: status, code: failure.error.code, message: failure.error.message)
            }
            throw StoreAPIError(status: status, code: "http_\(status)", message: "The Gizlet Store answered \(status)")
        }
        let decoded: WirePlatforms
        do {
            decoded = try JSONDecoder().decode(WirePlatforms.self, from: data)
        } catch {
            throw StoreAPIError(status: status, code: "bad_answer", message: "The Gizlet Store sent an answer this version cannot read")
        }
        guard !decoded.platforms.isEmpty else { return .unsupported }
        let etag = http?.value(forHTTPHeaderField: "ETag")
        return .updated(StorePlatformCatalog(platforms: decoded.platforms, etag: etag))
    }

    public func featured() async throws -> StoreFeatured {
        var loaded: StoreFeatured = rewrite(try await get("/v1/featured", catalogQuery))
        loaded.hero = loaded.hero.filter { !$0.isRuntime && !$0.isLocalAssetsOnly }
        loaded.sections = loaded.sections.compactMap { section in
            var copy = section
            copy.gizlets = copy.gizlets.filter { !$0.isRuntime && !$0.isLocalAssetsOnly }
            return copy.gizlets.isEmpty ? nil : copy
        }
        return loaded
    }

    /// Listed gizlets, optionally filtered by category (`game` or `app`), game platform, mark (`scanned`), `hero`, and search words.
    /// Leave sorting to the Store (`default`) unless a caller requests a different order.
    public func browse(category: String? = nil, platform: String? = nil, mark: String? = nil, hero: Bool? = nil, words: String? = nil, sort: String? = nil, limit: Int = 48) async throws -> [StoreSummary] {
        struct Page: Decodable { var gizlets: [StoreSummary] }
        var query = catalogQuery + [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 100)))]
        if let sort { query.append(URLQueryItem(name: "sort", value: sort)) }
        if let category { query.append(URLQueryItem(name: "category", value: category)) }
        if let platform { query.append(URLQueryItem(name: "platform", value: platform)) }
        if let mark { query.append(URLQueryItem(name: "mark", value: mark)) }
        if let hero { query.append(URLQueryItem(name: "hero", value: hero ? "1" : "0")) }
        if let words = words?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
            query.append(URLQueryItem(name: "q", value: words))
        }
        let page: Page = try await get("/v1/gizlets", query)
        return page.gizlets.filter { !$0.isLocalAssetsOnly }.map(rewrite)
    }

    /// All marked slides in Store order, including services. A failed page leaves
    /// earlier slides available, and an empty result lets Discover use its fallback.
    public func discoverHeroes() async throws -> [StoreSummary] {
        struct Page: Decodable {
            var gizlets: [StoreSummary]
            var nextCursor: String?
            enum CodingKeys: String, CodingKey { case gizlets, nextCursor = "next_cursor" }
        }
        let base = listingQuery + [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "hero", value: "1")]
        var query = base
        var visited = Set<String>()
        var slides: [StoreSummary] = []
        while true {
            try Task.checkCancellation()
            let page: Page
            do {
                page = try await get("/v1/gizlets", query)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                break
            }
            // Older sites may ignore the hero filter and return the whole catalog.
            slides += page.gizlets.filter { $0.hero == true && !$0.isRuntime && !$0.isInstaller && !$0.isLocalAssetsOnly }.map(rewrite)
            guard let next = page.nextCursor, !next.isEmpty, visited.insert(next).inserted else { break }
            query = base + [URLQueryItem(name: "cursor", value: next)]
        }
        try Task.checkCancellation()
        return slides
    }

    public func search(_ words: String) async throws -> [StoreSummary] {
        try await browse(words: words)
    }

    public func detail(_ repo: String) async throws -> StoreDetail {
        rewrite(try await get("/v1/gizlets/\(try repoPath(repo))", []))
    }

    /// The package to install from `channel`, asking for each target this Mac runs in turn.
    public func offer(_ repo: String, channel: StoreChannel = .stable) async throws -> StoreOffer {
        var lastError: Error = StoreAPIError(status: 404, code: "no_compatible_package", message: "No package for this Mac")
        for target in platform.targets {
            do {
                let offer: StoreOffer = try await get("/v1/gizlets/\(try repoPath(repo))/install", [
                    URLQueryItem(name: "target", value: target), URLQueryItem(name: "tier", value: platform.tier),
                    URLQueryItem(name: "channel", value: channel.rawValue), URLQueryItem(name: "split", value: "2"),
                ])
                return rewrite(offer)
            } catch let error as StoreAPIError where error.code == "no_compatible_package" {
                lastError = error
            }
        }
        throw lastError
    }

    /// One release of a gizlet by its tag, such as a hosted gizlet's spare development build.
    public func release(_ repo: String, tag: String) async throws -> StoreRelease {
        guard !tag.isEmpty, tag.count <= 64, !tag.contains("/"), tag != ".", tag != ".." else {
            throw StoreAPIError(status: 400, code: "bad_tag", message: "\(tag) is not a release tag")
        }
        var release: StoreRelease = try await get("/v1/gizlets/\(try repoPath(repo))/releases/\(tag)", [])
        release.packages = release.packages.map(rewrite)
        return release
    }

    public struct InstalledItem: Encodable, Sendable {
        public var repo: String
        public var repositoryID: UInt64?
        public var id: String
        public var version: String
        /// The channel to look for updates on; without one the Store answers from `stable`.
        public var channel: StoreChannel?

        public init(repo: String, repositoryID: UInt64?, id: String, version: String, channel: StoreChannel? = nil) {
            self.repo = repo
            self.repositoryID = repositoryID
            self.id = id
            self.version = version
            self.channel = channel
        }

        enum CodingKeys: String, CodingKey {
            case repo, id, version, channel
            case repositoryID = "repository_id"
        }
    }

    public func updates(_ installed: [InstalledItem]) async throws -> [StoreUpdateStatus] {
        struct Body: Encodable { var target: String; var tier: String; var split: Int; var installed: [InstalledItem] }
        struct Answer: Decodable { var gizlets: [StoreUpdateStatus] }
        guard !installed.isEmpty else { return [] }
        var statuses: [StoreUpdateStatus] = []
        var ask = installed
        // This Mac's own target first; an app with no package for it is asked
        // again for the next target it runs. The API takes 200 apps a request.
        for target in platform.targets where !ask.isEmpty {
            var answered: [StoreUpdateStatus] = []
            for start in stride(from: 0, to: ask.count, by: 200) {
                var request = URLRequest(url: api.appendingPathComponent("/v1/updates"))
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let batch = Array(ask[start..<min(start + 200, ask.count)])
                request.httpBody = try JSONEncoder().encode(Body(target: target, tier: platform.tier, split: 2, installed: batch))
                let answer: Answer = try await send(request)
                // Each answer names the channel it was asked for, even from a Store that does not echo it,
                // so an update is never installed for a channel the app has left since.
                answered += answer.gizlets.map { status in
                    var status = status
                    if status.channel == nil { status.channel = batch.first { $0.id == status.appID }?.channel }
                    return status
                }
            }
            statuses.removeAll { status in answered.contains { $0.appID == status.appID } }
            statuses += answered.map(rewrite)
            ask.removeAll { item in !answered.contains { $0.status == "no_package" && $0.appID == item.id } }
        }
        return statuses
    }

    private func rewrite(_ summary: StoreSummary) -> StoreSummary {
        var copy = summary
        copy.iconURL = copy.iconURL.map(site.assetURL(for:))
        copy.coverURL = copy.coverURL.map(site.assetURL(for:))
        return copy
    }

    private func rewrite(_ package: StorePackage) -> StorePackage {
        var copy = package
        copy.url = copy.url.map(site.assetURL(for:))
        copy.assets = copy.assets?.map { asset in
            var copy = asset
            copy.url = copy.url.map(site.assetURL(for:))
            return copy
        }
        return copy
    }

    private func rewrite(_ featured: StoreFeatured) -> StoreFeatured {
        var copy = featured
        copy.hero = copy.hero.map(rewrite)
        copy.sections = copy.sections.map { section in
            var copy = section
            copy.gizlets = copy.gizlets.map(rewrite)
            return copy
        }
        return copy
    }

    private func rewrite(_ detail: StoreDetail) -> StoreDetail {
        var copy = detail
        copy.summary = rewrite(copy.summary)
        copy.screenshots = copy.screenshots.map(site.assetURL(for:))
        copy.videoURL = copy.videoURL.map(site.assetURL(for:))
        copy.videos = copy.videos.map { video in
            var copy = video
            copy.url = site.assetURL(for: copy.url)
            return copy
        }
        copy.packages = copy.packages.map(rewrite)
        copy.aboutURLs = copy.aboutURLs.mapValues(site.assetURL(for:))
        return copy
    }

    private func rewrite(_ runtime: StoreRuntimePackage) -> StoreRuntimePackage {
        var copy = runtime
        copy.url = copy.url.map(site.assetURL(for:))
        return copy
    }

    private func rewrite(_ offer: StoreOffer) -> StoreOffer {
        var copy = offer
        copy.package = rewrite(copy.package)
        copy.runtimes = copy.runtimes.map(rewrite)
        return copy
    }

    private func rewrite(_ status: StoreUpdateStatus) -> StoreUpdateStatus {
        var copy = status
        copy.package = copy.package.map(rewrite)
        copy.runtimes = copy.runtimes.map(rewrite)
        return copy
    }

    /// The key as the API's path takes it, `github.com/<owner>/<repo>` or `gizlet.io/<owner>/<slug>`, unchanged.
    private func repoPath(_ repo: String) throws -> String {
        guard let key = StoreRepo(repo) else {
            throw StoreAPIError(status: 400, code: "bad_repo", message: "\(repo) is not a GitHub repository or a hosted gizlet")
        }
        return key.key
    }

    private func get<T: Decodable>(_ path: String, _ query: [URLQueryItem]) async throws -> T {
        var components = URLComponents(url: api.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        // URLComponents leaves '+' literal, but form-style query parsers read it as a space.
        if query.contains(where: { $0.name == "cursor" }) {
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return try await send(URLRequest(url: components.url!))
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        guard let url = request.url, site.allows(url) else {
            throw StoreAPIError(status: 0, code: "bad_url", message: "The Gizlet Store URL is not allowed")
        }
        var request = request
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.gizletData(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .timedOut, .dnsLookupFailed].contains(error.code) {
            throw StoreAPIError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if let failure = try? JSONDecoder().decode(APIFailure.self, from: data) {
                throw StoreAPIError(status: status, code: failure.error.code, message: failure.error.message)
            }
            throw StoreAPIError(status: status, code: "http_\(status)", message: "The Gizlet Store answered \(status)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw StoreAPIError(status: status, code: "bad_answer", message: "The Gizlet Store sent an answer this version cannot read")
        }
    }
}

private struct APIFailure: Decodable {
    struct Body: Decodable {
        var code: String
        var message: String
    }

    var error: Body
}
