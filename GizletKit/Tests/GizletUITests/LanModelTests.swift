import Foundation
import GizletCore
@testable import GizletUI
import Testing

@Suite("LanModel")
struct LanModelTests {
    @MainActor
    @Test("Page.lan is wired cleanly into sidebar and shortcuts")
    func lanPageWired() {
        #expect(Page.device.contains(.lan))
        #expect(Page.shortcuts[6] == .publish)
        #expect(Page.shortcuts[7] == .logs)
        #expect(Page.shortcuts[8] == .lan)
        #expect(Page.lan.title(Localizer(language: .english)) == "Virtual LAN")
        #expect(Page.lan.title(Localizer(language: .chinese)) == "虚拟局域网")
    }

    @MainActor
    @Test("LanModel stays idle during AppModel init without touching SMAppService or sockets")
    func initIsSideEffectFree() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-lan-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = AppModel(root: DataRoot(base: dir), tokens: MemoryTokenStore())
        #expect(!app.lanModel.daemonReachable)
        #expect(app.lanModel.dashboardURL == nil)
        #expect(app.lanModel.status.mode == "idle")
    }
}
