import GizletUI
import SwiftUI

@main
struct GizletApp: App {
    @NSApplicationDelegateAdaptor(GizletAppDelegate.self) private var delegate

    var body: some Scene {
        GizletScene()
    }
}
