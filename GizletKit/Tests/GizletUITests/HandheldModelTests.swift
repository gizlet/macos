import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

private final class HandheldStubURLProtocol: URLProtocol {
    enum Outcome: Sendable {
        case response(Int, Data)
        case error(URLError)
        /// Sends `firstChunk`, signals `onFirstChunk`, then waits for `gate` or cancellation before sending `rest`.
        case paused(Int, Data, Data, @Sendable () -> Void, DispatchSemaphore)
    }

    typealias Handler = @Sendable (URLRequest) -> Outcome
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    private static let lock = NSLock()
    private let cancelLock = NSLock()
    private var cancelled = false

    static func serve(_ host: String, _ handler: @escaping Handler) -> URLSession {
        lock.withLock { handlers[host] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HandheldStubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        let handler = Self.lock.withLock { Self.handlers[host] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let req = request
        DispatchQueue.global().async {
            switch handler(req) {
            case .error(let err):
                self.client?.urlProtocol(self, didFailWithError: err)
            case .response(let status, let data):
                let response = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Length": "\(data.count)"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty {
                    self.client?.urlProtocol(self, didLoad: data)
                }
                self.client?.urlProtocolDidFinishLoading(self)
            case .paused(let status, let first, let rest, let onFirstChunk, let gate):
                let total = first.count + rest.count
                let response = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Length": "\(total)"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !first.isEmpty {
                    self.client?.urlProtocol(self, didLoad: first)
                }
                onFirstChunk()
                _ = gate.wait(timeout: .now() + .seconds(10))
                let wasCancelled = self.cancelLock.withLock { self.cancelled }
                if wasCancelled {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                    return
                }
                if !rest.isEmpty {
                    self.client?.urlProtocol(self, didLoad: rest)
                }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        cancelLock.withLock { cancelled = true }
    }
}

@MainActor
private func makeMirrorModel(root: DataRoot, host: String) -> AppModel {
    setenv("GIZLET_MIRROR", "https://\(host)", 1)
    defer { unsetenv("GIZLET_MIRROR") }
    let model = AppModel(root: root)
    model.update { $0.language = .english }
    return model
}

private func waitForHandheldState(_ timeout: Duration = .seconds(10), condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(15))
    }
    return await condition()
}

@Suite(.serialized) @MainActor struct HandheldModelTests {
    @Test func downloadSurfacesStagesAndPrefetchesSharedRuntimesBeforeFinishing() async throws {
        let root = try scratchRoot()
        let staging = root.url.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let runtimeID = "io.gizlet.runtime.westonpack"
        let runtimeRepo = "github.com/gizlet/runtime-westonpack"
        let runtimeURL = try handheldGZL(id: runtimeID, name: "Westonpack", version: "1.0.0",
                                         kind: "runtime", rootfs: "rootfs.sqfs", in: staging)
        let runtimeData = try Data(contentsOf: runtimeURL)
        let runtimeSHA = GizletCore.sha256(of: runtimeData)

        let appID = "io.gizlet.desktop"
        let appRepo = "github.com/gizlet/desktop"
        let appURL = try handheldGZL(id: appID, name: "Gizlet Desktop", version: "1.2.0",
                                     kind: "app", runner: runtimeRepo, payload: "app.bin", in: staging)
        let appData = try Data(contentsOf: appURL)
        let appSHA = GizletCore.sha256(of: appData)

        try FavoriteGizlets(root: root).save(FavoriteGizlet(repo: appRepo, name: "Gizlet Desktop", channel: .stable, handheld: true), for: appID)
        let host = "hhstage\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8)).test"
        let model = makeMirrorModel(root: root, host: host)
        let handheld = model.handheldModel!

        let offerJSON = Data("""
            {"repo":"\(appRepo)","repository_id":101,"id":"\(appID)","name":"Gizlet Desktop","kind":"app",
             "version":"1.2.0","tag":"v1.2.0",
             "package":{"file":"desktop.gzl","target":"aarch64-unknown-linux-gnu","tier":"lite",
                        "size":\(appData.count),"sha256":"\(appSHA)","url":"https://\(host)/dl/desktop.gzl"},
             "runtimes":[{"id":"\(runtimeID)","repo":"\(runtimeRepo)","repository_id":202,"version":"1.0.0",
                          "channel":"stable","size":\(runtimeData.count),"sha256":"\(runtimeSHA)",
                          "url":"https://\(host)/dl/westonpack.gzl"}]}
            """.utf8)

        let runtimeGate = DispatchSemaphore(value: 0)
        let runtimeStarted = DispatchSemaphore(value: 0)
        let splitAt = runtimeData.count / 2

        handheld.session = HandheldStubURLProtocol.serve(host) { req in
            switch req.url?.path {
            case "/api/v1/gizlets/\(appRepo)/install":
                return .response(200, offerJSON)
            case "/dl/desktop.gzl":
                return .response(200, appData)
            case "/dl/westonpack.gzl":
                return .paused(200, Data(runtimeData.prefix(splitAt)), Data(runtimeData.dropFirst(splitAt)),
                               { runtimeStarted.signal() }, runtimeGate)
            default:
                return .response(404, Data(#"{"error":{"code":"not_found","message":"missing"}}"#.utf8))
            }
        }

        model.update { $0.favorites = [appID] }

        handheld.start(appID)

        // Wait until the download enters the shared-runtime prefetch phase while paused mid-stream.
        let sawRuntimeStage = await waitForHandheldState {
            handheld.transfers[appID]?.stage == .prefetchingRuntimes
        }
        #expect(sawRuntimeStage)
        #expect(handheld.packages[appID]?.version == "1.2.0")
        #expect(handheld.transfers[appID]?.detailName == "gizlet/runtime-westonpack")
        #expect(handheld.transfers[appID]?.progress.itemIndex == 1)
        #expect(handheld.transfers[appID]?.progress.itemCount == 1)
        #expect(model.storeDownloads.first(where: { $0.id == "handheld:\(appID)" })?.stage == .prefetchingRuntimes)

        runtimeGate.signal()

        let finished = await waitForHandheldState {
            handheld.transfers[appID] == nil && handheld.downloading[appID] == nil
        }
        #expect(finished)
        #expect(handheld.packages[appID]?.version == "1.2.0")
        #expect(handheld.packages[runtimeID]?.version == "1.0.0")
        #expect(handheld.errors[appID] == nil)
        #expect(handheld.runtimeErrors[appID] == nil)
        #expect(model.storeDownloads.isEmpty)
    }

    @Test func offlineAndTimeoutErrorsAreSurfacedAndRecoverOnRetry() async throws {
        let root = try scratchRoot()
        let staging = root.url.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let appID = "io.gizlet.timeoutapp"
        let appRepo = "github.com/gizlet/timeoutapp"
        let appURL = try handheldGZL(id: appID, name: "TimeoutApp", version: "1.0.0", in: staging)
        let appData = try Data(contentsOf: appURL)
        let appSHA = GizletCore.sha256(of: appData)

        try FavoriteGizlets(root: root).save(FavoriteGizlet(repo: appRepo, name: "TimeoutApp", channel: .stable, handheld: true), for: appID)
        let host = "hhtimeout\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8)).test"
        let model = makeMirrorModel(root: root, host: host)
        let handheld = model.handheldModel!

        let offerJSON = Data("""
            {"repo":"\(appRepo)","repository_id":102,"id":"\(appID)","name":"TimeoutApp","kind":"app",
             "version":"1.0.0","tag":"v1.0.0",
             "package":{"file":"timeoutapp.gzl","target":"aarch64-unknown-linux-gnu","tier":"lite",
                        "size":\(appData.count),"sha256":"\(appSHA)","url":"https://\(host)/dl/timeoutapp.gzl"}}
            """.utf8)

        final class ModeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var shouldFail = true
            func fail() -> Bool { lock.withLock { shouldFail } }
            func setFail(_ value: Bool) { lock.withLock { shouldFail = value } }
        }
        let mode = ModeBox()

        handheld.session = HandheldStubURLProtocol.serve(host) { req in
            if mode.fail() {
                return .error(URLError(.timedOut))
            }
            switch req.url?.path {
            case "/api/v1/gizlets/\(appRepo)/install":
                return .response(200, offerJSON)
            case "/dl/timeoutapp.gzl":
                return .response(200, appData)
            default:
                return .response(404, Data())
            }
        }

        model.update { $0.favorites = [appID] }

        handheld.start(appID)
        let failed = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.errors[appID] != nil
        }
        #expect(failed)
        #expect(handheld.packages[appID] == nil)
        #expect(handheld.errors[appID]?.isEmpty == false)
        #expect(launcherLog(root).contains("Could not download \(appID)'s handheld package"))

        // Explicit retry recovers and clears the error.
        mode.setFail(false)
        handheld.start(appID)
        let recovered = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.packages[appID]?.version == "1.0.0"
        }
        #expect(recovered)
        #expect(handheld.errors[appID] == nil)
        #expect(handheld.cancelled.isEmpty)
    }

    @Test func cancelMarksCancelledAndSkipsAutoRefreshUntilManualRetry() async throws {
        let root = try scratchRoot()
        let staging = root.url.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let appID = "io.gizlet.cancelapp"
        let appRepo = "github.com/gizlet/cancelapp"
        let appURL = try handheldGZL(id: appID, name: "CancelApp", version: "1.0.0", in: staging)
        let appData = try Data(contentsOf: appURL)
        let appSHA = GizletCore.sha256(of: appData)

        try FavoriteGizlets(root: root).save(FavoriteGizlet(repo: appRepo, name: "CancelApp", channel: .stable, handheld: true), for: appID)
        let host = "hhcancel\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8)).test"
        let model = makeMirrorModel(root: root, host: host)
        let handheld = model.handheldModel!

        let offerJSON = Data("""
            {"repo":"\(appRepo)","repository_id":103,"id":"\(appID)","name":"CancelApp","kind":"app",
             "version":"1.0.0","tag":"v1.0.0",
             "package":{"file":"cancelapp.gzl","target":"aarch64-unknown-linux-gnu","tier":"lite",
                        "size":\(appData.count),"sha256":"\(appSHA)","url":"https://\(host)/dl/cancelapp.gzl"}}
            """.utf8)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() -> Int { lock.withLock { value += 1; return value } }
            func get() -> Int { lock.withLock { value } }
        }
        let offerCalls = Counter()
        let gate = DispatchSemaphore(value: 0)
        let chunkArrived = DispatchSemaphore(value: 0)

        handheld.session = HandheldStubURLProtocol.serve(host) { req in
            switch req.url?.path {
            case "/api/v1/gizlets/\(appRepo)/install":
                _ = offerCalls.bump()
                return .response(200, offerJSON)
            case "/dl/cancelapp.gzl":
                if offerCalls.get() == 1 {
                    return .paused(200, Data(appData.prefix(64)), Data(appData.dropFirst(64)),
                                   { chunkArrived.signal() }, gate)
                }
                return .response(200, appData)
            default:
                return .response(404, Data())
            }
        }

        model.update { $0.favorites = [appID] }

        handheld.start(appID)
        let started = await waitForHandheldState { handheld.transfers[appID]?.stage == .downloading }
        #expect(started)

        handheld.cancel(appID)
        #expect(handheld.transfers[appID]?.stage == .cancelling)
        #expect(handheld.transfers[appID]?.progress.cancellable == false)
        gate.signal()

        let cancelledDone = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.cancelled.contains(appID)
        }
        #expect(cancelledDone)
        #expect(handheld.errors[appID] == nil)
        #expect(handheld.packages[appID] == nil)

        // Forced refresh must respect explicit user cancellation.
        let callsBeforeRefresh = offerCalls.get()
        handheld.refresh(force: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(offerCalls.get() == callsBeforeRefresh)
        #expect(handheld.downloading[appID] == nil)

        // Manual start clears cancelled and completes.
        handheld.start(appID)
        let recovered = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.packages[appID]?.version == "1.0.0"
        }
        #expect(recovered)
        #expect(!handheld.cancelled.contains(appID))
    }

    @Test func runtimePrefetchFailureKeepsMainPackageReadyAndRetriesOnlyRuntime() async throws {
        let root = try scratchRoot()
        let staging = root.url.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let runtimeID = "io.gizlet.runtime.shared"
        let runtimeRepo = "github.com/gizlet/runtime-shared"
        let runtimeURL = try handheldGZL(id: runtimeID, name: "SharedRT", version: "1.0.0",
                                         kind: "runtime", rootfs: "rt.sqfs", in: staging)
        let runtimeData = try Data(contentsOf: runtimeURL)
        let runtimeSHA = GizletCore.sha256(of: runtimeData)

        let appID = "io.gizlet.rtapp"
        let appRepo = "github.com/gizlet/rtapp"
        let appURL = try handheldGZL(id: appID, name: "RTApp", version: "2.0.0",
                                     kind: "app", runner: runtimeRepo, payload: "app.bin", in: staging)
        let appData = try Data(contentsOf: appURL)
        let appSHA = GizletCore.sha256(of: appData)

        try FavoriteGizlets(root: root).save(FavoriteGizlet(repo: appRepo, name: "RTApp", channel: .stable, handheld: true), for: appID)
        let host = "hhrtfail\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8)).test"
        let model = makeMirrorModel(root: root, host: host)
        let handheld = model.handheldModel!

        let offerJSON = Data("""
            {"repo":"\(appRepo)","repository_id":104,"id":"\(appID)","name":"RTApp","kind":"app",
             "version":"2.0.0","tag":"v2.0.0",
             "package":{"file":"rtapp.gzl","target":"aarch64-unknown-linux-gnu","tier":"lite",
                        "size":\(appData.count),"sha256":"\(appSHA)","url":"https://\(host)/dl/rtapp.gzl"},
             "runtimes":[{"id":"\(runtimeID)","repo":"\(runtimeRepo)","repository_id":204,"version":"1.0.0",
                          "channel":"stable","size":\(runtimeData.count),"sha256":"\(runtimeSHA)",
                          "url":"https://\(host)/dl/sharedrt.gzl"}]}
            """.utf8)

        final class StubState: @unchecked Sendable {
            private let lock = NSLock()
            var failRuntime = true
            var appDownloads = 0
            func recordAppDownload() { lock.withLock { appDownloads += 1 } }
            func getAppDownloads() -> Int { lock.withLock { appDownloads } }
            func shouldFailRuntime() -> Bool { lock.withLock { failRuntime } }
            func setFailRuntime(_ v: Bool) { lock.withLock { failRuntime = v } }
        }
        let state = StubState()

        handheld.session = HandheldStubURLProtocol.serve(host) { req in
            switch req.url?.path {
            case "/api/v1/gizlets/\(appRepo)/install":
                return .response(200, offerJSON)
            case "/dl/rtapp.gzl":
                state.recordAppDownload()
                return .response(200, appData)
            case "/dl/sharedrt.gzl":
                if state.shouldFailRuntime() {
                    return .response(503, Data())
                }
                return .response(200, runtimeData)
            default:
                return .response(404, Data())
            }
        }

        model.update { $0.favorites = [appID] }

        handheld.start(appID)
        let firstDone = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.packages[appID]?.version == "2.0.0"
        }
        #expect(firstDone)
        #expect(handheld.errors[appID] == nil)
        #expect(handheld.runtimeErrors[appID]?.contains("503") == true)
        #expect(handheld.packages[runtimeID] == nil)
        #expect(state.getAppDownloads() == 1)

        // Retry skips re-downloading the already cached main package and fetches only the missing runtime.
        state.setFailRuntime(false)
        handheld.start(appID)
        let retryDone = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.packages[runtimeID]?.version == "1.0.0"
        }
        #expect(retryDone)
        #expect(handheld.runtimeErrors[appID] == nil)
        #expect(state.getAppDownloads() == 1)
    }

    @Test func cancellingOneSharedRuntimeWaiterUnblocksItWhileKeepingOtherWaiterAlive() async throws {
        let root = try scratchRoot()
        let staging = root.url.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let runtimeID = "io.gizlet.runtime.sharedcancel"
        let runtimeRepo = "github.com/gizlet/runtime-sharedcancel"
        let runtimeURL = try handheldGZL(id: runtimeID, name: "SharedCancelRT", version: "1.0.0",
                                         kind: "runtime", rootfs: "rt.sqfs", in: staging)
        let runtimeData = try Data(contentsOf: runtimeURL)
        let runtimeSHA = GizletCore.sha256(of: runtimeData)

        let appAID = "io.gizlet.shareda"
        let appARepo = "github.com/gizlet/shareda"
        let appAURL = try handheldGZL(id: appAID, name: "SharedA", version: "1.0.0",
                                      kind: "app", runner: runtimeRepo, payload: "a.bin", in: staging)
        let appAData = try Data(contentsOf: appAURL)
        let appASHA = GizletCore.sha256(of: appAData)

        let appBID = "io.gizlet.sharedb"
        let appBRepo = "github.com/gizlet/sharedb"
        let appBURL = try handheldGZL(id: appBID, name: "SharedB", version: "1.0.0",
                                      kind: "app", runner: runtimeRepo, payload: "b.bin", in: staging)
        let appBData = try Data(contentsOf: appBURL)
        let appBSHA = GizletCore.sha256(of: appBData)

        try FavoriteGizlets(root: root).save(FavoriteGizlet(repo: appARepo, name: "SharedA", channel: .stable, handheld: true), for: appAID)
        try FavoriteGizlets(root: root).save(FavoriteGizlet(repo: appBRepo, name: "SharedB", channel: .stable, handheld: true), for: appBID)
        let host = "hhshared\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8)).test"
        let model = makeMirrorModel(root: root, host: host)
        let handheld = model.handheldModel!

        func offerJSON(id: String, repo: String, name: String, data: Data, sha: String, path: String) -> Data {
            Data("""
                {"repo":"\(repo)","repository_id":301,"id":"\(id)","name":"\(name)","kind":"app",
                 "version":"1.0.0","tag":"v1.0.0",
                 "package":{"file":"\(name).gzl","target":"aarch64-unknown-linux-gnu","tier":"lite",
                            "size":\(data.count),"sha256":"\(sha)","url":"https://\(host)\(path)"},
                 "runtimes":[{"id":"\(runtimeID)","repo":"\(runtimeRepo)","repository_id":302,"version":"1.0.0",
                              "channel":"stable","size":\(runtimeData.count),"sha256":"\(runtimeSHA)",
                              "url":"https://\(host)/dl/sharedcancel.gzl"}]}
                """.utf8)
        }
        let offerA = offerJSON(id: appAID, repo: appARepo, name: "SharedA", data: appAData, sha: appASHA, path: "/dl/a.gzl")
        let offerB = offerJSON(id: appBID, repo: appBRepo, name: "SharedB", data: appBData, sha: appBSHA, path: "/dl/b.gzl")

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() -> Int { lock.withLock { value += 1; return value } }
            func get() -> Int { lock.withLock { value } }
        }
        let runtimeFetches = Counter()
        let runtimeGate = DispatchSemaphore(value: 0)
        let runtimeStarted = DispatchSemaphore(value: 0)
        let splitAt = runtimeData.count / 2

        handheld.session = HandheldStubURLProtocol.serve(host) { req in
            switch req.url?.path {
            case "/api/v1/gizlets/\(appARepo)/install": return .response(200, offerA)
            case "/api/v1/gizlets/\(appBRepo)/install": return .response(200, offerB)
            case "/dl/a.gzl": return .response(200, appAData)
            case "/dl/b.gzl": return .response(200, appBData)
            case "/dl/sharedcancel.gzl":
                _ = runtimeFetches.bump()
                return .paused(200, Data(runtimeData.prefix(splitAt)), Data(runtimeData.dropFirst(splitAt)),
                               { runtimeStarted.signal() }, runtimeGate)
            default:
                return .response(404, Data())
            }
        }

        model.update { $0.favorites = [appAID, appBID] }

        handheld.start(appAID)
        handheld.start(appBID)

        let bothPrefetching = await waitForHandheldState {
            handheld.transfers[appAID]?.stage == .prefetchingRuntimes
                && handheld.transfers[appBID]?.stage == .prefetchingRuntimes
        }
        #expect(bothPrefetching)
        #expect(runtimeFetches.get() == 1)

        // Cancelling App A must unblock App A immediately while runtimeGate is STILL held and App B stays active.
        handheld.cancel(appAID)
        let appACancelledQuickly = await waitForHandheldState(.seconds(2)) {
            handheld.transfers[appAID] == nil && handheld.downloading[appAID] == nil && handheld.cancelled.contains(appAID)
        }
        #expect(appACancelledQuickly)
        #expect(handheld.transfers[appBID]?.stage == .prefetchingRuntimes)

        // Release the shared runtime download: App B finishes and caches the runtime without restarting a second fetch.
        runtimeGate.signal()
        let appBFinished = await waitForHandheldState {
            handheld.transfers[appBID] == nil && handheld.downloading[appBID] == nil
        }
        #expect(appBFinished)
        #expect(handheld.packages[runtimeID]?.version == "1.0.0")
        #expect(handheld.runtimeErrors[appBID] == nil)
        #expect(runtimeFetches.get() == 1)
    }

    @Test func cancellingUpdateOfAlreadyCachedPackageRecordsCancelledAndSkipsAutoRefresh() async throws {
        let root = try scratchRoot()
        let staging = root.url.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let appID = "io.gizlet.updatecancel"
        let appRepo = "github.com/gizlet/updatecancel"
        let v1URL = try handheldGZL(id: appID, name: "UpdateCancel", version: "1.0.0", in: staging)
        let v1Data = try Data(contentsOf: v1URL)
        let v1SHA = GizletCore.sha256(of: v1Data)
        let v2URL = try handheldGZL(id: appID, name: "UpdateCancel", version: "2.0.0", in: staging)
        let v2Data = try Data(contentsOf: v2URL)
        let v2SHA = GizletCore.sha256(of: v2Data)

        try FavoriteGizlets(root: root).save(FavoriteGizlet(repo: appRepo, name: "UpdateCancel", channel: .stable, handheld: true), for: appID)
        let host = "hhupcancel\(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8)).test"
        let model = makeMirrorModel(root: root, host: host)
        let handheld = model.handheldModel!

        let offerV1 = Data("""
            {"repo":"\(appRepo)","repository_id":401,"id":"\(appID)","name":"UpdateCancel","kind":"app",
             "version":"1.0.0","tag":"v1.0.0",
             "package":{"file":"updatecancel-1.0.0.gzl","target":"aarch64-unknown-linux-gnu","tier":"lite",
                        "size":\(v1Data.count),"sha256":"\(v1SHA)","url":"https://\(host)/dl/v1.gzl"}}
            """.utf8)
        let offerV2 = Data("""
            {"repo":"\(appRepo)","repository_id":401,"id":"\(appID)","name":"UpdateCancel","kind":"app",
             "version":"2.0.0","tag":"v2.0.0",
             "package":{"file":"updatecancel-2.0.0.gzl","target":"aarch64-unknown-linux-gnu","tier":"lite",
                        "size":\(v2Data.count),"sha256":"\(v2SHA)","url":"https://\(host)/dl/v2.gzl"}}
            """.utf8)

        final class VersionStub: @unchecked Sendable {
            private let lock = NSLock()
            var serveV2 = false
            var offerRequests = 0
            func isV2() -> Bool { lock.withLock { serveV2 } }
            func enableV2() { lock.withLock { serveV2 = true } }
            func bumpOffers() -> Int { lock.withLock { offerRequests += 1; return offerRequests } }
            func getOffers() -> Int { lock.withLock { offerRequests } }
        }
        let stub = VersionStub()
        let v2Gate = DispatchSemaphore(value: 0)
        let v2Chunk = DispatchSemaphore(value: 0)

        handheld.session = HandheldStubURLProtocol.serve(host) { req in
            switch req.url?.path {
            case "/api/v1/gizlets/\(appRepo)/install":
                _ = stub.bumpOffers()
                return .response(200, stub.isV2() ? offerV2 : offerV1)
            case "/dl/v1.gzl":
                return .response(200, v1Data)
            case "/dl/v2.gzl":
                return .paused(200, Data(v2Data.prefix(64)), Data(v2Data.dropFirst(64)),
                               { v2Chunk.signal() }, v2Gate)
            default:
                return .response(404, Data())
            }
        }

        model.update { $0.favorites = [appID] }

        // First download caches v1.0.0.
        handheld.start(appID)
        let v1Ready = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.packages[appID]?.version == "1.0.0"
        }
        #expect(v1Ready)

        // Now Store offers v2.0.0; start updating and cancel mid-download.
        stub.enableV2()
        handheld.start(appID)
        let v2Started = await waitForHandheldState { handheld.transfers[appID]?.stage == .downloading }
        #expect(v2Started)

        handheld.cancel(appID)
        v2Gate.signal()

        let cancelledUpdate = await waitForHandheldState {
            handheld.downloading[appID] == nil && handheld.cancelled.contains(appID)
        }
        #expect(cancelledUpdate)
        // Cached v1.0.0 stays usable, and forced refresh must not auto-restart v2.0.0.
        #expect(handheld.packages[appID]?.version == "1.0.0")
        let offersBeforeRefresh = stub.getOffers()
        handheld.refresh(force: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(stub.getOffers() == offersBeforeRefresh)
        #expect(handheld.downloading[appID] == nil)
    }

    @Test func inspectReportsMonotonicProgress() throws {
        let root = try scratchRoot()
        let url = try handheldGZL(id: "io.gizlet.verifyprog", name: "VerifyProg", version: "1.0.0", in: root.url)
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var values: [Double] = []
            func append(_ v: Double) { lock.withLock { values.append(v) } }
        }
        let collector = Collector()
        _ = try HandheldPackage.inspect(url, for: .r36, expectedID: "io.gizlet.verifyprog") { value in
            collector.append(value)
        }
        #expect(!collector.values.isEmpty)
        #expect(collector.values.last == 1.0)
        for pair in zip(collector.values, collector.values.dropFirst()) {
            #expect(pair.1 >= pair.0)
        }
    }

    @Test func localizedStringsCoverAllFourLanguages() {
        let languages: [ProfileSettings.Language] = [.english, .chinese, .japanese, .traditionalChinese]
        let errors: [Error] = [
            DownloadError.timedOut,
            URLError(.timedOut),
            URLError(.notConnectedToInternet),
            URLError(.networkConnectionLost),
        ]
        for err in errors {
            let texts = languages.map { Localizer(language: $0).describe(err) }
            #expect(texts.allSatisfy { !$0.isEmpty })
            #expect(Set(texts).count == 4)
        }
        let stages: [StoreDownloadStage] = [.preparing, .downloading, .verifying, .prefetchingRuntimes, .installing, .cancelling]
        for stage in stages {
            let texts = languages.map { Localizer(language: $0).handheldStageTitle(stage, detailName: "westonpack") }
            #expect(texts.allSatisfy { !$0.isEmpty })
            // English, Chinese, and Japanese must all be distinct (zh-CN and zh-TW share identical characters for "正在取消…").
            #expect(Set([texts[0], texts[1], texts[2]]).count == 3)
        }
    }
}
