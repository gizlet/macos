import Darwin
import Foundation
import GizletCore

/// Command-line entry point for `GizletBridge`.
public enum BridgeCLI {
    public struct Options: Equatable, Sendable {
        public var bindAddress: BridgeServer.BindAddress = .loopback(port: 17777)
        public var dataRoot: URL?
        public var gameHost: URL?
        public var runtimeDirectory: URL?
        public var authToken: String?
        public var tokenFile: URL?
        public var showHelp = false

        public static func parse(_ arguments: [String]) throws -> Options {
            var opts = Options()
            var i = 0
            while i < arguments.count {
                let arg = arguments[i]
                switch arg {
                case "-h", "--help":
                    opts.showHelp = true
                case "--listen":
                    i += 1
                    guard i < arguments.count else {
                        throw BridgeError.badRequest("--listen requires HOST:PORT or PORT")
                    }
                    opts.bindAddress = try parseListen(arguments[i])
                case "--socket":
                    i += 1
                    guard i < arguments.count else {
                        throw BridgeError.badRequest("--socket requires a Unix socket path")
                    }
                    opts.bindAddress = .unixSocket(path: arguments[i])
                case "--data-root":
                    i += 1
                    guard i < arguments.count else {
                        throw BridgeError.badRequest("--data-root requires a directory path")
                    }
                    opts.dataRoot = URL(fileURLWithPath: arguments[i], isDirectory: true)
                case "--game-host":
                    i += 1
                    guard i < arguments.count else {
                        throw BridgeError.badRequest("--game-host requires a binary path")
                    }
                    opts.gameHost = URL(fileURLWithPath: arguments[i])
                case "--runtime-dir":
                    i += 1
                    guard i < arguments.count else {
                        throw BridgeError.badRequest("--runtime-dir requires a directory path")
                    }
                    opts.runtimeDirectory = URL(fileURLWithPath: arguments[i], isDirectory: true)
                case "--token":
                    i += 1
                    guard i < arguments.count else {
                        throw BridgeError.badRequest("--token requires a non-empty bearer token")
                    }
                    let token = arguments[i].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !token.isEmpty else {
                        throw BridgeError.badRequest("--token cannot be empty")
                    }
                    opts.authToken = token
                case "--token-file":
                    i += 1
                    guard i < arguments.count else {
                        throw BridgeError.badRequest("--token-file requires a file path")
                    }
                    opts.tokenFile = URL(fileURLWithPath: arguments[i])
                default:
                    throw BridgeError.badRequest("unknown option \(arg)")
                }
                i += 1
            }
            return opts
        }

        private static func parseListen(_ value: String) throws -> BridgeServer.BindAddress {
            if let port = UInt16(value) {
                return .loopback(port: port)
            }
            let parts = value.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let port = UInt16(parts[1]) else {
                throw BridgeError.badRequest("invalid --listen value '\(value)'; expected 127.0.0.1:<port> or <port>")
            }
            let host = String(parts[0]).lowercased()
            guard host == "127.0.0.1" || host == "localhost" else {
                throw BridgeError.badRequest("GizletBridge only binds loopback (127.0.0.1 / localhost), refusing '\(host)'")
            }
            return .loopback(port: port)
        }
    }

    public static func run(arguments: [String] = Array(CommandLine.arguments.dropFirst())) async {
        do {
            let options = try Options.parse(arguments)
            if options.showHelp {
                printUsage()
                return
            }

            let root = options.dataRoot.map(DataRoot.init(url:)) ?? DataRoot.standard()
            let runtimeDir = options.runtimeDirectory ?? root.device.appendingPathComponent("bridge", isDirectory: true)
            try FileManager.default.createDirectory(at: runtimeDir, withIntermediateDirectories: true)

            let envToken = ProcessInfo.processInfo.environment["GIZLET_BRIDGE_TOKEN"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenToken = options.authToken ?? ((envToken?.isEmpty == false) ? envToken : nil)

            let controller = BridgeController(root: root, runtimeDirectory: runtimeDir, gameHost: options.gameHost)
            let server = BridgeServer(bindAddress: options.bindAddress, controller: controller, authToken: chosenToken)

            let tokenFile = options.tokenFile ?? runtimeDir.appendingPathComponent("bridge.token")
            let tokenLease = try TokenFileLease.acquire(for: tokenFile)
            defer { tokenLease.release() }

            try server.start()
            defer { server.stop() }

            try tokenLease.publish(server.authToken)

            switch options.bindAddress {
            case .loopback:
                print("GizletBridge listening on http://127.0.0.1:\(server.boundPort) (data_root=\(root.url.path), token_file=\(tokenFile.path))")
            case .unixSocket(let path):
                print("GizletBridge listening on unix://\(path) (data_root=\(root.url.path), token_file=\(tokenFile.path))")
            }
            fflush(stdout)

            // Wait for SIGINT / SIGTERM and cleanly stop all managed apps & recordings.
            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let signalQueue = DispatchQueue(label: "io.gizlet.bridge.signals")
                let once = SignalOnce(continuation: continuation)
                let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
                let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
                let handler = {
                    sigint.cancel()
                    sigterm.cancel()
                    once.fire()
                }
                sigint.setEventHandler(handler: handler)
                sigterm.setEventHandler(handler: handler)
                sigint.resume()
                sigterm.resume()
            }

            server.stop()
            await controller.stopAll()
        } catch {
            fputs("GizletBridge error: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    /// Exclusive advisory-locked ownership of a bridge token file so a failed or
    /// duplicate startup never overwrites or removes a running bridge's token.
    final class TokenFileLease: @unchecked Sendable {
        let tokenFile: URL
        private let lockURL: URL
        private var lockFD: Int32
        private var published = false

        private init(tokenFile: URL, lockURL: URL, lockFD: Int32) {
            self.tokenFile = tokenFile
            self.lockURL = lockURL
            self.lockFD = lockFD
        }

        deinit {
            release()
        }

        static func acquire(for tokenFile: URL) throws -> TokenFileLease {
            let dir = tokenFile.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let lockURL = dir.appendingPathComponent(".\(tokenFile.lastPathComponent).lock")
            let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else {
                throw BridgeError.internalError("cannot open token lock \(lockURL.path): \(String(cString: strerror(errno)))")
            }
            var status: Int32
            repeat {
                status = flock(fd, LOCK_EX | LOCK_NB)
            } while status != 0 && errno == EINTR
            if status != 0 {
                let err = errno
                Darwin.close(fd)
                if err == EWOULDBLOCK || err == EAGAIN {
                    throw BridgeError.conflict("another GizletBridge already owns token file \(tokenFile.path); pass --token-file to use a separate path")
                }
                throw BridgeError.internalError("cannot lock token file \(tokenFile.path): \(String(cString: strerror(err)))")
            }
            return TokenFileLease(tokenFile: tokenFile, lockURL: lockURL, lockFD: fd)
        }

        func publish(_ token: String) throws {
            guard lockFD >= 0 else {
                throw BridgeError.internalError("token file lease has already been released")
            }
            try BridgeCLI.writePrivateTokenFile(token, to: tokenFile)
            published = true
        }

        func release() {
            guard lockFD >= 0 else { return }
            if published {
                try? FileManager.default.removeItem(at: tokenFile)
                published = false
            }
            _ = flock(lockFD, LOCK_UN)
            Darwin.close(lockFD)
            lockFD = -1
        }
    }

    private static func writePrivateTokenFile(_ token: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw BridgeError.internalError("cannot create token file \(url.path): \(String(cString: strerror(errno)))")
        }
        let bytes = Array((token + "\n").utf8)
        let writeOK = bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written += n
            }
            return true
        }
        _ = fchmod(fd, 0o600)
        Darwin.close(fd)
        guard writeOK, rename(tmp.path, url.path) == 0 else {
            unlink(tmp.path)
            throw BridgeError.internalError("cannot write token file \(url.path)")
        }
    }

    private static func printUsage() {
        print("""
        Usage: GizletBridge [options]

        Options:
          --listen 127.0.0.1:<port>   Bind HTTP/WS server on loopback (default 127.0.0.1:17777)
          --socket <path>             Bind HTTP/WS server on a Unix domain socket
          --data-root <dir>           Gizlet data root (default GIZLET_PREFIX or ~/Library/Application Support/Gizlet)
          --game-host <path>          Explicit path to gizlet-game-host binary
          --runtime-dir <dir>         Directory for ephemeral virtual gamepad state & token files
          --token <secret>            Explicit Bearer token (default: GIZLET_BRIDGE_TOKEN or random per-run token)
          --token-file <path>         Write the active Bearer token with 0600 permissions (default: <runtime-dir>/bridge.token)
          -h, --help                  Show this help
        """)
    }
}

private final class SignalOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func fire() {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume()
    }
}
