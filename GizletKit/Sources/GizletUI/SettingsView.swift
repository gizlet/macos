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

            SwiftUI.Section(l("Store", "商店", "ストア", "商店")) { StoreSettings() }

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

private struct StoreSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var domain = ""
    @State private var error: String?

    var body: some View {
        Group {
            HStack {
                TextField(l("Mirror domain", "镜像域名", "ミラードメイン", "鏡像網域"), text: $domain)
                    .onAppear { domain = model.mirrorDomain }
                    .onSubmit { save(domain) }
                Button(l("Save", "保存", "保存", "儲存")) { save(domain) }
                Button(l("Restore official source", "恢复官方源", "公式の配信元に戻す", "恢復官方來源")) { save(StoreMirror.officialDomain) }
            }
            .disabled(!model.storeDownloads.isEmpty)
            if let error { Text(error).foregroundStyle(.red) }
            Text(l("Download Center", "下载中心", "ダウンロードセンター", "下載中心")).font(.headline)
            if model.storeDownloads.isEmpty {
                Text(l("No downloads", "没有下载任务", "ダウンロードはありません", "沒有下載任務")).foregroundStyle(.secondary)
            }
            ForEach(model.storeDownloads) { download in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(download.name)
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

    private func save(_ value: String) {
        guard let value = StoreMirror.domain(value) else {
            error = l("Enter a domain like mirror.example.com", "请输入域名，例如 mirror.example.com", "mirror.example.com のようなドメインを入力してください", "請輸入網域，例如 mirror.example.com")
            return
        }
        do {
            try model.setStoreMirror(value)
            domain = model.mirrorDomain
            error = nil
        } catch {
            self.error = l.describe(error)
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
