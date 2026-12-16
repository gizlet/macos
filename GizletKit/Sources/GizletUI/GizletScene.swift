import AppKit
import GizletCore
import SwiftUI

public final class GizletAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.flashModel.isWriting else {
            // LANs this computer hosts stop with the Launcher; give them a moment to leave gizlet.io.
            // Whatever is left stops anyway once the app exits and its daemon connection closes.
            guard let lan = AppModel.shared.lanModel, lan.isHostingAny else { return .terminateNow }
            Task { @MainActor in
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await lan.stopAllHosting(waitingUpTo: 3) }
                    group.addTask { try? await Task.sleep(nanoseconds: 4_000_000_000) }
                    await group.next()
                    group.cancelAll()
                }
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        let l = AppModel.shared.l
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = l("A TF card is being written", "正在写入 TF 卡", "TFカードに書き込み中です", "正在寫入 TF 卡")
        alert.informativeText = l("Wait for writing to finish, or click Stop on the TF Card page before quitting.",
                                  "请等待写入完成，或在 TF 卡页面点击停止后再退出。",
                                  "書き込みが終わるまで待つか、TFカードページで停止してから終了してください。",
                                  "請等待寫入完成，或在 TF 卡頁面點擊停止後再結束。")
        alert.addButton(withTitle: l("OK", "好", "OK", "好"))
        sender.activate()
        alert.runModal()
        return .terminateCancel
    }
}

/// The launcher's window and menus, shared by the Xcode app and the SwiftPM development build.
/// It shows `AppModel.shared` and never makes a model: SwiftUI makes scenes
/// again whenever what their parent read changes.
public struct GizletScene: Scene {
    private var model: AppModel { AppModel.shared }
    @State private var statusItem: GizletStatusItem?
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some Scene {
        Window("Gizlet", id: "main") {
            RootView()
                .environment(model)
                .environment(\.l, model.l)
                .environment(\.locale, model.l.locale)
                .frame(minWidth: 720, minHeight: 600)
                .onOpenURL { url in
                    if url.isFileURL, url.pathExtension == "gzl" { model.importPackage(url) }
                }
                .onAppear {
                    if statusItem == nil {
                        let showWindow = { [openWindow] in
                            openWindow(id: "main")
                            NSApp.activate()
                        }
                        statusItem = GizletStatusItem(model: model, showWindow: showWindow)
                        GizletLauncher.handleOpen = { urls in
                            showWindow()
                            for url in urls where url.isFileURL && url.pathExtension == "gzl" {
                                model.importPackage(url)
                            }
                        }
                    }
                    model.applyAppearance()
                    model.start()
                }
        }
        .defaultSize(width: 1240, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { GizletCommands(model: model) }
    }
}

/// The `g_` icon in the menu bar. While a hosted gizlet is uploaded or checked
/// it shows how far the upload is, and its menu says what is going on and opens
/// the publish console.
@MainActor
private final class GizletStatusItem: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let publishItem = NSMenuItem(title: "", action: #selector(openPublish), keyEquivalent: "")
    private let publishSeparator = NSMenuItem.separator()
    private let openItem = NSMenuItem(title: "", action: #selector(open), keyEquivalent: "")
    private let quitItem = NSMenuItem(title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    private let model: AppModel
    private let showWindow: () -> Void

    init(model: AppModel, showWindow: @escaping () -> Void) {
        self.model = model
        self.showWindow = showWindow
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        let symbols = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        publishItem.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: nil)?.withSymbolConfiguration(symbols)
        openItem.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?.withSymbolConfiguration(symbols)
        quitItem.image = NSImage(systemSymbolName: "xmark.rectangle", accessibilityDescription: nil)?.withSymbolConfiguration(symbols)
        publishItem.target = self
        openItem.target = self
        menu.addItem(publishItem)
        menu.addItem(publishSeparator)
        menu.addItem(openItem)
        menu.addItem(.separator())
        quitItem.target = NSApp
        menu.addItem(quitItem)
        item.menu = menu
        item.button?.image = Self.menuBarIcon
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "Gizlet"
        showPublishing()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let status = model.publishModel.statusLine
        publishItem.title = status ?? ""
        publishItem.isHidden = status == nil
        publishSeparator.isHidden = status == nil
        openItem.title = model.l("Open Gizlet", "打开 Gizlet", "Gizlet を開く", "開啟 Gizlet")
        quitItem.title = model.l("Quit Gizlet", "退出 Gizlet", "Gizlet を終了", "結束 Gizlet")
    }

    /// Shows the upload's percentage beside the icon while one runs, and follows it as it changes.
    private func showPublishing() {
        let publish = model.publishModel!
        let (status, fraction) = withObservationTracking {
            (publish.statusLine, publish.statusFraction)
        } onChange: { [weak self] in
            Task { @MainActor in self?.showPublishing() }
        }
        if let fraction {
            item.length = NSStatusItem.variableLength
            item.button?.title = " \(Int((fraction * 100).rounded(.down)))%"
        } else {
            item.length = NSStatusItem.squareLength
            item.button?.title = ""
        }
        item.button?.toolTip = status.map { "Gizlet · \($0)" } ?? "Gizlet"
    }

    @objc private func open() { showWindow() }

    @objc private func openPublish() {
        model.storeModel.query = ""
        model.storeModel.path = []
        model.section = .publish
        showWindow()
    }

    private static let menuBarIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            NSColor.black.setStroke()
            let mark = NSBezierPath()
            mark.lineWidth = 2
            mark.lineCapStyle = .round
            mark.appendOval(in: NSRect(x: 1.5, y: 3.5, width: 7, height: 7))
            mark.move(to: NSPoint(x: 8.5, y: 3.5))
            mark.line(to: NSPoint(x: 8.5, y: 10.5))
            mark.curve(to: NSPoint(x: 5, y: 14), controlPoint1: NSPoint(x: 8.5, y: 13), controlPoint2: NSPoint(x: 7, y: 14))
            mark.line(to: NSPoint(x: 3.5, y: 14))
            mark.move(to: NSPoint(x: 11.5, y: 12))
            mark.line(to: NSPoint(x: 14.5, y: 12))
            mark.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Gizlet"
        return image
    }()
}

struct GizletCommands: Commands {
    let model: AppModel

    var body: some Commands {
        let l = model.l
        CommandGroup(replacing: .appSettings) {
            Button(l("Settings…", "设置…", "設定…", "設定…")) { go(.settings) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .appInfo) {
            Button(l("Check for Updates…", "检查更新…", "更新を確認…", "檢查更新…")) {
                go(.updates)
                Task { await model.checkForUpdates() }
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(l("Install Package…", "安装软件包…", "パッケージをインストール…", "安裝軟體套件…")) { model.requestImport = true }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandMenu(l("Go", "前往", "移動", "前往")) {
            ForEach(Array(Page.shortcuts.enumerated()), id: \.element) { index, page in
                Button(page.title(l)) { go(page) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
    }

    private func go(_ page: Page) {
        model.storeModel.query = ""
        model.storeModel.path = []
        model.section = page
    }
}
