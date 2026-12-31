import AppKit
import GizletCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: Words

extension Localizer {
    /// A failure of the Handhelds page, in the interface's language.
    func handheldError(_ error: Error) -> String {
        switch error {
        case HandheldError.unreachable:
            return self("The handheld can't be reached on this network.", "在这个网络上连不上这台掌机。", "このネットワークでは携帯機に接続できません。", "在這個網路上連不上這台掌機。")
        case HandheldError.mismatch:
            return self("Can't Confirm This Is Your Handheld", "无法确认这是你的掌机", "あなたの携帯機であることを確認できません", "無法確認這是你的掌機")
        case HandheldError.refused(let status, _, let message) where status == 401:
            return self("The handheld turned the connection down: \(message)", "掌机拒绝了连接：\(message)", "携帯機が接続を拒否しました：\(message)", "掌機拒絕了連線：\(message)")
        case HandheldError.refused(_, _, let message):
            return self("The handheld: \(message)", "掌机：\(message)", "携帯機：\(message)", "掌機：\(message)")
        case HandheldError.badAnswer:
            return self("The handheld sent an answer this version can't read; update Gizlet.", "掌机的回答这个版本读不懂，请更新 Gizlet。",
                        "携帯機の応答をこのバージョンでは読めません。Gizlet を更新してください。", "掌機的回答這個版本讀不懂，請更新 Gizlet。")
        case HandheldError.fileChanged:
            return self("The file changed while it was being sent; try again.", "文件在发送时被改动了，请重试。", "送信中にファイルが変更されました。もう一度お試しください。", "檔案在傳送時被改動了，請重試。")
        case let error as PublishAPIError where error.status == 404:
            return self("gizlet.io no longer lists Wi-Fi Access for this handheld. Turn it on in the handheld's Settings → Remote Connection.",
                        "gizlet.io 上这台掌机的 Wi-Fi 访问已不可用。请在掌机的 设置 → 远程连接 里打开 Wi-Fi 访问。",
                        "gizlet.io ではこの携帯機の Wi-Fi アクセスが使えなくなっています。携帯機の 設定 → リモート接続 でオンにしてください。",
                        "gizlet.io 上這台掌機的 Wi-Fi 存取已不可用。請在掌機的 設定 → 遠端連線 裡打開 Wi-Fi 存取。")
        case is PublishAPIError:
            return publishError(error)
        case HandheldCacheError.noHandheldPackage:
            return self("There is no handheld package for it.", "它没有掌机版的包。", "携帯機用のパッケージがありません。", "它沒有掌機版的套件。")
        default:
            return describe(error)
        }
    }

    /// "3 hours ago", in the interface's language.
    func ago(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// What the Handhelds list says about a handheld.
    func handheldStatus(_ status: HandheldStatus, lastActive: Date?, searching: Bool) -> String {
        switch status {
        case .onNetwork(let address):
            return self("On This Network · \(address)", "在这个网络上 · \(address)", "このネットワーク上 · \(address)", "在這個網路上 · \(address)")
        case .notOnNetwork:
            if searching { return self("Looking on this network…", "正在这个网络上查找…", "このネットワークで探しています…", "正在這個網路上查找…") }
            guard let lastActive else { return self("Not on This Network", "不在这个网络上", "このネットワーク上にありません", "不在這個網路上") }
            let when = ago(lastActive)
            return self("Not on This Network · online \(when)", "不在这个网络上 · \(when)在线", "このネットワーク上にありません · \(when)にオンライン", "不在這個網路上 · \(when)在線")
        case .accessOff:
            return self("Wi-Fi Access Is Off", "Wi-Fi 访问已关闭", "Wi-Fi アクセスはオフです", "Wi-Fi 存取已關閉")
        case .needsUpdate:
            return self("Update Gizlet OS", "需要更新质子 OS", "Gizlet OS のアップデートが必要です", "需要更新質子 OS")
        case .unconfirmed:
            return self("Can't Confirm This Is Your Handheld", "无法确认这是你的掌机", "あなたの携帯機であることを確認できません", "無法確認這是你的掌機")
        }
    }

    /// The line under a handheld that cannot be opened, saying what to do.
    func handheldHint(_ status: HandheldStatus) -> String? {
        switch status {
        case .accessOff:
            return self("Turn on Wi-Fi Access in the handheld's Settings → Remote Connection.", "在掌机的 设置 → 远程连接 里打开 Wi-Fi 访问",
                        "携帯機の 設定 → リモート接続 で Wi-Fi アクセスをオンにしてください。", "在掌機的 設定 → 遠端連線 裡打開 Wi-Fi 存取")
        case .needsUpdate:
            return self("Update to a Gizlet OS with Wi-Fi Access to connect; you can update it offline on the TF Card page first.",
                        "更新到支持 Wi-Fi 访问的质子 OS 后才能连接；可以先在「TF 卡」页离线更新",
                        "Wi-Fi アクセスに対応した Gizlet OS に更新すると接続できます。先に「TF カード」ページでオフライン更新できます。",
                        "更新到支援 Wi-Fi 存取的質子 OS 後才能連線；可以先在「TF 卡」頁離線更新")
        case .unconfirmed:
            return self("Something on this network answers for it with another certificate.", "这个网络里有设备冒用它的名字，出示的证书不对。",
                        "このネットワーク上の別の機器が、異なる証明書でこの携帯機を名乗っています。", "這個網路裡有設備冒用它的名字，出示的憑證不對。")
        default:
            return nil
        }
    }

    var handheldsTitle: String { self("Handhelds", "掌机", "携帯機", "掌機") }
    var allHandhelds: String { self("All Handhelds", "所有掌机", "すべての携帯機", "所有掌機") }
    var findHandhelds: String { self("Find Handhelds", "查找掌机", "携帯機を探す", "查找掌機") }
    var installOnHandheld: String { self("Install on Handheld", "装到掌机", "携帯機にインストール", "裝到掌機") }
    var removeHandheldFromAccount: String {
        self("Remove from Account", "从账号移除这台掌机", "アカウントからこの携帯機を削除", "從帳號移除這台掌機")
    }
    func removeHandheldTitle(_ name: String) -> String {
        self("Remove “\(name)” from your account?", "从账号移除「\(name)」？", "「\(name)」をアカウントから削除しますか？", "從帳號移除「\(name)」？")
    }
    var removeHandheldBody: String {
        self("This signs the handheld out of gizlet.io immediately and removes it from your list. To use it again, sign in on the handheld again.",
             "这会立即退出这台掌机的登录，并将它从你的列表中移除。如果以后还要使用，请在掌机上重新登录。",
             "この携帯機はすぐに gizlet.io からログアウトされ、一覧から削除されます。再び使うには、携帯機でサインインし直してください。",
             "這會立即登出這台掌機，並將它從你的清單中移除。如果以後還要使用，請在掌機上重新登入。")
    }
    func handheldRemoved(_ name: String) -> String {
        self("Removed “\(name)” from your account.", "已从账号移除「\(name)」。", "「\(name)」をアカウントから削除しました。", "已從帳號移除「\(name)」。")
    }
    var shareMacInternet: String {
        self("Share This Mac's Internet", "共享本机网络给掌机", "この Mac のインターネットを共有", "共享本機網路給掌機")
    }
    var connectedViaUSB: String {
        self("Connected via USB", "已通过 USB 连接", "USB で接続済み", "已透過 USB 連線")
    }
    var usbSharingOn: String {
        self("Connected via USB · Sharing Internet", "已通过 USB 连接 · 正在共享网络", "USB で接続済み · インターネット共有中", "已透過 USB 連線 · 正在共享網路")
    }
    var usbSharingOff: String {
        self("Connected via USB · Internet Sharing Off", "已通过 USB 连接 · 未共享网络", "USB で接続済み · インターネット共有オフ", "已透過 USB 連線 · 未共享網路")
    }
    var usbGamepadChip: String {
        self("Gamepad", "手柄", "ゲームパッド", "手把")
    }
    var useAsGamepad: String {
        self("Use as PC Gamepad", "作为电脑手柄", "ゲームパッドとして使う", "作為電腦手把")
    }
    func usbStatus(sharing: Bool, gamepadActive: Bool) -> String {
        if gamepadActive {
            return sharing
                ? self("Connected via USB · Sharing Internet · Gamepad Active",
                       "已通过 USB 连接 · 正在共享网络 · 手柄已启用",
                       "USB で接続済み · インターネット共有中 · ゲームパッド有効",
                       "已透過 USB 連線 · 正在共享網路 · 手把已啟用")
                : self("Connected via USB · Gamepad Active",
                       "已通过 USB 连接 · 手柄已启用",
                       "USB で接続済み · ゲームパッド有効",
                       "已透過 USB 連線 · 手把已啟用")
        }
        return sharing ? usbSharingOn : usbSharingOff
    }

    /// A handheld's battery, as its page's header chip says it.
    func battery(_ battery: HandheldInfo.Battery) -> String {
        let n = battery.percent
        return battery.charging
            ? self("Battery \(n)% · Charging", "电量 \(n)% · 充电中", "バッテリー \(n)% · 充電中", "電量 \(n)% · 充電中")
            : self("Battery \(n)%", "电量 \(n)%", "バッテリー \(n)%", "電量 \(n)%")
    }

    func updateTo(_ version: String) -> String {
        self("Update to \(version)", "更新到 \(version)", "\(version) にアップデート", "更新到 \(version)")
    }

    /// Header chip text for a handheld storage volume, distinguishing system (`/var/lib/gizlet`),
    /// TF1 user data (`/media/tf1`), and TF2 (`/media/tf2`) when a separate TF1 volume is present.
    public func handheldStorageChip(_ storage: HandheldInfo.Storage, hasSeparateTF1: Bool) -> String {
        if storage.isTF2 {
            return self("TF2 \(bytes(storage.free)) free", "TF2 剩余 \(bytes(storage.free))", "TF2 空き \(bytes(storage.free))", "TF2 剩餘 \(bytes(storage.free))")
        }
        if storage.isTF1UserData {
            return self("TF1 \(bytes(storage.free)) free", "TF1 剩余 \(bytes(storage.free))", "TF1 空き \(bytes(storage.free))", "TF1 剩餘 \(bytes(storage.free))")
        }
        if hasSeparateTF1 && storage.isSystemData {
            return self("System \(bytes(storage.free)) free", "系统剩余 \(bytes(storage.free))", "システム空き \(bytes(storage.free))", "系統剩餘 \(bytes(storage.free))")
        }
        return self("\(bytes(storage.free)) free", "剩余 \(bytes(storage.free))", "空き \(bytes(storage.free))", "剩餘 \(bytes(storage.free))")
    }

    /// System tab row label for a handheld storage volume.
    public func handheldStorageRowLabel(_ storage: HandheldInfo.Storage, hasSeparateTF1: Bool) -> String {
        if storage.isTF2 {
            return self("TF2 card", "TF2 卡", "TF2 カード", "TF2 卡")
        }
        if storage.isTF1UserData {
            return self("TF1 user storage", "TF1 用户存储", "TF1 ユーザーストレージ", "TF1 使用者儲存空間")
        }
        if hasSeparateTF1 && storage.isSystemData {
            return self("System storage", "系统存储", "システムストレージ", "系統儲存空間")
        }
        return self("Storage", "存储空间", "ストレージ", "儲存空間")
    }

    /// Files tab "Places" menu label for a handheld place.
    public func handheldPlaceName(_ place: HandheldInfo.Place) -> String {
        switch place.id {
        case "home": self("Home", "主目录", "ホーム", "主目錄")
        case "tf1": self("TF1 Storage (GIZLETDATA)", "TF1 用户盘（GIZLETDATA）", "TF1 ストレージ（GIZLETDATA）", "TF1 使用者磁碟（GIZLETDATA）")
        case "tf2": self("TF2 Card", "TF2 卡", "TF2 カード", "TF2 卡")
        case "profile": self("Profile", "Profile", "プロフィール", "Profile")
        case "device": self("Device", "设备", "デバイス", "裝置")
        case "root": self("Whole System (/)", "整个系统（/）", "システム全体（/）", "整個系統（/）")
        default: place.path
        }
    }

    var handheldLogSourceAll: String {
        self("All (this boot)", "全部（本次开机）", "すべて（今回の起動）", "全部（本次開機）")
    }
    var handheldLogSourceSession: String {
        self("Launcher and apps (console)", "Launcher 和应用（控制台）", "Launcher とアプリ（コンソール）", "Launcher 與應用（主控台）")
    }
    var handheldLogSourcePower: String {
        self("Power & sleep", "电源与休眠", "電源とスリープ", "電源與休眠")
    }
    var handheldLogSourceRemote: String {
        self("Remote Connection", "远程连接", "リモート接続", "遠端連線")
    }
    var handheldLogSourceAi: String {
        self("AI gateway", "AI 网关", "AI ゲートウェイ", "AI 閘道")
    }
    func handheldLogSourceService(_ name: String) -> String {
        self("Service · \(name)", "服务 · \(name)", "サービス · \(name)", "服務 · \(name)")
    }
}

extension HandheldStatus {
    var color: Color {
        switch self {
        case .onNetwork: .green
        case .notOnNetwork: Color(nsColor: .tertiaryLabelColor)
        case .accessOff, .needsUpdate: .orange
        case .unconfirmed: .red
        }
    }
}

/// The colored dot of a handheld's status.
struct StatusDot: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .overlay(Circle().strokeBorder(color.opacity(0.25), lineWidth: color == .green ? 3 : 0).padding(-3))
            .accessibilityHidden(true)
    }
}

/// A handheld's picture: a symbol on a soft square.
private struct HandheldGlyph: View {
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: "gamecontroller")
            .font(.system(size: size * 0.42, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: The page

/// The Handhelds page: signing in, the account's handhelds and each one's page.
struct HandheldsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let remote = model.remoteModel!
        let publish = model.publishModel!
        content(remote, publish)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(remote.selected.flatMap(remote.device)?.displayName ?? l.handheldsTitle)
            .toolbar {
                if case .signedIn(let account) = publish.account {
                    ToolbarItem {
                        Button { remote.refresh() } label: { Label(l("Find Again", "重新查找", "もう一度探す", "重新查找"), systemImage: "arrow.clockwise") }
                            .help(l("Find Again", "重新查找", "もう一度探す", "重新查找"))
                    }
                    ToolbarItem { AccountMenu(account: account) }
                }
            }
            .task {
                publish.start()
                remote.pageAppeared()
            }
    }

    @ViewBuilder private func content(_ remote: RemoteModel, _ publish: PublishModel) -> some View {
        switch publish.account {
        case .unknown:
            ProgressView()
        case .signedOut:
            if remote.unmatchedUsbHandhelds.isEmpty {
                HandheldsSignIn()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        UsbHandheldsSection()
                        HandheldsSignIn()
                    }
                    .padding(28)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        case .authorizing(let code):
            HandheldsCode(code: code)
        case .signedIn:
            if let id = remote.selected, let device = remote.device(id) {
                HandheldPage(device: device)
            } else if !remote.loaded {
                if let problem = remote.listProblem {
                    EmptyState(symbol: "wifi.exclamationmark", title: l("Can't load your handhelds", "读不到你的掌机", "携帯機を読み込めません", "讀不到你的掌機"), message: problem) {
                        Button(l("Try Again", "重试", "再試行", "重試")) { remote.refresh() }
                    }
                } else {
                    ProgressView()
                }
            } else if remote.devices.isEmpty {
                if remote.unmatchedUsbHandhelds.isEmpty && remote.listNote == nil {
                    NoHandhelds()
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if let note = remote.listNote { NoteBar(note: note) { remote.listNote = nil } }
                            if !remote.unmatchedUsbHandhelds.isEmpty { UsbHandheldsSection() }
                            NoHandhelds()
                        }
                        .padding(28)
                        .frame(maxWidth: 900, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
            } else {
                HandheldList()
            }
        }
    }
}

private struct HandheldsSignIn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let publish = model.publishModel!
        CenteredPanel {
            HandheldGlyph(size: 74)
            Text(l("Sign in to Gizlet to find your handhelds", "登录 Gizlet，查找你的掌机", "Gizlet にサインインして携帯機を探す", "登入 Gizlet，查找你的掌機"))
                .font(.title2.bold()).multilineTextAlignment(.center)
            Text(l("Once you sign in, your account's handhelds are listed here and found on this network.",
                   "登录后，这里会列出你账号下的掌机，并在这个网络上找到它们。",
                   "サインインすると、アカウントの携帯機がここに表示され、このネットワーク上で見つかります。",
                   "登入後，這裡會列出你帳號下的掌機，並在這個網路上找到它們。"))
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let problem = publish.signInProblem { NoticeBox(text: problem) }
            Button { publish.signIn() } label: { Text(l("Sign In…", "登录…", "サインイン…", "登入…")) }
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
        }
    }
}

private struct HandheldsCode: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let code: DeviceCode

    var body: some View {
        let publish = model.publishModel!
        CenteredPanel {
            HeroSymbol(symbol: "key.fill")
            Text(l("Confirm this code in your browser", "在浏览器里确认这个代码", "ブラウザでこのコードを確認してください", "在瀏覽器裡確認這個代碼"))
                .font(.title2.bold()).multilineTextAlignment(.center)
            Text(code.userCode)
                .font(.system(size: 30, weight: .bold, design: .monospaced)).tracking(4).textSelection(.enabled)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l("Waiting for confirmation…", "等待确认…", "確認を待っています…", "等待確認…")).foregroundStyle(.secondary)
            }
            HStack {
                Button(l("Open Browser Again", "重新打开浏览器", "ブラウザをもう一度開く", "重新打開瀏覽器")) { publish.reopenBrowser() }
                Button(l("Cancel", "取消", "キャンセル", "取消")) { publish.cancelSignIn() }
            }
        }
    }
}

private struct NoHandhelds: View {
    @Environment(\.l) private var l

    var body: some View {
        VStack(spacing: 12) {
            HandheldGlyph(size: 74)
            Text(l("Your account doesn't have any handhelds yet", "你的账号下还没有掌机", "アカウントにはまだ携帯機がありません", "你的帳號下還沒有掌機")).font(.title3.bold())
            Text(l("A handheld shows up here once it signs in to the same Gizlet account.", "掌机登录同一个 Gizlet 账号后会自动出现在这里。",
                   "携帯機が同じ Gizlet アカウントにサインインすると、ここに表示されます。", "掌機登入同一個 Gizlet 帳號後會自動出現在這裡。"))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 8) {
                step(1, l("On the handheld, open Settings → Remote Connection", "在掌机上打开 设置 → 远程连接", "携帯機で 設定 → リモート接続 を開きます", "在掌機上打開 設定 → 遠端連線"))
                step(2, l("Choose Sign In to gizlet.io, open gizlet.io/device on a phone or this Mac, and enter the code the handheld shows",
                          "选「登录 gizlet.io」，用手机或这台 Mac 打开 gizlet.io/device，输入掌机上的登录码",
                          "「gizlet.io にサインイン」を選び、スマートフォンかこの Mac で gizlet.io/device を開いて、携帯機に表示されたコードを入力します",
                          "選「登入 gizlet.io」，用手機或這台 Mac 打開 gizlet.io/device，輸入掌機上的登入碼"))
                step(3, l("Come back here: the handheld will be in the list", "回到这里，掌机会出现在列表里", "ここに戻ると、携帯機が一覧に表示されます", "回到這裡，掌機會出現在列表裡"))
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n).").monospacedDigit().foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: The list

private struct HandheldList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var askingAddress = false

    var body: some View {
        let remote = model.remoteModel!
        let account = model.publishModel.accountInfo?.displayName ?? ""
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(l.handheldsTitle).font(.largeTitle.bold())
                    Spacer()
                    Button(l("Enter Address…", "手动输入地址…", "アドレスを入力…", "手動輸入位址…")) { askingAddress = true }
                    Button { remote.refresh() } label: {
                        Label(l("Find Again", "重新查找", "もう一度探す", "重新查找"), systemImage: "arrow.clockwise").labelStyle(.titleAndIcon)
                    }
                    .disabled(remote.searching)
                }
                HStack(spacing: 8) {
                    if remote.searching { ProgressView().controlSize(.small) }
                    Text(subtitle(remote, account: account)).foregroundStyle(.secondary)
                }
                if remote.localNetworkDenied { LocalNetworkBanner() }
                if let note = remote.listNote { NoteBar(note: note) { remote.listNote = nil } }
                if let problem = remote.listProblem { NoticeBox(text: problem) }
                if !remote.unmatchedUsbHandhelds.isEmpty { UsbHandheldsSection() }
                Card(padding: 0, spacing: 0) {
                    ForEach(Array(remote.devices.enumerated()), id: \.element.id) { index, device in
                        if index > 0 { Divider().padding(.leading, 70) }
                        HandheldRow(device: device)
                    }
                }
                if remote.others > 0 {
                    Label(l("\(remote.others) more handhelds on this network aren't signed in to your account and aren't shown.",
                            "这个网络上还有 \(remote.others) 台掌机没有登录你的账号，不会显示。",
                            "このネットワーク上にはほかに \(remote.others) 台の携帯機がありますが、あなたのアカウントにサインインしていないため表示されません。",
                            "這個網路上還有 \(remote.others) 台掌機沒有登入你的帳號，不會顯示。"), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $askingAddress) { AddressSheet().environment(model).environment(\.l, l) }
    }

    private func subtitle(_ remote: RemoteModel, account: String) -> String {
        let count = remote.devices.count
        let base = account.isEmpty
            ? l("\(count) handhelds on your account", "你的账号下有 \(count) 台掌机", "アカウントに \(count) 台の携帯機があります", "你的帳號下有 \(count) 台掌機")
            : l("\(count) handhelds on \(account)'s account", "\(account) 的账号下有 \(count) 台掌机", "\(account) のアカウントに \(count) 台の携帯機があります", "\(account) 的帳號下有 \(count) 台掌機")
        guard remote.searching else { return base }
        return base + l(" · looking on this network", " · 正在这个网络上查找", " · このネットワークで探しています", " · 正在這個網路上查找")
    }
}

private struct HandheldRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var confirmingRemove = false
    let device: AccountDevice

    var body: some View {
        let remote = model.remoteModel!
        let status = remote.status(of: device)
        let usb = remote.usbConnection(for: device)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                HandheldGlyph(size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(device.displayName).font(.headline)
                        if usb != nil { Chip(text: "USB", tint: .blue) }
                        if usb?.gamepadActive == true { Chip(text: l.usbGamepadChip, tint: .green) }
                    }
                    Text(meta).font(.caption).foregroundStyle(.secondary)
                    if let hint = l.handheldHint(status) {
                        Text(hint).font(.caption).foregroundStyle(status == .needsUpdate || status == .accessOff ? Color.orange : Color.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                HStack(spacing: 7) {
                    StatusDot(color: status.color)
                    Text(l.handheldStatus(status, lastActive: device.lastActive, searching: remote.searching))
                        .font(.callout).foregroundStyle(status.isOnNetwork ? Color.green : status == .notOnNetwork ? Color.secondary : status.color)
                        .lineLimit(1)
                }
                Button(l("Open", "打开", "開く", "打開")) { remote.open(device.id) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!status.isOnNetwork && !isUnconfirmed(status))
                Button(role: .destructive) { confirmingRemove = true } label: {
                    Image(systemName: "trash")
                }
                .help(l.removeHandheldFromAccount)
                .accessibilityLabel(l.removeHandheldFromAccount)
                .disabled(remote.removing.contains(device.id))
            }
            if let usb {
                HStack(spacing: 12) {
                    Image(systemName: "cable.connector").foregroundStyle(.blue).font(.caption)
                    Text(l.usbStatus(sharing: remote.shareInternetOverUSB, gamepadActive: usb.gamepadActive))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if usb.gamepadAvailable {
                        Toggle(l.useAsGamepad, isOn: Binding(
                            get: { usb.gamepadActive },
                            set: { remote.setGamepadModeOverUSB(id: usb.id, enabled: $0) }
                        ))
                        .toggleStyle(.switch).controlSize(.mini).font(.caption)
                    }
                    Toggle(l.shareMacInternet, isOn: Binding(
                        get: { remote.shareInternetOverUSB },
                        set: { remote.setShareInternetOverUSB($0) }
                    ))
                    .toggleStyle(.switch).controlSize(.mini).font(.caption)
                }
                .padding(.top, 8).padding(.leading, 54)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if status.isOnNetwork { remote.open(device.id) } }
        .confirmationDialog(l.removeHandheldTitle(device.displayName), isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button(l.removeHandheldFromAccount, role: .destructive) {
                Task { await model.remoteModel.removeDevice(device.id) }
            }
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
        } message: {
            Text(l.removeHandheldBody)
        }
    }

    private func isUnconfirmed(_ status: HandheldStatus) -> Bool { if case .unconfirmed = status { true } else { false } }

    private var meta: String {
        var parts: [String] = []
        if let model = device.model { parts.append(model) }
        if let version = device.osVersion { parts.append(l("Gizlet OS \(version)", "质子 OS \(version)", "Gizlet OS \(version)", "質子 OS \(version)")) }
        return parts.joined(separator: " · ")
    }
}

private struct LocalNetworkBanner: View {
    @Environment(\.l) private var l

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "info.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(l("Gizlet doesn't have Local Network access and can't find handhelds on this network.", "Gizlet 没有「本地网络」权限，找不到这个网络上的掌机。",
                       "Gizlet に「ローカルネットワーク」へのアクセス権がないため、このネットワーク上の携帯機を見つけられません。", "Gizlet 沒有「區域網路」權限，找不到這個網路上的掌機。")).bold()
                Text(l("Turn on Gizlet in System Settings → Privacy & Security → Local Network.", "在 系统设置 → 隐私与安全性 → 本地网络 里打开 Gizlet。",
                       "システム設定 → プライバシーとセキュリティ → ローカルネットワーク で Gizlet をオンにしてください。", "在 系統設定 → 隱私權與安全性 → 區域網路 裡打開 Gizlet。"))
            }
            .font(.callout)
            Spacer(minLength: 8)
            Button(l("Open System Settings", "打开系统设置", "システム設定を開く", "打開系統設定")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") { NSWorkspace.shared.open(url) }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.3)))
    }
}

private struct UsbHandheldsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let remote = model.remoteModel!
        let publish = model.publishModel!
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "cable.connector").foregroundStyle(.blue)
                Text(l.connectedViaUSB).font(.headline)
                Spacer()
                Toggle(l.shareMacInternet, isOn: Binding(
                    get: { remote.shareInternetOverUSB },
                    set: { remote.setShareInternetOverUSB($0) }
                ))
                .toggleStyle(.switch).controlSize(.small)
            }
            Card(padding: 0, spacing: 0) {
                ForEach(Array(remote.unmatchedUsbHandhelds.enumerated()), id: \.element.id) { index, usb in
                    if index > 0 { Divider().padding(.leading, 70) }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 14) {
                            HandheldGlyph(size: 40)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(usb.displayName).font(.headline)
                                    Chip(text: "USB", tint: .blue)
                                    if usb.gamepadActive { Chip(text: l.usbGamepadChip, tint: .green) }
                                }
                                if !usb.model.isEmpty && usb.model != usb.displayName {
                                    Text(usb.model).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(hint(for: usb, signedInOnMac: publish.isSignedIn))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 12)
                            HStack(spacing: 7) {
                                StatusDot(color: .green)
                                Text(l.usbStatus(sharing: remote.shareInternetOverUSB, gamepadActive: usb.gamepadActive))
                                    .font(.callout).foregroundStyle(.green)
                                    .lineLimit(1)
                            }
                        }
                        if usb.gamepadAvailable {
                            HStack(spacing: 10) {
                                Image(systemName: "gamecontroller").foregroundStyle(usb.gamepadActive ? .green : .secondary).font(.caption)
                                Toggle(l.useAsGamepad, isOn: Binding(
                                    get: { usb.gamepadActive },
                                    set: { remote.setGamepadModeOverUSB(id: usb.id, enabled: $0) }
                                ))
                                .toggleStyle(.switch).controlSize(.mini).font(.caption)
                                Spacer()
                            }
                            .padding(.leading, 54)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
        }
    }

    private func hint(for usb: UsbHandheld, signedInOnMac: Bool) -> String {
        if !signedInOnMac {
            return l("Internet sharing works without signing in. Sign in to Gizlet below to manage apps and files over USB.",
                     "无需登录即可共享网络。登录后可通过 USB 管理应用和文件。",
                     "サインインせずにインターネット共有を使えます。USB でアプリやファイルを管理するには下でサインインしてください。",
                     "無需登入即可共享網路。登入後可透過 USB 管理應用與檔案。")
        }
        if !usb.signedIn {
            return l("Not signed in on the handheld yet — open Settings → Remote Connection on the handheld to sign in using this Mac's internet.",
                     "掌机尚未登录 — 可直接用这台 Mac 共享的网络，在掌机的 设置 → 远程连接 里登录。",
                     "携帯機はまだサインインしていません。この Mac の共有インターネットを使って、携帯機の 設定 → リモート接続 からサインインできます。",
                     "掌機尚未登入 — 可直接用這台 Mac 共享的網路，在掌機的 設定 → 遠端連線 裡登入。")
        }
        return l("Signed in to another Gizlet account — internet sharing only.",
                 "已登录其他 Gizlet 账号 — 仅共享网络。",
                 "別の Gizlet アカウントでサインイン済み — インターネット共有のみ。",
                 "已登入其他 Gizlet 帳號 — 僅共享網路。")
    }
}

private struct AddressSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var trying = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(l("Enter the Handheld's Address", "输入掌机地址", "携帯機のアドレスを入力", "輸入掌機位址")).font(.title3.bold())
            Text(l("The address shown in the handheld's Settings → Remote Connection, such as 10.0.8.23.", "掌机 设置 → 远程连接 里显示的地址，例如 10.0.8.23。",
                   "携帯機の 設定 → リモート接続 に表示されるアドレス（例：10.0.8.23）。", "掌機 設定 → 遠端連線 裡顯示的位址，例如 10.0.8.23。"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("10.0.8.23", text: $address).textFieldStyle(.roundedBorder).onSubmit(go)
            if let problem { NoticeBox(text: problem) }
            HStack {
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l("Connect", "连接", "接続", "連線"), action: go).keyboardShortcut(.defaultAction)
                    .disabled(trying || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func go() {
        trying = true
        problem = nil
        Task {
            let ok = await model.remoteModel.tryAddress(address)
            trying = false
            if ok {
                dismiss()
            } else {
                problem = l("None of your handhelds answers at this address with Wi-Fi Access on.", "这个地址上没有你账号下、开着 Wi-Fi 访问的掌机。",
                            "このアドレスには、Wi-Fi アクセスがオンになっているあなたの携帯機がありません。", "這個位址上沒有你帳號下、開著 Wi-Fi 存取的掌機。")
            }
        }
    }
}

// MARK: One handheld

private struct StatusPollKey: Equatable {
    let id: String
    let connected: Bool
}

private struct HandheldPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var confirmingRemove = false
    let device: AccountDevice

    var body: some View {
        let remote = model.remoteModel!
        let status = remote.status(of: device)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(remote)
                if let note = remote.notes[device.id] {
                    NoteBar(note: note) { remote.notes[device.id] = nil }
                }
                switch remote.connections[device.id] {
                case .connecting(let step)?:
                    ConnectingSteps(device: device, step: step, address: remote.found[device.id] ?? "")
                case .connected?:
                    HandheldTabs(device: device)
                case .failed(let message)?:
                    NoticeBox(text: message, symbol: "xmark.octagon.fill", tint: .red)
                    HStack(spacing: 10) {
                        Button(l("Try Again", "重试", "再試行", "重試")) { remote.refresh(); remote.connect(device.id) }
                            .disabled(!status.isOnNetwork)
                        Button(l.removeHandheldFromAccount, role: .destructive) { confirmingRemove = true }
                            .disabled(remote.removing.contains(device.id))
                    }
                case .mismatch(let expected, let presented)?:
                    MismatchAlarm(device: device, expected: expected, presented: presented) { confirmingRemove = true }
                case nil:
                    unavailable(status, remote)
                }
            }
            .padding(28)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let transfer = remote.transfers[device.id] {
                TransferProgressBar(
                    progress: transfer,
                    onCancel: transfer.cancellable ? { remote.cancelTransfer(device.id) } : nil
                )
            }
        }
        .sheet(item: Binding(
            get: { remote.conflictPrompts[device.id] },
            set: { if $0 == nil { remote.answerConflict(.cancel, for: device.id) } }
        )) { prompt in
            HandheldConflictSheet(prompt: prompt) { choice in
                remote.answerConflict(choice, for: device.id)
            }
            .environment(\.l, l)
        }
        .confirmationDialog(l.removeHandheldTitle(device.displayName), isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button(l.removeHandheldFromAccount, role: .destructive) {
                Task { await remote.removeDevice(device.id) }
            }
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
        } message: {
            Text(l.removeHandheldBody)
        }
        .task(id: device.id) {
            if remote.connections[device.id] == nil, status.isOnNetwork { remote.connect(device.id) }
        }
        .task(id: StatusPollKey(id: device.id, connected: remote.connections[device.id] == .connected)) {
            guard remote.connections[device.id] == .connected else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: remote.statusPollInterval)
                } catch {
                    break
                }
                guard !Task.isCancelled, remote.connections[device.id] == .connected else { break }
                await remote.refreshInfoSilently(device.id)
            }
        }
    }

    private func header(_ remote: RemoteModel) -> some View {
        let connected = remote.connections[device.id] == .connected
        let info = remote.infos[device.id]
        let usb = remote.usbConnection(for: device)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                HandheldGlyph(size: 62)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(device.displayName).font(.title.bold())
                        if usb != nil { Chip(text: "USB", tint: .blue) }
                    }
                    Text(meta(remote)).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                    if connected {
                        HStack(spacing: 6) {
                            Chip(text: l("Connected · Encrypted", "已连接 · 加密", "接続済み · 暗号化", "已連線 · 加密"), tint: .green, dot: true)
                            if let battery = info?.system?.battery {
                                Chip(text: l.battery(battery))
                            }
                            let hasSeparateTF1 = info?.system?.hasSeparateTF1Storage ?? false
                            ForEach(info?.system?.storage ?? []) { storage in
                                Chip(text: l.handheldStorageChip(storage, hasSeparateTF1: hasSeparateTF1))
                            }
                        }
                    }
                }
                Spacer()
                if connected || remote.isConnecting(device.id) {
                    Button(l("Disconnect", "断开", "切断", "中斷連線")) { remote.disconnect(device.id) }
                } else {
                    Button(l("All Handhelds", "所有掌机", "すべての携帯機", "所有掌機")) { remote.selected = nil }
                }
            }
            if let usb {
                HStack(spacing: 12) {
                    Image(systemName: "cable.connector").foregroundStyle(.blue)
                    Text(l.usbStatus(sharing: remote.shareInternetOverUSB, gamepadActive: usb.gamepadActive))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if usb.gamepadAvailable {
                        Toggle(l.useAsGamepad, isOn: Binding(
                            get: { usb.gamepadActive },
                            set: { remote.setGamepadModeOverUSB(id: usb.id, enabled: $0) }
                        ))
                        .toggleStyle(.switch).controlSize(.small)
                    }
                    Toggle(l.shareMacInternet, isOn: Binding(
                        get: { remote.shareInternetOverUSB },
                        set: { remote.setShareInternetOverUSB($0) }
                    ))
                    .toggleStyle(.switch).controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.blue.opacity(0.22)))
            }
        }
    }

    private func meta(_ remote: RemoteModel) -> String {
        var parts: [String] = []
        if let model = device.model { parts.append(model) }
        if let version = device.osVersion { parts.append(l("Gizlet OS \(version)", "质子 OS \(version)", "Gizlet OS \(version)", "質子 OS \(version)")) }
        if let address = remote.found[device.id] { parts.append(address) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func unavailable(_ status: HandheldStatus, _ remote: RemoteModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusDot(color: status.color)
                Text(l.handheldStatus(status, lastActive: device.lastActive, searching: remote.searching)).font(.headline)
            }
            if let hint = l.handheldHint(status) { Text(hint).foregroundStyle(.secondary) }
            if status == .notOnNetwork && !remote.searching {
                Text(l("Make sure the handheld is on, on the same Wi-Fi as this Mac, with Wi-Fi Access on.", "确认掌机开着机、和这台 Mac 连着同一个 Wi-Fi，并且打开了 Wi-Fi 访问。",
                       "携帯機の電源が入っていて、この Mac と同じ Wi-Fi に接続され、Wi-Fi アクセスがオンになっていることを確認してください。",
                       "確認掌機開著機、和這台 Mac 連著同一個 Wi-Fi，並且打開了 Wi-Fi 存取。")).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button(l("Find Again", "重新查找", "もう一度探す", "重新查找")) { remote.refresh() }.disabled(remote.searching)
                if status.isOnNetwork { Button(l("Connect", "连接", "接続", "連線")) { remote.connect(device.id) }.buttonStyle(.borderedProminent) }
                Button(l.removeHandheldFromAccount, role: .destructive) { confirmingRemove = true }
                    .disabled(remote.removing.contains(device.id))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardSurface())
    }
}

private struct Chip: View {
    let text: String
    var tint: Color = .secondary
    var dot = false

    var body: some View {
        HStack(spacing: 5) {
            if dot { Circle().fill(tint).frame(width: 6, height: 6) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 2.5)
        .background((tint == .secondary ? Color.primary.opacity(0.07) : tint.opacity(0.14)), in: Capsule())
        .foregroundStyle(tint == .secondary ? Color.secondary : tint)
    }
}

private struct NoteBar: View {
    let note: RemoteModel.Note
    let close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: note.kind == .success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(note.kind == .success ? Color.green : Color.red)
            Text(note.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark").font(.caption.weight(.bold)) }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background((note.kind == .success ? Color.green : Color.red).opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct ConnectingSteps: View {
    @Environment(\.l) private var l
    let device: AccountDevice
    let step: HandheldLink.Step
    let address: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(0, l("Found \(device.displayName) on this network", "在这个网络上找到 \(device.displayName)", "このネットワーク上で \(device.displayName) を見つけました", "在這個網路上找到 \(device.displayName)"),
                detail: "mDNS · \(address)")
            Divider()
            row(1, l("Confirming your account with gizlet.io…", "向 gizlet.io 确认身份…", "gizlet.io でアカウントを確認しています…", "向 gizlet.io 確認身分…"), detail: "lan-ticket")
            Divider()
            row(2, l("Setting up an encrypted connection", "建立加密连接", "暗号化された接続を確立", "建立加密連線"),
                detail: l("TLS · pinned key", "TLS · 固定指纹", "TLS · 固定された鍵", "TLS · 固定指紋"))
        }
        .frame(maxWidth: 560)
    }

    private func row(_ index: Int, _ text: String, detail: String) -> some View {
        let done = index < step.rawValue
        let now = index == step.rawValue
        return HStack(spacing: 12) {
            Group {
                if done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else if now {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "circle").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 20)
            Text(text).foregroundStyle(index > step.rawValue ? .secondary : .primary)
            Spacer()
            Text(detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 12)
    }
}

private struct MismatchAlarm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let device: AccountDevice
    let expected: String
    let presented: String
    let onRemove: () -> Void

    var body: some View {
        let remote = model.remoteModel!
        let address = remote.found[device.id] ?? device.lan?.addresses.first ?? ""
        VStack(alignment: .leading, spacing: 12) {
            Label(l("Can't Confirm This Is Your Handheld", "无法确认这是你的掌机", "あなたの携帯機であることを確認できません", "無法確認這是你的掌機"), systemImage: "exclamationmark.shield")
                .font(.title3.bold()).foregroundStyle(.red)
            Text(l("\(address) says it is \(device.displayName), but the certificate it presents isn't the one gizlet.io recorded. Gizlet stopped connecting and sent it nothing about who you are.",
                   "\(address) 自称 \(device.displayName)，但它出示的证书和 gizlet.io 记录的不一致。Gizlet 已停止连接，没有向它发送任何身份信息。",
                   "\(address) は \(device.displayName) を名乗っていますが、提示された証明書が gizlet.io の記録と一致しません。Gizlet は接続を中止し、あなたの身元に関する情報を何も送っていません。",
                   "\(address) 自稱 \(device.displayName)，但它出示的憑證和 gizlet.io 記錄的不一致。Gizlet 已停止連線，沒有向它傳送任何身分資訊。"))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(l("gizlet.io recorded", "gizlet.io 记录", "gizlet.io の記録", "gizlet.io 記錄") + "  sha256/\(short(expected))")
                Text(l("It presented", "对方出示", "提示された鍵", "對方出示") + "  sha256/\(short(presented))").foregroundStyle(.red)
            }
            .font(.system(.caption, design: .monospaced))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(l("Something on the network may be pretending to be this handheld. If the handheld signed in again just now, wait for it to report to gizlet.io and try again.",
                   "可能是网络里有设备在冒充这台掌机。如果掌机刚刚重新登录过，稍等它向 gizlet.io 上报后再试。",
                   "ネットワーク上の機器がこの携帯機になりすましている可能性があります。携帯機がたった今サインインし直した場合は、gizlet.io への報告を待ってからもう一度お試しください。",
                   "可能是網路裡有設備在冒充這台掌機。如果掌機剛剛重新登入過，稍等它向 gizlet.io 回報後再試。"))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(l("Try Again", "重试", "再試行", "重試")) { remote.disconnect(device.id); remote.selected = device.id; remote.refresh() }
                Button(l.removeHandheldFromAccount, role: .destructive, action: onRemove)
                    .disabled(remote.removing.contains(device.id))
            }
        }
        .padding(22)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.red.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.red.opacity(0.3)))
    }

    private func short(_ key: String) -> String { "\(key.prefix(4))…\(key.suffix(4))" }
}

// MARK: Apps, files and system

private struct HandheldTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let device: AccountDevice

    var body: some View {
        @Bindable var remote = model.remoteModel!
        let tab = Binding(get: { remote.tab(of: device.id) }, set: { remote.tabs[device.id] = $0 })
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: tab) {
                Text(l("Apps", "应用", "アプリ", "應用")).tag(RemoteModel.Tab.apps)
                Text(l("Files", "文件", "ファイル", "檔案")).tag(RemoteModel.Tab.files)
                Text(l("System", "系统", "システム", "系統")).tag(RemoteModel.Tab.system)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 300)
            switch tab.wrappedValue {
            case .apps: HandheldApps(device: device)
            case .files: HandheldFiles(device: device)
            case .system: HandheldSystem(device: device)
            }
        }
    }
}

private struct HandheldApps: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let device: AccountDevice
    @State private var picking = false
    @State private var removing: HandheldProgram?
    @State private var choosingDLCsForFavorite: String?

    var body: some View {
        let remote = model.remoteModel!
        let installing = remote.isBusy(device.id, "install")
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer()
                Menu(l("Install from Favorites…", "从收藏安装…", "お気に入りからインストール…", "從收藏安裝…")) {
                    let favorites = remote.favoritePackages
                    if favorites.isEmpty {
                        Text(l("Star a gizlet in the Store to keep its handheld package here", "在商店里收藏 gizlet，它的掌机包会保存在这里",
                               "ストアで gizlet をお気に入りにすると、携帯機用パッケージがここに保存されます", "在商店裡收藏 gizlet，它的掌機套件會保存在這裡"))
                    }
                    ForEach(favorites, id: \.id) { favorite in
                        Button(favorite.name) {
                            if let pkg = model.handheldModel.packages[favorite.id], !pkg.optionalHostedAssets.isEmpty {
                                choosingDLCsForFavorite = favorite.id
                            } else {
                                Task { await remote.installFavorite(favorite.id, on: device.id) }
                            }
                        }
                    }
                }
                .fixedSize()
                .disabled(installing)
                Button(l("Install .gzl…", "安装 .gzl…", ".gzl をインストール…", "安裝 .gzl…")) { picking = true }.disabled(installing)
            }
            Card(padding: 0, spacing: 0) {
                let list = remote.programs[device.id] ?? []
                if list.isEmpty {
                    Text(l("Nothing is installed yet.", "还没有安装任何应用。", "まだ何もインストールされていません。", "還沒有安裝任何應用。"))
                        .foregroundStyle(.secondary).padding(16)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { index, program in
                    if index > 0 { Divider().padding(.leading, 62) }
                    HStack(spacing: 12) {
                        AppIcon(name: program.name, color: program.color, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(program.name).font(.body.weight(.semibold))
                                if remote.channel(of: program, on: device.id) == .dev { DevBadge(compact: true) }
                            }
                            Text("\(program.id) · \(program.version)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if remote.isBusy(device.id, "program:\(program.id)") || remote.updating[device.id] == program.id {
                            ProgressView().controlSize(.small)
                        } else {
                            if let version = remote.updates[device.id]?[program.id]?.version {
                                Button(l.updateTo(version)) { Task { await remote.update(program, on: device.id) } }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(installing)
                            }
                            Button(l("Uninstall", "卸载", "アンインストール", "解除安裝")) { removing = program }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.gizletPackage, .zip], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                await remote.install(url, on: device.id)
            }
        }
        .confirmationDialog(removing.map { l("Uninstall \($0.name) from the handheld?", "从掌机上卸载\($0.name)？", "携帯機から\($0.name)をアンインストールしますか？", "從掌機上解除安裝\($0.name)？") } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { program in
            Button(l("Uninstall", "卸载", "アンインストール", "解除安裝"), role: .destructive) { Task { await remote.uninstall(program, on: device.id) } }
        } message: { _ in
            Text(l("Its saves on the handheld stay.", "掌机上的存档会保留。", "携帯機のセーブデータは残ります。", "掌機上的存檔會保留。"))
        }
        .sheet(isPresented: Binding(get: { choosingDLCsForFavorite != nil }, set: { if !$0 { choosingDLCsForFavorite = nil } })) {
            if let favID = choosingDLCsForFavorite, let pkg = model.handheldModel.packages[favID] {
                HandheldFavoriteDLCSheet(
                    appName: model.handheldModel.name(of: favID),
                    package: pkg
                ) { selected in
                    choosingDLCsForFavorite = nil
                    Task { await remote.installFavorite(favID, selectedOptionalAssets: selected, on: device.id) }
                }
                .environment(\.l, l)
            }
        }
    }
}

private struct HandheldFavoriteDLCSheet: View {
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    let appName: String
    let package: CachedHandheldPackage
    let onInstall: (Set<String>) -> Void
    @State private var selected: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l("Install \(appName)", "安装 \(appName)", "\(appName) をインストール", "安裝 \(appName)"))
                .font(.title3.bold())
            Text(l("Choose optional expansion packs to send to the handheld. Local disk files on this Mac are never copied across devices.",
                   "选择要一并发送到掌机的可选扩展包。本机磁盘上的本地资源目录不会跨设备复制。",
                   "携帯機に一緒に送る任意の拡張パックを選択してください。この Mac のローカルファイルはデバイス間でコピーされません。",
                   "選擇要一併傳送到掌機的可選擴充包。本機磁碟上的本地資源目錄不會跨裝置複製。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(package.optionalHostedAssets, id: \.name) { asset in
                    Toggle(isOn: Binding(
                        get: { selected.contains(asset.name) },
                        set: { on in if on { selected.insert(asset.name) } else { selected.remove(asset.name) } }
                    )) {
                        HStack {
                            Text(asset.displayTitle(for: l.tag))
                            Spacer()
                            Text(l.bytes(asset.size)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(l("Total: \(l.bytes(package.totalSize(includingOptional: selected)))",
                       "总计：\(l.bytes(package.totalSize(includingOptional: selected)))",
                       "合計：\(l.bytes(package.totalSize(includingOptional: selected)))",
                       "總計：\(l.bytes(package.totalSize(includingOptional: selected)))"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(l("Cancel", "取消", "キャンセル", "取消")) { dismiss() }
                Button(l("Install", "安装", "インストール", "安裝")) { onInstall(selected) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

private struct HandheldConflictSheet: View {
    @Environment(\.l) private var l
    let prompt: RemoteModel.ConflictPrompt
    let onAnswer: (RemoteModel.ConflictChoice) -> Void
    @State private var applyToAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l("“\(prompt.fileName)” already exists", "已经有「\(prompt.fileName)」", "「\(prompt.fileName)」はすでにあります", "已經有「\(prompt.fileName)」"))
                .font(.title3.bold())
            Text(l("\(prompt.remotePath) already exists on the handheld. Replace it with the file from this Mac?",
                   "掌机上已存在「\(prompt.remotePath)」。要用这台 Mac 上的文件替换它吗？",
                   "携帯機上に「\(prompt.remotePath)」がすでにあります。この Mac のファイルで置き換えますか？",
                   "掌機上已存在「\(prompt.remotePath)」。要用這台 Mac 上的檔案取代它嗎？"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if prompt.hasRemaining {
                Toggle(l("Apply to all remaining conflicts", "对后续所有同名冲突应用此操作", "残りの競合すべてに適用", "對後續所有同名衝突套用此操作"), isOn: $applyToAll)
                    .toggleStyle(.checkbox)
            }
            HStack {
                Button(l("Cancel", "取消", "キャンセル", "取消")) { onAnswer(.cancel) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(l("Skip", "跳过", "スキップ", "略過")) { onAnswer(applyToAll ? .skipAll : .skip) }
                Button(l("Replace", "替换", "置き換える", "取代")) { onAnswer(applyToAll ? .replaceAll : .replace) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

private struct HandheldFiles: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let device: AccountDevice
    /// The folder of the listing shown when an action was chosen: where it acts.
    @State private var target = "/"
    @State private var naming = false
    @State private var newName = ""
    @State private var deleting: HandheldListing.Entry?
    @State private var dropTargeted = false

    var body: some View {
        let remote = model.remoteModel!
        let folder = remote.folder(of: device.id)
        let listing = remote.listings[device.id]
        // Entries and their actions belong to the listing they came from, even while another folder loads.
        let shown = listing?.path ?? folder
        let writable = !(listing?.readonly ?? true)
        let canUpload = writable && !remote.isBusy(device.id, "upload")
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(remote.infos[device.id]?.places ?? []) { place in
                        Button(placeName(place)) { Task { await remote.list(device.id, path: place.path) } }
                    }
                } label: { Label(l("Places", "位置", "場所", "位置"), systemImage: "folder") }
                .fixedSize()
                Button { Task { await remote.list(device.id, path: HandheldPath.parent(folder)) } } label: { Image(systemName: "chevron.up") }
                    .disabled(folder == "/")
                    .help(l("Enclosing Folder", "上一级", "親フォルダ", "上一層"))
                Text(folder).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                Spacer()
                if listing?.path != folder { ProgressView().controlSize(.small) }
                Button(l("New Folder", "新建文件夹", "新規フォルダ", "新增檔案夾")) { target = shown; newName = ""; naming = true }
                    .disabled(!writable)
                Menu {
                    Button(l("Upload Files…", "上传文件…", "ファイルをアップロード…", "上傳檔案…")) {
                        chooseUpload(folders: false, into: shown, remote: remote)
                    }
                    Button(l("Upload Folder…", "上传文件夹…", "フォルダーをアップロード…", "上傳資料夾…")) {
                        chooseUpload(folders: true, into: shown, remote: remote)
                    }
                } label: {
                    Label(l("Upload…", "上传…", "アップロード…", "上傳…"), systemImage: "arrow.up.doc")
                }
                .fixedSize()
                .disabled(!canUpload)
            }
            Card(padding: 0, spacing: 0) {
                let entries = listing?.sorted ?? []
                if listing != nil && entries.isEmpty {
                    Text(writable
                         ? l("This folder is empty. Drag files or folders here to upload.",
                             "这个文件夹是空的。直接拖入文件或文件夹即可上传。",
                             "このフォルダは空です。ファイルやフォルダをここにドラッグしてアップロードできます。",
                             "這個資料夾是空的。直接拖入檔案或資料夾即可上傳。")
                         : l("This folder is empty.", "这个文件夹是空的。", "このフォルダは空です。", "這個檔案夾是空的。"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 140)
                        .padding(16)
                }
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().padding(.leading, 44) }
                    row(entry, remote: remote, folder: shown)
                }
            }
            .overlay {
                if dropTargeted && canUpload {
                    FileDropOverlay(caption: l("Drop files or folders to upload to \(shown)",
                                               "松开鼠标，将文件或文件夹上传到 \(shown)",
                                               "ドロップして \(shown) にアップロード",
                                               "放開滑鼠，將檔案或資料夾上傳到 \(shown)"))
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                guard canUpload else { return false }
                let destination = shown
                Task {
                    let urls = await loadDroppedFileURLs(from: providers)
                    guard !urls.isEmpty else { return }
                    await remote.upload(urls, into: destination, on: device.id)
                }
                return true
            }
            HStack {
                if writable {
                    Text(l("Drag files or folders here to upload.", "可将文件或文件夹直接拖入此处上传。", "ファイルやフォルダをここにドラッグしてアップロードできます。", "可將檔案或資料夾直接拖入此處上傳。"))
                }
                Spacer()
                if let free = listing?.free {
                    Text(l("\(l.bytes(free)) free", "剩余 \(l.bytes(free))", "空き \(l.bytes(free))", "剩餘 \(l.bytes(free))"))
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: device.id) { if remote.listings[device.id] == nil { await remote.list(device.id) } }
        .alert(l("New Folder", "新建文件夹", "新規フォルダ", "新增檔案夾"), isPresented: $naming) {
            TextField(l("Name", "名称", "名前", "名稱"), text: $newName)
            Button(l("Create", "创建", "作成", "建立")) {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { Task { await remote.makeFolder(name, in: target, on: device.id) } }
            }
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {}
        }
        .confirmationDialog(deleting.map { l("Delete \($0.name)?", "删除\($0.name)？", "\($0.name)を削除しますか？", "刪除\($0.name)？") } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { entry in
            Button(l("Delete", "删除", "削除", "刪除"), role: .destructive) { Task { await remote.delete([entry.name], in: target, on: device.id) } }
        } message: { _ in
            Text(l("It is deleted on the handheld and can't be undone.", "在掌机上删除，无法撤销。", "携帯機上で削除され、元に戻せません。", "在掌機上刪除，無法復原。"))
        }
    }

    private func chooseUpload(folders: Bool, into destination: String, remote: RemoteModel) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = l("Upload", "上传", "アップロード", "上傳")
        panel.message = folders
            ? l("Choose folders to upload to \(destination).", "选择要上传到 \(destination) 的文件夹。", "\(destination) にアップロードするフォルダを選んでください。", "選擇要上傳到 \(destination) 的資料夾。")
            : l("Choose files to upload to \(destination).", "选择要上传到 \(destination) 的文件。", "\(destination) にアップロードするファイルを選んでください。", "選擇要上傳到 \(destination) 的檔案。")
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            guard !urls.isEmpty else { return }
            Task { @MainActor in await remote.upload(urls, into: destination, on: device.id) }
        }
    }

    private func row(_ entry: HandheldListing.Entry, remote: RemoteModel, folder: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.dir ? "folder.fill" : "doc").foregroundStyle(entry.dir ? Color.accentColor : .secondary).frame(width: 20)
            Text(entry.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let size = entry.size, !entry.dir { Text(l.bytes(size)).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            if let date = entry.modifiedDate {
                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(l.locale))).font(.caption).foregroundStyle(.secondary)
            }
            Menu {
                if entry.dir {
                    Button(l("Open", "打开", "開く", "打開")) { Task { await remote.list(device.id, path: HandheldPath.join(folder, entry.name)) } }
                } else {
                    Button(l("Download…", "下载…", "ダウンロード…", "下載…")) { save(entry, in: folder, remote: remote) }
                }
                Button(l("Delete…", "删除…", "削除…", "刪除…"), role: .destructive) { target = folder; deleting = entry }
                    .disabled(remote.listings[device.id]?.readonly ?? true)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if entry.dir { Task { await remote.list(device.id, path: HandheldPath.join(folder, entry.name)) } } else { save(entry, in: folder, remote: remote) }
        }
    }

    private func save(_ entry: HandheldListing.Entry, in folder: String, remote: RemoteModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = entry.name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await remote.download(entry.name, in: folder, on: device.id, to: url) }
    }

    private func placeName(_ place: HandheldInfo.Place) -> String {
        l.handheldPlaceName(place)
    }
}

private struct HandheldSystem: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let device: AccountDevice
    @State private var pickingUpdate = false
    @State private var confirmingReboot = false
    @State private var copiedLogs = false

    var body: some View {
        let remote = model.remoteModel!
        let system = remote.infos[device.id]?.system
        let working = remote.isBusy(device.id, "system")
        let logState = remote.handheldLogState(for: device.id)
        let logLoading = remote.loadingLogs.contains(device.id)
        let logText = logState.text ?? ""
        VStack(alignment: .leading, spacing: 14) {
            Card(padding: 0, spacing: 0) {
                infoRow(l("Model", "型号", "モデル", "型號"), system?.model ?? device.model)
                Divider().padding(.leading, 16)
                infoRow(l("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS"), system?.launcher)
                Divider().padding(.leading, 16)
                infoRow("Runtime", system?.runtime)
                Divider().padding(.leading, 16)
                infoRow(l("Base system", "基础系统", "ベースシステム", "基礎系統"), system?.base)
                Divider().padding(.leading, 16)
                infoRow(l("Update channel", "更新通道", "アップデートチャンネル", "更新通道"), system?.channel)
                Divider().padding(.leading, 16)
                infoRow(l("Kernel", "内核", "カーネル", "核心"), system?.kernel)
                let hasSeparateTF1 = system?.hasSeparateTF1Storage ?? false
                ForEach(system?.storage ?? []) { storage in
                    Divider().padding(.leading, 16)
                    infoRow(l.handheldStorageRowLabel(storage, hasSeparateTF1: hasSeparateTF1),
                            l("\(l.bytes(storage.free)) free of \(l.bytes(storage.total))", "共 \(l.bytes(storage.total))，剩余 \(l.bytes(storage.free))",
                              "\(l.bytes(storage.total)) 中 \(l.bytes(storage.free)) 空き", "共 \(l.bytes(storage.total))，剩餘 \(l.bytes(storage.free))"))
                }
            }
            Card {
                Text(l("Update Gizlet OS", "更新质子 OS", "Gizlet OS をアップデート", "更新質子 OS")).font(.headline)
                if let update = remote.systemUpdate(for: device.id) {
                    Text(l("Gizlet OS \(update.tag) is available. Its Runtime and Launcher go to the handheld over Wi-Fi; restart the handheld to use it.",
                           "质子 OS \(update.tag) 已推出。Runtime 和 Launcher 会通过 Wi-Fi 装到掌机上，重启掌机后使用。",
                           "Gizlet OS \(update.tag) が利用できます。Runtime と Launcher を Wi-Fi で携帯機に送ります。携帯機を再起動すると使えます。",
                           "質子 OS \(update.tag) 已推出。Runtime 和 Launcher 會透過 Wi-Fi 裝到掌機上，重新啟動掌機後使用。"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(l("Update to \(update.tag)", "更新到 \(update.tag)", "\(update.tag) にアップデート", "更新到 \(update.tag)")) { Task { await remote.updateSystem(device.id) } }
                        .buttonStyle(.borderedProminent).disabled(working)
                } else if remote.latestSystem != nil {
                    Text(l("Gizlet OS is up to date.", "质子 OS 已是最新版本。", "Gizlet OS は最新です。", "質子 OS 已是最新版本。")).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(l("Checking for updates…", "正在检查更新…", "アップデートを確認しています…", "正在檢查更新…")).foregroundStyle(.secondary)
                    }
                }
                Button(l("Install Update File…", "安装更新文件…", "アップデートファイルをインストール…", "安裝更新檔案…")) { pickingUpdate = true }
                    .disabled(working)
                    .help(l("A Runtime image (.sqfs) or a signed Launcher (.gizlet)", "Runtime 镜像（.sqfs）或签名的 Launcher（.gizlet）",
                            "Runtime イメージ（.sqfs）または署名済み Launcher（.gizlet）", "Runtime 映像（.sqfs）或簽名的 Launcher（.gizlet）"))
            }
            Card {
                Text(l("Restart", "重启", "再起動", "重新啟動")).font(.headline)
                HStack {
                    Button(l("Restart Launcher", "重启 Launcher", "Launcher を再起動", "重新啟動 Launcher")) { Task { await remote.power(.restartLauncher, on: device.id) } }
                    Button(l("Restart Handheld…", "重启掌机…", "携帯機を再起動…", "重新啟動掌機…")) { confirmingReboot = true }
                }
                .disabled(remote.isBusy(device.id, "power"))
            }
            Card {
                Text(l("Log", "日志", "ログ", "日誌")).font(.headline)
                HStack(spacing: 8) {
                    Picker(l("Log source", "日志来源", "ログソース", "日誌來源"),
                           selection: Binding(get: { logState.unit }, set: { copiedLogs = false; remote.setLogUnit($0, for: device.id) })) {
                        ForEach(logSources(remote: remote, currentUnit: logState.unit), id: \.unit) { source in
                            Text(source.label).tag(source.unit)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Button(logState.text == nil
                           ? l("Show Log", "显示日志", "ログを表示", "顯示日誌")
                           : l("Refresh", "刷新", "更新", "重新整理")) {
                        copiedLogs = false
                        Task { await remote.loadLogs(on: device.id) }
                    }
                    .disabled(logLoading)
                    if logState.text != nil {
                        Button(l("Clear Logs", "清空日志", "ログを消去", "清除日誌")) {
                            copiedLogs = false
                            remote.clearLogs(on: device.id)
                        }
                        .disabled(logLoading || logText.isEmpty)
                        Button(l("Copy Logs", "复制日志", "ログをコピー", "複製日誌")) {
                            NSPasteboard.general.clearContents()
                            if NSPasteboard.general.setString(logText, forType: .string) {
                                copiedLogs = true
                            }
                        }
                        .disabled(logText.isEmpty)
                    }
                    Spacer()
                    if logLoading { ProgressView().controlSize(.small) }
                    if copiedLogs {
                        Label(l("Copied", "已复制", "コピーしました", "已複製"), systemImage: "checkmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(l("Save Log…", "保存日志…", "ログを保存…", "儲存日誌…")) { saveLog(remote, unit: logState.unit) }
                        .disabled(remote.isBusy(device.id, "log"))
                }
                if let error = logState.error {
                    NoticeBox(text: error)
                }
                if logState.text != nil {
                    Group {
                        if logText.isEmpty {
                            Text(logState.clearedSnapshot != nil
                                 ? l("History cleared. Click Refresh to show new log lines only.",
                                     "已清空历史日志，点击「刷新」仅显示之后的新日志。",
                                     "履歴を消去しました。「更新」を押すと以降の新しいログのみ表示します。",
                                     "已清空歷史日誌，點擊「重新整理」僅顯示之後的新日誌。")
                                 : l("No log lines yet.", "暂无日志。", "ログはまだありません。", "暫無日誌。"))
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(12)
                        } else {
                            LogTextView(
                                text: logText,
                                revision: logState.revision,
                                resetCount: logState.resetCount,
                                followOnReset: true,
                                accessibilityLabel: l("Handheld log", "掌机日志", "携帯機のログ", "掌機日誌")
                            )
                        }
                    }
                    .frame(height: 320)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .task(id: device.id) { await remote.loadLatestSystem() }
        .fileImporter(isPresented: $pickingUpdate, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                await remote.updateSystem(from: url, on: device.id)
            }
        }
        .confirmationDialog(l("Restart \(device.displayName)?", "重启\(device.displayName)？", "\(device.displayName)を再起動しますか？", "重新啟動\(device.displayName)？"),
                            isPresented: $confirmingReboot) {
            Button(l("Restart", "重启", "再起動", "重新啟動")) { Task { await remote.power(.reboot, on: device.id) } }
        } message: {
            Text(l("Apps open on it close. It reconnects when it's back on Wi-Fi.", "掌机上打开的应用会关闭，回到 Wi-Fi 后再连接。",
                   "開いているアプリは閉じます。Wi-Fi に戻ったら再接続します。", "掌機上打開的應用會關閉，回到 Wi-Fi 後再連線。"))
        }
    }

    private func logSources(remote: RemoteModel, currentUnit: String) -> [(unit: String, label: String)] {
        var list: [(unit: String, label: String)] = [
            (HandheldLogs.allUnit, l.handheldLogSourceAll),
            (HandheldLogs.sessionUnit, l.handheldLogSourceSession),
            (HandheldLogs.powerUnit, l.handheldLogSourcePower),
            (HandheldLogs.remoteUnit, l.handheldLogSourceRemote),
            (HandheldLogs.aiUnit, l.handheldLogSourceAi),
        ]
        for program in remote.programs[device.id] ?? [] where program.isService {
            let unit = HandheldLogs.serviceUnit(for: program)
            if !list.contains(where: { $0.unit == unit }) {
                list.append((unit, l.handheldLogSourceService(program.name)))
            }
        }
        if !list.contains(where: { $0.unit == currentUnit }) {
            list.append((currentUnit, currentUnit))
        }
        return list
    }

    private func infoRow(_ label: String, _ value: String?) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value ?? "—").foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private func saveLog(_ remote: RemoteModel, unit: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = HandheldLogs.suggestedFilename(deviceName: device.displayName, unit: unit)
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await remote.saveLog(on: device.id, unit: unit, to: url) }
    }
}

// MARK: From the Publish page

/// "Install on Handheld" on a build: the account's handhelds, those on this
/// network to choose, the others with why they can't be.
struct InstallOnHandheldMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let repo: String
    let channel: StoreChannel
    /// The build's release, installed whatever the channel offers now; the handheld updates it from `channel`.
    var tag: String?
    let hasPackage: Bool

    var body: some View {
        let remote = model.remoteModel!
        let busy = remote.devices.contains { remote.isBusy($0.id, "install") }
        Menu {
            if remote.devices.isEmpty {
                Text(remote.loaded ? l("No handhelds on your account", "你的账号下还没有掌机", "アカウントに携帯機がありません", "你的帳號下還沒有掌機")
                                   : l("Looking for your handhelds…", "正在查找你的掌机…", "携帯機を探しています…", "正在查找你的掌機…"))
            }
            ForEach(remote.devices) { device in
                let status = remote.status(of: device)
                Button {
                    Task { await install(on: device) }
                } label: {
                    Text("\(device.displayName) — \(l.handheldStatus(status, lastActive: nil, searching: remote.searching))")
                }
                .disabled(!status.isOnNetwork)
            }
            Divider()
            Button(l("Manage Handhelds…", "管理掌机…", "携帯機を管理…", "管理掌機…")) {
                remote.selected = nil
                model.section = .handhelds
            }
        } label: {
            if busy { ProgressView().controlSize(.small) } else { Label(l.installOnHandheld, systemImage: "gamecontroller").labelStyle(.titleAndIcon) }
        }
        .fixedSize()
        .disabled(!hasPackage || busy)
        .help(hasPackage ? "" : l("This build has no Gizlet OS package", "这个 build 没有质子 OS 包", "このビルドには Gizlet OS パッケージがありません", "這個 build 沒有質子 OS 套件"))
        .task { remote.pageAppeared() }
    }

    private func install(on device: AccountDevice) async {
        let remote = model.remoteModel!
        let publish = model.publishModel!
        if await remote.installStore(repo, channel: channel, tag: tag, on: device.id) {
            publish.say(.success, l("Installed on \(device.displayName).", "已装到\(device.displayName)。", "\(device.displayName)にインストールしました。", "已裝到\(device.displayName)。"))
        } else {
            let reason = remote.notes[device.id]?.text ?? {
                if case .failed(let message)? = remote.connections[device.id] { return message }
                return l.handheldStatus(remote.status(of: device), lastActive: nil, searching: false)
            }()
            publish.say(.failure, l("Couldn't install on \(device.displayName): \(reason)", "没能装到\(device.displayName)：\(reason)",
                                    "\(device.displayName)にインストールできませんでした：\(reason)", "沒能裝到\(device.displayName)：\(reason)"))
        }
    }
}
