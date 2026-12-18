import FacetCore
import ServiceManagement
import SwiftUI

@main
struct FacetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Facet", id: "main") {
            WorkspaceView(model: delegate.browser)
                .onAppear { delegate.reopen = { openWindow(id: "main") } }
        }
        .defaultSize(width: 1160, height: 760)
        .windowToolbarStyle(.unified)
        .commands { WorkspaceCommands() }
        Window(Copy.today, id: "today") {
            TodayView(model: delegate.model)
                .onAppear { delegate.model.start() }
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 460, height: 620)
        .windowToolbarStyle(.unified)
        Settings { SettingsView(browser: delegate.browser, today: delegate.model) }
    }
}

private struct WorkspaceCommands: Commands {
    @FocusedValue(BrowserModel.self) private var model

    var body: some Commands {
        CommandMenu("笔记") {
            Button("快速打开…") { model?.present(.notes) }.keyboardShortcut("o").disabled(model == nil)
            Button("全文搜索…") { model?.present(.fullText) }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model == nil)
            Button("在笔记中查找…") { model?.find() }.keyboardShortcut("f").disabled(model?.file == nil)
            Button("大纲…") { model?.present(.outline) }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(model?.file == nil)
            Button("反向链接…") { model?.present(.backlinks) }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model?.file == nil)
            Divider()
            Button("后退") { model?.navigate(backwards: true) }.keyboardShortcut("[").disabled(model?.canGoBack != true)
            Button("前进") { model?.navigate(backwards: false) }.keyboardShortcut("]").disabled(model?.canGoForward != true)
            Divider()
            Button(Copy.save) { model?.save() }.keyboardShortcut("s").disabled(model?.editable != true)
        }
        CommandGroup(after: .sidebar) {
            if let model {
                TextSizeCommands(model: model)
            }
        }
    }
}

struct TextSizeCommands: View {
    let model: BrowserModel

    var body: some View {
        Button("放大文字", systemImage: "plus.magnifyingglass") { model.resizeText(by: 1) }
            .keyboardShortcut("=").disabled(model.textSize >= 26)
        Button("缩小文字", systemImage: "minus.magnifyingglass") { model.resizeText(by: -1) }
            .keyboardShortcut("-").disabled(model.textSize <= 12)
        Button("恢复默认字号") { model.resizeText(by: 0) }
            .keyboardShortcut("0").disabled(model.textSize == 16)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = TodayModel()
    lazy var browser = BrowserModel(root: model.root)
    func applicationWillFinishLaunching(_ notification: Notification) {
        let saved = UserDefaults.standard.string(forKey: "appearance")
        (saved.flatMap(Appearance.init) ?? .system).apply()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        browser.canLeave() ? .terminateNow : .terminateCancel
    }
    var reopen: (() -> Void)?

    // 启动时就开始按时处理投递，不依赖「今天」窗口是否打开。
    func applicationDidFinishLaunching(_ notification: Notification) {
        model.openNote = { [weak self] file in
            guard let self else { return }
            reopen?()
            browser.openNote(file)
        }
        model.start()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopen?()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        browser.rememberReadingLine()
        model.run?.cancel()
    }
}

@Observable @MainActor
final class TodayModel {
    let root = URL(fileURLWithPath: ((ProcessInfo.processInfo.environment["FACET_WORKSPACE"] ??
                                     "~/Documents/Knowledge") as NSString).expandingTildeInPath)
    var inbox = Inbox()
    var names = [String: String]()
    var run: ProcessingRun?
    var active: String?
    var message: String?
    private var timer: Timer?
    private var refreshing = false
    private var queuedRefresh: [String]?
    private var automatic: Bool { UserDefaults.standard.bool(forKey: "automatic") }
    private var agent: RecordAgent { RecordAgent(rawValue: UserDefaults.standard.string(forKey: "agent") ?? "") ?? .claude }

    func start() {
        guard timer == nil else { refresh(); return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in self.tick() }
        }
        tick()
    }

    func tick() {
        if automatic { process() } else { refresh() }
    }

    func refresh(hints: [String] = []) {
        guard !refreshing else {
            queuedRefresh = (queuedRefresh ?? []) + hints
            return
        }
        refreshing = true
        Task {
            defer {
                refreshing = false
                if let pending = queuedRefresh {
                    queuedRefresh = nil
                    refresh(hints: pending)
                }
            }
            do {
                let (snapshot, slots) = try await Task.detached(priority: .utility) { [root, agent] in
                    struct Slot: Decodable { let id, name: String }
                    let url = URL.applicationSupportDirectory.appendingPathComponent("Clewline/slots.json")
                    let slots = (try? JSONDecoder().decode([Slot].self, from: Data(contentsOf: url))) ?? []
                    let names = Dictionary(slots.map { ($0.id, $0.name) }, uniquingKeysWith: { _, last in last })
                    return (try Workspace(root).inbox(agent: agent), names)
                }.value
                inbox = snapshot
                names = slots
                for hint in hints where !inbox.hints.contains(hint) { inbox.hints.append(hint) }
            } catch { message = error.localizedDescription }
        }
    }

    func process() {
        guard run == nil else { return }
        let current = ProcessingRun()
        run = current
        message = nil
        refresh()
        Task {
            var hints = [String]()
            do {
                hints = try await Task.detached(priority: .utility) { [root, agent] in
                    var issues = [String]()
                    let hints = try current.process(Workspace(root), agent: agent) { path in
                        Task { @MainActor in
                            guard self.run === current else { return }
                            self.active = path
                            if !self.inbox.pending.contains(where: { $0.path == path }) { self.refresh() }
                        }
                    } report: { result in
                        if result.status == "check", let error = result.error { issues.append(error) }
                        Task { @MainActor in
                            guard self.run === current else { return }
                            self.inbox.pending.removeAll { $0.path == result.path && result.status != "pending" }
                        }
                    }
                    return hints + issues
                }.value
            } catch { message = error.localizedDescription }
            active = nil
            run = nil
            refresh(hints: hints)
        }
    }

    func openResult(_ result: String) {
        Task {
            do {
                let path = try await Task.detached(priority: .userInitiated) { [root] in
                    try Index(workspace: root).resultPath(result)
                }.value
                open(path)
            } catch { message = Copy.openFailed }
        }
    }

    var openNote: ((URL) -> Void)?

    func open(_ path: String) {
        do {
            guard path.lowercased().hasSuffix(".md") else { throw FacetError(Copy.openFailed) }
            let file = try Workspace(root).file(path)
            if path.hasPrefix(".facet/") {
                if !NSWorkspace.shared.open(file) { message = Copy.openFailed }
            } else { openNote?(file) }
        } catch { message = Copy.openFailed }
    }

    func resolve(_ path: String, result: String) {
        do {
            try Workspace(root).resolve(path, result: result)
            refresh()
        } catch { message = error.localizedDescription }
    }

    func finish(_ item: ReadingItem) {
        do {
            try Workspace(root).finishReading(item)
            refresh()
        } catch { message = error.localizedDescription }
    }
}

struct GeneralPreferences: View {
    let model: TodayModel
    @AppStorage("automatic") private var automatic = false
    @AppStorage("agent") private var agent = RecordAgent.claude
    @AppStorage("resumeOnLaunch") private var resume = false
    @AppStorage("expandProperties") private var expandProperties = false
    @State private var login = SMAppService.mainApp.status
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LabeledContent("启动时打开") {
                Picker("启动时打开", selection: $resume) {
                    Text("首页").tag(false)
                    Text("上次阅读的笔记").tag(true)
                }.labelsHidden().frame(width: 170)
            }
            Toggle(Copy.login, isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: setLogin))
            if login == .requiresApproval {
                Button(Copy.allowLogin) { SMAppService.openSystemSettingsLoginItems() }
            }
            if let message { Text(message).foregroundStyle(.red) }
            Toggle("打开笔记时展开属性", isOn: $expandProperties)
            Divider().padding(.vertical, 4)
            Text("Clewline 投递").fontWeight(.medium)
            LabeledContent(Copy.agent) {
                Picker(Copy.agent, selection: $agent) {
                    ForEach(RecordAgent.allCases, id: \.self) { Text($0.name) }
                }.labelsHidden().frame(width: 170).onChange(of: agent) { model.refresh() }
            }
            Toggle(Copy.automatic, isOn: $automatic).onChange(of: automatic) { model.tick() }
            Text(Copy.automaticNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = SMAppService.mainApp.status
        }
    }

    private func setLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled { try service.register() } else { try service.unregister() }
            message = nil
        } catch { message = error.localizedDescription }
        login = service.status
    }
}
