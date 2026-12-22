import CFNetwork
import Foundation

/// Thread-safe direct-IPv4 HTTPS (no SNI) helper for official Gizlet mirror hosts (e.g. `gizlet.cc`).
///
/// Mirrors receive requests at `https://<resolved_ipv4>/...` without overriding `Host` (avoiding
/// macOS `URLSession` restrictions and HTTP/2 `:authority` mismatches). Standard TLS verification
/// runs strictly against the system trust store and the certificate's IP SAN.
/// On IPv6-only resolution, connection/TLS/timeout errors, 4xx/5xx responses, or redirects back to
/// the logical mirror host, the host falls back to normal domain HTTPS for 10 minutes.
/// Requests routed through a system HTTP/SOCKS proxy always use the domain directly.
public final class GizletMirrorIP: @unchecked Sendable {
    public static let shared = GizletMirrorIP()
    public static let defaultFallbackDuration: TimeInterval = 10 * 60

    private let lock = NSLock()
    private var fallbackUntil: [String: Date] = [:]
    private var knownMirrors: Set<String> = ["gizlet.cc"]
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
        lock.unlock()
    }

    fileprivate func candidateRequest(for request: URLRequest) -> (ipRequest: URLRequest, ip: String, originalURL: URL, logicalHost: String)? {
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
        if let finalURL = http.url, let finalOrigin = GizletSite.Origin(url: finalURL) {
            if finalOrigin.scheme == "https" && finalOrigin.port == 443 && finalOrigin.host == logicalHost {
                // Legacy server redirected bare-IP back to https://<domain>/...; cache fallback.
                recordFallback(logicalHost)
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

/// Strips `Authorization` and `X-Gizlet-Device` whenever a request redirects to a different origin.
final class GizletRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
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
        do {
            let (body, response) = try await data(for: candidate.ipRequest)
            let result = mirrorIP.finalizeResponse(
                response, ip: candidate.ip, originalURL: candidate.originalURL, logicalHost: candidate.logicalHost
            )
            if result.retryDomain {
                return try await data(for: request)
            }
            return (body, result.response)
        } catch let error as URLError where error.code != .cancelled {
            mirrorIP.recordFallback(candidate.logicalHost)
            return try await data(for: request)
        }
    }

    public func gizletBytes(for request: URLRequest, mirrorIP: GizletMirrorIP = .shared) async throws -> (URLSession.AsyncBytes, URLResponse) {
        guard let candidate = mirrorIP.candidateRequest(for: request) else {
            return try await bytes(for: request)
        }
        do {
            let (stream, response) = try await bytes(for: candidate.ipRequest)
            let result = mirrorIP.finalizeResponse(
                response, ip: candidate.ip, originalURL: candidate.originalURL, logicalHost: candidate.logicalHost
            )
            if result.retryDomain {
                return try await bytes(for: request)
            }
            return (stream, result.response)
        } catch let error as URLError where error.code != .cancelled {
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
        guard let candidate = mirrorIP.candidateRequest(for: request) else {
            return try await upload(for: request, from: bodyData, delegate: delegate)
        }
        do {
            let (body, response) = try await upload(for: candidate.ipRequest, from: bodyData, delegate: delegate)
            let result = mirrorIP.finalizeResponse(
                response, ip: candidate.ip, originalURL: candidate.originalURL, logicalHost: candidate.logicalHost
            )
            if result.retryDomain {
                return try await upload(for: request, from: bodyData, delegate: delegate)
            }
            return (body, result.response)
        } catch let error as URLError where error.code != .cancelled {
            mirrorIP.recordFallback(candidate.logicalHost)
            return try await upload(for: request, from: bodyData, delegate: delegate)
        }
    }
}
