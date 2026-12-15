import GizletCore
import SwiftUI

extension Page {
    func title(_ l: Localizer) -> String {
        switch self {
        case .discover: l("Discover", "发现", "見つける", "發現")
        case .games: l("Games", "游戏", "ゲーム", "遊戲")
        case .apps: l("Apps", "应用", "アプリ", "應用")
        case .library: l("Library", "游戏库", "ライブラリ", "遊戲庫")
        case .updates: l("Updates", "更新", "更新", "更新")
        case .card: l("TF Card", "TF 卡", "TF カード", "TF 卡")
        case .lan: l("Virtual LAN", "虚拟局域网", "仮想 LAN", "虛擬區域網路")
        case .publish: l("My Gizlets", "我的 Gizlets", "マイ Gizlets", "我的 Gizlets")
        case .logs: l("Logs", "日志", "ログ", "日誌")
        case .handhelds: l.handheldsTitle
        case .settings: l("Settings", "设置", "設定", "設定")
        }
    }

    var symbol: String {
        switch self {
        case .discover: "star"
        case .games: "gamecontroller"
        case .apps: "square.grid.2x2"
        case .library: "books.vertical"
        case .updates: "arrow.down.app"
        case .card: "sdcard"
        case .lan: "network"
        case .publish: "shippingbox"
        case .logs: "doc.text"
        case .handhelds: "dot.radiowaves.left.and.right"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        @Bindable var model = model
        @Bindable var store = model.storeModel!
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            NavigationStack(path: $store.path) {
                page
                    .navigationDestination(for: StoreSummary.self) { StoreDetailView(summary: $0) }
            }
        }
        .searchable(text: $store.query, placement: .sidebar, prompt: l("Search", "搜索", "検索", "搜尋"))
        .alert(model.notice?.title ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }), presenting: model.notice) { _ in
            Button(l("OK", "好", "OK", "好"), role: .cancel) { model.notice = nil }
        } message: { notice in
            Text(notice.message)
        }
        .sheet(item: $model.updateModel.prompt) { release in
            UpdatePrompt(release: release)
        }
        .fileImporter(isPresented: $model.requestImport, allowedContentTypes: [.gizletPackage, .zip], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { model.importPackage(url) }
        }
    }

    @ViewBuilder private var page: some View {
        if model.storeModel.isSearching {
            SearchResultsView()
        } else {
            switch model.section {
            case .discover: DiscoverView()
            case .games: ShelfPage(shelf: .games)
            case .apps: ShelfPage(shelf: .apps)
            case .library: LibraryView()
            case .updates: UpdatesView()
            case .card: CardView()
            case .lan: LanView()
            case .publish: PublishView()
            case .logs: LogsView()
            case .handhelds: HandheldsView()
            case .settings: SettingsView()
            }
        }
    }
}

extension LauncherRelease: Identifiable {
    public var id: String { version }
}

/// A row of the sidebar: a page, or one of the account's handhelds.
enum SidebarItem: Hashable {
    case page(Page)
    case handheld(String)
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let remote = model.remoteModel!
        let selection = Binding<SidebarItem?>(get: {
            if model.storeModel.isSearching { return nil }
            if model.section == .handhelds, let id = remote.selected { return .handheld(id) }
            return .page(model.section)
        }, set: { item in
            switch item {
            case .page(let page)?:
                model.storeModel.query = ""
                model.storeModel.path = []
                if page == .handhelds { remote.selected = nil }
                model.section = page
            case .handheld(let id)?:
                remote.open(id)
            case nil:
                break
            }
        })
        List(selection: selection) {
            SwiftUI.Section {
                ForEach(Page.store) { row($0) }
            }
            SwiftUI.Section(l("On This Mac", "本机", "このMac", "本機")) {
                ForEach(Page.device) { row($0) }
            }
            SwiftUI.Section(l("Developer", "开发者", "開発者", "開發者")) {
                ForEach(Page.developer) { row($0) }
            }
            SwiftUI.Section(l.handheldsTitle) {
                if model.publishModel.isSignedIn {
                    Label(l.allHandhelds, systemImage: Page.handhelds.symbol)
                        .badge(remote.unmatchedUsbHandhelds.count)
                        .tag(SidebarItem.page(.handhelds))
                    ForEach(remote.devices) { device in
                        let status = remote.status(of: device)
                        Label {
                            Text(device.displayName).lineLimit(1)
                        } icon: {
                            StatusDot(color: status.color)
                        }
                        .help(l.handheldStatus(status, lastActive: device.lastActive, searching: remote.searching))
                        .tag(SidebarItem.handheld(device.id))
                    }
                } else {
                    Label(l.findHandhelds, systemImage: "magnifyingglass")
                        .badge(remote.usbHandhelds.count)
                        .tag(SidebarItem.page(.handhelds))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { ProfileButton().padding(.horizontal, 12).padding(.bottom, 12) }
    }

    private func row(_ page: Page) -> some View {
        Label(page.title(l), systemImage: page.symbol)
            .badge(badge(for: page))
            .tag(SidebarItem.page(page))
    }

    private func badge(for page: Page) -> Int {
        guard page == .updates else { return 0 }
        if case .available = model.updateModel.state { return model.appUpdates.count + 1 }
        return model.appUpdates.count
    }
}

/// The profile in use at the bottom of the sidebar; its menu switches profiles and opens Settings.
struct ProfileButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        Menu {
            SwiftUI.Section(l("Switch Profile", "切换 Profile", "プロフィールを切り替える", "切換 Profile")) {
                ForEach(model.profileList) { profile in
                    Button {
                        model.switchProfile(profile.id)
                    } label: {
                        if profile.id == model.profile.id { Label(l.name(of: profile), systemImage: "checkmark") } else { Text(l.name(of: profile)) }
                    }
                }
            }
            Divider()
            Button(l("Settings…", "设置…", "設定…", "設定…")) { model.storeModel.query = ""; model.storeModel.path = []; model.section = .settings }
        } label: {
            HStack(spacing: 10) {
                Avatar(profile: model.profile, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(l.name(of: model.profile)).font(.headline).lineLimit(1)
                    Text(l("Profile", "Profile", "プロフィール", "Profile")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(l("Switch profile or open Settings", "切换 Profile 或打开设置", "プロフィールの切り替えまたは設定を開く", "切換 Profile 或開啟設定"))
        .accessibilityLabel(l("Profile: \(l.name(of: model.profile))", "Profile：\(l.name(of: model.profile))", "プロフィール：\(l.name(of: model.profile))", "Profile：\(l.name(of: model.profile))"))
    }
}

struct UpdatePrompt: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let release: LauncherRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l("Gizlet \(release.version) is available", "Gizlet \(release.version) 已推出", "Gizlet \(release.version)が利用できます", "Gizlet \(release.version) 已推出")).font(.title2.bold())
                    Text(l("You have \(model.updateModel.currentVersion).", "当前版本为 \(model.updateModel.currentVersion)。", "現在のバージョンは\(model.updateModel.currentVersion)です。", "目前版本為 \(model.updateModel.currentVersion)。")).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text(release.notes(for: l.tag).isEmpty ? l("Bug fixes and improvements.", "问题修复与改进。", "不具合の修正と改善。", "問題修復與改進。") : release.notes(for: l.tag))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 90, maxHeight: 220)
            .padding(10)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            if model.flashModel.isBusy {
                Label(l("It installs after the card being written is finished.", "正在写卡，写完后再安装。", "カードへの書き込みが終わるとインストールできます。", "正在寫卡，寫完後再安裝。"), systemImage: "sdcard")
                    .foregroundStyle(.secondary)
            }
            if !model.runningIDs.isEmpty {
                Label(l("It installs after the open games are quit.", "退出正在运行的游戏后再安装。", "起動中のゲームを終了するとインストールできます。", "退出正在運行的遊戲後再安裝。"), systemImage: "gamecontroller")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(l("Later", "稍后", "あとで", "稍後")) { model.updateModel.later(release) }
                    .keyboardShortcut(.cancelAction)
                Button(l("Install and Relaunch", "安装并重新打开", "インストールして再起動", "安裝並重新開啟")) { Task { await model.updateModel.install(release) } }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
