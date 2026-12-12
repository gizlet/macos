import Foundation
@testable import GizletCore
import Testing

@Test func choosesTheFirstSupportedSystemLanguage() {
    #expect(ProfileSettings.Language.preferred(in: ["fr-FR", "ja-JP", "en-US"]) == .japanese)
    #expect(ProfileSettings.Language.preferred(in: ["zh-Hant-CN"]) == .traditionalChinese)
    #expect(ProfileSettings.Language.preferred(in: ["zh_HK"]) == .traditionalChinese)
    #expect(ProfileSettings.Language.preferred(in: ["zh-Hans-TW"]) == .chinese)
    #expect(ProfileSettings.Language.preferred(in: ["zh-SG"]) == .chinese)
    #expect(ProfileSettings.Language.preferred(in: ["fr", "ko"]) == .english)
}

@Test func prefersTheSelectedChineseScriptForLocalizedContent() {
    let values = ["zh-CN": "简体", "zh-Hant": "繁體", "ja": "日本語"]
    #expect(localized(values, "zh-TW") == "繁體")
    #expect(localized(values, "zh-HK") == "繁體")
    #expect(localized(values, "zh-SG") == "简体")
    #expect(localized(values, "ja-JP") == "日本語")
}

@Suite struct ProfileTests {
    @Test func createsTheFirstProfileAndSwitches() throws {
        let profiles = Profiles(root: DataRoot(url: try temporaryDirectory()))
        let first = try profiles.current()
        #expect(first.label == "Default")
        #expect(Profiles.isValidID(first.id))
        let second = try profiles.create(name: "Ana")
        #expect(try profiles.current() == first)
        try profiles.switchTo(second.id)
        #expect(try profiles.current() == second)
        #expect(profiles.list().map(\.id) == [first.id, second.id] || profiles.list().map(\.id).sorted() == [first.id, second.id].sorted())
    }

    @Test func checksNames() throws {
        let profiles = Profiles(root: DataRoot(url: try temporaryDirectory()))
        _ = try profiles.current()
        for bad in ["", " ana", "ana ", String(repeating: "a", count: 25), "a\nb", "default"] {
            #expect(throws: ProfileError.self, "\(bad)") { try profiles.create(name: bad) }
        }
        let ana = try profiles.create(name: "Ana")
        #expect(throws: ProfileError.taken("ANA")) { try profiles.create(name: "ANA") }
        #expect(try profiles.rename(ana.id, to: "Ana B").name == "Ana B")
    }

    @Test func deletesOnlyAnotherProfile() throws {
        let profiles = Profiles(root: DataRoot(url: try temporaryDirectory()))
        let current = try profiles.current()
        let other = try profiles.create(name: "Other")
        #expect(throws: ProfileError.isCurrent) { try profiles.delete(current.id) }
        try FileManager.default.createDirectory(at: profiles.directory(other.id).appendingPathComponent("apps/x.y"), withIntermediateDirectories: true)
        try profiles.delete(other.id)
        #expect(!FileManager.default.fileExists(atPath: profiles.directory(other.id).path))
        #expect(profiles.list() == [current])
        #expect(throws: ProfileError.notFound("../x")) { try profiles.delete("../x") }
    }

    @Test func rejectsUnsafeSharedDirectories() throws {
        let root = DataRoot(url: try temporaryDirectory())
        #expect(throws: PackageError.self) { try root.prepareSharedDirectory(for: "../escape") }
        let id = "io.gizlet.test"
        let other = try root.prepareSharedDirectory(for: "io.gizlet.other")
        let link = root.device.appendingPathComponent("shared/\(id)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        #expect(throws: POSIXError.self) { try root.prepareSharedDirectory(for: id) }

        let redirected = DataRoot(url: try temporaryDirectory())
        try FileManager.default.createDirectory(at: redirected.device, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: redirected.device.appendingPathComponent("shared"), withDestinationURL: other)
        #expect(throws: POSIXError.self) { try redirected.prepareSharedDirectory(for: id) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    @Test func keepsSettingsAndFavoritesPerProfile() throws {
        let profiles = Profiles(root: DataRoot(url: try temporaryDirectory()))
        let first = ProfileStore(directory: profiles.directory(try profiles.current().id))
        let second = ProfileStore(directory: profiles.directory(try profiles.create(name: "Two").id))
        try first.save(ProfileSettings(language: .chinese, appearance: .dark, favorites: ["io.gizlet.a"]))
        try second.save(ProfileSettings(favorites: ["io.gizlet.b", "io.gizlet.c"]))
        #expect(first.loadSettings() == ProfileSettings(language: .chinese, appearance: .dark, favorites: ["io.gizlet.a"]))
        #expect(second.loadSettings().favorites == ["io.gizlet.b", "io.gizlet.c"])
        try first.markPlayed("io.gizlet.a", at: Date(timeIntervalSince1970: 100))
        #expect(first.recent() == ["io.gizlet.a": 100])
        #expect(second.recent().isEmpty)
    }

    @Test func readsAHandheldSettingsFile() {
        let settings = ProfileSettings.parse("language = zh-CN\ntheme = light\nswap_ab = true\nfavorite = io.gizlet.a\nfavorite = io.gizlet.a\nfavorite = BAD\n")
        #expect(settings == ProfileSettings(language: .chinese, appearance: .light, favorites: ["io.gizlet.a"]))
    }
}
