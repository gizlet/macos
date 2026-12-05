import GizletCore
import SwiftUI

struct FlashView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var choosingFile = false

    var body: some View {
        @Bindable var flash = model.flashModel
        Form {
            SwiftUI.Section(l("Image", "镜像", "イメージ", "映像檔")) {
                let boards = flash.installed.keys.sorted { $0.id < $1.id }
                Picker(l("Source", "来源", "入手元", "來源"), selection: Binding(get: {
                    if case .file = flash.source { return 1 }
                    return 0
                }, set: { choice in
                    if choice == 0 { flash.source = .cached(boards.first ?? .r36s) } else { choosingFile = true }
                })) {
                    Text(l("Downloaded Gizlet OS image", "已下载的质子 OS 镜像", "保存済みGizlet OSイメージ", "已下載的質子 OS 映像檔")).tag(0)
                    Text(l("Local file…", "本地文件…", "ローカルファイル…", "本地檔案…")).tag(1)
                }
                .pickerStyle(.radioGroup)
                .disabled(flash.isBusy)
                switch flash.source {
                case .cached(let board):
                    if let tag = flash.installed[board]?.releaseTag, boards.count == 1 {
                        LabeledContent(l("Image", "镜像", "イメージ", "映像檔"), value: "\(board.model.uppercased()) · \(tag)")
                    } else if !boards.isEmpty {
                        Picker(l("Image", "镜像", "イメージ", "映像檔"), selection: Binding(get: { board }, set: { flash.source = .cached($0) })) {
                            ForEach(boards, id: \.self) { option in
                                Text("\(option.model.uppercased()) · \(flash.installed[option]?.releaseTag ?? "")").tag(option)
                            }
                        }.disabled(flash.isBusy)
                    } else {
                        Text(l("Download a system image in Updates to use it here.", "在「更新」下载系统镜像后，即可在这里刷写。", "「更新」でシステムイメージをダウンロードすると、ここで書き込めます。", "在「更新」下載系統映像檔後，即可在這裡刷寫。")).foregroundStyle(.secondary)
                        Button(l("Open Updates", "前往更新", "更新を開く", "前往更新")) { model.section = .updates }
                    }
                case .file(let url):
                    LabeledContent(l("File", "文件", "ファイル", "檔案"), value: url.lastPathComponent)
                    if let prepared = flash.prepared, !prepared.isGizletR36S {
                        Label(l("This image does not look like Gizlet OS for the R36S or R36MAX2.", "这个镜像看起来不是 R36S 或 R36MAX2 的质子 OS。", "このイメージはR36S・R36MAX2用のGizlet OSではない可能性があります。", "這個映像檔看起來不是 R36S 或 R36MAX2 的質子 OS。"), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
            }

            SwiftUI.Section {
                if flash.listedDisks.isEmpty {
                    Label(l("Insert the handheld’s SD card, using a card reader if needed.", "请插入掌机的 SD 卡，必要时使用读卡器。", "携帯機のSDカードを挿入してください。必要に応じてカードリーダーを使ってください。", "請插入掌機的 SD 卡，必要時使用讀卡機。"), systemImage: "sdcard")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(flash.listedDisks) { disk in
                        DiskRow(disk: disk, selected: flash.selection == disk.bsdName)
                            .contentShape(Rectangle())
                            .onTapGesture { if flash.problem(disk) == nil && !flash.isBusy { flash.selection = disk.bsdName } }
                    }
                }
            } header: {
                Text(l("Card", "卡片", "カード", "卡片"))
            } footer: {
                Text(l("The startup disk and internal disks are never listed as choices.", "启动磁盘和内置磁盘永远不会作为可选项。", "起動ディスクと内蔵ディスクは選択肢に表示されません。", "啟動磁碟和內置磁碟永遠不會作為可選項。")).foregroundStyle(.secondary)
            }

            SwiftUI.Section { FlashProgress() }
        }
        .formStyle(.grouped)
        .navigationTitle(l("Flash", "刷机", "カード書き込み", "刷寫"))
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.diskImage, .data], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                _ = url.startAccessingSecurityScopedResource()
                flash.source = .file(url)
            }
        }
        .alert(confirmTitle, isPresented: Binding(get: { flash.confirming != nil }, set: { if !$0 { flash.confirming = nil } })) {
            if flash.confirming?.isUnusuallyLarge == true {
                TextField(flash.confirming?.bsdName ?? "", text: $flash.typedName)
            }
            Button(flash.keepingData ? l("Update", "更新", "更新", "更新") : l("Erase and Write", "清空并写入", "消去して書き込む", "清空並寫入"),
                   role: flash.keepingData ? nil : .destructive) {
                if let disk = flash.confirming {
                    let keepData = flash.keepingData
                    Task { await flash.write(confirmed: disk.identity, keepData: keepData) }
                }
            }
            .disabled(flash.confirming?.isUnusuallyLarge == true && flash.typedName != flash.confirming?.bsdName)
            Button(l("Cancel", "取消", "キャンセル", "取消"), role: .cancel) { flash.confirming = nil }
        } message: {
            Text(confirmMessage)
        }
    }

    private var confirmTitle: String {
        let name = model.flashModel.confirming?.displayName ?? ""
        if model.flashModel.keepingData {
            return l("Update \(name)?", "更新 \(name)？", "\(name)を更新しますか？", "更新 \(name)？")
        }
        return l("Erase \(name)?", "清空\(name)？", "\(name)を消去しますか？", "清空\(name)？")
    }

    private var confirmMessage: String {
        guard let disk = model.flashModel.confirming else { return "" }
        let volumes = disk.volumeNames.isEmpty ? "" : l(" (\(disk.volumeNames.joined(separator: ", ")))", "（\(disk.volumeNames.joined(separator: "、"))）", "（\(disk.volumeNames.joined(separator: ", "))）", "（\(disk.volumeNames.joined(separator: "、"))）")
        let keepData = model.flashModel.keepingData
        var text = keepData
            ? l("Update \(disk.bsdName), \(l.bytes(disk.size))\(volumes). Installed Gizlets, profiles, saves, Wi-Fi networks and settings are kept.",
                "更新 \(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)，保留已安装的 Gizlets、用户资料、存档、Wi-Fi 网络和设置。",
                "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)を更新します。インストール済みのGizlet、プロフィール、セーブデータ、Wi-Fiネットワークと設定を保持します。",
                "更新 \(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)，保留已安裝的 Gizlets、使用者資料、存檔、Wi-Fi 網路和設定。")
            : l("Everything on \(disk.bsdName), \(l.bytes(disk.size))\(volumes), is erased and cannot be recovered. macOS asks for an administrator password to write it.",
                     "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)上的所有数据都会被清除，无法恢复。写入时 macOS 会要求输入管理员密码。", "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)のデータはすべて消去され、復元できません。書き込み時にmacOSが管理者パスワードを求めます。", "\(disk.bsdName)（\(l.bytes(disk.size))）\(volumes)上的所有資料都會被清除，無法恢復。寫入時 macOS 會要求輸入管理員密碼。")
        if disk.isUnusuallyLarge {
            text += l("\n\nThis disk is over 256 GB, which a TF card rarely is. Type \(disk.bsdName) to confirm.",
                      "\n\n这个磁盘超过 256 GB，TF 卡很少这么大。请输入 \(disk.bsdName) 以确认。", "\n\nこのディスクは256 GBを超えています。TFカードとしては大きいため、確認のため「\(disk.bsdName)」と入力してください。", "\n\n這個磁碟超過 256 GB，TF 卡很少這麼大。請輸入 \(disk.bsdName) 以確認。")
        }
        if !keepData && disk.volumeNames.contains("ROMS") {
            text += l("\n\nThis looks like a stock ArkOS card; its games will be lost.", "\n\n这看起来是原厂 ArkOS 卡，上面的游戏会全部丢失。", "\n\n出荷時のArkOSカードと思われます。保存されているゲームは失われます。", "\n\n這看起來是原廠 ArkOS 卡，上面的遊戲會全部丟失。")
        }
        return text
    }
}

struct DiskRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let disk: DiskInfo
    let selected: Bool

    var body: some View {
        let flash = model.flashModel!
        let problem = flash.problem(disk)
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
        }
        .opacity(problem == nil ? 1 : 0.55)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private func details(_ problem: String?) -> String {
        var parts = [disk.bsdName]
        if !disk.volumeNames.isEmpty { parts.append(disk.volumeNames.joined(separator: ", ")) }
        if let problem { parts.append(l("cannot be written: \(problem)", "不可写入：\(problem)", "書き込み不可：\(problem)", "不可寫入：\(problem)")) }
        return parts.joined(separator: " · ")
    }
}

struct FlashProgress: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let flash = model.flashModel!
        VStack(alignment: .leading, spacing: 12) {
            steps(flash.step)
            HStack {
                switch flash.step {
                case .done, .failed, .doneNotEjected:
                    Button(l("Done", "完成", "完了", "完成")) { flash.reset() }
                case .writing, .verifying:
                    Button(l("Stop", "停止", "停止", "停止"), role: .destructive) { flash.cancel() }
                default:
                    EmptyView()
                }
                Spacer()
                let canUpdate = flash.selectedDisk?.volumeNames.contains("GIZLETBOOT") == true
                let disabled = (flash.selectedDisk.map { flash.problem($0) != nil } ?? true) || flash.isBusy || !flash.sourceReady
                Button(l("Erase and Write…", "清空并写入…", "消去して書き込む…", "清空並寫入…")) {
                    Task { await flash.requestWrite() }
                }
                .disabled(disabled)
                if canUpdate {
                    Button(l("Update Card…", "更新卡片…", "カードを更新…", "更新卡片…")) {
                        Task { await flash.requestWrite(keepData: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(disabled)
                }
            }
        }
    }

    @ViewBuilder private func steps(_ step: FlashModel.Step) -> some View {
        switch step {
        case .idle:
            Text(l("Checks the image, writes the card, then reads it all back to compare.", "先校验镜像，再写入卡片，最后完整读回比对。", "イメージを検証してカードに書き込み、読み戻して一致を確認します。", "先驗證映像檔，再寫入卡片，最後完整讀取比對。")).foregroundStyle(.secondary)
        case .preparing(let phase, let fraction):
            row(phase == .downloading ? l("Downloading the image", "正在下载镜像", "イメージをダウンロード中", "正在下載映像檔") : phase == .verifying ? l("Checking the image", "正在校验镜像", "イメージを検証中", "正在驗證映像檔") : l("Unpacking and checking the image", "正在解压并校验镜像", "イメージを展開・検証中", "正在解壓並驗證映像檔"), fraction)
        case .authorizing:
            row(l("Waiting for administrator authorization", "等待管理员授权", "管理者の承認を待っています", "等待管理員授權"), nil)
        case .writing(let fraction):
            row(l("Writing", "正在写入", "書き込み中", "正在寫入"), fraction)
        case .verifying(let fraction):
            row(l("Reading back and comparing", "正在读回比对", "読み戻して検証中", "正在讀取比對"), fraction)
        case .done(let name, let keepData):
            Label(keepData
                  ? l("\(name) is updated, your data was kept, and the card is safe to remove.",
                      "\(name) 已更新，数据已保留，可以安全取出。", "\(name)を更新しました。データは保持されています。カードを取り出せます。",
                      "\(name) 已更新，資料已保留，可以安全取出。")
                  : l("\(name) is written and verified. You can remove the card and put it in your handheld.",
                    "\(name) 已写入并校验，可以取出并插入掌机。", "\(name)への書き込みと検証が完了しました。カードを取り外して携帯機に挿入できます。", "\(name) 已寫入並驗證，可以取出並插入掌機。"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .doneNotEjected(let name, _, _):
            VStack(alignment: .leading, spacing: 8) {
                Label(l("\(name) is written and verified, but it could not be ejected: a window or app is still using it. Close it, then eject the card before removing it.",
                        "\(name) 已写入并校验，但无法推出：仍有窗口或应用在使用它。请关闭后推出卡片，再取出。", "\(name)への書き込みと検証が完了しましたが、ウィンドウまたはアプリが使用中のため取り出せません。閉じてからカードを取り出してください。", "\(name) 已寫入並驗證，但無法推出：仍有窗口或應用在使用它。請關閉後推出卡片，再取出。"),
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Button(l("Eject", "推出", "取り出す", "推出")) { Task { await model.flashModel.ejectAgain() } }
            }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }

    private func row(_ title: String, _ fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if let fraction {
                ProgressView(value: fraction) { EmptyView() } currentValueLabel: { Text(fraction.formatted(.percent.precision(.fractionLength(0)))) }
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
