import AppKit
import FacetCore
import Observation

@Observable @MainActor
final class Deliveries {
    private let root: URL
    private let defaults: UserDefaults
    private let slotsURL: URL
    private let selection: () -> AgentSelection?

    init(root: URL, defaults: UserDefaults, slotsURL: URL, selection: @escaping () -> AgentSelection?) {
        self.root = root
        self.defaults = defaults
        self.slotsURL = slotsURL
        self.selection = selection
    }

    isolated deinit { timer?.invalidate() }

    private(set) var inbox = Inbox()
    private(set) var names = [String: String]()
    private(set) var run: ProcessingRun?
    private(set) var hints = [String]()
    private var processAgain = false
    private(set) var active: String?
    private(set) var message: String?
    private var timer: Timer?
    private(set) var refreshing = false
    private var refreshAgain = false
    private var checkDue = false
    private var automatic: Bool { defaults.bool(forKey: DefaultsKey.automatic) }

    // 启动时就开始按时处理投递，不依赖控制台是否打开。
    func start() {
        guard timer == nil else { refresh(); return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    // 只在有到期投递时自动处理，避免每分钟覆盖控制台上的提示。
    func tick() {
        checkDue = run == nil
        refresh()
    }

    // 队列名称只用于展示，投递方式始终由工作区的 slots 映射决定。
    nonisolated static func slotNames(from url: URL, hints: inout [String]) -> [String: String] {
        struct Slot: Decodable { let id, name: String }
        do {
            let slots = try JSONDecoder().decode([Slot].self, from: Data(contentsOf: url))
            var names = [String: String]()
            for slot in slots where !slot.id.isEmpty && !slot.name.isEmpty { names[slot.id] = slot.name }
            if !names.isEmpty && names.count == slots.count { return names }
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch {
            hints.append("无法读取 Clewline 的 slots.json，暂用默认队列名称或 ID。")
            return [:]
        }
        hints.append("Clewline 队列配置无效，请检查 slots.json 中的名称和唯一 ID。")
        return [:]
    }

    func refresh() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        Task {
            defer { refreshing = false; checkDue = false }
            repeat {
                refreshAgain = false
                guard let selection = selection() else { return }
                do {
                    let (snapshot, slots) = try await Task.detached(priority: .utility) { [root, slotsURL] in
                        var inbox = try Workspace(root).inbox(selection: selection)
                        let names = Self.slotNames(from: slotsURL, hints: &inbox.hints)
                        return (inbox, names)
                    }.value
                    // 定时器可以在慢扫描期间再次触发。只有投递配置已变时才舍弃快照。
                    guard let latest = self.selection(), !latest.changesInbox(from: selection) else { continue }
                    inbox = snapshot
                    names = slots
                    if checkDue, run == nil, inbox.dueLater || (automatic && inbox.dueAgent) {
                        process(automatic ? .due : .later, quiet: true)
                    }
                } catch { message = error.localizedDescription }
            } while refreshAgain
        }
    }

    func process() { process(.due) }

    func process(_ request: ProcessingRequest, browser: BrowserModel? = nil, executable: URL? = nil, quiet: Bool = false) {
        guard run == nil, let selection = selection() else { return }
        switch request {
        case .retry(let path): guard browser?.saveRecord(path) == true else { return }
        case .organize(let item): guard browser?.saveRecord(item.path) == true else { return }
        case .due, .later: break
        }
        checkDue = false
        let current = ProcessingRun()
        run = current
        hints = []
        message = nil
        Task {
            var notice = ""
            do {
                (hints, notice) = try await Task.detached(priority: .utility) { [root] in
                    var issues = [String]()
                    var processed = 0, failed = 0
                    let hints = try current.process(Workspace(root), selection: selection,
                                                    executable: executable, request: request) { path in
                        Task { @MainActor in
                            guard self.run === current else { return }
                            self.active = path
                            if !self.inbox.pending.contains(where: { $0.path == path }) { self.refresh() }
                        }
                    } report: { result in
                        switch result.status {
                        case .processed: processed += 1
                        case .failed: failed += 1
                        case .check: if let error = result.error { issues.append(error) }
                        case .pending: break
                        }
                    }
                    let counts = (processed > 0 ? ["已处理 \(processed) 条投递"] : []) + (failed > 0 ? ["\(failed) 条处理失败"] : [])
                    let messages = hints + issues
                    return (messages, counts.isEmpty ? messages.first ?? "没有到期投递。" : counts.joined(separator: "，") + "。")
                }.value
            } catch {
                notice = error.localizedDescription
                hints = [notice]
            }
            active = nil
            run = nil
            if current.cancelled { hints = ["已停止处理，请核对已生成的内容。"] }
            else if !quiet { notify?(notice) }
            refresh()
            let repeatRequested = processAgain
            processAgain = false
            if repeatRequested && !current.cancelled { process(.due, executable: executable, quiet: true) }
        }
    }

    func clearHints() {
        hints = []
        message = nil
    }

    func stop() {
        checkDue = false
        processAgain = false
        run?.cancel()
    }

    func openResult(_ result: String, browser: BrowserModel) {
        guard let path = try? browser.index?.resultPath(result) else { message = Copy.openFailed; return }
        open(path)
    }

    var openNote: ((URL) -> Void)?
    var notify: ((String) -> Void)?

    func handleLink(_ url: URL, showWindow: () -> Void) -> Bool {
        if url.absoluteString == "facet://process" {
            if let run { processAgain = !run.cancelled }
            else { process() }
            return true
        }
        guard url.absoluteString.hasPrefix("facet://open?path="),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.fragment == nil, let items = parts.queryItems, items.count == 1,
              let path = items[0].value else { return false }
        return open(path, showWindow: showWindow)
    }

    func open(_ path: String) {
        if !open(path, showWindow: {}) { message = Copy.openFailed }
    }

    private func open(_ path: String, showWindow: () -> Void) -> Bool {
        guard path.lowercased().hasSuffix(".md"), let file = try? Workspace(root).file(path) else { return false }
        showWindow()
        if path.hasPrefix(Workspace.metadataDirectory + "/") {
            if !NSWorkspace.shared.open(file) { message = Copy.openFailed }
        } else { openNote?(file) }
        return true
    }

    func review(_ record: Record, conclusion: String?, reason: String?, next: Date?) throws {
        try Workspace(root).review(record, conclusion: conclusion, reason: reason, next: next)
        refresh()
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
