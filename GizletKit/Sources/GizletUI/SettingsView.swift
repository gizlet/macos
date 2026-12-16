import GizletCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var naming: NamingRequest?
    @State private var deleting: Profile?
    @State private var controllers = false

    struct NamingRequest: Identifiable {
        var id = UUID()
        var profile: Profile?
        var name: String
    }

    var body: some View {
        Form {
            SwiftUI.Section(l("General", "通用", "一般", "通用")) {
                Picker(l("Language", "语言", "言語", "語言"), selection: Binding(get: { model.settings.language }, set: { value in model.update { $0.language = value } })) {
                    Text(l("System", "跟随系统", "システムに従う", "跟隨系統")).tag(ProfileSettings.Language.system)
                    Text("English").tag(ProfileSettings.Language.english)
                    Text("日本語").tag(ProfileSettings.Language.japanese)
                    Text("简体中文").tag(ProfileSettings.Language.chinese)
                    Text("繁體中文").tag(ProfileSettings.Language.traditionalChinese)
                }
                Picker(l("Appearance", "外观", "外観", "外觀"), selection: Binding(get: { model.settings.appearance }, set: { value in model.update { $0.appearance = value } })) {
                    Text(l("System", "跟随系统", "システムに従う", "跟隨系統")).tag(ProfileSettings.Appearance.system)
                    Text(l("Light", "浅色", "ライト", "淺色")).tag(ProfileSettings.Appearance.light)
                    Text(l("Dark", "深色", "ダーク", "深色")).tag(ProfileSettings.Appearance.dark)
                }
                .pickerStyle(.segmented)
                Toggle(l("Open Gizlet at login", "登录时打开 Gizlet", "ログイン時にGizletを開く", "登入時開啟 Gizlet"), isOn: Binding(get: { model.updateModel.opensAtLogin }, set: { model.updateModel.opensAtLogin = $0 }))
            }

            SwiftUI.Section {
                ForEach(model.profileList) { profile in
                    HStack {
                        Image(systemName: profile.id == model.profile.id ? "person.crop.circle.fill" : "person.crop.circle").foregroundStyle(.tint)
                        Text(l.name(of: profile))
                        if profile.id == model.profile.id { Text(l("In use", "使用中", "使用中", "使用中")).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if profile.id != model.profile.id {
                            Button(l("Switch", "切换", "切り替える", "切換")) { model.switchProfile(profile.id) }
                        }
                        Menu {
                            Button(l("Rename…", "重命名…", "名前を変更…", "重新命名…")) { naming = NamingRequest(profile: profile, name: profile.name) }
                            Button(l("Delete…", "删除…", "削除…", "刪除…"), role: .destructive) { deleting = profile }
                                .disabled(profile.id == model.profile.id)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(l("More for \(l.name(of: profile))", "\(l.name(of: profile)) 的更多操作", "\(l.name(of: profile))のその他の操作", "\(l.name(of: profile)) 的更多操作"))
                    }
                }
                Button(l("New Profile…", "新建 Profile…", "新規プロフィール…", "新建 Profile…")) { naming = NamingRequest(profile: nil, name: "") }
            } header: {
                Text(l("Profiles", "Profiles", "プロフィール", "Profiles"))
            } footer: {
                Text(l("Installed apps are shared. Each profile keeps its own saves, favorites, language and appearance; switching takes effect at once.",
                       "已安装的应用由所有 Profile 共享，每个 Profile 有自己的存档、收藏、语言和外观，切换后立即生效。", "インストール済みのアプリは共有されます。セーブデータ、お気に入り、言語、外観はプロフィールごとに保存され、切り替えはすぐに反映されます。", "已安裝的應用由所有 Profile 共享，每個 Profile 有自己的存檔、收藏、語言和外觀，切換後立即生效。"))
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section {
                AccountSettings()
            } header: {
                Text(l("Gizlet Account", "Gizlet 账号", "Gizlet アカウント", "Gizlet 帳號"))
            } footer: {
                Text(l("The publish console uploads your hosted gizlets with this account. It is shared by all profiles; signing out forgets it on this Mac.",
                       "发布台用这个账号上传你的托管 gizlet。所有 Profile 共用；退出后这台 Mac 不再记住它。",
                       "公開コンソールはこのアカウントでホスト型 gizlet をアップロードします。すべてのプロフィールで共有され、サインアウトするとこの Mac から消去されます。",
                       "發佈台用這個帳號上傳你的託管 gizlet。所有 Profile 共用；登出後這台 Mac 不再記住它。"))
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section(l("Updates", "更新", "更新", "更新")) { UpdateSettings() }

            SwiftUI.Section {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l("Keyboard and controllers", "键盘和手柄", "キーボードとコントローラー", "鍵盤和手把"))
                        Text(model.input == .defaults ? l("Default keys and buttons", "默认按键", "デフォルトのキーとボタン", "預設按鍵")
                                                      : l("Custom keys and buttons", "自定义按键", "カスタムのキーとボタン", "自訂按鍵"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(l("Set Up and Test…", "设置和测试…", "設定とテスト…", "設定和測試…")) { controllers = true }
                }
            } header: {
                Text(l("Controllers", "控制器", "コントローラー", "控制器"))
            } footer: {
                Text(ControllersSheet.note(l)).foregroundStyle(.secondary)
            }

            SwiftUI.Section {
                GizletSiteSettings()
            } header: {
                Text(l("Gizlet Site", "Gizlet 站点", "Gizlet サイト", "Gizlet 站點"))
            } footer: {
                Text(l("Store, Launcher updates and OS images all use this site, shared by all profiles.",
                       "Store、Launcher 更新和 OS 镜像都从这个站点取，所有 profile 共用。",
                       "ストア、ランチャーの更新、OS イメージはすべてこのサイトから取得され、すべてのプロフィールで共有されます。",
                       "Store、Launcher 更新和 OS 映像檔都從這個站點取得，所有 Profile 共用。"))
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section(l("Store", "商店", "ストア", "商店")) { StoreSettings() }

            SwiftUI.Section {
                LocalAssetsSettingsSection()
            } header: {
                Text(l("Storage & Local Assets", "存储与本地资源", "ストレージとローカルアセット", "儲存與本地資源"))
            } footer: {
                Text(l("Gizlet never scans your disk automatically in the background. Click the button above whenever you install new Steam games, insert a ROM TF card reader, or add custom folders.",
                       "Gizlet 绝不会在后台自动扫描你的磁盘。只有在你手动点击按钮时，才会扫描 Steam 库、已插入的读卡器卷和自定义目录。",
                       "Gizlet はバックグラウンドでディスクを自動スキャンしません。Steam ゲームの追加後や TF カード挿入後に手動でボタンを押したときだけ実行されます。",
                       "Gizlet 絕不會在背景自動掃描你的磁碟。只有在你手動點擊按鈕時，才會掃描 Steam 庫、已插入的讀卡機卷和自訂目錄。"))
                    .foregroundStyle(.secondary)
            }

            SwiftUI.Section(l("About", "关于", "情報", "關於")) {
                LabeledContent(l("Version", "版本", "バージョン", "版本"), value: model.updateModel.currentVersion)
                LabeledContent(l("This Mac runs", "这台 Mac 支持", "このMacの対応環境", "這台 Mac 支持"), value: model.platform.targets.joined(separator: ", "))
                LabeledContent(l("Data folder", "数据文件夹", "データフォルダー", "資料夾")) {
                    Button(model.root.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) { NSWorkspace.shared.open(model.root.url) }
                        .buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(l("Settings", "设置", "設定", "設定"))
        .sheet(item: $naming) { request in ProfileNameSheet(request: request) }
        .sheet(isPresented: $controllers) { ControllersSheet() }
        .confirmationDialog(l("Delete \(deleting.map { l.name(of: $0) } ?? "")?", "删除\(deleting.map { l.name(of: $0) } ?? "")？", "\(deleting.map { l.name(of: $0) } ?? "")を削除しますか？", "刪除\(deleting.map { l.name(of: $0) } ?? "")？"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { profile in
            Button(l("Delete Profile", "删除 Profile", "プロフィールを削除", "刪除 Profile"), role: .destructive) { model.deleteProfile(profile.id) }
        } message: { _ in
            Text(l("Its saves, favorites and settings are deleted. Installed apps stay.", "它的存档、收藏和设置都会被删除，已安装的应用会保留。", "セーブデータ、お気に入り、設定が削除されます。インストール済みのアプリは残ります。", "它的存檔、收藏和設定都會被刪除，已安裝的應用會保留。"))
        }
    }
}

private struct GizletSiteSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    private struct RegionOption: Identifiable {
        let code: String
        let name: String
        var id: String { code }
        var label: String { "\(name) (\(code.uppercased()))" }
    }

    private var regionOptions: [RegionOption] {
        let locale = l.locale
        return GizletSite.knownRegionCodes
            .map { code in
                let name = locale.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased()
                return RegionOption(code: code, name: name)
            }
            .sorted { first, second in
                let order = first.name.compare(second.name, options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
                return order == .orderedSame ? first.code < second.code : order == .orderedAscending
            }
    }

    private var effectiveRegionText: String {
        if let code = model.site.effectiveRegion {
            let upper = code.uppercased()
            if let name = l.locale.localizedString(forRegionCode: upper), name != upper {
                return "\(name) (\(upper))"
            }
            return upper
        }
        if model.isRefreshingSite {
            return l("Detecting…", "检测中…", "検出中…", "偵測中…")
        }
        if model.site.isOverride {
            return "—"
        }
        return l("Unavailable", "无法获取", "取得できません", "無法取得")
    }

    var body: some View {
        let regionSelection = Binding<String?>(
            get: { model.site.preferences.region },
            set: { model.setSiteRegion($0) }
        )
        let mirrorSelection = Binding<String?>(
            get: {
                guard let mirror = model.site.preferences.mirror, model.site.mirrors.isOfficial(mirror) else { return nil }
                return mirror
            },
            set: { model.setSiteMirror($0) }
        )

        Picker(l("Region", "地区", "地域", "地區"), selection: regionSelection) {
            Text(l("Automatic (by public IP)", "自动（按公网 IP）", "自動（パブリック IP に基づく）", "自動（依公網 IP）"))
                .tag(String?.none)
            Divider()
            ForEach(regionOptions) { option in
                Text(option.label).tag(Optional(option.code))
            }
        }

        LabeledContent(l("Effective region", "生效地区", "有効な地域", "生效地區"), value: effectiveRegionText)

        Picker(l("Official mirror", "官方镜像", "公式ミラー", "官方鏡像"), selection: mirrorSelection) {
            Text(l("Automatic (by region)", "自动（按地区）", "自動（地域に基づく）", "自動（依地區）"))
                .tag(String?.none)
            Divider()
            ForEach(model.site.mirrors.hosts, id: \.self) { host in
                Text(host).tag(Optional(host))
            }
        }

        LabeledContent(l("Effective site", "生效站点", "有効なサイト", "生效站點")) {
            HStack(spacing: 6) {
                Text(model.site.displaySite)
                    .fontWeight(.medium)
                    .textSelection(.enabled)
                if model.site.isOverride {
                    Text(GizletSite.mirrorOverrideEnvKey)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }

        HStack(spacing: 8) {
            Button(l("Refresh detection and site list", "刷新网络检测和站点列表", "ネットワーク検出とサイト一覧を更新", "重新整理網路偵測與站點清單")) {
                Task { await model.refreshSite(force: true) }
            }
            .disabled(model.isRefreshingSite || model.site.isOverride)
            if model.isRefreshingSite {
                ProgressView().controlSize(.small)
                Text(l("Looking up network and sites…", "正在查询网络和站点…", "ネットワークとサイトを確認中…", "正在查詢網路與站點…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The gizlet.io account of the publish console, with Sign In or Sign Out.
private struct AccountSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let publish = model.publishModel!
        HStack {
            switch publish.account {
            case .signedIn(let account):
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayName.isEmpty ? "gizlet.io" : account.displayName)
                    if let handle = account.handle { Text("@\(handle) · \(model.site.displaySite)").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button(l("Sign Out", "退出", "サインアウト", "登出")) { publish.signOut() }
            case .authorizing(let code):
                Text(l("Confirm \(code.userCode) in your browser…", "在浏览器里确认 \(code.userCode)…", "ブラウザで \(code.userCode) を確認してください…", "在瀏覽器裡確認 \(code.userCode)…"))
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消")) { publish.cancelSignIn() }
            case .unknown:
                ProgressView().controlSize(.small)
                Spacer()
            case .signedOut:
                VStack(alignment: .leading, spacing: 2) {
                    Text(l("Not signed in", "没有登录", "サインインしていません", "沒有登入"))
                    if let problem = publish.signInProblem { Text(problem).font(.caption).foregroundStyle(.orange) }
                }
                Spacer()
                Button(l("Sign In to gizlet.io", "登录 gizlet.io", "gizlet.io にサインイン", "登入 gizlet.io")) { publish.signIn() }
            }
        }
    }
}

private struct StoreSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        Group {
            Text(l("Download Center", "下载中心", "ダウンロードセンター", "下載中心")).font(.headline)
            if model.storeDownloads.isEmpty {
                Text(l("No downloads", "没有下载任务", "ダウンロードはありません", "沒有下載任務")).foregroundStyle(.secondary)
            }
            ForEach(model.storeDownloads) { download in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(download.handheld ? l("\(download.name) · Handheld version", "\(download.name) · 掌机版", "\(download.name) · 携帯機版", "\(download.name) · 掌機版") : download.name)
                        if download.cancelling {
                            Text(l("Cancelling…", "正在取消…", "キャンセル中…", "正在取消…")).foregroundStyle(.secondary)
                        } else if download.installing {
                            Text(l("Installing…", "正在安装…", "インストール中…", "正在安裝…")).foregroundStyle(.secondary)
                        } else {
                            ProgressView(value: download.fraction)
                                .accessibilityLabel(l("Downloading", "正在下载", "ダウンロード中", "正在下載"))
                        }
                    }
                    if !download.installing && !download.cancelling {
                        Button(l("Cancel download", "取消下载", "ダウンロードをキャンセル", "取消下載")) { model.cancelStoreDownload(download.id) }
                    }
                }
            }
        }
    }
}

struct ProfileNameSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    let request: SettingsView.NamingRequest
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.profile == nil ? l("New Profile", "新建 Profile", "新規プロフィール", "新建 Profile") : l("Rename Profile", "重命名 Profile", "プロフィール名を変更", "重新命名 Profile")).font(.title3.bold())
            TextField(l("Name", "名称", "名前", "名稱"), text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            if let problem = Profiles.nameProblem(name), !name.isEmpty {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.profile == nil ? l("Create", "创建", "作成", "創建") : l("Rename", "重命名", "名前を変更", "重新命名"), action: save)
                    .keyboardShortcut(.defaultAction).disabled(Profiles.nameProblem(name) != nil)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { name = request.name }
    }

    private func save() {
        guard Profiles.nameProblem(name) == nil else { return }
        let ok = request.profile.map { model.renameProfile($0.id, to: name) } ?? model.createProfile(name)
        if ok { dismiss() }
    }
}

struct UpdateSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let updates = model.updateModel!
        UpdateStatusRow(detail: updates.lastChecked.map(l.updateCheckTime)) {
                switch updates.state {
                case .idle, .checking:
                    Text(l("Checking for updates…", "正在检查更新…", "更新を確認中…", "正在檢查更新…"))
                case .noRelease:
                    Text(l("Gizlet \(updates.currentVersion); no newer version is published", "Gizlet \(updates.currentVersion)，还没有发布新版本", "Gizlet \(updates.currentVersion)より新しいバージョンはまだ公開されていません", "Gizlet \(updates.currentVersion)，還沒有發佈新版本"))
                case .upToDate:
                    Text(l("Gizlet \(updates.currentVersion) is up to date", "Gizlet \(updates.currentVersion) 已是最新版本", "Gizlet \(updates.currentVersion)は最新です", "Gizlet \(updates.currentVersion) 已是最新版本"))
                case .available(let release):
                    Text(l("Gizlet \(release.version) is available", "Gizlet \(release.version) 已推出", "Gizlet \(release.version)が利用できます", "Gizlet \(release.version) 已推出")).bold()
                case .downloading(let release, let fraction):
                    Text(l("Downloading \(release.version)…", "正在下载 \(release.version)…", "\(release.version)をダウンロード中…", "正在下載 \(release.version)…"))
                    ProgressView(value: fraction).frame(maxWidth: 240)
                case .waitingForFlash(let release):
                    Text(l("\(release.version) installs when the card is written", "\(release.version) 将在写卡完成后安装", "カードへの書き込みが終わると\(release.version)をインストールします", "\(release.version) 將在寫卡完成後安裝"))
                case .waitingForApps(let release):
                    Text(l("\(release.version) installs when the open games are quit", "\(release.version) 将在退出正在运行的游戏后安装", "起動中のゲームを終了すると\(release.version)をインストールします", "\(release.version) 將在退出正在運行的遊戲後安裝"))
                case .installing(let release):
                    Text(l("Installing \(release.version)…", "正在安装 \(release.version)…", "\(release.version)をインストール中…", "正在安裝 \(release.version)…"))
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                }
        } action: {
            if case .available(let release) = updates.state {
                Button(l("Install…", "安装…", "インストール…", "安裝…")) { updates.prompt = release }.buttonStyle(.borderedProminent)
            } else {
                Button(l("Check Now", "立即检查", "今すぐ確認", "立即檢查")) { Task { await updates.check(manual: true) } }.disabled(updates.isBusy)
            }
        }
    }
}

struct UpdateStatusRow<Status: View, Action: View>: View {
    let detail: String?
    @ViewBuilder var status: Status
    @ViewBuilder var action: Action

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                status
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            action
        }
    }
}
