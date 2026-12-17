import Foundation
import GizletCore

/// What the Virtual LAN page says, in the Launcher's four languages.
extension Localizer {
    private func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

    var lanTitle: String { self("Virtual LAN", "虚拟局域网", "仮想 LAN", "虛擬區域網路") }

    func lanSummaryHosting(lans: Int, devices: Int) -> String {
        self("This computer is hosting \(plural(lans, "LAN", "LANs")) · \(plural(devices, "device", "devices")) online",
             "这台电脑正在托管 \(lans) 个局域网 · \(devices) 台设备在线",
             "このコンピュータは \(lans) 個の LAN をホスト中 · \(devices) 台がオンライン",
             "這台電腦正在託管 \(lans) 個區域網路 · \(devices) 台裝置在線上")
    }

    var lanSummaryIdle: String {
        self("This computer isn't hosting a LAN", "这台电脑没有在托管局域网", "このコンピュータは LAN をホストしていません", "這台電腦沒有在託管區域網路")
    }

    var lanJoinPlaceholder: String { self("Join code GW-XXXX-XXXX", "申请码 GW-XXXX-XXXX", "参加コード GW-XXXX-XXXX", "申請碼 GW-XXXX-XXXX") }
    var lanRequestToJoin: String { self("Request to Join", "申请加入", "参加を申請", "申請加入") }
    var lanNew: String { self("New LAN", "新建局域网", "新しい LAN", "新增區域網路") }
    var lanRefresh: String { self("Refresh", "刷新", "更新", "重新整理") }

    var lanWaitingHeader: String { self("Waiting for you", "待处理", "対応待ち", "待處理") }
    func lanInviteRow(owner: String, name: String) -> String {
        self("@\(owner) invited you to “\(name)”", "@\(owner) 邀请你加入「\(name)」", "@\(owner) さんが「\(name)」に招待しています", "@\(owner) 邀請你加入「\(name)」")
    }
    var lanInviteSub: String {
        self("Accept to let your handhelds join this LAN", "接受后，你的掌机就能连这个局域网", "承諾すると、ハンドヘルドからこの LAN に接続できます", "接受後，你的掌機就能連這個區域網路")
    }
    var lanAccept: String { self("Accept", "接受", "承諾", "接受") }
    var lanDecline: String { self("Decline", "拒绝", "拒否", "拒絕") }
    func lanApplicationRow(user: String, name: String) -> String {
        self("@\(user) asked to join “\(name)”", "@\(user) 申请加入「\(name)」", "@\(user) さんが「\(name)」への参加を申請しています", "@\(user) 申請加入「\(name)」")
    }
    var lanApplicationSub: String { self("Used the join code", "用申请码申请", "参加コードで申請", "用申請碼申請") }
    var lanApprove: String { self("Approve", "批准", "承認", "批准") }
    var lanReject: String { self("Reject", "拒绝", "拒否", "拒絕") }

    var lanOwnedHeader: String { self("My LANs", "我建的局域网", "自分の LAN", "我建立的區域網路") }
    var lanOwnedSub: String {
        self("Hosted by this computer; several can run at once", "由这台电脑托管，可以同时开好几个", "このコンピュータでホストします。複数同時に動かせます", "由這台電腦託管，可以同時開好幾個")
    }
    var lanJoinedHeader: String { self("LANs I joined", "我加入的局域网", "参加している LAN", "我加入的區域網路") }
    var lanJoinedSub: String {
        self("Join them from a handheld; this computer stays out", "用掌机连，电脑不连进去", "ハンドヘルドから接続します。このコンピュータは参加しません", "用掌機連線，電腦不連進去")
    }

    var lanHosting: String { self("Hosting", "托管中", "ホスト中", "託管中") }
    func lanDevicesOnline(_ n: Int) -> String {
        self("\(plural(n, "device", "devices")) online", "\(n) 台设备在线", "\(n) 台がオンライン", "\(n) 台裝置在線上")
    }
    var lanStarting: String { self("Starting…", "正在启动…", "起動中…", "正在啟動…") }
    var lanStopping: String { self("Stopping…", "正在停止…", "停止中…", "正在停止…") }
    var lanNotHosted: String { self("Not hosted", "未托管", "ホストしていません", "未託管") }
    var lanHostedElsewhere: String { self("Hosted on another computer", "在另一台电脑上托管", "別のコンピュータでホスト中", "在另一台電腦上託管") }
    func lanMemberCount(_ n: Int) -> String { self(plural(n, "member", "members"), "\(n) 位成员", "メンバー \(n) 人", "\(n) 位成員") }
    func lanRequestCount(_ n: Int) -> String { self(plural(n, "request", "requests"), "\(n) 个申请", "申請 \(n) 件", "\(n) 個申請") }
    var lanStatusPage: String { self("Status Page", "状态页", "状態ページ", "狀態頁") }
    var lanMembers: String { self("Members", "成员", "メンバー", "成員") }
    var lanSettings: String { self("LAN Settings…", "局域网设置…", "LAN の設定…", "區域網路設定…") }
    var lanDelete: String { self("Delete LAN", "删除局域网", "LAN を削除", "刪除區域網路") }
    var lanMore: String { self("More", "更多", "その他", "更多") }
    func lanHostToggle(_ name: String) -> String { self("Host “\(name)”", "托管「\(name)」", "「\(name)」をホスト", "託管「\(name)」") }

    var lanFailConflict: String { self("Another computer is hosting it", "另一台电脑正在托管它", "別のコンピュータがホストしています", "另一台電腦正在託管它") }
    func lanFailPort(_ port: Int) -> String {
        self("Port \(port) is used by another program", "端口 \(port) 被别的程序占用", "ポート \(port) が別のプログラムで使われています", "連接埠 \(port) 被其他程式佔用")
    }
    var lanFailTun: String { self("Couldn't create the virtual network adapter", "建不了虚拟网卡", "仮想ネットワークアダプタを作成できません", "無法建立虛擬網卡") }
    var lanFailAuth: String {
        self("Your sign-in expired; sign in again", "登录已失效，请重新登录", "サインインの有効期限が切れました。もう一度サインインしてください", "登入已失效，請重新登入")
    }
    var lanFailNotFound: String { self("This LAN no longer exists", "这个局域网已经不存在", "この LAN はもう存在しません", "這個區域網路已不存在") }
    var lanFailNetwork: String { self("Can't reach gizlet.io", "连不上 gizlet.io", "gizlet.io に接続できません", "連不上 gizlet.io") }
    func lanFailGeneric(_ message: String) -> String {
        self("Couldn't start: \(message)", "启动失败：\(message)", "起動できません：\(message)", "啟動失敗：\(message)")
    }
    var lanEndedTakenOver: String {
        self("Another computer took over hosting", "改在另一台电脑上托管了", "別のコンピュータがホストを引き継ぎました", "改在另一台電腦上託管了")
    }
    var lanEndedDeleted: String { self("This LAN was deleted", "这个局域网已经被删除", "この LAN は削除されました", "這個區域網路已被刪除") }
    var lanNoFreeSubnet: String {
        self("No free 10.199.x.0/24 subnet is left on this computer", "这台电脑上没有空闲的 10.199.x.0/24 网段了",
             "このコンピュータには空いている 10.199.x.0/24 サブネットがありません", "這台電腦上沒有空閒的 10.199.x.0/24 網段了")
    }

    var lanOnline: String { self("Online", "在线", "オンライン", "在線") }
    var lanOffline: String { self("Offline", "离线", "オフライン", "離線") }
    func lanCreatedBy(_ owner: String) -> String { self("Created by @\(owner)", "@\(owner) 建的", "@\(owner) さんが作成", "@\(owner) 建立的") }
    func lanRequested(_ owner: String) -> String {
        self("Requested · waiting for @\(owner)", "已申请 · 等 @\(owner) 批准", "申請済み · @\(owner) さんの承認待ち", "已申請 · 等 @\(owner) 批准")
    }
    var lanLeave: String { self("Leave", "退出", "退出", "退出") }
    var lanWithdraw: String { self("Withdraw", "撤回申请", "申請を取り消す", "撤回申請") }
    var lanEmptyOwned: String {
        self("No LANs yet. Choose New LAN to create one.", "还没有局域网。点「新建局域网」建一个。",
             "まだ LAN がありません。「新しい LAN」で作成してください。", "還沒有區域網路。點「新增區域網路」建立一個。")
    }
    var lanEmptyJoined: String {
        self("You haven't joined anyone's LAN. Enter a join code at the top to ask.", "还没有加入别人的局域网。拿到申请码后在上方输入。",
             "他の人の LAN には参加していません。参加コードを上で入力してください。", "還沒有加入別人的區域網路。拿到申請碼後在上方輸入。")
    }

    func lanTakeoverTitle(_ name: String) -> String {
        self("“\(name)” is hosted on another computer", "「\(name)」正在另一台电脑上托管", "「\(name)」は別のコンピュータでホスト中です", "「\(name)」正在另一台電腦上託管")
    }
    var lanTakeoverBody: String {
        self("If this computer takes over, the other one stops hosting and connected handhelds reconnect here.",
             "改在这台电脑上托管后，那台电脑停止托管，连着的掌机断开后重新连到这台电脑。",
             "このコンピュータでホストすると、もう一方はホストを停止し、接続中のハンドヘルドはこちらに接続し直します。",
             "改在這台電腦上託管後，那台電腦停止託管，連著的掌機斷開後重新連到這台電腦。")
    }
    var lanTakeoverConfirm: String { self("Host on This Computer", "在这台电脑上托管", "このコンピュータでホスト", "在這台電腦上託管") }
    var lanCancel: String { self("Cancel", "取消", "キャンセル", "取消") }

    var lanNewBody: String {
        self("After creating it, turn on hosting so members' handhelds can join.", "建好后打开它的托管开关，成员的掌机就能连进来。",
             "作成したらホストをオンにすると、メンバーのハンドヘルドが接続できます。", "建立後開啟它的託管開關，成員的掌機就能連進來。")
    }
    var lanName: String { self("Name", "名称", "名前", "名稱") }
    var lanCreate: String { self("Create", "新建", "作成", "建立") }
    var lanBadName: String { self("Use 1 to 48 characters", "名称 1 到 48 个字", "1〜48 文字で入力してください", "名稱 1 到 48 個字") }
    var lanTooMany: String {
        self("Each account can create up to 16 LANs", "每个账号最多建 16 个局域网", "1 アカウントで作成できる LAN は 16 個までです", "每個帳號最多建立 16 個區域網路")
    }
    func lanSettingsTitle(_ name: String) -> String { self("“\(name)” Settings", "「\(name)」设置", "「\(name)」の設定", "「\(name)」設定") }
    var lanMaxDevices: String { self("Devices online at once (2–253)", "最多同时在线设备（2–253）", "同時接続できる端末数（2〜253）", "最多同時在線裝置（2–253）") }
    var lanBadMaxDevices: String { self("Enter a number from 2 to 253", "设备数在 2 到 253 之间", "2〜253 の数を入力してください", "裝置數在 2 到 253 之間") }
    var lanSave: String { self("Save", "保存", "保存", "儲存") }
    func lanDeleteTitle(_ name: String) -> String { self("Delete “\(name)”?", "删除「\(name)」？", "「\(name)」を削除しますか？", "刪除「\(name)」？") }
    var lanDeleteBody: String {
        self("Its members are removed too, and no one's handhelds can join it anymore.", "删除后成员关系一起删掉，所有人的掌机都连不进来了。",
             "メンバーも削除され、誰のハンドヘルドも接続できなくなります。", "刪除後成員關係一併刪除，所有人的掌機都連不進來了。")
    }
    var lanDeleteConfirm: String { self("Delete", "删除", "削除", "刪除") }

    func lanMembersTitle(_ name: String) -> String { self("\(name) · Members", "\(name) · 成员", "\(name) · メンバー", "\(name) · 成員") }
    func lanMembersSub(members: Int, maxDevices: Int) -> String {
        self("\(plural(members, "member", "members")) · up to \(maxDevices) devices online at once", "\(members) 位成员 · 最多 \(maxDevices) 台设备同时在线",
             "メンバー \(members) 人 · 同時接続は最大 \(maxDevices) 台", "\(members) 位成員 · 最多 \(maxDevices) 台裝置同時在線")
    }
    var lanJoinCode: String { self("Join code", "申请码", "参加コード", "申請碼") }
    var lanCopy: String { self("Copy", "复制", "コピー", "複製") }
    var lanReset: String { self("Reset", "重置", "リセット", "重設") }
    var lanAcceptApplies: String {
        self("Let people ask to join with the join code", "允许别人用申请码申请加入", "参加コードでの参加申請を受け付ける", "允許別人用申請碼申請加入")
    }
    var lanInvitePlaceholder: String { self("@handle", "@用户名", "@ハンドル", "@使用者名稱") }
    var lanInvite: String { self("Invite", "邀请", "招待", "邀請") }
    var lanTagOwner: String { self("Owner", "创建者", "作成者", "建立者") }
    var lanTagMember: String { self("Member", "成员", "メンバー", "成員") }
    var lanTagApplied: String { self("Asked to join", "申请加入", "参加申請", "申請加入") }
    var lanTagInvited: String { self("Invited, waiting", "已邀请，等对方接受", "招待済み・承諾待ち", "已邀請，等對方接受") }
    var lanTagKicked: String { self("Removed", "已踢出", "削除済み", "已踢出") }
    var lanKick: String { self("Remove", "踢出", "削除", "踢出") }
    var lanRevokeInvite: String { self("Cancel Invite", "撤回邀请", "招待を取り消す", "撤回邀請") }
    var lanReinvite: String { self("Invite Again", "重新邀请", "再招待", "重新邀請") }
    var lanDeviceOnline: String { self("Device online", "设备在线", "端末オンライン", "裝置在線上") }
    var lanKickNote: String {
        self("Removing someone disconnects all their devices within 45 seconds.", "踢出后，这个账号的所有设备最多 45 秒内断开。",
             "削除すると、そのアカウントのすべての端末が 45 秒以内に切断されます。", "踢出後，這個帳號的所有裝置最多 45 秒內斷線。")
    }
    var lanDone: String { self("Done", "完成", "完了", "完成") }
    func lanKickTitle(_ handle: String) -> String { self("Remove @\(handle)?", "踢出 @\(handle)？", "@\(handle) さんを削除しますか？", "踢出 @\(handle)？") }
    func lanLeaveTitle(_ name: String) -> String { self("Leave “\(name)”?", "退出「\(name)」？", "「\(name)」から退出しますか？", "退出「\(name)」？") }
    var lanLeaveBody: String {
        self("Your handhelds can't join it after you leave. To come back, ask again or wait for an invite.",
             "退出后，你的掌机连不进这个局域网；想再加入，要重新申请或等对方邀请。",
             "退出するとハンドヘルドから接続できなくなります。戻るには再度申請するか招待を待ってください。",
             "退出後，你的掌機連不進這個區域網路；想再加入，要重新申請或等對方邀請。")
    }

    var lanErrJoinNotFound: String { self("No LAN uses that join code", "没有这个申请码对应的局域网", "その参加コードの LAN はありません", "沒有這個申請碼對應的區域網路") }
    var lanErrKicked: String { self("You were removed from this LAN", "你被这个局域网移出了", "この LAN から削除されています", "你被這個區域網路移出了") }
    var lanErrAppliesClosed: String { self("This LAN isn't taking requests", "这个局域网现在不接受申请", "この LAN は参加申請を受け付けていません", "這個區域網路現在不接受申請") }
    var lanErrAlreadyMember: String { self("You're already a member", "你已经是成员了", "すでにメンバーです", "你已經是成員了") }
    var lanErrAlreadyPending: String { self("Your request is waiting for approval", "你的申请还在等批准", "申請は承認待ちです", "你的申請還在等批准") }
    var lanErrBadJoinCode: String { self("Check the join code", "申请码格式不对", "参加コードを確認してください", "申請碼格式不對") }
    var lanErrUserNotFound: String { self("No account has that handle", "没有这个用户名的账号", "そのハンドルのアカウントはありません", "沒有這個使用者名稱的帳號") }
    var lanErrChanged: String {
        self("This just changed, so nothing was done. Check it again.", "刚刚有了变化，这次没有改动。请再确认一下。",
             "ちょうど状態が変わったため、何も変更していません。もう一度確認してください。", "剛剛有了變化，這次沒有變更。請再確認一下。")
    }
    var lanErrAlreadyInvited: String { self("Already invited; waiting for them", "已经邀请过了，等对方接受", "招待済みです。承諾を待っています", "已經邀請過了，等對方接受") }
    var lanErrSelfInvite: String { self("You can't invite yourself", "不能邀请自己", "自分は招待できません", "不能邀請自己") }
    var lanErrBadHandle: String { self("Check the handle", "用户名格式不对", "ハンドルを確認してください", "使用者名稱格式不對") }
    func lanApplied(_ name: String) -> String {
        self("Asked to join “\(name)”; waiting for approval", "已申请加入「\(name)」，等对方批准", "「\(name)」に参加を申請しました。承認を待っています", "已申請加入「\(name)」，等對方批准")
    }
    func lanJoined(_ name: String) -> String { self("Joined “\(name)”", "已加入「\(name)」", "「\(name)」に参加しました", "已加入「\(name)」") }
    var lanSignedOut: String {
        self("Sign in to Gizlet to manage and host LANs.", "登录 Gizlet 后才能管理和托管局域网。", "LAN の管理とホストには Gizlet へのサインインが必要です。", "登入 Gizlet 後才能管理和託管區域網路。")
    }
    var lanSignIn: String { self("Sign In…", "登录…", "サインイン…", "登入…") }
    var lanCantLoad: String { self("Can't load your LANs", "读不到你的局域网", "LAN を読み込めません", "讀不到你的區域網路") }
    var lanTryAgain: String { self("Try Again", "重试", "再試行", "重試") }

    // The background service that hosts (LaunchDaemon `io.gizlet.lan`).
    var lanServiceTitle: String {
        self("Turn on the background service to host LANs", "打开后台服务才能托管局域网", "LAN をホストするにはバックグラウンドサービスをオンにしてください", "開啟背景服務才能託管區域網路")
    }
    var lanServiceBody: String {
        self("Hosting runs in Gizlet's background service (io.gizlet.lan), which creates one virtual network adapter per hosted LAN. Managing LANs works without it.",
             "托管由 Gizlet 的后台服务（io.gizlet.lan）来跑，每托管一个局域网就建一块虚拟网卡。管理局域网不需要它。",
             "ホストは Gizlet のバックグラウンドサービス（io.gizlet.lan）が行い、ホストする LAN ごとに仮想ネットワークアダプタを作成します。LAN の管理にはサービスは不要です。",
             "託管由 Gizlet 的背景服務（io.gizlet.lan）來跑，每託管一個區域網路就建立一塊虛擬網卡。管理區域網路不需要它。")
    }
    var lanServiceOutdated: String {
        self("The background service is from an older Gizlet and must restart before it can host.", "后台服务还是旧版 Gizlet 的，要重启后才能托管。",
             "バックグラウンドサービスが古い Gizlet のものです。ホストするには再起動が必要です。", "背景服務還是舊版 Gizlet 的，要重新啟動後才能託管。")
    }
    var lanServiceApproval: String {
        self("Allow Gizlet in System Settings › General › Login Items, then come back.", "请在“系统设置 › 通用 › 登录项”里允许 Gizlet，然后回到这里。",
             "「システム設定 › 一般 › ログイン項目」で Gizlet を許可してから戻ってください。", "請在「系統設定 › 一般 › 登入項目」裡允許 Gizlet，然後回到這裡。")
    }
    var lanServiceEnable: String { self("Turn On Background Service", "打开后台服务", "バックグラウンドサービスをオン", "開啟背景服務") }
    var lanServiceRestart: String { self("Restart Background Service", "重启后台服务", "バックグラウンドサービスを再起動", "重新啟動背景服務") }
    var lanServiceOpenSettings: String { self("Open Login Items", "打开“登录项”", "ログイン項目を開く", "開啟「登入項目」") }
    var lanServiceCheck: String { self("Check Again", "重新检测", "再確認", "重新檢查") }
    var lanServiceUnavailable: String {
        self("The background service isn't answering", "后台服务没有响应", "バックグラウンドサービスが応答しません", "背景服務沒有回應")
    }
}
