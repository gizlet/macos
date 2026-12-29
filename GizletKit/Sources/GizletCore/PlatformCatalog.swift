import Foundation

/// One configured runtime platform from `GET /api/v1/platforms`.
public struct StorePlatform: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var names: [String: String]?
    public var color: String?
    public var aliases: [String]?
    public var folderHints: [String]?
    public var sortOrder: Int
    public var enabled: Bool
    public var system: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, names, color, aliases, enabled, system
        case folderHints = "folder_hints"
        case sortOrder = "sort_order"
    }

    public init(id: String, name: String, names: [String: String]? = nil, color: String? = nil,
                aliases: [String]? = nil, folderHints: [String]? = nil, sortOrder: Int = 100,
                enabled: Bool = true, system: Bool? = nil) {
        self.id = id
        self.name = name
        self.names = names
        self.color = color
        self.aliases = aliases
        self.folderHints = folderHints
        self.sortOrder = sortOrder
        self.enabled = enabled
        self.system = system
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        names = try container.decodeIfPresent([String: String].self, forKey: .names)
        color = try container.decodeIfPresent(String.self, forKey: .color)
        aliases = try container.decodeIfPresent([String].self, forKey: .aliases)
        folderHints = try container.decodeIfPresent([String].self, forKey: .folderHints)
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 100
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        system = try container.decodeIfPresent(Bool.self, forKey: .system)
    }

    /// Localized display name for `language`, falling back to `name`.
    public func displayName(for language: String) -> String {
        if let local = localized(names ?? [:], language)?.trimmingCharacters(in: .whitespacesAndNewlines), !local.isEmpty {
            return local
        }
        return name
    }
}

/// Outcome of syncing `GET /api/v1/platforms` with conditional `ETag`.
public enum StorePlatformFetchResult: Equatable, Sendable {
    case updated(StorePlatformCatalog)
    case notModified
    case unsupported
}

/// Database-backed runtime platform catalog, cached at `device/store/platforms.json`
/// with a compiled-in 36-platform fallback matching `0036_platforms.sql`.
public struct StorePlatformCatalog: Codable, Hashable, Sendable {
    public static let currentSchema = 1

    public var schema: Int
    public var etag: String?
    public var platforms: [StorePlatform]

    public init(platforms: [StorePlatform], etag: String? = nil, schema: Int = StorePlatformCatalog.currentSchema) {
        self.schema = schema
        self.etag = etag
        self.platforms = platforms.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.id < rhs.id
        }
    }

    /// Enabled platforms shown in Store filter bars, ordered by `(sortOrder, id)`.
    public var filterable: [StorePlatform] {
        platforms.filter(\.enabled)
    }

    /// Resolves a canonical platform ID or any configured alias (case-insensitive).
    public func resolve(_ raw: String?) -> StorePlatform? {
        guard let needle = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !needle.isEmpty else {
            return nil
        }
        if let exact = platforms.first(where: { $0.id.lowercased() == needle }) {
            return exact
        }
        return platforms.first { entry in
            (entry.aliases ?? []).contains { $0.lowercased() == needle }
        }
    }

    /// Canonical platform ID for `raw` (resolving aliases), or nil when unknown.
    public func canonicalID(for raw: String?) -> String? {
        resolve(raw)?.id
    }

    /// Localized display label for `raw`, falling back to `raw` when unknown.
    public func displayName(for raw: String, language: String) -> String {
        resolve(raw)?.displayName(for: language) ?? raw
    }

    /// Loads `device/store/platforms.json`, falling back to `.builtIn` when missing or unreadable.
    public static func load(from root: DataRoot) -> StorePlatformCatalog {
        guard let data = try? Data(contentsOf: root.platformsFile),
              let decoded = try? JSONDecoder().decode(StorePlatformCatalog.self, from: data),
              decoded.schema == currentSchema,
              !decoded.platforms.isEmpty else {
            return .builtIn
        }
        return StorePlatformCatalog(platforms: decoded.platforms, etag: decoded.etag, schema: decoded.schema)
    }

    /// Atomically persists this catalog to `device/store/platforms.json`.
    public func save(to root: DataRoot) throws {
        let data = try JSONEncoder().encode(self)
        try writeAtomically(data, to: root.platformsFile)
    }

    /// Compiled-in 36-platform fallback matching `migrations/pg/0036_platforms.sql`.
    public static let builtIn = StorePlatformCatalog(platforms: [
        StorePlatform(id: "native", name: "Native", names: ["en": "Native", "zh-CN": "原生", "zh-TW": "原生", "ja": "ネイティブ"], color: "#16a2a0", aliases: [], folderHints: [], sortOrder: 10, enabled: true, system: true),
        StorePlatform(id: "port", name: "Port", names: ["en": "Port", "zh-CN": "移植", "zh-TW": "移植", "ja": "移植"], color: "#8b5294", aliases: ["ports"], folderHints: [], sortOrder: 20, enabled: true, system: true),
        StorePlatform(id: "portmaster", name: "PortMaster", color: "#6e6e6e", aliases: [], folderHints: [], sortOrder: 30, enabled: false, system: false),
        StorePlatform(id: "nes", name: "NES", color: "#d9484d", aliases: ["fc", "famicom", "红白机", "紅白機"], folderHints: ["nes", "fc", "famicom"], sortOrder: 40, enabled: true, system: false),
        StorePlatform(id: "snes", name: "SNES", color: "#5b5fe0", aliases: ["sfc", "超任"], folderHints: ["snes", "sfc", "super"], sortOrder: 50, enabled: true, system: false),
        StorePlatform(id: "gb", name: "GB", color: "#5f8f2b", aliases: ["gbc", "gameboy", "gameboycolor"], folderHints: ["/gb/", "gbc", "gameboy"], sortOrder: 60, enabled: true, system: false),
        StorePlatform(id: "gba", name: "GBA", color: "#4b42c9", aliases: ["gameboyadvance"], folderHints: ["gba"], sortOrder: 70, enabled: true, system: false),
        StorePlatform(id: "pce", name: "PCE", color: "#d63b72", aliases: ["pcengine", "pc-engine"], folderHints: ["pce", "pcengine", "tg16"], sortOrder: 80, enabled: true, system: false),
        StorePlatform(id: "wswan", name: "WSwan", color: "#1ca3d8", aliases: ["wonderswan", "wsc", "wonderswancolor"], folderHints: ["wswan", "wonderswan", "/ws/"], sortOrder: 90, enabled: true, system: false),
        StorePlatform(id: "psp", name: "PSP", color: "#2a66c9", aliases: ["playstationportable"], folderHints: ["psp"], sortOrder: 100, enabled: true, system: false),
        StorePlatform(id: "dc", name: "DC", color: "#e86f1c", aliases: ["dreamcast"], folderHints: ["dc", "dreamcast"], sortOrder: 110, enabled: true, system: false),
        StorePlatform(id: "naomi", name: "NAOMI", color: "#4a628a", aliases: ["naomi2"], folderHints: ["naomi"], sortOrder: 120, enabled: true, system: false),
        StorePlatform(id: "atomiswave", name: "Atomiswave", color: "#e09a14", aliases: [], folderHints: ["atomiswave"], sortOrder: 130, enabled: true, system: false),
        StorePlatform(id: "fbneo", name: "FBNeo", color: "#d9534f", aliases: ["cps1", "cps2", "cps3", "arcade", "varcade", "fba", "fbalpha", "finalburn", "finalburnneo"], folderHints: ["fbneo", "fba", "fbalpha", "finalburn", "/cps/", "cps1", "cps2", "cps3", "arcade"], sortOrder: 140, enabled: true, system: false),
        StorePlatform(id: "neogeo", name: "Neo Geo", color: "#c89b2b", aliases: ["neo-geo", "neogeoaes", "neogeomvs"], folderHints: ["neogeo", "neo-geo", "neogeomvs", "neogeoaes", "arcade", "fbneo", "fba"], sortOrder: 150, enabled: true, system: false),
        StorePlatform(id: "mame", name: "MAME", color: "#2b85c9", aliases: ["mame2003", "mame2003plus", "mame2003-plus"], folderHints: ["mame", "arcade"], sortOrder: 160, enabled: true, system: false),
        StorePlatform(id: "md", name: "MD", color: "#2f5ec4", aliases: ["megadrive", "mega-drive", "genesis", "sega-genesis", "gen"], folderHints: ["/md/", "megadrive", "mega-drive", "genesis", "/gen/", "/smd/"], sortOrder: 170, enabled: true, system: false),
        StorePlatform(id: "sms", name: "SMS", color: "#c43c3c", aliases: ["mastersystem", "master-system"], folderHints: ["sms", "mastersystem", "master-system"], sortOrder: 180, enabled: true, system: false),
        StorePlatform(id: "gg", name: "GG", color: "#3b72b8", aliases: ["gamegear", "game-gear"], folderHints: ["/gg/", "gamegear", "game-gear"], sortOrder: 190, enabled: true, system: false),
        StorePlatform(id: "sega32x", name: "32X", color: "#a8385c", aliases: ["32x", "sega-32x"], folderHints: ["sega32x", "32x", "sega-32x"], sortOrder: 200, enabled: true, system: false),
        StorePlatform(id: "segacd", name: "Sega CD", color: "#3668a8", aliases: ["megacd", "mega-cd", "sega-cd"], folderHints: ["segacd", "sega-cd", "megacd", "mega-cd", "/scd/"], sortOrder: 210, enabled: true, system: false),
        StorePlatform(id: "saturn", name: "Saturn", color: "#5c6f9c", aliases: ["segasaturn", "sega-saturn"], folderHints: ["saturn"], sortOrder: 220, enabled: true, system: false),
        StorePlatform(id: "psx", name: "PSX", color: "#4568c7", aliases: ["ps1", "ps", "psone", "playstation"], folderHints: ["psx", "ps1", "psone", "playstation"], sortOrder: 230, enabled: true, system: false),
        StorePlatform(id: "n64", name: "N64", color: "#2b9158", aliases: ["nintendo64", "nintendo-64"], folderHints: ["n64", "nintendo64", "nintendo-64"], sortOrder: 240, enabled: true, system: false),
        StorePlatform(id: "nds", name: "NDS", color: "#6b7c93", aliases: ["ds", "nintendods", "nintendo-ds"], folderHints: ["nds", "/ds/", "nintendods", "nintendo-ds"], sortOrder: 250, enabled: true, system: false),
        StorePlatform(id: "atari2600", name: "Atari 2600", color: "#c76d2b", aliases: ["atari-2600", "a2600", "2600"], folderHints: ["atari2600", "atari-2600", "a2600", "2600"], sortOrder: 260, enabled: true, system: false),
        StorePlatform(id: "lynx", name: "Lynx", color: "#c25438", aliases: ["atarilynx", "atari-lynx"], folderHints: ["lynx", "atarilynx", "atari-lynx"], sortOrder: 270, enabled: true, system: false),
        StorePlatform(id: "ngp", name: "NGP", color: "#2e88a6", aliases: ["ngpc", "neogeopocket", "neogeo-pocket"], folderHints: ["ngp", "ngpc", "neogeopocket", "neogeo-pocket"], sortOrder: 280, enabled: true, system: false),
        StorePlatform(id: "msx", name: "MSX", color: "#4c78a8", aliases: ["msx1", "msx2", "msx2+"], folderHints: ["msx"], sortOrder: 290, enabled: true, system: false),
        StorePlatform(id: "vb", name: "Virtual Boy", color: "#c92a35", aliases: ["virtualboy", "virtual-boy"], folderHints: ["/vb/", "virtualboy", "virtual-boy"], sortOrder: 300, enabled: true, system: false),
        StorePlatform(id: "gw", name: "G&W", color: "#9c7a3c", aliases: ["gameandwatch", "game-and-watch", "gamewatch"], folderHints: ["/gw/", "gameandwatch", "game-and-watch", "gamewatch"], sortOrder: 310, enabled: true, system: false),
        StorePlatform(id: "pico8", name: "PICO-8", color: "#d9387a", aliases: ["pico-8"], folderHints: ["pico8", "pico-8", "/pico/"], sortOrder: 320, enabled: true, system: false),
        StorePlatform(id: "dos", name: "DOS", color: "#526e8c", aliases: ["dosbox", "msdos", "ms-dos"], folderHints: ["/dos/", "dosbox", "msdos", "ms-dos", "/pc/"], sortOrder: 330, enabled: true, system: false),
        StorePlatform(id: "j2me", name: "J2ME", color: "#d46a28", aliases: ["java", "java2me", "freej2me"], folderHints: ["j2me", "java2me", "freej2me", "/java/"], sortOrder: 340, enabled: true, system: false),
        StorePlatform(id: "openbor", name: "OpenBOR", color: "#8c4ab8", aliases: ["open-bor"], folderHints: ["openbor", "open-bor", "/bor/"], sortOrder: 350, enabled: true, system: false),
        StorePlatform(id: "easyrpg", name: "EasyRPG", color: "#36966b", aliases: ["easy-rpg", "rpgmaker", "rpg2000", "rpg2003"], folderHints: ["easyrpg", "easy-rpg", "rpgmaker", "rpg2000", "rpg2003"], sortOrder: 360, enabled: true, system: false),
    ])
}
