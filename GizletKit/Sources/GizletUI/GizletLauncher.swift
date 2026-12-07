import AppKit
import SwiftUI

@MainActor
public enum GizletLauncher {
    private static var pending: [URL]?
    static var handleOpen: (([URL]) -> Void)? {
        didSet {
            if let pending, let handleOpen {
                self.pending = nil
                handleOpen(pending)
            }
        }
    }

    public static func run() {
        let name = "io.gizlet.macos.launcher.\(getuid())" as CFString
        if let port = CFMessagePortCreateLocal(nil, name, { _, _, data, _ in
            guard let data, let urls = try? JSONDecoder().decode([URL].self, from: data as Data) else { return nil }
            DispatchQueue.main.async {
                if let handleOpen = GizletLauncher.handleOpen {
                    handleOpen(urls)
                } else {
                    GizletLauncher.pending = (GizletLauncher.pending ?? []) + urls
                }
            }
            return Unmanaged.passRetained(Data(String(getpid()).utf8) as CFData)
        }, nil, nil) {
            CFMessagePortSetDispatchQueue(port, .main)
            // The one model, made before SwiftUI starts. Only this instance makes
            // one: a second instance just hands its files to this one.
            _ = AppModel.shared
            withExtendedLifetime(port) { LauncherApp.main() }
        } else if let primary = CFMessagePortCreateRemote(nil, name) {
            let forwarder = LaunchForwarder(primary: primary)
            NSApplication.shared.delegate = forwarder
            withExtendedLifetime(forwarder) { NSApplication.shared.run() }
        } else {
            NSLog("Could not register or reach the Gizlet Launcher.")
            exit(EXIT_FAILURE)
        }
    }
}

private struct LauncherApp: App {
    @NSApplicationDelegateAdaptor(GizletAppDelegate.self) private var delegate

    var body: some Scene { GizletScene() }
}

@MainActor
private final class LaunchForwarder: NSObject, NSApplicationDelegate {
    let primary: CFMessagePort
    private var urls: [URL] = []

    init(primary: CFMessagePort) { self.primary = primary }

    func application(_ application: NSApplication, open urls: [URL]) {
        self.urls.append(contentsOf: urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        var reply: Unmanaged<CFData>?
        guard let data = try? JSONEncoder().encode(urls),
              CFMessagePortSendRequest(primary, 0, data as CFData, 2, 5, CFRunLoopMode.defaultMode.rawValue, &reply) == kCFMessagePortSuccess,
              let result = reply?.takeRetainedValue(),
              let pid = pid_t(String(decoding: result as Data, as: UTF8.self)),
              let owner = NSRunningApplication(processIdentifier: pid) else {
            NSLog("Could not forward the launch to Gizlet.")
            exit(EXIT_FAILURE)
        }
        NSApp.yieldActivation(to: owner)
        owner.activate(from: .current, options: [])
        NSApp.terminate(nil)
    }
}
