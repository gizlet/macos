import Foundation
import Security

/// The gizlet.io account the Launcher is signed in to, from `GET /api/v1/me`.
public struct GizletAccount: Decodable, Equatable, Sendable {
    public var id: String?
    public var name: String?
    public var handle: String?
    public var image: URL?
    public var linkMinLength: Int?

    enum CodingKeys: String, CodingKey { case user }
    enum UserKeys: String, CodingKey {
        case id, name, handle, image
        case linkMinLength = "link_min_length"
    }

    public init(id: String? = nil, name: String?, handle: String?, image: URL? = nil, linkMinLength: Int? = nil) {
        self.id = id
        self.name = name
        self.handle = handle
        self.image = image
        self.linkMinLength = linkMinLength
    }

    public init(from decoder: Decoder) throws {
        let user = try decoder.container(keyedBy: CodingKeys.self).nestedContainer(keyedBy: UserKeys.self, forKey: .user)
        id = try user.decodeIfPresent(String.self, forKey: .id)
        name = try user.decodeIfPresent(String.self, forKey: .name)
        handle = try user.decodeIfPresent(String.self, forKey: .handle)
        image = try? user.decodeIfPresent(URL.self, forKey: .image)
        linkMinLength = try user.decodeIfPresent(Int.self, forKey: .linkMinLength)
    }

    /// Shortest Gizlet ID length this account may claim (default 6).
    public var effectiveLinkMinLength: Int { max(1, linkMinLength ?? 6) }

    /// The account's name, else its handle.
    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return handle ?? ""
    }
}

/// What `POST /api/v1/auth/device/code` answers (RFC 8628): the code to show,
/// the page to open, and how often to ask whether the user allowed it.
public struct DeviceCode: Decodable, Equatable, Sendable {
    public var deviceCode: String
    public var userCode: String
    public var verificationURI: URL
    public var verificationURIComplete: URL?
    public var expiresIn: Int
    public var interval: Int?

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }

    public init(deviceCode: String, userCode: String, verificationURI: URL, verificationURIComplete: URL? = nil, expiresIn: Int, interval: Int? = nil) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.verificationURIComplete = verificationURIComplete
        self.expiresIn = expiresIn
        self.interval = interval
    }

    /// The page the browser opens: the one with the code filled in, when there is one.
    public var browserURL: URL { verificationURIComplete ?? verificationURI }
}

/// Signing in with the device flow, as Gizlet OS does: the user allows the code
/// in a browser signed in to gizlet.io, and the Launcher never sees the password.
public enum DeviceFlow {
    /// Polls the token endpoint every `interval` seconds until the user allows
    /// the code, and returns the token. `authorization_pending` keeps polling,
    /// `slow_down` adds 5 seconds, and a dropped connection is asked again;
    /// `access_denied`, `expired_token` or the code's own expiry end it.
    public static func waitForToken(_ code: DeviceCode, client: PublishClient,
                                    sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                                    now: @Sendable () -> Date = { Date() }) async throws -> String {
        var interval = TimeInterval(max(code.interval ?? 5, 1))
        let deadline = now().addingTimeInterval(TimeInterval(code.expiresIn))
        while true {
            try await sleep(interval)
            try Task.checkCancellation()
            guard now() < deadline else {
                throw PublishAPIError(status: 400, code: "expired_token", message: "The code expired before it was allowed")
            }
            do {
                return try await client.deviceToken(code.deviceCode)
            } catch let error as PublishAPIError {
                switch error.code {
                case "authorization_pending", PublishAPIError.offline.code: continue
                case "slow_down": interval += 5
                default: throw error
                }
            }
        }
    }
}

/// Where the gizlet.io token is kept. The token works on gizlet.io and every
/// mirror; signing out forgets it.
public protocol AccountTokenStore: AnyObject, Sendable {
    func read() -> String?
    func write(_ token: String) throws
    func delete()
}

/// The token in the login keychain, as a generic password of this app.
public final class KeychainTokenStore: AccountTokenStore, @unchecked Sendable {
    public let service: String
    public let account: String

    public init(service: String = "io.gizlet.macos.account", account: String = "gizlet.io") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func read() -> String? {
        var item: CFTypeRef?
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
    }

    public func write(_ token: String) throws {
        let data = Data(token.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Gizlet (\(account))"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            throw PackageError.io("The sign-in could not be saved in the keychain: \(reason)")
        }
    }

    public func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// A token kept only while the process runs: models made for tests use it, never the keychain.
public final class MemoryTokenStore: AccountTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(_ token: String? = nil) { self.token = token }

    public func read() -> String? { lock.withLock { token } }
    public func write(_ token: String) throws { lock.withLock { self.token = token } }
    public func delete() { lock.withLock { token = nil } }
}
