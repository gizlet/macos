import AppKit
import SwiftUI

struct LogsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var copied = false

    var body: some View {
        let text = model.log.text
        VStack(alignment: .leading, spacing: 12) {
            Text(l("Review the log for private details before pasting it into a GitHub issue.",
                   "将日志粘贴到 GitHub Issue 前，请检查是否包含私人信息。", "GitHubでIssueを作成する前に、ログに個人情報が含まれていないか確認してください。", "將日誌貼上到 GitHub Issue 前，請檢查是否包含私人資訊。"))
                .foregroundStyle(.secondary)
            HStack {
                Button(l("Copy Logs", "复制日志", "ログをコピー", "複製日誌")) {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                }
                .disabled(text.isEmpty)
                Link(l("Open GitHub Issue", "打开 GitHub Issue", "GitHubのIssueフォームを開く", "開啟 GitHub Issue"),
                     destination: URL(string: "https://github.com/gizlet/macos/issues/new")!)
                if copied {
                    Label(l("Logs copied", "已复制日志", "ログをコピーしました", "已複製日誌"), systemImage: "checkmark")
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text(verbatim: text.isEmpty ? l("No launcher logs yet.", "暂无启动器日志。", "ランチャーのログはまだありません。", "暫無啟動器日誌。") : text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(l("Launcher log", "启动器日志", "ランチャーのログ", "啟動器日誌"))
        }
        .padding(24)
        .navigationTitle(l("Logs", "日志", "ログ", "日誌"))
    }
}
