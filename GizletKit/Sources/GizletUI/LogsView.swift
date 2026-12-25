import AppKit
import SwiftUI

struct LogsView: View {
    private enum Feedback {
        case copied
        case cleared
    }

    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var feedback: Feedback?

    var body: some View {
        let text = model.log.text
        VStack(alignment: .leading, spacing: 12) {
            Text(l("Review the log for private details before pasting it into a GitHub issue.",
                   "将日志粘贴到 GitHub Issue 前，请检查是否包含私人信息。", "GitHubでIssueを作成する前に、ログに個人情報が含まれていないか確認してください。", "將日誌貼上到 GitHub Issue 前，請檢查是否包含私人資訊。"))
                .foregroundStyle(.secondary)
            HStack {
                Button(l("Copy Logs", "复制日志", "ログをコピー", "複製日誌")) {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(text, forType: .string) {
                        feedback = .copied
                    }
                }
                .disabled(text.isEmpty)
                Button(l("Clear Logs", "清空日志", "ログを消去", "清除日誌")) {
                    if model.log.clear() {
                        feedback = .cleared
                    }
                }
                .disabled(text.isEmpty)
                Link(l("Open GitHub Issue", "打开 GitHub Issue", "GitHubのIssueフォームを開く", "開啟 GitHub Issue"),
                     destination: URL(string: "https://github.com/gizlet/macos/issues/new")!)
                if let feedback {
                    Label(feedbackText(feedback), systemImage: "checkmark")
                        .foregroundStyle(.secondary)
                }
            }
            Group {
                if text.isEmpty {
                    Text(l("No launcher logs yet.", "暂无启动器日志。", "ランチャーのログはまだありません。", "暫無啟動器日誌。"))
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(12)
                } else {
                    LogTextView(
                        text: text,
                        revision: model.log.revision,
                        resetCount: model.log.resetCount,
                        accessibilityLabel: l("Launcher log", "启动器日志", "ランチャーのログ", "啟動器日誌")
                    )
                }
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(24)
        .navigationTitle(l("Logs", "日志", "ログ", "日誌"))
    }

    private func feedbackText(_ feedback: Feedback) -> String {
        switch feedback {
        case .copied:
            l("Logs copied", "已复制日志", "ログをコピーしました", "已複製日誌")
        case .cleared:
            l("Logs cleared", "已清空日志", "ログを消去しました", "已清除日誌")
        }
    }
}

/// Read-only AppKit text view with non-contiguous layout so opening or resizing a
/// full 128 KiB log lays out only the visible viewport, supports incremental tail
/// appends and built-in Find (⌘F), and stays anchored to the latest lines unless
/// the user scrolled up to read earlier history.
struct LogTextView: NSViewRepresentable {
    let text: String
    let revision: UInt64
    let resetCount: UInt64
    var followOnReset: Bool = false
    let accessibilityLabel: String

    private static var textAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ]
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textColor = .labelColor
        textView.setAccessibilityLabel(accessibilityLabel)

        context.coordinator.textView = textView
        context.coordinator.applyInitial(text: text, revision: revision, resetCount: resetCount, in: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        if textView.accessibilityLabel() != accessibilityLabel {
            textView.setAccessibilityLabel(accessibilityLabel)
        }
        context.coordinator.applyUpdate(text: text, revision: revision, resetCount: resetCount, followOnReset: followOnReset, in: scrollView)
    }

    @MainActor
    final class Coordinator {
        weak var textView: NSTextView?
        private var revision: UInt64 = 0
        private var resetCount: UInt64 = 0
        private var renderedUTF16Length = 0
        private var hasLoaded = false
        private var pendingInitialScroll = false

        func applyInitial(text: String, revision: UInt64, resetCount: UInt64, in scrollView: NSScrollView) {
            guard let textView else { return }
            replaceAll(text, in: textView)
            self.revision = revision
            self.resetCount = resetCount
            renderedUTF16Length = text.utf16.count
            hasLoaded = true
            pendingInitialScroll = true
            scheduleScrollToBottom(textView)
        }

        func applyUpdate(text: String, revision: UInt64, resetCount: UInt64, followOnReset: Bool, in scrollView: NSScrollView) {
            guard let textView else { return }
            if pendingInitialScroll, scrollView.bounds.height > 0 {
                pendingInitialScroll = false
                scrollToBottom(textView)
            }
            guard !hasLoaded || self.revision != revision else { return }

            let shouldFollow = !hasLoaded || (followOnReset && self.resetCount != resetCount) || isNearBottom(scrollView)
            let newUTF16Length = text.utf16.count

            if hasLoaded,
               self.resetCount == resetCount,
               newUTF16Length >= renderedUTF16Length,
               let storage = textView.textStorage,
               storage.length == renderedUTF16Length {
                if newUTF16Length > renderedUTF16Length {
                    let start = text.utf16.index(text.utf16.startIndex, offsetBy: renderedUTF16Length)
                    let delta = String(text[start...])
                    storage.append(NSAttributedString(string: delta, attributes: LogTextView.textAttributes))
                }
            } else {
                replaceAll(text, in: textView)
            }

            self.revision = revision
            self.resetCount = resetCount
            renderedUTF16Length = newUTF16Length
            hasLoaded = true

            if shouldFollow {
                scheduleScrollToBottom(textView)
            }
        }

        private func replaceAll(_ text: String, in textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            storage.beginEditing()
            storage.setAttributedString(NSAttributedString(string: text, attributes: LogTextView.textAttributes))
            storage.endEditing()
        }

        private func isNearBottom(_ scrollView: NSScrollView) -> Bool {
            guard let documentView = scrollView.documentView else { return true }
            let visible = scrollView.contentView.bounds
            guard visible.height > 0 else { return true }
            let total = documentView.bounds.height
            return total <= visible.height || visible.maxY >= total - 24
        }

        private func scheduleScrollToBottom(_ textView: NSTextView) {
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                if let scrollView = textView.enclosingScrollView, scrollView.bounds.height > 0 {
                    self.pendingInitialScroll = false
                }
                self.scrollToBottom(textView)
            }
        }

        private func scrollToBottom(_ textView: NSTextView) {
            let end = textView.textStorage?.length ?? 0
            textView.scrollRangeToVisible(NSRange(location: end, length: 0))
        }
    }
}
