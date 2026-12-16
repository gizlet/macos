import GizletCore
import SwiftUI

/// What is installed on this Mac, favorites and recently played first.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var selection: String?
    @State private var uninstalling: InstalledApp?
    @State private var managingAssets: InstalledApp?
    @State private var reordering = false
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        PageScroll(title: l("Library", "游戏库", "ライブラリ", "遊戲庫"), subtitle: l("\(l.name(of: model.profile))'s games and apps", "\(l.name(of: model.profile)) 的游戏和应用", "\(l.name(of: model.profile))のゲームとアプリ", "\(l.name(of: model.profile)) 的遊戲和應用")) {
            let visible = model.visibleApps
            let favoriteCount = model.showFavoritesOnly ? model.favoriteOrder.ids.count : 0
            HStack(spacing: 12) {
                Picker(l("Show", "显示", "表示", "顯示"), selection: $model.showFavoritesOnly) {
                    Text(l("All", "全部", "すべて", "全部")).tag(false)
                    Text(l("Favorites", "收藏", "お気に入り", "收藏")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if favoriteCount > 1 {
                    Button { reordering = true } label: {
                        Label(l("Reorder…", "排序…", "並べ替え…", "排序…"), systemImage: "arrow.up.arrow.down")
                    }
                }
            }

            if model.apps.isEmpty {
                EmptyState(symbol: "gamecontroller", title: l("Your library is empty", "游戏库还是空的", "ライブラリは空です", "遊戲庫還是空的"),
                           message: l("Get games and apps that run on this Mac from Discover, or install a .gzl package from a file.",
                                      "从“发现”获取适合这台 Mac 的游戏和应用，或从文件安装 .gzl 软件包。", "「見つける」からこのMacで動作するゲームやアプリを入手するか、.gzlパッケージをファイルからインストールしてください。", "從“發現”獲取適合這台 Mac 的遊戲和應用，或從檔案安裝 .gzl 軟體套件。")) {
                    HStack {
                        Button(l("Discover", "去发现", "見つける", "去發現")) { model.section = .discover }.buttonStyle(.borderedProminent)
                        Button(l("Install Package…", "安装软件包…", "パッケージをインストール…", "安裝軟體套件…")) { model.requestImport = true }
                    }
                }
            } else if favoriteCount > 0 && visible.isEmpty {
                EmptyState(symbol: "star", title: l("No favorites installed", "尚未安装收藏的应用", "インストール済みのお気に入りはありません", "尚未安裝收藏的應用"),
                           message: l("Install a favorite on this Mac to see it here.", "在这台 Mac 上安装收藏的应用后，就会显示在这里。", "お気に入りをこのMacにインストールすると、ここに表示されます。", "在這台 Mac 上安裝收藏的應用後，就會顯示在這裡。"))
            } else if visible.isEmpty {
                EmptyState(symbol: "star", title: l("No favorites", "没有收藏", "お気に入りはまだありません", "沒有收藏"), message: l("Star a game to keep it at the front.", "收藏游戏，让它排在最前面。", "ゲームをお気に入りに追加すると先頭に表示されます。", "收藏遊戲，讓它排在最前面。"))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 340), spacing: 22)], alignment: .leading, spacing: 26) {
                    ForEach(visible) { app in
                        LibraryTile(app: app, selected: selection == app.id) { menu(for: app) }
                            .onTapGesture(count: 2) { model.launch(app) }
                            .simultaneousGesture(TapGesture().onEnded { selection = app.id; focused = true })
                    }
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(.return) {
                    guard let app = model.visibleApps.first(where: { $0.id == selection }) else { return .ignored }
                    model.launch(app)
                    return .handled
                }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    move(press.key)
                    return .handled
                }
            }
        }
        .sheet(isPresented: $reordering) { FavoriteOrderSheet(draft: model.favoriteOrder) }
        .sheet(item: $managingAssets) { app in AppAssetsSheet(app: app) }
        .onChange(of: model.profile.id) { reordering = false }
        .toolbar {
            ToolbarItemGroup {
                Button { model.requestImport = true } label: { Label(l("Install Package", "安装软件包", "パッケージをインストール", "安裝軟體套件"), systemImage: "square.and.arrow.down") }
                    .help(l("Install a .gzl package from a file", "从文件安装 .gzl 软件包", ".gzlパッケージをファイルからインストール", "從檔案安裝 .gzl 軟體套件"))
            }
        }
        .task {
            await model.storeModel.load()
            await model.checkAppUpdates()
            await model.storeModel.refreshInstalledDetails()
        }
        .modifier(UninstallConfirmation(uninstalling: $uninstalling))
    }

    @ViewBuilder private func menu(for app: InstalledApp) -> some View {
        if model.isRunning(app.id) {
            Button(l("Quit", "退出", "終了", "退出")) { model.stop(app.id) }
        } else {
            Button(l("Play", "开始", "プレイ", "開始")) { model.launch(app) }
        }
        Button(model.isFavorite(app.id) ? l("Remove from Favorites", "取消收藏", "お気に入りから削除", "取消收藏") : l("Add to Favorites", "收藏", "お気に入りに追加", "收藏")) { model.toggleFavorite(app.id) }
        if let update = model.appUpdates[app.id] {
            Button(update.actionTitle(l, versioned: true)) { Task { await model.upgrade(app.id) } }
                .disabled(model.busyApps.contains(app.id))
        }
        if let origin = model.storeOrigins[app.id] {
            ChannelPicker(appID: app.id, current: origin.channel, channels: model.storeModel.channels(of: origin.repo))
        }
        if !app.manifest.splitAssets.isEmpty {
            Button(l("Assets & Expansions…", "资源与扩展包…", "アセットと拡張パック…", "資源與擴充包…")) {
                managingAssets = app
            }
        }
        Divider()
        Button(l("Show Saves in Finder", "在访达中显示存档", "Finderでセーブデータを表示", "在訪達中顯示存檔")) {
            let saves = model.profileStore.saveDirectory(for: app.id)
            try? FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([saves])
        }
        Divider()
        UninstallButton(app: app, uninstalling: $uninstalling)
    }

    private func move(_ key: KeyEquivalent) {
        let apps = model.visibleApps
        guard !apps.isEmpty else { return }
        guard let current = apps.firstIndex(where: { $0.id == selection }) else {
            selection = apps[0].id
            return
        }
        let step = key == .leftArrow ? -1 : key == .rightArrow ? 1 : key == .upArrow ? -3 : 3
        selection = apps[max(0, min(apps.count - 1, current + step))].id
    }
}

struct UninstallButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let app: InstalledApp
    @Binding var uninstalling: InstalledApp?

    var body: some View {
        let name = app.manifest.name(for: l.tag)
        let title = l("Uninstall…", "卸载…", "アンインストール…", "解除安裝…")
        let running = model.isRunning(app.id)
        let busy = model.busyApps.contains(app.id)
        Button(role: .destructive) { uninstalling = app } label: {
            Label(title, systemImage: "trash")
        }
        .disabled(running || busy)
        .help(running ? l.describe(RunningApps.Refusal.running(name)) : busy ? l.describe(RunningApps.Refusal.busy(name)) : title)
    }
}

struct UninstallConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Binding var uninstalling: InstalledApp?

    func body(content: Content) -> some View {
        let name = uninstalling?.manifest.name(for: l.tag) ?? ""
        content.confirmationDialog(l("Uninstall \(name)?", "卸载\(name)？", "\(name)をアンインストールしますか？", "解除安裝\(name)？"),
                                   isPresented: Binding(get: { uninstalling != nil }, set: { if !$0 { uninstalling = nil } }),
                                   titleVisibility: .visible, presenting: uninstalling) { app in
            Button(l("Uninstall", "卸载", "アンインストール", "解除安裝"), role: .destructive) { model.uninstall(app.id) }
        } message: { _ in
            Text(l("This removes the app from this Mac for all profiles. Each profile keeps its saves.",
                   "将从这台 Mac 上卸载该应用，所有 Profile 的存档都会保留。",
                   "このMacのすべてのプロフィールからアプリを削除します。各プロフィールのセーブデータは保持されます。",
                   "將從這台 Mac 上解除安裝此應用，所有 Profile 的存檔都會保留。"))
        }
    }
}

/// A native movable List keeps the grip draggable and scrolls during long drags.
/// Only Save commits the draft. Escape or closing the sheet discards it.
struct FavoriteOrderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var draft: FavoriteOrder
    @State private var saveError: String?

    var body: some View {
        let installed = Dictionary(uniqueKeysWithValues: model.apps.map { ($0.id, $0) })
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityHidden(true)
                Text(l("Reorder Favorites", "收藏排序", "お気に入りの並べ替え", "收藏排序"))
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(draft.changed ? l("Unsaved changes", "有改动尚未保存", "未保存の変更があります", "有變更尚未儲存")
                                   : l("Drag a handle or use the buttons.", "拖动行首手柄或使用右侧按钮。", "ドラッグか右のボタンで移動できます。", "拖曳行首把手或使用右側按鈕。"))
                    .foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(draft.ids.enumerated()), id: \.element) { index, id in
                        row(id, installed: installed[id], index: index) { position in
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                draft.move(id, to: position)
                            }
                            // Wait for the List to lay out the new position before following it.
                            DispatchQueue.main.async { proxy.scrollTo(id) }
                        }
                    }
                    .onMove { offsets, destination in draft.move(from: offsets, to: destination) }
                }
                .listStyle(.inset)
                .frame(height: min(CGFloat(draft.ids.count) * 52 + 16, 360))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            }
            HStack {
                if let saveError {
                    Label(l("Couldn’t save the order.", "无法保存排序。", "順序を保存できませんでした。", "無法儲存排序。"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).help(saveError).accessibilityHint(saveError)
                }
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(saveError == nil ? l("Save", "保存", "保存", "儲存") : l("Retry", "重试", "再試行", "重試"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.changed)
            }
        }
        .onChange(of: draft.ids) { saveError = nil }
        .frame(width: 530)
        .padding(20)
    }

    private func row(_ id: String, installed: InstalledApp?, index: Int, move: @escaping (Int) -> Void) -> some View {
        let record = model.handheldModel.records[id]
        let name = installed?.manifest.name(for: l.tag) ?? record?.name(for: l.tag) ?? id
        let up = l("Move Up", "上移", "上へ", "上移")
        let down = l("Move Down", "下移", "下へ", "下移")
        let top = l("Move to Top", "置顶", "先頭へ", "置頂")
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .frame(width: 20, height: 36).contentShape(Rectangle())
                .foregroundStyle(.secondary).accessibilityHidden(true)
            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                .frame(minWidth: 20, alignment: .trailing)
            AppIcon(file: installed?.icon ?? model.handheldModel.favorites.savedIcon(id), name: name,
                    color: installed?.manifest.color ?? record?.color, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline).lineLimit(1).help(name)
                if installed == nil {
                    Text(l("Not installed on this Mac", "未在这台 Mac 上安装", "このMacには未インストール", "未在這台 Mac 上安裝"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Button(top) { move(0) }.disabled(index == 0)
                Button(up, systemImage: "chevron.up") { move(index - 1) }
                    .labelStyle(.iconOnly).help(up).disabled(index == 0)
                Button(down, systemImage: "chevron.down") { move(index + 1) }
                    .labelStyle(.iconOnly).help(down).disabled(index == draft.ids.count - 1)
            }
            .fixedSize().buttonStyle(.bordered).controlSize(.small)
        }
        .frame(height: 42)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private func save() {
        do {
            try model.saveFavoriteOrder(draft)
            dismiss()
        } catch is CancellationError {
            dismiss() // The profile changed while the sheet was open.
        } catch {
            model.log.record("Could not save favorite order", error: error)
            saveError = l.describe(error)
        }
    }
}

/// "Update Channel": the installed Store gizlet's channel, checked, with the
/// version each channel installs when the Store said. Choosing one switches
/// it for every profile and checks for its update at once.
struct ChannelPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let appID: String
    let current: StoreChannel
    let channels: StoreChannels?

    var body: some View {
        Picker(l("Update Channel", "更新通道", "アップデートチャンネル", "更新通道"), selection: Binding(get: { current }, set: { channel in
            Task { await model.setChannel(channel, for: appID) }
        })) {
            ForEach(StoreChannel.allCases, id: \.self) { channel in
                Text(channel.name(l, version: channels?.version(on: channel))).tag(channel)
            }
        }
        .disabled(model.busyApps.contains(appID))
    }
}

extension StoreUpdateStatus {
    /// "Update" for a newer version, "Switch Back to Stable" for an older stable release after leaving the development channel.
    func actionTitle(_ l: Localizer, versioned: Bool = false) -> String {
        let version = versioned ? self.version : nil
        if isDowngrade {
            return version.map { l("Switch Back to Stable \($0)", "切回稳定版 \($0)", "安定版 \($0) に戻す", "切回穩定版 \($0)") }
                ?? l("Switch Back to Stable", "切回稳定版", "安定版に戻す", "切回穩定版")
        }
        return version.map { l("Update to \($0)", "更新到 \($0)", "\($0) に更新", "更新到 \($0)") } ?? l("Update", "更新", "更新", "更新")
    }
}

/// An installed game: its cover (or icon on its color), a play button under
/// the pointer, its favorite star, and DEV when it updates from the development channel.
struct LibraryTile<Actions: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let app: InstalledApp
    let selected: Bool
    @ViewBuilder let actions: () -> Actions
    @State private var hovering = false

    var body: some View {
        let name = app.manifest.name(for: l.tag)
        let running = model.isRunning(app.id)
        let cover = model.storeModel.cover(for: app.id)
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                CoverArt(url: cover, color: app.manifest.color, name: name, iconFile: cover == nil ? app.icon : nil, iconSize: 76)
                if hovering || running {
                    Color.black.opacity(0.35)
                    Button {
                        running ? model.stop(app.id) : model.launch(app)
                    } label: {
                        Image(systemName: running ? "stop.fill" : "play.fill")
                            .font(.system(size: 22, weight: .bold))
                            .frame(width: 58, height: 58)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .help(running ? l("Quit", "退出", "終了", "退出") : l("Play", "开始", "プレイ", "開始"))
                    .accessibilityLabel(running ? l("Quit \(name)", "退出\(name)", "\(name)を終了", "退出\(name)") : l("Play \(name)", "开始\(name)", "\(name)をプレイ", "開始\(name)"))
                }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    if model.channel(of: app.id) == .dev { DevBadge() }
                    if running {
                        Label(l("Playing", "运行中", "プレイ中", "運行中"), systemImage: "circle.fill").font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4).background(.green, in: Capsule()).foregroundStyle(.white)
                    } else if model.appUpdates[app.id] != nil {
                        Text(l("Update", "可更新", "更新", "可更新")).font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4).background(.blue, in: Capsule()).foregroundStyle(.white)
                    } else if model.assetsModel.hasMissingRequiredAsset(for: app) {
                        Label(l("Missing files", "缺少资源", "ファイル不足", "缺少資源"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4).background(.orange, in: Capsule()).foregroundStyle(.white)
                    }
                }
                .padding(10)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accentColor, lineWidth: selected ? 3 : 0))
            .modifier(Lift())
            .onHover { hovering = $0 }

            HStack(spacing: 10) {
                AppIcon(file: app.icon, name: name, color: app.manifest.color, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.headline).lineLimit(1)
                    Text(model.busyApps.contains(app.id) ? l("Updating…", "正在更新…", "更新中…", "正在更新…") : l("Version \(app.manifest.version)", "版本 \(app.manifest.version)", "バージョン \(app.manifest.version)", "版本 \(app.manifest.version)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button { model.toggleFavorite(app.id) } label: {
                    Image(systemName: model.isFavorite(app.id) ? "star.fill" : "star").foregroundStyle(model.isFavorite(app.id) ? .yellow : .secondary)
                }
                .buttonStyle(.borderless)
                .help(model.isFavorite(app.id) ? l("Remove from Favorites", "取消收藏", "お気に入りから削除", "取消收藏") : l("Add to Favorites", "收藏", "お気に入りに追加", "收藏"))
                .accessibilityLabel(model.isFavorite(app.id) ? l("Remove from Favorites", "取消收藏", "お気に入りから削除", "取消收藏") : l("Add to Favorites", "收藏", "お気に入りに追加", "收藏"))
                Menu(content: actions) { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(l("More for \(name)", "\(name) 的更多操作", "\(name)のその他の操作", "\(name) 的更多操作"))
            }
        }
        .contentShape(Rectangle())
        .contextMenu(menuItems: actions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityAction(named: l("Play", "开始", "プレイ", "開始")) { model.launch(app) }
    }
}
