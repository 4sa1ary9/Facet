import FacetCore
import SwiftUI

struct LearningOverview: View {
    let study: Learning
    let browser: BrowserModel
    let compact: Bool
    @State private var showingHistory = false
    @State private var selected: String?
    @Environment(\.calendar) private var calendar
    @Environment(\.colorScheme) private var scheme
    private var themes = ThemeChoice()

    var body: some View {
        let data = study.overview(calendar: calendar)
        let count = data.days.last?.count ?? 0
        let peak = data.due.map(\.count).max() ?? 0
        let summary = "今天已学 \(study.spent) 分钟，预算 \(study.budget) 分钟，完成 \(count) 项。近 7 天学习 \(data.recentDays) 天。今天到期 \(data.due[0].count) 项，含逾期 \(data.overdue) 项。"
        let progress = HStack(spacing: 12) {
            ZStack {
                Circle().stroke(.primary.opacity(0.1), lineWidth: 6)
                Circle().trim(from: 0, to: min(1, CGFloat(study.spent) / CGFloat(max(1, study.budget))))
                    .stroke(themes.active.palette.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }.frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 5) {
                Text("\(study.spent) / \(study.budget) 分钟").interfaceFont(.headline)
                Text("完成 \(count) 项").foregroundStyle(.secondary)
            }.monospacedDigit().lineLimit(1)
        }
        .fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(summary)
        HStack(spacing: 16) {
            if compact {
                Button { showingHistory = true } label: { progress }
                    .buttonStyle(.plain).help("全部记录").accessibilityHint("查看全部记录")
            } else {
                progress
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("近 7 天学习 \(data.recentDays) 天").foregroundStyle(.secondary).monospacedDigit()
                        Spacer(minLength: 4)
                        historyButton
                    }
                    heatmap(data.days)
                }
                if peak > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("未来 7 天到期").foregroundStyle(.secondary)
                        HStack(alignment: .bottom, spacing: 0) {
                            ForEach(data.due) { item in
                                let isToday = item.id == study.day
                                let total = isToday ? "今天 · \(item.count) 项（含逾期 \(data.overdue) 项）" : "\(dateLabel(item.date)) · \(item.count) 项"
                                let label = total + "\n知识点 \(item.count - item.highlights) 项 · 划线 \(item.highlights) 条"
                                let height = item.count == 0 ? 2 : max(4, 48 * sqrt(Double(item.count) / Double(peak)))
                                VStack(spacing: 2) {
                                    if item.count > 0 { Text("\(item.count)").monospacedDigit().fixedSize() }
                                    UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                                        .fill(item.count == 0 ? Color.gray.opacity(0.35)
                                              : themes.active.palette.accent.opacity(isToday ? 1 : 0.55))
                                        .frame(width: 8, height: height)
                                    Text(isToday ? "今" : weekday(item.date)).fontWeight(isToday ? .semibold : .regular)
                                        .foregroundStyle(isToday ? .primary : .secondary).padding(.top, 2)
                                }
                                .interfaceFont(.caption2)
                                .frame(width: 20, height: 82, alignment: .bottom).contentShape(Rectangle())
                                .help(label).accessibilityElement().accessibilityLabel(label)
                            }
                        }
                    }.fixedSize()
                }
            }
        }
        .frame(height: compact ? 48 : 108)
        .interfaceFont(.callout)
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $showingHistory) { HistorySheet(study: study, browser: browser) }
    }

    private var historyButton: some View {
        Button("全部记录") { showingHistory = true }.buttonStyle(.borderless).fixedSize()
    }

    private func dateLabel(_ date: Date) -> String {
        date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month(.defaultDigits).day())
    }

    private func weekday(_ date: Date) -> String {
        ["日", "一", "二", "三", "四", "五", "六"][calendar.component(.weekday, from: date) - 1]
    }

    private func heatmap(_ days: [Learning.Day]) -> some View {
        GeometryReader { proxy in
            let weeks = min(26, max(12, Int((proxy.size.width + 2) / 12)))
            let start = (26 - weeks) * 7
            HStack(alignment: .top, spacing: 2) {
                ForEach(0..<weeks, id: \.self) { week in
                    let offset = start + week * 7
                    VStack(spacing: 2) {
                        ForEach(days[offset..<min(days.count, offset + 7)]) { item in
                            cell(item)
                        }
                    }
                }
            }
        }.frame(height: 82)
    }

    private func cell(_ item: Learning.Day) -> some View {
        let label = "\(dateLabel(item.date)) · 完成 \(item.count) 项"
        let accent = themes.active.palette.accent
        let opacity = scheme == .dark ? [0, 0.30, 0.51, 0.74, 1.0] : [0, 0.24, 0.48, 0.73, 1.0]
        let color = item.count == 0 ? Color.gray.opacity(0.18) : accent.opacity(opacity[item.level])
        let square = RoundedRectangle(cornerRadius: 2).fill(color)
            .overlay {
                if item.id == study.day { RoundedRectangle(cornerRadius: 2).stroke(.primary, lineWidth: 1) }
            }
            .frame(width: 10, height: 10)
        return Group {
            if item.count > 0 {
                Button { selected = item.id } label: { square }.buttonStyle(.plain)
            } else {
                square.accessibilityElement()
            }
        }
        .help(label).accessibilityLabel(label)
        .popover(isPresented: Binding(get: { selected == item.id }, set: { if !$0 { selected = nil } })) {
            VStack(alignment: .leading, spacing: 10) {
                Text(label).interfaceFont(.headline)
                ScrollView { CompletedRows(study: study, browser: browser, date: item.id) { selected = nil } }
                    .frame(maxHeight: 290).fixedSize(horizontal: false, vertical: true)
            }.padding().frame(width: 320, alignment: .leading)
        }
    }
}

struct CompletedRows: View {
    let study: Learning
    let browser: BrowserModel
    let date: String
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(study.completed(on: date), id: \.self) { item in
                switch item {
                case .highlights(let count): Text("划线复习 · \(count) 条")
                case .reading(let file):
                    if let path = study.plan.targets[file] {
                        HStack {
                            link(path, point: nil)
                            if let session = study.plan.session(on: date, file: file) {
                                if session.action == .progress {
                                    Text(session.minutes.map { "读了一部分 · \($0) 分钟" } ?? "读了一部分")
                                } else if let minutes = session.actualMinutes { Text("\(minutes) 分钟") }
                            }
                        }
                    } else { Text(file + " · 暂未找到") }
                case .point(let id):
                    if let point = study.points[id] {
                        HStack {
                            link(point.path, point: point)
                            if point.block == nil, let minutes = study.actualMinutes(on: date, path: point.path) {
                                Text("\(minutes) 分钟")
                            }
                        }
                    } else { Text(id + " · 暂未找到") }
                }
            }
        }
        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func link(_ path: String, point: StudyPoint?) -> some View {
        Button {
            close()
            browser.resume(path, line: point?.line)
        } label: {
            Text(study.link(path, point: point).title).multilineTextAlignment(.leading)
        }.buttonStyle(.borderless).foregroundStyle(.tint).help(path)
    }
}

private struct HistorySheet: View {
    let study: Learning
    let browser: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DefaultsKey.historyDays) private var historyDays = 0
    @State private var showAll = false

    var body: some View {
        let dates = study.recordedDays
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("学习记录 · \(dates.count) 天").interfaceFont(.title3).fontWeight(.semibold)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if dates.isEmpty {
                        Text("读完文章、学完知识点或完成复习后，记录会显示在这里。").foregroundStyle(.secondary)
                    }
                    ForEach(dates.prefix(showAll || historyDays == 0 ? dates.count : historyDays), id: \.self) { date in
                        Text(date).interfaceFont(.headline)
                        CompletedRows(study: study, browser: browser, date: date) { dismiss() }
                        Divider()
                    }
                    if !showAll && historyDays > 0 && dates.count > historyDays {
                        Button("显示更早的记录") { showAll = true }.buttonStyle(.borderless)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(20).frame(width: 520, height: 480).controlStyles()
    }
}
