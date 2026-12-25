import AppKit
import FacetCore
import Observation

struct Turn: Identifiable {
    let id = UUID()
    let prompt, reply: String
    let origin: String?
    let links: [ResolvedLink]
}

enum Proposal {
    case study(StudyAdvice, String)
    case reminders(ReminderProposal)
}

@Observable @MainActor
final class ReminderProposal {
    let titles: [String]
    let day: String
    var skipped = Set<String>()
    var chosen: [String] { titles.filter { !skipped.contains($0) } }

    init(_ titles: [String], day: String) {
        self.titles = titles
        self.day = day
    }
}

struct AgentPreferences: Equatable {
    var agent: RecordAgent?
    var models = [String: String]()
    var useAPI = false
    var provider: RecordAgent = .openai
    var apiBaseURL = ""
    var efforts = [String: String]()
    fileprivate var keys = [String: String]()

    // 界面只选一个来源，nil 表示跟随预设。
    var source: RecordAgent? {
        get { useAPI ? provider : agent }
        set {
            if let newValue, RecordAgent.api.contains(newValue) {
                provider = newValue
                useAPI = true
            } else {
                agent = newValue
                useAPI = false
            }
        }
    }

    func choice(_ preset: AgentPreset?) -> AgentSelection {
        let backend = useAPI ? provider : agent ?? preset?.agent ?? .claude
        let model = models[backend.rawValue] ?? ""
        return AgentSelection(backend, model: model.isEmpty && backend == preset?.agent ? preset?.model ?? "" : model,
                              effort: efforts[backend.rawValue] ?? "", key: keys[backend.rawValue] ?? "", baseURL: apiBaseURL)
    }

    func changesChat(from previous: Self, preset: AgentPreset?) -> Bool {
        let old = previous.choice(preset), new = choice(preset)
        return old.agent != new.agent || old.model != new.model || old.baseURL != new.baseURL
    }

    mutating func selectModel(_ id: String, preset: AgentPreset?, options: [ModelOption]) {
        let backend = choice(preset).agent.rawValue
        models[backend] = id.isEmpty ? nil : id
        let selected = choice(preset)
        if options.first(where: { $0.id == selected.model })?.efforts.contains(selected.effort) != true {
            efforts[backend] = nil
        }
    }
}

private struct CachedModels: Codable {
    let options: [ModelOption]
    var updated: Date
}

@Observable @MainActor
final class TodayModel {
    let root: URL
    private let defaults: UserDefaults
    private let slotsURL: URL
    private let keysURL: URL?
    private(set) var keyError: String?
    var showAgentSettings = false
    private(set) var installed: Set<RecordAgent>?
    private var catalogs = [RecordAgent: CachedModels]()
    private(set) var catalogRequests = [RecordAgent: UUID]()
    private(set) var catalogErrors = [RecordAgent: String]()

    init(root: URL = URL(expandingTildeIn: ProcessInfo.processInfo.environment["FACET_WORKSPACE"] ?? Workspace.defaultPath),
         defaults: UserDefaults = .standard,
         keysURL: URL = URL.applicationSupportDirectory.appendingPathComponent("Facet/api-keys.json"),
         slotsURL: URL = URL.applicationSupportDirectory.appendingPathComponent("Clewline/slots.json")) {
        self.slotsURL = slotsURL
        self.root = root
        self.defaults = defaults
        minutes = defaults.object(forKey: "studyMinutes") as? Int ?? Learning.defaultMinutes
        let agent = defaults.string(forKey: "agent").flatMap(RecordAgent.init)
        let provider = defaults.string(forKey: "apiProvider").flatMap(RecordAgent.init)
        var preferences = AgentPreferences(
            agent: agent.flatMap { RecordAgent.local.contains($0) ? $0 : nil },
            models: defaults.dictionary(forKey: "agentModels") as? [String: String] ?? [:],
            useAPI: defaults.bool(forKey: "useAPI"),
            provider: provider.flatMap { RecordAgent.api.contains($0) ? $0 : nil } ?? .openai,
            apiBaseURL: defaults.string(forKey: "apiBaseURL") ?? "",
            efforts: defaults.dictionary(forKey: "agentEfforts") as? [String: String] ?? [:])
        do {
            if FileManager.default.fileExists(atPath: keysURL.path) {
                preferences.keys = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: keysURL))
            }
            self.keysURL = keysURL
        } catch {
            // 读取失败时不能用空字典覆盖其他服务商的 Key。
            self.keysURL = nil
            keyError = "无法读取 API Key，请检查文件和访问权限：" + (keysURL.path as NSString).abbreviatingWithTildeInPath
        }
        agentPreferences = preferences
    }

    @discardableResult
    func saveAPI(_ connection: AgentSelection) -> Bool {
        guard connection.missingAPI == nil, let url = connection.baseURL else { return false }
        var changes = agentPreferences
        let key = connection.key.trimmingCharacters(in: .whitespacesAndNewlines)
        if connection.agent == .custom { changes.apiBaseURL = url.absoluteString }
        else if key.isEmpty { return false }
        changes.keys[connection.agent.rawValue] = key.isEmpty ? nil : key
        return writeAPI(changes)
    }

    func removeAPI(_ agent: RecordAgent) {
        var changes = agentPreferences
        changes.keys[agent.rawValue] = nil
        if agent == .custom { changes.apiBaseURL = "" }
        if changes.source == agent { changes.source = nil }
        writeAPI(changes)
    }

    @discardableResult
    private func writeAPI(_ changes: AgentPreferences) -> Bool {
        guard let keysURL else { return false }
        let fm = FileManager.default
        let folder = keysURL.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(UUID().uuidString)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            defer { try? fm.removeItem(at: temp) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: JSONEncoder().encode(changes.keys))
            try file.close()
            guard rename(temp.path, keysURL.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            agentPreferences = changes
            keyError = nil
            return true
        } catch {
            keyError = "无法保存 API 配置，请检查文件和访问权限。"
            return false
        }
    }

    // 草稿打开后 Key 可能已在设置里更新，以当前保存的为准。
    func apply(_ draft: AgentPreferences) {
        var changes = draft
        changes.keys = agentPreferences.keys
        changes.apiBaseURL = agentPreferences.apiBaseURL
        agentPreferences = changes
    }

    private func catalogKey(_ agent: RecordAgent) -> String {
        (RecordAgent.local.contains(agent) ? "modelCatalog." : "availableModels.") + agent.rawValue
    }

    private func invalidateModels(_ agent: RecordAgent, discard: Bool) {
        catalogRequests[agent] = nil
        catalogErrors[agent] = nil
        let key = catalogKey(agent)
        if discard {
            catalogs[agent] = nil
            defaults.removeObject(forKey: key)
        } else if var cached = catalogs[agent] {
            cached.updated = .distantPast
            catalogs[agent] = cached
            defaults.set(try? JSONEncoder().encode(cached), forKey: key)
        }
    }

    func options(for agent: RecordAgent) -> [ModelOption]? { catalogs[agent]?.options }

    func connection(for agent: RecordAgent) -> AgentSelection {
        AgentSelection(agent, key: agentPreferences.keys[agent.rawValue] ?? "", baseURL: agentPreferences.apiBaseURL)
    }

    func connected(_ agent: RecordAgent) -> Bool {
        RecordAgent.local.contains(agent) ? installed?.contains(agent) == true : connection(for: agent).missingAPI == nil
    }

    func findAgents() async {
        installed = await Task.detached(priority: .utility) { Set(RecordAgent.local.filter { $0.executable != nil }) }.value
    }

    func refreshModels(_ agent: RecordAgent, force: Bool = false,
                       load: @escaping @Sendable (AgentSelection) async throws -> [ModelOption] = ModelCatalog.load) async {
        let selection = connection(for: agent)
        guard RecordAgent.local.contains(agent) || selection.missingAPI == nil else { return }
        let key = catalogKey(agent)
        if catalogs[agent] == nil, let data = defaults.data(forKey: key) {
            catalogs[agent] = try? JSONDecoder().decode(CachedModels.self, from: data)
        }
        if !force {
            if catalogRequests[agent] != nil { return }
            if let cached = catalogs[agent], cached.updated.timeIntervalSinceNow > -3600 { return }
        }
        let id = UUID()
        catalogRequests[agent] = id
        catalogErrors[agent] = nil
        let result = await Task.detached(priority: .utility) { try await load(selection) }.result
        guard catalogRequests[agent] == id else { return }
        catalogRequests[agent] = nil
        do {
            let cached = CachedModels(options: try result.get(), updated: .now)
            defaults.set(try JSONEncoder().encode(cached), forKey: key)
            catalogs[agent] = cached
        } catch {
            if RecordAgent.local.contains(agent) {
                catalogErrors[agent] = catalogs[agent] == nil ? "暂时无法读取模型列表。" : "更新失败，显示上次的模型列表。"
            } else if error is URLError {
                catalogErrors[agent] = "无法连接，请检查网络。"
            } else {
                invalidateModels(agent, discard: true)
                catalogErrors[agent] = error.localizedDescription
            }
        }
    }

    private(set) var inbox = Inbox()
    private(set) var names = [String: String]()
    private(set) var run: ProcessingRun?
    var busy: Bool { run != nil }
    private(set) var deliveryRun: ProcessingRun?
    private(set) var research: (id: UUID, run: ProcessingRun)?
    private(set) var researchQueue = [(id: UUID, executable: URL?)]()
    private(set) var researchErrors = [UUID: String]()
    private(set) var recommendAfterResearch = false
    private var processAgain = false
    private(set) var deliveryHints = [String]()
    var selectionMessage: String?
    var candidateNotice: String?
    private(set) var recommending = false
    private(set) var learning: Learning?
    private(set) var studyError: String?
    private(set) var handwritten = [Plan.Item]()
    var minutes: Int {
        didSet { defaults.set(minutes, forKey: "studyMinutes") }
    }
    var review: ReviewSession?
    var materials: MaterialRequest?
    var relatedSource: StudyLink?
    private(set) var presets = [AgentPreset]()
    private(set) var presetID = "ask"
    var draft = ""
    private(set) var conversation = [Turn]()
    var quickReply: Turn?
    private var proposal: (value: Proposal, inChat: Bool)?
    var pending: Proposal? { proposal?.value }
    var hasChatProposal: Bool { proposal?.inChat == true }
    private(set) var session: String?
    var agentPreferences: AgentPreferences {
        didSet {
            guard oldValue != agentPreferences else { return }
            defaults.set(agentPreferences.agent?.rawValue, forKey: "agent")
            defaults.set(agentPreferences.models, forKey: "agentModels")
            defaults.set(agentPreferences.useAPI, forKey: "useAPI")
            defaults.set(agentPreferences.provider.rawValue, forKey: "apiProvider")
            defaults.set(agentPreferences.efforts, forKey: "agentEfforts")
            defaults.set(agentPreferences.apiBaseURL, forKey: "apiBaseURL")
            for agent in RecordAgent.api {
                let changed = agent == .custom && oldValue.apiBaseURL != agentPreferences.apiBaseURL
                let key = agentPreferences.keys[agent.rawValue]
                if changed || oldValue.keys[agent.rawValue] != key {
                    invalidateModels(agent, discard: changed || key == nil)
                }
            }
            if agentPreferences.changesChat(from: oldValue, preset: preset) { newChat() }
            let old = oldValue.choice(recordsPreset), new = agentPreferences.choice(recordsPreset)
            if old.agent != new.agent || old.key != new.key || old.baseURL != new.baseURL || old.model.isEmpty != new.model.isEmpty { refresh() }
        }
    }
    var choosingTopic = false
    var wish = ""
    var tomorrow = false
    private(set) var lastStudy: (at: Date, name: String, days: Set<String>)?
    var plan: ReadingPlan? { learning?.plan }
    private(set) var active: String?
    private(set) var message: String?
    private var timer: Timer?
    private(set) var refreshing = false
    private var queuedRefresh: Bool?
    private var automatic: Bool { defaults.bool(forKey: DefaultsKey.automatic) }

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
        refresh(checkDue: deliveryRun == nil)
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

    func refresh(checkDue: Bool = false) {
        guard !refreshing else {
            queuedRefresh = queuedRefresh == true || checkDue
            return
        }
        refreshing = true
        Task {
            defer {
                refreshing = false
                if let pending = queuedRefresh {
                    queuedRefresh = nil
                    refresh(checkDue: pending)
                }
            }
            do {
                let selection = agentPreferences.choice(recordsPreset)
                let (snapshot, slots) = try await Task.detached(priority: .utility) { [root, slotsURL] in
                    var inbox = try Workspace(root).inbox(selection: selection)
                    let names = Self.slotNames(from: slotsURL, hints: &inbox.hints)
                    return (inbox, names)
                }.value
                inbox = snapshot
                names = slots
                if checkDue, deliveryRun == nil, inbox.dueLater || (automatic && inbox.dueAgent) {
                    process(automatic ? .due : .later, quiet: true)
                }
            } catch { message = error.localizedDescription }
        }
    }

    func process() { process(.due) }

    func process(_ request: ProcessingRequest, browser: BrowserModel? = nil, executable: URL? = nil, quiet: Bool = false) {
        guard deliveryRun == nil else { return }
        switch request {
        case .retry(let path): guard browser?.saveRecord(path) == true else { return }
        case .organize(let item): guard browser?.saveRecord(item.path) == true else { return }
        default: break
        }
        let selection = agentPreferences.choice(recordsPreset)
        let current = ProcessingRun()
        deliveryRun = current
        deliveryHints = []
        message = nil
        Task {
            var notice = ""
            do {
                (deliveryHints, notice) = try await Task.detached(priority: .utility) { [root] in
                    var issues = [String]()
                    var processed = 0, failed = 0
                    let hints = try current.process(Workspace(root), selection: selection,
                                                    executable: executable, request: request) { path in
                        Task { @MainActor in
                            guard self.deliveryRun === current else { return }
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
                deliveryHints = [notice]
            }
            active = nil
            deliveryRun = nil
            if current.cancelled { deliveryHints = ["已停止处理，请核对已生成的内容。"] }
            else if !quiet { notify?(notice) }
            refresh()
            let repeatRequested = processAgain
            processAgain = false
            if repeatRequested && !current.cancelled { process(.due, executable: executable, quiet: true) }
        }
    }

    func clearHints() {
        deliveryHints = []
        message = nil
    }

    func stopProcessing() {
        processAgain = false
        deliveryRun?.cancel()
    }

    func openResult(_ result: String, browser: BrowserModel) {
        guard let path = try? browser.index?.resultPath(result) else { message = Copy.openFailed; return }
        open(path)
    }

    var openNote: ((URL) -> Void)?
    var notify: ((String) -> Void)?

    func handleLink(_ url: URL, showWindow: () -> Void) -> Bool {
        if url.absoluteString == "facet://process" {
            if let deliveryRun { processAgain = !deliveryRun.cancelled }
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
        if path.hasPrefix(".facet/") {
            if !NSWorkspace.shared.open(file) { message = Copy.openFailed }
        } else { openNote?(file) }
        return true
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

extension TodayModel {
    func refreshStudy(_ browser: BrowserModel) {
        browser.studyModel = self
        handwritten = []
        guard let index = browser.index else { learning = nil; studyError = nil; return }
        refreshLearning(index)
        browser.syncHighlights()
        checkReview(browser)
        do { handwritten = try index.handwritten(on: localDay(.now), local: true) }
        catch { browser.message = "手写计划读取失败。\(error.localizedDescription)" }
    }

    private func refreshLearning(_ index: FacetCore.Index) {
        do {
            let updated = try Learning(index, minutes: minutes, preview: false)
            if learning?.day != updated.day { candidateNotice = nil }
            learning = updated
            studyError = nil
        } catch {
            learning = nil
            studyError = error.localizedDescription
        }
    }

    func updateStudy(_ index: FacetCore.Index?, name: String? = nil, _ change: (Learning) throws -> Void) throws {
        guard let index else { throw FacetError("正在准备索引，请稍后重试。") }
        let current = try Learning(index, minutes: minutes, preview: false)
        defer {
            if let name, let write = current.plan.lastWrite {
                lastStudy = (write.at, name, write.days)
            }
            refreshLearning(index)
        }
        try change(current)
    }

    @discardableResult
    func updateStudy(_ browser: BrowserModel, _ name: @autoclosure () -> String, undoable: Bool = true,
                     _ change: (Learning) throws -> Void) -> (at: Date?, error: String?) {
        let previous = lastStudy?.at
        var failure: String?
        let text: String
        do {
            try updateStudy(browser.index, name: undoable ? name() : nil, change)
            text = studyError.map { "无法刷新学习记录。" + $0 } ?? "已" + name()
        } catch {
            text = error.localizedDescription
            failure = text
        }
        guard let at = lastStudy?.at, at != previous else {
            if failure != nil || !undoable || studyError != nil { browser.message = text }
            return (nil, failure)
        }
        browser.notice = .init(text: text, action: ("撤销", { [weak self, weak browser] in
            guard let self, let browser, lastStudy?.at == at else { return }
            undoStudy(browser)
        }))
        return (at, failure ?? studyError)
    }

    func undoStudy(_ browser: BrowserModel) {
        guard let action = lastStudy, let index = browser.index else { return }
        do {
            try index.workspace.undoStudy(action.at)
            lastStudy = nil
            refreshLearning(index)
            browser.syncHighlights()
            restoreReview(afterUndo: action.at, browser: browser)
            guard let plan else { throw FacetError(studyError ?? "学习记录读取失败。") }
            try plan.writeSnapshots(action.days)
            candidateNotice = nil
            browser.message = "已撤销“\(action.name)”"
        } catch { browser.message = error.localizedDescription }
    }

    func offerReading(_ path: String, browser: BrowserModel, next: Bool = false) {
        updateStudy(browser, next ? "安排在下次学习 \(path.prefix { $0 != "/" }) 时阅读" : "加入阅读候选") {
            try $0.offerReading(path, next: next)
        }
    }

    func change(_ item: PlannedReading, to action: PlannedReading.Action, browser: BrowserModel) {
        var name = switch action {
        case .progress: "保留进度，明天回到候选区继续读"
        case .tomorrow, .unread: "安排在明天再推荐"
        case .revisit: "安排回访"
        case .similar: "安排在同目录有新笔记时再推荐"
        case .next: "安排在下次学习时再推荐"
        case .dismiss: "移除阅读安排"
        case .today: "加入今日待办"
        default: "更新阅读安排"
        }
        updateStudy(browser, name) { study in
            var plan = study.plan
            try plan.change(item, to: action)
            if action == .revisit, let next = plan.items.first(where: { $0.path == item.path }) {
                name = "安排在 \(next.day) 回访"
            }
        }
    }

    func complete(_ task: StudyTask, browser: BrowserModel, grade: Learning.Grade? = nil, fromDocument: Bool = false) {
        let title = browser.taskTitle(task)
        let (at, error) = updateStudy(browser, grade == nil ? "完成 \(title)" : "为 \(title) 评分") { current in
            if let grade {
                guard let point = task.point, current.containsReview(point), review?.current?.id != task.id || review?.day == current.day
                else { throw FacetError("复习任务已变化。") }
                try current.rate(task.id, grade: grade)
            } else {
                guard let latest = current.today.first(where: { $0.matchesAssignment(task) }),
                      !latest.needsGrade else { throw FacetError("待办已变化，请重新确认。") }
                let request = try current.material(task.path, finish: true, pointID: task.point?.id)
                try current.confirm(request, chosen: request.preselected)
            }
        }
        guard error == nil else { return }
        if let grade, let at, review?.current?.id == task.id, let due = learning?.points[task.id]?.due {
            review?.score(grade, at: at, due: due)
        }
        if fromDocument {
            browser.active.completionPanel = nil
            browser.showDashboard(browser.library)
        }
    }

    func presentMaterial(_ path: String, browser: BrowserModel, finish: Bool = false, pointID: String? = nil) {
        refreshStudy(browser)
        guard let learning else {
            browser.message = studyError ?? "请先打开已索引的工作区笔记。"
            return
        }
        do { materials = try learning.material(path, finish: finish, pointID: pointID) }
        catch { browser.message = error.localizedDescription }
    }
}

extension TodayModel {
    var preset: AgentPreset? { presets.first { $0.id == presetID } }
    var recordsPreset: AgentPreset? { presets.first { $0.output == .records } }

    @discardableResult func loadPresets() -> String? {
        guard !busy else { return "Agent 正在运行。" }
        do {
            let previous = preset
            let records = recordsPreset
            presets = try Workspace(root).presets()
            if preset == nil { presetID = "ask" }
            if previous != preset { newChat() }
            if let records, agentPreferences.choice(records).agent != agentPreferences.choice(recordsPreset).agent {
                refresh()
            }
            return nil
        } catch {
            selectionMessage = error.localizedDescription
            return error.localizedDescription
        }
    }

    private var sessionKey: String {
        let selection = agentPreferences.choice(preset)
        let key = "lastSession:\(root.path):\(presetID):\(selection.agent.rawValue):\(selection.model)"
        return selection.agent == .custom ? key + ":" + agentPreferences.apiBaseURL : key
    }

    var lastSession: String? { defaults.string(forKey: sessionKey) }

    func selectPreset(_ id: String?) {
        guard !busy, let id, id != presetID else { return }
        presetID = id
        newChat()
    }

    func discardProposal() {
        proposal = nil
        selectionMessage = nil
    }

    func newChat(resuming id: String? = nil) {
        if hasChatProposal { proposal = nil }
        session = id
        conversation.removeAll()
        selectionMessage = id == nil ? nil : "下一条消息将续接上次会话。"
    }

    var readingPreset: AgentPreset? { presets.first { $0.id == "reading" && $0.output == .picks } }
    private var attemptKey: String { "recommendationAttempt:" + root.path }

    func recommendIfNeeded(_ browser: BrowserModel, executable: URL? = nil) {
        guard !busy, !browser.refreshing, browser.index != nil, let role = readingPreset,
              let learning, learning.day == localDay(.now) else { return }
        if recommendAfterResearch {
            recommendAfterResearch = false
            send(role, browser: browser, executable: executable)
            return
        }
        guard !learning.recommendedToday,
              defaults.object(forKey: DefaultsKey.dailyRecommendation) as? Bool != false,
              defaults.string(forKey: attemptKey) != learning.day else { return }
        send(role, browser: browser, input: .automatic, executable: executable)
    }

    enum Input {
        case automatic
        case quick
        case draft(context: String)
        case topic(String, tomorrow: Bool)

        var inChat: Bool {
            if case .draft = self { return true }
            return false
        }
    }

    func send(_ role: AgentPreset, browser: BrowserModel, input: Input = .quick, executable: URL? = nil,
              agendaContext: @escaping @MainActor () async throws -> String = { try await Agenda().context() }) {
        if input.inChat, role != preset { return }
        if role.output == .track {
            if input.inChat, createTrack(draft, browser: browser, executable: executable) {
                draft = ""
                selectionMessage = nil
                browser.message = "已新建主线，可在控制台查看调研进度。"
            }
            return
        }
        if role.output == .records { process(.due, executable: executable); return }
        guard !busy else { return }
        let (instruction, context, next) = switch input {
        case .quick, .automatic: ("", "", false)
        case .draft(let attachment): (draft, role.output == .text ? attachment : "", false)
        case .topic(let topic, let tomorrow): (topic, "", tomorrow)
        }
        let date = localDay(.now, addingDays: next ? 1 : 0)
        if role.output == .picks {
            recommend(role, browser: browser, input: input, instruction: instruction, date: date, executable: executable)
            return
        }
        if role.output == .study { refreshStudy(browser) }
        let index = browser.index
        let learning = self.learning
        if role.output == .study && learning == nil {
            selectionMessage = studyError ?? "正在准备索引，请稍后重试。"
            return
        }
        let selection = agentPreferences.choice(role)
        let current = ProcessingRun()
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = (text.isEmpty ? role.name : text) + context
        let origin = browser.isNote ? browser.path : nil
        // 只有侧栏对话续接会话。控制台的快捷操作独立发起，不切换预设。
        let key = input.inChat && role.output == .text ? sessionKey : nil
        let previous = key == nil ? nil : session
        run = current
        selectionMessage = "\(selection.agent.name) · \(role.name)…"
        Task {
            defer { run = nil }
            do {
                var prompt = request
                if role.output == .reminders {
                    prompt += "\n" + (try await agendaContext())
                    for track in try Workspace(root).tracks() where track.ended == nil {
                        prompt += "\n进行中的主线：\(track.title)，目标：\(track.goal)，方向：\(track.topics.map(\.title))"
                    }
                    prompt += "\n" + ReminderAdvice.instruction
                }
                let response = try await Task.detached(priority: .userInitiated) { [prompt, root] in
                    var prompt = prompt
                    if role.output == .study, let learning, let index { prompt += "\n" + (try index.studyPrompt(learning)) }
                    return try current.ask(selection, workspace: root, preset: role, prompt: prompt,
                                           session: previous, executable: executable)
                }.value
                guard !current.cancelled else { throw CancellationError() }
                selectionMessage = nil
                switch role.output {
                case .study:
                    let advice = try response.decode(StudyAdvice.self)
                    guard let learning else { throw FacetError("学习计划不可用。") }
                    try advice.validate(learning)
                    proposal = (.study(advice, date), input.inChat)
                case .reminders:
                    try proposeReminders(response.decode(ReminderAdvice.self), day: date, inChat: input.inChat)
                case .text:
                    let turn = Turn(prompt: request, reply: response.text, origin: origin, links: index?.citations(response.text, from: origin) ?? [])
                    if let key {
                        session = response.session
                        defaults.set(session, forKey: key)
                        if session == nil { selectionMessage = "没有收到会话 ID，下次将新开会话。" }
                        conversation.append(turn)
                    } else {
                        quickReply = turn
                    }
                case .picks, .records, .track: break
                }
                if role.output != .text || input.inChat { quickReply = nil }
                if input.inChat, draft == instruction { draft = "" }
            } catch {
                selectionMessage = current.cancelled ? "已取消调用。" : error.localizedDescription
            }
        }
    }

    private func recommend(_ role: AgentPreset, browser: BrowserModel, input: Input, instruction: String,
                           date: String, executable: URL?) {
        let index = browser.index
        let recent = browser.recent
        let selection = agentPreferences.choice(role)
        let current = ProcessingRun()
        run = current
        recommending = true
        candidateNotice = nil
        if index != nil { defaults.set(localDay(.now), forKey: attemptKey) }
        Task {
            defer { run = nil; recommending = false }
            do {
                guard let index else { throw FacetError("正在准备索引，请稍后重试。") }
                let budget = minutes
                let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
                let wish = text.isEmpty ? nil : text
                let automatic = if case .automatic = input { true } else { false }
                let recommendation = try await Task.detached(priority: .userInitiated) {
                    try Learning.recommend(index, minutes: budget, day: date, wish: wish, automatic: automatic,
                                           recent: recent, using: current, selection: selection,
                                           preset: role, executable: executable)
                }.value
                guard !current.cancelled else { throw CancellationError() }
                guard let recommendation else { refreshStudy(browser); return }
                guard !recommendation.isEmpty else { throw FacetError("本次没有合适的推荐，已保留原候选。") }
                let now = Date()
                guard date >= localDay(now), let latest = browser.index else {
                    throw FacetError("日期或索引已变化，请重新推荐。")
                }
                guard let result = try Learning.save(recommendation, in: latest, at: now, minutes: minutes) else {
                    refreshStudy(browser)
                    return
                }
                guard result.count > 0 else { throw FacetError("推荐已过期或重复，已保留原候选。") }
                if case .topic = input, wish == self.wish.trimmingCharacters(in: .whitespacesAndNewlines) { self.wish = "" }
                refreshStudy(browser)
                var notice = date > localDay(now) ? "已安排 \(result.count) 项，明天进入候选区。" : ""
                if result.missing > 0 { notice += "已跳过 \(result.missing) 项重复、无效或超量的推荐。" }
                candidateNotice = notice.isEmpty ? nil : notice
                if input.inChat, draft == instruction { draft = "" }
            } catch {
                candidateNotice = current.cancelled ? "已取消推荐，原候选已保留。" : error.localizedDescription
            }
        }
    }

    func proposeReminders(_ advice: ReminderAdvice, day: String, inChat: Bool = true) throws {
        try advice.validate()
        if advice.reminders.isEmpty {
            if proposal?.inChat == inChat { proposal = nil }
            selectionMessage = "没有建议新增的待办。"
        } else {
            proposal = (.reminders(ReminderProposal(advice.reminders, day: day)), inChat)
        }
    }

    func confirmPending(browser: BrowserModel, addReminders: @MainActor ([String]) throws -> Void = Agenda.addReminders) {
        guard !busy, let pending else { return }
        do {
            switch pending {
            case let .study(advice, day):
                guard day == localDay(.now) else { throw FacetError("日期已过，请重新规划。") }
                try updateStudy(browser.index) { try $0.confirm(advice) }
                selectionMessage = "已保存自测题和重点。"
            case .reminders(let reminders):
                guard reminders.day == localDay(.now) else { throw FacetError("日期已过，请重新规划。") }
                let titles = reminders.chosen
                guard !titles.isEmpty else { return }
                try addReminders(titles)
                selectionMessage = "已添加 \(titles.count) 条提醒事项。"
            }
            proposal = nil
        } catch { selectionMessage = error.localizedDescription }
    }
}

extension TodayModel {
    private func changeTracks(_ browser: BrowserModel, _ change: (inout [Track]) throws -> Void) -> String? {
        let index = browser.index
        defer { if let index { refreshLearning(index) } }
        do {
            guard let index else { throw FacetError("正在准备索引，请稍后重试。") }
            var tracks = try index.workspace.tracks()
            try change(&tracks)
            try index.workspace.saveTracks(tracks)
            return nil
        } catch {
            let message = error.localizedDescription
            browser.message = message
            return message
        }
    }

    @discardableResult
    func createTrack(_ text: String, browser: BrowserModel, executable: URL? = nil) -> Bool {
        let goal = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return false }
        let track = Track(goal: goal)
        guard changeTracks(browser, { $0.append(track) }) == nil else { return false }
        startResearch(track.id, browser: browser, executable: executable)
        return true
    }

    @discardableResult
    private func updateTrack(_ id: UUID, browser: BrowserModel, undo: String? = nil,
                             _ change: (inout Track) throws -> Void) -> String? {
        var previous: Track?
        if let error = changeTracks(browser, { tracks in
            guard let i = tracks.firstIndex(where: { $0.id == id }) else { throw FacetError("找不到这条主线。") }
            previous = tracks[i]
            try change(&tracks[i])
        }) { return error }
        if let undo, let previous {
            browser.notice = .init(text: undo, action: ("撤销", { [weak self, weak browser] in
                guard let self, let browser else { return }
                if updateTrack(id, browser: browser, { $0 = previous }) == nil { browser.message = "已撤销" }
            }))
        }
        return nil
    }

    func editTrack(_ id: UUID, title: String, goal: String, browser: BrowserModel) -> Bool {
        updateTrack(id, browser: browser) {
            $0.title = title
            $0.goal = goal
        } == nil
    }

    func endTrack(_ id: UUID, browser: BrowserModel) {
        if updateTrack(id, browser: browser, undo: "已结束主线", { $0.ended = .now }) == nil {
            stopResearch(id)
        }
    }

    func restoreTrack(_ id: UUID, browser: BrowserModel) {
        updateTrack(id, browser: browser) { $0.ended = nil }
    }

    func removeTopic(_ title: String, from id: UUID, browser: BrowserModel) {
        updateTrack(id, browser: browser, undo: "已移除方向「\(title)」") {
            $0.topics.removeAll { $0.title == title }
        }
    }

    func stopResearch(_ id: UUID? = nil) {
        researchQueue.removeAll { id == nil || $0.id == id }
        if id == nil || research?.id == id { research?.run.cancel() }
    }

    func startResearch(_ id: UUID, browser: BrowserModel, executable: URL? = nil) {
        researchErrors[id] = nil
        stopResearch(id)
        researchQueue.append((id, executable))
        if research == nil { researchNext(browser, succeeded: false) }
    }

    private func researchNext(_ browser: BrowserModel, succeeded: Bool) {
        guard !researchQueue.isEmpty else {
            if succeeded { recommendAfterResearch = true }
            return
        }
        let (id, executable) = researchQueue.removeFirst()
        let run = ProcessingRun()
        research = (id, run)
        let selection = agentPreferences.choice(presets.first { $0.id == "track" })
        Task {
            var saved = false
            defer {
                research = nil
                researchNext(browser, succeeded: succeeded || saved)
            }
            guard let index = browser.index else { researchErrors[id] = "索引尚未就绪。"; return }
            do {
                let study = try Learning(index, minutes: minutes, preview: false)
                guard !run.cancelled, let track = study.activeTracks.first(where: { $0.id == id }) else { return }
                let result = try await Task.detached(priority: .utility) {
                    try index.workspace.research(track, study: study, using: run, selection: selection,
                                                 executable: executable)
                }.value
                guard !run.cancelled else { return }
                let error = updateTrack(id, browser: browser) { current in
                    guard current.ended == nil else { throw FacetError("主线已结束。") }
                    if current.title == track.title && track.hasDefaultTitle { current.title = result.title }
                    current.summary = result.summary
                    current.topics = result.topics
                    current.sources = result.sources
                    current.researched = result.researched
                }
                if let error { researchErrors[id] = error }
                else { saved = true }
            } catch {
                if !run.cancelled { researchErrors[id] = error.localizedDescription }
                if let index = browser.index { refreshLearning(index) }
            }
        }
    }
}
