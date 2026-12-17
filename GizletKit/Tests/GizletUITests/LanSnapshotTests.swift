import AppKit
import Foundation
import GizletCore
@testable import GizletUI
import SwiftUI
import Testing

/// Renders the Virtual LAN page offscreen to PNGs, for looking at it without opening a window.
/// Runs only with `GIZLET_LAN_SNAPSHOTS=<folder>`.
@Suite("LanSnapshots", .serialized, .enabled(if: ProcessInfo.processInfo.environment["GIZLET_LAN_SNAPSHOTS"] != nil))
struct LanSnapshotTests {
    @MainActor
    private func render<V: View>(_ view: V, app: AppModel, l: Localizer, size: CGSize, dark: Bool, name: String) async throws {
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GIZLET_LAN_SNAPSHOTS"]!)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.environment(app).environment(\.l, l).frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = CGRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // Never ordered front: nothing shows on screen and nothing takes focus.
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = dark ? NSColor(calibratedWhite: 0.12, alpha: 1) : .windowBackgroundColor
        window.contentView = host
        for _ in 0..<6 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name).png"))
        window.contentView = nil
    }

    @MainActor
    @Test("renders the page hosting, with something waiting, in both appearances and four languages")
    func renderPage() async throws {
        let dir = try tempDir("snap")
        defer { try? FileManager.default.removeItem(at: dir) }
        let daemon = try FakeLanDaemon()
        defer { daemon.stop() }
        let (app, _) = makeApp(dir, daemon: daemon)
        let lan = app.lanModel!
        lan.fetchStatus = { port in
            LanHostStatus(gatewayID: "gw_a", net: port - 7779, maxDevices: 8, peers: [
                LanPeer(userID: "u_1", handle: "idy", hostname: "r36s", ipv4: "10.199.1.2", client: "handheld", lanKey: "k1"),
                LanPeer(userID: "u_9", handle: "eve", hostname: "rg35xx", ipv4: "10.199.1.3", client: "handheld"),
            ])
        }
        try await waitUntil { app.publishModel.accountInfo?.id == "u_1" }
        await lan.reloadList()
        await lan.refreshDaemon()
        lan.setHosting(try #require(lan.gateway("gw_a")), on: true)
        try await waitUntil { lan.switching.isEmpty }
        daemon.set("gw_a", state: "running")
        await lan.refreshDaemon()

        for (language, tag) in [(ProfileSettings.Language.english, "en"), (.chinese, "zh-Hans"), (.traditionalChinese, "zh-Hant"), (.japanese, "ja")] {
            let l = Localizer(language: language)
            try await render(LanView(), app: app, l: l, size: CGSize(width: 980, height: 1020), dark: false, name: "lan-\(tag)-light")
        }
        try await render(LanView(), app: app, l: Localizer(language: .english), size: CGSize(width: 980, height: 1020), dark: true, name: "lan-en-dark")

        lan.openMembers(try #require(lan.gateway("gw_a")))
        try await waitUntil { lan.membersLoaded }
        try await render(MembersSheet(), app: app, l: Localizer(language: .english), size: CGSize(width: 580, height: 640), dark: false, name: "members-en")
        try await render(MembersSheet(), app: app, l: Localizer(language: .chinese), size: CGSize(width: 580, height: 640), dark: true, name: "members-zh-Hans-dark")
        lan.membersOf = nil
        try await render(NewLanSheet(), app: app, l: Localizer(language: .chinese), size: CGSize(width: 420, height: 200), dark: false, name: "new-zh-Hans")

        // A Launcher update left gizlet-lan 0.1.0 running.
        lan.stopHosting("gw_a")
        try await waitUntil { lan.switching.isEmpty }
        daemon.version = "0.1.0"
        await lan.refreshDaemon()
        try await render(LanView(), app: app, l: Localizer(language: .english), size: CGSize(width: 980, height: 640), dark: false, name: "lan-en-outdated")
    }
}
