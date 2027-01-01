import Foundation

public struct OSBoard: Hashable, Sendable {
    public let vendor: String
    public let model: String
    public var id: String { "\(vendor)/\(model)" }
    public static let r36s = OSBoard(vendor: "gameconsole", model: "r36s")!
    public static let r36 = OSBoard(vendor: "gameconsole", model: "r36")!
    public static let rk3326 = OSBoard(vendor: "rockchip", model: "rk3326")!
    public static let rk3566 = OSBoard(vendor: "rockchip", model: "rk3566")!
    public static let h700 = OSBoard(vendor: "allwinner", model: "h700")!
    public static let h700Lpddr3 = OSBoard(vendor: "allwinner", model: "h700-lpddr3")!
    public static let a133 = OSBoard(vendor: "allwinner", model: "a133")!

    /// Canonical SoC board (maps legacy `gameconsole/r36` and `gameconsole/r36s` to `rockchip/rk3326`).
    /// `.h700` (LPDDR4) and `.h700Lpddr3` (LPDDR3) stay distinct because their 8 KiB SPLs are incompatible.
    public var canonical: OSBoard {
        (self == .r36 || self == .r36s) ? .rk3326 : self
    }

    /// SoC DTB family whose `dtbs/` board selection files are interchangeable (`.h700` and `.h700Lpddr3`
    /// share the exact same kernel and DTBs, while keeping distinct `canonical` OS images).
    public var dtbFamily: OSBoard {
        switch canonical {
        case .h700Lpddr3: .h700
        default: canonical
        }
    }

    /// Board IDs that share this SoC's disk signature, newest naming first.
    public var compatibleBoards: [OSBoard] {
        switch canonical {
        case .rk3326: [.rk3326, .r36, .r36s]
        default: [self]
        }
    }

    /// Short uppercase SoC/board name shown in UI labels (e.g. `RK3326`, `H700 LPDDR4`, `H700 LPDDR3`, `A133`).
    public var displayName: String {
        switch self {
        case .h700: "H700 LPDDR4"
        case .h700Lpddr3: "H700 LPDDR3"
        default: model.uppercased()
        }
    }

    /// Preferred display and fallback order: RK3326 family first, then alphabetical by `id`.
    public static func sort(_ boards: some Sequence<OSBoard>) -> [OSBoard] {
        boards.sorted { lhs, rhs in
            if lhs.preferredRank != rhs.preferredRank { return lhs.preferredRank < rhs.preferredRank }
            return lhs.id < rhs.id
        }
    }

    private var preferredRank: Int {
        switch self {
        case .rk3326: 0
        case .r36: 1
        case .r36s: 2
        default: 3
        }
    }

    public init?(vendor: String, model: String) {
        for part in [vendor, model] {
            guard !part.isEmpty, part.utf8.count <= 100, part.allSatisfy({
                $0.isASCII && ($0.isLowercase || $0.isNumber || "-_".contains($0))
            }) else { return nil }
        }
        self.vendor = vendor
        self.model = model
    }
}

/// The R36S card image of a Gizlet OS release, with the size and SHA-256 its
/// signed manifest gives: the only digest the image is checked against.
public struct OSImageRelease: Equatable, Sendable {
    public var tag: String
    public var image: URL
    public var sha256: String
    public var bytes: UInt64
    public var fileName: String { image.lastPathComponent }

    public init(tag: String, image: URL, sha256: String, bytes: UInt64) {
        self.tag = tag
        self.image = image
        self.sha256 = sha256
        self.bytes = bytes
    }
}

/// Finds the newest Gizlet OS release through `<site>/api/v1/os/releases/latest`
/// and checks that its manifest, under `/assets/releases/<tag>/`, is signed with
/// the Gizlet OS release key, fetching manifest, signature, and images from `<site>`.
public struct OSReleaseFeed: Sendable {
    public static let latestURL = URL(string: "https://gizlet.io/api/v1/os/releases/latest")!
    public var site: GizletSite
    public var latestURL: URL
    var verifier: SSHSignatureVerifier
    var session: URLSession

    public init(site: GizletSite = .default, key: String = TrustedKeys.osRelease, session: URLSession = GizletHTTP.session) throws {
        self.site = site
        self.latestURL = site.osReleaseLatestURL
        verifier = try SSHSignatureVerifier(key: key, namespace: TrustedKeys.osReleaseNamespace)
        self.session = session
    }

    public init(latestURL: URL, site: GizletSite? = nil, key: String = TrustedKeys.osRelease, session: URLSession = GizletHTTP.session) throws {
        if let site {
            self.site = site
        } else if let origin = GizletSite.originURL(for: latestURL) {
            self.site = GizletSite(origin: origin, isOverride: false, mirrors: .empty, preferences: SitePreferences(), location: nil)
        } else {
            self.site = .default
        }
        self.latestURL = latestURL
        verifier = try SSHSignatureVerifier(key: key, namespace: TrustedKeys.osReleaseNamespace)
        self.session = session
    }

    public func latest() async throws -> OSImageRelease {
        guard let release = try await latestImages()[.r36s] else { throw FlashError.release("the release has no R36S image") }
        return release
    }

    public func latestImages(channel: OSReleaseChannel = .stable) async throws -> [OSBoard: OSImageRelease] {
        try await latestRelease(channel: channel).images
    }

    public func latestURL(for channel: OSReleaseChannel) -> URL {
        switch channel {
        case .stable:
            return latestURL
        case .dev:
            guard var components = URLComponents(url: latestURL, resolvingAgainstBaseURL: false) else { return latestURL }
            var items = components.queryItems ?? []
            if !items.contains(where: { $0.name == "channel" }) {
                items.append(URLQueryItem(name: "channel", value: "dev"))
                components.queryItems = items
            }
            return components.url ?? latestURL
        }
    }

    /// The newest release's images and, when its manifest has one, its offline system update.
    public func latestRelease(channel: OSReleaseChannel = .stable) async throws -> (images: [OSBoard: OSImageRelease], system: OSSystemBundle?) {
        struct Latest: Decodable {
            var tag: String
            var manifest_url: URL
            var signature_url: URL
        }
        let endpoint = latestURL(for: channel)
        guard site.allows(endpoint),
              let currentOrigin = GizletSite.Origin(url: endpoint),
              let siteOriginURL = GizletSite.originURL(for: endpoint),
              let canonicalOrigin = GizletSite.Origin(url: GizletSite.canonicalOrigin)
        else {
            throw FlashError.release("the release is not on an allowed Gizlet site")
        }
        let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (body, response) = try await session.gizletData(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let latest = try? JSONDecoder().decode(Latest.self, from: body) else {
            throw FlashError.release("the latest release cannot be found")
        }
        guard let version = OSReleaseVersion(latest.tag), version.tag == latest.tag,
              channel == .dev || !version.isDev else {
            throw FlashError.release("the release names an invalid tag")
        }
        let manifestPath = "/assets/releases/\(latest.tag)/manifest.json"
        let signaturePath = "\(manifestPath).sig"
        func matchesReleaseURL(_ url: URL, expectedPath: String) -> Bool {
            guard url.user == nil, url.password == nil,
                  url.query == nil, url.fragment == nil,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.percentEncodedQuery == nil,
                  components.percentEncodedFragment == nil,
                  components.percentEncodedPath == expectedPath,
                  let origin = GizletSite.Origin(url: url)
            else { return false }
            return origin == currentOrigin || origin == canonicalOrigin
        }
        // Accept manifest_url and signature_url on either the current site origin or canonical
        // https://gizlet.io, then always download manifest, signature, and images from the current site.
        guard matchesReleaseURL(latest.manifest_url, expectedPath: manifestPath),
              matchesReleaseURL(latest.signature_url, expectedPath: signaturePath)
        else {
            throw FlashError.release("the release is not on \(endpoint.host ?? "the Gizlet site")")
        }
        let base = siteOriginURL.appendingPathComponent("assets/releases/\(latest.tag)", isDirectory: true)
        let (manifest, text) = try await signedManifest(at: base)
        let images = try images(manifest: manifest, signature: text, base: base, channel: channel)
        return (images, try? system(manifest: manifest, signature: text, base: base, channel: channel))
    }

    /// The offline system update of release `tag`, from `<site>/assets/releases/<tag>/`.
    public func release(tag: String) async throws -> OSSystemBundle {
        guard let version = OSReleaseVersion(tag), version.tag == tag, let origin = GizletSite.originURL(for: latestURL) else {
            throw FlashError.release("invalid release \(tag)")
        }
        let base = origin.appendingPathComponent("assets/releases/\(tag)", isDirectory: true)
        let (manifest, text) = try await signedManifest(at: base)
        return try system(manifest: manifest, signature: text, base: base, channel: version.channel)
    }

    private func signedManifest(at base: URL) async throws -> (Data, String) {
        let manifestURL = base.appendingPathComponent("manifest.json")
        let signatureURL = base.appendingPathComponent("manifest.json.sig")
        let (manifest, manifestResponse) = try await session.gizletData(for: URLRequest(gizletDownload: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData))
        guard (manifestResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw FlashError.release("the release manifest cannot be downloaded")
        }
        let (signature, signatureResponse) = try await session.gizletData(for: URLRequest(gizletDownload: signatureURL, cachePolicy: .reloadIgnoringLocalCacheData))
        guard (signatureResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw FlashError.release("the release manifest's signature cannot be downloaded")
        }
        return (manifest, String(decoding: signature, as: UTF8.self))
    }

    /// Checks the signature and reads `ota.runtime` and `ota.launcher`: the files
    /// a handheld installs as a system update, with their size and SHA-256.
    public func system(manifest: Data, signature: String, base: URL, channel: OSReleaseChannel? = nil) throws -> OSSystemBundle {
        do {
            try verifier.verify(manifest, armored: signature)
        } catch {
            throw FlashError.release("the release manifest is not signed by Gizlet (\(error.localizedDescription))")
        }
        struct Manifest: Decodable {
            struct File: Decodable { var path: String; var sha256: String; var bytes: UInt64 }
            struct OTA: Decodable { var runtime: File; var launcher: File }
            var schema_version: Int
            var tag: String
            var channel: String?
            var ota: OTA
        }
        guard let decoded = try? JSONDecoder().decode(Manifest.self, from: manifest), decoded.schema_version == 1,
              let version = OSReleaseVersion(decoded.tag), version.tag == decoded.tag else {
            throw FlashError.release("the release has no system update")
        }
        guard Self.matchesChannel(version: version, manifestChannel: decoded.channel, requestedChannel: channel) else {
            throw FlashError.release("the release manifest channel does not match \(decoded.tag)")
        }
        guard base.lastPathComponent == decoded.tag else { throw FlashError.release("the manifest is for \(decoded.tag), not \(base.lastPathComponent)") }
        let files = try [decoded.ota.runtime, decoded.ota.launcher].map { file -> OSSystemBundle.File in
            guard relativePathProblem(file.path) == nil, !file.path.hasPrefix("manifest.json"),
                  file.path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }),
                  isSHA256Hex(file.sha256), file.bytes > 0, file.bytes <= 4 << 30 else {
                throw FlashError.release("the release's system update names an invalid file")
            }
            return OSSystemBundle.File(path: file.path, sha256: file.sha256, bytes: file.bytes)
        }
        guard files[0].path != files[1].path else { throw FlashError.release("the release's system update names one file twice") }
        return OSSystemBundle(tag: decoded.tag, manifest: manifest, signature: signature, base: base, runtime: files[0], launcher: files[1])
    }

    /// Checks the signature, the tag against the version folder, the image path,
    /// and that the signed manifest gives the image's size and SHA-256.
    public func parse(manifest: Data, signature: String, base: URL) throws -> OSImageRelease {
        guard let release = try images(manifest: manifest, signature: signature, base: base)[.r36s] else { throw FlashError.release("the release has no R36S image") }
        return release
    }

    public func images(manifest: Data, signature: String, base: URL, channel: OSReleaseChannel = .stable) throws -> [OSBoard: OSImageRelease] {
        do {
            try verifier.verify(manifest, armored: signature)
        } catch {
            throw FlashError.release("the release manifest is not signed by Gizlet (\(error.localizedDescription))")
        }
        struct Manifest: Decodable {
            struct Image: Decodable { var path: String; var sha256: String?; var bytes: UInt64? }
            struct Board: Decodable { var image: Image? }
            var schema_version: Int
            var tag: String
            var channel: String?
            var boards: [String: [String: Board]]?
        }
        guard let decoded = try? JSONDecoder().decode(Manifest.self, from: manifest), decoded.schema_version == 1,
              let version = OSReleaseVersion(decoded.tag), version.tag == decoded.tag else {
            throw FlashError.release("the release manifest cannot be read")
        }
        guard Self.matchesChannel(version: version, manifestChannel: decoded.channel, requestedChannel: channel) else {
            throw FlashError.release("the release manifest channel does not match \(decoded.tag)")
        }
        guard base.lastPathComponent == decoded.tag else { throw FlashError.release("the manifest is for \(decoded.tag), not \(base.lastPathComponent)") }
        guard let boardMap = decoded.boards else {
            if channel == .dev { return [:] }
            throw FlashError.release("the release manifest cannot be read")
        }
        var releases: [OSBoard: OSImageRelease] = [:]
        for (vendor, models) in boardMap {
            for (model, entry) in models {
                guard let image = entry.image, let board = OSBoard(vendor: vendor, model: model),
                      relativePathProblem(image.path) == nil,
                      image.path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }),
                      let digest = image.sha256, isSHA256Hex(digest), let bytes = image.bytes, bytes > 0 else { continue }
                releases[board] = OSImageRelease(tag: decoded.tag, image: base.appendingPathComponent(image.path), sha256: digest, bytes: bytes)
            }
        }
        if releases.isEmpty {
            if channel == .dev && boardMap.isEmpty { return [:] }
            throw FlashError.release("the release has no image with a signed checksum")
        }
        return releases
    }

    /// Verifies that `manifestChannel` agrees with `version` (`"dev"` iff `version.isDev`,
    /// `nil` or `"stable"` otherwise) and that a stable-only request never accepts a dev build.
    static func matchesChannel(version: OSReleaseVersion, manifestChannel: String?, requestedChannel: OSReleaseChannel?) -> Bool {
        if version.isDev {
            guard manifestChannel == "dev" else { return false }
            return requestedChannel != .stable
        }
        return manifestChannel == nil || manifestChannel == "stable"
    }
}

public enum FlashError: Error, LocalizedError, Equatable {
    case release(String)
    case image(String)
    case disk(String)
    case cardChanged
    case cancelled
    case authorization(String)
    case write(String)
    case verify(String)
    case updateIncompatible
    /// `authorized_keys` or `setup.ini` in `GIZLETBOOT` could not be safely backed up before writing.
    case updateBootFilesInvalid(String)
    /// The system update succeeded, but restoring `authorized_keys` / `setup.ini` to `GIZLETBOOT` failed.
    case updateBootFilesRestoreFailed(files: [String], detail: String)
    /// The image's update models do not list the card's board and display.
    case updateModel
    /// The card uses the 4-partition storage-v2 layout, but the target image does not support it.
    case updateImageTooOldForFourPartition

    public var errorDescription: String? {
        switch self {
        case .release(let message): "Cannot use the Gizlet OS release: \(message)"
        case .image(let message): message
        case .disk(let message): message
        case .cardChanged: "The card changed since it was confirmed; nothing was written. Choose the card and confirm again."
        case .cancelled: "Cancelled"
        case .authorization(let message): message
        case .write(let message): message
        case .verify(let message): message
        case .updateIncompatible: "The card and image need matching Gizlet OS partitions and the local profiles layout. Nothing was written."
        case .updateBootFilesInvalid(let detail): "Cannot safely preserve setup.ini or authorized_keys on GIZLETBOOT: \(detail) Nothing was written."
        case .updateBootFilesRestoreFailed(let files, let detail): "The system was updated, but \(files.joined(separator: ", ")) could not be written back and verified on GIZLETBOOT (\(detail)). Copy them back to GIZLETBOOT manually. Details were saved to device/launcher.log."
        case .updateModel: "Cannot verify that this image supports this card's board and display. Nothing was written."
        case .updateImageTooOldForFourPartition: "This image is too old for a 4-partition Gizlet OS card. Use a newer Gizlet OS image or Erase and Write. Nothing was written."
        }
    }
}
