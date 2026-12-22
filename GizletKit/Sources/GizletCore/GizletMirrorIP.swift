import CFNetwork
import Foundation
import Security

/// Thread-safe direct-IPv4 HTTPS (no SNI) helper for official Gizlet mirror hosts (e.g. `gizlet.cc`).
///
/// Only safe, unauthenticated (`GET`/`HEAD` without `Authorization`) requests use direct IP HTTPS:
/// - Never replays non-idempotent mutations (`POST`/`PUT`/`PATCH`/`DELETE`).
/// - Never exposes bearer tokens or triggers stripped-`Authorization` 401s on redirects.
/// - Connects to `https://<resolved_ipv4>/...` without overriding `Host`, and verifies BOTH
///   standard OS trust / IP SAN validation for `<resolved_ipv4>` AND a matching `DNS` SAN for the
///   logical mirror hostname (preventing DNS-spoofed IP certs from impersonating the mirror).
/// - Falls back to the logical domain for 10 minutes on IPv6-only resolution, TLS/connection/timeout
///   errors, HTTP 4xx/5xx responses, or redirects back to the logical mirror host.
/// - Bypasses IP rewriting whenever a system HTTP/SOCKS proxy is active for the URL.
public final class GizletMirrorIP: @unchecked Sendable {
    public static let shared = GizletMirrorIP()
    public static let defaultFallbackDuration: TimeInterval = 10 * 60

    private struct DirectSessionKey: Hashable {
        let baseSessionID: ObjectIdentifier
        let logicalHost: String
    }

    private let lock = NSLock()
    private var fallbackUntil: [String: Date] = [:]
    private var knownMirrors: Set<String> = ["gizlet.cc"]
    private var directSessions: [DirectSessionKey: URLSession] = [:]
    private let resolver: @Sendable (String) -> [String]
    private let proxyDetector: @Sendable (URL) -> Bool
    private let clock: @Sendable () -> Date
    private let fallbackDuration: TimeInterval

    public init(
        resolver: @escaping @Sendable (String) -> [String] = { GizletMirrorIP.resolveSystemIPv4($0) },
        proxyDetector: @escaping @Sendable (URL) -> Bool = { GizletMirrorIP.hasSystemProxy(for: $0) },
        clock: @escaping @Sendable () -> Date = { Date() },
        fallbackDuration: TimeInterval = GizletMirrorIP.defaultFallbackDuration
    ) {
        self.resolver = resolver
        self.proxyDetector = proxyDetector
        self.clock = clock
        self.fallbackDuration = fallbackDuration
    }

    deinit {
        lock.lock()
        let sessions = Array(directSessions.values)
        directSessions.removeAll()
        lock.unlock()
        for session in sessions {
            session.finishTasksAndInvalidate()
        }
    }

    /// Returns a `URLSession` whose connection pool is isolated to `logicalHost` and separate from
    /// `base` (ordinary IP traffic and other mirrors), so TLS connection reuse can never bypass
    /// dual-SAN validation for `logicalHost`.
    func directSession(for base: URLSession, logicalHost: String) -> URLSession {
        let key = DirectSessionKey(baseSessionID: ObjectIdentifier(base), logicalHost: logicalHost.lowercased())
        lock.lock()
        if let existing = directSessions[key] {
            lock.unlock()
            return existing
        }
        let sessionDelegate = GizletRedirectDelegate(
            directIP: (mirrorIP: self, logicalHost: key.logicalHost)
        )
        // URLSession.configuration returns a deep copy, preserving headers and test protocolClasses
        // while isolating the underlying TCP/TLS connection pool per logical mirror host.
        let session = URLSession(
            configuration: base.configuration,
            delegate: sessionDelegate,
            delegateQueue: nil
        )
        directSessions[key] = session
        lock.unlock()
        return session
    }

    public func registerMirrors(_ mirrors: SiteMirrorTable) {
        let extra = mirrors.domains.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0 != GizletSite.defaultHost && $0 != "dl.gizway.com" }
        lock.lock()
        knownMirrors = Set(extra).union(["gizlet.cc"])
        lock.unlock()
    }

    public func isOfficialMirrorHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        if normalized.isEmpty || normalized == GizletSite.defaultHost || normalized == "dl.gizway.com" {
            return false
        }
        if Self.isIPLiteral(normalized) { return false }
        lock.lock()
        let ok = knownMirrors.contains(normalized)
        lock.unlock()
        return ok
    }

    public func isFallenBack(_ host: String) -> Bool {
        let normalized = host.lowercased()
        let now = clock()
        lock.lock()
        defer { lock.unlock() }
        guard let until = fallbackUntil[normalized] else { return false }
        if now < until { return true }
        fallbackUntil.removeValue(forKey: normalized)
        return false
    }

    public func recordFallback(_ host: String) {
        let normalized = host.lowercased()
        let until = clock().addingTimeInterval(fallbackDuration)
        lock.lock()
        fallbackUntil[normalized] = until
        lock.unlock()
    }

    public func clearCache() {
        lock.lock()
        fallbackUntil.removeAll()
        let sessions = Array(directSessions.values)
        directSessions.removeAll()
        lock.unlock()
        for session in sessions {
            session.finishTasksAndInvalidate()
        }
    }

    fileprivate func candidateRequest(for request: URLRequest) -> (ipRequest: URLRequest, ip: String, originalURL: URL, logicalHost: String)? {
        let method = (request.httpMethod ?? "GET").uppercased()
        guard method == "GET" || method == "HEAD" else { return nil }
        guard request.value(forHTTPHeaderField: "Authorization") == nil else { return nil }
        guard let url = request.url,
              let origin = GizletSite.Origin(url: url),
              origin.scheme == "https",
              origin.port == 443,
              url.user == nil, url.password == nil,
              isOfficialMirrorHost(origin.host),
              !proxyDetector(url),
              !isFallenBack(origin.host)
        else { return nil }

        let ips = resolver(origin.host).filter { Self.isIPv4Literal($0) }
        guard let ip = ips.first else {
            recordFallback(origin.host)
            return nil
        }

        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        components.host = ip
        components.port = nil
        guard let ipURL = components.url else { return nil }

        var rewritten = request
        rewritten.url = ipURL
        // Never override Host on macOS URLSession (disallowed and breaks HTTP/2 :authority).
        rewritten.setValue(nil, forHTTPHeaderField: "Host")
        return (rewritten, ip, url, origin.host)
    }

    fileprivate func finalizeResponse(
        _ response: URLResponse,
        ip: String,
        originalURL: URL,
        logicalHost: String
    ) -> (retryDomain: Bool, response: URLResponse) {
        guard let http = response as? HTTPURLResponse else {
            return (false, response)
        }
        // If redirection back to the logical mirror domain was intercepted (3xx with Location)
        // or returned an error after redirect, record fallback and retry cleanly on the domain.
        if (300...399).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location"),
           let next = URL(string: location, relativeTo: originalURL)?.absoluteURL,
           let nextOrigin = GizletSite.Origin(url: next),
           nextOrigin.scheme == "https", nextOrigin.port == 443, nextOrigin.host == logicalHost
        {
            recordFallback(logicalHost)
            return (true, http)
        }
        if let finalURL = http.url, let finalOrigin = GizletSite.Origin(url: finalURL) {
            if finalOrigin.scheme == "https" && finalOrigin.port == 443 && finalOrigin.host == logicalHost {
                recordFallback(logicalHost)
                if (400...599).contains(http.statusCode) {
                    return (true, http)
                }
                return (false, http)
            }
            if (400...599).contains(http.statusCode) {
                recordFallback(logicalHost)
                return (true, http)
            }
            if finalOrigin.scheme == "https" && finalOrigin.port == 443 && finalOrigin.host == ip {
                if var components = URLComponents(url: finalURL, resolvingAgainstBaseURL: false),
                   let origComponents = URLComponents(url: originalURL, resolvingAgainstBaseURL: false)
                {
                    components.scheme = origComponents.scheme
                    components.host = origComponents.host
                    components.port = origComponents.port
                    if let restoredURL = components.url {
                        let headers = http.allHeaderFields as? [String: String]
                        if let restored = HTTPURLResponse(
                            url: restoredURL,
                            statusCode: http.statusCode,
                            httpVersion: "HTTP/1.1",
                            headerFields: headers
                        ) {
                            return (false, restored)
                        }
                    }
                }
            }
            return (false, http)
        }
        if (400...599).contains(http.statusCode) {
            recordFallback(logicalHost)
            return (true, http)
        }
        return (false, http)
    }

    /// Evaluates that `trust` is valid for both the connected IP address and `logicalHost`.
    static func validateDualSAN(trust: SecTrust, ip: String, logicalHost: String) -> Bool {
        // 1) Standard system trust check for the connected IP literal (no SNI).
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, ip as CFString))
        guard SecTrustEvaluateWithError(trust, nil) else { return false }

        // 2) Confirm the same certificate chain also proves ownership of the logical mirror hostname.
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], !chain.isEmpty else {
            return false
        }
        var hostnameTrust: SecTrust?
        let policy = SecPolicyCreateSSL(true, logicalHost as CFString)
        guard SecTrustCreateWithCertificates(chain as CFArray, policy, &hostnameTrust) == errSecSuccess,
              let hostnameTrust
        else { return false }
        return SecTrustEvaluateWithError(hostnameTrust, nil)
    }

    public static func resolveSystemIPv4(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG

        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            return []
        }
        defer { freeaddrinfo(first) }

        var addresses: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            if current.pointee.ai_family == AF_INET, let addr = current.pointee.ai_addr {
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sin, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buffer)
                    if !addresses.contains(ip) { addresses.append(ip) }
                }
            }
            cursor = current.pointee.ai_next
        }
        return addresses
    }

    public static func hasSystemProxy(for url: URL) -> Bool {
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() else { return false }
        let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[CFString: Any]] ?? []
        return proxies.contains { entry in
            guard let kind = entry[kCFProxyTypeKey] as? String else { return false }
            return kind != (kCFProxyTypeNone as String)
        }
    }

    static func isIPv4Literal(_ text: String) -> Bool {
        var addr = in_addr()
        return text.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }

    static func isIPLiteral(_ text: String) -> Bool {
        var v4 = in_addr()
        if text.withCString({ inet_pton(AF_INET, $0, &v4) == 1 }) { return true }
        var v6 = in6_addr()
        return text.withCString { inet_pton(AF_INET6, $0, &v6) == 1 }
    }
}

/// Strips `Authorization` and `X-Gizlet-Device` on cross-origin redirects. When bound to a
/// direct-IP mirror host (`directIP` non-nil), also intercepts redirects back to the logical
/// mirror host so the caller retries cleanly on the domain, verifies dual IP+DNS SAN identity on
/// every IP-literal TLS challenge in the isolated pool, records certificate rejection separately
/// from caller cancellation, and records fallback when a streaming transfer fails mid-body.
final class GizletRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let directIP: (mirrorIP: GizletMirrorIP, logicalHost: String)?
    private let lock = NSLock()
    private var rejectedCertificate = false

    init(directIP: (mirrorIP: GizletMirrorIP, logicalHost: String)? = nil) {
        self.directIP = directIP
    }

    var didRejectCertificate: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rejectedCertificate
    }

    func markCertificateRejected() {
        lock.lock()
        rejectedCertificate = true
        lock.unlock()
        if let directIP {
            directIP.mirrorIP.recordFallback(directIP.logicalHost)
        }
    }

    func evaluateServerTrust(
        _ trust: SecTrust,
        host: String,
        validator: (SecTrust, String, String) -> Bool = GizletMirrorIP.validateDualSAN
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // Enforce dual IP+DNS SAN on any IP-literal TLS handshake in this isolated direct-IP pool;
        // redirected hostname hops (e.g. dl.gizway.com) keep standard OS hostname validation.
        guard let directIP, GizletMirrorIP.isIPLiteral(host) else {
            return (.performDefaultHandling, nil)
        }
        if validator(trust, host, directIP.logicalHost) {
            return (.useCredential, URLCredential(trust: trust))
        }
        markCertificateRejected()
        return (.cancelAuthenticationChallenge, nil)
    }

    static func shouldFallback(error: URLError, didRejectCertificate: Bool, taskCancelled: Bool) -> Bool {
        if error.code != .cancelled { return true }
        return didRejectCertificate && !taskCancelled
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = space.serverTrust
        {
            let (disposition, credential) = evaluateServerTrust(trust, host: space.host)
            completionHandler(disposition, credential)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
    ) {
        guard let directIP, let urlError = error as? URLError else { return }
        if Self.shouldFallback(
            error: urlError,
            didRejectCertificate: didRejectCertificate,
            taskCancelled: false
        ) {
            directIP.mirrorIP.recordFallback(directIP.logicalHost)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let directIP,
           let to = request.url.flatMap(GizletSite.Origin.init(url:)),
           to.scheme == "https", to.port == 443, to.host == directIP.logicalHost
        {
            // Stop following so gizletData/gizletBytes retries the original request on the domain.
            directIP.mirrorIP.recordFallback(directIP.logicalHost)
            completionHandler(nil)
            return
        }
        var next = request
        if let from = task.originalRequest?.url.flatMap(GizletSite.Origin.init(url:)),
           let to = request.url.flatMap(GizletSite.Origin.init(url:)),
           from != to
        {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            next.setValue(nil, forHTTPHeaderField: "X-Gizlet-Device")
        }
        completionHandler(next)
    }
}

extension URLSession {
    public func gizletData(for request: URLRequest, mirrorIP: GizletMirrorIP = .shared) async throws -> (Data, URLResponse) {
        guard let candidate = mirrorIP.candidateRequest(for: request) else {
            return try await data(for: request)
        }
        // Use a connection pool isolated per logical mirror host so TLS connection reuse can never
        // share sockets across ordinary IP traffic or other mirror hostnames.
        let ipSession = mirrorIP.directSession(for: self, logicalHost: candidate.logicalHost)
        let taskDelegate = GizletRedirectDelegate(
            directIP: (mirrorIP: mirrorIP, logicalHost: candidate.logicalHost)
        )
        do {
            let (body, response) = try await ipSession.data(for: candidate.ipRequest, delegate: taskDelegate)
            let result = mirrorIP.finalizeResponse(
                response, ip: candidate.ip, originalURL: candidate.originalURL, logicalHost: candidate.logicalHost
            )
            if result.retryDomain {
                return try await data(for: request)
            }
            return (body, result.response)
        } catch let error as URLError where GizletRedirectDelegate.shouldFallback(
            error: error,
            didRejectCertificate: taskDelegate.didRejectCertificate,
            taskCancelled: Task.isCancelled
        ) {
            mirrorIP.recordFallback(candidate.logicalHost)
            return try await data(for: request)
        }
    }

    public func gizletBytes(for request: URLRequest, mirrorIP: GizletMirrorIP = .shared) async throws -> (URLSession.AsyncBytes, URLResponse) {
        guard let candidate = mirrorIP.candidateRequest(for: request) else {
            return try await bytes(for: request)
        }
        let ipSession = mirrorIP.directSession(for: self, logicalHost: candidate.logicalHost)
        let taskDelegate = GizletRedirectDelegate(
            directIP: (mirrorIP: mirrorIP, logicalHost: candidate.logicalHost)
        )
        do {
            let (stream, response) = try await ipSession.bytes(for: candidate.ipRequest, delegate: taskDelegate)
            let result = mirrorIP.finalizeResponse(
                response, ip: candidate.ip, originalURL: candidate.originalURL, logicalHost: candidate.logicalHost
            )
            if result.retryDomain {
                stream.task.cancel()
                return try await bytes(for: request)
            }
            return (stream, result.response)
        } catch let error as URLError where GizletRedirectDelegate.shouldFallback(
            error: error,
            didRejectCertificate: taskDelegate.didRejectCertificate,
            taskCancelled: Task.isCancelled
        ) {
            mirrorIP.recordFallback(candidate.logicalHost)
            return try await bytes(for: request)
        }
    }

    public func gizletUpload(
        for request: URLRequest,
        from bodyData: Data,
        delegate: (any URLSessionTaskDelegate)? = nil,
        mirrorIP: GizletMirrorIP = .shared
    ) async throws -> (Data, URLResponse) {
        // Uploads are non-idempotent / authenticated mutations and stay on domain HTTPS.
        return try await upload(for: request, from: bodyData, delegate: delegate)
    }
}
