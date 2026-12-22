import Foundation
import Testing
@testable import GizletCore

private final class MirrorIPStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    private static let lock = NSLock()
    nonisolated(unsafe) static var recordedRequests: [URLRequest] = []

    static func reset(handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        recordedRequests = []
        self.handler = handler
        lock.unlock()
    }

    static func requests() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let current = Self.handler
        Self.lock.unlock()
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try current(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct GizletMirrorIPTests {
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MirrorIPStubProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func officialMirrorUsesIPWithoutHostOverrideAndRestoresLogicalURL() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        MirrorIPStubProtocol.reset { request in
            #expect(request.url?.absoluteString == "https://203.0.113.10/api/v1/os/releases/latest")
            #expect(request.value(forHTTPHeaderField: "Host") == nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, Data(#"{"ok":true}"#.utf8))
        }
        let session = makeSession()
        let req = URLRequest(url: URL(string: "https://gizlet.cc/api/v1/os/releases/latest")!)
        let (data, response) = try await session.gizletData(for: req, mirrorIP: mirrorIP)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        #expect(http.url?.absoluteString == "https://gizlet.cc/api/v1/os/releases/latest")
        #expect(String(decoding: data, as: UTF8.self) == #"{"ok":true}"#)
        #expect(MirrorIPStubProtocol.requests().count == 1)
    }

    @Test func primarySiteAndCDNStayOnDomain() async throws {
        nonisolated(unsafe) var resolved = 0
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in
                resolved += 1
                return ["203.0.113.10"]
            },
            proxyDetector: { _ in false }
        )
        MirrorIPStubProtocol.reset { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
        }
        let session = makeSession()
        _ = try await session.gizletData(for: URLRequest(url: URL(string: "https://gizlet.io/api/v1/os/releases/latest")!), mirrorIP: mirrorIP)
        _ = try await session.gizletData(for: URLRequest(url: URL(string: "https://dl.gizway.com/assets/releases/v1.0.0/card.img.gz")!), mirrorIP: mirrorIP)
        #expect(resolved == 0)
        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["gizlet.io", "dl.gizway.com"])
    }

    @Test func tlsErrorFallsBackToDomainAndCachesForTenMinutes() async throws {
        let nowBox = LockBox(Date(timeIntervalSince1970: 1_800_000_000))
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false },
            clock: { nowBox.get() }
        )
        MirrorIPStubProtocol.reset { request in
            if request.url?.host == "203.0.113.10" {
                throw URLError(.serverCertificateUntrusted)
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("ok".utf8))
        }
        let session = makeSession()
        let req = URLRequest(url: URL(string: "https://gizlet.cc/api/v1/featured")!)

        let (_, first) = try await session.gizletData(for: req, mirrorIP: mirrorIP)
        #expect((first as? HTTPURLResponse)?.statusCode == 200)
        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["203.0.113.10", "gizlet.cc"])

        nowBox.set(nowBox.get().addingTimeInterval(5 * 60))
        _ = try await session.gizletData(for: req, mirrorIP: mirrorIP)
        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["203.0.113.10", "gizlet.cc", "gizlet.cc"])

        nowBox.set(nowBox.get().addingTimeInterval(6 * 60))
        _ = try await session.gizletData(for: req, mirrorIP: mirrorIP)
        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["203.0.113.10", "gizlet.cc", "gizlet.cc", "203.0.113.10", "gizlet.cc"])
    }

    @Test func httpErrorFallsBackToDomainAndCaches() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        MirrorIPStubProtocol.reset { request in
            let code = request.url?.host == "203.0.113.10" ? 421 : 200
            return (HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
        }
        let session = makeSession()
        let (_, response) = try await session.gizletData(
            for: URLRequest(url: URL(string: "https://gizlet.cc/api/v1/os/releases/latest")!),
            mirrorIP: mirrorIP
        )
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["203.0.113.10", "gizlet.cc"])
        #expect(mirrorIP.isFallenBack("gizlet.cc"))
    }

    @Test func proxyOrIPv6OnlyUsesDomain() async throws {
        let proxied = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in true }
        )
        let ipv6Only = GizletMirrorIP(
            resolver: { _ in [] },
            proxyDetector: { _ in false }
        )
        MirrorIPStubProtocol.reset { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
        }
        let session = makeSession()
        let req = URLRequest(url: URL(string: "https://gizlet.cc/api/v1/os/releases/latest")!)
        _ = try await session.gizletData(for: req, mirrorIP: proxied)
        _ = try await session.gizletData(for: req, mirrorIP: ipv6Only)
        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["gizlet.cc", "gizlet.cc"])
        #expect(ipv6Only.isFallenBack("gizlet.cc"))
    }

    @Test func downloadRedirectPreservesHeaderAndFinalCDNURL() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        MirrorIPStubProtocol.reset { request in
            #expect(request.url?.host == "203.0.113.10")
            #expect(request.value(forHTTPHeaderField: "X-Gizlet-Download-Redirect") == "1")
            let cdnURL = URL(string: "https://dl.gizway.com/assets/releases/v1.0.0/manifest.json")!
            return (HTTPURLResponse(url: cdnURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("{}".utf8))
        }
        let session = makeSession()
        let dlReq = URLRequest(gizletDownload: URL(string: "https://gizlet.cc/assets/releases/v1.0.0/manifest.json")!)
        let (_, response) = try await session.gizletData(for: dlReq, mirrorIP: mirrorIP)
        #expect((response as? HTTPURLResponse)?.url?.host == "dl.gizway.com")
    }

    @Test func authenticatedAndNonIdempotentRequestsStayOnDomain() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        MirrorIPStubProtocol.reset { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data())
        }
        let session = makeSession()

        var authGet = URLRequest(url: URL(string: "https://gizlet.cc/api/v1/me")!)
        authGet.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        _ = try await session.gizletData(for: authGet, mirrorIP: mirrorIP)

        var postReq = URLRequest(url: URL(string: "https://gizlet.cc/api/v1/gateways")!)
        postReq.httpMethod = "POST"
        postReq.httpBody = Data(#"{"name":"home"}"#.utf8)
        _ = try await session.gizletData(for: postReq, mirrorIP: mirrorIP)

        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["gizlet.cc", "gizlet.cc"])
    }

    @Test func redirectBackToLogicalDomainRetriesOriginalRequestOnDomain() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        MirrorIPStubProtocol.reset { request in
            if request.url?.host == "203.0.113.10" {
                let redirect = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 301,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": "https://gizlet.cc/api/v1/featured"]
                )!
                return (redirect, Data())
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data("ok".utf8))
        }
        let session = makeSession()
        var req = URLRequest(url: URL(string: "https://gizlet.cc/api/v1/featured")!)
        req.setValue("dev-123", forHTTPHeaderField: "X-Gizlet-Device")
        let (data, response) = try await session.gizletData(for: req, mirrorIP: mirrorIP)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "ok")
        #expect(MirrorIPStubProtocol.requests().map { $0.url?.host } == ["203.0.113.10", "gizlet.cc"])
        #expect(MirrorIPStubProtocol.requests()[1].value(forHTTPHeaderField: "X-Gizlet-Device") == "dev-123")
        #expect(mirrorIP.isFallenBack("gizlet.cc"))
    }

    @Test func certificateRejectionFallsBackButCallerCancellationDoesNot() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        let delegate = GizletRedirectDelegate(
            directIP: (mirrorIP: mirrorIP, logicalHost: "gizlet.cc")
        )
        #expect(!delegate.didRejectCertificate)
        #expect(!GizletRedirectDelegate.shouldFallback(error: URLError(.cancelled), didRejectCertificate: false, taskCancelled: false))
        #expect(GizletRedirectDelegate.shouldFallback(error: URLError(.timedOut), didRejectCertificate: false, taskCancelled: false))

        delegate.markCertificateRejected()
        #expect(delegate.didRejectCertificate)
        #expect(mirrorIP.isFallenBack("gizlet.cc"))
        #expect(GizletRedirectDelegate.shouldFallback(error: URLError(.cancelled), didRejectCertificate: true, taskCancelled: false))
        #expect(!GizletRedirectDelegate.shouldFallback(error: URLError(.cancelled), didRejectCertificate: true, taskCancelled: true))
    }

    @Test func perTaskDelegateInterceptsDomainRedirectAndRecordsFallbackOnInjectedSession() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        let delegate = GizletRedirectDelegate(
            directIP: (mirrorIP: mirrorIP, logicalHost: "gizlet.cc")
        )
        let session = makeSession()
        let task = session.dataTask(with: URL(string: "https://203.0.113.10/api/v1/featured")!)
        let redirect = HTTPURLResponse(
            url: URL(string: "https://203.0.113.10/api/v1/featured")!,
            statusCode: 301,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": "https://gizlet.cc/api/v1/featured"]
        )!
        var nextReq = URLRequest(url: URL(string: "https://gizlet.cc/api/v1/featured")!)
        nextReq.setValue("dev-123", forHTTPHeaderField: "X-Gizlet-Device")

        var intercepted: URLRequest? = nextReq
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: nextReq) { result in
            intercepted = result
        }
        #expect(intercepted == nil)
        #expect(mirrorIP.isFallenBack("gizlet.cc"))

        // Cross-origin redirect to CDN strips sensitive headers.
        let cdnReq = URLRequest(url: URL(string: "https://dl.gizway.com/assets/file.bin")!)
        var cdnWithHeaders = cdnReq
        cdnWithHeaders.setValue("Bearer tok", forHTTPHeaderField: "Authorization")
        cdnWithHeaders.setValue("dev-123", forHTTPHeaderField: "X-Gizlet-Device")
        var forwarded: URLRequest?
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: cdnWithHeaders) { result in
            forwarded = result
        }
        #expect(forwarded?.url?.host == "dl.gizway.com")
        #expect(forwarded?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(forwarded?.value(forHTTPHeaderField: "X-Gizlet-Device") == nil)
    }

    @Test func directSessionsIsolateConnectionPoolsPerLogicalHost() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        let base = makeSession()
        let ccSession = mirrorIP.directSession(for: base, logicalHost: "gizlet.cc")
        let ccSessionAgain = mirrorIP.directSession(for: base, logicalHost: "GIZLET.CC")
        let jpSession = mirrorIP.directSession(for: base, logicalHost: "jp.gizlet.cc")

        #expect(ccSession !== base)
        #expect(ccSession === ccSessionAgain)
        #expect(ccSession !== jpSession)
        mirrorIP.clearCache()
    }

    @Test func midBodyStreamingFailureRecordsDomainFallback() async throws {
        let mirrorIP = GizletMirrorIP(
            resolver: { _ in ["203.0.113.10"] },
            proxyDetector: { _ in false }
        )
        let delegate = GizletRedirectDelegate(
            directIP: (mirrorIP: mirrorIP, logicalHost: "gizlet.cc")
        )
        let session = makeSession()
        let task = session.dataTask(with: URL(string: "https://203.0.113.10/assets/releases/v1.0.0/card.img.gz")!)

        // Caller cancellation must not poison the fallback cache.
        delegate.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        #expect(!mirrorIP.isFallenBack("gizlet.cc"))

        // Connection reset mid-body records fallback so Downloader's next retry switches to domain.
        delegate.urlSession(session, task: task, didCompleteWithError: URLError(.networkConnectionLost))
        #expect(mirrorIP.isFallenBack("gizlet.cc"))
    }
}

private final class LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ next: T) { lock.lock(); value = next; lock.unlock() }
}
