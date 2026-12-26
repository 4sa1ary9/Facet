import FacetCore
import enum FloCore.RenderPlanner
import ServiceManagement
import SwiftUI

@main
struct FacetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // 后台启动时主窗口从未出现，也要能响应之后的打开请求。
        let _ = delegate.reopen = { [openWindow] in openWindow(id: "main") }
        Window("Facet", id: "main") {
            WorkspaceView(model: delegate.browser, today: delegate.model)
                .modifier(InterfaceTypography())
                .disclosureGroupStyle(RowDisclosure())
                .handlesExternalEvents(preferring: [], allowing: [])
        }
        .handlesExternalEvents(matching: [])
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 1160, height: 760)
        .windowToolbarStyle(.unified)
        .commands { WorkspaceCommands(today: delegate.model) }
        Settings {
            SettingsView(browser: delegate.browser, today: delegate.model)
                .modifier(InterfaceTypography())
                .controlStyles()
                .disclosureGroupStyle(RowDisclosure())
        }
        .defaultSize(width: 960, height: 680)
        .windowResizability(.contentMinSize)
    }
}

// 系统样式只有小箭头能点。沿用它的外观和动画，点整行标题也能展开。
private struct RowDisclosure: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        DisclosureGroup(isExpanded: configuration.$isExpanded) { configuration.content } label: {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle().inset(by: -5)).pointerStyle(.link)
                .onTapGesture { withAnimation { configuration.isExpanded.toggle() } }
        }.disclosureGroupStyle(.automatic)
    }
}

private struct WorkspaceCommands: Commands {
    let today: TodayModel
    @FocusedValue(BrowserModel.self) private var model

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建笔记…") { model?.newNote() }.keyboardShortcut("n").disabled(model?.newNoteFolder == nil)
            Button("快速打开…") { model?.present(.notes) }.keyboardShortcut("o").disabled(model == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button(Copy.save) { model?.save() }.keyboardShortcut("s").disabled(model?.editable != true)
            Divider()
            if let model {
                Button("关闭标签页", action: model.closeCurrent)
                    .keyboardShortcut("w").disabled(model.file == nil)
            }
            Button("关闭窗口") {
                guard let window = NSApp.keyWindow else { return }
                if let model { model.closeWindow(window) }
                else { window.performClose(nil) }
            }
            .keyboardShortcut("w", modifiers: model == nil ? .command : [.command, .shift])
            .disabled(model?.autosave == false && model?.hasDrafts == true)
            Button("重新打开关闭的标签页") { model?.reopenTab() }
                .keyboardShortcut("t", modifiers: [.control, .shift]).disabled(model?.closedTabs.isEmpty != false)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("在文档中查找…") { model?.find() }.keyboardShortcut("f")
                .disabled(model?.isNote != true && model?.isPDF != true)
            Button("查找下一个") { model?.findNext() }.keyboardShortcut("g")
                .disabled(model?.isNote != true && model?.isPDF != true)
            Button("查找上一个") { model?.findNext(backwards: true) }.keyboardShortcut("g", modifiers: [.shift, .command])
                .disabled(model?.isNote != true && model?.isPDF != true)
            Button("全文搜索…") { model?.present(.fullText) }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model == nil)
        }
        CommandGroup(replacing: .sidebar) {
            Button(model?.showsSidebar == true ? "隐藏边栏" : "显示边栏") { model?.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.control, .command]).disabled(model == nil)
            ForEach(StudySection.allCases.indices, id: \.self) { i in
                let section = StudySection.allCases[i]
                Button(section.rawValue, systemImage: section.symbol) { model?.showSection(section) }
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [.control, .shift])
                    .disabled(model == nil)
            }
            Divider()
            Button(model?.rightPanel == .agent ? "收起 Agent 侧栏" : "打开 Agent 侧栏") {
                model?.togglePanel(.agent, today: today)
            }.keyboardShortcut("a", modifiers: [.option, .command]).disabled(model == nil)
            Button(model?.rightPanel == .dashboard ? "收起右侧控制台" : "打开右侧控制台") {
                model?.togglePanel(.dashboard, today: today)
            }.keyboardShortcut("d", modifiers: [.control, .shift]).disabled(model?.showsDashboard != false)
            Button(model?.companion == nil ? "左右分屏" : "合并分屏") { model?.toggleSplit() }
                .keyboardShortcut("\\").disabled((model?.tabs.count ?? 0) < 2)
            Divider()
            ForEach(RenderPlanner.Mode.displayOrder.indices, id: \.self) { i in
                let mode = RenderPlanner.Mode.displayOrder[i]
                Button(mode.title) { model?.chooseMode(mode) }
                    .keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: [.control, .command])
                    .disabled(model?.isNote != true)
            }
            if let model {
                Divider()
                TextSizeCommands(model: model)
            }
        }
        CommandMenu("学习") {
            if let model {
                let tab = model.active
                let remove = tab.selectedHighlight != nil
                Button(remove ? "移除划线" : "划线") {
                    guard model.isPDF || tab.editor.textView.window?.firstResponder === tab.editor.textView else { return }
                    model.toggleHighlight(tab, range: tab.selection)
                }
                .keyboardShortcut("h", modifiers: [.control, .shift])
                .disabled(model.picker != nil || (!model.isNote && !model.isPDF) ||
                          (!remove && (model.isPDF ? tab.pdfSelection == nil : tab.selection.length == 0)))
                Divider()
            }
            Button("开始复习") { if let model { today.startReview(model) } }
                .keyboardShortcut("r", modifiers: [.control, .shift])
                .disabled(model == nil || !today.canStartReview)
            Button("撤销学习操作") { if let model { today.undoStudy(model) } }
                .keyboardShortcut("z", modifiers: [.option, .command])
                .disabled(model == nil || today.lastStudy == nil)
            Divider()
            Button("处理投递", action: today.deliveries.process).keyboardShortcut("r").disabled(model == nil || today.deliveries.run != nil)
        }
        CommandMenu("前往") {
            Button("后退") { model?.navigate(backwards: true) }.keyboardShortcut("[").disabled(model?.canGoBack != true)
            Button("前进") { model?.navigate(backwards: false) }.keyboardShortcut("]").disabled(model?.canGoForward != true)
            Button("大纲…") { model?.present(.outline) }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(model?.isNote != true)
            Button("反向链接…") { model?.present(.backlinks) }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model?.isNote != true)
            Divider()
            Button("下一个标签页") { model?.cycleTab(backwards: false) }
                .keyboardShortcut(.tab, modifiers: .control).disabled((model?.tabs.count ?? 0) < 2)
            Button("上一个标签页") { model?.cycleTab(backwards: true) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift]).disabled((model?.tabs.count ?? 0) < 2)
            ForEach(1...9, id: \.self) { number in
                let title = number == 1 ? "控制台" : number == 9 ? "最后一个标签页" : "第 \(number) 个标签页"
                Button(title) { model?.selectTab(number: number) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))))
                    .disabled((model?.tabs.count ?? 0) < (number == 9 ? 2 : number))
            }
        }
    }
}

struct TextSizeCommands: View {
    let model: BrowserModel

    var body: some View {
        Button(model.isPDF ? "放大 PDF" : "放大文字", systemImage: "plus.magnifyingglass") { model.resizeText(by: 1) }
            .keyboardShortcut("=").disabled(!model.isPDF && model.reading.size >= ReadingStyle.sizes.upperBound)
        Button(model.isPDF ? "缩小 PDF" : "缩小文字", systemImage: "minus.magnifyingglass") { model.resizeText(by: -1) }
            .keyboardShortcut("-").disabled(!model.isPDF && model.reading.size <= ReadingStyle.sizes.lowerBound)
        Button(model.isPDF ? "适合宽度" : "恢复默认字号") { model.resizeText(by: 0) }
            .keyboardShortcut("0").disabled(!model.isPDF && model.reading.size == ReadingStyle().size)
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

    func applicationWillResignActive(_ notification: Notification) {
        browser.autosaveAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        browser.canLeave() ? .terminateNow : .terminateCancel
    }
    var reopen: (() -> Void)?
    private var launchURLs: [URL]? = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.deliveries.openNote = { [weak self] file in self?.browser.openNote(file) }
        model.deliveries.notify = { [weak self] text in self?.browser.message = text }
        model.loadPresets()
        model.deliveries.start()
        let urls = launchURLs ?? []
        launchURLs = nil
        if urls.isEmpty { reopen?() }
        else { handle(urls) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if launchURLs != nil { launchURLs?.append(contentsOf: urls) }
        else { handle(urls) }
    }

    private func handle(_ urls: [URL]) {
        for url in urls {
            let recognized = model.deliveries.handleLink(url) {
                NSApp.activate()
                reopen?()
            }
            if !recognized { browser.message = "无法识别的链接" }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopen?()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        browser.stop()
        model.run?.cancel()
        model.stopResearch()
        model.deliveries.stop()
    }
}

struct GeneralPreferences: View {
    @AppStorage(DefaultsKey.resumeOnLaunch) private var resume = false
    @State private var login = SMAppService.mainApp.status
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LabeledContent("启动时打开") {
                OptionPicker("启动时打开", selection: $resume, options: [(false, "控制台"), (true, "上次打开的标签页")])
                    .frame(width: 170)
            }
            Toggle(isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: { setLogin($0) })) {
                Text(Copy.login).frame(maxWidth: .infinity, alignment: .leading)
            }
            if login == .requiresApproval {
                Button(Copy.allowLogin) { SMAppService.openSystemSettingsLoginItems() }
            }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .toggleStyle(SwitchStyle())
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
