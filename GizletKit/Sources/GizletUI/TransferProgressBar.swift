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
}

// MARK: Viewport-pinned transfer progress bar

/// Shared viewport-pinned bottom transfer progress bar used by both the remote Handheld page
/// and the offline TF Card page.
struct TransferProgressBar: View {
    @Environment(\.l) private var l
    let progress: TransferProgress
    var onCancel: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            Divider()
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
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .background(.bar)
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
