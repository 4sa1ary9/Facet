import FacetCore
import SwiftUI

struct TrackSection: View {
    let study: Learning
    let model: TodayModel
    let browser: BrowserModel
    @State private var creating = false
    @State private var goal = ""
    @FocusState private var enteringGoal: Bool

    var body: some View {
        let ended = study.tracks.filter { $0.ended != nil }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("主线").interfaceFont(.headline)
                Spacer()
                Button("新建主线") {
                    creating = true
                    enteringGoal = true
                }.fixedSize()
                if !ended.isEmpty {
                    Menu("主线操作", systemImage: "ellipsis.circle") {
                        Menu("恢复已结束的主线") {
                            ForEach(ended) { track in
                                Button(track.title) { model.restoreTrack(track.id, browser: browser) }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton).labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                }
            }
            if creating {
                HStack {
                    TextField("例如：两个月内找到 Agent 应用开发岗", text: $goal)
                        .textFieldStyle(.roundedBorder).focused($enteringGoal).onSubmit(create)
                    Button("开始", action: create).fixedSize()
                        .disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("关闭", systemImage: "xmark") { creating = false }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help("关闭")
                }
            } else if study.activeTracks.isEmpty {
                Text("写下近期目标，Agent 会调研并拆成方向，之后每天按它推荐。")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
            ForEach(study.activeTracks) { track in
                if track.id != study.activeTracks.first?.id { Divider() }
                TrackRow(track: track, study: study, model: model, browser: browser)
            }
        }
    }

    private func create() {
        guard !browser.composingText, model.createTrack(goal, browser: browser) else { return }
        goal = ""
        creating = false
    }
}

private struct TrackRow: View {
    let track: Track
    let study: Learning
    let model: TodayModel
    let browser: BrowserModel
    @State private var expanded = false
    @State private var editing = false

    private var counts: String {
        let learned = study.learnedCount(track.id)
        let today = study.today.count { study.placement(of: $0)?.track == track.id }
        let candidates = study.candidates.count { study.placement(of: $0)?.track == track.id }
        var parts = [String]()
        if learned > 0 { parts.append("已学 \(learned) 项") }
        if today > 0 { parts.append("今日待办 \(today) 项") }
        if candidates > 0 { parts.append("候选 \(candidates) 项") }
        return parts.isEmpty ? "暂无候选" : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .interfaceFont(.caption).foregroundStyle(.secondary).frame(width: 12)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: track.title).fontWeight(.medium).lineLimit(1).help(track.title)
                            Text(counts).interfaceFont(.callout).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(expanded ? "已展开" : "已收起")
                status.fixedSize()
                Menu("主线操作", systemImage: "ellipsis.circle") {
                    Button("编辑…") { editing = true }
                    Button("重新调研") { model.startResearch(track.id, browser: browser) }
                        .disabled(model.research?.id == track.id || queued)
                    Button("结束主线") { model.endTrack(track.id, browser: browser) }
                }
                .menuStyle(.borderlessButton).labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                .popover(isPresented: $editing) { TrackEditor(track: track, model: model, browser: browser) }
            }
            if let error = model.researchErrors[track.id] {
                Text(error).interfaceFont(.callout).foregroundStyle(.secondary).textSelection(.enabled).padding(.leading, 18)
            }
            if expanded { details }
        }
    }

    private var queued: Bool { model.researchQueue.contains { $0.id == track.id } }

    @ViewBuilder private var status: some View {
        if let research = model.research, research.id == track.id {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).accessibilityLabel("正在调研")
                Text(research.run.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                Button("停止") { model.stopResearch(track.id) }
            }
        } else if queued {
            HStack(spacing: 6) {
                Text("等待调研").interfaceFont(.callout).foregroundStyle(.secondary)
                Button("停止") { model.stopResearch(track.id) }
            }
        } else if track.researched == nil || model.researchErrors[track.id] != nil {
            Button("开始调研") { model.startResearch(track.id, browser: browser) }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: track.goal).textSelection(.enabled)
            if let summary = track.summary { Text(verbatim: summary).textSelection(.enabled) }
            ForEach(track.topics, id: \.title) { topic in
                let count = study.learnedTitles(track.id, topic: topic.title).count
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: topic.title).fontWeight(.medium)
                        Text(verbatim: topic.detail).interfaceFont(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if let gap = topic.gap, !study.hasRecommendation(track.id, topic: topic.title) {
                        Text("缺少笔记").foregroundStyle(.secondary).fixedSize().help(gap)
                        Button("复制补充需求", systemImage: "doc.on.doc") {
                            let text = ([topic.title, gap] + track.sources.map(\.url)).joined(separator: "\n")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            browser.message = "已复制补充需求"
                        }.labelStyle(.iconOnly).buttonStyle(.borderless).help("复制补充需求")
                    } else {
                        Text(count > 0 ? "已学 \(count) 项" : "未开始").foregroundStyle(.secondary).fixedSize()
                    }
                }
                .contentShape(Rectangle()).help(topic.detail)
                .contextMenu {
                    Button("移除方向") { model.removeTopic(topic.title, from: track.id, browser: browser) }
                }
            }
            ForEach(track.sources.indices, id: \.self) { i in
                let source = track.sources[i]
                if let link = source.link {
                    Link(destination: link) { Text(verbatim: source.title).multilineTextAlignment(.leading) }.help(source.url)
                }
            }
        }
        .interfaceFont(.callout).padding(.leading, 18).fixedSize(horizontal: false, vertical: true)
    }
}

private struct TrackEditor: View {
    let track: Track
    let model: TodayModel
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var goal: String

    init(track: Track, model: TodayModel, browser: BrowserModel) {
        self.track = track
        self.model = model
        self.browser = browser
        _title = State(initialValue: track.title)
        _goal = State(initialValue: track.goal)
    }

    var body: some View {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        func save(research: Bool) {
            guard !browser.composingText, model.editTrack(track.id, title: name, goal: target, browser: browser) else { return }
            dismiss()
            if research { model.startResearch(track.id, browser: browser) }
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("编辑主线").interfaceFont(.headline)
            LabeledContent("名称") { TextField("名称", text: $title) }
            LabeledContent("目标") { TextField("目标", text: $goal, axis: .vertical).lineLimit(2...6) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Group {
                    Button("保存") { save(research: false) }.keyboardShortcut(.defaultAction)
                    Button("保存并重新调研") { save(research: true) }
                }.disabled(name.isEmpty || target.isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(16).frame(width: 320)
    }
}
