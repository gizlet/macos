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
        let chipBoards = flash.updatesBoards
        return VStack(alignment: .leading, spacing: 14) {
            Text(l("System Updates", "系统更新", "システムアップデート", "系統更新")).font(.title2.bold())

            // Desktop Launcher card (single track).
            VStack(alignment: .leading, spacing: 0) {
                SystemUpdateItem {
                    Image(nsImage: NSApp.applicationIconImage).resizable()
                } content: {
                    UpdateSettings()
                }
            }
            .padding(.horizontal, 20)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            // Gizlet OS Images section: grouped by SoC chip, with separate Stable & Dev rows per chip.
            VStack(alignment: .leading, spacing: 4) {
                Text(l("Gizlet OS Images", "质子 OS 镜像", "Gizlet OS イメージ", "質子 OS 映像檔"))
                    .font(.title3.bold())
                Text(l("Each chip provides independent Stable (recommended) and Dev (early testing) tracks.",
                       "每个芯片提供独立的稳定版（推荐）与开发版（抢先测试）镜像通道，互不覆盖。",
                       "各チップで安定版（推奨）と開発版（先行テスト）のイメージを個別に管理できます。",
                       "每個晶片提供獨立的穩定版（推薦）與開發版（搶先測試）映像檔通道，互不覆蓋。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)

            if chipBoards.isEmpty {
                OSImagesEmptyCard(flash: flash)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(chipBoards, id: \.self) { board in
                        OSChipUpdateCard(board: board, flash: flash)
                    }
                }
            }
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

private struct OSImagesEmptyCard: View {
    @Environment(\.l) private var l
    let flash: FlashModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SystemUpdateItem {
                Image(systemName: "sdcard").font(.title).foregroundStyle(.secondary)
            } content: {
                UpdateStatusRow(detail: flash.releaseError(for: .stable) ?? flash.releaseError(for: .dev)) {
                    if flash.isCheckingRelease {
                        Text(l("Checking Gizlet OS…", "正在检查质子 OS…", "Gizlet OS を確認中…", "正在檢查質子 OS…"))
                    } else {
                        Text(l("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS"))
                    }
                } action: {
                    Button(l("Check Now", "立即检查", "今すぐ確認", "立即檢查")) {
                        Task { await flash.loadRelease(manual: true) }
                    }
                    .disabled(flash.isCheckingRelease)
                }
            }
        }
        .padding(.horizontal, 20)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct OSChipUpdateCard: View {
    @Environment(\.l) private var l
    let board: OSBoard
    let flash: FlashModel

    private var cachedSummary: String? {
        let hasStable = flash.installed(for: .stable)[board] != nil
        let hasDev = flash.installed(for: .dev)[board] != nil
        switch (hasStable, hasDev) {
        case (true, true):
            return l("2 tracks cached", "已下载 2 个通道", "2 チャンネル保存済み", "已下載 2 個通道")
        case (true, false):
            return l("Stable cached", "已下载稳定版", "安定版を保存済み", "已下載穩定版")
        case (false, true):
            return l("Dev cached", "已下载开发版", "開発版を保存済み", "已下載開發版")
        case (false, false):
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "cpu")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(board.displayName)
                    .font(.headline)
                Spacer()
                if let summary = cachedSummary {
                    CardTag(text: summary, color: .secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            OSTrackRow(board: board, channel: .stable, flash: flash)

            Divider()

            OSTrackRow(board: board, channel: .dev, flash: flash)
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct OSTrackRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var confirmingDelete = false
    let board: OSBoard
    let channel: OSReleaseChannel
    let flash: FlashModel

    private var accentColor: Color {
        channel == .stable ? .green : .orange
    }

    private var trackTitle: String {
        let chip = board.displayName
        let ch = channel.name(l)
        return l("Gizlet OS (\(chip) · \(ch))", "质子 OS（\(chip) · \(ch)）", "Gizlet OS (\(chip) · \(ch))", "質子 OS（\(chip) · \(ch)）")
    }

    var body: some View {
        let available = flash.availableImage(for: board, channel: channel)
        let cachedImage = flash.installed(for: channel)[board]
        let cached = cachedImage?.releaseTag
        let remote = flash.releases(for: channel)[board]
        let needsBundle = flash.needsSystemBundle(for: board, channel: channel)
        let transfer = flash.transfer(for: board, channel: channel)
        let channelError = flash.releaseError(for: channel)
        let devSameAsStable = channel == .dev && flash.devMatchesStable(for: board)
        let noDevCardYet = channel == .dev && remote == nil && channelError == nil && flash.lastReleaseCheck(for: .dev) != nil

        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(accentColor.opacity(channel == .stable ? 0.85 : 0.9))
                .frame(width: 3, height: 34)
                .accessibilityHidden(true)

            UpdateStatusRow(detail: detail(cached: cached, cachedSize: cachedImage?.size, available: available, remote: remote,
                                           channelError: channelError, noDevCardYet: noDevCardYet)) {
                HStack(spacing: 8) {
                    CardTag(text: channel.name(l), color: accentColor)
                    statusHeading(transfer: transfer, available: available, cached: cached, remote: remote,
                                  channelError: channelError, noDevCardYet: noDevCardYet)
                    if devSameAsStable, transfer == nil, channelError == nil {
                        CardTag(text: l("Same as Stable", "与稳定版一致", "安定版と同一", "與穩定版一致"), color: .secondary)
                    }
                }
            } action: {
                HStack(spacing: 8) {
                    if let transfer {
                        ProgressView(value: transfer.fraction).progressViewStyle(.linear).frame(width: 100)
                        Button(l("Cancel", "取消", "キャンセル", "取消")) { flash.cancelDownload(board, channel: channel) }
                    } else {
                        if available != nil, !flash.isCheckingRelease, channelError == nil {
                            Button(cached != nil
                                   ? l("Update", "更新", "更新", "更新")
                                   : l("Download", "下载", "ダウンロード", "下載")) {
                                Task { await flash.download(board, channel: channel) }
                            }
                            .disabled(!flash.canDownload(board, channel: channel))
                        } else if needsBundle, !flash.isCheckingRelease, channelError == nil {
                            Button(l("Download", "下载", "ダウンロード", "下載")) {
                                Task { await flash.downloadSystem(board, channel: channel) }
                            }
                            .disabled(!flash.canDownload(board, channel: channel))
                        } else if cached == nil && remote == nil {
                            Button(l("Check Now", "立即检查", "今すぐ確認", "立即檢查")) {
                                Task { await flash.loadRelease(manual: true) }
                            }
                            .disabled(flash.isCheckingRelease)
                        }
                        if cached != nil {
                            Button(l("Delete…", "删除…", "削除…", "刪除…"), role: .destructive) {
                                confirmingDelete = true
                            }
                            .disabled(!flash.canDelete(board, channel: channel))
                            .help(deleteHelp)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(channel == .dev ? Color.orange.opacity(0.05) : Color.clear)
        .alert(l("Delete \(trackTitle) \(cached ?? "")?",
                 "删除\(trackTitle) \(cached ?? "")？",
                 "\(trackTitle) \(cached ?? "") を削除しますか？",
                 "刪除\(trackTitle) \(cached ?? "")？"),
               isPresented: $confirmingDelete) {
            Button(l("Delete", "删除", "削除", "刪除"), role: .destructive) {
                do {
                    try flash.deleteImage(board, channel: channel)
                } catch {
                    model.report(error, l("Could not delete \(trackTitle)", "无法删除\(trackTitle)", "\(trackTitle)を削除できませんでした", "無法刪除\(trackTitle)"))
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

    @ViewBuilder
    private func statusHeading(transfer: FlashModel.Transfer?, available: OSImageRelease?, cached: String?,
                               remote: OSImageRelease?, channelError: String?, noDevCardYet: Bool) -> some View {
        if let transfer {
            let tag = transfer.tag ?? ""
            if transfer.system {
                Text(l("Downloading Runtime & Launcher \(tag)…", "正在下载 Runtime 和 Launcher \(tag)…", "Runtime と Launcher \(tag) をダウンロード中…", "正在下載 Runtime 和 Launcher \(tag)…"))
            } else if transfer.phase == .downloading {
                Text(l("Downloading \(tag)…", "正在下载 \(tag)…", "\(tag) をダウンロード中…", "正在下載 \(tag)…"))
            } else {
                Text(l("Preparing \(tag)…", "正在准备 \(tag)…", "\(tag) を準備中…", "正在準備 \(tag)…"))
            }
        } else if flash.isCheckingRelease {
            Text(l("Checking…", "正在检查…", "確認中…", "正在檢查…"))
        } else if channelError == nil, let available {
            Text(l("\(available.tag) is available", "\(available.tag) 可下载", "\(available.tag) をダウンロードできます", "\(available.tag) 可下載"))
        } else if let cached, channelError == nil, remote?.tag == cached {
            Text(l("\(cached) is up to date", "\(cached) 已是最新", "\(cached) は最新です", "\(cached) 已是最新"))
        } else if let cached {
            Text(cached)
        } else if noDevCardYet {
            Text(l("No Dev card image yet", "暂无开发版刷卡镜像", "開発版カードイメージはまだありません", "暫無開發版刷卡映像檔"))
                .foregroundStyle(.secondary)
        } else {
            Text(l("Not downloaded", "尚未下载", "未ダウンロード", "尚未下載"))
                .foregroundStyle(.secondary)
        }
    }

    private var deleteHelp: String {
        if flash.isProtectedForPendingUpdate(board, channel: channel) {
            return l("In use by a pending card system update.", "正被卡上待执行的系统更新使用。", "カードで待機中のシステム更新が使用中です。", "正被卡上待執行的系統更新使用。")
        }
        if flash.isBusy {
            return l("Wait until the card operation finishes.", "请等待卡片操作完成。", "カードの操作が終わるまでお待ちください。", "請等待卡片操作完成。")
        }
        return ""
    }

    private func detail(cached: String?, cachedSize: UInt64?, available: OSImageRelease?,
                        remote: OSImageRelease?, channelError: String?, noDevCardYet: Bool) -> String? {
        if let channelError { return channelError }
        if let error = flash.downloadError(for: board, channel: channel) { return error }
        let checked = flash.lastReleaseCheck(for: channel).map(l.updateCheckTime)
        let size = cachedSize.map(l.bytes)
        if let available {
            let local = cached.map { l("On this Mac \($0)", "本机版本 \($0)", "保存済み \($0)", "本機版本 \($0)") }
                ?? l("Not downloaded", "尚未下载", "未ダウンロード", "尚未下載")
            let remoteSize = cached == nil ? l.bytes(available.bytes) : size
            return [local, remoteSize, checked].compactMap { $0 }.joined(separator: " · ")
        }
        if noDevCardYet && cached == nil {
            return checked
        }
        return [size, checked].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
