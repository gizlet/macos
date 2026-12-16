import AppKit
import Foundation
import GizletCore
import Observation

/// Manages local asset indexing, slot bindings, manual disk/Steam/TF-card scanning,
/// and per-app DLC installation/removal on this Mac.
///
/// STRICT INVARIANT: Never performs automatic disk traversal on init, launch, drive plug-in,
/// or app install. Disk scanning runs ONLY when the user explicitly triggers `scanNow()`.
@MainActor @Observable
public final class AssetsModel {
    public struct SlotState: Equatable, Identifiable, Sendable {
        public var id: String { slot.name }
        public var slot: ManifestAsset
        public var status: AssetSlotStatus
        public var isBusy: Bool
        public var progress: Double?
    }

    unowned let app: AppModel
    public let store: LocalAssetStore

    public private(set) var index: AssetIndex
    public private(set) var bindings: AssetBindings
    public private(set) var customRoots: [URL]
    public private(set) var steamRoots: [URL] = []
    public private(set) var detectedCardVolumes: [URL] = []
    public private(set) var isScanning = false
    public private(set) var lastScanReport: AssetScanReport?
    public private(set) var scanError: String?
    public private(set) var busySlots: Set<String> = []
    public private(set) var slotProgress: [String: Double] = [:]
    /// Bumped whenever hosted assets or bindings change so SwiftUI views refresh cleanly.
    public private(set) var revision = 0
    /// Optional test hook invoked while `importArchive` holds the app reservation (for concurrency tests).
    @ObservationIgnored var onImportArchiveReserved: (@Sendable () async -> Void)?

    init(app: AppModel) {
        self.app = app
        self.store = LocalAssetStore(root: app.root)
        self.index = store.loadIndex()
        self.bindings = store.loadBindings()
        self.customRoots = store.customScanRoots()
    }

    /// Refreshes lightweight read-only metadata (cached index, bindings, custom roots, Steam VDF paths,
    /// and known `/Volumes/EASYROMS` / `/Volumes/EEROMS` mount points). Performs ZERO directory traversal!
    public func reload() {
        index = store.loadIndex()
        bindings = store.loadBindings()
        customRoots = store.customScanRoots()
        steamRoots = SteamLibraryReader.libraryCommonDirectories()
        detectedCardVolumes = AssetScanner.detectedCardReaderVolumes()
        revision += 1
    }

    public func slotKey(appID: String, slot: String) -> String {
        "\(appID):\(slot)"
    }

    /// Returns live status for every asset slot declared by `installedApp`.
    public func slotStates(for installedApp: InstalledApp) -> [SlotState] {
        _ = revision
        let hostedInstalled = Set(app.library.installedHostedAssets(of: installedApp.id))
        return installedApp.manifest.splitAssets.map { slot in
            let key = slotKey(appID: installedApp.id, slot: slot.name)
            return SlotState(
                slot: slot,
                status: store.status(for: installedApp.id, slot: slot, installedHostedAssets: hostedInstalled),
                isBusy: busySlots.contains(key),
                progress: slotProgress[key]
            )
        }
    }

    /// Whether `installedApp` has any required slot that is currently missing or offline.
    public func hasMissingRequiredAsset(for installedApp: InstalledApp) -> Bool {
        guard !installedApp.manifest.splitAssets.isEmpty else { return false }
        return slotStates(for: installedApp).contains { $0.slot.required && !$0.status.isReady }
    }

    /// Total cached matches across all volumes in `asset-index.json`.
    public var totalIndexedMatches: Int {
        index.volumes.values.reduce(0) { total, volume in
            total + volume.matches.values.reduce(0) { appTotal, slots in
                appTotal + slots.values.reduce(0) { $0 + $1.count }
            }
        }
    }

    /// Adds a user-selected directory to the custom scan roots list (does NOT trigger an automatic scan).
    public func addCustomRoot(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            customRoots = try store.addCustomScanRoot(url)
            scanError = nil
            revision += 1
        } catch {
            app.report(error, app.l("Cannot add folder", "无法添加目录", "フォルダを追加できません", "無法新增資料夾"))
        }
    }

    public func removeCustomRoot(_ url: URL) {
        do {
            customRoots = try store.removeCustomScanRoot(url)
            revision += 1
        } catch {
            app.report(error, app.l("Cannot remove folder", "无法移除目录", "フォルダを削除できません", "無法移除資料夾"))
        }
    }

    /// Manual-only scan action: refreshes `asset-rules.json` (falling back to cached/bundled offline rules),
    /// scans Steam libraries + custom roots + mounted TF card reader volumes, updates `asset-index.json`,
    /// and refreshes `auto` bindings without EVER touching `manual` or `unpacked` bindings.
    public func scanNow() async {
        guard !isScanning else { return }
        isScanning = true
        scanError = nil
        defer { isScanning = false }

        await app.ensureSiteReady()
        let client = StoreClient(site: app.site, platform: app.platform)
        let remoteRules: StoreAssetRules
        do {
            remoteRules = try await store.rulesCache.refresh(using: client)
        } catch {
            app.log.record("Assets: using cached/bundled asset rules (online refresh failed)", error: error)
            remoteRules = store.rulesCache.loadCached()
        }

        let installedApps = app.apps
        let entries = store.rulesCache.mergedRuleEntries(installedApps: installedApps, remoteRules: remoteRules)
        let custom = store.customScanRoots()
        let storeRef = store

        do {
            let report = try await Task.detached(priority: .userInitiated) { () throws -> AssetScanReport in
                let steamApps = SteamLibraryReader.installedApps()
                let steamLibraries = SteamLibraryReader.libraryCommonDirectories()
                let cardVolumes = AssetScanner.detectedCardReaderVolumes()
                var roots: [URL] = []
                var seen = Set<String>()
                for url in steamLibraries + custom + cardVolumes {
                    let key = url.standardizedFileURL.path.lowercased()
                    if seen.insert(key).inserted {
                        roots.append(url)
                    }
                }
                return try storeRef.scanManually(
                    roots: roots,
                    entries: entries,
                    installedApps: installedApps,
                    steamApps: steamApps
                )
            }.value
            lastScanReport = report
            reload()
            let ms = Int((report.durationSeconds * 1000).rounded())
            app.log.record("Assets: manual scan finished: \(report.scannedVolumes) volumes, \(report.directoriesVisited) dirs, \(report.filesInspected) files, \(report.matchedSlots) matched slots in \(ms) ms.")
        } catch {
            scanError = app.l.describe(error)
            app.log.record("Assets: manual scan failed", error: error)
        }
    }

    /// Downloads and installs a single optional/hosted `.gzla` DLC pack for an installed app.
    public func downloadDLC(app installedApp: InstalledApp, slot: ManifestAsset) async {
        let key = slotKey(appID: installedApp.id, slot: slot.name)
        guard !busySlots.contains(key) else { return }
        busySlots.insert(key)
        slotProgress[key] = 0
        defer {
            busySlots.remove(key)
            slotProgress.removeValue(forKey: key)
            revision += 1
        }
        do {
            try await app.downloadDLC(appID: installedApp.id, slotName: slot.name) { done, total in
                guard let total, total > 0 else { return }
                let fraction = min(1, Double(done) / Double(total))
                Task { @MainActor [weak self] in
                    guard self?.busySlots.contains(key) == true else { return }
                    self?.slotProgress[key] = fraction
                }
            }
            reload()
        } catch is CancellationError {
        } catch {
            let slotTitle = slot.displayTitle(for: app.l.tag)
            app.report(error, app.l("Cannot download \(slotTitle)", "无法下载 \(slotTitle)", "\(slotTitle) をダウンロードできません", "無法下載 \(slotTitle)"))
        }
    }

    /// Removes an optional hosted DLC pack from an installed app using `.gizlet/assets/<slot>.CHECKSUMS`.
    public func uninstallDLC(app installedApp: InstalledApp, slot: ManifestAsset) {
        let key = slotKey(appID: installedApp.id, slot: slot.name)
        guard !busySlots.contains(key) else { return }
        busySlots.insert(key)
        defer {
            busySlots.remove(key)
            revision += 1
        }
        do {
            try app.removeDLC(appID: installedApp.id, slotName: slot.name)
            reload()
        } catch {
            let slotTitle = slot.displayTitle(for: app.l.tag)
            app.report(error, app.l("Cannot remove \(slotTitle)", "无法卸载 \(slotTitle)", "\(slotTitle) を削除できません", "無法解除安裝 \(slotTitle)"))
        }
    }

    /// Explicitly binds a local folder or file (including `.zip` ROM) to `(installedApp, slot)` (`mode = .manual`).
    /// Reserves the app so a running app's mount is never disrupted and concurrent launches wait until finished.
    public func bindManual(app installedApp: InstalledApp, slot: ManifestAsset, url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            try app.replacing(installedApp.id) {
                _ = try store.setManualBinding(appID: installedApp.id, slot: slot, url: url, packageDir: installedApp.directory)
            }
            reload()
        } catch {
            let slotTitle = slot.displayTitle(for: app.l.tag)
            app.report(error, app.l("Cannot bind \(slotTitle)", "无法绑定 \(slotTitle)", "\(slotTitle) を指定できません", "無法綁定 \(slotTitle)"))
        }
    }

    /// Imports a local `.zip` or `.gzla` archive into `device/user-assets/<appID>/<slot>/` (`mode = .unpacked`).
    /// Reserves the app across extraction and mount invalidation: refuses if the app is currently running
    /// and prevents concurrent launches until import completes.
    public func importArchive(app installedApp: InstalledApp, slot: ManifestAsset, url: URL) async {
        let key = slotKey(appID: installedApp.id, slot: slot.name)
        guard !busySlots.contains(key) else { return }
        busySlots.insert(key)
        defer {
            busySlots.remove(key)
            revision += 1
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let storeRef = store
        let appID = installedApp.id
        let pkgDir = installedApp.directory
        let reservedHook = onImportArchiveReserved
        do {
            try await app.replacing(appID) {
                if let reservedHook { await reservedHook() }
                _ = try await Task.detached(priority: .userInitiated) {
                    try storeRef.importArchive(appID: appID, slot: slot, archiveURL: url, packageDir: pkgDir)
                }.value
            }
            reload()
        } catch {
            let slotTitle = slot.displayTitle(for: app.l.tag)
            app.report(error, app.l("Cannot import \(slotTitle)", "无法导入 \(slotTitle)", "\(slotTitle) をインポートできません", "無法匯入 \(slotTitle)"))
        }
    }

    /// Unbinds a local slot and removes ONLY the managed symlink/clone in `<pkg_dir>`
    /// (and `user-assets/` if `unpacked`), NEVER touching user disk files.
    public func unbind(app installedApp: InstalledApp, slot: ManifestAsset) {
        do {
            try app.replacing(installedApp.id) {
                try store.unbind(appID: installedApp.id, slot: slot.name, packageDir: installedApp.directory)
            }
            reload()
        } catch {
            let slotTitle = slot.displayTitle(for: app.l.tag)
            app.report(error, app.l("Cannot unbind \(slotTitle)", "无法解绑 \(slotTitle)", "\(slotTitle) の紐付けを解除できません", "無法解除綁定 \(slotTitle)"))
        }
    }
}
