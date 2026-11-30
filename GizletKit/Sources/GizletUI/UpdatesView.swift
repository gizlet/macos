import GizletCore
import SwiftUI

struct UpdatesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var checking = false

    var body: some View {
        let pending = model.apps.filter { model.appUpdates[$0.id] != nil }
        PageScroll(title: l("Updates", "更新", "更新", "更新")) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                UpdateSettings()
            }
            .padding(20)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            osUpdates

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(l("Games and Apps", "游戏和应用", "ゲームとアプリ", "遊戲和應用")).font(.title2.bold())
                    Spacer()
                    if pending.count > 1 {
                        Button(l("Update All", "全部更新", "すべて更新", "全部更新")) {
                            Task { for app in pending { await model.upgrade(app.id) } }
                        }
                    }
                }
                if pending.isEmpty {
                    Text(checking ? l("Checking…", "正在检查…", "確認中…", "正在檢查…") : l("Everything from the Store is up to date.", "从商店安装的内容都是最新版本。", "ストアからインストールしたゲームとアプリはすべて最新です。", "從商店安裝的內容都是最新版本。"))
                        .foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    ForEach(pending) { app in
                        HStack(spacing: 14) {
                            AppIcon(file: app.icon, name: app.manifest.name, color: app.manifest.color, size: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.manifest.name(for: l.tag)).font(.headline)
                                Text("\(app.manifest.version) → \(model.appUpdates[app.id]?.version ?? "")").font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.busyApps.contains(app.id) {
                                ProgressView().controlSize(.small)
                            } else {
                                Button(l("Update", "更新", "更新", "更新")) { Task { await model.upgrade(app.id) } }
                                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            }
                        }
                        .padding(.vertical, 8)
                        Divider()
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { Task { await refresh() } } label: { Label(l("Check for Updates", "检查更新", "更新を確認", "檢查更新"), systemImage: "arrow.clockwise") }
                    .disabled(checking || model.flashModel.isCheckingRelease)
                    .help(l("Check for updates", "检查更新", "更新を確認", "檢查更新"))
            }
        }
        .task { await model.checkAppUpdates() }
    }

    private var osUpdates: some View {
        let flash = model.flashModel!
        return HStack(spacing: 16) {
            Image(systemName: "sdcard").font(.system(size: 28)).frame(width: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(l("Gizlet OS for R36S", "R36S 的 Gizlet OS", "R36S用Gizlet OS", "R36S 的 Gizlet OS")).font(.headline)
                if let release = flash.release {
                    Text(l("Latest release: \(release.tag)", "最新发布版本：\(release.tag)", "最新リリース：\(release.tag)", "最新發佈版本：\(release.tag)"))
                }
                if flash.isCheckingRelease {
                    Text(l("Checking…", "正在检查…", "確認中…", "正在檢查…")).foregroundStyle(.secondary)
                } else if let error = flash.releaseError {
                    Text(error).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if flash.release != nil {
                Button(l("Open Flash", "前往刷机", "カード書き込みを開く", "前往刷寫")) {
                    if !flash.isBusy && flash.confirming == nil { flash.source = .latest }
                    model.section = .flash
                }
            }
        }
        .padding(20)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func refresh() async {
        checking = true
        await model.checkForUpdates()
        checking = false
    }
}
