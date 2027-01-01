import AppKit
import GizletCore
import SwiftUI
import UniformTypeIdentifiers

/// The TF Card page: the card list, an opened card's apps and files, a new
/// card with favorite apps, and the steps of a write.
struct CardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        @Bindable var card = model.cardModel!
        Group {
            switch card.phase {
            case .running(let run):
                CardRunView(run: run)
            case .done(let done):
                CardDoneView(done: done)
            default:
                if card.session != nil {
                    CardSessionView()
                } else if card.mode == .erase {
                    CardEraseView()
                } else {
                    CardPickView()
                }
            }
        }
        .navigationTitle(Page.card.title(l))
        .task {
            model.flashModel.start()
            model.handheldModel.refresh()
        }
        // Each alert has a view of its own, and none uses the older Alert API,
        // so one can never keep another from presenting.
        .background { CardConfirmationAlert() }
        .background { CardServiceAlert() }
        .background { CardNoticeAlert() }
    }
}

/// Asks to confirm Erase and Write or Update System for the card `confirming` names.
/// Its buttons act on the confirmation presented, never on `confirming`, which
/// dismissing the alert clears before an action runs.
struct CardConfirmationAlert: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        @Bindable var card = model.cardModel!
        Color.clear
            .alert(confirmTitle, isPresented: Binding(get: { card.confirming != nil }, set: { if !$0 { card.confirming = nil } }), presenting: card.confirming) { confirmation in
                let disk = confirmation.disk
                if disk.isUnusuallyLarge {
                    TextField(disk.bsdName, text: $card.typedName)
                }
                if case .updateSystem = confirmation {
                    Button(l("Update System", "更新系统", "システムを更新", "更新系統")) { Task { await card.confirm(confirmation) } }
                        .disabled(disk.isUnusuallyLarge && card.typedName != disk.bsdName)
                } else {
                    Button(l("Erase and Write", "清空并写入", "消去して書き込む", "清空並寫入"), role: .destructive) { Task { await card.confirm(confirmation) } }
                        .disabled(disk.isUnusuallyLarge && card.typedName != disk.bsdName)
                }
                Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) {
                    model.log.record("Card: the confirmation for \(disk.bsdName) was cancelled.")
                    card.confirming = nil
                }
            } message: { confirmation in
                Text(confirmMessage(confirmation))
            }
    }

    private var confirmTitle: String {
        let card = model.cardModel!
        let name = card.confirming?.disk.displayName ?? ""
        if case .updateSystem = card.confirming {
            return l("Update the system of “\(name)”?", "更新「\(name)」的系统？", "「\(name)」のシステムを更新しますか？", "更新「\(name)」的系統？")
        }
        return l("Erase \(name)?", "清空\(name)？", "\(name)を消去しますか？", "清空\(name)？")
    }

    private func confirmMessage(_ confirmation: CardModel.Confirmation) -> String {
        Self.message(for: confirmation, card: model.cardModel!, flash: model.flashModel!, l: l)
    }

    @MainActor
    static func message(for confirmation: CardModel.Confirmation, card: CardModel, flash: FlashModel, l: Localizer) -> String {
        let disk = confirmation.disk
        let volumes = disk.volumeNames.isEmpty ? "" : l(" (\(disk.volumeNames.joined(separator: ", ")))", "（\(disk.volumeNames.joined(separator: "、"))）", "（\(disk.volumeNames.joined(separator: ", "))）", "（\(disk.volumeNames.joined(separator: "、"))）")
        var text: String
        switch confirmation {
        case .updateSystem:
            let sourceTag = card.systemSource(for: disk)?.tag
            let tag = sourceTag ?? ""
            let board = card.systemBoard(for: disk)?.displayName
            let effectiveChannel = card.effectiveTargetChannel(for: disk)
            let startBoard = card.selectedUpdateBoardDisplayName(l)
            let trackTag = effectiveChannel == .dev ? "\(effectiveChannel.name(l)) \(tag)" : tag
            var osLabel = board.map { l("Gizlet OS (\($0)) \(trackTag)", "质子 OS（\($0)）\(trackTag)", "Gizlet OS (\($0)) \(trackTag)", "質子 OS（\($0)）\(trackTag)") }
                ?? l("Gizlet OS \(trackTag)", "质子 OS \(trackTag)", "Gizlet OS \(trackTag)", "質子 OS \(trackTag)")
            if let startBoard {
                osLabel += " · \(startBoard)"
            }
            text = l("Writes \(osLabel) to \(disk.bsdName), \(l.bytes(disk.size))\(volumes). Installed apps, profiles, saves, Wi-Fi networks and settings are kept. macOS asks for an administrator password to open it.",
                     "把\(osLabel)写入 \(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)，保留已安装的应用、用户、存档、Wi-Fi 网络和设置。打开卡时 macOS 会要求输入管理员密码。",
                     "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)に \(osLabel) を書き込みます。インストール済みのアプリ、プロフィール、セーブデータ、Wi-Fiネットワーク、設定は保持されます。カードを開くときに macOS が管理者パスワードを求めます。",
                     "把\(osLabel)寫入 \(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)，保留已安裝的應用、使用者、存檔、Wi-Fi 網路和設定。打開卡時 macOS 會要求輸入管理員密碼。")
            if let switched = card.channelSwitch(for: disk) {
                let toName = switched.to.name(l)
                text += l("\n\nThe handheld's system update channel will also switch to \(toName) at its next start.",
                          "\n\n掌机下次开机时，系统更新通道也会同步切换为\(toName)。",
                          "\n\n次回起動時に携帯機のシステム更新チャンネルも\(toName)へ切り替わります。",
                          "\n\n掌機下次開機時，系統更新通道也會同步切換為\(toName)。")
            } else if effectiveChannel == .dev {
                text += l("\n\nThis is a Dev build for early testing. The handheld's system update channel will follow Dev at its next start.",
                          "\n\n这是用于提前测试的开发版镜像。掌机下次开机时，系统更新通道将跟随开发版。",
                          "\n\nこれは先行テスト向けの開発版です。次回起動時に携帯機のシステム更新チャンネルは開発版になります。",
                          "\n\n這是用於提前測試的開發版映像檔。掌機下次開機時，系統更新通道將跟隨開發版。")
            } else if flash.selectedChannel == .dev, let tag = sourceTag {
                text += l("\n\nDev currently matches the latest Stable release (\(tag)). To follow future Dev builds, switch the system update channel to Dev in handheld Settings.",
                          "\n\n开发版当前与最新稳定版一致（\(tag)）。如需跟随后续开发版，请在掌机设置中将系统更新通道切为开发版。",
                          "\n\n開発版は現在最新の安定版（\(tag)）と同一です。今後の開発版を追うには、携帯機の設定でシステム更新チャンネルを開発版へ切り替えてください。",
                          "\n\n開發版目前與最新穩定版一致（\(tag)）。如需跟隨後續開發版，請在掌機設定中將系統更新通道切為開發版。")
            }
            if let mismatch = card.memoryVariantMismatch(for: disk) {
                text += l("\n\nWarning: This card currently uses \(mismatch.card.displayName), while the selected image is \(mismatch.target.displayName). Writing the wrong memory variant will prevent the handheld from booting.",
                          "\n\n注意：这张卡当前为 \(mismatch.card.displayName)，所选镜像为 \(mismatch.target.displayName)。写入错误的内存版本会导致掌机无法开机。",
                          "\n\n注意：このカードは現在 \(mismatch.card.displayName) ですが、選択されたイメージは \(mismatch.target.displayName) です。メモリ仕様が異なるイメージを書き込むと携帯機が起動しません。",
                          "\n\n注意：這張卡目前為 \(mismatch.card.displayName)，所選映像檔為 \(mismatch.target.displayName)。寫入錯誤的記憶體版本會導致掌機無法開機。")
            }
        case .erase:
            text = l("Everything on \(disk.bsdName), \(l.bytes(disk.size))\(volumes), is erased and cannot be recovered. macOS asks for an administrator password to write it.",
                     "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)上的所有数据都会被清除，无法恢复。写入时 macOS 会要求输入管理员密码。", "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)のデータはすべて消去され、復元できません。書き込み時にmacOSが管理者パスワードを求めます。", "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)上的所有資料都會被清除，無法恢復。寫入時 macOS 會要求輸入管理員密碼。")
            if case .cached(let board) = flash.source, flash.selectedChannel == .dev,
               let tag = flash.installedImage(for: board, channel: .dev)?.releaseTag {
                let chip = board.displayName
                if OSReleaseVersion(tag)?.isDev == true {
                    text += l("\n\nWrites Gizlet OS (\(chip)) Dev \(tag). The handheld will follow the Dev update channel until switched back to Stable.",
                              "\n\n将写入质子 OS（\(chip)）开发版 \(tag)。开机后掌机将默认跟随开发版更新通道，可随时在设置中切回稳定版。",
                              "\n\nGizlet OS (\(chip)) 開発版 \(tag) を書き込みます。起動後、携帯機は開発版チャンネルに従います（設定から安定版へ戻せます）。",
                              "\n\n將寫入質子 OS（\(chip)）開發版 \(tag)。開機後掌機將預設跟隨開發版更新通道，可隨時在設定中切回穩定版。")
                } else {
                    text += l("\n\nDev currently matches the latest Stable release (\(tag)). Writes Gizlet OS (\(chip)) \(tag); to follow future Dev builds, switch the system update channel to Dev in handheld Settings.",
                              "\n\n开发版当前与最新稳定版一致（\(tag)）。将写入质子 OS（\(chip)）\(tag)；如需跟随后续开发版，请在掌机设置中将系统更新通道切为开发版。",
                              "\n\n開発版は現在最新の安定版（\(tag)）と同一です。Gizlet OS (\(chip)) \(tag) を書き込みます。今後の開発版を追うには携帯機の設定で開発版へ切り替えてください。",
                              "\n\n開發版目前與最新穩定版一致（\(tag)）。將寫入質子 OS（\(chip)）\(tag)；如需跟隨後續開發版，請在掌機設定中將系統更新通道切為開發版。")
                }
            }
            if disk.volumeNames.contains("ROMS") {
                text += l("\n\nThis looks like a stock ArkOS card; its games will be lost.", "\n\n这看起来是原厂 ArkOS 卡，上面的游戏会全部丢失。", "\n\n出荷時のArkOSカードと思われます。保存されているゲームは失われます。", "\n\n這看起來是原廠 ArkOS 卡，上面的遊戲會全部丟失。")
            }
        }
        if disk.isUnusuallyLarge {
            text += l("\n\nThis disk is over 256 GB, which a TF card rarely is. Type \(disk.bsdName) to confirm.",
                      "\n\n这个磁盘超过 256 GB，TF 卡很少这么大。请输入 \(disk.bsdName) 以确认。", "\n\nこのディスクは256 GBを超えています。TFカードとしては大きいため、確認のため「\(disk.bsdName)」と入力してください。", "\n\n這個磁碟超過 256 GB，TF 卡很少這麼大。請輸入 \(disk.bsdName) 以確認。")
        }
        return text
    }
}

/// Asks to confirm a service: on an older system it runs as root; on a newer one,
/// as its own user with the capabilities it declares.
struct CardServiceAlert: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let card = model.cardModel!
        Color.clear
            .alert(l("Install the service “\(card.serviceRequest?.name ?? "")”?", "安装服务「\(card.serviceRequest?.name ?? "")」？", "サービス「\(card.serviceRequest?.name ?? "")」をインストールしますか？", "安裝服務「\(card.serviceRequest?.name ?? "")」？"),
                   isPresented: Binding(get: { card.serviceRequest != nil }, set: { if !$0 { card.serviceRequest = nil } }), presenting: card.serviceRequest) { request in
                Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) { card.serviceRequest = nil }
                Button(l("Add to Changes", "加入更改", "変更に追加", "加入更改")) { card.confirmService(request) }
            } message: { request in
                Text(request.message(l))
            }
    }
}

/// The card page's notices: why something could not be done.
struct CardNoticeAlert: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let card = model.cardModel!
        Color.clear
            .alert(card.notice?.title ?? "", isPresented: Binding(get: { card.notice != nil }, set: { if !$0 { card.notice = nil } }), presenting: card.notice) { _ in
                Button(l("OK", "好", "OK", "好"), role: .cancel) { card.notice = nil }
            } message: { notice in
                Text(notice.message)
            }
    }
}

// MARK: Shared pieces

/// A message in the page with the action that clears it.
struct CardFailure: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        if case .failed(let message) = model.cardModel.phase {
            HStack(alignment: .top, spacing: 10) {
                Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).textSelection(.enabled)
                Spacer()
                Button(l("OK", "好", "OK", "好")) { model.cardModel.dismissResult() }
            }
        }
    }
}

/// Shown while the card is closed: the helper marks the data partition valid and checks it.
struct CardClosingLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        if model.cardModel.isClosing {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l("Checking and closing the card…", "正在检查并关闭这张卡…", "カードを確認して閉じています…", "正在檢查並關閉這張卡…")).foregroundStyle(.secondary)
            }
        }
    }
}

/// A small colored tag: "Gizlet OS card", "Will install", "Downloaded".
struct CardTag: View {
    var text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}

/// A change's tag and its Undo. A change not written yet keeps its own colour;
/// a service or system update already on the card, waiting for the handheld's
/// next start, is blue; an app change an earlier version left on the card,
/// which this Mac does at the next write, is purple.
struct CardChangeControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let change: CardChange
    var disabled: Bool

    var body: some View {
        let card = model.cardModel!
        let tag = card.tag(for: change)
        CardTag(text: cardChangeText(tag, l), color: cardChangeColor(tag))
        Button(l("Undo", "撤销", "取り消す", "復原")) { card.undo(change.key) }
            .disabled(disabled)
            .help(undoHelp(tag.state, l))
    }
}

/// What a change's tag says.
func cardChangeText(_ tag: CardChangeTag, _ l: Localizer) -> String {
    switch (tag.state, tag.action) {
    case (.onCard, .install):
        return l("On the card · installs at next start", "已写入卡 · 下次开机安装", "カードに書き込み済み · 次回起動時にインストール", "已寫入卡 · 下次開機安裝")
    case (.onCard, .update(let version)):
        return l("On the card · updates to \(version) at next start", "已写入卡 · 下次开机更新到 \(version)", "カードに書き込み済み · 次回起動時に \(version) に更新", "已寫入卡 · 下次開機更新到 \(version)")
    case (.onCard, .uninstall):
        return l("On the card · uninstalls at next start", "已写入卡 · 下次开机卸载", "カードに書き込み済み · 次回起動時にアンインストール", "已寫入卡 · 下次開機解除安裝")
    case (.onCard, .assetAdd(let slot)):
        return l("On the card · adds \(slot) at next start", "已写入卡 · 下次开机添加 \(slot)", "カードに書き込み済み · 次回起動時に \(slot) を追加", "已寫入卡 · 下次開機新增 \(slot)")
    case (.onCard, .assetRemove(let slot)):
        return l("On the card · removes \(slot) at next start", "已写入卡 · 下次开机移除 \(slot)", "カードに書き込み済み · 次回起動時に \(slot) を削除", "已寫入卡 · 下次開機移除 \(slot)")
    case (.onCard, .system):
        return l("On the card · updates the system at next start", "已写入卡 · 下次开机更新系统", "カードに書き込み済み · 次回起動時にシステムを更新", "已寫入卡 · 下次開機更新系統")
    case (.inInbox, .install):
        return l("Not installed yet · waiting on the card", "尚未安装 · 在卡上等待", "未インストール · カードで待機中", "尚未安裝 · 在卡上等待")
    case (.inInbox, .update(let version)):
        return l("Not updated to \(version) yet · waiting on the card", "尚未更新到 \(version) · 在卡上等待", "\(version) への更新はまだ · カードで待機中", "尚未更新到 \(version) · 在卡上等待")
    case (.inInbox, .uninstall):
        return l("Not uninstalled yet · waiting on the card", "尚未卸载 · 在卡上等待", "未アンインストール · カードで待機中", "尚未解除安裝 · 在卡上等待")
    case (.inInbox, .assetAdd(let slot)):
        return l("\(slot) not added yet · waiting on the card", "\(slot) 尚未添加 · 在卡上等待", "\(slot) 未追加 · カードで待機中", "\(slot) 尚未新增 · 在卡上等待")
    case (.inInbox, .assetRemove(let slot)):
        return l("\(slot) not removed yet · waiting on the card", "\(slot) 尚未移除 · 在卡上等待", "\(slot) 未削除 · カードで待機中", "\(slot) 尚未移除 · 在卡上等待")
    case (_, .install): return l("Will install", "将安装", "インストール予定", "將安裝")
    case (_, .update(let version)): return l("Will update to \(version)", "将更新到 \(version)", "\(version) に更新予定", "將更新到 \(version)")
    case (_, .uninstall): return l("Will uninstall", "将卸载", "アンインストール予定", "將解除安裝")
    case (_, .assetAdd): return l("Will add DLC", "将添加扩展包", "DLC を追加予定", "將新增擴充包")
    case (_, .assetRemove): return l("Will remove DLC", "将移除扩展包", "DLC を削除予定", "將移除擴充包")
    case (_, .system): return l("Will update the system", "将更新系统", "システムを更新予定", "將更新系統")
    }
}

func cardChangeColor(_ tag: CardChangeTag) -> Color {
    switch (tag.state, tag.action) {
    case (.onCard, _): .blue
    case (.inInbox, _): .purple
    case (.edit, .install), (.edit, .assetAdd): .green
    case (.edit, .update), (.edit, .system): .orange
    case (.edit, .uninstall), (.edit, .assetRemove): .red
    }
}

/// The help of Undo on a change already on the card.
func undoHelp(_ state: CardChangeTag.State, _ l: Localizer) -> String {
    switch state {
    case .edit:
        return ""
    case .onCard:
        return l("This change is on the card already. Undo takes it off the card when you Write Changes.",
                 "这项更改已经写入卡里。撤销后，点「写入更改」时会把它从卡上撤下。",
                 "この変更はすでにカードに書き込まれています。取り消すと、「変更を書き込む」でカードから取り下げます。",
                 "這項更改已經寫入卡裡。復原後，點「寫入更改」時會把它從卡上撤下。")
    case .inInbox:
        return l("An earlier version left this change on the card for the handheld. Install Now or Write Changes does it on the card at once; Undo drops it instead.",
                 "这项更改是旧版本留在卡上、交给掌机执行的。「立即安装」或「写入更改」会直接在卡上完成它；撤销则会丢弃它。",
                 "この変更は以前のバージョンが携帯機のためにカードに残したものです。「今すぐインストール」か「変更を書き込む」でカード上ですぐに実行します。取り消すと破棄します。",
                 "這項更改是舊版本留在卡上、交給掌機執行的。「立即安裝」或「寫入更改」會直接在卡上完成它；復原則會捨棄它。")
    }
}

/// The cards in the reader, each marked as a Gizlet OS card or another card.
struct CardList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    /// Optional read-only Boot Logs callback for removable cards that cannot be written (e.g. write-protected).
    var onInspectBootLogs: ((DiskInfo) -> Void)? = nil

    var body: some View {
        let flash = model.flashModel!
        SwiftUI.Section {
            if flash.listedDisks.isEmpty {
                Label(l("Insert the handheld’s TF card, using a card reader if needed.", "请插入掌机的 TF 卡，必要时使用读卡器。", "携帯機のTFカードを挿入してください。必要に応じてカードリーダーを使ってください。", "請插入掌機的 TF 卡，必要時使用讀卡機。"), systemImage: "sdcard")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(flash.listedDisks) { disk in
                    let select = { if flash.problem(disk) == nil && !model.cardModel.isBusy { flash.selection = disk.bsdName } }
                    DiskRow(disk: disk, selected: flash.selection == disk.bsdName, onInspectBootLogs: onInspectBootLogs)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: select)
                        // The row is a button to VoiceOver and other assistive apps, so pressing it selects too.
                        .accessibilityAction(.default, select)
                }
            }
        } header: {
            Text(l("Cards", "卡片", "カード", "卡片"))
        } footer: {
            Text(l("The startup disk and internal disks are never listed as choices.", "启动磁盘和内置磁盘永远不会作为可选项。", "起動ディスクと内蔵ディスクは選択肢に表示されません。", "啟動磁碟和內置磁碟永遠不會作為可選項。")).foregroundStyle(.secondary)
        }
    }
}

struct DiskRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let disk: DiskInfo
    let selected: Bool
    var onInspectBootLogs: ((DiskInfo) -> Void)? = nil

    var body: some View {
        let flash = model.flashModel!
        let problem = flash.problem(disk)
        let showReadOnlyLogs = onInspectBootLogs != nil && problem != nil && flash.canInspectBootLogs(disk)
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(problem == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
                Image(systemName: disk.protocolName == "Secure Digital" ? "sdcard.fill" : "externaldrive.fill").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(disk.displayName) · \(l.bytes(disk.size))").font(.headline)
                    Text(details(problem)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if disk.isUnusuallyLarge, problem == nil {
                    Label(l("Over 256 GB", "超过 256 GB", "256 GB超", "超過 256 GB"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
                if model.cardModel.isGizletCard(disk) {
                    CardTag(text: l("Gizlet OS card", "质子 OS 卡", "Gizlet OS カード", "質子 OS 卡"), color: .accentColor)
                } else {
                    CardTag(text: l("Other card", "其他卡", "その他のカード", "其他卡"))
                }
            }
            .opacity(problem == nil ? 1 : 0.55)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)

            if showReadOnlyLogs, let onInspectBootLogs {
                Button(l("Diagnostic Logs…", "诊断日志…", "診断ログ…", "診斷日誌…")) {
                    onInspectBootLogs(disk)
                }
                .controlSize(.small)
                .disabled(model.cardModel.isBusy)
            }
        }
    }

    private func details(_ problem: String?) -> String {
        var parts = [disk.bsdName]
        if !disk.volumeNames.isEmpty {
            parts.append(l("volume “\(disk.volumeNames.joined(separator: ", "))”", "卷「\(disk.volumeNames.joined(separator: "、"))」", "ボリューム「\(disk.volumeNames.joined(separator: "、"))」", "卷「\(disk.volumeNames.joined(separator: "、"))」"))
        }
        if let problem { parts.append(l("cannot be written: \(problem)", "不可写入：\(problem)", "書き込み不可：\(problem)", "不可寫入：\(problem)")) }
        return parts.joined(separator: " · ")
    }
}

/// An app's icon from the Store record or the Mac install, else its initial.
struct GizletIcon: View {
    @Environment(AppModel.self) private var model
    var id: String
    var name: String
    var size: CGFloat = 30

    var body: some View {
        AppIcon(file: model.handheldModel.icon(of: id), name: name, color: model.handheldModel.records[id]?.color, size: size)
    }
}

// MARK: Choosing a card

/// Label for the write entry button on `CardPickView`: existing Gizlet OS cards contrast
/// "Erase and Write…" against "Update System…", while non-Gizlet cards and the empty state
/// offer "Write Gizlet OS…" so beginners know the next screen lets them choose chip, image
/// and start board before anything is erased.
func pickWriteActionTitle(isGizletCard: Bool, _ l: Localizer) -> String {
    if isGizletCard {
        return l("Erase and Write…", "清空并写入…", "消去して書き込む…", "清空並寫入…")
    }
    return l("Write Gizlet OS…", "写入质子 OS…", "Gizlet OS を書き込む…", "寫入質子 OS…")
}

/// Reassurance shown on `CardPickView` when a blank or non-Gizlet card is selected.
func pickNonGizletHint(_ l: Localizer) -> String {
    l("Not a Gizlet OS card. Choose Write Gizlet OS… to pick your handheld’s chip, OS image and start board; nothing is erased until you confirm.",
      "这不是质子 OS 卡。点「写入质子 OS…」选择掌机芯片、系统镜像和启动主板，确认前不会擦除卡片。",
      "Gizlet OS のカードではありません。「Gizlet OS を書き込む…」から携帯機のチップ、OS イメージ、起動ボードを選べます。確認するまで消去されません。",
      "這不是質子 OS 卡。點「寫入質子 OS…」選擇掌機晶片、系統映像檔和啟動主機板，確認前不會擦除卡片。")
}

struct CardPickView: View {
    private enum PickTarget {
        case none
        case gizlet(DiskInfo)
        case other(DiskInfo)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var bootLogsDisk: DiskInfo?

    var body: some View {
        let card = model.cardModel!
        let flash = model.flashModel!
        let disk = flash.selectedDisk.flatMap { flash.problem($0) == nil ? $0 : nil }
        let target: PickTarget = disk.map { card.isGizletCard($0) ? .gizlet($0) : .other($0) } ?? .none
        // Read-only Boot Logs inspection also works when a single write-protected removable card is inserted.
        let bootLogsTarget: DiskInfo? = disk ?? {
            let candidates = flash.listedDisks.filter { flash.canInspectBootLogs($0) }
            return candidates.count == 1 ? candidates[0] : nil
        }()
        let cardTaskKey: String = {
            guard let disk else { return "none" }
            let mount = disk.volumes.first(where: { $0.name == "GIZLETBOOT" })?.mountPoint?.path ?? ""
            return "\(disk.bsdName):\(disk.appearanceTime):\(disk.size):\(mount)"
        }()
        Form {
            CardList(onInspectBootLogs: { bootLogsDisk = $0 })
            if case .gizlet(let disk) = target {
                SwiftUI.Section(l("This Card", "这张卡", "このカード", "這張卡")) {
                    let preview = card.preview(disk)
                    LabeledContent(l("Handheld", "型号", "機種", "型號"), value: preview?.model ?? "—")
                    LabeledContent(l("Last started", "上次开机", "前回の起動", "上次開機"),
                                   value: preview?.lastBoot.map { $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(l.locale)) } ?? "—")
                    if let config = card.boardConfig(disk), config.supportsSelection {
                        let showAuto = (config.catalog?.supportsAuto ?? true) || config.selection == .auto
                        Picker(l("Start board", "启动主板", "起動ボード", "啟動主機板"), selection: Binding<BoardSelection>(
                            get: { config.selection },
                            set: { selection in Task { await card.setBoardSelection(selection, on: disk) } }
                        )) {
                            if showAuto {
                                Text(l("Auto-detect (recommended)", "自动识别（推荐）", "自動判定（推奨）", "自動偵測（推薦）"))
                                    .tag(BoardSelection.auto)
                            }
                            ForEach(card.boardChoices(for: config)) { choice in
                                Text(choice.label(l)).tag(choice.selection)
                            }
                        }
                        .disabled(card.isBusy || card.boardSelectionSaving || !disk.isWritable)
                        if let invalid = config.invalidToken {
                            let fallbackNote = (config.catalog?.supportsAuto ?? true)
                                ? l("dtbs/selection.txt had an unrecognized value (“\(invalid)”); U-Boot falls back to auto-detect. Pick an option to repair it.",
                                    "dtbs/selection.txt 中的内容无法识别（“\(invalid)”），开机时会回退到自动识别。重新选择即可修复。",
                                    "dtbs/selection.txt の内容（“\(invalid)”）が認識できないため自動判定にフォールバックします。選び直すと修復されます。",
                                    "dtbs/selection.txt 中的內容無法辨識（「\(invalid)」），開機時會回退到自動偵測。重新選擇即可修復。")
                                : l("dtbs/selection.txt had an unrecognized value (“\(invalid)”); U-Boot falls back to the default board. Pick an option to repair it.",
                                    "dtbs/selection.txt 中的内容无法识别（“\(invalid)”），开机时会回退到默认主板。重新选择即可修复。",
                                    "dtbs/selection.txt の内容（“\(invalid)”）が認識できないため既定のボードにフォールバックします。選び直すと修復されます。",
                                    "dtbs/selection.txt 中的內容無法辨識（「\(invalid)」），開機時會回退到預設主機板。重新選擇即可修復。")
                            Label(fallbackNote, systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text(l("Writes GIZLETBOOT/dtbs/selection.txt immediately without re-flashing or an administrator password.",
                                   "立即修改 GIZLETBOOT/dtbs/selection.txt，无需重刷卡，也无需管理员密码。",
                                   "再書き込みや管理者パスワードなしで GIZLETBOOT/dtbs/selection.txt をすぐ更新します。",
                                   "立即修改 GIZLETBOOT/dtbs/selection.txt，無需重刷卡，也無需管理員密碼。"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let error = card.boardSelectionError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                    Text(card.hasTool
                         ? l("Open it to see and change the apps on it. That asks for an administrator password once; it is not asked again until the card is ejected.",
                             "打开后可以查看和修改卡上的应用。需要输一次管理员密码，推出这张卡之前不会再问。",
                             "開くとカードのアプリを確認・変更できます。管理者パスワードを一度入力すれば、カードを取り出すまで再び求められません。",
                             "打開後可以查看和修改卡上的應用。需要輸一次管理員密碼，推出這張卡之前不會再問。")
                         : l("This build has no gizlet-card, so it can only write images to cards.", "这个版本没有带 gizlet-card，只能把镜像写入卡。", "このビルドには gizlet-card がないため、カードにイメージを書き込むことしかできません。", "這個版本沒有帶 gizlet-card，只能把映像檔寫入卡。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if card.showsPickSystemSection(for: disk) {
                    SwiftUI.Section(l("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS")) {
                        CardCachedBoardPicker()
                        CardChannelPicker()
                        if let mismatch = card.memoryVariantMismatch(for: disk) {
                            Label(l("This card currently uses \(mismatch.card.displayName), while \(mismatch.target.displayName) is selected. Writing the wrong memory variant will prevent the handheld from booting.",
                                    "这张卡当前为 \(mismatch.card.displayName)，但当前选中的是 \(mismatch.target.displayName)。写入错误的内存版本会导致掌机无法开机。",
                                    "このカードは現在 \(mismatch.card.displayName) ですが、\(mismatch.target.displayName) が選択されています。メモリ仕様が異なるイメージを書き込むと携帯機が起動しません。",
                                    "這張卡目前為 \(mismatch.card.displayName)，但目前選取的是 \(mismatch.target.displayName)。寫入錯誤的記憶體版本會導致掌機無法開機。"),
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        CardImageStatusView()
                        CardBoardSelectionPicker(forUpdate: true)
                    }
                }
            }
            SwiftUI.Section {
                CardFailure()
                CardClosingLabel()
                if card.phase == .opening {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(l("Waiting for administrator authorization", "等待管理员授权", "管理者の承認を待っています", "等待管理員授權")).foregroundStyle(.secondary)
                    }
                }
                if case .other = target {
                    Text(pickNonGizletHint(l))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button(l("Diagnostic Logs…", "诊断日志…", "診断ログ…", "診斷日誌…")) {
                        bootLogsDisk = bootLogsTarget
                    }
                    .disabled(card.isBusy || bootLogsTarget == nil)
                    Spacer()
                    switch target {
                    case .gizlet(let disk):
                        Button(l("Update System…", "更新系统…", "システムを更新…", "更新系統…")) { card.requestSystemUpdate(disk) }
                            .help(card.systemSource(for: disk).map { l("Writes Gizlet OS \($0.tag) and keeps the apps, saves and settings.", "写入质子 OS \($0.tag)，保留应用、存档和设置。", "Gizlet OS \($0.tag) を書き込み、アプリ、セーブデータ、設定は保持します。", "寫入質子 OS \($0.tag)，保留應用、存檔和設定。") }
                                  ?? l("No Gizlet OS image is on this Mac yet. Download it first under Gizlet OS or in Updates.", "这台 Mac 上还没有质子 OS 镜像。请先在「质子 OS」或「更新」中下载。", "この Mac にはまだ Gizlet OS イメージがありません。先に「Gizlet OS」または「更新」からダウンロードしてください。", "這台 Mac 上還沒有質子 OS 映像檔。請先在「質子 OS」或「更新」中下載。"))
                        Button(pickWriteActionTitle(isGizletCard: true, l)) {
                            card.mode = .erase
                        }
                        .disabled(card.isBusy)
                        Button(l("Open This Card…", "打开这张卡…", "このカードを開く…", "打開這張卡…")) { Task { await card.open(disk) } }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(card.isBusy || !card.hasTool)
                    case .other, .none:
                        Button(pickWriteActionTitle(isGizletCard: false, l)) {
                            card.mode = .erase
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(card.isBusy || disk == nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $bootLogsDisk) { selected in
            BootLogsSheet(disk: selected)
                .environment(model)
                .environment(\.l, l)
        }
        .task(id: cardTaskKey) {
            guard let disk else { return }
            card.resetUpdateBoardIfDiskChanged(disk)
            guard card.shouldRefreshPickImage(for: disk) else { return }
            await card.loadPreview(disk)
            await flash.refreshCardImage(reason: "\(disk.bsdName) selected")
        }
        .task(id: flash.pickRefreshTaskKey) {
            guard let disk, card.shouldRefreshPickImage(for: disk) else { return }
            if !card.hasLoadedPreview(disk) { return }
            await flash.refreshCardImage(reason: "\(flash.pickRefreshTaskKey) selected")
        }
        .task(id: card.eraseImageTaskKey) {
            guard let disk, card.shouldRefreshPickImage(for: disk) else { return }
            await card.loadEraseImageFeatures()
        }
    }
}

// MARK: A new card

struct CardEraseView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var choosingFile = false

    var body: some View {
        @Bindable var card = model.cardModel!
        let flash = model.flashModel!
        let disk = flash.selectedDisk.flatMap { flash.problem($0) == nil ? $0 : nil }
        let cardTaskKey: String = {
            guard let disk else { return "none" }
            let mount = disk.volumes.first(where: { $0.name == "GIZLETBOOT" })?.mountPoint?.path ?? ""
            return "\(disk.bsdName):\(disk.appearanceTime):\(disk.size):\(mount)"
        }()
        Form {
            CardImageSection(choosingFile: $choosingFile)
            CardList()
            CardFavoritesForErase()
            SwiftUI.Section {
                CardFailure()
                HStack {
                    Text(l("Checks the image, writes the card and reads it back to compare, then puts the apps in.", "先校验镜像，写入卡片并读回比对，再放入应用。", "イメージを検証し、カードに書き込んで読み戻して照合してから、アプリを入れます。", "先驗證映像檔，寫入卡片並讀取比對，再放入應用。"))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(l("Back", "返回", "戻る", "返回")) { card.mode = .pick }
                    Button(l("Erase and Write…", "清空并写入…", "消去して書き込む…", "清空並寫入…"), role: .destructive) {
                        if let disk { card.requestErase(disk) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(disk == nil || card.isBusy || !flash.sourceReady)
                }
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.diskImage, .data], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                flash.source = .file(url)
            }
        }
        .task(id: cardTaskKey) {
            guard let disk else { return }
            card.resetUpdateBoardIfDiskChanged(disk)
            if card.isGizletCard(disk) {
                await card.loadPreview(disk)
            }
        }
        .task(id: card.eraseImageTaskKey) { await card.loadEraseImageFeatures() }
        .task(id: flash.eraseRefreshTaskKey) {
            if case .cached = flash.source {
                await flash.refreshCardImage(reason: "Erase and Write")
            }
        }
    }
}

/// The image to write: a downloaded Gizlet OS image by handheld, or a local file.
struct CardImageSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Binding var choosingFile: Bool

    var body: some View {
        @Bindable var flash = model.flashModel!
        SwiftUI.Section(l("Image", "镜像", "イメージ", "映像檔")) {
            let boards = flash.eraseBoards
            Picker(l("Source", "来源", "入手元", "來源"), selection: Binding(get: {
                if case .file = flash.source { return 1 }
                return 0
            }, set: { choice in
                if choice == 0 { flash.source = .cached(boards.first ?? .rk3326) } else { choosingFile = true }
            })) {
                Text(l("Downloaded Gizlet OS image", "已下载的质子 OS 镜像", "保存済みGizlet OSイメージ", "已下載的質子 OS 映像檔")).tag(0)
                Text(l("Local file…", "本地文件…", "ローカルファイル…", "本地檔案…")).tag(1)
            }
            .pickerStyle(.radioGroup)
            .disabled(flash.isBusy)
            switch flash.source {
            case .cached:
                CardCachedBoardPicker()
                CardChannelPicker()
                if boards.isEmpty && flash.cardImageStatus == nil {
                    Text(l("No Gizlet OS image is on this Mac yet.", "这台 Mac 上还没有质子 OS 镜像。", "この Mac にはまだ Gizlet OS イメージがありません。", "這台 Mac 上還沒有質子 OS 映像檔。")).foregroundStyle(.secondary)
                }
                CardImageStatusView()
            case .file(let url):
                LabeledContent(l("File", "文件", "ファイル", "檔案"), value: url.lastPathComponent)
                if let prepared = flash.prepared, !prepared.isGizletR36S {
                    Label(l("This image does not look like Gizlet OS.", "这个镜像看起来不是质子 OS 镜像。", "このイメージは Gizlet OS ではない可能性があります。", "這個映像檔看起來不是質子 OS 映像檔。"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            CardBoardSelectionPicker()
        }
    }
}

/// Lets the user choose which downloaded/release Gizlet OS image (SoC) to use.
struct CardCachedBoardPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    var disabled: Bool = false

    private func label(for option: OSBoard, flash: FlashModel) -> String {
        if let tag = flash.installed[option]?.releaseTag ?? flash.installedImage(for: option)?.releaseTag {
            return "\(option.displayName) · \(tag)"
        }
        return "\(option.displayName) · " + l("Not downloaded", "未下载", "未ダウンロード", "未下載")
    }

    var body: some View {
        let flash = model.flashModel!
        let boards = flash.eraseBoards
        let current = flash.cardBoard
        let selected = current.flatMap { boards.contains($0) ? $0 : nil } ?? boards.first
        if boards.count == 1, let only = boards.first {
            LabeledContent(l("OS image", "系统镜像", "OSイメージ", "系統映像檔"), value: label(for: only, flash: flash))
        } else if let selected, !boards.isEmpty {
            Picker(l("OS image", "系统镜像", "OSイメージ", "系統映像檔"), selection: Binding(get: { selected }, set: { flash.source = .cached($0) })) {
                ForEach(boards, id: \.self) { option in
                    Text(label(for: option, flash: flash)).tag(option)
                }
            }
            .disabled(disabled || flash.isBusy)
        }
    }
}

/// Lets the user choose between the Stable and Dev release tracks for the chosen SoC image.
struct CardChannelPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    var disabled: Bool = false

    var body: some View {
        @Bindable var flash = model.flashModel!
        VStack(alignment: .leading, spacing: 6) {
            Picker(l("Channel", "版本通道", "チャンネル", "版本通道"), selection: $flash.selectedChannel) {
                Text(OSReleaseChannel.stable.name(l)).tag(OSReleaseChannel.stable)
                Text(OSReleaseChannel.dev.name(l)).tag(OSReleaseChannel.dev)
            }
            .pickerStyle(.segmented)
            .disabled(disabled || flash.isBusy)
            if flash.selectedChannel == .dev {
                Label(l("Dev builds come from the latest main branch for early testing and may be unstable.",
                        "开发版来自 main 分支最新构建，适合抢先体验与测试，可能存在不稳定问题。",
                        "開発版は最新の main ブランチから自動ビルドされ、先行テスト向けのため不安定な場合があります。",
                        "開發版來自 main 分支最新建置，適合搶先體驗與測試，可能存在不穩定問題。"),
                      systemImage: "flask")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// Start board (DTB) picker driven by the selected image's `dtbs/boards.json`.
/// Shows "Auto-detect" only when `catalog.supportsAuto` is `true` (RK3326);
/// hides it on SoCs like H700 and A133 where the user picks their board explicitly.
/// In Update System mode (`forUpdate == true`), defaults to preserving the card's
/// existing setting (or the target image's default when switching SoCs).
struct CardBoardSelectionPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    var forUpdate: Bool = false
    var disabled: Bool = false

    var body: some View {
        if let catalog = model.cardModel.eraseBoardCatalog, !catalog.boards.isEmpty {
            let card = model.cardModel!
            let flash = model.flashModel!
            if forUpdate {
                let current = card.resolvedUpdateBoardSelection(for: catalog)
                Picker(l("Start board", "启动主板", "起動ボード", "啟動主機板"), selection: Binding<BoardSelection?>(
                    get: { current },
                    set: { card.updateBoardSelection = $0 }
                )) {
                    Text(card.keepCardBoardLabel(for: catalog, l))
                        .tag(Optional<BoardSelection>.none)
                    if catalog.supportsAuto {
                        Text(l("Auto-detect (recommended)", "自动识别（推荐）", "自動判定（推奨）", "自動偵測（推薦）"))
                            .tag(Optional<BoardSelection>.some(.auto))
                    }
                    ForEach(catalog.boards) { board in
                        let hint = board.localizedHint(for: l.tag)
                        Text(hint.isEmpty ? board.name : "\(board.name) — \(hint)")
                            .tag(Optional<BoardSelection>.some(.dtb(board.dtb.lowercased())))
                    }
                }
                .disabled(disabled || flash.isBusy)
                Text(updateCaption(current))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let current = card.resolvedBoardSelection(for: catalog) ?? catalog.defaultSelection
                Picker(l("Start board", "启动主板", "起動ボード", "啟動主機板"), selection: Binding<BoardSelection>(
                    get: { current },
                    set: { card.selectEraseBoard($0) }
                )) {
                    if catalog.supportsAuto {
                        Text(l("Auto-detect (recommended)", "自动识别（推荐）", "自動判定（推奨）", "自動偵測（推薦）"))
                            .tag(BoardSelection.auto)
                    }
                    ForEach(catalog.boards) { board in
                        let hint = board.localizedHint(for: l.tag)
                        Text(hint.isEmpty ? board.name : "\(board.name) — \(hint)")
                            .tag(BoardSelection.dtb(board.dtb.lowercased()))
                    }
                }
                .disabled(disabled || flash.isBusy)
                Text(current == .auto
                     ? l("U-Boot detects the board automatically at startup. You can change this anytime without re-flashing.",
                         "开机时由 U-Boot 自动探测主板型号。刷完后也可在插卡界面随时切换，无需重刷。",
                         "起動時に U-Boot がボードを自動判定します。書き込み後も再書き込みなしで変更できます。",
                         "開機時由 U-Boot 自動偵測主機板型號。刷完後也可在插卡介面隨時切換，無需重刷。")
                     : l("Writes “\(current.rawValue)” to GIZLETBOOT/dtbs/selection.txt when writing the image.",
                         "写入镜像时会把 “\(current.rawValue)” 写入 GIZLETBOOT/dtbs/selection.txt。",
                         "書き込み時に GIZLETBOOT/dtbs/selection.txt へ「\(current.rawValue)」を設定します。",
                         "寫入映像檔時會把「\(current.rawValue)」寫入 GIZLETBOOT/dtbs/selection.txt。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func updateCaption(_ selection: BoardSelection?) -> String {
        guard let selection else {
            return l("Keeps this card's current Start board when updating the same SoC; uses the image's default when switching SoCs.",
                     "同芯片更新时保留这张卡当前的启动主板设置；跨芯片更新时使用目标镜像默认设置。",
                     "同じ SoC の更新ではカードの現在の起動ボード設定を保持し、異なる SoC への切り替え時はイメージの既定値を使います。",
                     "同晶片更新時保留這張卡目前的啟動主機板設定；跨晶片更新時使用目標映像檔預設設定。")
        }
        if selection == .auto {
            return l("Sets GIZLETBOOT/dtbs/selection.txt to auto-detect when writing.",
                     "写入镜像时会把 GIZLETBOOT/dtbs/selection.txt 设为自动识别。",
                     "書き込み時に GIZLETBOOT/dtbs/selection.txt を自動判定に設定します。",
                     "寫入映像檔時會把 GIZLETBOOT/dtbs/selection.txt 設為自動偵測。")
        }
        return l("Writes “\(selection.rawValue)” to GIZLETBOOT/dtbs/selection.txt when writing the image.",
                 "写入镜像时会把 “\(selection.rawValue)” 写入 GIZLETBOOT/dtbs/selection.txt。",
                 "書き込み時に GIZLETBOOT/dtbs/selection.txt へ「\(selection.rawValue)」を設定します。",
                 "寫入映像檔時會把「\(selection.rawValue)」寫入 GIZLETBOOT/dtbs/selection.txt。")
    }
}

/// The TF Card page's Gizlet OS image: uses what is already on this Mac and offers
/// an explicit in-place update or download button when a newer release is available.
struct CardImageStatusView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let flash = model.flashModel!
        let board = flash.cardBoard
        let channel = flash.selectedChannel
        let osName: String = {
            let suffix = channel == .dev ? " · \(channel.name(l))" : ""
            guard let board else {
                return channel == .dev
                    ? l("Gizlet OS (\(channel.name(l)))", "质子 OS（\(channel.name(l))）", "Gizlet OS (\(channel.name(l)))", "質子 OS（\(channel.name(l))）")
                    : l("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS")
            }
            let model = "\(board.displayName)\(suffix)"
            return l("Gizlet OS (\(model))", "质子 OS（\(model)）", "Gizlet OS (\(model))", "質子 OS（\(model)）")
        }()
        switch flash.cardImageStatus {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(l("Checking for the newest \(osName)…", "正在查询最新的\(osName)…", "最新の \(osName) を確認中…", "正在查詢最新的\(osName)…")).foregroundStyle(.secondary)
            }
        case .downloading(let tag, let system, let fraction):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(system ? l("Downloading the Runtime and Launcher of \(osName) \(tag)…", "正在下载\(osName) \(tag) 的 Runtime 和 Launcher…", "\(osName) \(tag) の Runtime と Launcher をダウンロード中…", "正在下載\(osName) \(tag) 的 Runtime 和 Launcher…")
                                : l("Downloading \(osName) \(tag)…", "正在下载\(osName) \(tag)…", "\(osName) \(tag) をダウンロード中…", "正在下載\(osName) \(tag)…"))
                    Spacer()
                    if let board {
                        Button(l("Cancel", "取消", "キャンセル", "取消")) {
                            flash.cancelDownload(board, channel: channel)
                        }
                        .controlSize(.small)
                    }
                }
                ProgressView(value: fraction).progressViewStyle(.linear)
            }
        case .current(let tag):
            Label(l("\(osName) \(tag), the newest, is on this Mac.", "这台 Mac 上已有最新的\(osName) \(tag)。", "最新の \(osName) \(tag) がこの Mac にあります。", "這台 Mac 上已有最新的\(osName) \(tag)。"), systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .systemBundleMissing(let tag):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label(l("The Runtime and Launcher of \(osName) \(tag) are not downloaded yet.",
                        "\(osName) \(tag) 的 Runtime 和 Launcher 尚未下载。",
                        "\(osName) \(tag) の Runtime と Launcher はまだダウンロードされていません。",
                        "\(osName) \(tag) 的 Runtime 和 Launcher 尚未下載。"),
                      systemImage: "arrow.down.circle")
                    .foregroundStyle(.secondary)
                Spacer()
                if let board {
                    Button(l("Download", "下载", "ダウンロード", "下載")) {
                        Task { await flash.downloadSystem(board, channel: channel) }
                    }
                    .disabled(!flash.canDownload(board, channel: channel))
                }
            }
        case .updateAvailable(let tag, let cached):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let cached {
                    Label(l("Using \(osName) \(cached) on this Mac · \(tag) is available",
                            "使用本机已有的\(osName) \(cached) · 可更新到 \(tag)",
                            "この Mac の \(osName) \(cached) を使用します · \(tag) に更新できます",
                            "使用本機已有的\(osName) \(cached) · 可更新到 \(tag)"),
                          systemImage: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                } else {
                    Label(l("\(osName) \(tag) is not downloaded yet.",
                            "尚未下载\(osName) \(tag)。",
                            "\(osName) \(tag) はまだダウンロードされていません。",
                            "尚未下載\(osName) \(tag)。"),
                          systemImage: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let board {
                    Button(cached != nil
                           ? l("Update to \(tag)", "更新到 \(tag)", "\(tag) に更新", "更新到 \(tag)")
                           : l("Download \(tag)", "下载 \(tag)", "\(tag) をダウンロード", "下載 \(tag)")) {
                        Task { await flash.download(board, channel: channel) }
                    }
                    .disabled(!flash.canDownload(board, channel: channel))
                }
            }
        case .devImagesUnavailable(let cached):
            Label(cached.map { l("The latest Dev release has no card image yet; using \($0) from this Mac.",
                                 "当前最新开发版暂未包含刷卡镜像；将使用本机已有的 \($0)。",
                                 "最新の開発版にはまだカードイメージがありません。この Mac の \($0) を使います。",
                                 "目前最新開發版暫未包含刷卡映像檔；將使用本機已有的 \($0)。") }
                  ?? l("No Dev card image is published for this board yet. Switch to Stable or try again later.",
                       "这个版型暂无可用的开发版刷卡镜像。可先切回稳定版或稍后重试。",
                       "このボード向けの開発版カードイメージはまだ公開されていません。安定版に切り替えるか、後ほどお試しください。",
                       "這個版型暫無可用的開發版刷卡映像檔。可先切回穩定版或稍後重試。"),
                  systemImage: "info.circle")
                .foregroundStyle(.secondary)
        case .stableImagesUnavailable(let cached):
            Label(cached.map { l("The latest Stable release has no card image yet; using \($0) from this Mac.",
                                 "当前最新稳定版暂未包含刷卡镜像；将使用本机已有的 \($0)。",
                                 "最新の安定版にはまだカードイメージがありません。この Mac の \($0) を使います。",
                                 "目前最新穩定版暫未包含刷卡映像檔；將使用本機已有的 \($0)。") }
                  ?? l("No Stable card image is published for this board yet. Switch to Dev or try again later.",
                       "这个版型暂无可用的稳定版刷卡镜像。可先切至开发版或稍后重试。",
                       "このボード向けの安定版カードイメージはまだ公開されていません。開発版に切り替えるか、後ほどお試しください。",
                       "這個版型暫無可用的穩定版刷卡映像檔。可先切至開發版或稍後重試。"),
                  systemImage: "info.circle")
                .foregroundStyle(.secondary)
        case .offline(let cached, let reason):
            problem(cached.map { l("Offline: \(osName) \($0), downloaded earlier, is used. A newer one is looked for once the Gizlet site can be reached.", "离线：使用之前下载的\(osName) \($0)。能连上 Gizlet 网站时会再查询更新的版本。", "オフライン：以前ダウンロードした \(osName) \($0) を使います。Gizlet サイトに接続できるようになると、新しいものを確認します。", "離線：使用之前下載的\(osName) \($0)。能連上 Gizlet 網站時會再查詢更新的版本。") }
                    ?? l("No \(osName) image is on this Mac, and the Gizlet site cannot be reached to download one. Connect to the internet, then try again.", "这台 Mac 上没有\(osName)镜像，也连不上 Gizlet 网站下载。请连上网络后再试。", "この Mac に \(osName) イメージがなく、Gizlet サイトに接続できないためダウンロードもできません。インターネットに接続してから、もう一度お試しください。", "這台 Mac 上沒有\(osName)映像檔，也連不上 Gizlet 網站下載。請連上網路後再試。"),
                    reason: reason, board: board, retryCheckOnly: true)
        case .failed(let tag, let cached, let reason):
            let newest = tag.map { "\(osName) \($0)" } ?? l("The newest \(osName)", "最新的\(osName)", "最新の \(osName)", "最新的\(osName)")
            problem(cached.map { l("\(newest) could not be downloaded, so \(osName) \($0), downloaded earlier, is used.", "\(newest) 没能下载，所以使用之前下载的\(osName) \($0)。", "\(newest) をダウンロードできなかったため、以前ダウンロードした \(osName) \($0) を使います。", "\(newest) 沒能下載，所以使用之前下載的\(osName) \($0)。") }
                    ?? l("\(newest) could not be downloaded.", "\(newest) 没能下载。", "\(newest) をダウンロードできませんでした。", "\(newest) 沒能下載。"),
                    reason: reason, board: board, retryCheckOnly: false)
        case nil:
            EmptyView()
        }
    }

    private func problem(_ message: String, reason: String, board: OSBoard?, retryCheckOnly: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Label(message, systemImage: "wifi.exclamationmark")
                Text(reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Button(l("Try Again", "重试", "再試行", "重試")) {
                Task {
                    if !retryCheckOnly, let board {
                        await model.flashModel.retryCardImageDownload(for: board)
                    } else {
                        await model.flashModel.refreshCardImage(reason: "Try Again")
                    }
                }
            }
            .disabled(model.cardModel.isBusy)
        }
    }
}

/// "Apps written with the card": the profile's favorites with downloaded handheld packages.
struct CardFavoritesForErase: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        @Bindable var card = model.cardModel!
        let candidates = card.eraseCandidates
        SwiftUI.Section {
            Toggle(isOn: $card.includeFavorites) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l("Also write favorite apps", "同时写入收藏的应用", "お気に入りのアプリも書き込む", "同時寫入收藏的應用")).font(.headline)
                    Text(l("The handheld installs them at its first start and stars them on Home", "掌机第一次开机时自动安装，并在首页标 ★", "携帯機が最初の起動時にインストールし、ホームで ★ を付けます", "掌機第一次開機時自動安裝，並在首頁標 ★"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!card.eraseCanIncludeApps)
            if !card.eraseCanIncludeApps {
                Text(card.hasTool
                     ? l("This image's system cannot take apps from a computer; Gizlet OS 0.5.0 or later can.", "这个镜像的系统还不能从电脑放入应用，质子 OS 0.5.0 及以后的版本可以。", "このイメージのシステムはコンピュータからアプリを受け取れません。Gizlet OS 0.5.0 以降で可能です。", "這個映像檔的系統還不能從電腦放入應用，質子 OS 0.5.0 及以後的版本可以。")
                     : l("This build has no gizlet-card, so it writes the image only.", "这个版本没有带 gizlet-card，只写入镜像。", "このビルドには gizlet-card がないため、イメージだけを書き込みます。", "這個版本沒有帶 gizlet-card，只寫入映像檔。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(candidates, id: \.self) { id in
                row(id).opacity(card.includeFavorites && card.eraseCanIncludeApps ? 1 : 0.4)
            }
            HStack {
                let chosen = card.eraseCandidates.filter(card.isChosenForErase)
                let breakdown = card.eraseWriteSizeBreakdown
                let sizeSummary = breakdown.runtimeCount > 0 ? l.writeBreakdown(breakdown) : l.bytes(breakdown.totalBytes)
                Text(card.includeFavorites && card.eraseCanIncludeApps
                     ? l("\(chosen.count) chosen · \(sizeSummary)", "已选 \(chosen.count) 个 · \(sizeSummary)", "\(chosen.count) 個を選択 · \(sizeSummary)", "已選 \(chosen.count) 個 · \(sizeSummary)")
                     : l("No apps written", "不写入应用", "アプリは書き込みません", "不寫入應用"))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(l("Star more in the Store", "在商店收藏更多", "ストアでお気に入りを増やす", "在商店收藏更多")) { model.section = .discover }
                    .buttonStyle(.link)
            }
        } header: {
            Text(l("Apps Written with the Card", "随卡写入的应用", "カードと一緒に書き込むアプリ", "隨卡寫入的應用"))
        }
    }

    @ViewBuilder private func row(_ id: String) -> some View {
        let card = model.cardModel!
        let handheld = model.handheldModel!
        let name = handheld.name(of: id)
        let cached = handheld.packages[id]
        let problem = cached.flatMap(card.fits) ?? (handheld.records[id]?.needsFullTier == true && cached == nil ? l("Needs a full-tier device", "需要 full 档的设备", "full ティアの機器が必要です", "需要 full 檔的裝置") : nil)
        let ready = cached != nil && problem == nil && cached.map { handheld.inspected[$0.sha256] != nil } == true
        let optionalAssets = cached?.optionalHostedAssets ?? []
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Toggle(name, isOn: Binding(get: { card.isChosenForErase(id) }, set: { card.setChosenForErase(id, $0) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .disabled(!ready || !card.includeFavorites || !card.eraseCanIncludeApps)
                GizletIcon(id: id, name: name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                    Text(subtitle(id, cached: cached, problem: problem)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if problem != nil {
                    CardTag(text: l("This handheld cannot run it", "这台掌机装不了", "この携帯機では動きません", "這台掌機裝不了"))
                } else if handheld.downloading[id] != nil {
                    CardTag(text: l("Downloading", "正在下载", "ダウンロード中", "正在下載"), color: .blue)
                } else if cached != nil {
                    CardTag(text: l("Downloaded", "已下载", "ダウンロード済み", "已下載"), color: .green)
                } else if handheld.errors[id] != nil {
                    Button(l("Try Again", "重试", "再試行", "重試")) { handheld.start(id) }
                        .controlSize(.small)
                } else if handheld.cancelled.contains(id) {
                    Button(l("Download", "下载", "ダウンロード", "下載")) { handheld.start(id) }
                        .controlSize(.small)
                } else {
                    CardTag(text: l("Downloads when online", "联网后下载", "オンライン時にダウンロード", "連網後下載"))
                }
            }
            if !optionalAssets.isEmpty, ready, card.isChosenForErase(id) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(optionalAssets, id: \.name) { asset in
                        Toggle(isOn: Binding(
                            get: { card.isOptionalAssetSelected(asset.name, for: id) },
                            set: { card.setOptionalAssetSelected(asset.name, for: id, $0) }
                        )) {
                            Text("\(asset.displayTitle(for: l.tag)) (\(l.bytes(asset.size)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .padding(.leading, 32)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func subtitle(_ id: String, cached: CachedHandheldPackage?, problem: String?) -> String {
        let handheld = model.handheldModel!
        if let problem { return problem }
        if handheld.downloading[id] != nil { return l.handheldCompactProgress(handheld.transfers[id]) }
        guard let cached else {
            if let error = handheld.errors[id] { return error }
            if handheld.cancelled.contains(id) { return l.handheldCancelledText }
            return l("Offline, not downloaded yet", "离线，还没下载", "オフラインのため未ダウンロード", "離線，還沒下載")
        }
        let sizeText: String = {
            if let breakdown = model.cardModel.writeSizeBreakdown(forFavorite: id, onCard: nil), breakdown.runtimeCount > 0 {
                return l.writeBreakdown(breakdown)
            }
            return l.bytes(cached.totalSize)
        }()
        if cached.packageKind == .service {
            return l("Service · \(cached.version) · \(sizeText) · confirm when ticked", "服务 · \(cached.version) · \(sizeText) · 勾选时确认", "サービス · \(cached.version) · \(sizeText) · チェック時に確認", "服務 · \(cached.version) · \(sizeText) · 勾選時確認")
        }
        return "\(cached.version) · \(sizeText)"
    }
}

// MARK: An opened card

struct CardSessionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        @Bindable var card = model.cardModel!
        VStack(spacing: 0) {
            Picker(l("Show", "显示", "表示", "顯示"), selection: $card.tab) {
                Text(l("Apps", "应用", "アプリ", "應用")).tag(CardModel.Tab.apps)
                Text(l("Files", "文件", "ファイル", "檔案")).tag(CardModel.Tab.files)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 12)
            switch card.tab {
            case .apps: CardAppsView()
            case .files: CardFilesView()
            }
        }
    }
}

/// Why an opened card can only be viewed, in words.
@MainActor func readOnlyMessage(_ card: CardModel, _ l: Localizer) -> String? {
    if let reason = card.readOnly { return readOnlyText(reason, l) }
    if card.session?.contents.planUnreadable == true {
        return l("The card has changes waiting from a newer Gizlet; this version cannot change them.", "卡上有更新版本的 Gizlet 写入的待执行更改，这个版本不能修改它们。", "新しいバージョンの Gizlet が書き込んだ待機中の変更があり、このバージョンでは変更できません。", "卡上有更新版本的 Gizlet 寫入的待執行更改，這個版本不能修改它們。")
    }
    return nil
}

/// Why a card can only be viewed, in words.
func readOnlyText(_ reason: CardReadOnlyReason, _ l: Localizer) -> String {
    switch reason {
    case .interrupted:
        return l("A write from a computer to this card was cut short. Put the card in the handheld and start it once: it repairs the data partition. Then it can be changed here.",
                 "上次从电脑写入这张卡时被打断了。把卡插回掌机开机一次，掌机会先修复数据分区，之后就能在这里修改。",
                 "前回コンピュータからこのカードへの書き込みが中断されました。カードを携帯機に挿して一度起動すると、データパーティションが修復され、ここで変更できるようになります。",
                 "上次從電腦寫入這張卡時被打斷了。把卡插回掌機開機一次，掌機會先修復資料分割區，之後就能在這裡修改。")
    case .errors:
        return l("The data partition has errors; the desktop does not change it. Put the card in the handheld and start it once to have it checked.",
                 "数据分区有错误，桌面版不修改它。把卡插回掌机开机一次，让掌机检查修复。",
                 "データパーティションにエラーがあるため、デスクトップ版では変更しません。カードを携帯機に挿して一度起動し、確認・修復してください。",
                 "資料分割區有錯誤，桌面版不修改它。把卡插回掌機開機一次，讓掌機檢查修復。")
    case .writeProtected:
        return l("This card is write-protected; it can only be viewed.", "这张卡是写保护的，只能查看。", "このカードは書き込み禁止のため、表示のみできます。", "這張卡是寫入保護的，只能查看。")
    case .stateUnknown:
        return l("A write to this card failed and the card could not be read back, so what it holds now is not known. Eject it and open it again before changing it.",
                 "写入这张卡时出错，之后也没能读回卡上的内容，现在不清楚卡上是什么状态。请推出后重新打开这张卡，再做修改。",
                 "このカードへの書き込みに失敗し、その後カードを読み戻せなかったため、現在の内容がわかりません。変更する前に、取り出してから開き直してください。",
                 "寫入這張卡時出錯，之後也沒能讀回卡上的內容，現在不清楚卡上是什麼狀態。請推出後重新打開這張卡，再做修改。")
    }
}

struct CardAppsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var choosingPackage = false

    var body: some View {
        let card = model.cardModel!
        Form {
            summary
            if let message = readOnlyMessage(card, l) {
                SwiftUI.Section { Label(message, systemImage: "lock.fill").foregroundStyle(.orange) }
            }
            system
            installed
            if card.supportsInbox { favorites }
            if !card.otherInstalls.isEmpty {
                SwiftUI.Section(l("Other Apps to Install", "其他要安装的应用", "その他のインストール予定", "其他要安裝的應用")) {
                    ForEach(card.otherInstalls, id: \.id) { package in
                        CardPendingInstallRow(package: package)
                    }
                }
            }
            SwiftUI.Section { CardFailure() }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { bar }
        .fileImporter(isPresented: $choosingPackage, allowedContentTypes: [.gizletPackage, .zip], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { Task { await card.addPackage(url) } }
        }
        .task(id: model.flashModel.pickRefreshTaskKey) {
            await model.flashModel.refreshCardImage(reason: "\(model.flashModel.pickRefreshTaskKey) selected")
        }
        .task(id: card.eraseImageTaskKey) {
            await card.loadEraseImageFeatures()
        }
    }

    // MARK: Summary

    @ViewBuilder private var summary: some View {
        let card = model.cardModel!
        if let session = card.session {
            SwiftUI.Section("\(session.disk.displayName) · \(l.bytes(session.disk.size))") {
                HStack(spacing: 0) {
                    fact(l("Handheld", "掌机", "携帯機", "掌機"), session.contents.info?.model ?? session.boot.model ?? "—")
                    Divider().frame(height: 32)
                    fact(l("System", "系统", "システム", "系統"), card.cardSystem ?? (card.supportsInbox ? "—" : l("before 0.5.0", "早于 v0.5.0", "v0.5.0 より前", "早於 v0.5.0")))
                    Divider().frame(height: 32)
                    fact(l("Installed", "已装", "インストール済み", "已裝"), l("\(session.contents.userPackages.count)", "\(session.contents.userPackages.count) 个", "\(session.contents.userPackages.count) 個", "\(session.contents.userPackages.count) 個"))
                    Divider().frame(height: 32)
                    if session.isFourPartition, let userBytes = session.layout.userDataBytes {
                        fact(l("System free", "系统剩余", "システム空き", "系統剩餘"), l.bytes(session.contents.freeBytes))
                        Divider().frame(height: 32)
                        fact("GIZLETDATA", l.bytes(userBytes))
                    } else {
                        fact(l("Free space", "剩余空间", "空き容量", "剩餘空間"), l.bytes(session.contents.freeBytes))
                    }
                }
                .accessibilityElement(children: .combine)
                if card.offersInstallNow {
                    Label(l("App changes an earlier version left for the handheld are waiting on the card. Install Now does them at once.",
                            "卡上有旧版本留给掌机执行的应用更改。「立即安装」会马上把它们装好。",
                            "以前のバージョンが携帯機のために残したアプリの変更がカードで待機しています。「今すぐインストール」ですぐに実行します。",
                            "卡上有舊版本留給掌機執行的應用更改。「立即安裝」會馬上把它們裝好。"), systemImage: "shippingbox").foregroundStyle(.purple)
                }
                if let waiting = card.waitingOnCard {
                    Label(waitingLine(waiting), systemImage: "tray.and.arrow.down").foregroundStyle(.blue)
                } else if let results = session.contents.results {
                    CardResultsRow(results: results)
                }
            }
        }
    }

    /// "3 changes are on the card, waiting for the handheld's next start."
    private func waitingLine(_ count: Int) -> String {
        count == 1
            ? l("1 change is on the card, waiting for the handheld's next start.", "1 项更改已写入卡，等掌机下次开机时执行。", "1 件の変更がカードに書き込まれ、携帯機の次回起動を待っています。", "1 項更改已寫入卡，等掌機下次開機時執行。")
            : l("\(count) changes are on the card, waiting for the handheld's next start.", "\(count) 项更改已写入卡，等掌机下次开机时执行。", "\(count) 件の変更がカードに書き込まれ、携帯機の次回起動を待っています。", "\(count) 項更改已寫入卡，等掌機下次開機時執行。")
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: System

    @ViewBuilder private var system: some View {
        let card = model.cardModel!
        let pending = card.change(for: CardChange.systemKey)
        if let session = card.session, card.showsSystemRow {
            SwiftUI.Section(l("System", "系统", "システム", "系統")) {
                if !card.supportsInbox {
                    Label(l("This card's system cannot take app changes from a computer yet. Update the system first (apps, saves and settings are kept); then they can be changed here.",
                            "这张卡的系统还不支持从电脑修改应用。先更新系统（应用、存档和设置都会保留），之后在这里就能修改。",
                            "このカードのシステムは、まだコンピュータからのアプリ変更に対応していません。先にシステムを更新してください（アプリ、セーブデータ、設定は保持されます）。その後ここで変更できます。",
                            "這張卡的系統還不支援從電腦修改應用。先更新系統（應用、存檔和設定都會保留），之後在這裡就能修改。"), systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                if pending == nil {
                    CardCachedBoardPicker(disabled: card.isBusy)
                    CardChannelPicker(disabled: card.isBusy)
                    if let mismatch = card.memoryVariantMismatch(for: session.disk) {
                        Label(l("This card currently uses \(mismatch.card.displayName), while \(mismatch.target.displayName) is selected. Writing the wrong memory variant will prevent the handheld from booting.",
                                "这张卡当前为 \(mismatch.card.displayName)，但当前选中的是 \(mismatch.target.displayName)。写入错误的内存版本会导致掌机无法开机。",
                                "このカードは現在 \(mismatch.card.displayName) ですが、\(mismatch.target.displayName) が選択されています。メモリ仕様が異なるイメージを書き込むと携帯機が起動しません。",
                                "這張卡目前為 \(mismatch.card.displayName)，但目前選取的是 \(mismatch.target.displayName)。寫入錯誤的記憶體版本會導致掌機無法開機。"),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    CardBoardSelectionPicker(forUpdate: true, disabled: card.isBusy)
                }
                if let to = pendingTag(pending) ?? card.offeredSystem, pending != nil || card.offersSystemUpdate {
                    HStack(spacing: 10) {
                        Text("g_").font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                            .frame(width: 30, height: 30).background(.black, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            let boardName = card.systemBoard()?.displayName
                            let baseName = boardName.map { l("Gizlet OS (\($0))", "质子 OS（\($0)）", "Gizlet OS (\($0))", "質子 OS（\($0)）") }
                                ?? l("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS")
                            let isDevTarget = OSReleaseVersion(to)?.isDev == true
                            let versionTitle = card.cardSystem == to || card.cardSystem == nil
                                ? "\(baseName) \(to)"
                                : "\(baseName) \(card.cardSystem ?? "") → \(to)"
                            HStack(spacing: 6) {
                                Text(versionTitle)
                                if isDevTarget {
                                    CardTag(text: OSReleaseChannel.dev.name(l), color: .orange)
                                }
                            }
                            Text(systemCaption(pending: pending != nil, onCard: pending.map { card.tag(for: $0).state == .onCard } ?? false)).font(.caption).foregroundStyle(.secondary)
                            if pending == nil, case .downloading(_, _, let fraction) = model.flashModel.cardImageStatus {
                                ProgressView(value: fraction).progressViewStyle(.linear).frame(maxWidth: 240)
                            }
                        }
                        Spacer()
                        let systemState = pending.map { card.tag(for: $0).state } ?? .edit
                        if let pending {
                            let tag = card.tag(for: pending)
                            CardTag(text: cardChangeText(tag, l), color: cardChangeColor(tag))
                        }
                        if card.preparingSystem { ProgressView().controlSize(.small) }
                        if pending == nil, case .downloading = model.flashModel.cardImageStatus, let board = model.flashModel.cardBoard {
                            Button(l("Cancel", "取消", "キャンセル", "取消")) {
                                model.flashModel.cancelDownload(board)
                            }
                        } else if !card.supportsInbox {
                            Button(l("Update System…", "更新系统…", "システムを更新…", "更新系統…")) { card.requestSystemUpdate(session.disk) }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button(pending != nil ? l("Undo", "撤销", "取り消す", "復原") : l("Update System", "更新系统", "システムを更新", "更新系統")) {
                                Task { await card.toggleSystem() }
                            }
                            .disabled(card.isBusy || !card.appsEditable)
                            .help(undoHelp(systemState, l))
                        }
                    }
                    // Show an in-place update/download button, failure retry, or offline notice under the row.
                    if pending == nil {
                        switch model.flashModel.cardImageStatus {
                        case .updateAvailable, .systemBundleMissing, .devImagesUnavailable, .stableImagesUnavailable, .failed, .offline:
                            CardImageStatusView()
                        default:
                            EmptyView()
                        }
                    }
                } else {
                    // No release to offer yet: it is being looked for, or why it cannot be had.
                    CardImageStatusView()
                }
            }
        }
    }

    /// Under the System row: where the new system comes from, and that it keeps what is on the card.
    private func systemCaption(pending: Bool, onCard: Bool) -> String {
        let keeps = l("keeps apps, saves and settings", "保留应用、存档和设置", "アプリ、セーブデータ、設定を保持", "保留應用、存檔和設定")
        if onCard {
            return l("Its Runtime and Launcher wait on the card", "Runtime 和 Launcher 已在卡上等待", "Runtime と Launcher はカードで待機中", "Runtime 和 Launcher 已在卡上等待") + " · " + keeps
        }
        let source: String
        switch pending ? nil : model.flashModel.cardImageStatus {
        case .downloading(_, false, let fraction):
            source = fraction.map { l("Downloading \(Int($0 * 100))%", "正在下载 \(Int($0 * 100))%", "ダウンロード中 \(Int($0 * 100))%", "正在下載 \(Int($0 * 100))%") }
                ?? l("Downloading", "正在下载", "ダウンロード中", "正在下載")
        case .downloading(_, true, _):
            source = l("Downloading its Runtime and Launcher", "正在下载 Runtime 和 Launcher", "Runtime と Launcher をダウンロード中", "正在下載 Runtime 和 Launcher")
        case .checking:
            source = l("Checking for a newer release", "正在查询更新的版本", "新しいリリースを確認中", "正在查詢更新的版本")
        case .offline:
            source = l("Offline: downloaded earlier", "离线：使用之前下载的", "オフライン：以前ダウンロードしたもの", "離線：使用之前下載的")
        case .failed(let tag, _, _):
            source = l("\(tag ?? "The newest") did not download; downloaded earlier", "\(tag ?? "最新版本")没能下载；使用之前下载的", "\(tag ?? "最新版")をダウンロードできませんでした。以前ダウンロードしたもの", "\(tag ?? "最新版本")沒能下載；使用之前下載的")
        default:
            source = l("Downloaded", "已下载", "ダウンロード済み", "已下載")
        }
        return "\(source) · \(keeps)"
    }

    private func pendingTag(_ change: CardChange?) -> String? {
        if case .system(let stage) = change { return stage.tag }
        return nil
    }

    // MARK: Installed apps

    @ViewBuilder private var installed: some View {
        let card = model.cardModel!
        SwiftUI.Section(l("Apps on the Card", "卡上的应用", "カードのアプリ", "卡上的應用")) {
            if card.cardPackages.isEmpty {
                Text(l("No apps are installed on this card.", "这张卡上还没有安装应用。", "このカードにはアプリがインストールされていません。", "這張卡上還沒有安裝應用。")).foregroundStyle(.secondary)
            }
            ForEach(card.cardPackages) { package in
                CardPackageRow(package: package)
            }
            .opacity(card.supportsInbox ? 1 : 0.55)
        }
        if !card.cardRuntimes.isEmpty {
            SwiftUI.Section(l("Shared Runtimes", "共享运行时", "共有ランタイム", "共有執行時期")) {
                ForEach(card.cardRuntimes) { runtime in
                    CardPackageRow(package: runtime)
                }
                .opacity(card.supportsInbox ? 1 : 0.55)
            }
        }
    }

    // MARK: Favorites

    @ViewBuilder private var favorites: some View {
        let card = model.cardModel!
        SwiftUI.Section(l("Add from Favorites", "从收藏添加", "お気に入りから追加", "從收藏添加")) {
            if card.favoritesToAdd.isEmpty {
                Text(l("Star gizlets in the Store to add them here.", "在商店收藏作品后，可以在这里添加。", "ストアでお気に入りにしたGizletをここで追加できます。", "在商店收藏作品後，可以在這裡添加。")).foregroundStyle(.secondary)
            }
            ForEach(card.favoritesToAdd, id: \.self) { id in
                CardFavoriteRow(id: id)
            }
            Button(l("Open .gzl File…", "打开 .gzl 文件…", ".gzl ファイルを開く…", "打開 .gzl 檔案…")) { choosingPackage = true }
                .disabled(!card.appsEditable || card.isBusy)
        }
    }

    // MARK: Bar

    private var bar: some View {
        let card = model.cardModel!
        let space = card.space
        let waiting = card.waitingOnCard
        let installNow = card.offersInstallNow
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if installNow {
                    // App changes an earlier version left for the handheld: this Mac does them now.
                    let count = card.inboxApps.count
                    Text(count == 1 ? l("1 app change is waiting on the card", "卡上有 1 项应用更改在等待", "カードで 1 件のアプリの変更が待機中", "卡上有 1 項應用更改在等待")
                                    : l("\(count) app changes are waiting on the card", "卡上有 \(count) 项应用更改在等待", "カードで \(count) 件のアプリの変更が待機中", "卡上有 \(count) 項應用更改在等待")).font(.headline)
                    Text(l("An earlier version left them for the handheld. Install them now, so the card is ready.", "这是旧版本留给掌机执行的。现在就装好，卡插回去就能用。",
                           "以前のバージョンが携帯機のために残したものです。今インストールすれば、カードを戻してすぐに使えます。", "這是舊版本留給掌機執行的。現在就裝好，卡插回去就能用。"))
                        .font(.caption).foregroundStyle(.secondary)
                } else if let waiting {
                    // Nothing to write: the card holds its changes already, for the handheld.
                    Text(waiting == 1 ? l("1 change is on the card", "1 项更改已写入卡", "1 件の変更をカードに書き込み済み", "1 項更改已寫入卡")
                                      : l("\(waiting) changes are on the card", "\(waiting) 项更改已写入卡", "\(waiting) 件の変更をカードに書き込み済み", "\(waiting) 項更改已寫入卡")).font(.headline)
                    Text(l("Eject it and start the handheld to apply them.", "推出后插回掌机开机，就会执行。", "取り出して携帯機を起動すると実行されます。", "推出後插回掌機開機，就會執行。"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(card.changeSummary).font(.headline)
                }
                if waiting == nil || installNow, let space {
                    if !space.fits {
                        Text(l("\(l.bytes(space.shortfall)) short · \(l.bytes(space.free)) free", "空间不够，还差 \(l.bytes(space.shortfall)) · 剩余 \(l.bytes(space.free))", "\(l.bytes(space.shortfall)) 足りません · 空き \(l.bytes(space.free))", "空間不夠，還差 \(l.bytes(space.shortfall)) · 剩餘 \(l.bytes(space.free))"))
                            .font(.caption).foregroundStyle(.red)
                    } else if space.stageBytes > 0 {
                        let breakdown = card.stagedWriteSizeBreakdown
                        if breakdown.runtimeCount > 0 {
                            Text("\(l.writeBreakdown(breakdown)) · \(l("\(l.bytes(space.free)) free", "剩余 \(l.bytes(space.free))", "空き \(l.bytes(space.free))", "剩餘 \(l.bytes(space.free))"))")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(l("Needs \(l.bytes(space.stageBytes)) · \(l.bytes(space.free)) free", "需要 \(l.bytes(space.stageBytes)) · 剩余 \(l.bytes(space.free))", "必要 \(l.bytes(space.stageBytes)) · 空き \(l.bytes(space.free))", "需要 \(l.bytes(space.stageBytes)) · 剩餘 \(l.bytes(space.free))"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(l("\(l.bytes(space.free)) free", "剩余 \(l.bytes(space.free))", "空き \(l.bytes(space.free))", "剩餘 \(l.bytes(space.free))")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            CardClosingLabel()
            if installNow {
                Button(l("Install Now", "立即安装", "今すぐインストール", "立即安裝")) { Task { await card.writeChanges() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!card.canWrite)
                Button(l("Eject", "推出", "取り出す", "推出")) { Task { await card.eject() } }
                    .disabled(card.isBusy)
                    .help(ejectHelp)
            } else if waiting != nil {
                Button(l("Eject", "推出", "取り出す", "推出")) { Task { await card.eject() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(card.isBusy)
                    .help(ejectHelp)
            } else {
                Button(l("Write Changes", "写入更改", "変更を書き込む", "寫入更改")) { Task { await card.writeChanges() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!card.canWrite)
                Button(l("Eject", "推出", "取り出す", "推出")) { Task { await card.eject() } }
                    .disabled(card.isBusy)
                    .help(ejectHelp)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var ejectHelp: String {
        l("Checks the data partition once more, then ejects the card.", "推出时再检查一遍数据分区。", "取り出す前にデータパーティションをもう一度確認します。", "推出時再檢查一遍資料分割區。")
    }
}

/// "Last changes: 2 installed, 1 not installed", with why.
struct CardResultsRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let results: InboxResults

    var body: some View {
        let failed = results.rejected
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                if let first = failed.first {
                    Text("\(name(first))：\(reason(first))\(when)").font(.caption).foregroundStyle(.secondary)
                } else if !results.deferred.isEmpty {
                    Text(l("\(results.deferred.count) are done at the next start, as an app was running", "\(results.deferred.count) 个在下次开机时做，因为应用当时正在运行", "アプリが実行中だったため、\(results.deferred.count) 個は次回の起動時に行います", "\(results.deferred.count) 個在下次開機時做，因為應用當時正在運行"))
                        .font(.caption).foregroundStyle(.secondary)
                } else if let date = results.date {
                    Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(l.locale))).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !failed.isEmpty {
                CardTag(text: l("\(failed.count) failed", "\(failed.count) 个失败", "\(failed.count) 個失敗", "\(failed.count) 個失敗"), color: .red)
            }
        }
    }

    private var headline: String {
        let done = results.done.count, failed = results.rejected.count
        if results.finished == nil {
            return l("Last changes: \(done) done, the rest at the next start", "上次的更改：做完 \(done) 个，其余下次开机继续", "前回の変更：\(done) 個完了、残りは次回の起動時に", "上次的更改：做完 \(done) 個，其餘下次開機繼續")
        }
        if failed == 0 { return l("Last changes: all \(done) done", "上次的更改：\(done) 个都已完成", "前回の変更：\(done) 個すべて完了", "上次的更改：\(done) 個都已完成") }
        return l("Last changes: \(done) done, \(failed) not done", "上次的更改：装好 \(done) 个，\(failed) 个没装上", "前回の変更：\(done) 個完了、\(failed) 個は失敗", "上次的更改：裝好 \(done) 個，\(failed) 個沒裝上")
    }

    private var when: String {
        guard let date = results.date else { return "" }
        let day = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(l.locale))
        return l(" · at the start on \(day)", " · \(day)开机时执行", " · \(day)の起動時に実行", " · \(day)開機時執行")
    }

    private func name(_ result: InboxResults.Result) -> String {
        if result.op == "system" { return l("Gizlet OS \(result.tag ?? "")", "质子 OS \(result.tag ?? "")", "Gizlet OS \(result.tag ?? "")", "質子 OS \(result.tag ?? "")") }
        let id = result.id ?? ""
        let name = model.cardModel.session?.contents.package(id)?.name(for: l.tag) ?? model.handheldModel.name(of: id)
        return [name, result.version].compactMap { $0 }.joined(separator: " ")
    }

    private func reason(_ result: InboxResults.Result) -> String {
        switch result.code {
        case "checksum": l("the file was damaged", "文件损坏", "ファイルが破損していました", "檔案損壞")
        case "target": l("built for another kind of device", "不是给这种设备构建的", "別の種類の機器向けです", "不是給這種裝置建置的")
        case "tier": l("needs a full-tier device", "需要 full 档的设备", "full ティアの機器が必要です", "需要 full 檔的裝置")
        case "id": l("the package is another app", "包里是别的应用", "パッケージが別のアプリでした", "套件裡是別的應用")
        case "origin": l("installed from another repository", "卡上的同名应用来自别的仓库", "別のリポジトリからインストール済みです", "卡上的同名應用來自別的儲存庫")
        case "signature": l("the signature does not verify", "签名校验不通过", "署名を検証できません", "簽章驗證不通過")
        case "space": l("not enough space", "空间不够", "空き容量が足りません", "空間不夠")
        case "running": l("it was running", "当时正在运行", "実行中でした", "當時正在運行")
        case "missing": l("its file was missing", "文件不见了", "ファイルがありませんでした", "檔案不見了")
        case "invalid": l("not a valid package", "不是有效的包", "有効なパッケージではありません", "不是有效的套件")
        default: result.message ?? l("it failed", "没有成功", "失敗しました", "沒有成功")
        }
    }
}

/// An installed app or service on the card, with Update and Uninstall.
struct CardPackageRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let package: CardPackage

    var body: some View {
        let card = model.cardModel!
        let origin = card.session?.contents.origin(for: package.id)
        let pending = card.change(for: package.id)
        let update = card.update(for: package)
        let name = package.name(for: l.tag)
        let optionalAssets = card.cardOptionalAssets(for: package)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                GizletIcon(id: package.id, name: name)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(name)
                        if origin?.channel == .dev { DevBadge(compact: true) }
                    }
                    Text(subtitle(origin: origin, update: update)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                switch pending {
                case let change?:
                    CardChangeControls(change: change, disabled: !card.appsEditable)
                default:
                    if card.supportsInbox {
                        if card.isDownloadingUpdate(package.id) {
                            ProgressView().controlSize(.small)
                        } else if update != nil {
                            Button(l("Update", "更新", "アップデート", "更新")) { card.update(package) }.disabled(!card.appsEditable || card.isBusy)
                        }
                        Button(l("Uninstall", "卸载", "アンインストール", "解除安裝")) { card.uninstall(package) }
                            .disabled(!card.appsEditable || card.isBusy || (package.kind == .runtime && package.dependents?.isEmpty == false))
                    }
                }
            }
            if !optionalAssets.isEmpty, pending == nil, card.supportsInbox {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(optionalAssets, id: \.name) { slot in
                        let key = CardChange.assetKey(appID: package.id, name: slot.name)
                        let slotPending = card.change(for: key)
                        let installed = card.isCardAssetInstalled(slot.name, on: package)
                        HStack(spacing: 8) {
                            Image(systemName: installed ? "puzzlepiece.extension.fill" : "puzzlepiece.extension")
                                .font(.caption)
                                .foregroundStyle(installed ? Color.accentColor : .secondary)
                            Text(slot.displayTitle(for: l.tag))
                                .font(.caption)
                            if let size = slot.size {
                                Text(l.bytes(size))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let slotPending {
                                CardChangeControls(change: slotPending, disabled: !card.appsEditable)
                            } else if card.awaitingCardAssets.contains(key) {
                                ProgressView().controlSize(.mini)
                            } else if installed {
                                Button(l("Remove", "移除", "削除", "移除")) {
                                    card.removeCardAsset(slot.name, from: package)
                                }
                                .controlSize(.small)
                                .disabled(!card.appsEditable || card.isBusy)
                            } else {
                                Button(l("Add DLC", "添加扩展包", "DLC を追加", "新增擴充包")) {
                                    card.addCardAsset(slot, to: package)
                                }
                                .controlSize(.small)
                                .disabled(!card.appsEditable || card.isBusy)
                            }
                        }
                    }
                }
                .padding(.leading, 40)
            }
        }
    }

    private func subtitle(origin: CardOrigin?, update: CardModel.UpdateOffer?) -> String {
        var parts = [package.version]
        if package.kind == .service {
            parts.append(l("Service", "服务", "サービス", "服務"))
        } else if package.kind == .runtime {
            parts.append(l("Runtime", "运行时", "ランタイム", "執行時期"))
        } else {
            parts.append(origin?.category == "game" ? l("Game", "游戏", "ゲーム", "遊戲") : l("App", "应用", "アプリ", "應用"))
        }
        parts.append(origin?.shortRepo ?? l("installed from a file", "文件安装", "ファイルからインストール", "檔案安裝"))
        if package.kind == .runtime, let dependents = package.dependents, !dependents.isEmpty {
            parts.append(l(dependents.count == 1 ? "used by 1 app" : "used by \(dependents.count) apps",
                           "被 \(dependents.count) 个应用使用", "\(dependents.count) 個のアプリで使用中", "被 \(dependents.count) 個應用使用"))
        }
        if let update { parts.append(l("version \(update.version) available", "有新版本 \(update.version)", "新しいバージョン \(update.version)", "有新版本 \(update.version)")) }
        return parts.joined(separator: " · ")
    }
}

/// A pending install with no other row: a local `.gzl`, or a change waiting on
/// the card for an app that is neither installed nor a favorite.
struct CardPendingInstallRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let package: StagedPackage

    var body: some View {
        let card = model.cardModel!
        let name = package.name ?? model.handheldModel.name(of: package.id)
        HStack(spacing: 10) {
            GizletIcon(id: package.id, name: name)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            CardChangeControls(change: card.change(for: package.id) ?? .install(package), disabled: !card.appsEditable || card.isBusy)
        }
    }

    private var subtitle: String {
        var parts = [package.version]
        switch package.kind {
        case .service: parts.append(l("Service", "服务", "サービス", "服務"))
        case .runtime: parts.append(l("Runtime", "运行时", "ランタイム", "執行時期"))
        case .app: parts.append(l("App", "应用", "アプリ", "應用"))
        }
        if let store = package.store {
            parts.append(StoreRepo.shortName(of: store.repo))
        } else {
            parts.append(l("from a file", "文件安装", "ファイルから", "檔案安裝"))
        }
        parts.append(l.bytes(package.totalTransferSize))
        return parts.joined(separator: " · ")
    }
}

/// A favorite that is not on the card: Install from its downloaded package.
struct CardFavoriteRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let id: String

    var body: some View {
        let card = model.cardModel!
        let handheld = model.handheldModel!
        let name = handheld.name(of: id)
        let cached = handheld.packages[id]
        let problem = cached.flatMap(card.fits) ?? (cached == nil && handheld.records[id]?.needsFullTier == true ? l("Needs a full-tier device", "需要 full 档的设备", "full ティアの機器が必要です", "需要 full 檔的裝置") : nil)
        let pending = card.change(for: id)
        let optionalAssets = cached?.optionalHostedAssets ?? []
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                GizletIcon(id: id, name: name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                    Text(subtitle(cached: cached, problem: problem)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let pending {
                    CardChangeControls(change: pending, disabled: !card.appsEditable)
                } else if problem != nil {
                    CardTag(text: l("This handheld cannot run it", "这台掌机装不了", "この携帯機では動きません", "這台掌機裝不了"))
                } else if handheld.downloading[id] != nil || card.awaitingDependencies.contains(id) {
                    ProgressView().controlSize(.small)
                } else if cached == nil && handheld.errors[id] != nil {
                    Button(l("Try Again", "重试", "再試行", "重試")) { handheld.start(id) }
                        .controlSize(.small)
                } else if cached == nil && handheld.cancelled.contains(id) {
                    Button(l("Download", "下载", "ダウンロード", "下載")) { handheld.start(id) }
                        .controlSize(.small)
                } else if cached == nil {
                    CardTag(text: l("Downloads when online", "联网后下载", "オンライン時にダウンロード", "連網後下載"))
                } else {
                    Button(l("Install", "安装", "インストール", "安裝")) { card.install(favorite: id) }
                        .disabled(!card.appsEditable || card.isBusy || cached.map { handheld.inspected[$0.sha256] == nil } ?? true)
                }
            }
            if !optionalAssets.isEmpty, pending == nil, problem == nil, cached != nil {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(optionalAssets, id: \.name) { asset in
                        Toggle(isOn: Binding(
                            get: { card.isOptionalAssetSelected(asset.name, for: id) },
                            set: { card.setOptionalAssetSelected(asset.name, for: id, $0) }
                        )) {
                            Text(l("Include \(asset.displayTitle(for: l.tag)) (\(l.bytes(asset.size)))",
                                   "包含 \(asset.displayTitle(for: l.tag))（\(l.bytes(asset.size))）",
                                   "\(asset.displayTitle(for: l.tag)) を含める（\(l.bytes(asset.size))）",
                                   "包含 \(asset.displayTitle(for: l.tag))（\(l.bytes(asset.size))）"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .toggleStyle(.checkbox)
                        .disabled(!card.appsEditable || card.isBusy)
                    }
                }
                .padding(.leading, 40)
            }
        }
        .opacity(problem != nil || (cached == nil && pending == nil && handheld.errors[id] == nil && !handheld.cancelled.contains(id)) ? 0.6 : 1)
    }

    private func subtitle(cached: CachedHandheldPackage?, problem: String?) -> String {
        let handheld = model.handheldModel!
        if let problem { return problem }
        if handheld.downloading[id] != nil { return l.handheldCompactProgress(handheld.transfers[id]) }
        guard let cached else {
            if let error = handheld.errors[id] { return error }
            if handheld.cancelled.contains(id) { return l.handheldCancelledText }
            return l("Offline, not downloaded yet", "离线，还没下载", "オフラインのため未ダウンロード", "離線，還沒下載")
        }
        let kind: String = switch cached.packageKind {
        case .service: l("Service", "服务", "サービス", "服務")
        case .runtime: l("Runtime", "运行时", "ランタイム", "執行時期")
        case .app: handheld.records[id]?.category == "game" ? l("Game", "游戏", "ゲーム", "遊戲") : l("App", "应用", "アプリ", "應用")
        }
        let sizeText: String = {
            if let breakdown = model.cardModel.writeSizeBreakdown(forFavorite: id, onCard: model.cardModel.session?.contents), breakdown.runtimeCount > 0 {
                return l.writeBreakdown(breakdown)
            }
            return l.bytes(cached.totalSize)
        }()
        return "\(cached.version) · \(kind) · \(sizeText)"
    }
}

// MARK: Files

struct CardFilesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var deleting = false
    @State private var dropTargeted = false

    private var currentDisplayPath: String {
        let card = model.cardModel!
        let profileName = card.profile.map { $0.name.isEmpty ? l("Default", "默认", "デフォルト", "預設") : $0.name } ?? ""
        return ([profileName] + card.folder).filter { !$0.isEmpty }.joined(separator: "/")
    }

    var body: some View {
        @Bindable var card = model.cardModel!
        let canDrop = card.addFilesBlock == nil
        VStack(spacing: 0) {
            if let session = card.session, !card.supportsInbox {
                // An older system first: why nothing can be copied in, and what to do about it.
                HStack(alignment: .center, spacing: 12) {
                    Label(l("This card's system is older: files can be copied from it, but not to it, until its system is updated. Apps, saves and settings are kept.",
                            "这张卡的系统较旧：更新系统之前，只能从卡上拷出文件，不能拷进去。更新会保留应用、存档和设置。",
                            "このカードのシステムは古いため、システムを更新するまではファイルを取り出すことしかできません。アプリ、セーブデータ、設定は保持されます。",
                            "這張卡的系統較舊：更新系統之前，只能從卡上拷出檔案，不能拷進去。更新會保留應用、存檔和設定。"), systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l("Update System…", "更新系统…", "システムを更新…", "更新系統…")) { card.requestSystemUpdate(session.disk) }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            HStack(spacing: 0) {
                List(selection: Binding(get: { card.profileID }, set: { id in if let id { Task { await card.selectProfile(id) } } })) {
                    SwiftUI.Section(l("Profiles", "用户", "プロフィール", "使用者")) {
                        ForEach(card.profiles) { profile in
                            Label(profile.name.isEmpty ? l("Default", "默认", "デフォルト", "預設") : profile.name, systemImage: "person.crop.circle").tag(profile.id)
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 180)
                Divider()
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    table
                        .overlay {
                            if dropTargeted && canDrop {
                                FileDropOverlay(caption: l("Drop files or folders to copy to \(currentDisplayPath)",
                                                           "松开鼠标，将文件或文件夹拷贝到 \(currentDisplayPath)",
                                                           "ドロップして \(currentDisplayPath) にコピー",
                                                           "放開滑鼠，將檔案或資料夾拷貝到 \(currentDisplayPath)"))
                                    .padding(8)
                            }
                        }
                        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                            guard card.addFilesBlock == nil else { return false }
                            Task {
                                let urls = await loadDroppedFileURLs(from: providers)
                                guard !urls.isEmpty else { return }
                                await card.addFiles(urls)
                            }
                            return true
                        }
                    Divider()
                    HStack {
                        Text(card.filesWritable
                             ? l("Double-click a folder to open it. Drag files or folders here to copy.",
                                 "双击文件夹进入，或直接拖入文件、文件夹拷贝到卡上。",
                                 "フォルダをダブルクリックして開くか、ファイル・フォルダをここにドラッグしてコピーします。",
                                 "按兩下資料夾進入，或直接拖入檔案、資料夾拷貝到卡上。")
                             : l("Double-click a folder to open it", "双击文件夹进入", "フォルダをダブルクリックして開く", "按兩下資料夾進入"))
                        Spacer()
                        Text(l("Data partition: \(l.bytes(card.session?.contents.freeBytes ?? 0)) free", "数据分区剩余 \(l.bytes(card.session?.contents.freeBytes ?? 0))", "データパーティションの空き \(l.bytes(card.session?.contents.freeBytes ?? 0))", "資料分割區剩餘 \(l.bytes(card.session?.contents.freeBytes ?? 0))"))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
            .background(.background)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
            .padding(16)
            if let progress = card.fileProgress {
                TransferProgressBar(progress: progress)
            }
            if let message = readOnlyMessage(card, l) {
                Label(message, systemImage: "lock.fill").foregroundStyle(.orange).padding(.horizontal, 16)
            }
            HStack {
                Button(l("Eject", "推出", "取り出す", "推出")) { Task { await card.eject() } }.disabled(card.isBusy)
                Text(l("Ejecting checks the data partition once more.", "推出时再检查一遍数据分区。", "取り出すときにデータパーティションをもう一度確認します。", "推出時再檢查一遍資料分割區。")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                CardClosingLabel()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        // The first profile is shown when the tab appears, not only when the card opens.
        .task(id: card.profiles.map(\.id)) { await card.showFiles() }
        .confirmationDialog(l("Delete \(card.selectedFiles.count) items from the card?", "从卡上删除 \(card.selectedFiles.count) 项？", "カードから \(card.selectedFiles.count) 項目を削除しますか？", "從卡上刪除 \(card.selectedFiles.count) 項？"), isPresented: $deleting) {
            Button(l("Delete", "删除", "削除", "刪除"), role: .destructive) { Task { await card.deleteSelected() } }
        } message: {
            Text(l("They are deleted from the card at once and cannot be recovered.", "它们会立即从卡上删除，无法恢复。", "カードからすぐに削除され、元に戻せません。", "它們會立即從卡上刪除，無法恢復。"))
        }
    }

    private var toolbar: some View {
        let card = model.cardModel!
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button(card.profile.map { $0.name.isEmpty ? l("Default", "默认", "デフォルト", "預設") : $0.name } ?? "—") { Task { await card.goUp(to: 0) } }
                    .buttonStyle(.link)
                ForEach(Array(card.folder.enumerated()), id: \.offset) { index, part in
                    Text("›").foregroundStyle(.secondary)
                    Button(part) { Task { await card.goUp(to: index + 1) } }.buttonStyle(.link).disabled(index + 1 == card.folder.count)
                }
            }
            .lineLimit(1)
            Spacer()
            Button(l("Add Files…", "添加文件…", "ファイルを追加…", "添加檔案…")) { chooseFiles() }
                .disabled(card.addFilesBlock != nil)
                .help(fileActionHelp(card.addFilesBlock))
            Button(l("Export To…", "导出到…", "書き出す…", "匯出到…")) { chooseExportFolder() }
                .disabled(card.exportFilesBlock != nil)
                .help(fileActionHelp(card.exportFilesBlock))
            Button(l("Delete", "删除", "削除", "刪除")) { deleting = true }
                .disabled(card.deleteFilesBlock != nil)
                .help(fileActionHelp(card.deleteFilesBlock))
        }
        .padding(10)
    }

    private var table: some View {
        @Bindable var card = model.cardModel!
        return Table(card.entries, selection: $card.selectedFiles) {
            TableColumn(l("Name", "名称", "名前", "名稱")) { entry in
                Label(entry.name, systemImage: entry.isDirectory ? "folder.fill" : "doc")
            }
            TableColumn(l("Size", "大小", "サイズ", "大小")) { entry in
                Text(entry.isDirectory ? "—" : l.bytes(entry.bytes)).foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 70, ideal: 90, max: 120)
            TableColumn(l("Modified", "修改时间", "変更日", "修改時間")) { entry in
                Text(entry.modified.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(l.locale))).foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 150, max: 200)
        }
        .contextMenu(forSelectionType: String.self) { _ in
            EmptyView()
        } primaryAction: { names in
            guard names.count == 1, let entry = card.entries.first(where: { names.contains($0.name) }), entry.isDirectory else { return }
            Task { await card.enter(entry) }
        }
        .overlay {
            switch card.filesContent {
            case .noProfiles:
                Label(l("This card has no profiles yet. Start the handheld once, then open the card again.",
                        "这张卡上还没有用户。把卡插回掌机开机一次，再重新打开这张卡。",
                        "このカードにはまだプロフィールがありません。携帯機で一度起動してから、カードを開き直してください。",
                        "這張卡上還沒有使用者。把卡插回掌機開機一次，再重新打開這張卡。"), systemImage: "person.crop.circle.badge.questionmark")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            case .loading:
                ProgressView().controlSize(.small)
            case .failed(let error):
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            case .empty:
                Text(l("This folder is empty", "这个文件夹是空的", "このフォルダは空です", "這個資料夾是空的")).foregroundStyle(.secondary)
            case .entries:
                EmptyView()
            }
        }
    }

    /// Why a file action is off, as its tooltip; empty when it is on.
    private func fileActionHelp(_ block: CardFileActionBlock?) -> String {
        switch block {
        case nil: return ""
        case .noProfile:
            return l("Choose a profile first.", "先选一个用户。", "先にプロフィールを選んでください。", "先選一個使用者。")
        case .readOnly(let reason):
            return readOnlyText(reason, l)
        case .olderSystem:
            return l("This card's system is older: files are copied to it only after Update System.", "这张卡的系统较旧：更新系统之后才能往卡上拷文件。", "このカードのシステムは古いため、システムを更新するまでファイルをコピーできません。", "這張卡的系統較舊：更新系統之後才能往卡上拷檔案。")
        case .busy:
            return l("Wait for the card to finish what it is doing.", "等卡上正在进行的操作完成。", "カードの処理が終わるまでお待ちください。", "等卡上正在進行的操作完成。")
        case .loading:
            return l("The folder is still being read.", "还在读取这个文件夹。", "フォルダを読み込み中です。", "還在讀取這個資料夾。")
        case .nothingSelected:
            return l("Select files or folders first.", "先选中文件或文件夹。", "先にファイルまたはフォルダを選んでください。", "先選取檔案或資料夾。")
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = l("Add", "添加", "追加", "添加")
        panel.message = l("Choose files or folders to copy to the card.", "选择要拷进卡的文件或文件夹。", "カードにコピーするファイルまたはフォルダを選んでください。", "選擇要拷進卡的檔案或資料夾。")
        let card = model.cardModel!
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in await card.addFiles(urls) }
        }
    }

    private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = l("Export", "导出", "書き出す", "匯出")
        panel.message = l("Choose the folder on this Mac to copy them into.", "选择这台 Mac 上要拷到的文件夹。", "コピー先となるこの Mac のフォルダを選んでください。", "選擇這台 Mac 上要拷到的資料夾。")
        let card = model.cardModel!
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await card.export(to: url) }
        }
    }
}

// MARK: Writing

struct CardRunView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let run: CardModel.Run

    var body: some View {
        Form {
            SwiftUI.Section(run.title) {
                ForEach(Array(run.steps.enumerated()), id: \.offset) { index, step in
                    HStack(spacing: 10) {
                        Group {
                            if index < run.current {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else if index == run.current {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "circle").foregroundStyle(.tertiary)
                            }
                        }
                        .frame(width: 18)
                        Text(step).fontWeight(index == run.current ? .semibold : .regular).foregroundStyle(index > run.current ? .secondary : .primary)
                        Spacer()
                        if index == run.current, let fraction = run.fraction {
                            Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                ProgressView(value: progress)
            }
            SwiftUI.Section {
                HStack {
                    Button(l("Stop", "停止", "停止", "停止"), role: .destructive) { model.cardModel.stop() }
                        .disabled(!run.stoppable)
                    Text(l("Nothing is written if a check fails. Stop ends the write before its next step; apps already installed stay installed. If the card is removed mid-install, the handheld finishes or undoes that app at its next start.",
                           "检查不通过时不写。停止会在下一步之前结束写入，已经装好的应用会保留。装到一半拔卡的话，掌机下次开机时会把那个应用装完或还原。",
                           "確認に失敗した場合は書き込みません。停止すると次の手順の前で書き込みを終え、インストール済みのアプリはそのまま残ります。インストール中にカードを抜いた場合、そのアプリは携帯機の次回起動時に完了するか元に戻ります。",
                           "檢查不通過時不寫。停止會在下一步之前結束寫入，已經裝好的應用會保留。裝到一半拔卡的話，掌機下次開機時會把那個應用裝完或還原。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var progress: Double {
        guard !run.steps.isEmpty else { return 0 }
        return min(1, (Double(run.current) + (run.fraction ?? 0)) / Double(run.steps.count))
    }
}

/// One app a write changed, and how it went: "SuperTux · Installed 0.6.3 · ★ on Home".
struct CardAppResultRow: View {
    @Environment(\.l) private var l
    let result: CardModel.AppResult

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.name).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch result.status {
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .notDone: "circle.dashed"
        }
    }

    private var color: Color {
        switch result.status {
        case .done: .green
        case .failed: .red
        case .notDone: .secondary
        }
    }

    private var detail: String {
        let version = result.version ?? ""
        switch result.status {
        case .failed(let reason):
            return reason
        case .notDone:
            return l("Not done", "没完成", "未完了", "沒完成")
        case .done:
            var text: String
            switch result.action {
            case .install:
                text = l("Installed \(version)", "已安装 \(version)", "\(version) をインストール", "已安裝 \(version)")
            case .update(let from):
                text = from.map { l("Updated \($0) → \(version)", "已从 \($0) 更新到 \(version)", "\($0) → \(version) に更新", "已從 \($0) 更新到 \(version)") }
                    ?? l("Updated to \(version)", "已更新到 \(version)", "\(version) に更新", "已更新到 \(version)")
            case .uninstall:
                text = l("Uninstalled; saves are kept", "已卸载，存档都保留", "アンインストール（セーブデータは保持）", "已解除安裝，存檔都保留")
            case .assetAdd(let slot):
                text = l("Added expansion pack \(slot)", "已添加扩展包 \(slot)", "拡張パック \(slot) を追加", "已新增擴充包 \(slot)")
            case .assetRemove(let slot):
                text = l("Removed expansion pack \(slot)", "已移除扩展包 \(slot)", "拡張パック \(slot) を削除", "已移除擴充包 \(slot)")
            }
            if result.starred { text += l(" · ★ on Home", " · 已在首页标 ★", " · ホームに ★", " · 已在首頁標 ★") }
            return text
        }
    }
}

struct CardDoneView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let done: CardModel.Done

    // Keep short results centered. Neither a long app list nor a verbose eject
    // error should push the title or the action buttons out of the window.
    private func scrollIfNeeded<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ViewThatFits(in: .vertical) {
            content()
            ScrollView { content() }
        }
        .frame(maxWidth: 460)
    }

    var body: some View {
        let card = model.cardModel!
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(.green)
            VStack(spacing: 4) {
                Text(done.title).font(.title3.bold()).multilineTextAlignment(.center)
                let count = done.apps.count
                if count > 1 {
                    Text(l("\(count) changes", "\(count) 项更改", "\(count) 件の変更", "\(count) 項更改")).foregroundStyle(.secondary)
                }
            }
            if !done.apps.isEmpty {
                scrollIfNeeded {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(done.apps) { result in CardAppResultRow(result: result) }
                    }
                    .padding(12)
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if let problem = done.ejectProblem {
                // The normal detail can say the card is safe to remove. Wait for a successful eject.
                scrollIfNeeded {
                    Label(l("The card could not be ejected: \(problem). Eject it again, or eject it in Finder, before taking it out.",
                            "这张卡没能推出：\(problem)。取出前请再推出一次，或在访达里推出。",
                            "カードを取り出せませんでした：\(problem)。抜く前にもう一度取り出すか、Finder で取り出してください。",
                            "這張卡沒能推出：\(problem)。取出前請再推出一次，或在 Finder 裡推出。"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    Button(l("Done", "完成", "完了", "完成")) { card.dismissResult() }
                        .disabled(card.isEjectingAgain)
                    Button(l("Eject Again", "再推出一次", "もう一度取り出す", "再推出一次")) { Task { await card.ejectAgain() } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(card.isEjectingAgain)
                    if card.isEjectingAgain { ProgressView().controlSize(.small) }
                }
                .padding(.top, 6)
            } else {
                Text(done.detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
                Button(l("Done", "完成", "完了", "完成")) { card.dismissResult() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 6)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
