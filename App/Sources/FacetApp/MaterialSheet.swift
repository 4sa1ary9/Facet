import FacetCore
import SwiftUI

struct MaterialSheet: View {
    let request: MaterialRequest
    let model: TodayModel
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var chosen = Set<String>()
    @State private var duration = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.finish ? (request.pointID == nil ? "读完并确认知识点" : "确认学过的知识点") : "设为参考资料").interfaceFont(.title3).bold()
            Text(verbatim: browser.notes[request.id]?.title ?? request.id).interfaceFont(.headline).lineLimit(2).help(request.id)
            if request.finish && request.pointID == nil {
                Text("只勾选这次确实学会的知识点。已加入今日待办的其他任务请分别完成。").interfaceFont(.callout).foregroundStyle(.secondary)
            } else if !request.finish {
                Text("学到所选知识点时，可从「参考资料」打开这篇笔记。不会加入候选或待办。")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
            TextField("在全部知识点中搜索标题、库或路径", text: $search).inputField()
            if let study = model.learning {
                let points = study.points.values.filter { point in
                    if request.finish && (point.due != nil || request.separate.contains(point.id)) { return false }
                    if !request.finish && point.path == request.id && point.block == nil && !request.initial.contains(point.id) { return false }
                    if search.isEmpty { return request.suggested.contains(point.id) || chosen.contains(point.id) }
                    return (point.title + point.path).localizedCaseInsensitiveContains(search)
                }.sorted { (request.initial.contains($0.id) ? 0 : 1, $0.id) < (request.initial.contains($1.id) ? 0 : 1, $1.id) }
                List(points) { point in
                    Toggle(isOn: Binding(get: { chosen.contains(point.id) }, set: { enabled in
                        if enabled { chosen.insert(point.id) } else { chosen.remove(point.id) }
                    })) {
                        VStack(alignment: .leading) {
                            HStack {
                                Text(verbatim: point.title).interfaceFont(.body).lineLimit(1)
                                StudyTag(path: point.path, point: point, browser: browser)
                            }
                            Text(point.path).interfaceFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.overlay {
                    if points.isEmpty {
                        Text(search.isEmpty ? "没有直接相关的知识点，可搜索其他内容。" : "没有匹配的知识点")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if request.canRecordTime {
                HStack {
                    Text("本次用时")
                    TextField("选填", text: $duration).inputField().frame(width: 64)
                        .accessibilityLabel("本次用时，分钟，选填")
                    Text("分钟")
                    Text("用于估算以后同类任务的时间").interfaceFont(.callout).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Text("已选 \(chosen.count) 项").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.finish && request.pointID == nil && chosen.isEmpty ? "只记录读完" : "确认", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 480, height: 480).padding().controlStyles()
        .onAppear { chosen = request.preselected }
    }

    private func save() {
        let input = duration.trimmingCharacters(in: .whitespacesAndNewlines)
        let minutes = Int(input)
        guard input.isEmpty || minutes != nil else { error = "请填写整数分钟，或留空。"; return }
        let title = request.pointID.flatMap { model.learning?.points[$0]?.title } ?? browser.notes[request.id]?.title ?? request.id
        error = model.updateStudy(browser, request.finish ? "完成 \(title)" : "更新参考资料", undoable: request.finish) {
            try $0.confirm(request, chosen: chosen, actualMinutes: minutes)
        }.error?.localizedDescription
        if error == nil { dismiss() }
    }
}
