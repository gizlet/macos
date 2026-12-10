import Foundation
import Network

/// Finds Gizlet handhelds on this network with Bonjour: each one with Wi-Fi
/// access on advertises `_gizlet._tcp` on port 443, named after its hostname,
/// with TXT `v=1` and `k=` the first 16 hex characters of its LAN key.
/// Browsing needs the Local Network permission; without it the state is `denied`.
public final class HandheldBrowser: @unchecked Sendable {
    public static let serviceType = "_gizlet._tcp"

    public struct Service: Hashable, @unchecked Sendable {
        /// The instance name: the handheld's hostname.
        public var name: String
        /// TXT `k`, lowercased.
        public var keyPrefix: String?
        public var endpoint: NWEndpoint
    }

    public enum State: Equatable, Sendable {
        case idle
        case browsing
        /// macOS refused: the Local Network permission is off for this app.
        case denied
        case failed
    }

    private let queue = DispatchQueue(label: "io.gizlet.macos.handhelds")
    private let lock = NSLock()
    private var browser: NWBrowser?
    private let onChange: @Sendable ([Service], State) -> Void

    public init(onChange: @escaping @Sendable ([Service], State) -> Void) {
        self.onChange = onChange
    }

    deinit { browser?.cancel() }

    public var isRunning: Bool { lock.withLock { browser != nil } }

    public func start() {
        lock.withLock {
            guard browser == nil else { return }
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: parameters)
            let onChange = onChange
            browser.stateUpdateHandler = { [weak browser] state in
                let results = browser.map { Self.services($0.browseResults) } ?? []
                switch state {
                case .ready: onChange(results, .browsing)
                case .waiting(let error):
                    onChange([], Self.isPolicyDenied(error) ? .denied : .browsing)
                case .failed(let error):
                    onChange([], Self.isPolicyDenied(error) ? .denied : .failed)
                case .cancelled: onChange([], .idle)
                default: break
                }
            }
            browser.browseResultsChangedHandler = { results, _ in onChange(Self.services(results), .browsing) }
            browser.start(queue: queue)
            self.browser = browser
        }
    }

    public func stop() {
        lock.withLock {
            browser?.cancel()
            browser = nil
        }
    }

    /// `kDNSServiceErr_PolicyDenied`: the Local Network permission is off.
    static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == -65570 }
        return false
    }

    static func services(_ results: Set<NWBrowser.Result>) -> [Service] {
        results.compactMap { result in
            guard case .service(let name, _, _, _) = result.endpoint else { return nil }
            var prefix: String?
            if case .bonjour(let txt) = result.metadata { prefix = txt["k"]?.lowercased() }
            return Service(name: name, keyPrefix: prefix, endpoint: result.endpoint)
        }
        .sorted { $0.name < $1.name }
    }

    /// The address a service answers at: connects to it over TCP, notes the
    /// address the connection used and closes it. IPv4 first; a link-local
    /// IPv6 address is not used.
    public static func resolve(_ service: Service, timeout: TimeInterval = 3) async -> String? {
        if let address = await resolve(service.endpoint, ipv4: true, timeout: timeout) { return address }
        return await resolve(service.endpoint, ipv4: false, timeout: timeout)
    }

    private static func resolve(_ endpoint: NWEndpoint, ipv4: Bool, timeout: TimeInterval) async -> String? {
        let parameters = NWParameters.tcp
        if ipv4, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "io.gizlet.macos.handhelds.resolve")
        return await withCheckedContinuation { continuation in
            let finished = Finished()
            let finish: @Sendable (String?) -> Void = { address in
                guard finished.claim() else { return }
                connection.cancel()
                continuation.resume(returning: address)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(address(of: connection.currentPath?.remoteEndpoint))
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    /// An address as text: `10.0.8.23`, or an IPv6 address that is not link-local.
    public static func address(of endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address):
            return address.rawValue.map { String($0) }.joined(separator: ".")
        case .ipv6(let address):
            guard !address.isLinkLocal else { return nil }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let text: String? = address.rawValue.withUnsafeBytes { raw in
                inet_ntop(AF_INET6, raw.baseAddress, &buffer, socklen_t(buffer.count)) != nil ? String(cString: buffer) : nil
            }
            return text
        case .name(let name, _):
            return name
        @unknown default:
            return nil
        }
    }

    private final class Finished: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func claim() -> Bool {
            lock.withLock {
                if done { return false }
                done = true
                return true
            }
        }
    }
}
