import GizletCore
import Foundation

/// The publish console's words: each error the publish API names, platforms,
/// sources and roles. An error says only what happened and what to do.
extension Localizer {
    /// A platform of a build: `gizlet-os`, `windows`, `macos`, `web`, `assets` for `.gzla` packs, or `files` for store files.
    func platform(_ key: String) -> String {
        switch key {
        case "gizlet-os": self("Gizlet OS", "质子 OS", "Gizlet OS", "質子 OS")
        case "windows": "Windows"
        case "macos": "macOS"
        case "web": self("Web", "网页", "Web", "網頁")
        case "assets": self("Shared assets", "共享资源包", "共有アセット", "共享資源包")
        case "files": self("Store files", "商店文件", "ストア用ファイル", "商店檔案")
        default: key
        }
    }

    /// Localized name of a Games platform (`native`, `port`, `portmaster`, `nes`, `snes`, `gb`, `gba`, `pce`, `wswan`, `psp`, `dc`, `naomi`, `atomiswave`).
    func gamePlatform(_ key: String) -> String {
        switch key.lowercased() {
        case "native": self("Native", "原生", "ネイティブ", "原生")
        case "port": self("Port", "移植", "移植", "移植")
        case "portmaster": "PortMaster"
        case "nes": "NES"
        case "snes": "SNES"
        case "gb": "GB"
        case "gba": "GBA"
        case "pce": "PCE"
        case "wswan": "WSwan"
        case "psp": "PSP"
        case "dc": "DC"
        case "naomi": "NAOMI"
        case "atomiswave": "Atomiswave"
        default: key
        }
    }

    func gamePlatform(_ platform: StoreGamePlatform) -> String {
        gamePlatform(platform.rawValue)
    }

    /// Localized name of a Store subcategory (`installer`, `launcher`, `action`, `utility`, etc.).
    func subcategory(_ key: String) -> String {
        switch key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "action": self("Action", "动作", "アクション", "動作")
        case "adventure": self("Adventure", "冒险", "アドベンチャー", "冒險")
        case "arcade": self("Arcade & retro", "街机与复古", "アーケード・レトロ", "街機與復古")
        case "puzzle": self("Puzzle", "益智", "パズル", "益智")
        case "platformer": self("Platformer", "平台跳跃", "プラットフォーマー", "平台跳躍")
        case "rpg": self("RPG & roguelike", "角色扮演与肉鸽", "RPG・ローグライク", "角色扮演與肉鴿")
        case "racing": self("Racing", "竞速", "レース", "競速")
        case "shooter": self("Shooter", "射击", "シューティング", "射擊")
        case "strategy": self("Strategy & cards", "策略与卡牌", "ストラテジー・カード", "策略與卡牌")
        case "sports": self("Sports", "体育", "スポーツ", "體育")
        case "simulation": self("Simulation", "模拟经营", "シミュレーション", "模擬經營")
        case "casual": self("Casual & family", "休闲与亲子", "カジュアル・ファミリー", "休閒與親子")
        case "emulator": self("Emulators", "模拟器", "エミュレーター", "模擬器")
        case "media": self("Music & media", "音乐与影音", "音楽・メディア", "音樂與影音")
        case "reading": self("Reading", "阅读", "読書", "閱讀")
        case "productivity": self("Productivity", "效率", "仕事効率化", "效率")
        case "learning", "education": self("Learning", "学习", "学習", "學習")
        case "utility": self("Utilities", "实用工具", "ユーティリティ", "實用工具")
        case "developer": self("Developer tools", "开发者工具", "開発ツール", "開發者工具")
        case "launcher": self("Launchers", "启动器", "ランチャー", "啟動器")
        case "installer": self("Installers", "安装器", "インストーラー", "安裝器")
        case "network": self("Network & remote", "网络与远程", "ネットワーク・リモート", "網路與遠端")
        case "sync": self("Sync & backup", "同步与备份", "同期・バックアップ", "同步與備份")
        case "server": self("Servers", "服务器", "サーバー", "伺服器")
        default: key
        }
    }

    /// Localized display label of a Gizlet OS app permission ID (`apps.read`, `assets.scan`, `store.install`, etc.).
    func appPermission(_ key: String) -> String {
        switch key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "apps.read":
            self("Read installed apps", "读取本机应用库", "インストール済みアプリの読み取り", "讀取本機應用程式庫")
        case "apps.launch":
            self("Start other apps", "交权启动应用", "ほかのアプリの起動", "交權啟動應用程式")
        case "status.read":
            self("Read device and playback status", "读取设备与播放状态", "端末と再生状態の読み取り", "讀取裝置與播放狀態")
        case "system.open":
            self("Open system pages", "跳转内置系统页面", "システム画面を開く", "開啟內建系統頁面")
        case "device.control":
            self("Control volume, brightness, playback and sleep", "调节音量、亮度、播放与休眠", "音量・明るさ・再生・スリープの操作", "調整音量、亮度、播放與休眠")
        case "fs.external":
            self("Manage card and home files, read USB drives", "管理存储卡与主目录文件，读取 U 盘", "カードやホームのファイル管理・USB ドライブ読み取り", "管理記憶卡與主目錄檔案，讀取 USB 隨身碟")
        case "saves.manage":
            self("Back up, restore and clear saves", "备份、还原与清空存档", "セーブのバックアップ・復元・消去", "備份、還原與清除存檔")
        case "packages.manage":
            self("Install and uninstall apps", "本地安装与卸载应用", "アプリのインストールとアンインストール", "本機安裝與解除安裝應用程式")
        case "assets.scan":
            self("Scan storage index for local game assets", "扫描本地存储索引匹配游戏资源", "ローカルストレージのゲーム素材をスキャン", "掃描本機儲存索引配對遊戲資源")
        case "store.install":
            self("Install packages from the Gizlet Store", "从质子商店请求安装应用与游戏", "Gizlet ストアからパッケージをインストール", "從質子商店請求安裝應用程式與遊戲")
        default:
            key
        }
    }

    func appPermission(_ permission: StoreAppPermission) -> String {
        appPermission(permission.rawValue)
    }

    /// Short localized description of what a Gizlet OS app permission allows, or nil for unknown future IDs.
    func appPermissionDescription(_ key: String) -> String? {
        switch key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "apps.read":
            self("List installed apps, icons, and recent play status.",
                 "读取已安装应用列表、图标与最近运行状态。",
                 "インストール済みアプリの一覧・アイコン・最近の起動状態を読み取ります。",
                 "讀取已安裝應用程式清單、圖示與最近執行狀態。")
        case "apps.launch":
            self("Hand off the screen to launch another installed app.",
                 "将屏幕交权给其他已安装的应用并启动它。",
                 "画面を引き渡してほかのインストール済みアプリを起動します。",
                 "將螢幕交權給其他已安裝的應用程式並啟動它。")
        case "status.read":
            self("Read battery, network, audio, brightness, and playback status.",
                 "读取电量、网络、音量、亮度与播放状态。",
                 "バッテリー・ネットワーク・音量・明るさ・再生状態を読み取ります。",
                 "讀取電量、網路、音量、亮度與播放狀態。")
        case "system.open":
            self("Open built-in Gizlet OS system screens.",
                 "打开质子 OS 内置的系统页面。",
                 "Gizlet OS の組み込みシステム画面を開きます。",
                 "開啟質子 OS 內建的系統頁面。")
        case "device.control":
            self("Adjust system volume, brightness, background playback, and sleep.",
                 "调节系统音量、屏幕亮度、后台播放与休眠。",
                 "システムの音量・明るさ・バックグラウンド再生・スリープを操作します。",
                 "調整系統音量、螢幕亮度、背景播放與休眠。")
        case "fs.external":
            self("Browse and manage files on storage cards, home folders, and USB drives.",
                 "浏览并管理存储卡、主目录与 USB 存储设备中的文件。",
                 "ストレージカード・ホームフォルダ・USB ドライブのファイルを閲覧・管理します。",
                 "瀏覽並管理記憶卡、主目錄與 USB 儲存裝置中的檔案。")
        case "saves.manage":
            self("Back up, restore, and clear app saves for the current profile.",
                 "备份、还原或清空当前用户配置的应用存档。",
                 "現在のプロファイルのアプリセーブをバックアップ・復元・消去します。",
                 "備份、還原或清除目前使用者設定檔的應用程式存檔。")
        case "packages.manage":
            self("Inspect storage usage, install local .gzl packages, and uninstall apps.",
                 "查看存储占用、安装本地 .gzl 安装包或卸载应用。",
                 "ストレージ使用量の確認、ローカル .gzl パッケージのインストール、アンインストールを行います。",
                 "查看儲存空間使用量、安裝本機 .gzl 套件或解除安裝應用程式。")
        case "assets.scan":
            self("Read-only scan of the handheld’s storage index to match local ROMs or game files without modifying system bindings.",
                 "只读借用掌机本地存储索引匹配游戏文件或 ROM，不修改系统资源绑定。",
                 "携帯機のストレージ索引を読み取り専用でスキャンし、システム設定を変更せずにローカルの ROM やゲームファイルを照合します。",
                 "唯讀借用掌機本機儲存索引配對遊戲檔案或 ROM，不修改系統資源綁定。")
        case "store.install":
            self("Queue Gizlet Store packages for installation on the handheld after a single confirmation prompt.",
                 "经用户单次确认后，按顺序从质子商店下载并安装应用、游戏及所需运行时。",
                 "一度の確認ダイアログの後、Gizlet ストアからパッケージと必要なランタイムを順番にインストールします。",
                 "經使用者單次確認後，依序從質子商店下載並安裝應用程式、遊戲及所需執行時期。")
        default:
            nil
        }
    }

    func appPermissionDescription(_ permission: StoreAppPermission) -> String? {
        appPermissionDescription(permission.rawValue)
    }

    var appPermissionsNote: String {
        self("Installing grants none of them: on Gizlet OS each profile turns them on, one by one, in the app’s details.",
             "安装后均为关闭：在质子 OS 上，每位用户在应用详情里逐项开启。",
             "インストールしただけではどれも許可されません。Gizlet OS ではプロファイルごとに、アプリの詳細で 1 つずつオンにします。",
             "安裝後皆為關閉：在質子 OS 上，每位使用者在應用程式詳細資訊裡逐項開啟。")
    }

    /// Concise type/platform badge for a gizlet in "My Gizlets" switcher & header.
    func gizletTypeBadge(kind: String?, category: String?, platform: String?, subcategories: [String]? = nil) -> String {
        if kind == "runtime" { return self("Runtime", "Runtime", "ランタイム", "Runtime") }
        if kind == "service" { return self("Service", "服务", "サービス", "服務") }
        let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedSubcategories = (subcategories ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if cat == "installer" || normalizedSubcategories.contains("installer") { return subcategory("installer") }
        if cat == "launcher" || normalizedSubcategories.contains("launcher") { return subcategory("launcher") }
        let p = (platform?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "native"
        if cat == "game" {
            if p == "native" { return self("Native Game", "原生游戏", "ネイティブゲーム", "原生遊戲") }
            return gamePlatform(p)
        }
        if p != "native" { return gamePlatform(p) }
        return self("App", "应用", "アプリ", "應用")
    }

    /// Local validation message for a Gizlet ID.
    func linkProblem(_ problem: GizletLinkValidation.Problem) -> String {
        switch problem {
        case .empty:
            return self("Enter a Gizlet ID.", "请输入 Gizlet ID。", "Gizlet ID を入力してください。", "請輸入 Gizlet ID。")
        case .tooLong:
            return self("At most \(GizletLinkValidation.maxLength) characters.", "最多 \(GizletLinkValidation.maxLength) 个字符。", "最大 \(GizletLinkValidation.maxLength) 文字までです。", "最多 \(GizletLinkValidation.maxLength) 個字元。")
        case .tooShort(let min):
            return self("Needs at least \(min) characters.", "至少需要 \(min) 个字符。", "\(min) 文字以上必要です。", "至少需要 \(min) 個字元。")
        case .format:
            return self("Use lowercase letters, digits and single hyphens, starting with a letter.",
                        "只能用小写字母、数字和单个连字符，且必须以字母开头。",
                        "小文字・数字・単一のハイフンのみ使用でき、英字で始める必要があります。",
                        "只能用小寫字母、數字和單個連字號，且必須以字母開頭。")
        }
    }

    /// Formats an app + missing runtimes write-size breakdown ("本体 + 缺失 runtime = 合计").
    func writeBreakdown(_ breakdown: CardModel.WriteSizeBreakdown, includeTotal: Bool = true) -> String {
        let app = bytes(breakdown.appBytes)
        guard breakdown.runtimeCount > 0 else { return app }
        let rtCount = breakdown.runtimeCount
        if breakdown.unknownRuntimeCount == rtCount {
            return self("\(app) + \(rtCount) missing \(rtCount == 1 ? "runtime" : "runtimes")",
                        "本体 \(app) + 缺失运行时 \(rtCount) 个",
                        "本体 \(app) + 不足ランタイム \(rtCount) 個",
                        "本體 \(app) + 缺失執行時期 \(rtCount) 個")
        }
        let rt = bytes(breakdown.runtimeBytes)
        let plus = breakdown.unknownRuntimeCount > 0 ? "+" : ""
        let total = bytes(breakdown.totalBytes)
        if includeTotal {
            return self("\(app) + \(rt)\(plus) (\(rtCount) \(rtCount == 1 ? "runtime" : "runtimes")) = \(total)\(plus)",
                        "本体 \(app) + 缺失运行时 \(rt)\(plus)（\(rtCount) 个）= 共 \(total)\(plus)",
                        "本体 \(app) + ランタイム \(rt)\(plus)（\(rtCount) 個）= 合計 \(total)\(plus)",
                        "本體 \(app) + 缺失執行時期 \(rt)\(plus)（\(rtCount) 個）= 共 \(total)\(plus)")
        }
        return self("\(app) + \(rt)\(plus) (\(rtCount) \(rtCount == 1 ? "runtime" : "runtimes"))",
                    "本体 \(app) + 缺失运行时 \(rt)\(plus)（\(rtCount) 个）",
                    "本体 \(app) + ランタイム \(rt)\(plus)（\(rtCount) 個）",
                    "本體 \(app) + 缺失執行時期 \(rt)\(plus)（\(rtCount) 個）")
    }

    /// Where a build came from.
    func source(_ source: HostedBuild.Source?) -> String {
        switch source?.kind {
        case "web": self("Web", "网页", "Web", "網頁")
        case "macos": self("macOS Launcher", "macOS 启动器", "macOS ランチャー", "macOS 啟動器")
        case "windows": self("Windows Launcher", "Windows 启动器", "Windows ランチャー", "Windows 啟動器")
        case "script": self("Script", "脚本", "スクリプト", "腳本")
        case "api-key": "API key"
        case "github-actions": "GitHub Actions"
        case "github": "GitHub Release"
        default: source?.kind ?? ""
        }
    }

    func role(_ build: HostedBuild) -> String {
        switch build.status {
        case "uploading": return self("Uploading", "上传中", "アップロード中", "上傳中")
        case "checking": return self("Checking", "检查中", "確認中", "檢查中")
        case "failed": return self("Failed the checks", "没通过检查", "チェック不合格", "沒通過檢查")
        default: break
        }
        switch build.role {
        case "latest": return self("Latest dev", "最新开发版", "最新の開発版", "最新開發版")
        case "spare": return self("Spare", "备用", "予備", "備用")
        case "stable": return self("Current stable", "当前正式版", "現在の正式版", "目前正式版")
        case "previous_stable": return self("Previous stable", "上一个正式版", "ひとつ前の正式版", "上一個正式版")
        default: return build.isStable ? self("Stable", "正式版", "正式版", "正式版") : self("Dev", "开发版", "開発版", "開發版")
        }
    }

    /// The pill in a hosted gizlet's header.
    func visibility(_ state: HostedState) -> String {
        guard state.builds.contains(where: \.isReady) else {
            return self("No installable build yet", "还没有可安装的 build", "インストールできるビルドはまだありません", "還沒有可安裝的 build")
        }
        switch state.visibility {
        case "listed": return self("Listed in the Store", "已上架", "ストアに掲載中", "已上架")
        case "unpublished": return self("Unpublished", "未发布", "非公開", "未發佈")
        case "blocked": return self("Blocked", "已屏蔽", "ブロック済み", "已封鎖")
        default: return self("Published, waiting for editors to list it", "已发布，等待编辑上架", "公開済み。編集部の掲載待ち", "已發佈，等待編輯上架")
        }
    }

    /// Why a build did not pass the checks, and what to do.
    func buildFailure(_ build: HostedBuild) -> String {
        let reason = build.error.map { $0.hasSuffix(".") || $0.hasSuffix("。") ? String($0.dropLast()) : $0 }
        let label = build.build.map { "#\($0)" } ?? build.tag
        if let reason {
            return self("Build \(label) did not pass the checks: \(reason). Fix it, package again and upload; build number \(label) is not used again.",
                        "build \(label) 没通过检查：\(reason)。修好后重新打包再上传；build 号 \(label) 不会再用。",
                        "ビルド \(label) はチェックに通りませんでした：\(reason)。修正してパッケージを作り直し、アップロードしてください。ビルド番号 \(label) は再利用されません。",
                        "build \(label) 沒通過檢查：\(reason)。修好後重新打包再上傳；build 號 \(label) 不會再用。")
        }
        return self("Build \(label) did not pass the checks. Fix it, package again and upload; build number \(label) is not used again.",
                    "build \(label) 没通过检查。修好后重新打包再上传；build 号 \(label) 不会再用。",
                    "ビルド \(label) はチェックに通りませんでした。修正してパッケージを作り直し、アップロードしてください。ビルド番号 \(label) は再利用されません。",
                    "build \(label) 沒通過檢查。修好後重新打包再上傳；build 號 \(label) 不會再用。")
    }

    /// Why a repository cannot be bound.
    func bindReason(_ repo: GitHubRepoList.Repo) -> String {
        switch repo.reason {
        case "app_not_installed": self("Install the Gizlet GitHub App on the private repository first", "私有仓库要先安装 gizlet GitHub App", "非公開リポジトリには先に Gizlet GitHub App をインストールしてください", "私有儲存庫要先安裝 gizlet GitHub App")
        case "taken": self("Already bound to \(repo.boundTo ?? "another gizlet")", "已经绑给了 \(repo.boundTo ?? "别的 gizlet")", "\(repo.boundTo ?? "別の gizlet") と連携済み", "已經綁給了 \(repo.boundTo ?? "別的 gizlet")")
        case "store_gizlet": self("Already published to the Store with GitHub Actions; it cannot be bound", "已经用 GitHub Actions 发布到 Store，不能绑定", "GitHub Actions でストアに公開済みのため連携できません", "已經用 GitHub Actions 發佈到 Store，不能綁定")
        default: self("You need admin or maintain permission", "需要 admin 或 maintain 权限", "admin または maintain 権限が必要です", "需要 admin 或 maintain 權限")
        }
    }

    /// An error of the publish console. `build`, `name`, `key`, `slug` and `appID` fill in the words where an error names them.
    func publishError(_ error: Error, build: Int? = nil, name: String? = nil, key: String? = nil, slug: String? = nil, appID: String? = nil) -> String {
        if let error = error as? PublishProjectError {
            switch error {
            case .noGizletToml:
                return self(
                    "This folder has no gizlet.toml. Choose the project root folder containing gizlet.toml.",
                    "这个文件夹里没有 gizlet.toml。请选择包含 gizlet.toml 的项目根目录。",
                    "このフォルダには gizlet.toml がありません。gizlet.toml を含むプロジェクトのルートフォルダを選んでください。",
                    "這個資料夾裡沒有 gizlet.toml。請選擇包含 gizlet.toml 的專案根目錄。")
            case .fileChanged(let file):
                guard let n = build else {
                    return self("\(file) changed after it was scanned. Scan again and upload.", "\(file) 在扫描后变了。重新扫描后再上传。",
                                "スキャン後に \(file) が変更されました。再スキャンしてからアップロードしてください。", "\(file) 在掃描後變了。重新掃描後再上傳。")
                }
                return self("\(file) changed during the upload. Scan again and upload; build number #\(n) is not used again.",
                            "\(file) 在上传时变了。重新扫描后再上传；build 号 #\(n) 不会再用。",
                            "アップロード中に \(file) が変更されました。再スキャンしてからアップロードしてください。ビルド番号 #\(n) は再利用されません。",
                            "\(file) 在上傳時變了。重新掃描後再上傳；build 號 #\(n) 不會再用。")
            case .unreadable(let detail):
                return self(detail, "读不了项目文件：\(detail)", "プロジェクトのファイルを読み込めません：\(detail)", "讀不了專案檔案：\(detail)")
            }
        }
        if let error = error as? ZipPatchError {
            return self("Package check failed: \(error.localizedDescription)", "包校验失败：\(error.localizedDescription)",
                        "パッケージの確認に失敗しました：\(error.localizedDescription)", "套件驗證失敗：\(error.localizedDescription)")
        }
        guard let error = error as? PublishAPIError else { return describe(error) }
        let message = error.message
        let n = build.map { "#\($0)" } ?? ""
        switch error.code {
        case "offline":
            return self("gizlet.io cannot be reached; check the connection.", "无法连接 gizlet.io，请检查网络。", "gizlet.io に接続できません。ネットワーク接続を確認してください。", "無法連接 gizlet.io，請檢查網路。")
        case "unauthorized":
            return self("The sign-in has expired; sign in again.", "登录已失效，再登录一次。", "サインインの有効期限が切れました。もう一度サインインしてください。", "登入已失效，再登入一次。")
        case "access_denied":
            return self("The sign-in was denied in the browser.", "你在浏览器里拒绝了这次登录。", "ブラウザでサインインが拒否されました。", "你在瀏覽器裡拒絕了這次登入。")
        case "expired_token":
            return self("The code expired; sign in again.", "代码过期了，再登录一次。", "コードの有効期限が切れました。もう一度サインインしてください。", "代碼過期了，再登入一次。")
        case "bad_slug":
            return self("Use only letters, digits and . _ -, and do not leave it empty.", "只能用字母、数字和 . _ -，不能空着。", "使えるのは英数字と . _ - だけで、空にはできません。", "只能用字母、數字和 . _ -，不能空著。")
        case "exists":
            let slug = slug ?? ""
            return self("You already have a gizlet named \(slug).", "你已经有一个叫 \(slug) 的 gizlet。", "\(slug) という gizlet はすでにあります。", "你已經有一個叫 \(slug) 的 gizlet。")
        case "id_taken":
            let id = appID ?? "id"
            return self("\(id) is already another gizlet's id. Change the id in gizlet.toml and try again.", "\(id) 已经是另一个 gizlet 的 id。改掉 gizlet.toml 里的 id 再来。",
                        "\(id) はすでに別の gizlet の id です。gizlet.toml の id を変えてからやり直してください。", "\(id) 已經是另一個 gizlet 的 id。改掉 gizlet.toml 裡的 id 再來。")
        case "bad_id":
            return self("The id in gizlet.toml is not valid: it must look like io.gizlet.rocket-snail, lowercase letters, digits, - and _ in dot-separated parts.",
                        "gizlet.toml 的 id 不合格：要像 io.gizlet.rocket-snail 这样，用小写字母、数字、- 和 _，以点分隔。",
                        "gizlet.toml の id が正しくありません。io.gizlet.rocket-snail のように、小文字・数字・-・_ をドットで区切ってください。",
                        "gizlet.toml 的 id 不合格：要像 io.gizlet.rocket-snail 這樣，用小寫字母、數字、- 和 _，以點分隔。")
        case "bad_version":
            return self("The version must be X.Y.Z, such as 0.2.0.", "版本号要是 X.Y.Z，比如 0.2.0。", "バージョンは 0.2.0 のような X.Y.Z の形にしてください。", "版本號要是 X.Y.Z，比如 0.2.0。")
        case "unverified":
            return self("To create a hosted gizlet, verify your email or link a GitHub, X or Discord sign-in on gizlet.io first.",
                        "建立托管 gizlet 要先验证邮箱，或者在 gizlet.io 绑定 GitHub、X 或 Discord 登录。",
                        "ホスト型 gizlet を作成するには、先にメールアドレスを確認するか、gizlet.io で GitHub・X・Discord のサインインを連携してください。",
                        "建立託管 gizlet 要先驗證電子郵件，或者在 gizlet.io 綁定 GitHub、X 或 Discord 登入。")
        case "too_many_gizlets":
            return self("An account can have at most 20 hosted gizlets. Delete one you no longer use first.", "一个账号最多 20 个托管 gizlet。删掉不用的再建立。",
                        "1 つのアカウントで作れるホスト型 gizlet は 20 個までです。使わないものを削除してから作成してください。", "一個帳號最多 20 個託管 gizlet。刪掉不用的再建立。")
        case "bad_toml":
            return self("gizlet.toml has an error: \(message)", "gizlet.toml 有错：\(message)", "gizlet.toml にエラーがあります：\(message)", "gizlet.toml 有錯：\(message)")
        case "id_mismatch":
            return self("This folder's gizlet.toml is another gizlet's, not \(name ?? "this one")'s. Choose another folder.", "这个文件夹的 gizlet.toml 是别的 gizlet 的，不是 \(name ?? "它") 的。换文件夹。",
                        "このフォルダの gizlet.toml は別の gizlet のもので、\(name ?? "この gizlet") のものではありません。別のフォルダを選んでください。",
                        "這個資料夾的 gizlet.toml 是別的 gizlet 的，不是 \(name ?? "它") 的。換資料夾。")
        case "hosted_mismatch":
            let key = key ?? "gizlet.io/…"
            return self("This folder's gizlet.toml has another hosted than \(key). Change that line or choose another folder.", "这个文件夹的 gizlet.toml 写的 hosted 不是 \(key)。改掉这一行，或者换文件夹。",
                        "このフォルダの gizlet.toml の hosted は \(key) ではありません。この行を直すか、別のフォルダを選んでください。", "這個資料夾的 gizlet.toml 寫的 hosted 不是 \(key)。改掉這一行，或者換資料夾。")
        case "missing_package", "extra_package", "missing_file", "extra_file", "missing_asset", "extra_asset", "bad_file":
            return self("What was handed in does not match gizlet.toml (\(message)). Scan again and upload.", "交上去的文件和 gizlet.toml 对不上（\(message)）。重新扫描后再上传。",
                        "提出したファイルが gizlet.toml と一致しません（\(message)）。再スキャンしてからアップロードしてください。", "交上去的檔案和 gizlet.toml 對不上（\(message)）。重新掃描後再上傳。")
        case "too_many_builds":
            return self("This gizlet has had 50 builds today; upload again tomorrow.", "这个 gizlet 今天已经上传了 50 个 build，明天再传。",
                        "この gizlet は今日すでに 50 回ビルドをアップロードしています。明日またアップロードしてください。", "這個 gizlet 今天已經上傳了 50 個 build，明天再傳。")
        case "build_expired", "unknown_blob":
            guard build != nil else {
                return self("The build was not finished within 24 hours and was dropped. Upload again.", "这个 build 开了 24 小时还没传完，已经作废。重新上传。",
                            "このビルドは 24 時間以内に完了しなかったため破棄されました。もう一度アップロードしてください。", "這個 build 開了 24 小時還沒傳完，已經作廢。重新上傳。")
            }
            return self("Build \(n) was not finished within 24 hours and was dropped. Upload again; build number \(n) is not used again.",
                        "build \(n) 开了 24 小时还没传完，已经作废。重新上传；build 号 \(n) 不会再用。",
                        "ビルド \(n) は 24 時間以内に完了しなかったため破棄されました。もう一度アップロードしてください。ビルド番号 \(n) は再利用されません。",
                        "build \(n) 開了 24 小時還沒傳完，已經作廢。重新上傳；build 號 \(n) 不會再用。")
        case "incomplete":
            return self("Some files are not uploaded yet; try again.", "还有文件没传完，再试一次。", "まだアップロードが終わっていないファイルがあります。もう一度お試しください。", "還有檔案沒傳完，再試一次。")
        case "bad_part":
            return self("A part did not match what gizlet.io expected; upload again.", "分片和服务器对不上，重新上传。", "パートがサーバーの想定と一致しません。もう一度アップロードしてください。", "分片和伺服器對不上，重新上傳。")
        case "not_promotable", "not_ready":
            return self("This build cannot be set as stable yet: choose a ready release. Refresh and try again.",
                        "这个版本还不能设为稳定版：请选择已就绪的版本。刷新后再试。",
                        "このビルドは安定版に設定できません。準備完了のリリースを選んでからもう一度お試しください。",
                        "這個版本還不能設為穩定版：請選擇已就緒的版本。重新整理後再試。")
        case "source_not_mirrored":
            return self("This build's packages are no longer in storage; upload a fresh build first.",
                        "这个版本的包已不在存储中，请先上传一个新的 build。",
                        "このビルドのパッケージはストレージに残っていません。新しいビルドをアップロードしてください。",
                        "這個版本的套件已不在儲存空間中，請先上傳一個新的 build。")
        case "packages_not_registered", "packages_already_registered":
            return self("The upload session changed; start the upload again.",
                        "上传会话状态已变，请重新开始上传。",
                        "アップロードの状態が変わりました。最初からやり直してください。",
                        "上傳工作階段狀態已變，請重新開始上傳。")
        case "infected":
            return self("This build was quarantined by malware checks and cannot be set as stable.",
                        "这个版本未通过安全检查，不能设为稳定版。",
                        "このビルドはセキュリティ検査で隔離されたため、安定版に設定できません。",
                        "這個版本未通過安全檢查，不能設為穩定版。")
        case "repeat_infringer":
            return self("This account is suspended from publishing.",
                        "该账号已被暂停发布权限。",
                        "このアカウントは公開が停止されています。",
                        "該帳號已被暫停發佈權限。")
        case "bad_request":
            return self("The request was rejected (\(message)); refresh and try again.",
                        "请求被拒绝（\(message)），刷新后再试。",
                        "リクエストが拒否されました（\(message)）。更新してからもう一度お試しください。",
                        "請求被拒絕（\(message)），重新整理後再試。")
        case "stable_in_progress":
            return self("A stable release is being checked; wait until it is live or has failed.", "正式版正在检查，等它上线或者失败后再试。",
                        "正式版を確認中です。公開されるか失敗するまでお待ちください。", "正式版正在檢查，等它上線或者失敗後再試。")
        case "version_not_higher":
            return self("The new version must be higher than the next stable version.", "新版本要比现在的下一正式版高。", "新しいバージョンは次の正式版より大きくしてください。", "新版本要比現在的下一正式版高。")
        case "scope", "not_owner":
            return self("This account cannot manage this gizlet. Make sure you are signed in as its owner.", "这个账号不能管理这个 gizlet。确认登录的是它的 owner。",
                        "このアカウントではこの gizlet を管理できません。所有者としてサインインしているか確認してください。", "這個帳號不能管理這個 gizlet。確認登入的是它的 owner。")
        case "not_bound":
            return self("That repository is not bound to this gizlet.", "那个仓库没有绑定这个 gizlet。", "そのリポジトリはこの gizlet と連携していません。", "那個儲存庫沒有綁定這個 gizlet。")
        case "browser_required":
            return self("This needs the gizlet.io website or a Launcher sign-in; sign in again.", "这一步要在 gizlet.io 网页上做，或者重新登录启动器。",
                        "この操作には gizlet.io のウェブサイトか、ランチャーでのサインインが必要です。もう一度サインインしてください。", "這一步要在 gizlet.io 網頁上做，或者重新登入啟動器。")
        case "github_not_linked":
            return self("Your Gizlet account is not connected to GitHub yet. Connect it so your permission on repositories can be checked.",
                        "你的 Gizlet 账号还没有连接 GitHub。连接后才能确认你对仓库的权限。",
                        "Gizlet アカウントはまだ GitHub に接続されていません。接続すると、リポジトリへの権限を確認できます。",
                        "你的 Gizlet 帳號還沒有連接 GitHub。連接後才能確認你對儲存庫的權限。")
        case "forbidden":
            return self("You need admin or maintain permission on the repository.", "需要 admin 或 maintain 权限。", "リポジトリの admin または maintain 権限が必要です。", "需要 admin 或 maintain 權限。")
        case "app_not_installed":
            return self("Install the Gizlet GitHub App on the private repository first.", "私有仓库要先安装 gizlet GitHub App。", "非公開リポジトリには先に Gizlet GitHub App をインストールしてください。", "私有儲存庫要先安裝 gizlet GitHub App。")
        case "repo_taken":
            return self("This repository is bound to another gizlet, or already published to the Store with GitHub Actions.", "这个仓库已经绑给了别的 gizlet，或者已经用 GitHub Actions 发布到 Store。",
                        "このリポジトリはすでに別の gizlet と連携しているか、GitHub Actions でストアに公開されています。", "這個儲存庫已經綁給了別的 gizlet，或者已經用 GitHub Actions 發佈到 Store。")
        case "not_found":
            return self("gizlet.io cannot find it; it may have been deleted.", "gizlet.io 上找不到它，可能已经删除了。", "gizlet.io で見つかりません。削除された可能性があります。", "gizlet.io 上找不到它，可能已經刪除了。")
        case "taken":
            return self("That Gizlet ID is already taken.", "这个 Gizlet ID 已被占用。", "その Gizlet ID はすでに使用されています。", "這個 Gizlet ID 已被佔用。")
        case "reserved":
            return self("That Gizlet ID is reserved.", "这个 Gizlet ID 是系统保留词。", "その Gizlet ID は予約されています。", "這個 Gizlet ID 是系統保留詞。")
        case "too_short", "bad_link":
            return self(message, "Gizlet ID 格式或长度不符合要求：\(message)", "Gizlet ID の形式または長さが正しくありません：\(message)", "Gizlet ID 格式或長度不符合要求：\(message)")
        case "github_relink":
            return self("GitHub no longer accepts the linked account; reconnect GitHub on gizlet.io.", "GitHub 授权已失效，请在 gizlet.io 重新连接 GitHub。", "GitHub 連携の認証が失効しました。gizlet.io で再接続してください。", "GitHub 授權已失效，請在 gizlet.io 重新連接 GitHub。")
        default:
            return self("gizlet.io: \(message)", "gizlet.io：\(message)", "gizlet.io：\(message)", "gizlet.io：\(message)")
        }
    }

    /// Confirmation dialog body when promoting a build (or rolling back) to the stable channel.
    func promoteMessage(for build: HostedBuild, in state: HostedState) -> String {
        let tag = build.tag
        var text = build.isPreviousStable
            ? self("Point the stable channel back to \(tag) immediately:", "立即将稳定版通道切回 \(tag)：",
                   "安定版チャンネルをすぐに \(tag) へ戻します：", "立即將穩定版通道切回 \(tag)：")
            : self("Point the stable channel to \(tag) immediately:", "立即将稳定版通道指向 \(tag)：",
                   "安定版チャンネルをすぐに \(tag) へ向けます：", "立即將穩定版通道指向 \(tag)：")
        text += "\n\n• " + self("Takes effect instantly with no repackaging; every byte stays identical.",
                                "无需重新打包，秒级生效；包内容逐字节不变。",
                                "再パッケージなしで即時反映され、パッケージ内容は 1 バイトも変わりません。",
                                "無需重新打包，秒級生效；套件內容逐位元組不變。")
        text += "\n• " + self("Handhelds, Macs and Windows PCs on the stable channel receive \(tag).",
                              "stable 通道的掌机、Mac 和 Windows 会收到 \(tag)。",
                              "安定版チャンネルの携帯機、Mac、Windows に \(tag) が届きます。",
                              "stable 通道的掌機、Mac 和 Windows 會收到 \(tag)。")
        if let current = state.stableTag, current != tag {
            text += "\n• " + self("\(current) is kept as the previous stable release for one-click rollback.",
                                  "\(current) 会保留为上一稳定版，随时可一键回滚。",
                                  "\(current) は前の安定版として保持され、いつでもロールバックできます。",
                                  "\(current) 會保留為上一穩定版，隨時可一鍵回滾。")
            if build.hasAssets || !state.latestReusableAssets.isEmpty {
                text += "\n• " + self("If shared .gzla asset packs changed, the old stable's replaced .gzla files are reclaimed immediately (code-only updates keep rollback intact).",
                                      "若共享 .gzla 资源包发生变化，旧正式版被替换的 .gzla 会立即回收（仅改代码时仍可一键回滚）。",
                                      "共有 .gzla アセットパックが変更されている場合、旧安定版の古い .gzla は即座に回収されます（コードのみの変更時はロールバックを維持します）。",
                                      "若共享 .gzla 資源包有所變動，舊正式版被取代的 .gzla 會立即回收（僅改程式碼時仍可一鍵回滾）。")
            }
        }
        return text
    }
}
