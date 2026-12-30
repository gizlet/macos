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

            let controller = BridgeController(root: root, runtimeDirectory: runtimeDir, gameHost: options.gameHost)
            let server = BridgeServer(bindAddress: options.bindAddress, controller: controller)
            try server.start()

            switch options.bindAddress {
            case .loopback:
                print("GizletBridge listening on http://127.0.0.1:\(server.boundPort) (data_root=\(root.url.path))")
            case .unixSocket(let path):
                print("GizletBridge listening on unix://\(path) (data_root=\(root.url.path))")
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

    private static func printUsage() {
        print("""
        Usage: GizletBridge [options]

        Options:
          --listen 127.0.0.1:<port>   Bind HTTP/WS server on loopback (default 127.0.0.1:17777)
          --socket <path>             Bind HTTP/WS server on a Unix domain socket
          --data-root <dir>           Gizlet data root (default GIZLET_PREFIX or ~/Library/Application Support/Gizlet)
          --game-host <path>          Explicit path to gizlet-game-host binary
          --runtime-dir <dir>         Directory for ephemeral virtual gamepad state files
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
