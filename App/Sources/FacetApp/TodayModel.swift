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

    func choice(_ preset: AgentPreset?) -> (agent: RecordAgent, model: String) {
        let backend = agent ?? preset?.agent ?? .claude
        let model = models[backend.rawValue] ?? ""
        return (backend, model.isEmpty && backend == preset?.agent ? preset?.model ?? "" : model)
    }
}

@Observable @MainActor
final class TodayModel {
    let root: URL
    private let defaults: UserDefaults
    private let slotsURL: URL

    init(root: URL = URL(expandingTildeIn: ProcessInfo.processInfo.environment["FACET_WORKSPACE"] ?? Workspace.defaultPath),
         defaults: UserDefaults = .standard,
         slotsURL: URL = URL.applicationSupportDirectory.appendingPathComponent("Clewline/slots.json")) {
        self.slotsURL = slotsURL
        self.root = root
        self.defaults = defaults
        minutes = defaults.object(forKey: "studyMinutes") as? Int ?? Learning.defaultMinutes
        agentPreferences = AgentPreferences(agent: defaults.string(forKey: "agent").flatMap(RecordAgent.init),
            models: defaults.dictionary(forKey: "agentModels") as? [String: String] ?? [:])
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
            if oldValue.choice(preset) != agentPreferences.choice(preset) { newChat() }
            if oldValue.choice(recordsPreset).agent != agentPreferences.choice(recordsPreset).agent { refresh() }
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
                let (agent, _) = agentPreferences.choice(recordsPreset)
                let (snapshot, slots) = try await Task.detached(priority: .utility) { [root, slotsURL] in
                    var inbox = try Workspace(root).inbox(agent: agent)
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
        let (agent, model) = agentPreferences.choice(recordsPreset)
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
                    let hints = try current.process(Workspace(root), agent: agent, model: model,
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
                     _ change: (Learning) throws -> Void) -> String? {
        let previous = lastStudy?.at
        var failure: String?
        let text: String
        do {
            try updateStudy(browser.index, name: undoable ? name() : nil, change)
            text = studyError.map { "无法刷新学习记录。" + $0 } ?? "已" + name()
        } catch {
            text = error.localizedDescription
            failure = text
            if lastStudy?.at == previous {
                browser.message = text
                return text
            }
        }
        guard let action = lastStudy, action.at != previous else {
            if !undoable || studyError != nil { browser.message = text }
            return nil
        }
        browser.notice = .init(text: text, action: ("撤销", { [weak self, weak browser] in
            guard let self, let browser, lastStudy?.at == action.at else { return }
            undoStudy(browser)
        }))
        return failure ?? studyError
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
        let error = updateStudy(browser, grade == nil ? "完成 \(title)" : "为 \(title) 评分") { current in
            if let grade {
                guard let point = task.point, current.containsReview(point), review?.current?.id != task.id || review?.day == current.day
                else { throw FacetError("复习任务已变化。") }
                try current.rate(task.id, grade: grade)
            } else {
                guard let latest = current.today.first(where: { $0.matchesAssignment(task) }),
                      latest.point?.due == nil else { throw FacetError("待办已变化，请重新确认。") }
                let request = try current.material(task.path, finish: true, pointID: task.point?.id)
                try current.confirm(request, chosen: request.preselected)
            }
        }
        guard error == nil else { return }
        if let grade, let session = review, session.current?.id == task.id,
           let at = lastStudy?.at, let due = learning?.points[task.id]?.due {
            review?.scores.append(.init(position: session.position, at: at, grade: grade, due: due))
            review?.advance()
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
        let (backend, model) = agentPreferences.choice(preset)
        return "lastSession:\(root.path):\(presetID):\(backend.rawValue):\(model)"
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
        if role.output == .study { refreshStudy(browser) }
        let index = browser.index
        let learning = self.learning
        if role.output == .study && learning == nil {
            selectionMessage = studyError ?? "正在准备索引，请稍后重试。"
            return
        }
        let (agent, model) = agentPreferences.choice(role)
        let current = ProcessingRun()
        let (instruction, context, next) = switch input {
        case .quick, .automatic: ("", "", false)
        case .draft(let attachment): (draft, role.output == .text ? attachment : "", false)
        case .topic(let topic, let tomorrow): (topic, "", tomorrow)
        }
        let date = next ? localDay(Calendar.current.date(byAdding: .day, value: 1, to: .now)!) : localDay(.now)
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = (text.isEmpty ? role.name : text) + context
        let origin = browser.isNote ? browser.path : nil
        let recent = browser.recent
        // 只有侧栏对话续接会话。控制台的快捷操作独立发起，不切换预设。
        let key = input.inChat && role.output == .text ? sessionKey : nil
        let previous = key == nil ? nil : session
        run = current
        recommending = role.output == .picks
        if recommending {
            candidateNotice = nil
            if index != nil { defaults.set(localDay(.now), forKey: attemptKey) }
        } else { selectionMessage = "\(agent.name) · \(role.name)…" }
        Task {
            defer { run = nil; recommending = false }
            do {
                if role.output == .picks {
                    guard let index else { throw FacetError("正在准备索引，请稍后重试。") }
                    let budget = minutes
                    let wish = text.isEmpty ? nil : text
                    let automatic = if case .automatic = input { true } else { false }
                    let selection = try await Task.detached(priority: .userInitiated) { () -> (accepted: [ReadingPlan.Pick], skipped: [String])? in
                        let preview = try Learning.recommendationPreview(index, minutes: budget, searchTracks: wish == nil)
                        if automatic && preview.recommendedToday { return nil }
                        let plan = preview.plan
                        let picks = try plan.suggest(using: current, agent: agent, recent: recent, wish: wish, day: date,
                                                     preview: preview, model: model, preset: role, executable: executable)
                        return plan.selection(picks, day: date, preview: preview, wish: wish)
                    }.value
                    guard !current.cancelled else { throw CancellationError() }
                    guard let (picks, skipped) = selection else { refreshStudy(browser); return }
                    guard !picks.isEmpty else { throw FacetError("本次没有合适的推荐，已保留原候选。") }
                    guard date >= localDay(.now), let latest = browser.index else {
                        throw FacetError("日期或索引已变化，请重新推荐。")
                    }
                    // 等待 Agent 时可以继续学习。写入前再按当前路径和进度校验一次。
                    let preview = try Learning.recommendationPreview(latest, minutes: minutes,
                                                                     including: Set(picks.compactMap(\.candidateID)), searchTracks: false)
                    if automatic && preview.recommendedToday { refreshStudy(browser); return }
                    var plan = preview.plan
                    let result = try plan.add(picks, day: date, wish: wish, preview: preview)
                    guard result.count > 0 else { throw FacetError("推荐已过期或重复，已保留原候选。") }
                    if case .topic = input, wish == self.wish.trimmingCharacters(in: .whitespacesAndNewlines) { self.wish = "" }
                    refreshStudy(browser)
                    let missing = picks.count + skipped.count - result.count
                    var notice = date > preview.day ? "已安排 \(result.count) 项，明天进入候选区。" : ""
                    if missing > 0 { notice += "已跳过 \(missing) 项重复、无效或超量的推荐。" }
                    candidateNotice = notice.isEmpty ? nil : notice
                } else {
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
                        return try current.ask(agent, workspace: root, preset: role, prompt: prompt, model: model,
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
                }
                if role.output != .picks && (role.output != .text || input.inChat) { quickReply = nil }
                if input.inChat, draft == instruction { draft = "" }
            } catch {
                if recommending {
                    candidateNotice = current.cancelled ? "已取消推荐，原候选已保留。" : error.localizedDescription
                } else {
                    selectionMessage = current.cancelled ? "已取消调用。" : error.localizedDescription
                }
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
    @discardableResult
    private func changeTracks(_ browser: BrowserModel, _ change: (inout [Track]) throws -> Void) -> Bool {
        guard let index = browser.index else { browser.message = "正在准备索引，请稍后重试。"; return false }
        defer { refreshLearning(index) }
        do {
            var tracks = try index.workspace.tracks()
            try change(&tracks)
            try index.workspace.saveTracks(tracks)
            return true
        } catch {
            browser.message = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func createTrack(_ text: String, browser: BrowserModel, executable: URL? = nil) -> Bool {
        let goal = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return false }
        let track = Track(goal: goal)
        guard changeTracks(browser, { $0.append(track) }) else { return false }
        startResearch(track.id, browser: browser, executable: executable)
        return true
    }

    @discardableResult
    private func updateTrack(_ id: UUID, browser: BrowserModel, undo: String? = nil,
                             _ change: (inout Track) throws -> Void) -> Bool {
        var previous: Track?
        guard changeTracks(browser, { tracks in
            guard let i = tracks.firstIndex(where: { $0.id == id }) else { throw FacetError("找不到这条主线。") }
            previous = tracks[i]
            try change(&tracks[i])
        }) else { return false }
        if let undo, let previous {
            browser.notice = .init(text: undo, action: ("撤销", { [weak self, weak browser] in
                guard let self, let browser else { return }
                if updateTrack(id, browser: browser, { $0 = previous }) { browser.message = "已撤销" }
            }))
        }
        return true
    }

    func editTrack(_ id: UUID, title: String, goal: String, browser: BrowserModel) -> Bool {
        updateTrack(id, browser: browser) {
            $0.title = title
            $0.goal = goal
        }
    }

    func endTrack(_ id: UUID, browser: BrowserModel) {
        if updateTrack(id, browser: browser, undo: "已结束主线", { $0.ended = .now }) {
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
        let (agent, model) = agentPreferences.choice(presets.first { $0.id == "track" })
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
                    try index.workspace.research(track, study: study, using: run, agent: agent,
                                                 model: model, executable: executable)
                }.value
                guard !run.cancelled else { return }
                saved = updateTrack(id, browser: browser) { current in
                    guard current.ended == nil else { throw FacetError("主线已结束。") }
                    if current.title == track.title && track.hasDefaultTitle { current.title = result.title }
                    current.summary = result.summary
                    current.topics = result.topics
                    current.sources = result.sources
                    current.researched = result.researched
                }
                if !saved { researchErrors[id] = browser.message }
            } catch {
                if !run.cancelled { researchErrors[id] = error.localizedDescription }
                if let index = browser.index { refreshLearning(index) }
            }
        }
    }
}
