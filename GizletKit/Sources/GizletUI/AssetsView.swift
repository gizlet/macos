import AppKit
import GizletCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - App Assets & Expansions Sheet / Section

/// Modal sheet opened from the Library tile menu to manage an installed app's DLCs and local assets.
struct AppAssetsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    let app: InstalledApp

    var body: some View {
        let currentApp = model.apps.first(where: { $0.id == app.id }) ?? app
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AppIcon(file: currentApp.icon, name: currentApp.manifest.name(for: l.tag), color: currentApp.manifest.color, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(currentApp.manifest.name(for: l.tag)).font(.title3.bold())
                    Text(l("Assets & Expansions", "资源与扩展包", "アセットと拡張パック", "資源與擴充包"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(l("Done", "完成", "完了", "完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                AppAssetsSection(app: currentApp, showHeader: false)
                    .padding(.vertical, 2)
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 300, idealHeight: 440)
        .onAppear { model.assetsModel.reload() }
    }
}

/// Reusable "Assets & Expansions" section embedded in App Detail (`StoreDetailView`) and `AppAssetsSheet`.
/// Displays each slot's localized title, status badge (`hosted`/`auto`/`manual`/`unpacked`/`offline`/`missing`),
/// drag-and-drop binding target, and slot actions.
struct AppAssetsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let app: InstalledApp
    var showHeader = true

    var body: some View {
        let states = model.assetsModel.slotStates(for: app)
        if !states.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if showHeader {
                    HStack {
                        Text(l("Assets & Expansions", "资源与扩展包", "アセットと拡張パック", "資源與擴充包"))
                            .font(.title2.bold())
                        Spacer()
                        Button {
                            Task { await model.assetsModel.scanNow() }
                        } label: {
                            if model.assetsModel.isScanning {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(l("Scanning…", "正在扫描…", "スキャン中…", "正在掃描…"))
                                }
                            } else {
                                Label(l("Scan Local Disk / Steam", "扫描本地磁盘 / Steam", "ローカルディスク / Steam をスキャン", "掃描本地磁碟 / Steam"),
                                      systemImage: "magnifyingglass")
                            }
                        }
                        .disabled(model.assetsModel.isScanning)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(Array(states.enumerated()), id: \.element.id) { index, state in
                        if index > 0 { Divider().padding(.leading, 48) }
                        AssetSlotRow(app: app, state: state)
                    }
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.6)))
                if app.manifest.splitAssets.contains(where: { !$0.download }) {
                    Text(l("Drop a folder, ROM, or archive onto a local slot to bind it. Unbinding never deletes your original files on disk.",
                           "可将本地文件夹、ROM 或压缩包直接拖到对应槽位进行绑定。解绑只会移除软链/克隆，绝不会删除原盘文件。",
                           "フォルダ・ROM・アーカイブをスロットにドロップして紐付けできます。解除してもディスク上の元ファイルは削除されません。",
                           "可將本地資料夾、ROM 或壓縮包直接拖到對應槽位進行綁定。解除綁定只會移除連結/複製，絕不會刪除原磁碟檔案。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AssetSlotRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let app: InstalledApp
    let state: AssetsModel.SlotState
    @State private var isDropTargeted = false

    var body: some View {
        let slot = state.slot
        let title = slot.displayTitle(for: l.tag)
        let running = model.isRunning(app.id)
        let appBusy = model.busyApps.contains(app.id) || state.isBusy

        HStack(alignment: .center, spacing: 12) {
            Image(systemName: slotIcon)
                .font(.title3)
                .foregroundStyle(statusColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).fontWeight(.medium)
                    if title != slot.name {
                        Text(slot.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    statusPill
                    if !slot.required {
                        Text(l("Optional", "可选", "任意", "可選"))
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(subtitleLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if state.isBusy, let progress = state.progress {
                    ProgressView(value: progress).frame(maxWidth: 220)
                }
            }

            Spacer(minLength: 8)

            actionButtons(running: running, busy: appBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private var slotIcon: String {
        switch state.slot.kind {
        case .dir: state.slot.download ? "puzzlepiece.extension.fill" : "folder.fill"
        case .file: "doc.fill"
        }
    }

    private var statusColor: Color {
        switch state.status {
        case .hosted: .green
        case .auto: .blue
        case .manual: .teal
        case .unpacked: .indigo
        case .offline: .orange
        case .missing: state.slot.required ? .red : .secondary
        }
    }

    private var statusPill: some View {
        let text: String = switch state.status {
        case .hosted: l("Hosted", "官方已安装", "インストール済み", "官方已安裝")
        case .auto: l("Auto", "自动识别", "自動検出", "自動辨識")
        case .manual: l("Manual", "手动绑定", "手動指定", "手動綁定")
        case .unpacked: l("Imported", "已导入", "インポート済み", "已匯入")
        case .offline: l("Offline", "离线", "オフライン", "離線")
        case .missing: state.slot.required
            ? l("Missing", "缺失", "未設定", "缺失")
            : l("Not installed", "未安装", "未インストール", "未安裝")
        }
        return Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(statusColor.opacity(0.14), in: Capsule())
            .foregroundStyle(statusColor)
    }

    private var subtitleLine: String {
        var parts: [String] = []
        let mountDisplay = state.slot.mount.isEmpty ? "/" : state.slot.mount
        parts.append(mountDisplay)
        if state.slot.download, let size = state.slot.size {
            parts.append(l.bytes(size))
        }
        if let binding = state.status.binding {
            parts.append(binding.displayPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
        } else if !state.slot.download {
            parts.append(l("Local file/folder required on this Mac", "需要本机已有游戏文件", "この Mac 上のローカルファイルが必要です", "需要本機已有遊戲檔案"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func actionButtons(running: Bool, busy: Bool) -> some View {
        let slot = state.slot
        let assets = model.assetsModel!
        HStack(spacing: 6) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                switch state.status {
                case .hosted:
                    if !slot.required {
                        Button(l("Uninstall DLC", "卸载扩展包", "DLC を削除", "解除安裝擴充包"), role: .destructive) {
                            assets.uninstallDLC(app: app, slot: slot)
                        }
                        .controlSize(.small)
                        .disabled(running)
                    }
                    if slot.isLocalMountable {
                        pickLocalButton(disabled: running)
                    }
                case .auto, .manual, .unpacked, .offline:
                    pickLocalButton(disabled: running)
                    Button(l("Unbind", "解绑", "解除", "解除綁定")) {
                        assets.unbind(app: app, slot: slot)
                    }
                    .controlSize(.small)
                    .disabled(running)
                    if slot.download && model.origin(of: app.id) != nil {
                        Button(l("Download DLC", "下载扩展包", "DLC をダウンロード", "下載擴充包")) {
                            Task { await assets.downloadDLC(app: app, slot: slot) }
                        }
                        .controlSize(.small)
                        .disabled(running)
                    }
                case .missing:
                    if slot.download && model.origin(of: app.id) != nil {
                        Button(l("Download DLC", "下载扩展包", "DLC をダウンロード", "下載擴充包")) {
                            Task { await assets.downloadDLC(app: app, slot: slot) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(running)
                    }
                    pickLocalButton(disabled: running)
                    Button(l("Import .zip/.gzla…", "导入 .zip/.gzla…", ".zip/.gzla をインポート…", "匯入 .zip/.gzla…")) {
                        chooseArchiveToImport()
                    }
                    .controlSize(.small)
                    .disabled(running)
                }
            }
        }
    }

    private func pickLocalButton(disabled: Bool) -> some View {
        let label = state.slot.kind == .dir
            ? l("Pick Folder…", "选择文件夹…", "フォルダを選択…", "選擇資料夾…")
            : l("Pick File…", "选择文件…", "ファイルを選択…", "選擇檔案…")
        return Button(label) { chooseLocalSource() }
            .controlSize(.small)
            .disabled(disabled)
    }

    private func chooseLocalSource() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = state.slot.kind == .file
        panel.canChooseDirectories = state.slot.kind == .dir
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = l("Bind", "绑定", "指定", "綁定")
        let title = state.slot.displayTitle(for: l.tag)
        panel.message = state.slot.kind == .dir
            ? l("Choose the local folder for \(title).", "选择「\(title)」对应的本地文件夹。", "「\(title)」に対応するローカルフォルダを選んでください。", "選擇「\(title)」對應的本地資料夾。")
            : l("Choose the local file (or single-ROM .zip) for \(title).", "选择「\(title)」对应的本地文件（或单 ROM .zip）。", "「\(title)」に対応するローカルファイル（または単一 ROM の .zip）を選んでください。", "選擇「\(title)」對應的本地檔案（或單一 ROM .zip）。")
        let assets = model.assetsModel!
        let app = self.app
        let slot = state.slot
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                assets.bindManual(app: app, slot: slot, url: url)
            }
        }
    }

    private func chooseArchiveToImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = l("Import", "导入", "インポート", "匯入")
        let title = state.slot.displayTitle(for: l.tag)
        panel.message = l("Choose a .zip or .gzla archive to unpack for \(title).", "选择要解压导入到「\(title)」的 .zip 或 .gzla 压缩包。", "「\(title)」に展開する .zip または .gzla アーカイブを選んでください。", "選擇要解壓匯入到「\(title)」的 .zip 或 .gzla 壓縮包。")
        let assets = model.assetsModel!
        let app = self.app
        let slot = state.slot
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                await assets.importArchive(app: app, slot: slot, url: url)
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        let assets = model.assetsModel!
        let app = self.app
        let slot = state.slot
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL? = {
                if let data = item as? Data {
                    return URL(dataRepresentation: data, relativeTo: nil)
                }
                return item as? URL
            }()
            guard let url else { return }
            Task { @MainActor in
                if slot.kind == .dir && (url.pathExtension.lowercased() == "zip" || url.pathExtension.lowercased() == "gzla") {
                    await assets.importArchive(app: app, slot: slot, url: url)
                } else {
                    assets.bindManual(app: app, slot: slot, url: url)
                }
            }
        }
        return true
    }
}

// MARK: - Settings: Manual Local Asset Scanner & Custom Scan Roots

struct LocalAssetsSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let assets = model.assetsModel!
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l("Local Game Files Index", "本地游戏文件索引", "ローカルゲームファイル索引", "本地遊戲檔案索引"))
                        .fontWeight(.medium)
                    Text(indexSummary(assets))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await assets.scanNow() }
                } label: {
                    if assets.isScanning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(l("Scanning…", "正在扫描…", "スキャン中…", "正在掃描…"))
                        }
                    } else {
                        Text(l("Scan Disk / Steam / TF Card to Rebuild Index",
                               "扫描磁盘 / Steam / TF 卡重建索引",
                               "ディスク / Steam / TF カードをスキャンして索引を再構築",
                               "掃描磁碟 / Steam / TF 卡重建索引"))
                    }
                }
                .disabled(assets.isScanning)
            }

            if let report = assets.lastScanReport {
                let ms = Int((report.durationSeconds * 1000).rounded())
                Label(l("Last scan: \(report.matchedSlots) matched slots across \(report.scannedVolumes) volumes (\(report.filesInspected) files, \(ms) ms).",
                        "上次扫描：在 \(report.scannedVolumes) 个磁盘卷中找到 \(report.matchedSlots) 个匹配槽位（检查了 \(report.filesInspected) 个文件，耗时 \(ms) ms）。",
                        "前回スキャン：\(report.scannedVolumes) ボリュームから \(report.matchedSlots) スロット一致（\(report.filesInspected) ファイル、\(ms) ms）。",
                        "上次掃描：在 \(report.scannedVolumes) 個磁碟卷中找到 \(report.matchedSlots) 個符合槽位（檢查了 \(report.filesInspected) 個檔案，耗時 \(ms) ms）。"),
                      systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            if let scanError = assets.scanError {
                Label(scanError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            let discovered = assets.discoveredUninstalledApps
            if !discovered.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(l("Available in Store", "可在商店安装", "ストアで入手可能", "可在商店安裝"))
                        .font(.callout.weight(.medium))
                    Text(l("Local files on disk matched rules for these uninstalled gizlets.",
                           "本地文件匹配了以下未安装应用的规则，可前往商店安装。",
                           "ディスク上のローカルファイルが次の未インストールアプリのルールに一致しました。",
                           "本地檔案符合以下未安裝應用的規則，可前往商店安裝。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(discovered) { item in
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.app")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.displayName(for: l.tag))
                                    .font(.callout)
                                Text(item.repo)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button(l("View in Store", "前往商店", "ストアで見る", "前往商店")) {
                                assets.openInStore(item)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            if !assets.steamRoots.isEmpty {
                LabeledContent(l("Steam libraries", "Steam 游戏库", "Steam ライブラリ", "Steam 遊戲庫")) {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(assets.steamRoots, id: \.path) { url in
                            Text(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }

            if !assets.detectedCardVolumes.isEmpty {
                LabeledContent(l("TF card readers", "已挂载读卡器卷", "マウント済み TF カード", "已掛載讀卡機卷")) {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(assets.detectedCardVolumes, id: \.path) { url in
                            Text(url.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(l("Custom scan folders", "自定义扫描目录", "カスタムスキャンフォルダ", "自訂掃描目錄"))
                        .font(.callout)
                    Spacer()
                    Button(l("Add Folder…", "添加目录…", "フォルダを追加…", "新增資料夾…")) {
                        chooseCustomScanRoot()
                    }
                    .controlSize(.small)
                }
                if assets.customRoots.isEmpty {
                    Text(l("No custom folders added yet. Steam libraries and mounted EASYROMS / EEROMS volumes are scanned when you click Rebuild Index.",
                           "尚未添加自定义目录。点击重建索引时会扫描 Steam 库和已插入的 EASYROMS / EEROMS 读卡器卷。",
                           "カスタムフォルダはまだありません。索引を再構築すると Steam ライブラリや EASYROMS / EEROMS ボリュームをスキャンします。",
                           "尚未新增自訂目錄。點擊重建索引時會掃描 Steam 庫與已插入的 EASYROMS / EEROMS 讀卡機卷。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(assets.customRoots, id: \.path) { url in
                        HStack {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            Text(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button(l("Remove", "移除", "削除", "移除")) {
                                assets.removeCustomRoot(url)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .onAppear { assets.reload() }
    }

    private func indexSummary(_ assets: AssetsModel) -> String {
        let vols = assets.index.volumes.count
        let matches = assets.totalIndexedMatches
        if vols == 0 {
            return l("Not scanned yet. Scanning only runs when you click the button.",
                     "尚未扫描。索引重建仅在你手动点击按钮时运行，不会在后台自动扫盘。",
                     "未スキャンです。バックグラウンド自動スキャンは行わず、ボタンを押したときだけ実行されます。",
                     "尚未掃描。索引重建僅在你手動點擊按鈕時執行，不會在背景自動掃描磁碟。")
        }
        return l("\(matches) cached matches across \(vols) \(vols == 1 ? "volume" : "volumes")",
                 "已缓存 \(vols) 个磁盘卷中的 \(matches) 个匹配项",
                 "\(vols) ボリュームから \(matches) 件のキャッシュ済み一致",
                 "已快取 \(vols) 個磁碟卷中的 \(matches) 個符合項目")
    }

    private func chooseCustomScanRoot() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = l("Add", "添加", "追加", "新增")
        panel.message = l("Choose a folder containing your games or ROMs to include in manual scans.",
                          "选择包含你已有游戏或 ROM 的文件夹，加入手动扫描列表。",
                          "手動スキャンに含めるゲームや ROM のフォルダを選んでください。",
                          "選擇包含你已有遊戲或 ROM 的資料夾，加入手動掃描清單。")
        let assets = model.assetsModel!
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                assets.addCustomRoot(url)
            }
        }
    }
}
