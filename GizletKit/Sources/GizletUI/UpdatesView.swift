import GizletCore
import SwiftUI

struct UpdatesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var checking = false

    var body: some View {
        let pending = model.apps.filter { model.appUpdates[$0.id] != nil }
        PageScroll(title: l("Updates", "更新", "更新", "更新")) {
            systemUpdates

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
                        let update = model.appUpdates[app.id]
                        HStack(spacing: 14) {
                            AppIcon(file: app.icon, name: app.manifest.name, color: app.manifest.color, size: 56)
                                .devBadge(model.channel(of: app.id) == .dev, compact: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.manifest.name(for: l.tag)).font(.headline)
                                Text("\(app.manifest.version) → \(update?.version ?? "")").font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.busyApps.contains(app.id) {
                                ProgressView().controlSize(.small)
                            } else if let update {
                                Button(update.actionTitle(l)) { Task { await model.upgrade(app.id) } }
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

    private var systemUpdates: some View {
        let flash = model.flashModel!
        return VStack(alignment: .leading, spacing: 12) {
            Text(l("System Updates", "系统更新", "システムアップデート", "系統更新")).font(.title2.bold())
            VStack(alignment: .leading, spacing: 0) {
                SystemUpdateItem {
                    Image(nsImage: NSApp.applicationIconImage).resizable()
                } content: {
                    UpdateSettings()
                }
                if flash.boards.isEmpty {
                    Divider()
                    OSImageUpdateRow(board: nil, flash: flash)
                }
                ForEach(flash.boards, id: \.self) { board in
                    Divider()
                    OSImageUpdateRow(board: board, flash: flash)
                }
            }
            .padding(.horizontal, 20)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func refresh() async {
        checking = true
        await model.checkForUpdates()
        checking = false
    }
}

private struct SystemUpdateItem<Icon: View, Content: View>: View {
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 76
    @ViewBuilder var icon: Icon
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 16) {
            icon.frame(width: 48, height: 48).accessibilityHidden(true)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: rowHeight)
    }
}

private struct OSImageUpdateRow: View {
    @Environment(\.l) private var l
    let board: OSBoard?
    let flash: FlashModel

    var body: some View {
        let available = board.flatMap(flash.availableImage)
        let cached = board.flatMap { flash.installed[$0]?.releaseTag }
        let transfer = board.flatMap { flash.transfers[$0] }
        let name = board.map { board in
            let model = board.model.uppercased()
            return l("Gizlet OS (\(model))", "质子 OS（\(model)）", "Gizlet OS (\(model))", "質子 OS（\(model)）")
        } ?? l("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS")
        SystemUpdateItem {
            Image(systemName: "sdcard").font(.title).foregroundStyle(.secondary)
        } content: {
            UpdateStatusRow(detail: detail(cached: cached, available: available)) {
                if let transfer {
                    Text(transfer.phase == .downloading
                         ? l("Downloading \(name)…", "正在下载\(name)…", "\(name)をダウンロード中…", "正在下載\(name)…")
                         : l("Preparing \(name)…", "正在准备\(name)…", "\(name)を準備中…", "正在準備\(name)…"))
                } else if flash.isCheckingRelease {
                    Text(l("Checking \(name)…", "正在检查\(name)…", "\(name)を確認中…", "正在檢查\(name)…"))
                } else if flash.releaseError == nil, let available {
                    Text(l("\(name) \(available.tag) is available", "\(name) \(available.tag) 可下载", "\(name) \(available.tag)をダウンロードできます", "\(name) \(available.tag) 可下載"))
                } else if let board, let cached, flash.releaseError == nil, flash.releases[board]?.tag == cached {
                    Text(l("\(name) \(cached) is up to date", "\(name) \(cached) 已是最新版本", "\(name) \(cached)は最新です", "\(name) \(cached) 已是最新版本"))
                } else {
                    Text([name, cached].compactMap { $0 }.joined(separator: " "))
                }
            } action: {
                if let transfer {
                    ProgressView(value: transfer.fraction).progressViewStyle(.linear).frame(width: 100)
                } else if let board, available != nil, !flash.isCheckingRelease, flash.releaseError == nil {
                    Button(l("Download", "下载", "ダウンロード", "下載")) { Task { await flash.download(board) } }
                        .disabled(!flash.canDownload(board))
                } else {
                    Button(l("Check Now", "立即检查", "今すぐ確認", "立即檢查")) { Task { await flash.loadRelease(manual: true) } }
                        .disabled(flash.isCheckingRelease)
                }
            }
        }
    }

    private func detail(cached: String?, available: OSImageRelease?) -> String? {
        if let error = flash.releaseError { return error }
        if let board, let error = flash.downloadErrors[board] { return error }
        let checked = flash.lastReleaseCheck.map(l.updateCheckTime)
        guard available != nil else { return checked }
        let local = cached.map { l("On this Mac \($0)", "本机版本 \($0)", "保存済み \($0)", "本機版本 \($0)") }
            ?? l("Not downloaded", "尚未下载", "未ダウンロード", "尚未下載")
        return [local, checked].compactMap { $0 }.joined(separator: " · ")
    }
}
