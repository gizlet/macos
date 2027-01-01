import GizletCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// `.gzl` packages are zips.
    static let gizletPackage = UTType(filenameExtension: "gzl", conformingTo: .zip) ?? .zip
}

extension Color {
    /// `#RRGGBB`.
    init?(hex: String?) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// A rounded icon: an image file, a remote image, or the name's initial on the app's color.
struct AppIcon: View {
    var file: URL?
    var remote: URL?
    var name: String
    var color: String?
    var size: CGFloat = 64

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        Group {
            if let file, let image = NSImage(contentsOf: file) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else if let remote {
                AsyncImage(url: remote) { phase in
                    if let image = phase.image { image.resizable().interpolation(.high) } else { placeholder }
                }
            } else {
                placeholder
            }
        }
        .aspectRatio(1, contentMode: .fill)
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: size * 0.05, y: size * 0.03)
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: color) ?? .accentColor, (Color(hex: color) ?? .accentColor).opacity(0.7)], startPoint: .top, endPoint: .bottom)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }
}

extension StoreChannel {
    func name(_ l: Localizer) -> String {
        switch self {
        case .stable: l("Stable", "稳定版", "安定版", "穩定版")
        case .dev: l("Dev", "开发版", "開発版", "開發版")
        }
    }

    /// The channel's name with the version it installs, when the Store said.
    func name(_ l: Localizer, version: String?) -> String {
        version.map { "\(name(l)) \($0)" } ?? name(l)
    }
}

extension OSReleaseChannel {
    func name(_ l: Localizer) -> String {
        switch self {
        case .stable: l("Stable", "稳定版", "安定版", "穩定版")
        case .dev: l("Dev", "开发版", "開発版", "開發版")
        }
    }
}

/// The DEV mark in the top-left corner of an installed gizlet's cover that
/// updates from the development channel.
struct DevBadge: View {
    @Environment(\.l) private var l
    var compact = false

    var body: some View {
        Text(verbatim: "DEV")
            .font(.system(size: compact ? 9 : 11, weight: .heavy))
            .tracking(0.6)
            .padding(.horizontal, compact ? 5 : 8)
            .padding(.vertical, compact ? 2 : 4)
            .background(.orange, in: Capsule())
            .foregroundStyle(.white)
            .help(l("Updates from the development channel", "从开发版通道更新", "開発版チャンネルから更新します", "從開發版通道更新"))
            .accessibilityLabel(l("Development channel", "开发版通道", "開発版チャンネル", "開發版通道"))
    }
}

/// Marks a Store gizlet that has only development releases.
struct DevOnlyLabel: View {
    @Environment(\.l) private var l
    var onDark = false

    var body: some View {
        Text(StoreChannel.dev.name(l))
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((onDark ? Color.orange : Color.orange.opacity(0.16)), in: Capsule())
            .foregroundStyle(onDark ? Color.white : Color.orange)
            .help(l("Only development releases so far", "目前只有开发版", "まだ開発版しかありません", "目前只有開發版"))
    }
}

extension View {
    /// Puts the DEV mark in the top-left corner when `shown`.
    func devBadge(_ shown: Bool, compact: Bool = false) -> some View {
        overlay(alignment: .topLeading) {
            if shown { DevBadge(compact: compact).padding(compact ? 3 : 10) }
        }
    }
}

/// A large empty-state message with an optional action.
struct EmptyState<Action: View>: View {
    var symbol: String
    var title: String
    var message: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 42, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.title3.bold())
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            action().padding(.top, 4)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyState where Action == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}
