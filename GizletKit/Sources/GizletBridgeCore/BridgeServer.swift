import CryptoKit
import Darwin
import Foundation

/// Local-only (`127.0.0.1:<port>` or `AF_UNIX` socket) HTTP/1.1 + RFC 6455
/// WebSocket server with zero third-party package dependencies.
public final class BridgeServer: @unchecked Sendable {
    public enum BindAddress: Equatable, Sendable {
        case loopback(port: UInt16)
        case unixSocket(path: String)
    }

    private let bindAddress: BindAddress
    private let controller: BridgeController
    public let authToken: String
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var activeWebSockets: [UUID: WebSocketConnection] = [:]
    private let acceptQueue = DispatchQueue(label: "io.gizlet.bridge.accept")
    private let clientQueue = DispatchQueue(label: "io.gizlet.bridge.clients", attributes: .concurrent)
    public private(set) var boundPort: UInt16 = 0
    public private(set) var boundUnixPath: String?

    public init(bindAddress: BindAddress, controller: BridgeController, authToken: String? = nil) {
        self.bindAddress = bindAddress
        self.controller = controller
        let trimmed = authToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.authToken = trimmed.isEmpty ? Self.generateAuthToken() : trimmed
    }

    public static func generateAuthToken() -> String {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { raw in
            raw.map { String(format: "%02x", $0) }.joined()
        }
    }

    deinit {
        stop()
    }

    public func start() throws {
        let fd: Int32
        switch bindAddress {
        case .loopback(let port):
            fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw BridgeError.internalError("socket(AF_INET) failed: \(String(cString: strerror(errno)))")
            }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian) // 127.0.0.1 only
            let bindResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else {
                let err = String(cString: strerror(errno))
                Darwin.close(fd)
                throw BridgeError.internalError("bind(127.0.0.1:\(port)) failed: \(err)")
            }
            var actual = sockaddr_in()
            var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &actual) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    getsockname(fd, sa, &actualLen)
                }
            }
            boundPort = UInt16(bigEndian: actual.sin_port)

        case .unixSocket(let path):
            let utf8 = Array(path.utf8)
            var addr = sockaddr_un()
            let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
            guard utf8.count < maxLen else {
                throw BridgeError.badRequest("unix socket path exceeds \(maxLen - 1) bytes: \(path)")
            }
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { dst in
                for (i, byte) in utf8.enumerated() { dst[i] = byte }
                dst[utf8.count] = 0
            }
            var st = stat()
            if lstat(path, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFSOCK else {
                    throw BridgeError.conflict("refusing to replace non-socket path \(path)")
                }
                let probe = socket(AF_UNIX, SOCK_STREAM, 0)
                if probe >= 0 {
                    let live = withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.connect(probe, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                        }
                    }
                    Darwin.close(probe)
                    if live == 0 {
                        throw BridgeError.conflict("unix socket \(path) is already in use")
                    }
                }
                unlink(path)
            }
            fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw BridgeError.internalError("socket(AF_UNIX) failed: \(String(cString: strerror(errno)))")
            }
            let bindResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindResult == 0 else {
                let err = String(cString: strerror(errno))
                Darwin.close(fd)
                throw BridgeError.internalError("bind(\(path)) failed: \(err)")
            }
            chmod(path, 0o600)
            boundUnixPath = path
        }

        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard listen(fd, 32) == 0 else {
            let err = String(cString: strerror(errno))
            Darwin.close(fd)
            throw BridgeError.internalError("listen() failed: \(err)")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPending()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        lock.lock()
        listenFD = fd
        acceptSource = source
        lock.unlock()
        source.resume()
    }

    public func stop() {
        lock.lock()
        let source = acceptSource
        acceptSource = nil
        listenFD = -1
        let unixPath = boundUnixPath
        boundUnixPath = nil
        let sockets = Array(activeWebSockets.values)
        activeWebSockets.removeAll()
        lock.unlock()
        source?.cancel()
        for ws in sockets {
            ws.close()
        }
        if let unixPath {
            unlink(unixPath)
        }
    }

    private func acceptPending() {
        lock.lock()
        let fd = listenFD
        lock.unlock()
        guard fd >= 0 else { return }
        var addr = sockaddr_storage()
        var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let clientFD = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                accept(fd, sa, &len)
            }
        }
        guard clientFD >= 0 else { return }
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
        clientQueue.async { [weak self] in
            self?.handleClient(fd: clientFD)
        }
    }

    private struct HTTPRequest {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
        var body: Data
    }

    private func handleClient(fd: Int32) {
        guard let request = readHTTPRequest(fd: fd) else {
            Darwin.close(fd)
            return
        }

        // 1. Reject any browser Origin header (blocks cross-origin fetch/form CSRF and CSWSH).
        if request.headers["origin"] != nil {
            writeJSON(fd: fd, status: 403, object: ["error": "browser cross-origin requests are forbidden"])
            Darwin.close(fd)
            return
        }

        // 2. Reject non-loopback Host headers on TCP (blocks DNS rebinding).
        if case .loopback = bindAddress, let hostHeader = request.headers["host"], !Self.isLoopbackHostHeader(hostHeader) {
            writeJSON(fd: fd, status: 403, object: ["error": "invalid Host header"])
            Darwin.close(fd)
            return
        }

        // 3. Require per-run Bearer token authentication on every HTTP and WebSocket request.
        guard Self.isAuthorized(headers: request.headers, expectedToken: authToken) else {
            writeJSON(
                fd: fd,
                status: 401,
                extraHeaders: ["WWW-Authenticate": #"Bearer realm="GizletBridge""#],
                object: ["error": "missing or invalid Authorization bearer token"]
            )
            Darwin.close(fd)
            return
        }

        if request.method == "GET",
           request.path == "/stream/video",
           request.headers["upgrade"]?.lowercased() == "websocket",
           let wsKey = request.headers["sec-websocket-key"] {
            handleWebSocketVideo(fd: fd, request: request, wsKey: wsKey)
            return
        }

        // 4. Reject non-JSON Content-Type on POST mutations with a body (defense in depth against simple browser requests).
        if request.method == "POST", !request.body.isEmpty {
            let contentType = request.headers["content-type"]?
                .split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            guard contentType == "application/json" else {
                writeJSON(fd: fd, status: 415, object: ["error": "Content-Type must be application/json"])
                Darwin.close(fd)
                return
            }
        }

        let sem = DispatchSemaphore(value: 0)
        Task {
            defer {
                Darwin.close(fd)
                sem.signal()
            }
            await self.dispatchHTTP(fd: fd, request: request)
        }
        sem.wait()
    }

    private func dispatchHTTP(fd: Int32, request: HTTPRequest) async {
        do {
            switch (request.method, request.path) {
            case ("GET", "/health"):
                writeJSON(fd: fd, status: 200, object: controller.health())

            case ("GET", "/apps"):
                writeEncodable(fd: fd, status: 200, value: controller.listApps())

            case ("POST", "/apps/launch"):
                let req = try decodeJSON(BridgeLaunchRequest.self, from: request.body)
                let info = try await controller.launch(req)
                writeEncodable(fd: fd, status: 200, value: info)

            case ("POST", "/apps/stop"):
                let req = request.body.isEmpty
                    ? BridgeStopRequest(appId: nil, sessionId: nil, graceS: nil)
                    : try decodeJSON(BridgeStopRequest.self, from: request.body)
                let res = try await controller.stop(req)
                writeJSON(fd: fd, status: 200, object: res)

            case ("POST", "/capture/start"):
                let req = try decodeJSON(BridgeCaptureStartRequest.self, from: request.body)
                let res = try await controller.startCapture(req)
                writeJSON(fd: fd, status: 200, object: res)

            case ("POST", "/capture/stop"):
                let req = request.body.isEmpty
                    ? BridgeCaptureStopRequest(appId: nil)
                    : try decodeJSON(BridgeCaptureStopRequest.self, from: request.body)
                let summary = try await controller.stopCapture(req)
                writeEncodable(fd: fd, status: 200, value: summary)

            case ("POST", "/input/state"):
                let obj = try parseJSONObject(from: request.body)
                let res = try controller.setInputState(json: obj)
                writeJSON(fd: fd, status: 200, object: res)

            case ("POST", "/input/action"):
                let obj = try parseJSONObject(from: request.body)
                let res = try controller.triggerInputAction(json: obj)
                writeJSON(fd: fd, status: 200, object: res)

            case ("GET", "/stream/frame"):
                let session = try controller.sessionForStream(appId: request.query["app_id"])
                let width = request.query["width"].flatMap(Int.init)
                let height = request.query["height"].flatMap(Int.init)
                let qualityPct = request.query["quality"].flatMap(Double.init) ?? 80.0
                let quality = qualityPct > 1.0 ? qualityPct / 100.0 : qualityPct
                guard let frame = session.frameHub.latestJPEG(width: width, height: height, quality: quality) else {
                    writeJSON(fd: fd, status: 503, object: ["error": "no frame captured yet"])
                    return
                }
                if request.query["format"] == "json" {
                    writeJSON(fd: fd, status: 200, object: [
                        "seq": frame.seq,
                        "timestamp_ms": frame.timestampMs,
                        "width": frame.width,
                        "height": frame.height,
                        "jpeg_base64": frame.jpeg.base64EncodedString(),
                    ])
                } else {
                    writeHTTP(
                        fd: fd,
                        status: 200,
                        contentType: "image/jpeg",
                        extraHeaders: [
                            "X-Gizlet-Frame-Seq": String(frame.seq),
                            "X-Gizlet-Timestamp-Ms": String(frame.timestampMs),
                            "X-Gizlet-Width": String(frame.width),
                            "X-Gizlet-Height": String(frame.height),
                            "Cache-Control": "no-store",
                        ],
                        body: frame.jpeg
                    )
                }

            default:
                writeJSON(fd: fd, status: 404, object: ["error": "unknown endpoint \(request.method) \(request.path)"])
            }
        } catch let err as BridgeError {
            writeJSON(fd: fd, status: err.statusCode, object: ["error": err.localizedDescription])
        } catch {
            writeJSON(fd: fd, status: 500, object: ["error": error.localizedDescription])
        }
    }

    private func handleWebSocketVideo(fd: Int32, request: HTTPRequest, wsKey: String) {
        let session: BridgeController.ManagedSession
        do {
            session = try controller.sessionForStream(appId: request.query["app_id"])
        } catch let err as BridgeError {
            writeJSON(fd: fd, status: err.statusCode, object: ["error": err.localizedDescription])
            Darwin.close(fd)
            return
        } catch {
            writeJSON(fd: fd, status: 500, object: ["error": error.localizedDescription])
            Darwin.close(fd)
            return
        }

        let accept = Self.webSocketAcceptKey(for: wsKey)
        let handshake = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        guard Self.writeAll(fd: fd, data: Data(handshake.utf8)) else {
            Darwin.close(fd)
            return
        }

        let width = request.query["width"].flatMap(Int.init)
        let height = request.query["height"].flatMap(Int.init)
        let fps = request.query["fps"].flatMap(Int.init) ?? 15
        let qualityPct = request.query["quality"].flatMap(Double.init) ?? 80.0
        let quality = qualityPct > 1.0 ? qualityPct / 100.0 : qualityPct

        // Bound blocking socket writes so a stalled client drops quickly instead of
        // blocking FrameHub or session teardown.
        var sendTimeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))

        let connID = UUID()
        let connection = WebSocketConnection(fd: fd)
        lock.withLock {
            activeWebSockets[connID] = connection
        }

        let subId = session.frameHub.subscribe(
            width: width,
            height: height,
            fps: fps,
            quality: quality,
            onClose: {
                connection.close()
            }
        ) { frame in
            let wsFrame = Self.encodeWebSocketFrame(opcode: 0x02, payload: frame.webSocketPayload())
            connection.enqueue(frame: wsFrame)
        }

        // Keep reading and decoding RFC 6455 client frames until disconnect, close, or shutdown.
        var readBuffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !connection.isClosed {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                break
            }
            readBuffer.append(contentsOf: chunk[0..<n])
            var shouldClose = false
            while true {
                switch Self.decodeClientWebSocketFrame(from: &readBuffer) {
                case .incomplete:
                    break
                case .invalid:
                    shouldClose = true
                case .frame(let opcode, let payload):
                    if opcode == 0x08 {
                        let closePayload = payload.count >= 2 ? Data(payload.prefix(2)) : Data()
                        connection.enqueueControl(Self.encodeWebSocketFrame(opcode: 0x08, payload: closePayload))
                        shouldClose = true
                        break
                    } else if opcode == 0x09 {
                        connection.enqueueControl(Self.encodeWebSocketFrame(opcode: 0x0A, payload: payload))
                    }
                    continue
                }
                break
            }
            if shouldClose { break }
            if readBuffer.count > Self.maxClientWebSocketBufferBytes {
                break
            }
        }

        connection.close()
        session.frameHub.unsubscribe(subId)
        _ = lock.withLock {
            activeWebSockets.removeValue(forKey: connID)
        }
        connection.waitForWriterDrain()
        Darwin.close(fd)
    }

    static func isLoopbackHostHeader(_ rawHost: String) -> Bool {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        let hostOnly: String
        if trimmed.hasPrefix("[") {
            guard let closeBracket = trimmed.firstIndex(of: "]") else { return false }
            hostOnly = String(trimmed[...closeBracket])
        } else if let colon = trimmed.firstIndex(of: ":") {
            hostOnly = String(trimmed[..<colon])
        } else {
            hostOnly = trimmed
        }
        return hostOnly == "127.0.0.1" || hostOnly == "localhost" || hostOnly == "[::1]"
    }

    static func isAuthorized(headers: [String: String], expectedToken: String) -> Bool {
        guard let auth = headers["authorization"] else { return false }
        let parts = auth.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        let provided = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return constantTimeEqual(provided, expectedToken)
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(SHA256.hash(data: Data(lhs.utf8)))
        let b = Array(SHA256.hash(data: Data(rhs.utf8)))
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0 && lhs.utf8.count == rhs.utf8.count
    }

    enum DecodedClientWSFrame: Equatable {
        case incomplete
        case invalid
        case frame(opcode: UInt8, payload: Data)
    }

    private static let maxClientWebSocketFrameBytes = 64 * 1024
    private static let maxClientWebSocketBufferBytes = 128 * 1024

    /// Decodes one complete RFC 6455 client frame from `buffer`, unmasking its
    /// payload and removing consumed bytes.
    static func decodeClientWebSocketFrame(from buffer: inout Data) -> DecodedClientWSFrame {
        guard buffer.count >= 2 else { return .incomplete }
        let b0 = buffer[buffer.startIndex]
        let b1 = buffer[buffer.startIndex + 1]
        let fin = (b0 & 0x80) != 0
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        let len7 = UInt64(b1 & 0x7F)
        let isControl = (opcode & 0x08) != 0
        if isControl && (!fin || len7 > 125) {
            return .invalid
        }

        var offset = 2
        let payloadLength: Int
        if len7 < 126 {
            payloadLength = Int(len7)
        } else if len7 == 126 {
            guard buffer.count >= offset + 2 else { return .incomplete }
            let hi = UInt16(buffer[buffer.startIndex + offset])
            let lo = UInt16(buffer[buffer.startIndex + offset + 1])
            payloadLength = Int((hi << 8) | lo)
            offset += 2
        } else {
            guard buffer.count >= offset + 8 else { return .incomplete }
            var len64: UInt64 = 0
            for i in 0..<8 {
                len64 = (len64 << 8) | UInt64(buffer[buffer.startIndex + offset + i])
            }
            guard len64 <= UInt64(maxClientWebSocketFrameBytes) else { return .invalid }
            payloadLength = Int(len64)
            offset += 8
        }

        guard payloadLength <= maxClientWebSocketFrameBytes else { return .invalid }
        let maskLength = masked ? 4 : 0
        let totalLength = offset + maskLength + payloadLength
        guard buffer.count >= totalLength else { return .incomplete }

        var maskKey: [UInt8] = [0, 0, 0, 0]
        if masked {
            for i in 0..<4 {
                maskKey[i] = buffer[buffer.startIndex + offset + i]
            }
            offset += 4
        }

        var payload = Data(count: payloadLength)
        if payloadLength > 0 {
            let srcStart = buffer.startIndex + offset
            payload.withUnsafeMutableBytes { dstRaw in
                guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                if masked {
                    for i in 0..<payloadLength {
                        dst[i] = buffer[srcStart + i] ^ maskKey[i & 3]
                    }
                } else {
                    for i in 0..<payloadLength {
                        dst[i] = buffer[srcStart + i]
                    }
                }
            }
        }
        buffer.removeFirst(totalLength)
        return .frame(opcode: opcode, payload: payload)
    }

    /// Computes RFC 6455 `Sec-WebSocket-Accept` using `CryptoKit.Insecure.SHA1`.
    public static func webSocketAcceptKey(for clientKey: String) -> String {
        let combined = clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data(combined.utf8))
        return Data(digest).base64EncodedString()
    }

    /// Encodes one unmasked server-to-client RFC 6455 WebSocket frame.
    public static func encodeWebSocketFrame(opcode: UInt8, payload: Data) -> Data {
        var frame = Data(capacity: 10 + payload.count)
        frame.append(0x80 | (opcode & 0x0F))
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count <= Int(UInt16.max) {
            frame.append(126)
            var len = UInt16(count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        } else {
            frame.append(127)
            var len = UInt64(count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        }
        frame.append(payload)
        return frame
    }

    private func readHTTPRequest(fd: Int32) -> HTTPRequest? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let maxHeaderBytes = 64 * 1024
        let maxBodyBytes = 4 * 1024 * 1024
        let separator = Data("\r\n\r\n".utf8)
        var headerEndRange: Range<Data.Index>?

        while headerEndRange == nil {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            buffer.append(contentsOf: chunk[0..<n])
            if let range = buffer.range(of: separator) {
                headerEndRange = range
            } else if buffer.count > maxHeaderBytes {
                return nil
            }
        }

        guard let range = headerEndRange,
              let headerText = String(data: buffer[..<range.lowerBound], encoding: .utf8)
        else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        guard contentLength >= 0, contentLength <= maxBodyBytes else { return nil }

        var body = Data(buffer[range.upperBound...])
        while body.count < contentLength {
            let remaining = contentLength - body.count
            let n = Darwin.read(fd, &chunk, min(chunk.count, remaining))
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            body.append(contentsOf: chunk[0..<n])
        }
        if body.count > contentLength {
            body = body.prefix(contentLength)
        }

        var path = rawTarget
        var query: [String: String] = [:]
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            let qStr = String(rawTarget[rawTarget.index(after: qIdx)...])
            for item in qStr.split(separator: "&", omittingEmptySubsequences: true) {
                let kv = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let rawKey = kv.first, !rawKey.isEmpty else { continue }
                let k = String(rawKey).removingPercentEncoding ?? String(rawKey)
                let v = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
                query[k] = v
            }
        }

        return HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw BridgeError.badRequest("invalid JSON payload: \(error.localizedDescription)")
        }
    }

    private func parseJSONObject(from data: Data) throws -> [String: Any] {
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let dict = raw as? [String: Any]
        else {
            throw BridgeError.badRequest("expected JSON object body")
        }
        return dict
    }

    private func writeEncodable<T: Encodable>(fd: Int32, status: Int, value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else {
            writeJSON(fd: fd, status: 500, object: ["error": "encoding response failed"])
            return
        }
        writeHTTP(fd: fd, status: status, contentType: "application/json", body: data)
    }

    private func writeJSON(
        fd: Int32,
        status: Int,
        extraHeaders: [String: String] = [:],
        object: [String: Any]
    ) {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        writeHTTP(fd: fd, status: status, contentType: "application/json", extraHeaders: extraHeaders, body: data)
    }

    private func writeHTTP(
        fd: Int32,
        status: Int,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data
    ) {
        let reason: String = switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 409: "Conflict"
        case 415: "Unsupported Media Type"
        case 503: "Service Unavailable"
        default: "Internal Server Error"
        }
        var header = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n"
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var out = Data(header.utf8)
        out.append(body)
        _ = Self.writeAll(fd: fd, data: out)
    }

    fileprivate static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }
}

/// Independent per-client bounded WebSocket writer with drop-oldest latest-frame
/// delivery so a stalled client never blocks `FrameHub` or session teardown.
private final class WebSocketConnection: @unchecked Sendable {
    private let fd: Int32
    private let sendQueue = DispatchQueue(label: "io.gizlet.bridge.ws-send")
    private let lock = NSLock()
    private var closed = false
    private var draining = false
    private var pendingFrame: Data?
    private var controlQueue: [Data] = []

    init(fd: Int32) {
        self.fd = fd
    }

    var isClosed: Bool {
        lock.withLock { closed }
    }

    /// Replaces any unsent video frame with `frame` (drop-oldest) and schedules
    /// writing on this connection's dedicated serial queue without blocking caller.
    func enqueue(frame: Data) {
        let shouldStart: Bool = lock.withLock {
            guard !closed else { return false }
            pendingFrame = frame
            if draining { return false }
            draining = true
            return true
        }
        if shouldStart {
            sendQueue.async { [self] in drain() }
        }
    }

    func enqueueControl(_ frame: Data) {
        let shouldStart: Bool = lock.withLock {
            guard !closed else { return false }
            if controlQueue.count < 8 {
                controlQueue.append(frame)
            }
            if draining { return false }
            draining = true
            return true
        }
        if shouldStart {
            sendQueue.async { [self] in drain() }
        }
    }

    /// Immediately marks the connection closed and shuts down the socket without
    /// waiting on any in-flight blocking `write()`.
    func close() {
        let alreadyClosed: Bool = lock.withLock {
            let was = closed
            closed = true
            pendingFrame = nil
            controlQueue.removeAll()
            return was
        }
        if !alreadyClosed {
            _ = shutdown(fd, SHUT_RDWR)
        }
    }

    /// Waits for any in-flight `sendQueue` write to unwind before closing `fd`.
    func waitForWriterDrain() {
        sendQueue.sync {}
    }

    private func drain() {
        while true {
            let next: Data? = lock.withLock {
                if closed {
                    draining = false
                    return nil
                }
                if !controlQueue.isEmpty {
                    return controlQueue.removeFirst()
                }
                if let frame = pendingFrame {
                    pendingFrame = nil
                    return frame
                }
                draining = false
                return nil
            }
            guard let payload = next else { return }
            if !BridgeServer.writeAll(fd: fd, data: payload) {
                close()
                lock.withLock { draining = false }
                return
            }
        }
    }
}
