import AppKit
import GizletCore
import SwiftUI
import UniformTypeIdentifiers

/// Zero-elevation diagnostic sheet for inspecting `GIZLETBOOT` boot logs,
/// onboard `emmc-*.dtb` dumps, or read-only stock TF card DTBs.
struct BootLogsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss

    let disk: DiskInfo

    @State private var report: BootLogReport?
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var showDiagnostics = false
    @State private var feedback: String?
    @State private var errorMessage: String?
    @State private var cardRemoved = false

    private var currentDisk: DiskInfo? {
        model.flashModel.disks.first { $0.identity == disk.identity }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let report {
                        statusSection(report)
                        filesSection(report)
                        if let feedback {
                            Label(feedback, systemImage: "checkmark.circle.fill")
                                .font(.callout)
                                .foregroundStyle(.green)
                        }
                        if let errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                        previewSection(report)
                        if report.isGizletCard {
                            diagnosticsSection(report)
                        }
                    } else if isLoading {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(l("Reading boot logs…", "正在读取启动日志…", "起動ログを読み込んでいます…", "正在讀取啟動日誌…"))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 160)
                    }
                }
                .padding(18)
            }
            Divider()
            footer
        }
        .frame(minWidth: 660, idealWidth: 720, minHeight: 540, idealHeight: 640)
        .task {
            await reload()
        }
        .onChange(of: model.flashModel.disks) { _, disks in
            let stillPresent = disks.contains { $0.identity == disk.identity }
            if !stillPresent {
                cardRemoved = true
            } else if cardRemoved {
                cardRemoved = false
                Task { await reload() }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l("Boot Logs", "启动日志", "起動ログ", "啟動日誌"))
                    .font(.headline)
                Text("\(disk.displayName) · \(disk.bsdName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let report {
                CardTag(text: report.stage.rawValue, color: stageColor(report.stage))
            }
            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help(l("Refresh", "刷新", "再読み込み", "重新整理"))
            .disabled(isLoading || isWorking || cardRemoved)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: - Stage Explanation

    @ViewBuilder
    private func statusSection(_ report: BootLogReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if cardRemoved {
                Label(l("The card was removed. Reinsert it and reopen Boot Logs to continue.",
                        "卡片已被拔出。重新插入并再次打开「启动日志」以继续。",
                        "カードが取り外されました。挿し直してから起動ログを開き直してください。",
                        "卡片已被拔出。重新插入並再次開啟「啟動日誌」以繼續。"),
                      systemImage: "eject.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else {
                Text(stageHint(report))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - File List

    private func filesSection(_ report: BootLogReport) -> some View {
        let totalSize = report.files.reduce(UInt64(0)) { $0 &+ $1.size }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(l("Log & Hardware Files on Card", "卡上的日志与硬件文件", "カード上のログとハードウェアファイル", "卡上的日誌與硬體檔案"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if !report.files.isEmpty {
                    Text(l("(\(report.files.count) · \(l.bytes(totalSize)))",
                           "（\(report.files.count) 项 · \(l.bytes(totalSize))）",
                           "（\(report.files.count) 件 · \(l.bytes(totalSize))）",
                           "（\(report.files.count) 項 · \(l.bytes(totalSize))）"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    revealInFinder(report)
                } label: {
                    Label(l("Reveal in Finder", "在访达中显示", "Finderで表示", "在 Finder 中顯示"), systemImage: "folder")
                }
                .controlSize(.small)
                .disabled(report.primaryVolume == nil || cardRemoved)
            }

            VStack(spacing: 0) {
                if report.files.isEmpty {
                    HStack {
                        Text(report.primaryVolume != nil
                             ? l("No log files found yet (you can still open the volume in Finder to inspect).",
                                 "未找到日志文件（仍可点击右上角在访达中打开卷根目录检查）。",
                                 "ログファイルはまだ見つかりません（右上のボタンから Finder でボリュームを確認できます）。",
                                 "尚未找到日誌檔案（仍可點選右上角在 Finder 中開啟卷根目錄檢查）。")
                             : l("No mounted FAT volume was found on this card.",
                                 "未在这张卡上发现已挂载的 FAT 卷。",
                                 "このカードにマウント済みの FAT ボリュームが見つかりません。",
                                 "未在這張卡上發現已掛載的 FAT 卷。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                } else {
                    ForEach(Array(report.files.enumerated()), id: \.element.id) { index, file in
                        if index > 0 {
                            Divider()
                        }
                        fileRow(file)
                    }
                }
            }
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator.opacity(0.6)))
        }
    }

    private func fileRow(_ file: BootLogFile) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(file.displayName)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                Text("\(l.bytes(file.size)) · \(fileKindText(file.kind))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if file.isOpenable {
                Button(l("Open", "打开", "開く", "開啟")) {
                    openFile(file)
                }
                .controlSize(.small)
                .disabled(cardRemoved)
            }
            Button(l("Locate", "定位", "表示", "定位")) {
                locateFile(file)
            }
            .controlSize(.small)
            .disabled(cardRemoved)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    // MARK: - Summary Preview

    private func previewSection(_ report: BootLogReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(l("Summary Preview (Ready to Copy)", "日志摘要预览（可直接复制发送）", "要約プレビュー（コピーして送信可能）", "日誌摘要預覽（可直接複製傳送）"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(report.summary.count) / \(CardBootLogs.maxSummaryLength)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(report.summary)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 170, maxHeight: 230)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator.opacity(0.6)))
        }
    }

    // MARK: - Diagnostic Boot Options (GIZLETBOOT Only)

    private var isWriteProtectedCard: Bool {
        !(currentDisk ?? disk).isWritable
    }

    private var writableGizletVolume: BootLogVolume? {
        guard !cardRemoved,
              let liveDisk = currentDisk,
              liveDisk.isWritable,
              model.flashModel.problem(liveDisk) == nil,
              let volume = report?.primaryVolume,
              volume.isGizletBoot,
              volume.isWritable,
              let liveVolume = liveDisk.volumes.first(where: {
                  $0.mountPoint == volume.mountPoint
                      && (volume.partitionBSDName == nil || $0.bsdName == volume.partitionBSDName)
              }) else {
            return nil
        }
        return BootLogVolume(
            name: liveVolume.name ?? volume.name,
            kind: liveVolume.kind ?? volume.kind,
            mountPoint: volume.mountPoint,
            isWritable: liveDisk.isWritable,
            partitionBSDName: liveVolume.bsdName,
            diskIdentity: liveDisk.identity
        )
    }

    private func diagnosticsSection(_ report: BootLogReport) -> some View {
        let writable = writableGizletVolume != nil && !isWorking
        return DisclosureGroup(
            isExpanded: $showDiagnostics,
            content: {
                VStack(alignment: .leading, spacing: 10) {
                    if isWriteProtectedCard {
                        Label(l("This card is write-protected; diagnostic boot options cannot be changed.",
                                "这张卡已写保护，无法修改诊断启动选项。",
                                "このカードは書き込み禁止のため、診断起動オプションは変更できません。",
                                "這張卡已寫入保護，無法修改診斷開機選項。"),
                              systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle(isOn: Binding(
                        get: { report.diagnosticOptions.diagSafe },
                        set: { enabled in Task { await setDiagSafe(enabled) } }
                    )) {
                        Text(l("Enable safe diagnostic boot (diag-safe: disables cpufreq + locks TF1 to 3.3V)",
                               "启用安全诊断启动（diag-safe：禁调频 + 锁 TF1 3.3V）",
                               "セーフ診断起動を有効化（diag-safe：cpufreq 無効化 + TF1 を 3.3V 固定）",
                               "啟用安全診斷開機（diag-safe：停用調頻 + 鎖定 TF1 3.3V）"))
                            .font(.callout)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!writable)

                    HStack(spacing: 10) {
                        Picker(
                            l("Temporary force board:", "临时强制板型：", "一時的なボード固定：", "暫時強制板型："),
                            selection: Binding<DiagnosticForceBoard?>(
                                get: { report.diagnosticOptions.forceBoard },
                                set: { board in Task { await setForceBoard(board) } }
                            )
                        ) {
                            Text(l("Auto-detect (default)", "自动探测（默认）", "自動判定（既定）", "自動偵測（預設）"))
                                .tag(Optional<DiagnosticForceBoard>.none)
                            Text("force-g80c (G80C / Type 2)").tag(Optional(DiagnosticForceBoard.g80c))
                            Text("force-r36s-v20 (V20 / Type 1)").tag(Optional(DiagnosticForceBoard.r36sV20))
                            Text("force-r36s (R36S / V30)").tag(Optional(DiagnosticForceBoard.r36s))
                            Text("force-r36max-1024 (R36MAX2)").tag(Optional(DiagnosticForceBoard.r36max1024))
                        }
                        .disabled(!writable)

                        Spacer()

                        Button(l("Clear Old Logs", "清空旧日志", "古いログを消去", "清除舊日誌")) {
                            Task { await clearOldLogs() }
                        }
                        .controlSize(.small)
                        .help(l("Removes old root logs, eMMC dumps, and files in diagnostics/ while keeping setup.ini and boot flags.",
                                "删除根目录旧日志、eMMC 提取文件与 diagnostics/ 中的诊断快照，保留 setup.ini 与启动标志。",
                                "ルート上の古いログ・eMMC ダンプ・diagnostics/ 内のスナップショットを消去します（setup.ini や起動フラグは保持）。",
                                "刪除根目錄舊日誌、eMMC 擷取檔案與 diagnostics/ 中的診斷快照，保留 setup.ini 與開機旗標。"))
                        .disabled(!writable || report.files.isEmpty)
                    }
                }
                .padding(.top, 8)
            },
            label: {
                Text(l("Diagnostic Boot Options (writes to GIZLETBOOT, no password needed)",
                       "诊断启动选项（直接写 GIZLETBOOT，无需管理员密码）",
                       "診断起動オプション（GIZLETBOOT へ直接書き込み・パスワード不要）",
                       "診斷開機選項（直接寫入 GIZLETBOOT，無需管理員密碼）"))
                    .font(.callout.weight(.medium))
            }
        )
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator.opacity(0.6)))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button(l("Export Bundle (.zip)…", "导出日志包 (.zip)…", "ログを書き出す (.zip)…", "匯出日誌包 (.zip)…")) {
                exportZip()
            }
            .disabled(report == nil || isWorking || cardRemoved)

            Spacer()

            Button(l("Close", "关闭", "閉じる", "關閉")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(l("Copy Summary", "复制摘要", "要約をコピー", "複製摘要")) {
                copySummary()
            }
            .buttonStyle(.borderedProminent)
            .disabled(report == nil)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: - Actions

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        let targetDisk = currentDisk ?? disk
        let version = model.updateModel.currentVersion
        let loaded = await Task.detached(priority: .userInitiated) {
            CardBootLogs.inspect(disk: targetDisk, appVersion: version)
        }.value
        report = loaded
    }

    private func revealInFinder(_ report: BootLogReport) {
        errorMessage = nil
        if let first = report.files.first, FileManager.default.fileExists(atPath: first.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([first.url])
            return
        }
        if let volume = report.primaryVolume, FileManager.default.fileExists(atPath: volume.mountPoint.path) {
            NSWorkspace.shared.open(volume.mountPoint)
            return
        }
        errorMessage = l("The volume is no longer mounted.", "该卷已不再挂载。", "ボリュームがマウントされていません。", "該卷已不再掛載。")
        Task { await reload() }
    }

    private func openFile(_ file: BootLogFile) {
        errorMessage = nil
        guard FileManager.default.fileExists(atPath: file.url.path) else {
            errorMessage = l("\(file.displayName) is no longer available.", "\(file.displayName) 已不可用。", "\(file.displayName) が見つかりません。", "\(file.displayName) 已無法使用。")
            Task { await reload() }
            return
        }
        NSWorkspace.shared.open(file.url)
    }

    private func locateFile(_ file: BootLogFile) {
        errorMessage = nil
        guard FileManager.default.fileExists(atPath: file.url.path) else {
            errorMessage = l("\(file.displayName) is no longer available.", "\(file.displayName) 已不可用。", "\(file.displayName) が見つかりません。", "\(file.displayName) 已無法使用。")
            Task { await reload() }
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

    private func copySummary() {
        guard let text = report?.summary else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) {
            errorMessage = nil
            feedback = l("Copied to clipboard", "已复制到剪贴板", "クリップボードにコピーしました", "已複製到剪貼簿")
        }
    }

    private func exportZip() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        let stamp = Self.exportTimestamp()
        panel.nameFieldStringValue = report.isGizletCard
            ? "gizlet-boot-logs-\(stamp).zip"
            : "stock-card-dtb-\(stamp).zip"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        isWorking = true
        errorMessage = nil
        feedback = nil
        let snapshot = report
        Task {
            defer { isWorking = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try CardBootLogs.exportZip(report: snapshot, to: destination)
                }.value
                feedback = l("Exported \(destination.lastPathComponent)",
                             "已导出 \(destination.lastPathComponent)",
                             "\(destination.lastPathComponent) を書き出しました",
                             "已匯出 \(destination.lastPathComponent)")
            } catch {
                errorMessage = l.describe(error)
            }
        }
    }

    private func setDiagSafe(_ enabled: Bool) async {
        guard !isWorking, enabled != report?.diagnosticOptions.diagSafe, let volume = writableGizletVolume else { return }
        isWorking = true
        errorMessage = nil
        feedback = nil
        defer { isWorking = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                try CardBootLogs.setDiagSafe(enabled, on: volume)
            }.value
            await reload()
        } catch {
            errorMessage = l.describe(error)
        }
    }

    private func setForceBoard(_ board: DiagnosticForceBoard?) async {
        guard !isWorking, board != report?.diagnosticOptions.forceBoard, let volume = writableGizletVolume else { return }
        isWorking = true
        errorMessage = nil
        feedback = nil
        defer { isWorking = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                try CardBootLogs.setForceBoard(board, on: volume)
            }.value
            await reload()
        } catch {
            errorMessage = l.describe(error)
        }
    }

    private func clearOldLogs() async {
        guard !isWorking, let volume = writableGizletVolume else { return }
        isWorking = true
        errorMessage = nil
        feedback = nil
        defer { isWorking = false }
        do {
            let removed = try await Task.detached(priority: .userInitiated) {
                try CardBootLogs.clearOldLogs(on: volume)
            }.value
            await reload()
            if removed.isEmpty {
                feedback = l("No old log files to clear.", "没有可清空的旧日志文件。", "消去する古いログはありません。", "沒有可清除的舊日誌檔案。")
            } else {
                feedback = l("Cleared old logs and diagnostics/ snapshots. Put the card back in the handheld, power it on for 15 seconds, then reopen Boot Logs.",
                             "已清空旧日志与 diagnostics/ 诊断快照。请将卡插回掌机通电 15 秒，再插回电脑重新打开「启动日志…」。",
                             "古いログと diagnostics/ スナップショットを消去しました。カードを携帯機に戻して15秒ほど起動してから、もう一度起動ログを開いてください。",
                             "已清除舊日誌與 diagnostics/ 診斷快照。請將卡插回掌機通電 15 秒，再插回電腦重新開啟「啟動日誌…」。")
            }
        } catch {
            errorMessage = l.describe(error)
        }
    }

    // MARK: - Presentation Helpers

    private func stageColor(_ stage: BootLogStage) -> Color {
        switch stage {
        case .stage0NoBootLog, .stage1UBootHalt: .red
        case .stage1UBootOnly: .orange
        case .stage2LinuxBooted: .green
        case .stockCard: .purple
        }
    }

    private func stageHint(_ report: BootLogReport) -> String {
        switch report.stage {
        case .stage0NoBootLog:
            return l("No boot logs were found in GIZLETBOOT yet: the handheld may not have been powered on with this card, battery voltage may be below 3.3V, or boot stopped before U-Boot.",
                     "GIZLETBOOT 中尚未发现启动日志：可能未上机通电、电池电压低于 3.3 V，或卡死在 BootROM / DDR 初始化阶段。",
                     "GIZLETBOOT に起動ログがまだありません。未起動、バッテリー電圧が 3.3V 未満、または U-Boot より前の段階で停止した可能性があります。",
                     "GIZLETBOOT 中尚未發現啟動日誌：可能尚未上機通電、電池電壓低於 3.3 V，或卡死在 BootROM / DDR 初始化階段。")
        case .stage1UBootHalt:
            if report.uboot?.gizletStage?.lowercased() == "low-battery" {
                let mv = report.uboot?.vbatMillivolts.map { " (\($0) mV)" } ?? ""
                return l("U-Boot halted early due to low battery\(mv), but wrote hardware diagnostics to uboot.log before shutting down. Charge the handheld and try again.",
                         "U-Boot 检测到电池电量过低\(mv)已提前停机，但停机前已写出 uboot.log 硬件指纹。请充电后再开机测试。",
                         "バッテリー低下\(mv)のため U-Boot が早期停止しましたが、停止前にハードウェア情報を uboot.log に記録しました。充電してから再試行してください。",
                         "U-Boot 偵測到電池電量過低\(mv)已提前停機，但停機前已寫出 uboot.log 硬體指紋。請充電後再開機測試。")
            }
            let st = report.uboot?.gizletStage ?? "halted"
            return l("U-Boot halted at stage “\(st)” before starting Linux, and recorded hardware diagnostics in uboot.log.",
                     "U-Boot 在阶段「\(st)」停机、未能进入 Linux，但已将硬件指纹写入 uboot.log。",
                     "U-Boot が「\(st)」段階で停止し Linux に進めませんでしたが、ハードウェア情報を uboot.log に記録しました。",
                     "U-Boot 在階段「\(st)」停機、未能進入 Linux，但已將硬體指紋寫入 uboot.log。")
        case .stage1UBootOnly:
            if !report.inspectedDTBs.isEmpty {
                return l("Linux did not finish starting, but U-Boot recorded the full hardware fingerprint and extracted stock DTB(s) from onboard eMMC. Share the files or copy the summary below, or enable diag-safe to retry.",
                         "单次开机虽未进入 Linux，但 U-Boot 已写入完整硬件指纹并自动从板载 eMMC 提取了原厂 DTB。可直接打开目录发文件、复制下方摘要，或开启 diag-safe 复测。",
                         "Linux の起動は完了しませんでしたが、U-Boot がハードウェア情報と内蔵 eMMC の純正 DTB を記録しました。ファイルを共有するか下の要約をコピーしてください。diag-safe で再テストもできます。",
                         "單次開機雖未進入 Linux，但 U-Boot 已寫入完整硬體指紋並自動從板載 eMMC 擷取了原廠 DTB。可直接開啟目錄傳送檔案、複製下方摘要，或啟用 diag-safe 複測。")
            }
            return l("U-Boot wrote uboot.log, but gizlet.log is missing (kernel stopped early). Copy the summary below, or enable diag-safe in Diagnostic Boot Options and boot once more.",
                     "U-Boot 已写出 uboot.log，但缺少 gizlet.log（停在 Linux 早期）。可复制下方摘要，或在下方折叠区开启 diag-safe 后再开机复测一次。",
                     "uboot.log は記録されていますが gizlet.log がありません（Linux 起動初期で停止）。下の要約をコピーするか、診断起動オプションで diag-safe を有効にして再起動してください。",
                     "U-Boot 已寫出 uboot.log，但缺少 gizlet.log（停在 Linux 早期）。可複製下方摘要，或在下方摺疊區啟用 diag-safe 後再開機複測一次。")
        case .stage2LinuxBooted:
            return l("Both U-Boot and Linux boot logs were read (including display probe, DRM, audio, and dmesg). Open files locally, reveal the folder, or copy the summary below.",
                     "已读到完整 U-Boot 与 Linux 启动日志（含读屏 ID、DRM、声卡与 dmesg）。可本地打开查看、在访达中打开目录或一键复制摘要。",
                     "U-Boot と Linux の起動ログを両方読み取りました（ディスプレイ ID、DRM、オーディオ、dmesg を含む）。ファイルを開くか、要約をコピーしてください。",
                     "已讀到完整 U-Boot 與 Linux 啟動日誌（含讀屏 ID、DRM、音效卡與 dmesg）。可本地開啟查看、在 Finder 中開啟目錄或一鍵複製摘要。")
        case .stockCard:
            return l("Stock / other card (strictly read-only; nothing is written to this card). Reveal the folder to share stock DTB files, or copy the parsed FDT summary below.",
                     "原厂 / 其他系统卡（绝对只读，绝不写入任何字节）。可在访达中打开目录拖出原厂 DTB，或直接复制下方解析摘要。",
                     "純正 / その他のカード（読み取り専用・一切書き込みません）。Finder で純正 DTB ファイルを表示するか、下の解析要約をコピーしてください。",
                     "原廠 / 其他系統卡（絕對唯讀，絕不寫入任何位元組）。可在 Finder 中開啟目錄拖出原廠 DTB，或直接複製下方解析摘要。")
        }
    }

    private func fileKindText(_ kind: BootLogFileKind) -> String {
        switch kind {
        case .ubootLog:
            l("U-Boot hardware fingerprint", "U-Boot 硬件指纹", "U-Boot ハードウェア情報", "U-Boot 硬體指紋")
        case .emmcDTB:
            l("Onboard eMMC stock DTB", "板载 eMMC 原厂 DTB", "内蔵 eMMC 純正 DTB", "板載 eMMC 原廠 DTB")
        case .emmcBootConfig:
            l("Onboard eMMC boot config", "板载 eMMC 引导配置", "内蔵 eMMC ブート設定", "板載 eMMC 開機設定")
        case .linuxBootLog:
            l("Linux boot log", "Linux 启动日志", "Linux 起動ログ", "Linux 啟動日誌")
        case .linuxLateLog:
            l("15 s post-boot device/service log", "开机 15s 外设/服务日志", "起動15秒後のデバイス・サービスログ", "開機 15s 外設/服務日誌")
        case .otherLog:
            l("Additional diagnostic log", "扩展诊断日志", "追加の診断ログ", "擴充診斷日誌")
        case .diagnosticSnapshot:
            l("Diagnostic snapshot", "硬件诊断快照", "ハードウェア診断スナップショット", "硬體診斷快照")
        case .stockDTB:
            l("Stock device tree (read-only)", "原厂设备树（只读）", "純正デバイスツリー（読み取り専用）", "原廠裝置樹（唯讀）")
        case .stockBootConfig:
            l("Stock boot config (read-only)", "原厂引导配置（只读）", "純正ブート設定（読み取り専用）", "原廠開機設定（唯讀）")
        }
    }

    private static func exportTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
