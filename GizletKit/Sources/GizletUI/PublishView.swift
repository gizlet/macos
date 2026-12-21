import GizletCore
import SwiftUI
import UniformTypeIdentifiers

/// Account projects. An upload is presented independently of the expanded row.
struct PublishView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let publish = model.publishModel!
        content(publish)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(Page.publish.title(l))
            .toolbar {
                if case .signedIn(let account) = publish.account {
                    ToolbarItem {
                        Button { Task { await publish.refresh() } } label: { Label(l("Refresh", "刷新", "更新", "重新整理"), systemImage: "arrow.clockwise") }
                            .help(l("Refresh", "刷新", "更新", "重新整理"))
                    }
                    ToolbarItem { AccountMenu(account: account) }
                }
            }
            .sheet(isPresented: Binding(get: { publish.draft != nil }, set: { if !$0 { publish.draft = nil } })) {
                NewGizletSheet().environment(model).environment(\.l, l)
            }
            .task {
                publish.start()
                if publish.isSignedIn, publish.gizletsLoaded { await publish.refresh() }
            }
    }

    @ViewBuilder private func content(_ publish: PublishModel) -> some View {
        switch publish.account {
        case .unknown:
            ProgressView()
        case .signedOut:
            SignInPanel()
        case .authorizing(let code):
            CodePanel(code: code)
        case .signedIn:
            if publish.gizlets.isEmpty {
                if let problem = publish.listProblem {
                    EmptyState(symbol: "wifi.exclamationmark", title: l("Cannot load your gizlets", "读不到你的 gizlet", "gizlet を読み込めません", "讀不到你的 gizlet"), message: problem) {
                        Button(l("Try Again", "重试", "再試行", "重試")) { Task { await publish.refresh() } }
                    }
                } else if !publish.gizletsLoaded {
                    ProgressView()
                } else {
                    NoGizletsPanel()
                }
            } else {
                ProjectList()
            }
        }
    }
}

// MARK: Signing in

private struct SignInPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let publish = model.publishModel!
        CenteredPanel {
            HeroSymbol(symbol: "shippingbox.fill")
            Text(l("Sign in to gizlet.io", "登录 gizlet.io 管理我的作品", "gizlet.io にサインインして作品を管理", "登入 gizlet.io 管理我的作品"))
                .font(.title2.bold()).multilineTextAlignment(.center)
            Text(l("Manage your hosted and GitHub gizlets, upload builds, switch stable releases, and configure Gizlet IDs. You sign in in your browser; the Launcher never sees your password.",
                   "在这里统一管理你的托管和 GitHub 作品、上传 build、切换稳定版并设置 Gizlet ID。登录在浏览器里完成，启动器不会看到你的密码。",
                   "ホスト型および GitHub の作品をまとめて管理し、ビルドのアップロード、安定版の切り替え、Gizlet ID の設定ができます。サインインはブラウザで行い、ランチャーがパスワードを見ることはありません。",
                   "在這裡統一管理你的託管和 GitHub 作品、上傳 build、切換穩定版並設定 Gizlet ID。登入在瀏覽器裡完成，啟動器不會看到你的密碼。"))
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let problem = publish.signInProblem {
                NoticeBox(text: problem)
            }
            Button { publish.signIn() } label: {
                Label(l("Sign In to gizlet.io", "登录 gizlet.io", "gizlet.io にサインイン", "登入 gizlet.io"), systemImage: "person.crop.circle.badge.checkmark")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
        }
    }
}

/// The device-flow code to confirm in the browser, while signing in.
struct CodePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let code: DeviceCode

    var body: some View {
        let publish = model.publishModel!
        let page = "\(code.verificationURI.host ?? "gizlet.io")\(code.verificationURI.path)"
        CenteredPanel {
            HeroSymbol(symbol: "key.fill")
            Text(l("Confirm this code in your browser", "在浏览器里确认这个代码", "ブラウザでこのコードを確認してください", "在瀏覽器裡確認這個代碼"))
                .font(.title2.bold()).multilineTextAlignment(.center)
            Text(code.userCode)
                .font(.system(size: 34, weight: .bold, design: .monospaced)).tracking(5)
                .padding(.horizontal, 24).padding(.vertical, 12)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                .textSelection(.enabled)
            Text(l("Your browser opened \(page). If the code matches, choose Allow.", "浏览器已经打开 \(page)。代码一致就点「允许」。",
                   "ブラウザで \(page) を開きました。コードが一致したら「許可」を選んでください。", "瀏覽器已經打開 \(page)。代碼一致就點「允許」。"))
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l("Waiting for confirmation…", "等待确认…", "確認を待っています…", "等待確認…")).foregroundStyle(.secondary)
            }
            HStack {
                Button { publish.reopenBrowser() } label: {
                    Label(l("Open Browser Again", "重新打开浏览器", "ブラウザをもう一度開く", "重新打開瀏覽器"), systemImage: "safari").labelStyle(.titleAndIcon)
                }
                Button(l("Cancel", "取消", "キャンセル", "取消")) { publish.cancelSignIn() }
            }
            .padding(.top, 2)
        }
    }
}

/// The signed-in account, with Sign Out.
struct AccountMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let account: GizletAccount

    var body: some View {
        Menu {
            if let handle = account.handle { Text("@\(handle)") }
            Button(l("Sign Out", "退出", "サインアウト", "登出")) { model.publishModel.signOut() }
        } label: {
            Label(account.displayName.isEmpty ? "gizlet.io" : account.displayName, systemImage: "person.crop.circle")
                .labelStyle(.titleAndIcon)
        }
        .help(l("Your gizlet.io account", "你的 gizlet.io 账号", "gizlet.io アカウント", "你的 gizlet.io 帳號"))
    }
}

private struct NoGizletsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        VStack(spacing: 14) {
            BannerView()
            EmptyState(symbol: "shippingbox", title: l("No gizlets yet", "还没有 gizlet", "gizlet はまだありません", "還沒有 gizlet"),
                       message: l("Create a hosted gizlet to upload packages from this Mac, or connect your GitHub account on gizlet.io to manage GitHub gizlets here too.",
                                  "新建托管 gizlet 即可从这台 Mac 上传包；在 gizlet.io 绑定 GitHub 账号后，也可以在这里直接管理 GitHub 仓库的 gizlet。",
                                  "ホスト型 gizlet を作成してこの Mac からアップロードするか、gizlet.io で GitHub アカウントを連携して GitHub gizlet もここから管理できます。",
                                  "新建託管 gizlet 即可從這台 Mac 上傳套件；在 gizlet.io 綁定 GitHub 帳號後，也可以在這裡直接管理 GitHub 儲存庫的 gizlet。")) {
                Button(l("New Gizlet", "新建 gizlet", "新しい gizlet", "新建 gizlet")) { model.publishModel.newGizlet() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(.horizontal, 36)
    }
}

// MARK: My Gizlets

private struct ProjectList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var query = ""
    @State private var expanded: String?
    @State private var uploading: HostedGizlet?

    var body: some View {
        let publish = model.publishModel!
        let projects = publish.projects(matching: query)
        GeometryReader { space in
            let compact = space.size.width < 680
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    if !compact { Text(Page.publish.title(l)).font(.title.bold()) }
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(l("Search projects", "搜索项目", "プロジェクトを検索", "搜尋專案"), text: $query)
                            .textFieldStyle(.plain)
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .buttonStyle(.plain).accessibilityLabel(l("Clear search", "清除搜索", "検索をクリア", "清除搜尋"))
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: compact ? .infinity : 215)
                    Button { publish.newGizlet() } label: {
                        Label(l("New Gizlet", "新建 Gizlet", "新しい Gizlet", "新建 Gizlet"), systemImage: "plus").labelStyle(.titleAndIcon)
                    }
                    .controlSize(.large)
                }
                BannerView()
                if let problem = publish.listProblem { NoticeBox(text: problem) }
                if projects.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: l("No matching projects", "没有匹配的项目", "一致するプロジェクトなし", "沒有符合的專案"), message: query) {
                        Button(l("Clear Search", "清除搜索", "検索をクリア", "清除搜尋")) { query = "" }
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(projects) { project in
                                ProjectRow(project: project, compact: compact, expanded: $expanded) { uploading = project }
                                    .task(id: publish.listRevision) { await publish.loadRow(project.repo) }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 980, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, compact ? 16 : 32).padding(.top, 22)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $uploading) { project in
            UploadSheet(project: project).environment(model).environment(\.l, l)
        }
        .onChange(of: publish.gizlets) { old, new in
            if !new.contains(where: { $0.repo == expanded }) { expanded = nil }
            if !new.contains(where: { $0.repo == uploading?.repo }) { uploading = nil }
            if new.count > old.count { query = "" }
        }
    }
}

private struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let project: HostedGizlet
    let compact: Bool
    @Binding var expanded: String?
    let openUpload: () -> Void
    private var key: String { project.repo }
    private var isExpanded: Bool { expanded == key }

    var body: some View {
        let publish = model.publishModel!
        let state = publish.states[key]
        let active = publish.upload?.repo == key
        let build = state?.recentBuild
        let name = state?.name ?? project.name
        let date = build?.createdAt.flatMap(parseServerDate)
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button { expanded = isExpanded ? nil : key } label: {
                    HStack(spacing: compact ? 8 : 12) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 12)
                        AppIcon(remote: project.iconURL, name: name, size: compact ? 40 : 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name).font(.headline).lineLimit(1)
                            Text(stableLabel(state)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            if compact { recent(build, date: date, active: active).font(.caption) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !compact { recent(build, date: date, active: active).frame(width: 220, alignment: .leading) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(key)
                .accessibilityHint(isExpanded ? l("Hide versions", "收起版本", "バージョンを隠す", "收合版本") : l("Show versions and settings", "显示版本和设置", "バージョンと設定を表示", "顯示版本和設定"))
                Button(action: openUpload) {
                    Label(active ? l("View Progress", "查看进度", "進捗を表示", "檢視進度") : l.uploadTitle(first: state?.builds.isEmpty == true),
                          systemImage: active ? "arrow.triangle.2.circlepath" : "square.and.arrow.up").labelStyle(.titleAndIcon)
                }
                .disabled(state?.canManage == false)
                .controlSize(compact ? .regular : .large)
            }
            .padding(.vertical, compact ? 12 : 16)
            if isExpanded {
                Group {
                    if let problem = publish.stateProblems[key] {
                        HStack {
                            NoticeBox(text: problem)
                            Button(l("Try Again", "重试", "再試行", "重試")) { Task { await publish.loadState(key) } }
                        }
                    } else if let state {
                        ProjectDetails(state: state, compact: compact).disabled(!state.canManage)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.leading, compact ? 0 : 24).padding(.bottom, 18)
            }
        }
    }

    private func stableLabel(_ state: HostedState?) -> String {
        if let value = state == nil ? project.stable : state?.stableTag { return StoreChannel.stable.name(l, version: value) }
        guard let state else { return key }
        return state.builds.isEmpty ? l("No builds yet", "尚未上传构建", "ビルドはまだありません", "尚未上傳建置")
                                    : l("No stable release", "暂无稳定版", "安定版なし", "暫無穩定版")
    }

    @ViewBuilder private func recent(_ build: HostedBuild?, date: Date?, active: Bool) -> some View {
        if active, let status = model.publishModel.statusLine {
            Text(status).foregroundStyle(.secondary).monospacedDigit().lineLimit(2)
        } else {
            HStack(spacing: 10) {
                if let number = build?.build {
                    Text(l("Build #\(number)", "构建 #\(number)", "ビルド #\(number)", "建置 #\(number)")).monospacedDigit()
                } else if let build {
                    Text(build.tag).truncationMode(.middle)
                }
                if let build, build.status == "checking" || (build.isFailed && !model.publishModel.isDismissed(build, of: key)) {
                    Text(l.role(build)).foregroundStyle(build.isFailed ? Color.orange : .secondary)
                } else if let date {
                    Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(l.locale))).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
    }
}

private extension Localizer {
    func uploadTitle(first: Bool) -> String {
        first ? self("Upload First Build", "上传首个构建", "最初のビルドをアップロード", "上傳首個建置")
              : self("Upload New Build", "上传新构建", "新しいビルドをアップロード", "上傳新建置")
    }
}

/// The message at the top of the page, with its actions.
private struct BannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let publish = model.publishModel!
        if let banner = publish.banner {
            let tint = banner.kind == .failure ? Color.orange : banner.kind == .success ? Color.green : Color.accentColor
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: banner.kind == .failure ? "exclamationmark.triangle.fill" : banner.kind == .success ? "checkmark.circle.fill" : "info.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                Text(banner.text).fontWeight(.medium).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let page = banner.page {
                    Button(page.host == "github.com" ? l("Install App", "安装 App", "App をインストール", "安裝 App") : l("Open Page", "打开页面", "ページを開く", "打開頁面")) { publish.open(page) }
                }
                if let link = banner.installLink {
                    Button(l("Copy Install Link", "复制安装链接", "インストールリンクをコピー", "複製安裝連結")) { publish.copy(link) }
                }
                Button { publish.banner = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(HoverButtonStyle(radius: 11)).help(l("Close", "关闭", "閉じる", "關閉"))
            }
            .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.25)))
            .task(id: banner.id) {
                // A plain note goes by itself; what happened to a build stays until closed.
                guard banner.kind == .info else { return }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if publish.banner?.id == banner.id { publish.banner = nil }
            }
        }
    }
}

/// Whether the Store shows the gizlet: a colored dot and the words.
private struct VisibilityLabel: View {
    @Environment(\.l) private var l
    let state: HostedState

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(color.opacity(0.35), lineWidth: 3).frame(width: 13, height: 13))
            Text(l.visibility(state)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
        .help(state.visibilityReason ?? "")
    }

    private var color: Color {
        guard state.builds.contains(where: \.isReady) else { return .secondary }
        switch state.visibility {
        case "listed": return .green
        case "blocked": return .red
        case "unpublished": return .secondary
        default: return .orange
        }
    }
}

// MARK: Style

/// The surface of the console's cards: raised a little off the page, in light and dark.
struct CardSurface: View {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(scheme == .dark ? Color.white.opacity(0.045) : Color(nsColor: .controlBackgroundColor))
            .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.1 : 0.08)))
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.05), radius: 3, y: 1)
    }
}

/// A rounded card, as the console's sections are.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content() }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardSurface())
    }
}

/// A card's content centered on the page, for signing in.
struct CenteredPanel<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 14) { content() }
            .padding(.horizontal, 36).padding(.vertical, 32)
            .frame(maxWidth: 480)
            .background(CardSurface(radius: 18))
            .padding(40)
    }
}

/// A large white symbol on a circle of the accent color.
struct HeroSymbol: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 64, height: 64)
            .background(Circle().fill(LinearGradient(colors: [Color.accentColor.opacity(0.8), Color.accentColor], startPoint: .top, endPoint: .bottom)))
            .shadow(color: Color.accentColor.opacity(0.3), radius: 8, y: 3)
            .padding(.bottom, 2)
    }
}

/// A symbol on a rounded square of its own color.
struct IconTile: View {
    let symbol: String
    var tint: Color = .accentColor
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

/// A line of warning or failure, on a tint of its color.
struct NoticeBox: View {
    let text: String
    var symbol = "exclamationmark.triangle.fill"
    var tint: Color = .orange

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// A plain button that shows a soft background under the pointer.
private struct HoverButtonStyle: ButtonStyle {
    var radius: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, radius: radius)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        let radius: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.1 : hovering ? 0.05 : 0)))
                .onHover { hovering = $0 }
        }
    }
}

/// How a build stands: its pill's and icon's color.
enum Tone { case plain, dev, stable, busy, bad }

extension Tone {
    var color: Color {
        switch self {
        case .plain: .secondary
        case .dev: .orange
        case .stable: .green
        case .busy: .accentColor
        case .bad: .red
        }
    }
}

struct StatusPill: View {
    let text: String
    var tone: Tone = .plain

    var body: some View {
        Text(text).font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 2.5)
            .background(tone.color.opacity(tone == .plain ? 0.12 : 0.14), in: Capsule())
            .foregroundStyle(tone.color)
            .fixedSize()
    }
}

/// The SF Symbol of a platform slot.
func platformSymbol(_ platform: String) -> String {
    switch platform {
    case "gizlet-os": "gamecontroller"
    case "windows": "pc"
    case "macos": "laptopcomputer"
    case "web": "globe"
    case "assets": "archivebox"
    default: "doc"
    }
}

/// The platforms a build has.
private struct PlatformChips: View {
    @Environment(\.l) private var l
    let platforms: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips.fixedSize()
            Text(ListFormatter.localizedString(byJoining: platforms.map(l.platform))).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var chips: some View {
        HStack(spacing: 5) {
            ForEach(platforms, id: \.self) { platform in
                HStack(spacing: 4) {
                    Image(systemName: platformSymbol(platform)).font(.system(size: 9, weight: .semibold))
                    Text(l.platform(platform))
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
        }
    }
}

/// The order the four platform slots are shown in.
let platformOrder = ["gizlet-os", "windows", "macos", "web"]

// MARK: Build

private struct ProjectDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    let compact: Bool
    @State private var promoting: HostedBuild?

    var body: some View {
        let publish = model.publishModel!
        VStack(alignment: .leading, spacing: 14) {
            BuildsList(state: state, compact: compact, promoting: $promoting)
            Text(state.repo).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if state.builds.contains(where: \.isReady) {
                HStack(spacing: 12) {
                    VisibilityLabel(state: state)
                    Spacer(minLength: 0)
                    if let page = state.shareURL {
                        Button(l("Open Page", "商店页面", "ページを開く", "商店頁面")) { publish.open(page) }
                    }
                    if let link = publish.installLink(state) {
                        Button(l("Copy Short Link", "复制短链", "短縮リンクをコピー", "複製短鏈")) { publish.copy(link) }
                    }
                }
            }
            if state.isHosted {
                DisclosureGroup(l("GitHub Repository", "GitHub 仓库", "GitHub リポジトリ", "GitHub 儲存庫")) {
                    GitHubTab(state: state).padding(.top, 10)
                }
            }
            DisclosureGroup(l("Project Settings", "项目设置", "プロジェクト設定", "專案設定")) {
                VStack(spacing: 14) {
                    TypeConfigurationCard(state: state)
                    GizletSettingsTab(state: state)
                }.padding(.top, 10)
            }
        }
        .alert(promoting.map { promoteTitle($0) } ?? "",
               isPresented: Binding(get: { promoting != nil }, set: { if !$0 { promoting = nil } }), presenting: promoting) { build in
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
            Button(promoteConfirmLabel(build)) {
                Task { await publish.publishStable(build, of: state.repo) }
            }
        } message: { build in
            Text("\(state.name) (\(state.repo))\n\n" + l.promoteMessage(for: build, in: state))
        }
    }

    private func promoteTitle(_ build: HostedBuild) -> String {
        if build.isPreviousStable {
            return l("Roll Back Stable to \(build.tag)", "将稳定版回滚至 \(build.tag)", "安定版を \(build.tag) にロールバック", "將穩定版回滾至 \(build.tag)")
        }
        return l("Set \(build.tag) as Stable", "将 \(build.tag) 设为稳定版", "\(build.tag) を安定版に設定", "將 \(build.tag) 設為穩定版")
    }

    private func promoteConfirmLabel(_ build: HostedBuild) -> String {
        if build.isPreviousStable {
            return l("Roll Back to Stable", "回滚为稳定版", "安定版にロールバック", "回滾為穩定版")
        }
        return l("Set as Stable", "设为稳定版", "安定版に設定", "設為穩定版")
    }
}

/// Type-adapted configuration summary card (Native App / Emulator·Port Game / Installer / Runtime / Service).
private struct TypeConfigurationCard: View {
    @Environment(\.l) private var l
    let state: HostedState

    private var isRuntime: Bool { state.effectiveGizletKind == "runtime" }
    private var isService: Bool { state.effectiveGizletKind == "service" }
    private var isInstaller: Bool { state.isInstaller }
    private var isRunnerBackedGame: Bool {
        if let p = state.effectiveGamePlatform, p != "native" { return true }
        return state.runner != nil || state.payload != nil
    }

    var body: some View {
        let rows = configRows
        let note = typeNote
        let permissions = state.declaredPermissions
        if !rows.isEmpty || note != nil || !permissions.isEmpty {
            Card(spacing: 10) {
                HStack(spacing: 10) {
                    IconTile(symbol: symbol, tint: isRuntime ? .accentColor : isService ? .orange : .secondary, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        if let note {
                            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    StatusPill(text: l.gizletTypeBadge(kind: state.gizletKind, category: state.category, platform: state.platform, subcategories: state.effectiveSubcategories),
                               tone: isRuntime ? .busy : .plain)
                }
                if !rows.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(row.label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .frame(width: 110, alignment: .leading)
                                Text(row.value).font(row.monospaced ? .callout.monospaced() : .callout).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                if !permissions.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l("Permissions", "权限", "権限", "權限"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        ForEach(permissions, id: \.self) { perm in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(l.appPermission(perm)).font(.callout.weight(.medium))
                                    if let desc = l.appPermissionDescription(perm) {
                                        Text(desc).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(perm).font(.caption.monospaced())
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(l.appPermissionsNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var symbol: String {
        if isRuntime { return "cube.box.fill" }
        if isService { return "gearshape.2.fill" }
        if isInstaller { return "tray.and.arrow.down.fill" }
        if isRunnerBackedGame { return state.category == "game" ? "gamecontroller.fill" : "app.badge.checkmark" }
        return "app.badge.checkmark"
    }

    private var title: String {
        if isRuntime { return l("Shared Runtime Package", "共享运行时包", "共有ランタイムパッケージ", "共用執行時期套件") }
        if isService { return l("Background Service", "后台服务", "バックグラウンドサービス", "背景服務") }
        if isInstaller { return l("Handheld Store Installer", "掌机商店安装器", "携帯機ストアインストーラー", "掌機商店安裝器") }
        if isRunnerBackedGame {
            return state.category == "game"
                ? l("Emulator / Port Game", "模拟器 / 移植游戏", "エミュレータ / 移植ゲーム", "模擬器 / 移植遊戲")
                : l("Emulator / Port App", "模拟器 / 移植应用", "エミュレータ / 移植アプリ", "模擬器 / 移植應用")
        }
        return state.category == "game"
            ? l("Native Game", "原生游戏", "ネイティブゲーム", "原生遊戲")
            : l("Native App", "原生应用", "ネイティブアプリ", "原生應用")
    }

    private var typeNote: String? {
        if isRuntime {
            return l("Hidden from Store browsing; installed and shared automatically on Gizlet OS when dependent gizlets install.",
                     "默认不在商店主浏览页展示；当依赖它的作品安装到质子 OS 时自动拉取并复用。",
                     "ストア一覧には表示されず、依存する作品のインストール時に Gizlet OS で自動取得・共有されます。",
                     "預設不在商店主瀏覽頁展示；當相依作品安裝到質子 OS 時自動取得並共用。")
        }
        if isService {
            return l("Runs in the background on Gizlet OS; users confirm capabilities before installing.",
                     "在质子 OS 后台运行；用户安装前需要确认权限。",
                     "Gizlet OS のバックグラウンドで動作し、インストール前に権限の確認が必要です。",
                     "在質子 OS 背景運行；使用者安裝前需要確認權限。")
        }
        if isInstaller {
            return l("Shown in the handheld Store’s Installers shelf on Gizlet OS; hidden from desktop Store browsing.",
                     "仅展示在质子 OS 掌机商店的「安装器」分类，不在桌面端商店主列表中展示。",
                     "Gizlet OS 携帯機ストアの「インストーラー」に表示され、デスクトップ版ストアの一覧には表示されません。",
                     "僅顯示在質子 OS 掌機商店的「安裝器」分類，不在桌面端商店主列表中顯示。")
        }
        if isRunnerBackedGame {
            return l("Required runner and runtime packages are resolved and downloaded automatically during installation.",
                     "安装时会自动解析并拉取所需的 runner 与运行时依赖包。",
                     "インストール時に必要なランナーとランタイムが自動で解決・取得されます。",
                     "安裝時會自動解析並取得所需的 runner 與執行時期依賴套件。")
        }
        return nil
    }

    private var configRows: [(label: String, value: String, monospaced: Bool)] {
        var rows: [(String, String, Bool)] = []
        if let p = state.effectiveGamePlatform {
            rows.append((l("Platform", "平台", "プラットフォーム", "平台"), l.gamePlatform(p), false))
        }
        if !state.effectiveSubcategories.isEmpty {
            let names = state.effectiveSubcategories.map { l.subcategory($0) }.joined(separator: ", ")
            rows.append((l("Subcategories", "子分类", "サブカテゴリ", "子分類"), names, false))
        }
        if let rootfs = state.rootfs, !rootfs.isEmpty {
            rows.append(("RootFS", rootfs, true))
        }
        if !state.mountNames.isEmpty {
            rows.append((l("Mount names", "挂载名", "マウント名", "掛載名稱"), state.mountNames.joined(separator: ", "), true))
        }
        if let runner = state.runner, !runner.isEmpty {
            rows.append((l("Runner", "运行器", "ランナー", "執行器"), runner, true))
        }
        if !state.runtimes.isEmpty {
            rows.append((l("Runtimes", "运行时依赖", "ランタイム", "執行時期依賴"), state.runtimes.joined(separator: ", "), true))
        }
        if let payload = state.payload, !payload.isEmpty {
            rows.append((l("Payload", "载荷包", "ペイロード", "載荷包"), payload, true))
        }
        if !state.args.isEmpty {
            rows.append((l("Arguments", "启动参数", "起動引数", "啟動參數"), state.args.joined(separator: " "), true))
        }
        return rows
    }
}

/// The sheet owns its project key. Closing it never cancels a transfer or its server checks.
private struct UploadSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    let project: HostedGizlet
    @State private var loading = true
    @State private var retry = 0

    var body: some View {
        let publish = model.publishModel!
        let key = project.repo
        let state = publish.states[key]
        let uploading = publish.upload?.repo == key
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                AppIcon(remote: project.iconURL, name: project.name, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.uploadTitle(first: state?.builds.isEmpty == true)).font(.title2.bold())
                    Text(state?.name ?? project.name).foregroundStyle(.secondary).lineLimit(1)
                        .help(key)
                }
                Spacer()
                Button(uploading ? l("Close", "关闭", "閉じる", "關閉") : l("Cancel", "取消", "キャンセル", "取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if uploading, let active = publish.upload {
                        UploadProgress(upload: active)
                    } else if loading {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    } else if let problem = publish.stateProblems[key] {
                        NoticeBox(text: problem)
                        Button(l("Try Again", "重试", "再試行", "重試")) { retry += 1 }
                    } else if let state, state.canManage {
                        UploadProject(state: state)
                    } else {
                        NoticeBox(text: l("You can’t upload to this project.", "你没有此项目的上传权限。", "このプロジェクトへのアップロード権限がありません。", "你沒有此專案的上傳權限。"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(22).frame(width: 590, height: 455)
        .task(id: retry) {
            loading = true
            await publish.prepareUpload(key)
            loading = false
        }
        .onChange(of: uploading) { wasActive, isActive in
            if wasActive && !isActive { dismiss() }
        }
    }
}

private struct UploadProject: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    @State private var choosing = false
    @State private var choosingAsset = false
    @State private var pickingAsset: String?

    var body: some View {
        let publish = model.publishModel!
        VStack(alignment: .leading, spacing: 14) {
            source(publish)
            scanned(publish)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { publish.setFolder(folder, for: state.repo) }
        }
        .fileImporter(isPresented: $choosingAsset, allowedContentTypes: [.zip, .data]) { result in
            let slot = pickingAsset
            pickingAsset = nil
            if let slot, case .success(let file) = result {
                publish.chooseAssetFile(file, forAsset: slot, of: state.repo)
            }
        }
    }

    @ViewBuilder private func source(_ publish: PublishModel) -> some View {
        if let folder = publish.folder(for: state.repo) {
            HStack(spacing: 12) {
                IconTile(symbol: "folder.fill", size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(l("Project folder", "项目文件夹", "プロジェクトフォルダ", "專案資料夾")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        if case .ready = publish.scans[state.repo] {
                            Label("gizlet.toml", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.green)
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(abbreviated(folder)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(folder.path)
                }
                Spacer(minLength: 12)
                Button { choosing = true } label: {
                    Label(l("Change…", "更换…", "変更…", "更換…"), systemImage: "folder").labelStyle(.titleAndIcon)
                }
                Button { publish.scan(state.repo) } label: {
                    Label(l("Scan Again", "重新扫描", "再スキャン", "重新掃描"), systemImage: "arrow.clockwise").labelStyle(.titleAndIcon)
                }
                .disabled(publish.scans[state.repo] == .scanning)
            }
        }
    }

    @ViewBuilder private func scanned(_ publish: PublishModel) -> some View {
        switch publish.scans[state.repo] ?? .noFolder {
        case .noFolder:
            VStack(spacing: 10) {
                IconTile(symbol: "folder.badge.plus", size: 48)
                Text(l("This Mac has no project folder for \(state.name) yet.", "这台 Mac 上还没有记下 \(state.name) 的项目文件夹。",
                       "この Mac には \(state.name) のプロジェクトフォルダがまだ登録されていません。", "這台 Mac 上還沒有記下 \(state.name) 的專案資料夾。"))
                    .font(.headline).multilineTextAlignment(.center)
                Text(l("Choose the folder containing gizlet.toml and the packaged files.", "选择含 gizlet.toml 和已打包文件的项目文件夹。",
                       "gizlet.toml とパッケージがあるフォルダを選択してください。", "選擇含 gizlet.toml 和已封裝檔案的專案資料夾。"))
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                    .fixedSize(horizontal: false, vertical: true)
                Button { choosing = true } label: {
                    Label(l("Choose Project Folder…", "选择项目文件夹…", "プロジェクトフォルダを選択…", "選擇專案資料夾…"), systemImage: "folder").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        case .scanning:
            Divider()
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l("Reading the project…", "正在读取项目…", "プロジェクトを読み込み中…", "正在讀取專案…")).foregroundStyle(.secondary)
            }
        case .failed(let failure):
            Divider()
            problem(failure)
        case .ready(let scan):
            Divider()
            ready(publish, scan)
        }
    }

    @ViewBuilder private func problem(_ failure: PublishModel.ScanFailure) -> some View {
        let otherFolder = Button(l("Choose Another Folder", "换文件夹", "別のフォルダを選択", "換資料夾")) { choosing = true }
        switch failure {
        case .noGizletToml:
            NoticeBox(text: l("This folder has no gizlet.toml.", "这个文件夹里没有 gizlet.toml。", "このフォルダには gizlet.toml がありません。", "這個資料夾裡沒有 gizlet.toml。"))
            otherFolder
        case .idMismatch(let found):
            NoticeBox(text: l("This folder's gizlet.toml is \(found), not \(state.name)'s \(state.appID).", "这个文件夹的 gizlet.toml 是 \(found)，不是 \(state.name) 的 \(state.appID)。",
                           "このフォルダの gizlet.toml は \(found) で、\(state.name) の \(state.appID) ではありません。", "這個資料夾的 gizlet.toml 是 \(found)，不是 \(state.name) 的 \(state.appID)。"))
            otherFolder
        case .hostedMismatch(let found):
            NoticeBox(text: l("This folder's gizlet.toml says hosted = \"\(found)\", not \(state.repo). Change that line or choose another folder.",
                           "这个文件夹的 gizlet.toml 写着 hosted = \"\(found)\"，不是 \(state.repo)。改掉这一行，或者换文件夹。",
                           "このフォルダの gizlet.toml には hosted = \"\(found)\" とあり、\(state.repo) ではありません。この行を直すか、別のフォルダを選んでください。",
                           "這個資料夾的 gizlet.toml 寫著 hosted = \"\(found)\"，不是 \(state.repo)。改掉這一行，或者換資料夾。"))
            otherFolder
        case .other(let message):
            NoticeBox(text: message)
        }
    }

    @ViewBuilder private func ready(_ publish: PublishModel, _ scan: ProjectScan) -> some View {
        if let unchanged = publish.unchangedBuild(state.repo, scan) {
            let failed = state.builds.first { $0.build == unchanged && !$0.isStable }?.isFailed ?? false
            NoticeBox(text: failed ? l("Build #\(unchanged) did not pass the checks. Fix it, package again, then choose Scan Again.", "build #\(unchanged) 没通过检查。修好后重新打包，再点「重新扫描」。",
                                    "ビルド #\(unchanged) はチェックに通りませんでした。修正してパッケージを作り直し、「再スキャン」を選んでください。", "build #\(unchanged) 沒通過檢查。修好後重新打包，再點「重新掃描」。")
                                : l("Same as build #\(unchanged). Package again, then choose Scan Again; only what changed is uploaded.", "和 build #\(unchanged) 相同。重新打包后点「重新扫描」，只上传有变化的文件。",
                                    "ビルド #\(unchanged) と同じです。もう一度パッケージを作ってから「再スキャン」を選ぶと、変更分だけアップロードされます。", "和 build #\(unchanged) 相同。重新打包後點「重新掃描」，只上傳有變化的檔案。"),
                   symbol: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", tint: failed ? .orange : .secondary)
        } else {
            if !scan.missingPackages.isEmpty {
                let names = ListFormatter.localizedString(byJoining: orderedPlatforms(scan.missingPackages.map(\.platform)).map(l.platform))
                NoticeBox(text: l("gizlet.toml lists a \(names) package, but the folder has none. Package it, then choose Scan Again.", "gizlet.toml 列了 \(names) 包，文件夹里没找到。打包后点「重新扫描」。",
                               "gizlet.toml に \(names) のパッケージがありますが、フォルダに見つかりません。パッケージを作ってから「再スキャン」を選んでください。", "gizlet.toml 列了 \(names) 套件，資料夾裡沒找到。打包後點「重新掃描」。"))
            }
            if !scan.missingFiles.isEmpty {
                let files = scan.missingFiles.joined(separator: ", ")
                NoticeBox(text: l("\(files), which gizlet.toml names, is not in the folder. Add it, then choose Scan Again.", "gizlet.toml 用到的 \(files) 在文件夹里没找到。补上后点「重新扫描」。",
                               "gizlet.toml が指定している \(files) がフォルダにありません。追加してから「再スキャン」を選んでください。", "gizlet.toml 用到的 \(files) 在資料夾裡沒找到。補上後點「重新掃描」。"))
            }
            if !scan.missingAssets.isEmpty {
                let names = scan.missingAssets.map(\.file).joined(separator: ", ")
                NoticeBox(text: l("gizlet.toml declares shared asset pack(s) \(names), which were not found locally or in the previous release. Build or choose the .gzla file, then try again.",
                                  "gizlet.toml 声明了共享资源包 \(names)，本地文件夹中未找到且无法沿用上一版。请构建或手动选择对应 .gzla 文件后再试。",
                                  "gizlet.toml で宣言された共有アセットパック \(names) が見つからず、前回版も再利用できません。.gzla ファイルをビルドまたは選択してください。",
                                  "gizlet.toml 宣告了共享資源包 \(names)，本地資料夾中找不到且無法沿用上一版。請建置或手動選擇對應 .gzla 檔案後再試。"))
            }
            if scan.isComplete {
                let base = scan.inspect.version ?? state.version
                let platforms = orderedPlatforms(scan.packages.map(\.platform)).map(l.platform)
                LabeledContent(l("Expected version", "预计版本", "予定バージョン", "預計版本"), value: "v\(base)-dev.\(state.nextBuild)")
                LabeledContent(l("Platforms", "目标平台", "プラットフォーム", "目標平台"), value: ListFormatter.localizedString(byJoining: platforms))
                Text(summary(publish, scan)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !scan.inspect.assets.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    let hasLocalOnly = scan.inspect.assets.contains { !$0.download }
                    Text(hasLocalOnly
                         ? l("Asset slots", "资源槽位", "アセットスロット", "資源槽位")
                         : l("Shared assets (.gzla)", "共享资源包（.gzla）", "共有アセット（.gzla）", "共享資源包（.gzla）"))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    assetRows(publish, scan)
                }
            }
            DisclosureGroup(l("Package details", "安装包明细", "パッケージの詳細", "安裝套件明細")) {
                platformRows(scan).padding(.top, 6)
            }
            if let active = publish.upload {
                let name = publish.states[active.repo]?.name ?? active.repo
                Text(l("Wait for the upload of \(name) to finish.", "请等 \(name) 上传完成后再提交。", "\(name) のアップロード完了後に送信できます。", "請等 \(name) 上傳完成後再提交。"))
                    .foregroundStyle(.secondary)
            } else if scan.isComplete {
                Divider()
                HStack(spacing: 12) {
                    Text(l("Uploading a development build leaves the stable release unchanged.", "上传开发版不会切换稳定版。",
                           "開発版をアップロードしても安定版は変わりません。", "上傳開發版不會切換穩定版。"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(l("Upload Dev Build", "上传开发版", "開発版をアップロード", "上傳開發版")) { publish.startUpload(state.repo) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
        }
    }

    private func summary(_ publish: PublishModel, _ scan: ProjectScan) -> String {
        let packages = scan.packages.count, files = scan.files.count, reused = scan.reusedFiles.count
        let assetCount = scan.assets.count, reusedAssets = scan.reusedAssets.count
        var assetSuffix = ""
        if assetCount > 0 || reusedAssets > 0 {
            if reusedAssets > 0 && assetCount == 0 {
                assetSuffix = l(" · \(reusedAssets) shared \(reusedAssets == 1 ? "asset" : "assets") reused (0 B)",
                                " · 沿用 \(reusedAssets) 个共享资源包（0 B）",
                                " · 共有アセット \(reusedAssets) 個を再利用（0 B）",
                                " · 沿用 \(reusedAssets) 個共享資源包（0 B）")
            } else if reusedAssets > 0 {
                assetSuffix = l(" · \(assetCount) shared \(assetCount == 1 ? "asset" : "assets") (\(reusedAssets) reused, 0 B)",
                                " · \(assetCount) 个共享资源包（另沿用 \(reusedAssets) 个，0 B）",
                                " · 共有アセット \(assetCount) 個（\(reusedAssets) 個を再利用、0 B）",
                                " · \(assetCount) 個共享資源包（另沿用 \(reusedAssets) 個，0 B）")
            } else {
                assetSuffix = l(" · \(assetCount) shared \(assetCount == 1 ? "asset" : "assets")",
                                " · \(assetCount) 个共享资源包",
                                " · 共有アセット \(assetCount) 個",
                                " · \(assetCount) 個共享資源包")
            }
        }
        if reused > 0 {
            let size = l.bytes(scan.totalBytes)
            return l("\(packages) packages, \(files) store files (\(reused) reused)\(assetSuffix), \(size) in all",
                     "\(packages) 个包，\(files) 个商店文件（沿用 \(reused) 个）\(assetSuffix)，共 \(size)",
                     "パッケージ \(packages) 個、ストア用ファイル \(files) 個（\(reused) 個を再利用）\(assetSuffix)、合計 \(size)",
                     "\(packages) 個套件，\(files) 個商店檔案（沿用 \(reused) 個）\(assetSuffix)，共 \(size)")
        }
        if publish.storeFilesUnchanged(state.repo, scan) {
            let size = l.bytes(scan.packages.reduce(0) { $0 + $1.size } + scan.assets.reduce(0) { $0 + $1.size })
            return l("\(packages) packages\(assetSuffix); the store files have not changed and are not sent; \(size) in all",
                     "\(packages) 个包\(assetSuffix)；商店文件没变，不用传，共 \(size)",
                     "パッケージ \(packages) 個\(assetSuffix)。ストア用ファイルは変更がないので送信しません。合計 \(size)",
                     "\(packages) 個套件\(assetSuffix)；商店檔案沒變，不用傳，共 \(size)")
        }
        let size = l.bytes(scan.totalBytes)
        return l("\(packages) packages and \(files) store files\(assetSuffix), \(size) in all",
                 "\(packages) 个包和 \(files) 个商店文件\(assetSuffix)，共 \(size)",
                 "パッケージ \(packages) 個とストア用ファイル \(files) 個\(assetSuffix)、合計 \(size)",
                 "\(packages) 個套件和 \(files) 個商店檔案\(assetSuffix)，共 \(size)")
    }

    /// One row per `[[assets]]` slot `gizlet.toml` declares, with "Use previous · 0 B" toggle and `.gzla` picker
    /// for hosted slots, or a "Not uploaded (local lookup)" badge for `download = false` local slots.
    @ViewBuilder private func assetRows(_ publish: PublishModel, _ scan: ProjectScan) -> some View {
        InsetList {
            ForEach(Array(scan.inspect.assets.enumerated()), id: \.element.name) { index, wanted in
                if index > 0 { Divider().padding(.leading, 46) }
                if !wanted.download {
                    HStack(spacing: 10) {
                        IconTile(symbol: wanted.kind == .file ? "doc" : "folder", tint: .secondary, size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(wanted.displayTitle(for: l.tag)).fontWeight(.medium)
                                if wanted.displayTitle(for: l.tag) != wanted.name {
                                    Text(wanted.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Text(wanted.mount.isEmpty ? "/" : wanted.mount)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                if !wanted.required {
                                    Text(l("Optional", "可选", "任意", "可選"))
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(l("Not uploaded (local lookup)", "不上传（本地查找）", "アップロードなし（ローカル検索）", "不上傳（本地查找）"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(l("Not uploaded (local lookup)", "不上传（本地查找）", "アップロードなし（ローカル検索）", "不上傳（本地查找）"))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.blue.opacity(0.14), in: Capsule())
                            .foregroundStyle(.blue)
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.green)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                } else {
                    let isReused = scan.reusedAssets.contains { $0.name == wanted.name }
                    let local = scan.assets.first { $0.name == wanted.name } ?? scan.discoveredAssets[wanted.name]
                    let prev = scan.reusableAssetOptions[wanted.name]
                    let missing = !isReused && !scan.assets.contains { $0.name == wanted.name }
                    HStack(spacing: 10) {
                        IconTile(symbol: "archivebox", tint: missing ? .orange : isReused ? .green : .secondary, size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(wanted.displayTitle(for: l.tag)).fontWeight(.medium)
                                if wanted.displayTitle(for: l.tag) != wanted.name {
                                    Text(wanted.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Text(wanted.mount.isEmpty ? "/" : wanted.mount)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                if !wanted.required {
                                    Text(l("Optional DLC", "可选 DLC", "任意 DLC", "可選 DLC"))
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Color.purple.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.purple)
                                }
                            }
                            if isReused, let prev {
                                let localDiffers = local.map { $0.sha256 != prev.sha256 } ?? false
                                Text(localDiffers
                                     ? l("Use previous · 0 B (local .gzla differs)", "沿用上一版 · 0 B（本地 .gzla 有变动）",
                                         "前回を再利用 · 0 B（ローカル .gzla に変更あり）", "沿用上一版 · 0 B（本地 .gzla 有變動）")
                                     : l("Use previous · 0 B", "沿用上一版 · 0 B", "前回を再利用 · 0 B", "沿用上一版 · 0 B"))
                                    .font(.caption).foregroundStyle(localDiffers ? .orange : .secondary)
                            } else if let chosen = scan.assets.first(where: { $0.name == wanted.name }) {
                                Text("\(chosen.url.lastPathComponent) · \(l.bytes(chosen.size))")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            } else {
                                Text(wanted.file)
                                    .font(.caption.monospaced()).foregroundStyle(.orange).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 8)
                        if isReused, let local {
                            Button(l("Use Local", "改用本地", "ローカルを使う", "改用本地")) {
                                publish.setAssetReuse(wanted.name, reuse: false, for: state.repo)
                            }
                            .controlSize(.small)
                            .help(l.bytes(local.size))
                        } else if !isReused, prev != nil {
                            Button(l("Use Previous · 0 B", "沿用上一版 · 0 B", "前回を再利用 · 0 B", "沿用上一版 · 0 B")) {
                                publish.setAssetReuse(wanted.name, reuse: true, for: state.repo)
                            }
                            .controlSize(.small)
                        }
                        Button(l("Choose .gzla…", "选择 .gzla…", ".gzla を選択…", "選擇 .gzla…")) {
                            pickingAsset = wanted.name
                            choosingAsset = true
                        }
                        .controlSize(.small)
                        Image(systemName: missing ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(missing ? Color.orange : Color.green)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                }
            }
        }
    }

    /// One row per platform `gizlet.toml` lists: what was found for it, or that nothing was.
    @ViewBuilder private func platformRows(_ scan: ProjectScan) -> some View {
        let wanted = orderedPlatforms(scan.inspect.packages.map(\.platform))
        InsetList {
            ForEach(Array(wanted.enumerated()), id: \.element) { index, platform in
                let found = scan.packages.filter { $0.platform == platform }
                let missing = scan.missingPackages.contains { $0.platform == platform }
                let entries = scan.inspect.packages.filter { $0.platform == platform }
                if index > 0 { Divider().padding(.leading, 46) }
                HStack(spacing: 10) {
                    IconTile(symbol: platformSymbol(platform), tint: missing ? .orange : .secondary, size: 26)
                    Text(l.platform(platform)).fontWeight(.medium).frame(width: 96, alignment: .leading)
                    Text(entries.map(\.target).joined(separator: " · ") + " · " + Set(entries.map(\.tier)).sorted().joined(separator: "/"))
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 12)
                    Text(found.isEmpty ? "—" : l.bytes(found.reduce(0) { $0 + $1.size })).monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: missing ? "xmark.circle.fill" : "checkmark.circle.fill").foregroundStyle(missing ? Color.orange : Color.green)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .help(found.map(\.url.lastPathComponent).joined(separator: ", "))
            }
        }
    }

    private func abbreviated(_ folder: URL) -> String {
        folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

private struct UploadProgress: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let upload: PublishModel.Upload

    var body: some View {
        let publish = model.publishModel!
        let fractions = upload.fractions
        let special = ["assets", "files"]
        let platforms = orderedPlatforms(Array(fractions.keys).filter { !special.contains($0) })
            + special.filter { fractions[$0] != nil }
        if let tag = upload.tag { Text(tag).font(.headline).textSelection(.enabled) }
        if !platforms.isEmpty {
            InsetList {
                ForEach(Array(platforms.enumerated()), id: \.element) { index, platform in
                    let fraction = fractions[platform] ?? 0
                    if index > 0 { Divider().padding(.leading, 46) }
                    HStack(spacing: 10) {
                        IconTile(symbol: platformSymbol(platform), tint: fraction >= 1 ? .green : .accentColor, size: 26)
                        Text(l.platform(platform)).fontWeight(.medium).frame(width: 110, alignment: .leading)
                        ProgressView(value: fraction).tint(fraction >= 1 ? .green : .accentColor)
                        Text("\(Int((fraction * 100).rounded(.down)))%").monospacedDigit().frame(width: 44, alignment: .trailing).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                }
            }
        }
        if upload.phase == .opening {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l("Starting the build…", "正在开始 build…", "ビルドを開始しています…", "正在開始 build…")).foregroundStyle(.secondary)
            }
        }
        if upload.phase == .interrupted {
            HStack(spacing: 12) {
                NoticeBox(text: l("The upload was interrupted. What was sent is kept for 24 hours, and it goes on by itself when the connection is back.",
                               "上传中断了，已传的部分保留 24 小时。网络恢复后自动继续。",
                               "アップロードが中断されました。送信済みの部分は 24 時間保持され、接続が戻ると自動で再開します。",
                               "上傳中斷了，已傳的部分保留 24 小時。網路恢復後自動繼續。"), symbol: "wifi.exclamationmark")
                Button(l("Resume Upload", "继续上传", "アップロードを再開", "繼續上傳")) { publish.resumeUpload() }
            }
        } else if upload.phase == .checking {
            HStack {
                ProgressView().controlSize(.small)
                Text(publish.statusLine ?? "")
            }
        } else if let build = upload.build, upload.phase == .sending {
            HStack(spacing: 12) {
                ProgressView(value: upload.fraction).progressViewStyle(.circular).controlSize(.small)
                Text(l("Uploading build #\(build): \(l.bytes(upload.sentBytes)) of \(l.bytes(upload.totalBytes))", "上传 build #\(build)：\(l.bytes(upload.sentBytes)) / \(l.bytes(upload.totalBytes))",
                       "ビルド #\(build) をアップロード中：\(l.bytes(upload.sentBytes)) / \(l.bytes(upload.totalBytes))", "上傳 build #\(build)：\(l.bytes(upload.sentBytes)) / \(l.bytes(upload.totalBytes))"))
                    .fontWeight(.medium).monospacedDigit()
                Spacer(minLength: 12)
                Text(l("Uploading goes on with the window closed.", "关掉窗口也会继续上传。", "ウインドウを閉じてもアップロードは続きます。", "關掉視窗也會繼續上傳。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

func orderedPlatforms(_ platforms: [String]) -> [String] {
    let unique = Array(Set(platforms))
    return unique.sorted { (platformOrder.firstIndex(of: $0) ?? 99, $0) < (platformOrder.firstIndex(of: $1) ?? 99, $1) }
}

/// Rows on a faint inset panel, inside a card.
private struct InsetList<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.025), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.07)))
    }
}

/// One build or stable release: its channel's icon, tag and state, where it came from, its platforms and its actions.
private struct BuildRow<Actions: View>: View {
    let compact: Bool
    let symbol: String
    let tone: Tone
    let tag: String
    let status: String
    let platforms: [String]
    let meta: String
    var busy = false
    var failure: String?
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                             : AnyLayout(HStackLayout(spacing: 14))
        layout {
            HStack(alignment: .top, spacing: 12) {
                if busy {
                    ProgressView().controlSize(.small).frame(width: 36, height: 36)
                } else if !compact {
                    IconTile(symbol: symbol, tint: tone.color, size: 36)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(tag).font(.system(.body, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                        StatusPill(text: status, tone: tone).fixedSize()
                    }
                    Text(meta).font(.caption).foregroundStyle(.secondary)
                    if !platforms.isEmpty { PlatformChips(platforms: orderedPlatforms(platforms)).padding(.top, 1) }
                    if let failure {
                        NoticeBox(text: failure, symbol: "xmark.octagon.fill", tint: .red).padding(.top, 3)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                if compact { HStack(spacing: 6) { actions() }.fixedSize() }
                VStack(alignment: compact ? .leading : .trailing, spacing: 6) { actions() }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
    }
}

/// A row saying a list has nothing yet.
private struct EmptyRow: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, tint: .secondary, size: 36)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
    }
}

extension HostedBuild {
    /// The tone of its pill and icon.
    fileprivate var tone: Tone {
        if isFailed { return .bad }
        if isPending { return .busy }
        switch role {
        case "latest": return .dev
        case "stable": return .stable
        default: return .plain
        }
    }

    /// The symbol of its icon.
    fileprivate var symbol: String {
        if isFailed { return "xmark.octagon.fill" }
        switch role {
        case "latest": return "hammer.fill"
        case "spare": return "hammer"
        case "stable": return "checkmark.seal.fill"
        case "previous_stable": return "clock.arrow.circlepath"
        default: return isStable ? "checkmark.seal" : "hammer"
        }
    }
}

private struct BuildsList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    let compact: Bool
    @Binding var promoting: HostedBuild?

    var body: some View {
        let publish = model.publishModel!
        let key = state.repo
        let builds = state.builds.filter { !($0.isFailed && publish.isDismissed($0, of: key)) }
        VStack(alignment: .leading, spacing: 10) {
            Card(padding: 0, spacing: 0) {
                if builds.isEmpty {
                    EmptyRow(symbol: "hammer", text: l("Builds show here once the first is uploaded.", "上传第一个 build 后显示在这里。", "最初のビルドをアップロードするとここに表示されます。", "上傳第一個 build 後顯示在這裡。"))
                }
                ForEach(Array(builds.enumerated()), id: \.element.id) { index, build in
                    if index > 0 { Divider().padding(.leading, 66) }
                    row(build, publish: publish, key: key)
                }
            }
        }
    }

    @ViewBuilder private func row(_ build: HostedBuild, publish: PublishModel, key: String) -> some View {
        BuildRow(compact: compact, symbol: build.symbol, tone: build.tone, tag: build.tag, status: l.role(build), platforms: build.platforms, meta: meta(build),
                 busy: build.isPending, failure: build.isFailed ? l.buildFailure(build) : nil) {
            if build.isFailed {
                Button(l("OK", "知道了", "OK", "知道了")) { publish.dismiss(build, of: key) }
            }
            if build.isReady && !build.isStable && build.promotable {
                if build.isPreviousStable {
                    Button { promoting = build } label: {
                        Label(l("Roll Back to Stable", "回滚为稳定版", "安定版にロールバック", "回滾為穩定版"),
                              systemImage: "clock.arrow.circlepath").labelStyle(.titleAndIcon)
                    }
                    .disabled(publish.busy.contains(key))
                } else {
                    Button { promoting = build } label: {
                        Label(l("Set as Stable", "设为稳定版", "安定版に設定", "設為穩定版"),
                              systemImage: "checkmark.seal.fill").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderedProminent).tint(.green)
                    .disabled(publish.busy.contains(key))
                }
            }
            if build.isReady && build.role == "latest" {
                if publish.installing.contains(key) {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await publish.installLatestDev(of: key) } } label: {
                        Label(l("Install on This Mac", "在这台 Mac 上安装", "この Mac にインストール", "在這台 Mac 上安裝"), systemImage: "arrow.down.circle").labelStyle(.titleAndIcon)
                    }
                    .disabled(!build.platforms.contains("macos"))
                    .help(build.platforms.contains("macos") ? "" : l("This build has no macOS package", "这个 build 没有 macOS 包", "このビルドには macOS パッケージがありません", "這個 build 沒有 macOS 套件"))
                }
            }
            if build.isReady {
                InstallOnHandheldMenu(repo: key, channel: (build.isStablePointer || build.isPreviousStable) ? .stable : .dev, tag: build.tag, hasPackage: build.platforms.contains("gizlet-os"))
            }
        }
    }

    private func meta(_ build: HostedBuild) -> String {
        var parts: [String] = []
        if let n = build.build { parts.append("#\(n)") }
        parts.append(l.source(build.source))
        if let commit = build.source?.commit { parts.append(String(commit.prefix(7))) }
        if let date = build.createdAt.flatMap(parseServerDate) {
            parts.append(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(l.locale)))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// A list's title with how many it holds, and a note on what is kept.
// MARK: GitHub repository

private let workflowJob: (Localizer) -> String = { l in
    """
      upload:
        needs: packages        \(l("# the job that makes the gizlet-packages artifact", "# 产出 gizlet-packages artifact 的 job", "# gizlet-packages アーティファクトを作るジョブ", "# 產出 gizlet-packages artifact 的 job"))
        if: github.event_name == 'push'
        permissions:
          contents: read
          id-token: write
        uses: gizlet/.github/.github/workflows/hosted-build.yml@latest
    """
}

/// The Gizlet GitHub App, installed on private repositories so Gizlet can check them.
private let githubAppInstall = URL(string: "https://github.com/apps/gizlet/installations/new")!

private struct GitHubTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    @State private var query = ""
    @State private var binding: String?
    @State private var unbinding = false

    var body: some View {
        let publish = model.publishModel!
        let key = state.repo
        VStack(alignment: .leading, spacing: 16) {
            Text(l("With a GitHub repository bound, \(state.name)'s page shows its source, and GitHub Actions on its default branch can upload builds too. Stable releases and version changes still happen only here.",
                   "绑定一个 GitHub 仓库后，\(state.name) 的页面显示源码地址；仓库默认分支上的 GitHub Actions 也能上传 build。发布正式版和改版本仍然只在这里做。",
                   "GitHub リポジトリを連携すると、\(state.name) のページにソースが表示され、デフォルトブランチの GitHub Actions からもビルドをアップロードできます。正式版の公開とバージョン変更は引き続きここだけで行います。",
                   "綁定一個 GitHub 儲存庫後，\(state.name) 的頁面顯示原始碼位址；儲存庫預設分支上的 GitHub Actions 也能上傳 build。發佈正式版和改版本仍然只在這裡做。"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let github = state.github {
                bound(github, publish)
            } else if let problem = publish.repoProblems[key], publish.repos[key] == nil {
                Label(problem, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
                Button(l("Try Again", "重试", "再試行", "重試")) { Task { await publish.loadRepos(key, matching: query) } }
            } else if let list = publish.repos[key] {
                if list.linked { repositories(list, publish) } else { unlinked(publish) }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: "\(key) \(query) \(state.github == nil)") {
            guard state.github == nil else { return }
            if !query.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard !Task.isCancelled else { return }
            await publish.loadRepos(key, matching: query)
        }
        .alert(binding.map { l("Bind \($0)?", "绑定 \($0)？", "\($0) を連携しますか？", "綁定 \($0)？") } ?? "",
               isPresented: Binding(get: { binding != nil }, set: { if !$0 { binding = nil } }), presenting: binding) { repo in
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
            Button(l("Bind \(repo)", "绑定 \(repo)", "\(repo) を連携", "綁定 \(repo)")) { Task { await publish.bind(repo, to: key) } }
        } message: { repo in
            Text("• " + l("\(state.name)'s page shows its source at github.com/\(repo).", "\(state.name) 的页面显示源码地址 github.com/\(repo)。",
                          "\(state.name) のページにソースコード github.com/\(repo) が表示されます。", "\(state.name) 的頁面顯示原始碼位址 github.com/\(repo)。")
                 + "\n• " + l("GitHub Actions runs from pushes to its default branch can upload builds, as development builds only.",
                              "这个仓库默认分支上 push 触发的 GitHub Actions 可以上传 build，只出开发版。",
                              "このリポジトリのデフォルトブランチへの push で動く GitHub Actions がビルドをアップロードできます（開発版のみ）。",
                              "這個儲存庫預設分支上 push 觸發的 GitHub Actions 可以上傳 build，只出開發版。")
                 + "\n• " + l("Anyone with write access can change its workflows, and so upload builds. Only you can still publish stable releases and change the version.",
                              "仓库里有写权限的人都能改工作流，也就都能上传 build。发布正式版和改版本仍然只有你能做。",
                              "書き込み権限のある人は誰でもワークフローを変更でき、ビルドもアップロードできます。正式版の公開とバージョン変更は引き続きあなただけが行えます。",
                              "儲存庫裡有寫入權限的人都能改工作流程，也就都能上傳 build。發佈正式版和改版本仍然只有你能做。"))
        }
        .alert(l("Unbind \(state.github?.shortName ?? "")?", "解除和 \(state.github?.shortName ?? "") 的绑定？", "\(state.github?.shortName ?? "") との連携を解除しますか？", "解除和 \(state.github?.shortName ?? "") 的綁定？"),
               isPresented: $unbinding) {
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
            Button(l("Unbind", "解除绑定", "連携を解除", "解除綁定"), role: .destructive) { Task { await publish.unbind(key) } }
        } message: {
            Text(l("The page no longer shows the source, and uploads from this repository's Actions are refused. Existing builds are not affected, and you can bind it again later.",
                   "页面上不再显示源码地址，这个仓库的 Actions 再上传会被拒绝。已有的 build 不受影响，以后可以重新绑定。",
                   "ページにソースは表示されなくなり、このリポジトリの Actions からのアップロードは拒否されます。既存のビルドには影響せず、あとで再び連携できます。",
                   "頁面上不再顯示原始碼位址，這個儲存庫的 Actions 再上傳會被拒絕。已有的 build 不受影響，以後可以重新綁定。"))
        }
    }

    @ViewBuilder private func unlinked(_ publish: PublishModel) -> some View {
        Card(spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "person.badge.key.fill", size: 36)
                Text(l("Your Gizlet account is not connected to GitHub yet. Connect it so your permission on repositories can be checked.",
                       "你的 Gizlet 账号还没有连接 GitHub。连接后才能确认你对仓库的权限。",
                       "Gizlet アカウントはまだ GitHub に接続されていません。接続すると、リポジトリへの権限を確認できます。",
                       "你的 Gizlet 帳號還沒有連接 GitHub。連接後才能確認你對儲存庫的權限。"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(l("Connect GitHub", "连接 GitHub", "GitHub を接続", "連接 GitHub")) { publish.connectGitHub() }.buttonStyle(.borderedProminent)
                if publish.connectingGitHub {
                    Button(l("Refresh", "刷新", "更新", "重新整理")) { Task { await publish.loadRepos(state.repo, matching: query) } }
                    Text(l("Connect it in the browser, then come back and refresh.", "在浏览器里连接后回到这里，点「刷新」。", "ブラウザで接続してから戻って「更新」を選んでください。", "在瀏覽器裡連接後回到這裡，點「重新整理」。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func repositories(_ list: GitHubRepoList, _ publish: PublishModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Card(padding: 0, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(l("Search repositories, or type owner/repo", "搜索仓库，或者输入 owner/repo", "リポジトリを検索、または owner/repo を入力", "搜尋儲存庫，或者輸入 owner/repo"), text: $query)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider()
                if list.repos.isEmpty {
                    EmptyRow(symbol: "book.closed", text: l("No repositories found.", "没有找到仓库。", "リポジトリが見つかりません。", "沒有找到儲存庫。"))
                }
                ForEach(Array(list.repos.enumerated()), id: \.element.id) { index, repo in
                    if index > 0 { Divider().padding(.leading, 62) }
                    HStack(spacing: 12) {
                        IconTile(symbol: repo.isPrivate ? "lock.fill" : "book.closed.fill", tint: repo.bindable ? .accentColor : .secondary, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(repo.repo).fontWeight(.medium)
                            Text([repo.permission ?? "", repo.isPrivate ? l("Private", "私有", "非公開", "私有") : l("Public", "公开", "公開", "公開")].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        if repo.bindable {
                            Button(l("Bind", "绑定", "連携", "綁定")) { binding = repo.repo }.disabled(publish.busy.contains(state.repo))
                        } else {
                            Text(l.bindReason(repo)).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            if repo.reason == "app_not_installed" {
                                Button(l("Install App", "安装 App", "App をインストール", "安裝 App")) { publish.open(githubAppInstall) }
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .opacity(repo.bindable ? 1 : 0.8)
                }
            }
            let login = list.login ?? ""
            Text(l("Lists the repositories of your GitHub account \(login) and its organizations. A repository can be bound to one gizlet only; one already published to the Store with GitHub Actions cannot be bound.",
                   "列出你的 GitHub 账号 \(login) 和所在组织的仓库。一个仓库只能绑定一个 gizlet；已经用 GitHub Actions 发布到 Store 的仓库不能绑定。",
                   "GitHub アカウント \(login) と所属組織のリポジトリを表示します。1 つのリポジトリに連携できる gizlet は 1 つだけで、GitHub Actions でストアに公開済みのリポジトリは連携できません。",
                   "列出你的 GitHub 帳號 \(login) 和所在組織的儲存庫。一個儲存庫只能綁定一個 gizlet；已經用 GitHub Actions 發佈到 Store 的儲存庫不能綁定。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2)
        }
    }

    @ViewBuilder private func bound(_ github: HostedGitHub, _ publish: PublishModel) -> some View {
        Card(spacing: 14) {
            HStack(spacing: 12) {
                IconTile(symbol: "link", tint: .green, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(github.repo).fontWeight(.semibold).textSelection(.enabled)
                    Text(boundLine(github)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(l("Unbind", "解除绑定", "連携を解除", "解除綁定")) { unbinding = true }.disabled(publish.busy.contains(state.repo))
            }
            Divider()
            Text(l("To have pushes upload builds too, add this job to the repository's workflow. The skill's assets/hosted-ci.yml is a complete template, packaging for all four platforms.",
                   "让推送也上传 build：在仓库的工作流里加上这个 job。skill 的 assets/hosted-ci.yml 是完整模板，包括四个平台的打包。",
                   "push でもビルドをアップロードするには、リポジトリのワークフローにこのジョブを追加します。skill の assets/hosted-ci.yml は 4 プラットフォームのパッケージ作成を含む完全なテンプレートです。",
                   "讓推送也上傳 build：在儲存庫的工作流程裡加上這個 job。skill 的 assets/hosted-ci.yml 是完整範本，包括四個平台的打包。"))
                .fixedSize(horizontal: false, vertical: true)
            Text(workflowJob(l))
                .font(.callout.monospaced()).textSelection(.enabled)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
            HStack {
                Button { publish.copy(workflowJob(l)) } label: {
                    Label(l("Copy", "复制", "コピー", "複製"), systemImage: "doc.on.doc").labelStyle(.titleAndIcon)
                }
                Spacer()
                if let last = state.builds.first(where: { $0.source?.kind == "github-actions" }), let n = last.build {
                    Text(l("Latest: build #\(n), from GitHub Actions.", "最近一次：build #\(n)，来自 GitHub Actions。", "最新：GitHub Actions からのビルド #\(n)。", "最近一次：build #\(n)，來自 GitHub Actions。"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(l("No builds from GitHub yet.", "还没有来自 GitHub 的 build。", "GitHub からのビルドはまだありません。", "還沒有來自 GitHub 的 build。")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func boundLine(_ github: HostedGitHub) -> String {
        let who = github.boundBy ?? ""
        let when = github.boundDate.map { $0.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(l.locale)) } ?? ""
        return l("Bound by \(who) on \(when) · the page links to its source", "\(who) 在 \(when) 绑定 · 页面显示「源码」链接",
                 "\(who) が \(when) に連携 · ページにソースへのリンクを表示", "\(who) 在 \(when) 綁定 · 頁面顯示「原始碼」連結")
    }
}

// MARK: Settings

private struct GizletSettingsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    @State private var choosing = false
    @State private var deleting = false

    var body: some View {
        let publish = model.publishModel!
        VStack(alignment: .leading, spacing: 20) {
            Card(padding: 0, spacing: 0) {
                SettingRow(symbol: "globe", title: l("Address", "地址", "アドレス", "位址"), value: state.repo,
                           note: l("Cannot change", "建立后不能改", "作成後は変更できません", "建立後不能改")) { EmptyView() }
                Divider().padding(.leading, 62)
                SettingRow(symbol: "number", title: "id", value: state.appID,
                           note: l("Cannot change; the id in uploaded gizlet.toml files must match it", "建立后不能改；上传的 gizlet.toml 的 id 必须和它一样",
                                   "作成後は変更できません。アップロードする gizlet.toml の id はこれと同じにしてください", "建立後不能改；上傳的 gizlet.toml 的 id 必須和它一樣")) { EmptyView() }
                Divider().padding(.leading, 62)
                GizletIDSettingRow(state: state)
                Divider().padding(.leading, 62)
                SettingRow(symbol: "folder", title: l("Project folder", "项目文件夹", "プロジェクトフォルダ", "專案資料夾"),
                           value: publish.folder(for: state.repo).map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? "—") {
                    Button(publish.folder(for: state.repo) == nil ? l("Choose…", "选择…", "選択…", "選擇…") : l("Change…", "更换…", "変更…", "更換…")) { choosing = true }
                        .disabled(publish.upload?.repo == state.repo)
                }
            }
            if state.isHosted {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(symbol: "trash.fill", tint: .red, size: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l("Delete This Gizlet", "删除这个 gizlet", "この gizlet を削除", "刪除這個 gizlet")).font(.headline)
                        Text(l("Its page, installs and updates stop. The address \(state.repo) is never used again by anyone. Type its slug to confirm.",
                               "页面、安装和更新都会停止。地址 \(state.repo) 以后不会再给任何人用。删除前要输入 slug 确认。",
                               "ページ、インストール、アップデートはすべて停止します。アドレス \(state.repo) は今後だれにも使われません。削除するには slug を入力して確認してください。",
                               "頁面、安裝和更新都會停止。位址 \(state.repo) 以後不會再給任何人用。刪除前要輸入 slug 確認。"))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button(l("Delete…", "删除…", "削除…", "刪除…"), role: .destructive) { deleting = true }
                        .disabled(publish.upload?.repo == state.repo)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.25)))
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { publish.setFolder(folder, for: state.repo, scanNow: false) }
        }
        .sheet(isPresented: $deleting) { DeleteSheet(state: state).environment(model).environment(\.l, l) }
    }
}

/// Editable Gizlet ID (short link) row in Settings: checks availability live, saves via PUT, removes via DELETE.
private struct GizletIDSettingRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    @State private var input = ""
    @State private var statusText = ""
    @State private var statusGood = false
    @State private var checking = false
    @State private var saving = false
    @State private var checkTask: Task<Void, Never>?

    private var currentID: String { state.gizletID ?? state.shortLink ?? "" }
    private var hostPrefix: String {
        let site = model.site.displaySite.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        return "\(site)/"
    }

    var body: some View {
        let publish = model.publishModel!
        let normalized = GizletLinkValidation.normalize(input)
        let minLen = publish.accountInfo?.effectiveLinkMinLength ?? 6
        let unchanged = normalized == currentID
        let localProblem = normalized.isEmpty ? nil : GizletLinkValidation.problem(for: normalized, minLength: minLen)
        let canSave = state.canManage && !saving && !normalized.isEmpty && !unchanged && localProblem == nil && !publish.busy.contains(state.repo)

        HStack(alignment: .top, spacing: 12) {
            IconTile(symbol: "link", tint: .secondary, size: 34)
            Text("Gizlet ID").foregroundStyle(.secondary).frame(width: 120, alignment: .leading).padding(.top, 6)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(hostPrefix).font(.body.monospaced()).foregroundStyle(.secondary)
                    TextField(l("custom-id", "自定义短链", "カスタムID", "自訂短鏈"), text: $input)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .disabled(!state.canManage || saving)
                        .frame(maxWidth: 240)
                        .onSubmit { if canSave { submitSave(publish) } }
                    if state.canManage {
                        Button(l("Save", "保存", "保存", "儲存")) { submitSave(publish) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canSave)
                    }
                    if !currentID.isEmpty, let url = publish.installLink(state) {
                        Button { publish.copy(url) } label: {
                            Label(l("Copy", "复制", "コピー", "複製"), systemImage: "doc.on.doc").labelStyle(.titleAndIcon)
                        }
                    }
                    if state.canManage && !currentID.isEmpty {
                        Button(l("Remove", "移除", "解除", "移除"), role: .destructive) { submitRemove(publish) }
                            .disabled(saving || publish.busy.contains(state.repo))
                    }
                }
                if checking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(l("Checking availability…", "正在检查是否可用…", "利用可能か確認中…", "正在檢查是否可用…"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if !statusText.isEmpty {
                    Text(statusText).font(.caption).foregroundStyle(statusGood ? Color.green : Color.red)
                } else {
                    Text(l("At least \(minLen) characters (lowercase letters, digits, single hyphens). Previous IDs redirect for 30 days.",
                           "至少 \(minLen) 个字符（小写字母、数字和单个连字符）。修改后旧 ID 仍保留重定向 30 天。",
                           "\(minLen) 文字以上（小文字・数字・単一のハイフン）。変更後も以前の ID は 30 日間リダイレクトされます。",
                           "至少 \(minLen) 個字元（小寫字母、數字和單個連字號）。修改後舊 ID 仍保留重導向 30 天。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .onAppear { syncFromState() }
        .onChange(of: state.repo) { _, _ in syncFromState() }
        .onChange(of: currentID) { _, _ in syncFromState() }
        .onChange(of: input) { _, newValue in scheduleCheck(newValue, publish: publish, minLen: minLen) }
    }

    private func syncFromState() {
        checkTask?.cancel()
        input = currentID
        statusText = ""
        checking = false
    }

    private func scheduleCheck(_ raw: String, publish: PublishModel, minLen: Int) {
        checkTask?.cancel()
        checking = false
        let id = GizletLinkValidation.normalize(raw)
        if id.isEmpty || id == currentID {
            statusText = ""
            return
        }
        if let problem = GizletLinkValidation.problem(for: id, minLength: minLen) {
            statusGood = false
            statusText = l.linkProblem(problem)
            return
        }
        checking = true
        let repo = state.repo
        checkTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let result = await publish.checkLink(id, for: repo)
            guard !Task.isCancelled, GizletLinkValidation.normalize(input) == id else { return }
            checking = false
            switch result {
            case .available:
                statusGood = true
                statusText = l("\(hostPrefix)\(id) is available.", "\(hostPrefix)\(id) 可用。", "\(hostPrefix)\(id) は利用可能です。", "\(hostPrefix)\(id) 可用。")
            case .mine(let current):
                statusGood = true
                statusText = current
                    ? l("Already this gizlet's Gizlet ID.", "已是当前作品的 Gizlet ID。", "すでにこの作品の Gizlet ID です。", "已是當前作品的 Gizlet ID。")
                    : l("\(hostPrefix)\(id) is available.", "\(hostPrefix)\(id) 可用。", "\(hostPrefix)\(id) は利用可能です。", "\(hostPrefix)\(id) 可用。")
            case .taken:
                statusGood = false
                statusText = l("\(hostPrefix)\(id) is already taken.", "\(hostPrefix)\(id) 已被占用。", "\(hostPrefix)\(id) はすでに使用されています。", "\(hostPrefix)\(id) 已被佔用。")
            case .reserved:
                statusGood = false
                statusText = l("\(id) is reserved.", "\(id) 是系统保留词。", "\(id) は予約されています。", "\(id) 是系統保留詞。")
            case .invalid(let msg):
                statusGood = false
                statusText = msg
            case nil:
                break
            }
        }
    }

    private func submitSave(_ publish: PublishModel) {
        checkTask?.cancel()
        checking = false
        saving = true
        let id = input
        let repo = state.repo
        Task {
            let err = await publish.saveLink(id, for: repo)
            saving = false
            if let err {
                statusGood = false
                statusText = err
            } else {
                statusText = ""
            }
        }
    }

    private func submitRemove(_ publish: PublishModel) {
        checkTask?.cancel()
        checking = false
        saving = true
        let repo = state.repo
        Task {
            let err = await publish.removeLink(for: repo)
            saving = false
            if let err {
                statusGood = false
                statusText = err
            } else {
                input = ""
                statusText = ""
            }
        }
    }
}

/// One setting of a hosted gizlet: its icon and name, its value with a note under it, and an action.
private struct SettingRow<Action: View>: View {
    let symbol: String
    let title: String
    let value: String
    var note: String?
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 12) {
            IconTile(symbol: symbol, tint: .secondary, size: 34)
            Text(title).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.body.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            action()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}

private struct DeleteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    let state: HostedState
    @State private var typed = ""
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l("Delete \(state.name)?", "删除 \(state.name)？", "\(state.name) を削除しますか？", "刪除 \(state.name)？")).font(.title3.bold())
            Text(l("Its page, installs and updates stop, and \(state.repo) is never used again. Type \(state.slug) to confirm.",
                   "页面、安装和更新都会停止，\(state.repo) 以后不会再用。输入 \(state.slug) 确认。",
                   "ページ、インストール、アップデートは停止し、\(state.repo) は今後使われません。確認のため \(state.slug) と入力してください。",
                   "頁面、安裝和更新都會停止，\(state.repo) 以後不會再用。輸入 \(state.slug) 確認。"))
                .fixedSize(horizontal: false, vertical: true)
            TextField(state.slug, text: $typed).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l("Delete", "删除", "削除", "刪除"), role: .destructive) {
                    deleting = true
                    Task {
                        let done = await model.publishModel.delete(state.repo, confirm: typed)
                        deleting = false
                        if done { dismiss() }
                    }
                }
                .disabled(typed != state.slug || deleting)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: New gizlet

private struct NewGizletSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var choosing = false

    var body: some View {
        let publish = model.publishModel!
        let draft = publish.draft ?? PublishModel.Draft()
        let owner = (publish.accountInfo?.handle ?? "…").lowercased()
        VStack(alignment: .leading, spacing: 14) {
            Text(l("New Hosted Gizlet", "新建托管 gizlet", "新しいホスト型 gizlet", "新建託管 gizlet")).font(.title3.bold())
            if let folder = draft.folder {
                HStack {
                    Text(l("Project folder", "项目文件夹", "プロジェクトフォルダ", "專案資料夾")).foregroundStyle(.secondary)
                    Text(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(l("Change…", "更换…", "変更…", "更換…")) { choosing = true }.disabled(draft.creating)
                }
                if draft.reading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(l("Reading gizlet.toml…", "正在读取 gizlet.toml…", "gizlet.toml を読み込み中…", "正在讀取 gizlet.toml…")).foregroundStyle(.secondary)
                    }
                }
                if let inspect = draft.inspect {
                    let platforms = Set(inspect.packages.map(\.platform)).count
                    let typeBadge = l.gizletTypeBadge(kind: inspect.kind, category: inspect.category, platform: inspect.platform, subcategories: inspect.effectiveSubcategories)
                    HStack(spacing: 8) {
                        Text("gizlet.toml：") + Text(inspect.name).bold() + Text(" · \(inspect.appID) · version \(inspect.version ?? "0.1.0") · ")
                            + Text(l("\(platforms) platforms", "\(platforms) 个平台", "\(platforms) プラットフォーム", "\(platforms) 個平台"))
                        StatusPill(text: typeBadge, tone: inspect.kind == "runtime" ? .busy : .plain)
                    }
                    if !inspect.declaredPermissions.isEmpty {
                        Text(l("Permissions: ", "权限：", "権限：", "權限：")
                             + inspect.declaredPermissions.map { l.appPermission($0) }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let existing = draft.existing {
                        HStack {
                            Text(l("This folder is \(existing)'s project already.", "这个文件夹已经是 \(existing) 的项目。", "このフォルダはすでに \(existing) のプロジェクトです。", "這個資料夾已經是 \(existing) 的專案。"))
                            Button(l("Use It There", "用作它的项目文件夹", "そのプロジェクトとして使う", "用作它的專案資料夾")) { Task { await publish.useDraftFolderForExisting() } }
                        }
                        .font(.callout)
                    }
                    slugField(draft, owner: owner)
                }
            } else {
                Text(l("Choose the project folder; the console reads the id, name and version from its gizlet.toml.", "选择项目文件夹，发布台从里面的 gizlet.toml 读出 id、名称和版本。",
                       "プロジェクトフォルダを選ぶと、gizlet.toml から id、名前、バージョンを読み取ります。", "選擇專案資料夾，發佈台從裡面的 gizlet.toml 讀出 id、名稱和版本。"))
                    .fixedSize(horizontal: false, vertical: true)
                Button(l("Choose Project Folder…", "选择项目文件夹…", "プロジェクトフォルダを選択…", "選擇專案資料夾…")) { choosing = true }.buttonStyle(.borderedProminent)
            }
            if let problem = draft.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                if draft.needsOtherFolder {
                    Button(l("Choose Another Folder", "换文件夹", "別のフォルダを選択", "換資料夾")) { choosing = true }
                }
            }
            HStack {
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消")) { publish.draft = nil }.keyboardShortcut(.cancelAction)
                Button(l("Create", "建立", "作成", "建立")) { Task { await publish.createFromDraft() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.inspect == nil || !StoreRepo.isValidSlug(draft.slug) || draft.creating)
            }
        }
        .padding(20)
        .frame(width: 520)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { publish.readDraftFolder(folder) }
        }
    }

    @ViewBuilder private func slugField(_ draft: PublishModel.Draft, owner: String) -> some View {
        let publish = model.publishModel!
        let valid = StoreRepo.isValidSlug(draft.slug)
        VStack(alignment: .leading, spacing: 6) {
            Text(l("Address", "地址", "アドレス", "位址")).foregroundStyle(.secondary)
            HStack(spacing: 0) {
                Text("gizlet.io/\(owner)/").font(.body.monospaced()).foregroundStyle(.secondary)
                TextField("", text: Binding(get: { publish.draft?.slug ?? "" }, set: { publish.draft?.slug = $0.trimmingCharacters(in: .whitespaces) }))
                    .textFieldStyle(.roundedBorder).font(.body.monospaced())
                    .onSubmit { Task { await publish.createFromDraft() } }
            }
            Text(valid ? l("The address and id cannot change once it is created.", "地址和 id 建立后都不能改。", "アドレスと id は作成後に変更できません。", "位址和 id 建立後都不能改。")
                       : l("Use only letters, digits and . _ -, and do not leave it empty.", "只能用字母、数字和 . _ -，不能空着。", "使えるのは英数字と . _ - だけで、空にはできません。", "只能用字母、數字和 . _ -，不能空著。"))
                .font(.caption).foregroundStyle(valid ? Color.secondary : Color.red)
            let line = "hosted = \"gizlet.io/\(owner)/\(draft.slug.lowercased())\""
            Toggle(isOn: Binding(get: { publish.draft?.writeHosted ?? true }, set: { publish.draft?.writeHosted = $0 })) {
                Text(l("Write \(line) into gizlet.toml", "把 \(line) 写进 gizlet.toml", "\(line) を gizlet.toml に書き込む", "把 \(line) 寫進 gizlet.toml"))
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
        }
    }
}
