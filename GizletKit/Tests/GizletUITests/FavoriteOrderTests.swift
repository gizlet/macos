import Foundation
@testable import GizletCore
@testable import GizletUI
import Testing

@MainActor struct FavoriteOrderTests {
    let a = "dev.example.a", b = "dev.example.b", c = "dev.example.c"
    let hidden = "dev.example.hidden", added = "dev.example.new"

    private func install(_ ids: [String], in root: DataRoot) throws {
        for id in ids {
            let manifest = #"{"id":"\#(id)","name":"\#(id)","version":"1.0.0","target":"aarch64-apple-darwin","tier":"lite","entry":"bin/test"}"#
            try writeAtomically(Data(manifest.utf8), to: root.apps.appendingPathComponent("\(id)/manifest.json"))
        }
    }

    @Test func dragAndButtonsMoveWithoutWrapping() {
        var draft = FavoriteOrder(profileID: "one", ids: [])
        draft.move(a, to: 0)
        #expect(draft.ids.isEmpty)
        draft = FavoriteOrder(profileID: "one", ids: [a])
        draft.move(a, to: -1)
        draft.move(a, to: 1)
        #expect(!draft.changed)
        let ids = (0..<500).map { "dev.example.item\($0)" }
        draft = FavoriteOrder(profileID: "one", ids: ids)
        draft.move(from: IndexSet(integer: 499), to: 0)
        #expect(draft.ids == [ids[499]] + ids.dropLast())
        draft.move(from: IndexSet(integer: 0), to: 500)
        #expect(!draft.changed)
        draft.move(ids[2], to: 1)
        #expect(draft.ids.prefix(3) == [ids[0], ids[2], ids[1]])
        draft.move(ids[2], to: 2)
        #expect(!draft.changed)
    }

    @Test func draftAndSavePreserveUninstalledStarsIconsAndCachedPackages() throws {
        let root = try scratchRoot()
        try install([a, c], in: root)
        let records = FavoriteGizlets(root: root)
        let record = FavoriteGizlet(repo: "github.com/dev/b", name: "B", handheld: true)
        try records.save(record, for: b)
        try records.saveIcon(Data([1, 2]), for: b)
        let cache = HandheldCache(root: root)
        let file = cache.folder(b).appendingPathComponent("b.gzl")
        let data = Data([3, 4, 5])
        let package = CachedHandheldPackage(id: b, version: "1.0.0", kind: "app", size: UInt64(data.count),
                                            sha256: sha256(of: data), repo: record.repo, repositoryID: 7, channel: .stable)
        try writeAtomically(data, to: file)
        try writeAtomically(JSONEncoder().encode(package), to: file.appendingPathExtension("json"))
        let model = englishModel(root)
        model.update { $0.favorites = [a, hidden, b, c] }
        model.showFavoritesOnly = true
        var draft = model.favoriteOrder
        #expect(draft.ids == [a, b, c])
        draft.move(c, to: 0)
        #expect(draft.ids == [c, a, b])
        // Closing the sheet here discards the draft. Opening again starts from the saved order.
        #expect(model.favoriteOrder.ids == [a, b, c])
        #expect(model.visibleApps.map(\.id) == [a, c])
        #expect(try model.profileStore.readSettings().favorites == [a, hidden, b, c])
        try model.saveFavoriteOrder(draft)
        #expect(model.settings.favorites == [c, hidden, a, b])
        #expect(model.visibleApps.map(\.id) == [c, a])
        #expect(model.handheldModel.downloading.isEmpty)
        #expect(model.storeDownloads.isEmpty)
        #expect(try Data(contentsOf: file) == data)
        #expect(try Data(contentsOf: records.icon(b)) == Data([1, 2]))
        try model.profileStore.markPlayed(a)
        let restarted = AppModel(root: root)
        #expect(restarted.visibleApps.map(\.id) == [c, a])
        #expect(restarted.favoriteOrder.ids == [c, a, b])
        #expect(restarted.handheldModel.records[b] == record)
        #expect(restarted.handheldModel.packages[b]?.sha256 == package.sha256)
        restarted.toggleFavorite(c)
        restarted.toggleFavorite(c)
        #expect(restarted.settings.favorites == [hidden, a, b, c])
    }

    @Test func saveReconcilesMembershipAndVisibilityAgainstLatestSettings() throws {
        let root = try scratchRoot()
        try install([a, b, c, added], in: root)
        let model = englishModel(root)
        model.update { $0.favorites = [a, hidden, b, c] }
        var draft = model.favoriteOrder
        draft.move(c, to: 0)
        // A hidden item became available and another was unstarred, outside this draft.
        try install([hidden], in: root)
        model.refreshApps()
        try model.profileStore.save(ProfileSettings(language: .japanese, favorites: [a, hidden, added, c]))
        try model.saveFavoriteOrder(draft)
        #expect(model.settings == ProfileSettings(language: .japanese, favorites: [c, hidden, added, a]))
        #expect(try model.profileStore.readSettings() == model.settings)

        // A now-hidden favorite keeps its slot too.
        draft = model.favoriteOrder
        draft.move(a, to: 0)
        try FileManager.default.removeItem(at: root.apps.appendingPathComponent(hidden))
        model.refreshApps()
        try model.saveFavoriteOrder(draft)
        #expect(model.settings.favorites == [a, hidden, c, added])
    }

    @Test func profileSwitchRejectsStaleDraft() throws {
        let root = try scratchRoot()
        try install([a, b], in: root)
        let model = englishModel(root)
        model.update { $0.favorites = [a, b] }
        let first = model.profileStore
        var draft = model.favoriteOrder
        draft.move(b, to: 0)
        let other = try model.profiles.create(name: "Second")
        model.switchProfile(other.id)
        model.update { $0.favorites = [a, b] }
        #expect(throws: CancellationError.self) { try model.saveFavoriteOrder(draft) }
        #expect(try first.readSettings().favorites == [a, b])
        #expect(try model.profileStore.readSettings().favorites == [a, b])
        #expect(model.settings.favorites == [a, b])
    }

    @Test func failedSaveKeepsTheDraftForRetry() throws {
        let root = try scratchRoot()
        try install([a, b], in: root)
        let model = englishModel(root)
        model.update { $0.favorites = [a, b] }
        var draft = model.favoriteOrder
        draft.move(b, to: 0)
        let file = model.profileStore.settingsFile
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        #expect(throws: CocoaError.self) { try model.saveFavoriteOrder(draft) }
        #expect(try model.profileStore.readSettings().favorites == [a, b])
        #expect(model.settings.favorites == [a, b])
        #expect(draft.ids == [b, a])
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        try model.saveFavoriteOrder(draft)
        #expect(try model.profileStore.readSettings().favorites == [b, a])
    }
}
