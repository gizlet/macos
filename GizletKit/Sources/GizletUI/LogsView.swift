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
                   "将日志粘贴到 GitHub Issue 前，请检查是否包含私人信息。"))
                .foregroundStyle(.secondary)
            HStack {
                Button(l("Copy Logs", "复制日志")) {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                }
                .disabled(text.isEmpty)
                Link(l("Open GitHub Issue", "打开 GitHub Issue"),
                     destination: URL(string: "https://github.com/gizlet/macos/issues/new")!)
                if copied {
                    Label(l("Logs copied", "已复制日志"), systemImage: "checkmark")
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text(verbatim: text.isEmpty ? l("No launcher logs yet.", "暂无启动器日志。") : text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(l("Launcher log", "启动器日志"))
        }
        .padding(24)
        .navigationTitle(l("Logs", "日志"))
    }
}
