import GizletCore
import SwiftUI

/// The interface language. Switching takes effect at once, without a restart.
public struct Localizer: Equatable, Sendable {
    public let language: ProfileSettings.Language

    public init(language: ProfileSettings.Language) {
        self.language = language
    }

    /// The profile's choice, or the system's first supported preferred language.
    public static func resolve(_ language: ProfileSettings.Language, preferred: [String] = Locale.preferredLanguages) -> Localizer {
        Localizer(language: language == .system ? .preferred(in: preferred) : language)
    }

    /// The language tag for package names and the apps it starts (`GIZLET_LANG`).
    public var tag: String { language == .system ? "en" : language.rawValue }
    public var locale: Locale { Locale(identifier: tag) }

    public func callAsFunction(_ english: String, _ chinese: String, _ japanese: String, _ traditionalChinese: String) -> String {
        switch language {
        case .english, .system: english
        case .chinese: chinese
        case .japanese: japanese
        case .traditionalChinese: traditionalChinese
        }
    }

    /// A profile's name; the first one, with none, is "Default" in the interface language.
    public func name(of profile: Profile) -> String {
        profile.name.isEmpty ? self("Default", "默认", "デフォルト", "預設") : profile.name
    }

    public func bytes(_ count: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .decimal
        return formatter.string(fromByteCount: Int64(clamping: count))
    }

    func updateCheckTime(_ date: Date) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        return self("Checked \(time) · checks every 2 minutes", "上次检查 \(time) · 每 2 分钟检查一次", "最終確認 \(time) · 2分ごとに確認", "上次檢查 \(time) · 每 2 分鐘檢查一次")
    }
}

private struct LocalizerKey: EnvironmentKey {
    static let defaultValue = Localizer(language: .english)
}

extension EnvironmentValues {
    public var l: Localizer {
        get { self[LocalizerKey.self] }
        set { self[LocalizerKey.self] = newValue }
    }
}
