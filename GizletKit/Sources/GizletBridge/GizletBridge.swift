import GizletBridgeCore

/// Standalone background automation, video-streaming, 60fps capture, and
/// virtual-gamepad bridge CLI. Kept strictly separate from `Gizlet.app` so the
/// user-facing Launcher never links `ScreenCaptureKit` or requests TCC capture
/// permissions.
@main
enum GizletBridge {
    static func main() async {
        await BridgeCLI.run()
    }
}
