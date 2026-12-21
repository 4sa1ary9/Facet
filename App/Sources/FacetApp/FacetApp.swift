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
                .modifier(InterfaceTypography())
                .onAppear { delegate.reopen = { openWindow(id: "main") } }
        }
        .defaultSize(width: 1160, height: 760)
        .windowToolbarStyle(.unified)
        .commands { WorkspaceCommands() }
        Settings {
            SettingsView(browser: delegate.browser, today: delegate.model)
                .modifier(InterfaceTypography())
        }
    }
}

private struct WorkspaceCommands: Commands {
    @FocusedValue(BrowserModel.self) private var model

    var body: some Commands {
        CommandMenu("笔记") {
            Button("新建笔记…") { model?.newNote() }.keyboardShortcut("t").disabled(model?.newNoteFolder == nil)
            Button("关闭标签页") {
                if let model { model.close(model.active) }
            }.keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(model == nil || (model?.tabs.count == 1 && model?.file == nil))
            Divider()
            Button("快速打开…") { model?.present(.notes) }.keyboardShortcut("o").disabled(model == nil)
            Button("全文搜索…") { model?.present(.fullText) }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model == nil)
            Button("在笔记中查找…") { model?.find() }.keyboardShortcut("f").disabled(model?.isNote != true)
            Button("大纲…") { model?.present(.outline) }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(model?.isNote != true)
            Button("反向链接…") { model?.present(.backlinks) }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model?.isNote != true)
            Divider()
            Button("后退") { model?.navigate(backwards: true) }.keyboardShortcut("[").disabled(model?.canGoBack != true)
            Button("前进") { model?.navigate(backwards: false) }.keyboardShortcut("]").disabled(model?.canGoForward != true)
            Divider()
            Button(Copy.save) { model?.save() }.keyboardShortcut("s").disabled(model?.editable != true)
        }
        CommandGroup(replacing: .sidebar) {
            if let model {
                Button(model.sidebarVisible ? "隐藏边栏" : "显示边栏") { model.sidebarVisible.toggle() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                Divider()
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
            Toggle(isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: setLogin)) {
                Text(Copy.login).frame(maxWidth: .infinity, alignment: .leading)
            }
            if login == .requiresApproval {
                Button(Copy.allowLogin) { SMAppService.openSystemSettingsLoginItems() }
            }
            if let message { Text(message).foregroundStyle(.red) }
            Toggle(isOn: $expandProperties) {
                Text("打开笔记时展开属性").frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().padding(.vertical, 4)
            let records = model.recordsPreset
            let (backend, name) = model.agentPreferences.choice(records)
            LabeledContent {
                AgentChoice(model: model, preset: records)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Agent 与模型")
                    Text("处理投递使用 \(backend.name) · \(name.isEmpty ? "默认模型" : name)")
                        .interfaceFont(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $automatic) {
                    Text(Copy.automatic).frame(maxWidth: .infinity, alignment: .leading)
                }.onChange(of: automatic) { model.tick() }
                Text(Copy.automaticNote).interfaceFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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
