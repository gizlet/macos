import GizletCore
import Foundation

extension Localizer {
    /// An error as the interface shows it, in its language. Details that come
    /// from a package, a server or the system (file names, HTTP statuses) are
    /// kept as they are, after a translated explanation.
    public func describe(_ error: Error) -> String {
        switch error {
        case let error as PackageError:
            switch error {
            case .invalid(let detail): return self("Not a valid package: \(detail)", "不是有效的软件包：\(detail)", "無効なパッケージです：\(detail)", "不是有效的軟體套件：\(detail)")
            case .unsupported(let detail): return self(detail, "这台 Mac 无法运行它：\(detail)", "このMacでは実行できません：\(detail)", "這台 Mac 無法執行：\(detail)")
            case .running(let id): return self("\(id) is running; quit it first", "\(id) 正在运行，请先退出", "\(id)は実行中です。先に終了してください", "\(id) 正在運行，請先退出")
            case .notInstalled(let id): return self("\(id) is not installed", "\(id) 没有安装", "\(id)はインストールされていません", "\(id) 沒有安裝")
            case .assetReuseInvalid(let name, let reason):
                return self("Installed asset pack \(name) could not be reused: \(reason)", "已安装的资源包 \(name) 无法复用：\(reason)", "インストール済みのアセットパック \(name) を再利用できません：\(reason)", "已安裝的資源包 \(name) 無法重複使用：\(reason)")
            case .assetRequired(let name):
                return self("Asset \(name) is required and cannot be removed", "资源 \(name) 为必需项，无法移除", "アセット \(name) は必須のため削除できません", "資源 \(name) 為必需項目，無法移除")
            case .io(let detail): return self(detail, "文件操作失败：\(detail)", "ファイル操作に失敗しました：\(detail)", "檔案操作失敗：\(detail)")
            }
        case let error as RunningApps.Refusal:
            switch error {
            case .running(let id): return self("\(id) is running; quit it first", "\(id) 正在运行，请先退出", "\(id)は実行中です。先に終了してください", "\(id) 正在運行，請先退出")
            case .busy(let id): return self("\(id) is being updated; try again when it is done", "\(id) 正在更新，完成后再试", "\(id)を更新中です。完了後にもう一度お試しください", "\(id) 正在更新，完成後再試")
            }
        case let error as StoreInstallError:
            switch error {
            case .notFromStore(let id):
                return self("\(id) was installed from a file, so it has no update channel; install it from the Store first", "\(id) 是从文件安装的，没有更新渠道；请先从商店安装", "\(id)はファイルからインストールされているため、更新チャンネルがありません。先にストアからインストールしてください", "\(id) 是從檔案安裝的，沒有更新頻道；請先從商店安裝")
            case .changedWhileWaiting(let id):
                return self("\(id) changed while waiting to update; check for updates again", "\(id) 在等待更新时发生了变化，请重新检查更新", "更新待ちの間に\(id)が変更されました。もう一度更新を確認してください", "\(id) 在等待更新時發生了變化，請重新檢查更新")
            case .notReady: return self("The package is still being checked; try again in a minute", "软件包仍在检查中，请稍后再试", "パッケージを確認中です。しばらくしてからお試しください", "軟體套件仍在檢查中，請稍後再試")
            case .badPackage: return self("The Gizlet Store sent an invalid package", "Gizlet 商店返回了无效的软件包", "Gizletストアから無効なパッケージを受け取りました", "Gizlet 商店返回了無效的軟體套件")
            case .updateBaseGameForDLC(let appName, let slotName):
                return self("The expansion pack \(slotName) for this version of \(appName) is no longer on the Store. Update \(appName) first, then download it again.",
                            "\(appName) 当前版本对应的扩展包「\(slotName)」已下线。请先更新游戏本体，再重新下载扩展包。",
                            "\(appName) のこのバージョン向け拡張パック「\(slotName)」はストアにありません。先に本体を更新してから再ダウンロードしてください。",
                            "\(appName) 目前版本對應的擴充包「\(slotName)」已下架。請先更新遊戲本體，再重新下載擴充包。")
            }
        case let error as StoreAPIError:
            if error == .offline { return self("The Gizlet Store cannot be reached; check the connection", "无法连接 Gizlet 商店，请检查网络", "Gizletストアに接続できません。ネットワーク接続を確認してください", "無法連接 Gizlet 商店，請檢查網路") }
            if error.code == "launcher_upgrade_required" {
                return self("This gizlet requires a newer version of Gizlet. Update the app and try again.",
                            "这个作品需要更新版本的 Gizlet 才能安装，请先更新应用后再试。",
                            "この Gizlet をインストールするには新しいバージョンの Gizlet が必要です。アプリを更新してからもう一度お試しください。",
                            "這個作品需要更新版本的 Gizlet 才能安裝，請先更新應用後再試。")
            }
            return self(error.message, "Gizlet 商店：\(error.message)", "Gizletストア：\(error.message)", "Gizlet 商店：\(error.message)")
        case let error as DownloadError:
            switch error {
            case .http(let status): return self("The download failed (HTTP \(status))", "下载失败（HTTP \(status)）", "ダウンロードに失敗しました（HTTP \(status)）", "下載失敗（HTTP \(status)）")
            case .sizeMismatch: return self("The download did not match its size; try again", "下载的文件大小不对，请重试", "ダウンロードしたファイルのサイズが一致しません。もう一度お試しください", "下載的檔案大小不對，請重試")
            case .checksumMismatch: return self("The download is damaged (SHA-256 mismatch); try again", "下载的文件已损坏（SHA-256 不一致），请重试", "ダウンロードしたファイルが破損しています（SHA-256が一致しません）。もう一度お試しください", "下載的檔案已損壞（SHA-256 不一致），請重試")
            case .tooLarge: return self("The download is larger than expected", "下载的文件比预期大", "ダウンロードしたファイルが想定より大きくなっています", "下載的檔案比預期大")
            case .offline: return self("The download stopped; check the connection and try again", "下载中断，请检查网络后重试", "ダウンロードが中断されました。ネットワーク接続を確認して、もう一度お試しください", "下載中斷，請檢查網路後重試")
            case .timedOut: return self("The download timed out; check the connection and try again", "下载超时，请检查网络后重试", "ダウンロードがタイムアウトしました。ネットワーク接続を確認して、もう一度お試しください", "下載逾時，請檢查網路後重試")
            }
        case let error as UpdateError:
            switch error {
            case .feed(let detail): return self("Cannot check for updates: \(detail)", "无法检查更新：\(detail)", "更新を確認できません：\(detail)", "無法檢查更新：\(detail)")
            case .noRelease: return self("No version is published yet", "还没有发布任何版本", "公開されたバージョンはまだありません", "還沒有發佈任何版本")
            case .notNewer: return self("This version is up to date", "已是最新版本", "このバージョンは最新です", "已是最新版本")
            case .incompatible(let minimum): return self("The new version needs macOS \(minimum) or later", "新版本需要 macOS \(minimum) 或更高版本", "新しいバージョンにはmacOS \(minimum)以降が必要です", "新版本需要 macOS \(minimum) 或更高版本")
            case .notInstallable(let detail): return self(detail, "无法安装更新：\(detail)", "更新をインストールできません：\(detail)", "無法安裝更新：\(detail)")
            case .verification(let detail): return self("The update failed verification and was not installed: \(detail)", "更新未通过校验，没有安装：\(detail)", "更新の検証に失敗したため、インストールされませんでした：\(detail)", "更新未通過驗證，沒有安裝：\(detail)")
            }
        case let error as DiskRefusal:
            if !error.users.isEmpty {
                let users = error.users.joined(separator: ", ")
                return self("The card is in use by \(users); quit it or close its windows, then try again",
                            "这张卡正被 \(users) 使用；退出它或关掉它的窗口后再试",
                            "カードは \(users) が使用中です。終了するかウインドウを閉じてから、もう一度お試しください",
                            "這張卡正被 \(users) 使用；結束它或關掉它的視窗後再試")
            }
            let reason = error.reason ?? error.statusText
            return self("The card is in use (\(reason)); close any window or app using it",
                        "这张卡正在使用中（\(reason)）；请关掉正在使用它的窗口或应用",
                        "カードは使用中です（\(reason)）。使用中のウインドウやアプリを閉じてください",
                        "這張卡正在使用中（\(reason)）；請關掉正在使用它的視窗或應用")
        case let error as FlashError:
            switch error {
            case .updateIncompatible:
                return self("The card and image need matching Gizlet OS partitions and the local profiles layout. Nothing was written.",
                            "卡片与镜像须使用相同的质子 OS 分区及本地用户资料布局。没有写入任何内容。",
                            "カードとイメージのGizlet OSパーティションおよびローカルプロフィールの構成が一致している必要があります。書き込みは行われませんでした。",
                            "卡片與映像檔須使用相同的質子 OS 分割區及本機使用者資料配置。沒有寫入任何內容。")
            case .updateBootFilesInvalid(let detail):
                return self("Cannot safely preserve setup.ini or authorized_keys on GIZLETBOOT: \(detail) Nothing was written.",
                            "无法安全保留 GIZLETBOOT 上的 setup.ini 或 authorized_keys：\(detail)没有写入任何内容。",
                            "GIZLETBOOT 上の setup.ini または authorized_keys を安全に退避できませんでした：\(detail)書き込みは行われませんでした。",
                            "無法安全保留 GIZLETBOOT 上的 setup.ini 或 authorized_keys：\(detail)沒有寫入任何內容。")
            case .updateBootFilesRestoreFailed(let files, let detail):
                let names = files.joined(separator: ", ")
                return self("The system was updated, but \(names) could not be written back and verified on GIZLETBOOT (\(detail)). Copy them back to GIZLETBOOT manually. Details were saved to device/launcher.log.",
                            "系统已更新，但没能将 \(names) 写回 GIZLETBOOT 并完成校验（\(detail)）。请手动把它们拷回 GIZLETBOOT 根目录。详细日志已写入 device/launcher.log。",
                            "システムは更新されましたが、\(names) を GIZLETBOOT に書き戻して検証できませんでした（\(detail)）。手動で GIZLETBOOT のルートへ戻してください。詳細は device/launcher.log に記録されています。",
                            "系統已更新，但沒能將 \(names) 寫回 GIZLETBOOT 並完成驗證（\(detail)）。請手動把它們拷回 GIZLETBOOT 根目錄。詳細日誌已寫入 device/launcher.log。")
            case .updateModel:
                return self("Cannot verify that this image supports this card's board and display. Nothing was written. Keep this card and use a spare card for a fresh installation.",
                            "无法确认这个镜像支持这张卡的主板和屏幕，没有写入任何内容。请保留这张卡，用另一张卡全新安装。",
                            "このイメージがこのカードのボードとディスプレイに対応しているか確認できないため、書き込みは行われませんでした。このカードはそのままにし、別のカードに新規インストールしてください。",
                            "無法確認這個映像檔支援這張卡的主機板和螢幕，沒有寫入任何內容。請保留這張卡，用另一張卡全新安裝。")
            case .updateImageTooOldForFourPartition:
                return self("This image is too old for a 4-partition Gizlet OS card. Use a newer Gizlet OS image or Erase and Write. Nothing was written.",
                            "这个镜像版本过旧，不支持 4 分区质子 OS 卡。请改用新版质子 OS 镜像，或选择「清空并写入」。没有写入任何内容。",
                            "このイメージは 4 パーティションの Gizlet OS カードには古すぎます。新しい Gizlet OS イメージを使うか、「消去して書き込む」を選んでください。書き込みは行われませんでした。",
                            "這個映像檔版本過舊，不支援 4 分割區質子 OS 卡。請改用新版質子 OS 映像檔，或選擇「清空並寫入」。沒有寫入任何內容。")
            case .release(let detail): return self("Cannot use the Gizlet OS release: \(detail)", "无法使用这个质子 OS 版本：\(detail)", "このGizlet OSリリースを使用できません：\(detail)", "無法使用這個質子 OS 版本：\(detail)")
            case .cardChanged:
                return self("The card changed since it was confirmed; nothing was written. Choose the card and confirm again.",
                            "确认之后卡片发生了变化，没有写入任何内容。请重新选择并确认卡片。", "確認後にカードが変わったため、書き込みは行われませんでした。カードを選び直して確認してください。", "確認之後卡片發生了變化，沒有寫入任何內容。請重新選擇並確認卡片。")
            case .cancelled: return self("Cancelled", "已取消", "キャンセルしました", "已取消")
            case .authorization: return self("Administrator authorization was not given; nothing was written", "没有获得管理员授权，没有写入任何内容", "管理者の承認が得られなかったため、書き込みは行われませんでした", "沒有獲得管理員授權，沒有寫入任何內容")
            case .image(let detail), .disk(let detail), .write(let detail), .verify(let detail):
                return self(detail, "写卡失败：\(detail)", "カードへの書き込みに失敗しました：\(detail)", "寫卡失敗：\(detail)")
            }
        case let error as ProfileError:
            switch error {
            case .badName(let problem): return self(problem, "名称不可用：\(problem)", "この名前は使えません：\(problem)", "無法使用此名稱：\(problem)")
            case .taken(let name): return self("A profile is already called \(name)", "已有名为 \(name) 的 Profile", "「\(name)」という名前のプロフィールはすでにあります", "已有名為 \(name) 的 Profile")
            case .notFound(let key): return self("No profile \(key)", "没有 Profile \(key)", "プロフィール\(key)が見つかりません", "沒有 Profile \(key)")
            case .isCurrent: return self("The profile in use cannot be deleted; switch to another one first", "不能删除正在使用的 Profile，请先切换到其他 Profile", "使用中のプロフィールは削除できません。先に別のプロフィールに切り替えてください", "不能刪除正在使用的 Profile，請先切換到其他 Profile")
            case .io(let detail): return self(detail, "文件操作失败：\(detail)", "ファイル操作に失敗しました：\(detail)", "檔案操作失敗：\(detail)")
            }
        case let error as CardToolError:
            switch error.code {
            case "no_space":
                if let needed = error.needed, let free = error.free {
                    return self("Not enough space on the card: \(bytes(needed)) needed, \(bytes(free)) free. Nothing was changed.",
                                "卡上的空间不够：需要 \(bytes(needed))，剩余 \(bytes(free))。没有做任何更改。",
                                "カードの空き容量が足りません：必要 \(bytes(needed))、空き \(bytes(free))。何も変更していません。",
                                "卡上的空間不夠：需要 \(bytes(needed))，剩餘 \(bytes(free))。沒有做任何更改。")
                }
                return self("Not enough space on the card. Nothing was changed.", "卡上的空间不够，没有做任何更改。", "カードの空き容量が足りません。何も変更していません。", "卡上的空間不夠，沒有做任何更改。")
            case "interrupted":
                return self("A write from a computer to this card was cut short. Put the card in the handheld and start it once.", "上次从电脑写入这张卡时被打断了。把卡插回掌机开机一次。", "前回コンピュータからの書き込みが中断されました。カードを携帯機に挿して一度起動してください。", "上次從電腦寫入這張卡時被打斷了。把卡插回掌機開機一次。")
            case "fs_errors":
                return self("The data partition has errors; the desktop does not change it.", "数据分区有错误，桌面版不修改它。", "データパーティションにエラーがあるため、デスクトップ版では変更しません。", "資料分割區有錯誤，桌面版不修改它。")
            case "exists":
                return self("That name is already taken on the card: \(error.message)", "卡上已经有这个名字：\(error.message)", "カードにその名前がすでにあります：\(error.message)", "卡上已經有這個名字：\(error.message)")
            case "not_found":
                return self("Not found on the card: \(error.message)", "卡上没有找到：\(error.message)", "カードに見つかりません：\(error.message)", "卡上沒有找到：\(error.message)")
            case "checksum":
                return self("A file changed or was damaged while it was copied; nothing was changed. Try again. (\(error.message))", "文件在拷贝时变了或损坏了，没有做任何更改，请重试。（\(error.message)）", "コピー中にファイルが変わったか破損したため、何も変更していません。もう一度お試しください。（\(error.message)）", "檔案在拷貝時變了或損壞了，沒有做任何更改，請重試。（\(error.message)）")
            case "verify":
                if let offset = error.offset {
                    return self("The card did not keep what was written at \(bytes(offset)); it may be failing or have fake capacity. Try another card.",
                                "卡片在 \(bytes(offset)) 处写入后读回不一致，可能是扩容卡或已损坏。请换一张卡。",
                                "カードの \(bytes(offset)) 付近で書き込んだ内容が正しく読み戻せませんでした。容量偽装カードか故障の可能性があります。別のカードをお試しください。",
                                "卡片在 \(bytes(offset)) 處寫入後讀回不一致，可能是擴容卡或已損壞。請換一張卡。")
                }
                return self("The card did not keep what was written; it may be failing or have fake capacity. Try another card.",
                            "卡片写入后读回不一致，可能是扩容卡或已损坏。请换一张卡。",
                            "書き込んだ内容が正しく読み戻せませんでした。容量偽装カードか故障の可能性があります。別のカードをお試しください。",
                            "卡片寫入後讀回不一致，可能是擴容卡或已損壞。請換一張卡。")
            case "unsupported":
                return self("This card's data partition uses features gizlet-card does not support: \(error.message)", "这张卡的数据分区用了 gizlet-card 不支持的功能：\(error.message)", "このカードのデータパーティションは gizlet-card が対応していない機能を使っています：\(error.message)", "這張卡的資料分割區用了 gizlet-card 不支援的功能：\(error.message)")
            case "target":
                return self("The package is built for another kind of device: \(error.message)", "这个包是为另一种设备构建的：\(error.message)", "このパッケージは別の種類の機器向けです：\(error.message)", "這個套件是為另一種裝置建置的：\(error.message)")
            case "tier":
                return self("The package needs a full-tier device; this handheld is lite.", "这个包需要 full 档的设备，这台掌机是 lite 档。", "このパッケージには full ティアの機器が必要です。この携帯機は lite です。", "這個套件需要 full 檔的裝置，這台掌機是 lite 檔。")
            case "origin":
                return self("An app with this ID is on the card from somewhere else (another Store repository, or a file). Uninstall it first, then install this one.",
                            "卡上已有同一 ID 的应用，来自别的地方（另一个商店仓库，或文件安装）。请先卸载它，再安装这个。",
                            "同じ ID のアプリが別の入手元（ストアの別のリポジトリ、またはファイル）からカードに入っています。先にそれをアンインストールしてから、こちらをインストールしてください。",
                            "卡上已有同一 ID 的應用，來自別的地方（另一個商店儲存庫，或檔案安裝）。請先解除安裝它，再安裝這個。")
            case "invalid":
                return self("The handheld would not install this package: \(error.message)", "掌机不会安装这个包：\(error.message)", "携帯機はこのパッケージをインストールしません：\(error.message)", "掌機不會安裝這個套件：\(error.message)")
            case "reuse_invalid":
                return self("The installed asset pack on the card could not be reused; re-download and try again. (\(error.message))",
                            "卡上已安装的资源包未能通过复用校验，请重新下载后重试。（\(error.message)）",
                            "カード上のインストール済みアセットパックを再利用できませんでした。再ダウンロードしてお試しください。（\(error.message)）",
                            "卡上已安裝的資源包未能通過重複使用驗證，請重新下載後重試。（\(error.message)）")
            case "asset_required":
                return self("This asset pack is required by the app and cannot be removed.",
                            "这个资源包是应用运行所必需的，不能移除。",
                            "このアセットパックはアプリに必須のため削除できません。",
                            "這個資源包是應用運行所必需的，不能移除。")
            case "card_tool_upgrade_required":
                return self("This operation requires gizlet-card 0.6.0 or later. Update Gizlet and try again.",
                            "这项操作需要 gizlet-card 0.6.0 或更高版本，请先更新 Gizlet 后重试。",
                            "この操作には gizlet-card 0.6.0 以降が必要です。Gizlet を更新してからお試しください。",
                            "這項操作需要 gizlet-card 0.6.0 或更高版本，請先更新 Gizlet 後重試。")
            case "missing":
                return self("This build has no gizlet-card, so it cannot open cards.", "这个版本没有带 gizlet-card，不能打开卡。", "このビルドには gizlet-card がないため、カードを開けません。", "這個版本沒有帶 gizlet-card，不能打開卡。")
            case "exited":
                return self("gizlet-card stopped; the card was closed. \(error.message)", "gizlet-card 停止了，卡已关闭。\(error.message)", "gizlet-card が停止したため、カードを閉じました。\(error.message)", "gizlet-card 停止了，卡已關閉。\(error.message)")
            default:
                return self(error.message, "读写卡失败：\(error.message)", "カードの読み書きに失敗しました：\(error.message)", "讀寫卡失敗：\(error.message)")
            }
        case let error as HandheldPackageProblem:
            switch error {
            case .invalid(let detail): return self("Not a valid package: \(detail)", "不是有效的软件包：\(detail)", "無効なパッケージです：\(detail)", "不是有效的軟體套件：\(detail)")
            case .target(let target): return self("Built for \(target), which this handheld does not run", "这个包是为 \(target) 构建的，这台掌机运行不了", "\(target) 向けのパッケージのため、この携帯機では動きません", "這個套件是為 \(target) 建置的，這台掌機運行不了")
            case .tier: return self("Needs a full-tier device", "需要 full 档的设备", "full ティアの機器が必要です", "需要 full 檔的裝置")
            case .id(let expected, let found): return self("The package is \(found), not \(expected)", "包里是 \(found)，不是 \(expected)", "パッケージは \(expected) ではなく \(found) です", "套件裡是 \(found)，不是 \(expected)")
            }
        case let error as HandheldCacheError:
            switch error {
            case .noHandheldPackage: return self("There is no handheld version", "没有掌机版", "携帯機版はありません", "沒有掌機版")
            case .badOffer(let detail): return self("The Gizlet Store offered a handheld package this version cannot use: \(detail)", "Gizlet 商店给的掌机包这个版本用不了：\(detail)", "Gizletストアが提供した携帯機パッケージはこのバージョンでは使えません：\(detail)", "Gizlet 商店給的掌機套件這個版本用不了：\(detail)")
            }
        case let error as CardPageError:
            switch error {
            case .dataErrors:
                return self("The data partition has errors; the desktop does not change it. Put the card in the handheld and start it once to have it checked.",
                            "数据分区有错误，桌面版不修改它。把卡插回掌机开机一次，让掌机检查修复。",
                            "データパーティションにエラーがあるため、デスクトップ版では変更しません。カードを携帯機に挿して一度起動し、確認・修復してください。",
                            "資料分割區有錯誤，桌面版不修改它。把卡插回掌機開機一次，讓掌機檢查修復。")
            case .checkFailed(let problems):
                return self("The data partition check failed after writing; the details are in the log. \(problems.prefix(3).joined(separator: "; "))",
                            "写入后检查数据分区没有通过，详情记在日志里。\(problems.prefix(3).joined(separator: "；"))",
                            "書き込み後のデータパーティションの確認に失敗しました。詳細はログにあります。\(problems.prefix(3).joined(separator: "; "))",
                            "寫入後檢查資料分割區沒有通過，詳情記在日誌裡。\(problems.prefix(3).joined(separator: "；"))")
            case .notEnoughSpace(let missing):
                return self("The chosen apps do not fit on this card once installed: \(bytes(missing)) short. Nothing was written; choose fewer apps or a larger card.",
                            "选中的应用装好后这张卡放不下，还差 \(bytes(missing))。没有写入任何内容；请少选几个应用，或者换一张更大的卡。",
                            "選んだアプリはインストール後にこのカードに収まりません。\(bytes(missing)) 足りません。何も書き込んでいません。アプリを減らすか、大きいカードを使ってください。",
                            "選中的應用裝好後這張卡放不下，還差 \(bytes(missing))。沒有寫入任何內容；請少選幾個應用，或者換一張更大的卡。")
            case .imageWithoutInbox:
                return self("This image's system does not take apps from a computer; Gizlet OS 0.5.0 or later does.", "这个镜像的系统还不能从电脑放入应用，质子 OS 0.5.0 及以后的版本可以。", "このイメージのシステムはコンピュータからアプリを受け取れません。Gizlet OS 0.5.0 以降で可能です。", "這個映像檔的系統還不能從電腦放入應用，質子 OS 0.5.0 及以後的版本可以。")
            case .inboxUpgradeRequired:
                return self("This card's Gizlet OS does not support split-asset packages in the inbox yet. Update Gizlet OS first, then try again.",
                            "这张卡上的质子 OS 还不支持通过收件箱安装资源分离软件包。请先更新质子 OS，再重试。",
                            "このカードの Gizlet OS は受信箱からの分割アセットパッケージにまだ対応していません。先に Gizlet OS を更新してからお試しください。",
                            "這張卡上的質子 OS 還不支援透過收件匣安裝資源分離軟體套件。請先更新質子 OS，再重試。")
            case .inboxUpgradeRequiredV3:
                return self("This card's Gizlet OS does not support individual expansion pack changes in the inbox yet. Update Gizlet OS first, then try again.",
                            "这张卡上的质子 OS 还不支持通过收件箱单独增删扩展包。请先更新质子 OS，再重试。",
                            "このカードの Gizlet OS は受信箱からの個別 DLC 追加・削除にまだ対応していません。先に Gizlet OS を更新してからお試しください。",
                            "這張卡上的質子 OS 還不支援透過收件匣單獨增刪擴充包。請先更新質子 OS，再重試。")
            }
        case let error as LocalAssetError:
            switch error {
            case .forbiddenPath(let detail):
                return self("This folder cannot be scanned or bound: \(detail)",
                            "不能扫描或绑定该目录：\(detail)",
                            "このフォルダはスキャンまたは指定できません：\(detail)",
                            "不能掃描或綁定該目錄：\(detail)")
            case .symlinkRejected(let path):
                return self("Symbolic links cannot be bound directly: \(path)",
                            "不能直接绑定符号链接：\(path)",
                            "シンボリックリンクは直接指定できません：\(path)",
                            "不能直接綁定符號連結：\(path)")
            case .wrongKind(let expected, let path):
                return expected == .dir
                    ? self("\(path) is not a folder", "\(path) 不是文件夹", "\(path) はフォルダではありません", "\(path) 不是資料夾")
                    : self("\(path) is not a regular file", "\(path) 不是普通文件", "\(path) は通常ファイルではありません", "\(path) 不是一般檔案")
            case .invalidArchive(let detail):
                return self("Cannot import archive: \(detail)", "无法导入压缩包：\(detail)", "アーカイブをインポートできません：\(detail)", "無法匯入壓縮包：\(detail)")
            case .missingRequired(_, _, let title):
                return self("Missing required local asset “\(title)”. Open Assets & Expansions to pick its folder/file or scan your disk.",
                            "缺少必需的本地资源「\(title)」。请打开「资源与扩展包」手动指定目录/文件，或先在设置里扫描磁盘。",
                            "必須のローカルアセット「\(title)」が見つかりません。「アセットと拡張パック」で指定するか、設定でディスクをスキャンしてください。",
                            "缺少必需的本地資源「\(title)」。請打開「資源與擴充包」手動指定目錄/檔案，或先在設定裡掃描磁碟。")
            case .offlineRequired(_, _, let title, let path):
                return self("Required local asset “\(title)” is offline (\(path)). Connect the drive or TF card reader and try again.",
                            "必需的本地资源「\(title)」当前离线（\(path)）。请接入对应的硬盘或读卡器后重试。",
                            "必須のローカルアセット「\(title)」がオフラインです（\(path)）。ドライブや TF カードリーダーを接続してからお試しください。",
                            "必需的本地資源「\(title)」目前離線（\(path)）。請接入對應的硬碟或讀卡機後重試。")
            case .mountFailed(let detail):
                return self("Cannot mount local asset: \(detail)", "挂载本地资源失败：\(detail)", "ローカルアセットをマウントできません：\(detail)", "掛載本地資源失敗：\(detail)")
            }
        case CardPlanError.sourceChanged(let name):
            return self("\(name) is no longer on this Mac as it was checked, so nothing was written. Undo the change and add it again.",
                        "这台 Mac 上的 \(name) 已经不是检查时的样子了，没有写入任何内容。请撤销这项更改后重新添加。",
                        "この Mac の \(name) が確認時と変わっているため、何も書き込んでいません。変更を取り消して、もう一度追加してください。",
                        "這台 Mac 上的 \(name) 已經不是檢查時的樣子了，沒有寫入任何內容。請復原這項更改後重新添加。")
        case let error as CardPlanError:
            return self(error.localizedDescription, "更改清单有问题：\(error.localizedDescription)", "変更リストに問題があります：\(error.localizedDescription)", "更改清單有問題：\(error.localizedDescription)")
        case let error as SignatureError:
            return self(error.localizedDescription, "签名校验失败：\(error.localizedDescription)", "署名の検証に失敗しました：\(error.localizedDescription)", "簽章驗證失敗：\(error.localizedDescription)")
        case let error as BootLogsError:
            switch error {
            case .readOnlyVolume(let name):
                return self("“\(name)” is read-only; diagnostic options can only be written to GIZLETBOOT.",
                            "卷「\(name)」为只读；诊断选项只能写入 GIZLETBOOT。",
                            "ボリューム「\(name)」は読み取り専用です。診断オプションは GIZLETBOOT にのみ書き込めます。",
                            "卷「\(name)」為唯讀；診斷選項只能寫入 GIZLETBOOT。")
            case .cardChanged(let name):
                return self("The card behind “\(name)” changed or was unmounted; nothing was written.",
                            "卷「\(name)」对应的卡片已变更或已卸载，没有写入任何内容。",
                            "ボリューム「\(name)」のカードが変更またはアンマウントされたため、何も書き込みませんでした。",
                            "卷「\(name)」對應的卡片已變更或已卸載，沒有寫入任何內容。")
            case .unsafePath(let name):
                return self("Refused to access an unsafe path or symbolic link (\(name)).",
                            "已拒绝访问不安全的路径或符号链接（\(name)）。",
                            "安全でないパスまたはシンボリックリンク（\(name)）へのアクセスを拒否しました。",
                            "已拒絕存取不安全的路徑或符號連結（\(name)）。")
            case .fileTooLarge(let name, let limit):
                return self("“\(name)” exceeds the \(bytes(UInt64(limit))) limit.",
                            "「\(name)」超过了 \(bytes(UInt64(limit))) 大小上限。",
                            "「\(name)」は上限の \(bytes(UInt64(limit))) を超えています。",
                            "「\(name)」超過了 \(bytes(UInt64(limit))) 大小上限。")
            case .io(let detail):
                return self(detail, "读取或写入日志失败：\(detail)", "ログの読み書きに失敗しました：\(detail)", "讀取或寫入日誌失敗：\(detail)")
            }
        case let error as URLError:
            switch error.code {
            case .timedOut:
                return self("The download timed out; check the connection and try again",
                            "下载超时，请检查网络后重试",
                            "ダウンロードがタイムアウトしました。ネットワーク接続を確認して、もう一度お試しください",
                            "下載逾時，請檢查網路後重試")
            case .notConnectedToInternet, .dataNotAllowed:
                return self("Not connected to the internet; check the connection and try again",
                            "未连接到网络，请检查网络后重试",
                            "インターネットに接続されていません。ネットワーク接続を確認して、もう一度お試しください",
                            "未連線到網路，請檢查網路後重試")
            case .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return self("The network did not answer; check the connection and try again",
                            "网络没有响应，请检查网络后重试",
                            "ネットワークから応答がありません。ネットワーク接続を確認して、もう一度お試しください",
                            "網路沒有回應，請檢查網路後重試")
            default:
                return error.localizedDescription
            }
        default:
            return error.localizedDescription
        }
    }
}
