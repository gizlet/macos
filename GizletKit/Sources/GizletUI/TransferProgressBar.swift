import GizletCore
import SwiftUI

// MARK: Transfer formatting

extension Localizer {
    private static func formattedDecimal(_ value: Double, maxFractionDigits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maxFractionDigits
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.\(maxFractionDigits)f", value)
    }

    /// Compact transfer byte size (`B` / `KB` / `MB` / `GB`).
    public func transferBytes(_ count: UInt64) -> String {
        switch count {
        case ..<1_000:
            return "\(count) B"
        case ..<1_000_000:
            return "\(Self.formattedDecimal(Double(count) / 1e3, maxFractionDigits: 1)) KB"
        case ..<1_000_000_000:
            return "\(Self.formattedDecimal(Double(count) / 1e6, maxFractionDigits: 1)) MB"
        default:
            return "\(Self.formattedDecimal(Double(count) / 1e9, maxFractionDigits: 2)) GB"
        }
    }

    /// Compact transfer rate (`B/s` / `KB/s` / `MB/s` / `GB/s`).
    public func transferSpeed(_ bytesPerSecond: Double) -> String {
        switch bytesPerSecond {
        case ..<1_000:
            return "\(Int(bytesPerSecond.rounded())) B/s"
        case ..<1_000_000:
            return "\(Self.formattedDecimal(bytesPerSecond / 1e3, maxFractionDigits: 1)) KB/s"
        case ..<1_000_000_000:
            return "\(Self.formattedDecimal(bytesPerSecond / 1e6, maxFractionDigits: 1)) MB/s"
        default:
            return "\(Self.formattedDecimal(bytesPerSecond / 1e9, maxFractionDigits: 2)) GB/s"
        }
    }

    /// Localized estimated remaining duration.
    public func transferETA(_ remaining: TimeInterval) -> String {
        if remaining < 1 {
            return self("< 1s left", "剩余不到 1 秒", "残り 1 秒未満", "剩餘不到 1 秒")
        }
        let total = Int(ceil(remaining))
        if total < 60 {
            return self("\(total)s left", "剩余 \(total) 秒", "残り \(total) 秒", "剩餘 \(total) 秒")
        }
        if total < 3600 {
            let m = total / 60
            let s = total % 60
            if s == 0 {
                return self("\(m)m left", "剩余 \(m) 分", "残り \(m) 分", "剩餘 \(m) 分")
            }
            return self("\(m)m \(s)s left", "剩余 \(m) 分 \(s) 秒", "残り \(m) 分 \(s) 秒", "剩餘 \(m) 分 \(s) 秒")
        }
        let h = total / 3600
        let m = (total % 3600) / 60
        if m == 0 {
            return self("\(h)h left", "剩余 \(h) 小时", "残り \(h) 時間", "剩餘 \(h) 小時")
        }
        return self("\(h)h \(m)m left", "剩余 \(h) 小时 \(m) 分", "残り \(h) 時間 \(m) 分", "剩餘 \(h) 小時 \(m) 分")
    }
    /// Localized stage title for a handheld package download on the Store detail page.
    public func handheldStageTitle(_ stage: StoreDownloadStage, detailName: String? = nil) -> String {
        switch stage {
        case .preparing:
            return self("Preparing handheld download…", "正在获取掌机版信息…", "携帯機版の情報を取得中…", "正在取得掌機版資訊…")
        case .downloading:
            return self("Downloading handheld version", "正在下载掌机版", "携帯機版をダウンロード中", "正在下載掌機版")
        case .verifying:
            return self("Verifying handheld package…", "正在校验掌机版安装包…", "携帯機版パッケージを検証中…", "正在驗證掌機版安裝包…")
        case .prefetchingRuntimes:
            if let name = detailName, !name.isEmpty {
                return self("Downloading shared runtime: \(name)", "正在预取共享运行时：\(name)", "共有ランタイムを取得中：\(name)", "正在預取共用執行環境：\(name)")
            }
            return self("Downloading shared runtimes…", "正在预取共享运行时…", "共有ランタイムを取得中…", "正在預取共用執行環境…")
        case .installing:
            return self("Installing…", "正在安装…", "インストール中…", "正在安裝…")
        case .cancelling:
            return self("Cancelling…", "正在取消…", "キャンセル中…", "正在取消…")
        }
    }

    /// Localized stage title for the Settings → Store Download Center.
    public func storeDownloadStageTitle(_ stage: StoreDownloadStage, handheld: Bool, detailName: String? = nil) -> String {
        switch stage {
        case .preparing:
            return handheld
                ? handheldStageTitle(.preparing)
                : self("Preparing download…", "正在获取安装包信息…", "ダウンロードを準備中…", "正在取得安裝包資訊…")
        case .downloading:
            return self("Downloading…", "正在下载…", "ダウンロード中…", "正在下載…")
        case .verifying:
            return handheldStageTitle(.verifying)
        case .prefetchingRuntimes:
            return handheldStageTitle(.prefetchingRuntimes, detailName: detailName)
        case .installing:
            return self("Installing…", "正在安装…", "インストール中…", "正在安裝…")
        case .cancelling:
            return self("Cancelling…", "正在取消…", "キャンセル中…", "正在取消…")
        }
    }

    public func handheldCompactProgress(_ state: HandheldTransferState?) -> String {
        guard let state else {
            return self("Downloading the handheld version…", "正在下载掌机版…", "携帯機版をダウンロード中…", "正在下載掌機版…")
        }
        let label = handheldStageTitle(state.stage, detailName: state.detailName)
        if let pct = state.progress.percent {
            return "\(label) · \(pct)%"
        }
        return label
    }

    public var handheldCancelledText: String {
        self("Handheld download cancelled.", "已取消下载掌机版。", "携帯機版のダウンロードをキャンセルしました。", "已取消下載掌機版。")
    }

    public var downloadHandheldLabel: String {
        self("Download handheld version", "下载掌机版", "携帯機版をダウンロード", "下載掌機版")
    }

    public func handheldRuntimePrefetchFailed(_ reason: String) -> String {
        self("Shared runtime prefetch did not finish (\(reason)). It will be downloaded automatically when writing to a card, or try again now.",
             "共享运行时预取未完成（\(reason)），写卡时会自动补下，或现在重试预取。",
             "共有ランタイムの事前取得が完了しませんでした（\(reason)）。カード書き込み時に自動で取得されますが、今すぐ再試行もできます。",
             "共用執行環境預取未完成（\(reason)），寫卡時會自動補下，或現在重試預取。")
    }
}

// MARK: Viewport-pinned / inline transfer progress bar

/// Shared transfer progress bar used by the remote Handheld page, offline TF Card page,
/// Store detail page (`inline: true`), and Settings → Store Download Center (`inline: true`).
struct TransferProgressBar: View {
    @Environment(\.l) private var l
    let progress: TransferProgress
    var inline = false
    var onCancel: (() -> Void)? = nil

    var body: some View {
        if inline {
            content
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.4)))
        } else {
            VStack(spacing: 0) {
                Divider()
                content
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity)
            }
            .background(.bar)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(progress.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let index = progress.itemIndex, let count = progress.itemCount, index > 0, count > 0 {
                    Text("\(index) / \(count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if let percent = progress.percent {
                    Text("\(percent)%")
                        .font(.callout.weight(.semibold).monospacedDigit())
                }
                if progress.cancellable, let onCancel {
                    Button(l("Cancel", "取消", "キャンセル", "取消"), action: onCancel)
                        .controlSize(.small)
                }
            }
            if let fraction = progress.fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            let left = bytesLabel
            let right = speedAndETALabel
            if !left.isEmpty || !right.isEmpty {
                HStack(spacing: 12) {
                    Text(left)
                    Spacer(minLength: 8)
                    Text(right)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private var bytesLabel: String {
        guard let done = progress.bytesDone else { return "" }
        if let total = progress.totalBytes, total > 0 {
            return "\(l.transferBytes(done)) / \(l.transferBytes(total))"
        }
        return done > 0 ? l.transferBytes(done) : ""
    }

    private var speedAndETALabel: String {
        var parts: [String] = []
        if let bps = progress.bytesPerSecond, bps > 0 {
            parts.append(l.transferSpeed(bps))
        }
        if let eta = progress.estimatedRemaining {
            parts.append(l.transferETA(eta))
        }
        return parts.joined(separator: " · ")
    }
}

/// Shared non-interactive drop-target highlight shown while dragging files or folders over a file list.
struct FileDropOverlay: View {
    let caption: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                Text(caption)
                    .font(.callout.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Extracts all dropped file URLs from SwiftUI `NSItemProvider`s concurrently.
func loadDroppedFileURLs(from providers: [NSItemProvider]) async -> [URL] {
    await withTaskGroup(of: (Int, URL?).self) { group in
        for (index, provider) in providers.enumerated() where provider.hasItemConformingToTypeIdentifier("public.file-url") {
            group.addTask {
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                        if let data = item as? Data, let decoded = URL(dataRepresentation: data, relativeTo: nil) {
                            continuation.resume(returning: decoded)
                        } else if let direct = item as? URL {
                            continuation.resume(returning: direct)
                        } else {
                            continuation.resume(returning: nil)
                        }
                    }
                }
                return (index, url)
            }
        }
        var results: [(Int, URL)] = []
        for await (index, url) in group {
            if let url, url.isFileURL {
                results.append((index, url))
            }
        }
        return results.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
