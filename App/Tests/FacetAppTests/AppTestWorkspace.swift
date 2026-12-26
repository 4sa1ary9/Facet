import Foundation
import Testing
@testable import FacetApp

// Swift Testing 为每项测试创建独立的套件实例。重开窗口、切换模型仍使用同一份测试数据。
final class AppTestWorkspace {
    let name = "FacetTests-" + UUID().uuidString
    let defaults: UserDefaults
    let base, root, database, keys, slots: URL

    init() throws {
        defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(name, isDirectory: true)
        root = base.appendingPathComponent("Knowledge", isDirectory: true)
        database = base.appendingPathComponent("index.sqlite")
        keys = base.appendingPathComponent("Facet/api-keys.json")
        slots = base.appendingPathComponent("Clewline/slots.json")
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
        do { try FileManager.default.removeItem(at: base) }
        catch { Issue.record(error) }
    }

    func copyFixtures() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("FacetCoreTests/Fixtures")
        try FileManager.default.copyItem(at: fixtures, to: root)
    }

    @MainActor func browser(defaults: UserDefaults? = nil) -> BrowserModel {
        BrowserModel(root: root, databaseURL: database, defaults: defaults ?? self.defaults)
    }

    @MainActor func today() -> TodayModel {
        TodayModel(root: root, defaults: defaults, keysURL: keys, slotsURL: slots)
    }
}
