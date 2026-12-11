import GizletCore
import SwiftUI
import UniformTypeIdentifiers

/// The publish console of hosted gizlets, laid out as gizlet.io/publish is:
/// a header with the gizlet switcher, then Build, GitHub Repository and Settings.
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
                if publish.isSignedIn, let selected = publish.selected {
                    await publish.loadState(selected)
                    if case .failed = publish.scans[selected] { publish.scan(selected) }
                }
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
                PublishConsole()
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
            HeroSymbol(symbol: "paperplane.fill")
            Text(l("Sign in to gizlet.io to publish", "登录 gizlet.io 后才能发布", "公開するには gizlet.io にサインインしてください", "登入 gizlet.io 後才能發佈"))
                .font(.title2.bold()).multilineTextAlignment(.center)
            Text(l("The publish console uploads builds with your Gizlet account. You sign in in your browser; the Launcher never sees your password.",
                   "发布台用你的 Gizlet 账号上传 build。登录在浏览器里完成，启动器不会看到你的密码。",
                   "公開コンソールは Gizlet アカウントでビルドをアップロードします。サインインはブラウザで行うので、ランチャーがパスワードを見ることはありません。",
                   "發佈台用你的 Gizlet 帳號上傳 build。登入在瀏覽器裡完成，啟動器不會看到你的密碼。"))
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

private struct CodePanel: View {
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
            EmptyState(symbol: "shippingbox", title: l("No hosted gizlets yet", "还没有托管 gizlet", "ホスト型 gizlet はまだありません", "還沒有託管 gizlet"),
                       message: l("A hosted gizlet needs no GitHub repository: package it on this computer and upload it from here. You can bind a GitHub repository later.",
                                  "托管 gizlet 不需要 GitHub 仓库：在这台电脑上打包，从这里上传。以后也可以绑定一个 GitHub 仓库。",
                                  "ホスト型 gizlet に GitHub リポジトリは不要です。このコンピュータでパッケージを作り、ここからアップロードします。あとから GitHub リポジトリを連携することもできます。",
                                  "託管 gizlet 不需要 GitHub 儲存庫：在這台電腦上打包，從這裡上傳。以後也可以綁定一個 GitHub 儲存庫。")) {
                VStack(spacing: 10) {
                    Button(l("New Gizlet", "新建 gizlet", "新しい gizlet", "新建 gizlet")) { model.publishModel.newGizlet() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Text(l("Gizlets published with GitHub Actions keep publishing from GitHub and are not managed here.",
                           "用 GitHub Actions 发布的 gizlet 继续由 GitHub 发布，不在这里管理。",
                           "GitHub Actions で公開している gizlet は引き続き GitHub から公開され、ここでは管理しません。",
                           "用 GitHub Actions 發佈的 gizlet 繼續由 GitHub 發佈，不在這裡管理。"))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                }
            }
        }
        .padding(.horizontal, 36)
    }
}

// MARK: The console

private struct PublishConsole: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let publish = model.publishModel!
        @Bindable var bindable = publish
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                BannerView()
                if let gizlet = publish.current {
                    VStack(alignment: .leading, spacing: 16) {
                        ConsoleHeader(gizlet: gizlet, state: publish.states[gizlet.repo])
                        ConsoleTabs(selection: $bindable.tab, githubBound: publish.states[gizlet.repo]?.github != nil)
                    }
                    if let problem = publish.stateProblems[gizlet.repo], publish.states[gizlet.repo] == nil {
                        Card {
                            NoticeBox(text: problem, symbol: "wifi.exclamationmark")
                            Button(l("Try Again", "重试", "再試行", "重試")) { Task { await publish.loadState(gizlet.repo) } }
                        }
                    } else if let state = publish.states[gizlet.repo] {
                        switch publish.tab {
                        case .builds: BuildsTab(gizlet: gizlet, state: state)
                        case .github: GitHubTab(state: state)
                        case .settings: GizletSettingsTab(state: state)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 20)
            .padding(.bottom, 32)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Build, GitHub Repository and Settings, as tabs underlined in the accent color.
private struct ConsoleTabs: View {
    @Environment(\.l) private var l
    @Binding var selection: PublishModel.Tab
    let githubBound: Bool
    @Namespace private var underline

    var body: some View {
        HStack(spacing: 2) {
            tab(.builds, l("Build", "Build", "ビルド", "Build"), symbol: "shippingbox")
            tab(.github, l("GitHub Repository", "GitHub 仓库", "GitHub リポジトリ", "GitHub 儲存庫"), symbol: "chevron.left.forwardslash.chevron.right", dot: githubBound)
            tab(.settings, l("Settings", "设置", "設定", "設定"), symbol: "gearshape")
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1) }
    }

    private func tab(_ value: PublishModel.Tab, _ title: String, symbol: String, dot: Bool = false) -> some View {
        let selected = selection == value
        return Button {
            withAnimation(.snappy(duration: 0.22)) { selection = value }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Text(title)
                if dot { Circle().fill(.green).frame(width: 6, height: 6) }
            }
            .font(.body.weight(.medium))
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 10)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if selected {
                    Capsule().fill(Color.accentColor).frame(height: 2.5)
                        .matchedGeometryEffect(id: "underline", in: underline)
                }
            }
        }
        .buttonStyle(HoverButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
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

private struct ConsoleHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let gizlet: HostedGizlet
    let state: HostedState?

    var body: some View {
        let publish = model.publishModel!
        HStack(alignment: .center, spacing: 16) {
            AppIcon(remote: gizlet.iconURL, name: state?.name ?? gizlet.name, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Menu {
                    ForEach(publish.gizlets) { item in
                        Button {
                            Task { await publish.select(item.repo) }
                        } label: {
                            if item.repo == gizlet.repo { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                        }
                    }
                    Divider()
                    Button(l("+ New Gizlet", "＋ 新建 gizlet", "+ 新しい gizlet", "＋ 新建 gizlet")) { publish.newGizlet() }
                } label: {
                    Text(state?.name ?? gizlet.name).font(.title.bold())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(l("Switch gizlets or make a new one", "切换 gizlet，或者新建一个", "gizlet を切り替えるか、新しく作成します", "切換 gizlet，或者新建一個"))
                Text(gizlet.repo).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if let state { VisibilityLabel(state: state) }
            }
            Spacer(minLength: 16)
            if let state, state.builds.contains(where: \.isReady) {
                HStack(spacing: 8) {
                    if let page = state.shareURL {
                        Button { publish.open(page) } label: {
                            Label(l("Open Page", "打开页面", "ページを開く", "打開頁面"), systemImage: "arrow.up.right.square").labelStyle(.titleAndIcon)
                        }
                    }
                    if let link = publish.installLink(state) {
                        Button { publish.copy(link) } label: {
                            Label(l("Copy Short Link", "复制短链", "短縮リンクをコピー", "複製短鏈"), systemImage: "link").labelStyle(.titleAndIcon)
                        }
                    }
                }
                .controlSize(.large)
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
    default: "doc"
    }
}

/// The platforms a build has.
private struct PlatformChips: View {
    @Environment(\.l) private var l
    let platforms: [String]

    var body: some View {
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

private struct BuildsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let gizlet: HostedGizlet
    let state: HostedState
    @State private var versioning = false
    @State private var promoting: HostedBuild?

    var body: some View {
        let publish = model.publishModel!
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    StatTile(symbol: "tag.fill", title: l("Next stable", "下一正式版", "次の正式版", "下一正式版"), value: state.version) {
                        Button(l("New Version…", "新版本…", "新しいバージョン…", "新版本…")) { versioning = true }
                            .disabled(publish.stableBusy(state.repo) || publish.busy.contains(state.repo))
                    }
                    StatTile(symbol: "number", title: l("Next build", "下一个 build", "次のビルド", "下一個 build"), value: "#\(state.nextBuild)",
                             detail: "v\(state.version)-dev.\(state.nextBuild)") { EmptyView() }
                }
                UploadCard(state: state)
            }
            DevBuilds(state: state, promoting: $promoting)
            StableBuilds(state: state)
        }
        .sheet(isPresented: $versioning) { VersionSheet(state: state).environment(model).environment(\.l, l) }
        .alert(promoting.map { l("Publish Stable \($0.baseVersion)", "发布正式版 \($0.baseVersion)", "正式版 \($0.baseVersion) を公開", "發佈正式版 \($0.baseVersion)") } ?? "",
               isPresented: Binding(get: { promoting != nil }, set: { if !$0 { promoting = nil } }), presenting: promoting) { build in
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
            Button(l("Publish Stable \(build.baseVersion)", "发布正式版 \(build.baseVersion)", "正式版 \(build.baseVersion) を公開", "發佈正式版 \(build.baseVersion)")) {
                Task { await publish.publishStable(build, of: state.repo) }
            }
        } message: { build in
            Text(promoteMessage(build))
        }
    }

    private func promoteMessage(_ build: HostedBuild) -> String {
        let parts = build.baseVersion.split(separator: ".").compactMap { Int($0) }
        let next = parts.count == 3 ? "\(parts[0]).\(parts[1]).\(parts[2] + 1)" : build.baseVersion
        let n = build.build, tag = build.tag, version = build.baseVersion
        var text = l("Publish build #\(n) (\(tag)) as stable \(version), as it is:", "把 build #\(n)（\(tag)）原样发布为正式版 \(version)：",
                     "ビルド #\(n)（\(tag)）をそのまま正式版 \(version) として公開します：", "把 build #\(n)（\(tag)）原樣發佈為正式版 \(version)：")
        text += "\n\n• " + l("Handhelds, Macs and Windows PCs on the stable channel get this version.", "stable 通道的掌机、Mac、Windows 会收到这个版本。",
                             "stable チャンネルの携帯機、Mac、Windows にこのバージョンが届きます。", "stable 通道的掌機、Mac、Windows 會收到這個版本。")
        text += "\n• " + l("Only the version in its packages changes; every other byte is the same as build #\(n).", "包里只改版本号，其他字节和 build #\(n) 一样。",
                           "パッケージ内で変わるのはバージョンだけで、ほかはビルド #\(n) とまったく同じです。", "套件裡只改版本號，其他位元組和 build #\(n) 一樣。")
        text += "\n• " + l("Once it is live, the next stable becomes \(next).", "上线后下一正式版变成 \(next)。", "公開後、次の正式版は \(next) になります。", "上線後下一正式版變成 \(next)。")
        if let latest = state.latestDev, latest.build != build.build {
            text += "\n\n" + l("This is the spare build. The newest, build #\(latest.build), is not affected and stays a development build.",
                               "这是备用的 build。最新的 build #\(latest.build) 不受影响，继续留在开发版里。",
                               "これは予備のビルドです。最新のビルド #\(latest.build) は影響を受けず、開発版のままです。",
                               "這是備用的 build。最新的 build #\(latest.build) 不受影響，繼續留在開發版裡。")
        }
        return text
    }
}

/// A figure with its name, on a card: the next stable version, the next build.
private struct StatTile<Accessory: View>: View {
    let symbol: String
    let title: String
    let value: String
    var detail: String?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            IconTile(symbol: symbol, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(value).font(.system(.title2, design: .rounded).weight(.semibold)).monospacedDigit().textSelection(.enabled)
                    if let detail {
                        Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardSurface())
    }
}

/// Where the next build comes from: the project folder, the newest package of each platform, and the upload.
private struct UploadCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    @State private var choosing = false

    var body: some View {
        let publish = model.publishModel!
        let key = state.repo
        let upload = publish.upload?.repo == key ? publish.upload : nil
        Card(spacing: 14) {
            source(publish, uploading: upload != nil)
            if let upload, upload.phase != .checking {
                progress(upload)
            } else {
                scanned(publish)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { publish.setFolder(folder, for: key) }
        }
    }

    @ViewBuilder private func source(_ publish: PublishModel, uploading: Bool) -> some View {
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
                .disabled(uploading)
                Button { publish.scan(state.repo) } label: {
                    Label(l("Scan Again", "重新扫描", "再スキャン", "重新掃描"), systemImage: "arrow.clockwise").labelStyle(.titleAndIcon)
                }
                .disabled(uploading || publish.scans[state.repo] == .scanning)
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
                Text(l("Choose the folder with its gizlet.toml; its newest packages are uploaded as build #\(state.nextBuild).",
                       "选择放着 gizlet.toml 的文件夹，里面最新的包会作为 build #\(state.nextBuild) 上传。",
                       "gizlet.toml のあるフォルダを選ぶと、その中の最新のパッケージがビルド #\(state.nextBuild) としてアップロードされます。",
                       "選擇放著 gizlet.toml 的資料夾，裡面最新的套件會作為 build #\(state.nextBuild) 上傳。"))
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
            platformRows(scan)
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
            if let saved = publish.savedUpload(state.repo), publish.upload?.repo != state.repo {
                NoticeBox(text: l("The upload of build #\(saved.build) goes on after the one in progress.", "build #\(saved.build) 的上传会在当前的上传完成后继续。",
                               "ビルド #\(saved.build) のアップロードは、進行中のアップロードが終わると再開します。", "build #\(saved.build) 的上傳會在目前的上傳完成後繼續。"),
                       symbol: "clock", tint: .secondary)
            }
            HStack(spacing: 12) {
                Text(summary(publish, scan)).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button {
                    publish.startUpload(state.repo)
                } label: {
                    Label(l("Upload as Build #\(state.nextBuild) (v\(state.version)-dev.\(state.nextBuild))", "上传为 build #\(state.nextBuild)（v\(state.version)-dev.\(state.nextBuild)）",
                            "ビルド #\(state.nextBuild) としてアップロード（v\(state.version)-dev.\(state.nextBuild)）", "上傳為 build #\(state.nextBuild)（v\(state.version)-dev.\(state.nextBuild)）"),
                          systemImage: "arrow.up.circle.fill").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!scan.isComplete || publish.upload != nil)
            }
            .padding(.top, 2)
        }
    }

    private func summary(_ publish: PublishModel, _ scan: ProjectScan) -> String {
        let packages = scan.packages.count, files = scan.files.count
        if publish.storeFilesUnchanged(state.repo, scan) {
            let size = l.bytes(scan.packages.reduce(0) { $0 + $1.size })
            return l("\(packages) packages; the store files have not changed and are not sent; \(size) in all", "\(packages) 个包；商店文件没变，不用传，共 \(size)",
                     "パッケージ \(packages) 個。ストア用ファイルは変更がないので送信しません。合計 \(size)", "\(packages) 個套件；商店檔案沒變，不用傳，共 \(size)")
        }
        let size = l.bytes(scan.totalBytes)
        return l("\(packages) packages and \(files) store files, \(size) in all", "\(packages) 个包和 \(files) 个商店文件，共 \(size)",
                 "パッケージ \(packages) 個とストア用ファイル \(files) 個、合計 \(size)", "\(packages) 個套件和 \(files) 個商店檔案，共 \(size)")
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

    @ViewBuilder private func progress(_ upload: PublishModel.Upload) -> some View {
        let publish = model.publishModel!
        let fractions = upload.fractions
        let platforms = orderedPlatforms(Array(fractions.keys).filter { $0 != "files" }) + (fractions["files"] != nil ? ["files"] : [])
        Divider()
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
        } else if let build = upload.build {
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

    private func abbreviated(_ folder: URL) -> String {
        folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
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
        HStack(alignment: .center, spacing: 14) {
            Group {
                if busy {
                    ProgressView().controlSize(.small).frame(width: 36, height: 36)
                        .background(Tone.busy.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    IconTile(symbol: symbol, tint: tone.color, size: 36)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(tag).font(.system(.body, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                    StatusPill(text: status, tone: tone)
                }
                Text(meta).font(.caption).foregroundStyle(.secondary)
                if !platforms.isEmpty { PlatformChips(platforms: orderedPlatforms(platforms)).padding(.top, 1) }
                if let failure {
                    NoticeBox(text: failure, symbol: "xmark.octagon.fill", tint: .red).padding(.top, 3)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) { actions() }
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

private struct DevBuilds: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState
    @Binding var promoting: HostedBuild?

    var body: some View {
        let publish = model.publishModel!
        let key = state.repo
        let builds = state.devBuilds.filter { !($0.isFailed && publish.isDismissed($0, of: key)) }
        let stableBusy = publish.stableBusy(key)
        VStack(alignment: .leading, spacing: 10) {
            GroupHeader(title: l("Development builds", "开发版", "開発版", "開發版"), count: builds.count,
                        note: l("The newest 2 are kept: the newest for the dev channel, the one before as a spare", "保留最新 2 个：最新的给 dev 通道，上一个备用",
                                "最新の 2 つを保持：最新は dev チャンネル用、ひとつ前は予備", "保留最新 2 個：最新的給 dev 通道，上一個備用"))
            Card(padding: 0, spacing: 0) {
                if builds.isEmpty {
                    EmptyRow(symbol: "hammer", text: l("Builds show here once the first is uploaded.", "上传第一个 build 后显示在这里。", "最初のビルドをアップロードするとここに表示されます。", "上傳第一個 build 後顯示在這裡。"))
                }
                ForEach(Array(builds.enumerated()), id: \.element.id) { index, build in
                    if index > 0 { Divider().padding(.leading, 66) }
                    row(build, publish: publish, key: key, stableBusy: stableBusy)
                }
            }
        }
    }

    @ViewBuilder private func row(_ build: HostedBuild, publish: PublishModel, key: String, stableBusy: Bool) -> some View {
        BuildRow(symbol: build.symbol, tone: build.tone, tag: build.tag, status: l.role(build), platforms: build.platforms, meta: meta(build),
                 busy: build.isPending, failure: build.isFailed ? l.buildFailure(build) : nil) {
            if build.isFailed {
                Button(l("OK", "知道了", "OK", "知道了")) { publish.dismiss(build, of: key) }
            }
            if build.isReady && build.promotable && build.baseVersion == state.version && !stableBusy {
                Button { promoting = build } label: {
                    Label(l("Publish Stable \(build.baseVersion)", "发布正式版 \(build.baseVersion)", "正式版 \(build.baseVersion) を公開", "發佈正式版 \(build.baseVersion)"),
                          systemImage: "checkmark.seal.fill").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent).tint(.green)
                .disabled(publish.busy.contains(key))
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
            // Every ready build goes to a handheld as itself, the spare too; it is updated from the dev channel after.
            if build.isReady {
                InstallOnHandheldMenu(repo: key, channel: .dev, tag: build.tag, hasPackage: build.platforms.contains("gizlet-os"))
            }
        }
    }

    private func meta(_ build: HostedBuild) -> String {
        var parts = ["#\(build.build)", l.source(build.source)]
        if let commit = build.source?.commit { parts.append(String(commit.prefix(7))) }
        if let date = build.createdAt.flatMap(parseServerDate) {
            parts.append(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(l.locale)))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct StableBuilds: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let state: HostedState

    var body: some View {
        let publish = model.publishModel!
        let key = state.repo
        let builds = state.stableBuilds.filter { !($0.isFailed && publish.isDismissed($0, of: key)) }
        VStack(alignment: .leading, spacing: 10) {
            GroupHeader(title: l("Stable releases", "正式版", "正式版", "正式版"), count: builds.count, note: l("The newest 2 are kept", "保留最新 2 个", "最新の 2 つを保持", "保留最新 2 個"))
            Card(padding: 0, spacing: 0) {
                if builds.isEmpty {
                    EmptyRow(symbol: "checkmark.seal", text: l("No stable release yet. Choose Publish Stable on a development build.", "还没有正式版。在开发版那一行点「发布正式版」。",
                                                               "正式版はまだありません。開発版の行で「正式版を公開」を選んでください。", "還沒有正式版。在開發版那一行點「發佈正式版」。"))
                }
                ForEach(Array(builds.enumerated()), id: \.element.id) { index, build in
                    let failure = build.isFailed
                        ? l("Stable \(build.version) did not pass the checks; the next stable is still \(state.version). You can publish another development build.",
                            "正式版 \(build.version) 没通过检查，下一正式版还是 \(state.version)。可以换一个开发版再发。",
                            "正式版 \(build.version) はチェックに通りませんでした。次の正式版は \(state.version) のままです。別の開発版を公開できます。",
                            "正式版 \(build.version) 沒通過檢查，下一正式版還是 \(state.version)。可以換一個開發版再發。") + (build.error.map { " (\($0))" } ?? "")
                        : nil
                    if index > 0 { Divider().padding(.leading, 66) }
                    BuildRow(symbol: build.symbol, tone: build.tone, tag: build.tag, status: l.role(build), platforms: build.platforms,
                             meta: l("Published from build #\(build.build)", "由 build #\(build.build) 发布", "ビルド #\(build.build) から公開", "由 build #\(build.build) 發佈"),
                             busy: build.isPending, failure: failure) {
                        if build.isFailed {
                            Button(l("OK", "知道了", "OK", "知道了")) { publish.dismiss(build, of: key) }
                        }
                        // The previous stable release too, as itself; it is updated from the stable channel after.
                        if build.isReady {
                            InstallOnHandheldMenu(repo: key, channel: .stable, tag: build.tag, hasPackage: build.platforms.contains("gizlet-os"))
                        }
                    }
                }
            }
        }
    }
}

/// A list's title with how many it holds, and a note on what is kept.
private struct GroupHeader: View {
    let title: String
    var count: Int?
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.title3.weight(.semibold))
                if let count, count > 0 {
                    Text("\(count)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.leading, 2)
    }
}

/// The next stable version: minor, major or one typed, only higher.
private struct VersionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    let state: HostedState
    @State private var choice = "minor"
    @State private var custom = ""
    @State private var saving = false

    private var current: [Int] { state.version.split(separator: ".").compactMap { Int($0) } + [0, 0, 0] }

    private var target: [Int]? {
        let (x, y) = (current[0], current[1])
        switch choice {
        case "major": return [x + 1, 0, 0]
        case "custom":
            let parts = custom.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isASCIIDigit) }) else { return nil }
            return parts.compactMap { Int($0) }
        default: return [x, y + 1, 0]
        }
    }

    private var higher: Bool { target.map { $0.lexicographicallyPrecedes(Array(current.prefix(3))) == false && $0 != Array(current.prefix(3)) } ?? false }

    var body: some View {
        let (x, y) = (current[0], current[1])
        let text = target.map { $0.map(String.init).joined(separator: ".") }
        VStack(alignment: .leading, spacing: 14) {
            Text(l("New Version", "新版本", "新しいバージョン", "新版本")).font(.title3.bold())
            Text(l("The next stable is \(state.version); it goes up one patch after each stable release. To move to a new minor or major version, change it here.",
                   "现在的下一正式版是 \(state.version)，每次发布正式版后会自动 +1 patch。要跳到新的 minor 或 major，在这里改。",
                   "次の正式版は \(state.version) です。正式版を公開するたびにパッチが 1 つ上がります。新しいマイナーやメジャーに進むときはここで変更します。",
                   "現在的下一正式版是 \(state.version)，每次發佈正式版後會自動 +1 patch。要跳到新的 minor 或 major，在這裡改。"))
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .bottom, spacing: 8) {
                Picker("", selection: $choice) {
                    Text("\(x).\(y + 1).0  " + l("New features (minor)", "新功能（minor）", "新機能（マイナー）", "新功能（minor）")).tag("minor")
                    Text("\(x + 1).0.0  " + l("Major version (major)", "大版本（major）", "メジャーバージョン（メジャー）", "大版本（major）")).tag("major")
                    Text(l("Custom", "自己填", "指定する", "自己填")).tag("custom")
                }
                .pickerStyle(.radioGroup).labelsHidden()
                // Typing a version picks Custom.
                TextField("\(x).\(y + 2).0", text: $custom)
                    .textFieldStyle(.roundedBorder).frame(width: 110)
                    .accessibilityLabel(l("Custom version", "自己填的版本号", "指定するバージョン", "自己填的版本號"))
                    .onChange(of: custom) { if !custom.isEmpty { choice = "custom" } }
            }
            Text(target == nil ? l("Enter X.Y.Z, such as 0.4.0.", "填 X.Y.Z，比如 0.4.0。", "X.Y.Z の形で入力してください（例：0.4.0）。", "填 X.Y.Z，比如 0.4.0。")
                 : higher ? l("The next build is v\(text ?? "")-dev.\(state.nextBuild). Existing builds stay as they are.", "下一个 build 是 v\(text ?? "")-dev.\(state.nextBuild)。已有的 build 不变。",
                              "次のビルドは v\(text ?? "")-dev.\(state.nextBuild) です。既存のビルドは変わりません。", "下一個 build 是 v\(text ?? "")-dev.\(state.nextBuild)。已有的 build 不變。")
                 : l("It must be higher than \(state.version).", "要比现在的 \(state.version) 高。", "\(state.version) より大きくしてください。", "要比現在的 \(state.version) 高。"))
                .font(.callout).foregroundStyle(higher ? Color.secondary : Color.red)
            HStack {
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(higher ? l("Change to \(text ?? "")", "改为 \(text ?? "")", "\(text ?? "") に変更", "改為 \(text ?? "")") : l("Change Version", "改版本", "バージョンを変更", "改版本")) {
                    guard let text else { return }
                    saving = true
                    Task {
                        let done = await model.publishModel.setVersion(text, of: state.repo)
                        saving = false
                        if done { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!higher || saving)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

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
                if let last = state.builds.first(where: { $0.source?.kind == "github-actions" && !$0.isStable }) {
                    Text(l("Latest: build #\(last.build), from GitHub Actions.", "最近一次：build #\(last.build)，来自 GitHub Actions。", "最新：GitHub Actions からのビルド #\(last.build)。", "最近一次：build #\(last.build)，來自 GitHub Actions。"))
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
                let link = state.shortLink != nil ? publish.installLink(state) : nil
                SettingRow(symbol: "link", title: l("Short link", "短链", "短縮リンク", "短鏈"), value: publish.shortLinkText(state) ?? "—",
                           note: link == nil ? l("Assigned when the first build is ready", "第一个 build 就绪后分配", "最初のビルドの準備ができると割り当てられます", "第一個 build 就緒後分配") : nil) {
                    if let link {
                        Button { publish.copy(link) } label: { Label(l("Copy", "复制", "コピー", "複製"), systemImage: "doc.on.doc").labelStyle(.titleAndIcon) }
                    }
                }
                Divider().padding(.leading, 62)
                SettingRow(symbol: "folder", title: l("Project folder", "项目文件夹", "プロジェクトフォルダ", "專案資料夾"),
                           value: publish.folder(for: state.repo).map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? "—") {
                    Button(publish.folder(for: state.repo) == nil ? l("Choose…", "选择…", "選択…", "選擇…") : l("Change…", "更换…", "変更…", "更換…")) { choosing = true }
                        .disabled(publish.upload?.repo == state.repo)
                }
            }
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
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { publish.setFolder(folder, for: state.repo) }
        }
        .sheet(isPresented: $deleting) { DeleteSheet(state: state).environment(model).environment(\.l, l) }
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
                    Text("gizlet.toml：") + Text(inspect.name).bold() + Text(" · \(inspect.appID) · version \(inspect.version ?? "0.1.0") · ")
                        + Text(l("\(platforms) platforms", "\(platforms) 个平台", "\(platforms) プラットフォーム", "\(platforms) 個平台"))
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
