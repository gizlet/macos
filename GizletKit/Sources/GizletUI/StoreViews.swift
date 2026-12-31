import AVFoundation
import AVKit
import GizletCore
import SwiftUI

extension StoreSummary {
    var isGame: Bool { category == "game" }

    func kindLabel(_ l: Localizer) -> String {
        if isInstaller { return l.subcategory("installer") }
        if isLauncher { return l.subcategory("launcher") }
        return isGame ? l("Game", "游戏", "ゲーム", "遊戲") : l("App", "应用", "アプリ", "應用")
    }
}

// MARK: Pages

/// Loading and error states shared by the Store's pages.
struct StoreLoading<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    var ready: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        let store = model.storeModel!
        Group {
            if ready {
                content()
            } else if let error = store.error {
                EmptyState(symbol: "wifi.exclamationmark", title: l("The Store cannot be reached", "无法连接商店", "ストアに接続できません", "無法連接商店"), message: error) {
                    Button(l("Try Again", "重试", "再試行", "重試")) { Task { await store.reload() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: store.siteGeneration) { await store.load() }
        .toolbar {
            ToolbarItem {
                Button { Task { await store.reload() } } label: { Label(l("Reload", "刷新", "再読み込み", "刷新"), systemImage: "arrow.clockwise") }
                    .keyboardShortcut("r", modifiers: .command)
                    .help(l("Reload the Store", "刷新商店", "ストアを再読み込み", "刷新商店"))
            }
        }
    }
}

struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let store = model.storeModel!
        StoreLoading(ready: store.featured != nil) {
            PageScroll(title: l("Discover", "发现", "見つける", "發現")) {
                if let featured = store.featured {
                    if !featured.hero.isEmpty { HeroCarousel(items: featured.hero) }
                    let picks = featured.sections.first?.gizlets.filter { item in !featured.hero.prefix(1).contains(item) } ?? []
                    if picks.count >= 2, let section = featured.sections.first {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 20)], spacing: 20) {
                            ForEach(picks.prefix(2)) { EditorialCard(item: $0, eyebrow: section.title(for: l.tag)) }
                        }
                    }
                    ForEach(featured.sections) { section in
                        VStack(alignment: .leading, spacing: 14) {
                            ShelfHeader(title: section.title(for: l.tag), seeAll: seeAll(section))
                            if section.id == "games" || section.id == "apps" {
                                ListGrid(items: section.gizlets)
                            } else {
                                Shelf(items: section.gizlets)
                            }
                        }
                    }
                    FlashPromo()
                }
            }
        }
    }

    private func seeAll(_ section: StoreSection) -> (() -> Void)? {
        switch section.id {
        case "games": { model.section = .games }
        case "apps": { model.section = .apps }
        default: nil
        }
    }
}

/// The Games or Apps page: the top entry as a hero, then all of them.
struct ShelfPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    var shelf: StoreModel.Shelf

    var body: some View {
        let store = model.storeModel!
        let allItems = store.shelves[shelf]
        let selected = store.selectedPlatformID(on: shelf)
        let items = store.items(on: shelf, forPlatformID: selected)
        StoreLoading(ready: allItems != nil) {
            PageScroll(title: shelf == .games ? l("Games", "游戏", "ゲーム", "遊戲") : l("Apps", "应用", "アプリ", "應用")) {
                PlatformFilterBar(shelf: shelf)
                if items.isEmpty {
                    if let selected {
                        let plat = store.platformDisplayName(for: selected, language: l.tag)
                        EmptyState(symbol: shelf == .games ? "gamecontroller" : "square.grid.2x2",
                                   title: shelf == .games
                                       ? l("No \(plat) games yet", "还没有 \(plat) 游戏", "\(plat) ゲームはまだありません", "還沒有 \(plat) 遊戲")
                                       : l("No \(plat) apps yet", "还没有 \(plat) 应用", "\(plat) アプリはまだありません", "還沒有 \(plat) 應用"),
                                   message: shelf == .games
                                       ? l("Try another platform or view all games.", "切换其他平台，或查看全部游戏。", "別のプラットフォームを選ぶか、すべてのゲームを表示してください。", "切換其他平台，或查看全部遊戲。")
                                       : l("Try another platform or view all apps.", "切换其他平台，或查看全部应用。", "別のプラットフォームを選ぶか、すべてのアプリを表示してください。", "切換其他平台，或查看全部應用。")) {
                            Button(l("All Platforms", "全部平台", "すべて", "全部平台")) { store.selectPlatformID(nil, on: shelf) }
                        }
                    } else {
                        EmptyState(symbol: shelf == .games ? "gamecontroller" : "square.grid.2x2", title: l("Nothing here yet", "这里还没有内容", "まだ何もありません", "這裡還沒有內容"),
                                   message: l("New gizlets appear here once they are published and approved.", "新的作品发布并通过审核后会出现在这里。", "公開・承認された新しいGizletがここに表示されます。", "新的作品發佈並通過審核後會出現在這裡。"))
                    }
                } else {
                    if let top = items.first(where: { $0.coverURL != nil }) ?? items.first {
                        HeroCard(item: top, eyebrow: shelf == .games ? l("Top game", "热门游戏", "人気のゲーム", "熱門遊戲") : l("Top app", "热门应用", "人気のアプリ", "熱門應用"))
                    }
                    let headerTitle: String = {
                        if let p = selected {
                            let plat = store.platformDisplayName(for: p, language: l.tag)
                            return shelf == .games
                                ? l("\(plat) Games", "\(plat) 游戏", "\(plat) ゲーム", "\(plat) 遊戲")
                                : l("\(plat) Apps", "\(plat) 应用", "\(plat) アプリ", "\(plat) 應用")
                        }
                        return shelf == .games
                            ? l("All Games", "全部游戏", "すべてのゲーム", "全部遊戲")
                            : l("All Apps", "全部应用", "すべてのアプリ", "全部應用")
                    }()
                    ShelfHeader(title: headerTitle)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 380), spacing: 22)], alignment: .leading, spacing: 26) {
                        ForEach(items) { GameCard(item: $0) }
                    }
                }
            }
        }
    }
}

/// Horizontal platform filter pills shown on the Games and Apps shelves.
private struct PlatformFilterBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let shelf: StoreModel.Shelf

    var body: some View {
        let store = model.storeModel!
        let selected = store.selectedPlatformID(on: shelf)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: l("All", "全部", "すべて", "全部"), selected: selected == nil) {
                    store.selectPlatformID(nil, on: shelf)
                }
                ForEach(store.filterablePlatforms) { platform in
                    chip(title: platform.displayName(for: l.tag), selected: selected == platform.id) {
                        store.selectPlatformID(platform.id, on: shelf)
                    }
                }
                if store.loadingPlatformID(on: shelf) != nil {
                    ProgressView().controlSize(.small).padding(.leading, 4)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(selected ? .semibold : .medium))
                .padding(.horizontal, 13).padding(.vertical, 6)
                .background(selected ? Color.accentColor : Color.primary.opacity(0.07), in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Compact badge showing a non-native game's platform (e.g. Port, NES, PSP).
struct GamePlatformPill: View {
    let text: String
    var onDark = false

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(onDark ? Color.white.opacity(0.2) : Color.accentColor.opacity(0.14), in: Capsule())
            .foregroundStyle(onDark ? Color.white : Color.accentColor)
            .fixedSize()
    }
}

struct SearchResultsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let store = model.storeModel!
        PageScroll(title: l("Results for “\(store.query.trimmingCharacters(in: .whitespaces))”", "“\(store.query.trimmingCharacters(in: .whitespaces))”的搜索结果", "「\(store.query.trimmingCharacters(in: .whitespaces))」の検索結果", "“\(store.query.trimmingCharacters(in: .whitespaces))”的搜尋結果")) {
            if let results = store.results {
                if results.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: l("Nothing found", "没有找到", "見つかりませんでした", "沒有找到"),
                               message: l("Try other words, or a gizlet's short link.", "换个关键词试试。", "別のキーワードやGizletの短縮リンクを試してください。", "換個關鍵詞試試。"))
                } else {
                    ListGrid(items: results)
                }
            } else if let error = store.searchError {
                EmptyState(symbol: "wifi.exclamationmark", title: l("Search failed", "搜索失败", "検索に失敗しました", "搜尋失敗"), message: error) {
                    Button(l("Try Again", "重试", "再試行", "重試")) { store.retrySearch() }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: Cards

/// Featured gizlets in turn, a new one every few seconds.
struct HeroCarousel: View {
    @Environment(\.l) private var l
    let items: [StoreSummary]
    @State private var index = 0
    @State private var hovering = false

    private var safeIndex: Int { min(index, max(items.count - 1, 0)) }

    var body: some View {
        let current = items[safeIndex]
        ZStack(alignment: .bottom) {
            HeroCard(item: current, eyebrow: current.isGame ? l("Featured game", "精选游戏", "注目のゲーム", "精選遊戲") : l("Featured app", "精选应用", "注目のアプリ", "精選應用"))
                .id(current.repo)
                .transition(.opacity)
            if items.count > 1 {
                if items.count <= 8 {
                    HStack(spacing: 7) {
                        ForEach(items.indices, id: \.self) { i in
                            Button { withAnimation(.easeInOut(duration: 0.4)) { index = i } } label: {
                                Capsule().fill(.white.opacity(i == safeIndex ? 0.95 : 0.4)).frame(width: i == safeIndex ? 20 : 7, height: 7)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(items[i].name(for: l.tag))
                        }
                    }
                    .padding(.bottom, 14)
                } else {
                    HStack(spacing: 10) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.4)) {
                                index = (safeIndex - 1 + items.count) % items.count
                            }
                        } label: {
                            Image(systemName: "chevron.left").font(.caption2.weight(.bold)).foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l("Previous", "上一张", "前へ", "上一張"))
                        Text("\(safeIndex + 1) / \(items.count)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                        Button {
                            withAnimation(.easeInOut(duration: 0.4)) {
                                index = (safeIndex + 1) % items.count
                            }
                        } label: {
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l("Next", "下一张", "次へ", "下一張"))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(.bottom, 12)
                }
            }
        }
        .onHover { hovering = $0 }
        .onChange(of: items.map(\.repo)) { _, _ in index = 0 }
        .task(id: items.count) {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 7_000_000_000)
                if !hovering, items.count > 1 { withAnimation(.easeInOut(duration: 0.6)) { index = (safeIndex + 1) % items.count } }
            }
        }
    }
}

/// A wide banner: the cover with the name, description and action over it.
struct HeroCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary
    var eyebrow: String

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CoverArt(url: item.coverURL, color: item.color, name: item.name, icon: item.coverURL == nil ? item.iconURL : nil, iconSize: 150)
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [(Color(hex: item.color) ?? .black).opacity(0.75), .clear], startPoint: .leading, endPoint: .center)
            GeometryReader { geometry in
                let layout = geometry.size.width < 620
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(alignment: .bottom, spacing: 24))
                layout {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(eyebrow.uppercased()).font(.caption.weight(.bold)).tracking(0.8).foregroundStyle(.white.opacity(0.75))
                            if item.isDevOnly { DevOnlyLabel(onDark: true) }
                        }
                        Text(item.name(for: l.tag)).font(.system(size: 38, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                        if let description = item.description(for: l.tag) {
                            Text(description).font(.title3).foregroundStyle(.white.opacity(0.85)).lineLimit(2).frame(maxWidth: 560, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 14) {
                        AppIcon(remote: item.iconURL, name: item.name, color: item.color, size: 58)
                        StoreActionButton(item: item, large: true)
                        FavoriteStar(item: item, onDark: true)
                    }
                }
                .padding(.horizontal, 34)
                .padding(.bottom, 38)
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(height: 380)
        .devBadge(model.storeModel.isOnDev(item))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .environment(\.colorScheme, .dark)
        .modifier(Lift())
        .opensDetail(item)
    }
}

/// A large card with words on the left and round art on the right.
struct EditorialCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary
    var eyebrow: String

    var body: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(eyebrow.uppercased()).font(.caption.weight(.bold)).tracking(0.6).foregroundStyle(.secondary)
                    if item.isDevOnly { DevOnlyLabel() }
                }
                Text(item.name(for: l.tag)).font(.system(size: 28, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.75)
                Text(item.description(for: l.tag) ?? "").font(.body).foregroundStyle(.secondary).lineLimit(3)
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    StoreActionButton(item: item)
                    FavoriteStar(item: item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            CoverArt(url: item.coverURL, color: item.color, name: item.name, icon: item.iconURL, iconSize: 84)
                .frame(minWidth: 96, maxWidth: 190, minHeight: 96, maxHeight: 190)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(Circle())
                .devBadge(model.storeModel.isOnDev(item), compact: true)
        }
        .padding(28)
        .frame(maxWidth: .infinity, minHeight: 250, maxHeight: 250)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.separator.opacity(0.4)))
        .modifier(Lift())
        .opensDetail(item)
    }
}

/// Cover art with the icon, name and action below it.
struct GameCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary
    var width: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CoverArt(url: item.coverURL, color: item.color, name: item.name, icon: item.coverURL == nil ? item.iconURL : nil)
                .aspectRatio(16 / 9, contentMode: .fit)
                .devBadge(model.storeModel.isOnDev(item))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .modifier(Lift())
            HStack(spacing: 11) {
                AppIcon(remote: item.iconURL, name: item.name, color: item.color, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.name(for: l.tag)).font(.headline).lineLimit(1)
                        if item.isInstaller { GamePlatformPill(text: l.subcategory("installer")) }
                        if let p = item.effectiveGamePlatform, p != StoreGamePlatform.native.rawValue {
                            GamePlatformPill(text: model.storeModel.platformDisplayName(for: p, language: l.tag))
                        }
                        if item.isDevOnly { DevOnlyLabel() }
                    }
                    Text(item.description(for: l.tag) ?? item.kindLabel(l)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                StoreActionButton(item: item)
                FavoriteStar(item: item)
            }
        }
        .frame(width: width)
        .opensDetail(item)
    }
}

/// A row of cards scrolling sideways.
struct Shelf: View {
    let items: [StoreSummary]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 22) {
                ForEach(items) { GameCard(item: $0, width: 300) }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 2)
        }
        .padding(.vertical, -10)
    }
}

/// Icon rows in columns, as the Store lists categories and results.
struct ListGrid: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let items: [StoreSummary]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 24)], alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        AppIcon(remote: item.iconURL, name: item.name, color: item.color, size: 64)
                            .devBadge(model.storeModel.isOnDev(item), compact: true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name(for: l.tag)).font(.headline).lineLimit(1)
                            Text(item.description(for: l.tag) ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            HStack(spacing: 6) {
                                Text(item.kindLabel(l)).font(.caption).foregroundStyle(.tertiary)
                                if let p = item.effectiveGamePlatform, p != StoreGamePlatform.native.rawValue {
                                    GamePlatformPill(text: model.storeModel.platformDisplayName(for: p, language: l.tag))
                                }
                                if item.isDevOnly { DevOnlyLabel() }
                            }
                        }
                        Spacer(minLength: 8)
                        StoreActionButton(item: item)
                        FavoriteStar(item: item)
                    }
                    .padding(.vertical, 12)
                    Divider().padding(.leading, 78)
                }
                .opensDetail(item)
            }
        }
    }
}

/// Asks to write a card, for the gizlets that run on handhelds.
struct FlashPromo: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        HStack(spacing: 22) {
            Image(systemName: "gamecontroller.fill").font(.system(size: 52)).foregroundStyle(.white)
                .frame(width: 110, height: 110)
                .background(LinearGradient(colors: [.purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                Text(l("PLAY ON A HANDHELD", "在掌机上玩", "携帯ゲーム機で遊ぶ", "在掌機上玩")).font(.caption.weight(.bold)).tracking(0.6).foregroundStyle(.secondary)
                Text(l("Turn an R36S or R36MAX2 into a Gizlet handheld", "把 R36S 或 R36MAX2 变成 Gizlet 掌机", "R36S・R36MAX2をGizlet携帯ゲーム機に", "把 R36S 或 R36MAX2 變成 Gizlet 掌機")).font(.title2.bold())
                Text(l("Gizlets marked Handheld run on Gizlet OS. Write it to the TF card of an R36S or R36MAX2 from here.", "标有“掌机”的作品运行在质子 OS 上。在这里就能把它写入 R36S 或 R36MAX2 的 TF 卡。", "「携帯ゲーム機」と表示されたアプリはGizlet OSで動作します。ここからR36S・R36MAX2のTFカードに書き込めます。", "標有“掌機”的作品運行在質子 OS 上。在這裡就能把它寫入 R36S 或 R36MAX2 的 TF 卡。"))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(l("Open TF Card", "打开 TF 卡页", "TF カードを開く", "打開 TF 卡頁")) { model.section = .card }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        }
        .padding(26)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.separator.opacity(0.4)))
    }
}

extension View {
    /// Clicking the card opens the gizlet's page; its own buttons still work.
    func opensDetail(_ item: StoreSummary) -> some View {
        modifier(OpensDetail(item: item))
    }
}

private struct OpensDetail: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { model.storeModel.path.append(item) }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: l("Show details", "查看详情", "詳細を表示", "查看詳情")) { model.storeModel.path.append(item) }
    }
}

// MARK: Actions

/// Get, Update, Play or Handheld, by what is installed and what this Mac runs.
struct StoreActionButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary
    var large = false
    /// The channel Get installs from; by default stable, or dev for a gizlet with only development releases.
    var channel: StoreChannel?

    var body: some View {
        let store = model.storeModel!
        Group {
            if let progress = store.installing[item.repo] {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(large ? .regular : .small).frame(width: 64)
            } else if let installed = store.installed(item) {
                if let update = model.appUpdates[installed.id] {
                    capsule(large ? update.actionTitle(l) : l("Update", "更新", "更新", "更新")) { Task { await model.upgrade(installed.id) } }
                } else {
                    capsule(item.isGame ? l("Play", "开始", "プレイ", "開始") : l("Open", "打开", "開く", "開啟")) { model.launch(installed) }
                }
            } else if model.apps.contains(where: { $0.id == item.appID }) {
                Text(l("Installed", "已安装", "インストール済み", "已安裝")).font(.callout).foregroundStyle(.secondary)
            } else if store.runsHere(item) {
                let channel = channel ?? store.installChannel(for: item)
                capsule(large && channel == .dev ? l("Get Dev", "获取开发版", "開発版を入手", "獲取開發版") : l("Get", "获取", "入手", "獲取")) {
                    Task { await store.install(item, channel: channel) }
                }
            } else {
                HandheldBadge(large: large)
            }
        }
        .fixedSize()
    }

    private func capsule(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).fontWeight(.semibold).frame(minWidth: large ? 76 : 44) }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(large ? .large : .regular)
    }
}

/// A gizlet that has no Mac package: it runs on Gizlet OS handhelds.
struct HandheldBadge: View {
    @Environment(\.l) private var l
    var large = false

    var body: some View {
        Label(l("Handheld", "掌机", "携帯ゲーム機", "掌機"), systemImage: "gamecontroller")
            .font(large ? .callout.weight(.semibold) : .caption.weight(.semibold))
            .padding(.horizontal, large ? 14 : 10)
            .padding(.vertical, large ? 8 : 5)
            .background(.quaternary, in: Capsule())
            .foregroundStyle(.secondary)
            .help(l("Runs on Gizlet OS handhelds; there is no Mac version yet.", "运行在质子 OS 掌机上，暂无 Mac 版。", "Gizlet OS搭載の携帯ゲーム機で動作します。Mac版はまだありません。", "運行在質子 OS 掌機上，暫無 Mac 版。"))
    }
}

// MARK: Gizlet page

struct StoreDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let summary: StoreSummary
    /// The channel Get installs from, chosen on this page before installing.
    @State private var newChannel: StoreChannel?
    @State private var uninstalling: InstalledApp?

    var body: some View {
        let detail = model.storeModel.details[summary.repo]
        let info = detail?.summary ?? summary
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ZStack(alignment: .bottomLeading) {
                    CoverArt(url: info.coverURL, color: info.color, name: info.name, icon: info.coverURL == nil ? info.iconURL : nil, iconSize: 140)
                    LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .black.opacity(0.82), location: 1)], startPoint: .top, endPoint: .bottom)
                    HStack(alignment: .bottom, spacing: 18) {
                        AppIcon(remote: info.iconURL, name: info.name, color: info.color, size: 104)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(info.kindLabel(l).uppercased()).font(.caption.weight(.bold)).tracking(0.8).foregroundStyle(.white.opacity(0.75))
                                if let p = info.effectiveGamePlatform {
                                    GamePlatformPill(text: model.storeModel.platformDisplayName(for: p, language: l.tag), onDark: true)
                                }
                                if info.isDevOnly { DevOnlyLabel(onDark: true) }
                            }
                            Text(info.name(for: l.tag)).font(.system(size: 38, weight: .bold)).foregroundStyle(.white)
                            if let owner = ownerName(detail) { Text(owner).font(.title3).foregroundStyle(.white.opacity(0.8)) }
                        }
                        Spacer()
                        StoreActionButton(item: info, large: true, channel: newChannel)
                        FavoriteButton(item: info)
                    }
                    .padding(30)
                }
                .frame(height: 400)
                .devBadge(model.storeModel.isOnDev(summary))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .environment(\.colorScheme, .dark)

                facts(detail)

                HandheldNote(item: info, detail: detail)

                if let macPkg = detail?.package(for: model.platform), macPkg.requiresLocalAssets {
                    Label(l("Requires local game files on this Mac (e.g. Steam or your own ROM/data folder). No copyrighted assets are bundled.",
                            "需要本机已有的原版游戏文件（如 Steam 库或本地目录/ROM）。本商店安装包不包含版权素材。",
                            "この Mac 上に元のゲームファイル（Steam やお手持ちの ROM / データフォルダ）が必要です。著作権素材は含まれません。",
                            "需要本機已有的原版遊戲檔案（如 Steam 庫或本地目錄/ROM）。本商店安裝套件不包含版權素材。"),
                          systemImage: "folder.badge.questionmark")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                HStack(spacing: 12) {
                    channelRow(info)
                    if let installed = model.storeModel.installed(info) {
                        Spacer(minLength: 0)
                        UninstallButton(app: installed, uninstalling: $uninstalling)
                    }
                }

                if let installed = model.storeModel.installed(info), !installed.manifest.splitAssets.isEmpty {
                    AppAssetsSection(app: installed)
                } else if let macPkg = detail?.package(for: model.platform), !macPkg.optionalHostedAssets.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ShelfHeader(title: l("Optional Expansions", "可选扩展包", "任意の拡張パック", "可選擴充包"))
                        ForEach(macPkg.optionalHostedAssets, id: \.name) { asset in
                            HStack {
                                Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                                Text(asset.displayTitle(for: l.tag))
                                Spacer()
                                if let size = asset.size {
                                    Text(l.bytes(size)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if let description = info.description(for: l.tag) {
                    Text(description).font(.title3).textSelection(.enabled).frame(maxWidth: 760, alignment: .leading)
                }

                if !info.effectiveSubcategories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(info.effectiveSubcategories, id: \.self) { sub in
                                Text(l.subcategory(sub))
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.07), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                let declaredPermissions: [String] = {
                    if !info.declaredPermissions.isEmpty { return info.declaredPermissions }
                    if detail != nil && info.permissions != nil { return [] }
                    return model.storeModel.installed(info)?.manifest.declaredPermissions ?? []
                }()
                if !declaredPermissions.isEmpty {
                    StorePermissionsSection(permissions: declaredPermissions)
                }

                if let detail {
                    let previewVideos = detail.mp4Videos.filter { $0.url.scheme == "https" || $0.url.scheme == "http" }
                    if !previewVideos.isEmpty {
                        StoreVideoPreviewSection(videos: previewVideos)
                            .id(summary.repo)
                    }
                    if !detail.screenshots.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ShelfHeader(title: l("Screenshots", "截图", "スクリーンショット", "螢幕截圖"))
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 14) {
                                    ForEach(detail.screenshots, id: \.self) { url in
                                        CoverArt(url: url, color: summary.color, name: summary.name)
                                            .frame(width: 340, height: 255)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                }
                            }
                        }
                    }
                    if !detail.controls.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ShelfHeader(title: l("Controls", "操作", "操作方法", "操作"))
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], alignment: .leading, spacing: 10) {
                                ForEach(detail.controls, id: \.self) { control in
                                    HStack(spacing: 10) {
                                        Text(control.button.uppercased()).font(.caption.monospaced().bold())
                                            .padding(.horizontal, 8).padding(.vertical, 4)
                                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                        Text(control.action(for: l.tag))
                                    }
                                }
                            }
                        }
                    }
                    if detail.package(for: model.platform) == nil && !model.storeModel.runsHere(info) {
                        Label(l("No Mac version yet. It runs on Gizlet OS handhelds; write Gizlet OS to an R36S or R36MAX2 card on the TF Card page.",
                                "暂无 Mac 版。它运行在质子 OS 掌机上，可以在「TF 卡」页把质子 OS 写入 R36S 或 R36MAX2 的卡。", "Mac版はまだありません。Gizlet OS搭載の携帯ゲーム機で動作します。「TF カード」ページからR36S・R36MAX2にGizlet OSを書き込めます。", "暫無 Mac 版。它運行在質子 OS 掌機上，可以在「TF 卡」頁把質子 OS 寫入 R36S 或 R36MAX2 的卡。"), systemImage: "gamecontroller")
                            .foregroundStyle(.secondary)
                    }
                    if let share = info.shareURL {
                        Link(l("View on gizlet.io", "在 gizlet.io 上查看", "gizlet.ioで見る", "在 gizlet.io 上查看"), destination: share)
                    }
                } else if let error = model.storeModel.detailErrors[summary.repo] {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
                        Button(l("Try Again", "重试", "再試行", "重試")) { Task { await model.storeModel.detail(summary.repo) } }
                    }
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 20)
            .frame(maxWidth: 1240, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(info.name(for: l.tag))
        .modifier(UninstallConfirmation(uninstalling: $uninstalling))
        .task(id: model.storeModel.siteGeneration) {
            let store = model.storeModel!
            await store.detail(summary.repo)
            await store.checkDevPackage(store.details[summary.repo]?.summary ?? summary)
        }
    }

    /// "Update Channel": for an installed gizlet, the channel it updates from, as
    /// in the Library menu; before installing, the channel Get installs from.
    /// A gizlet without a stable release says "Dev only" and installs dev.
    @ViewBuilder private func channelRow(_ info: StoreSummary) -> some View {
        let store = model.storeModel!
        let installed = store.installed(info)
        let origin = installed.flatMap { model.storeOrigins[$0.id] }
        let installable = installed == nil && !model.apps.contains { $0.id == info.appID } && store.runsHere(info)
        if origin != nil || (installable && info.channels != nil) {
            HStack(spacing: 12) {
                Text(l("Update Channel", "更新通道", "アップデートチャンネル", "更新通道")).font(.headline)
                if let origin, let installed {
                    ChannelPicker(appID: installed.id, current: origin.channel, channels: info.channels)
                        .labelsHidden()
                        .fixedSize()
                } else if info.isDevOnly || store.onlyDevRunsHere(info) {
                    Text(StoreChannel.dev.name(l, version: info.channels?.version(on: .dev))).foregroundStyle(.secondary)
                    if !info.isDevOnly {
                        Text(l("Only the Dev release has a Mac version", "只有开发版有 Mac 版", "Mac版は開発版のみです", "只有開發版有 Mac 版"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    Picker(l("Update Channel", "更新通道", "アップデートチャンネル", "更新通道"), selection: Binding(get: { newChannel ?? .stable }, set: { newChannel = $0 })) {
                        ForEach(StoreChannel.allCases, id: \.self) { channel in
                            Text(channel.name(l, version: info.channels?.version(on: channel))).tag(channel)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if info.isDevOnly {
                    Text(l("Dev only", "只有开发版", "開発版のみ", "只有開發版")).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Who made it: the owner in a hosted gizlet's key (`gizlet.io/<owner>/<slug>`), the GitHub owner the Store names for any other.
    private func ownerName(_ detail: StoreDetail?) -> String? {
        if let key = StoreRepo(summary.repo), key.isHosted { return key.owner }
        return detail?.owner
    }

    /// Category, platform (for games), version, license and where it runs, as a row of facts.
    private func facts(_ detail: StoreDetail?) -> some View {
        let info = detail?.summary ?? summary
        let runsHere = model.storeModel.runsHere(info)
        var items: [(String, String)] = [
            (l("Category", "类别", "カテゴリ", "類別"), info.kindLabel(l)),
        ]
        if let p = info.effectiveGamePlatform {
            items.append((l("Platform", "平台", "プラットフォーム", "平台"), model.storeModel.platformDisplayName(for: p, language: l.tag)))
        }
        items.append(contentsOf: [
            (l("Version", "版本", "バージョン", "版本"), info.version ?? "—"),
            (l("Runs on", "运行于", "動作環境", "運行於"), runsHere ? l("This Mac", "这台 Mac", "このMac", "這台 Mac") : l("Handhelds", "掌机", "携帯ゲーム機", "掌機")),
            (l("License", "许可", "ライセンス", "許可"), detail?.license ?? "—"),
        ])
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, fact in
                if index > 0 { Divider().frame(height: 36) }
                VStack(spacing: 4) {
                    Text(fact.0.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(fact.1).font(.title3.weight(.semibold)).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Permissions declared by an app in `gizlet.toml` / `manifest.json`, shown on its Store detail page.
struct StorePermissionsSection: View {
    @Environment(\.l) private var l
    let permissions: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: l("Permissions", "权限", "権限", "權限"))
            VStack(alignment: .leading, spacing: 10) {
                ForEach(permissions, id: \.self) { perm in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l.appPermission(perm)).font(.callout.weight(.semibold))
                            if let desc = l.appPermissionDescription(perm) {
                                Text(desc).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(perm).font(.caption.monospaced())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(.secondary)
                    }
                    if perm != permissions.last { Divider() }
                }
            }
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.4)))
            Text(l.appPermissionsNote)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Favorites

/// ★ on a Store card: stars the gizlet for the current profile, the same stars
/// as the Library's. A starred gizlet's handheld package is kept on this Mac for cards.
struct FavoriteStar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary
    var onDark = false

    var body: some View {
        let starred = model.isFavorite(item.appID)
        Button { model.handheldModel.toggle(item) } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(starred ? AnyShapeStyle(.yellow) : onDark ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(starred ? l("Remove from Favorites", "取消收藏", "お気に入りから削除", "取消收藏") : l("Add to Favorites", "收藏", "お気に入りに追加", "收藏"))
        .accessibilityLabel(starred ? l("Remove \(item.name(for: l.tag)) from Favorites", "取消收藏\(item.name(for: l.tag))", "\(item.name(for: l.tag))をお気に入りから削除", "取消收藏\(item.name(for: l.tag))")
                                    : l("Add \(item.name(for: l.tag)) to Favorites", "收藏\(item.name(for: l.tag))", "\(item.name(for: l.tag))をお気に入りに追加", "收藏\(item.name(for: l.tag))"))
        .accessibilityAddTraits(starred ? .isSelected : [])
    }
}

/// "★ Favorite" on a gizlet's page.
struct FavoriteButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary

    var body: some View {
        let starred = model.isFavorite(item.appID)
        Button { model.handheldModel.toggle(item) } label: {
            Label(starred ? l("Favorite", "已收藏", "お気に入り済み", "已收藏") : l("Add to Favorites", "收藏", "お気に入りに追加", "收藏"),
                  systemImage: starred ? "star.fill" : "star")
                .fontWeight(.semibold)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(starred ? .yellow : nil)
        .help(starred ? l("Remove from Favorites", "取消收藏", "お気に入りから削除", "取消收藏") : l("Add to Favorites", "收藏", "お気に入りに追加", "收藏"))
        .accessibilityAddTraits(starred ? .isSelected : [])
    }
}

/// On a gizlet's page with a handheld version: whether its handheld package is
/// on this Mac for cards, live download progress, or explicit retry when failed.
struct HandheldNote: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let item: StoreSummary
    var detail: StoreDetail? = nil

    var body: some View {
        let handheld = model.handheldModel!
        let id = item.appID
        if item.hasHandheldPackage || handheld.packages[id] != nil {
            VStack(alignment: .leading, spacing: 8) {
                statusContent(handheld: handheld, id: id)
                if let deps = runtimeNames, !deps.isEmpty {
                    Label(l("Shared runtimes: \(deps.joined(separator: ", ")) (installed automatically on Gizlet OS).",
                            "共享运行时：\(deps.joined(separator: "、"))（安装到质子 OS 时自动拉取并复用）。",
                            "共有ランタイム：\(deps.joined(separator: "、"))（Gizlet OS へのインストール時に自動取得・共有）。",
                            "共用執行時期：\(deps.joined(separator: "、"))（安裝到質子 OS 時自動取得並共用）。"), systemImage: "shippingbox")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func statusContent(handheld: HandheldModel, id: String) -> some View {
        if !model.isFavorite(id) {
            Label(
                l("Star it to put it on a handheld’s card on the TF Card page.",
                  "收藏后，可以在「TF 卡」页把它装进掌机。",
                  "お気に入りにすると、「TF カード」ページで携帯機のカードに入れられます。",
                  "收藏後，可以在「TF 卡」頁把它裝進掌機。"),
                systemImage: "sdcard"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        } else if let transfer = handheld.transfers[id] {
            TransferProgressBar(progress: displayProgress(for: transfer), inline: true) {
                handheld.cancel(id)
            }
        } else if let package = handheld.packages[id] {
            let sizeDesc: String = {
                if let breakdown = model.cardModel?.writeSizeBreakdown(forFavorite: id, onCard: nil), breakdown.runtimeCount > 0 {
                    return l.writeBreakdown(breakdown)
                }
                return l.bytes(package.totalSize)
            }()
            Label(
                l("The handheld version \(package.version) is downloaded (\(sizeDesc)). Insert the handheld’s TF card to put it on the card on the TF Card page.",
                  "掌机版 \(package.version) 已下载（\(sizeDesc)）。插上掌机的 TF 卡，就能在「TF 卡」页把它装进卡里。",
                  "携帯機版 \(package.version) をダウンロードしました（\(sizeDesc)）。携帯機の TF カードを挿すと、「TF カード」ページでカードに入れられます。",
                  "掌機版 \(package.version) 已下載（\(sizeDesc)）。插上掌機的 TF 卡，就能在「TF 卡」頁把它裝進卡裡。"),
                systemImage: "sdcard"
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            if let runtimeError = handheld.runtimeErrors[id] {
                HStack(alignment: .center, spacing: 12) {
                    Label(l.handheldRuntimePrefetchFailed(runtimeError), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer(minLength: 8)
                    Button(l("Try Again", "重试", "再試行", "重試")) {
                        handheld.start(id)
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.orange.opacity(0.35)))
            }
        } else if let error = handheld.errors[id] {
            HStack(alignment: .center, spacing: 12) {
                Label(
                    l("Could not download the handheld version: \(error)",
                      "掌机版下载失败：\(error)",
                      "携帯機版のダウンロードに失敗しました：\(error)",
                      "掌機版下載失敗：\(error)"),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.callout)
                .foregroundStyle(.orange)
                Spacer(minLength: 8)
                Button(l("Try Again", "重试", "再試行", "重試")) {
                    handheld.start(id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.orange.opacity(0.35)))
        } else if handheld.cancelled.contains(id) {
            HStack(alignment: .center, spacing: 12) {
                Label(l.handheldCancelledText, systemImage: "sdcard")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(l.downloadHandheldLabel) {
                    handheld.start(id)
                }
                .controlSize(.small)
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                Label(
                    l("The handheld version downloads when online.",
                      "联网后会下载掌机版。",
                      "オンラインになると携帯機版をダウンロードします。",
                      "連網後會下載掌機版。"),
                    systemImage: "sdcard"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(l.downloadHandheldLabel) {
                    handheld.start(id)
                }
                .controlSize(.small)
            }
        }
    }

    private func displayProgress(for transfer: HandheldTransferState) -> TransferProgress {
        var progress = transfer.progress
        progress.title = l.handheldStageTitle(transfer.stage, detailName: transfer.detailName)
        return progress
    }

    private var runtimeNames: [String]? {
        guard let pkgs = detail?.packages else { return nil }
        var seen = Set<String>()
        var names: [String] = []
        for pkg in pkgs where CardTarget.r36.targets.contains(pkg.target) {
            if let runner = pkg.runner, seen.insert(runner).inserted { names.append(StoreRepo.shortName(of: runner)) }
            for rt in pkg.runtimes ?? [] where seen.insert(rt).inserted { names.append(StoreRepo.shortName(of: rt)) }
        }
        return names.isEmpty ? nil : names
    }
}

/// Curated MP4 gameplay preview player for `StoreDetailView`.
private struct StoreVideoPreviewSection: View {
    @Environment(\.l) private var l
    let videos: [StoreVideo]
    @State private var selectedID: String = ""
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?
    @State private var isMuted = true

    private var activeVideo: StoreVideo? {
        videos.first { $0.id == selectedID } ?? videos.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ShelfHeader(title: l("Preview Videos", "实机视频", "プレイ動画", "實機影片"))
                Spacer()
                Button {
                    isMuted.toggle()
                    player.isMuted = isMuted
                } label: {
                    Label(
                        isMuted
                            ? l("Unmute", "开启声音", "ミュート解除", "開啟聲音")
                            : l("Mute", "静音", "ミュート", "靜音"),
                        systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VideoPlayer(player: player)
                .frame(maxWidth: 680)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(minHeight: 240, maxHeight: 380)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            if videos.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(videos.enumerated()), id: \.element.id) { index, clip in
                            let selected = clip.id == activeVideo?.id
                            let fallbackTitle = l("Clip \(index + 1)", "视频 \(index + 1)", "動画 \(index + 1)", "影片 \(index + 1)")
                            let label = (clip.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                                ? clip.title!
                                : fallbackTitle
                            Button {
                                selectedID = clip.id
                            } label: {
                                Label(label, systemImage: selected ? "play.fill" : "play")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selected ? Color.accentColor : Color.primary.opacity(0.08), in: Capsule())
                                    .foregroundStyle(selected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .onAppear {
            if selectedID.isEmpty, let first = videos.first {
                selectedID = first.id
            }
            loadActiveClip()
        }
        .onChange(of: selectedID) { _, _ in
            loadActiveClip()
        }
        .onChange(of: videos.map(\.id)) { _, ids in
            if !ids.contains(selectedID), let first = videos.first {
                selectedID = first.id
            }
            loadActiveClip()
        }
        .onDisappear {
            teardownPlayer()
        }
    }

    private func loadActiveClip() {
        teardownPlayer()
        guard let clip = activeVideo else { return }
        let item = AVPlayerItem(url: clip.url)
        player.isMuted = isMuted
        looper = AVPlayerLooper(player: player, templateItem: item)
        player.play()
    }

    private func teardownPlayer() {
        player.pause()
        looper = nil
        player.removeAllItems()
    }
}
