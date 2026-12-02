import GizletUI

/// The launcher built with SwiftPM alone, for development without Xcode
/// (`scripts/dev-app.sh` wraps it in an app bundle). Releases build App/ with Xcode.
@main
enum GizletDev {
    @MainActor static func main() { GizletLauncher.run() }
}
