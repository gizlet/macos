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
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var confirmingDelete = false
    let board: OSBoard?
    let flash: FlashModel

    var body: some View {
        let available = board.flatMap(flash.availableImage)
        let cachedImage = board.flatMap { flash.installed[$0] }
        let cached = cachedImage?.releaseTag
        let needsBundle = board.map(flash.needsSystemBundle) ?? false
        let transfer = board.flatMap { flash.transfers[$0] }
        let name = board.map { board in
            let model = board.model.uppercased()
            return l("Gizlet OS (\(model))", "质子 OS（\(model)）", "Gizlet OS (\(model))", "質子 OS（\(model)）")
        } ?? l("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS")
        SystemUpdateItem {
            Image(systemName: "sdcard").font(.title).foregroundStyle(.secondary)
        } content: {
            UpdateStatusRow(detail: detail(cached: cached, cachedSize: cachedImage?.size, available: available)) {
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
                HStack(spacing: 8) {
                    if let transfer, let board {
                        ProgressView(value: transfer.fraction).progressViewStyle(.linear).frame(width: 100)
                        Button(l("Cancel", "取消", "キャンセル", "取消")) { flash.cancelDownload(board) }
                    } else {
                        if let board, available != nil, !flash.isCheckingRelease, flash.releaseError == nil {
                            Button(cached != nil
                                   ? l("Update", "更新", "更新", "更新")
                                   : l("Download", "下载", "ダウンロード", "下載")) {
                                Task { await flash.download(board) }
                            }
                            .disabled(!flash.canDownload(board))
                        } else if let board, needsBundle, !flash.isCheckingRelease, flash.releaseError == nil {
                            Button(l("Download", "下载", "ダウンロード", "下載")) {
                                Task { await flash.downloadSystem(board) }
                            }
                            .disabled(!flash.canDownload(board))
                        } else if board == nil || cached == nil {
                            Button(l("Check Now", "立即检查", "今すぐ確認", "立即檢查")) { Task { await flash.loadRelease(manual: true) } }
                                .disabled(flash.isCheckingRelease)
                        }
                        if let board, cached != nil {
                            Button(l("Delete…", "删除…", "削除…", "刪除…"), role: .destructive) {
                                confirmingDelete = true
                            }
                            .disabled(!flash.canDelete(board))
                            .help(deleteHelp(for: board))
                        }
                    }
                }
            }
        }
        .alert(l("Delete \(name) \(cached ?? "")?",
                 "删除 \(name) \(cached ?? "")？",
                 "\(name) \(cached ?? "") を削除しますか？",
                 "刪除 \(name) \(cached ?? "")？"),
               isPresented: $confirmingDelete) {
            Button(l("Delete", "删除", "削除", "刪除"), role: .destructive) {
                guard let board else { return }
                do {
                    try flash.deleteImage(board)
                } catch {
                    model.report(error, l("Could not delete \(name)", "无法删除\(name)", "\(name)を削除できませんでした", "無法刪除\(name)"))
                }
            }
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
        } message: {
            let sizeText = cachedImage.map { l.bytes($0.size) } ?? ""
            Text(l("Removes the downloaded image (\(sizeText)) from this Mac. You can download it again anytime.",
                   "将从这台 Mac 删除已下载的镜像（\(sizeText)）。之后可以随时重新下载。",
                   "ダウンロード済みのイメージ（\(sizeText)）をこの Mac から削除します。いつでも再ダウンロードできます。",
                   "將從這台 Mac 刪除已下載的映像檔（\(sizeText)）。之後可以隨時重新下載。"))
        }
    }

    private func deleteHelp(for board: OSBoard) -> String {
        if flash.isProtectedForPendingUpdate(board) {
            return l("In use by a pending card system update.", "正被卡上待执行的系统更新使用。", "カードで待機中のシステム更新が使用中です。", "正被卡上待執行的系統更新使用。")
        }
        if flash.isBusy {
            return l("Wait until the card operation finishes.", "请等待卡片操作完成。", "カードの操作が終わるまでお待ちください。", "請等待卡片操作完成。")
        }
        return ""
    }

    private func detail(cached: String?, cachedSize: UInt64?, available: OSImageRelease?) -> String? {
        if let error = flash.releaseError { return error }
        if let board, let error = flash.downloadErrors[board] { return error }
        let checked = flash.lastReleaseCheck.map(l.updateCheckTime)
        let size = cachedSize.map(l.bytes)
        if available != nil {
            let local = cached.map { l("On this Mac \($0)", "本机版本 \($0)", "保存済み \($0)", "本機版本 \($0)") }
                ?? l("Not downloaded", "尚未下载", "未ダウンロード", "尚未下載")
            return [local, size, checked].compactMap { $0 }.joined(separator: " · ")
        }
        return [size, checked].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
