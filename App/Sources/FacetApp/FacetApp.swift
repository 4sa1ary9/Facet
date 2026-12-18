import FacetCore
import ServiceManagement
import SwiftUI

@main
struct FacetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Facet", id: "main") {
            WorkspaceView(model: delegate.browser, today: delegate.model)
                .onAppear { delegate.reopen = { openWindow(id: "main") } }
        }
        .defaultSize(width: 1160, height: 760)
        .windowToolbarStyle(.unified)
        .commands { WorkspaceCommands() }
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
            .keyboardShortcut("=").disabled(model.reading.size >= ReadingStyle.sizes.upperBound)
        Button("缩小文字", systemImage: "minus.magnifyingglass") { model.resizeText(by: -1) }
            .keyboardShortcut("-").disabled(model.reading.size <= ReadingStyle.sizes.lowerBound)
        Button("恢复默认字号") { model.resizeText(by: 0) }
            .keyboardShortcut("0").disabled(model.reading.size == ReadingStyle().size)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = TodayModel()
    lazy var browser = BrowserModel(root: model.root)
    func applicationWillFinishLaunching(_ notification: Notification) {
        let saved = UserDefaults.standard.string(forKey: DefaultsKey.appearance)
        (saved.flatMap(Appearance.init) ?? .system).apply()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        browser.canLeave() ? .terminateNow : .terminateCancel
    }
    var reopen: (() -> Void)?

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
        model.selectionRun?.cancel()
    }
}

@Observable @MainActor
final class TodayModel {
    let root = URL(expandingTildeIn: ProcessInfo.processInfo.environment["FACET_WORKSPACE"] ?? Workspace.defaultPath)
    var inbox = Inbox()
    var names = [String: String]()
    var run: ProcessingRun?
    var selectionRun: ProcessingRun?
    var selectionMessage: String?
    var learning: Learning?
    var minutes = UserDefaults.standard.object(forKey: "studyMinutes") as? Int ?? Learning.defaultMinutes {
        didSet { UserDefaults.standard.set(minutes, forKey: "studyMinutes") }
    }
    var materials: MaterialRequest?
    var presets = [AgentPreset]()
    var presetID = "ask"
    var draft = ""
    var conversation = [Turn]()
    var pending: Proposal?
    var session: String?
    var agent = UserDefaults.standard.string(forKey: "agent").flatMap(RecordAgent.init) {
        didSet { UserDefaults.standard.set(agent?.rawValue, forKey: "agent") }
    }
    var models = UserDefaults.standard.dictionary(forKey: "agentModels") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(models, forKey: "agentModels") }
    }
    var wish = ""
    var tomorrow = true
    var plan: ReadingPlan? { learning?.plan }
    var active: String?
    var message: String?
    private var timer: Timer?
    private var refreshing = false
    private var queuedRefresh: [String]?
    private var automatic: Bool { UserDefaults.standard.bool(forKey: DefaultsKey.automatic) }

    // 启动时就开始按时处理投递，不依赖控制台是否打开。
    func start() {
        guard timer == nil else { refresh(); return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in self.tick() }
        }
        loadPresets()
        tick()
    }

    // 只在有到期投递时自动处理，避免每分钟覆盖控制台上的提示。
    func tick() {
        if automatic, inbox.pending.contains(where: { $0.scheduled.map { $0 <= .now } ?? false }) { process() } else { refresh() }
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
                let (snapshot, slots) = try await Task.detached(priority: .utility) { [root, agent = agent ?? .claude] in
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
        guard run == nil, selectionRun == nil else { return }
        let (agent, model) = choice(presets.first { $0.id == "records" })
        selectionMessage = nil
        let current = ProcessingRun()
        run = current
        message = nil
        refresh()
        Task {
            var hints = [String]()
            var summary = ""
            do {
                (hints, summary) = try await Task.detached(priority: .utility) { [root] in
                    var results = [String]()
                    var issues = [String]()
                    let hints = try current.process(Workspace(root), agent: agent, model: model) { path in
                        Task { @MainActor in
                            guard self.run === current else { return }
                            self.active = path
                            if !self.inbox.pending.contains(where: { $0.path == path }) { self.refresh() }
                        }
                    } report: { result in
                        results.append(result.path + " · " + (result.error ?? result.result ?? "待处理"))
                        if result.status == .check, let error = result.error { issues.append(error) }
                        Task { @MainActor in
                            guard self.run === current else { return }
                            self.inbox.pending.removeAll { $0.path == result.path && result.status != .pending }
                        }
                    }
                    return (hints + issues, (results + hints).joined(separator: "\n"))
                }.value
            } catch { summary = error.localizedDescription }
            selectionMessage = current.cancelled ? "已取消处理，请核对已生成的内容。" : summary.isEmpty ? "没有到期投递。" : summary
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
    @Bindable var model: TodayModel
    @AppStorage(DefaultsKey.automatic) private var automatic = false
    @AppStorage(DefaultsKey.resumeOnLaunch) private var resume = false
    @AppStorage(DefaultsKey.expandProperties) private var expandProperties = false
    @State private var login = SMAppService.mainApp.status
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LabeledContent("启动时打开") {
                Picker("启动时打开", selection: $resume) {
                    Text("控制台").tag(false)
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
            Text("Agent 与 Clewline 投递").fontWeight(.medium)
            AgentChoice(model: model)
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
