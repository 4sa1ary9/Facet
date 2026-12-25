import FacetCore
import SwiftUI

struct DecisionView: View {
    let record: Record
    let model: TodayModel
    @Environment(\.dismiss) private var dismiss
    @State private var updating = false
    @State private var picking = false
    @State private var conclusion = ""
    @State private var reason = ""
    @State private var schedule = false
    @State private var next = Calendar.current.date(byAdding: .day, value: 1, to: .now)!
    @State private var error: String?

    var body: some View {
        let state = model.inbox.reviews[record.path]
        VStack(alignment: .leading, spacing: 16) {
            Text(Copy.review).interfaceFont(.headline)
            let fields = VStack(alignment: .leading, spacing: 12) {
                field(Copy.options, record["options"])
                field(Copy.conclusion, state?.conclusion ?? record.title)
                field(Copy.reason, state?.reason ?? record["reason"])
                field(Copy.body, record.body.trimmingCharacters(in: .whitespacesAndNewlines))
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            ViewThatFits(in: .vertical) { fields; ScrollView { fields } }.frame(maxHeight: 320)
            if let error { Text(error).foregroundStyle(.red) }
            Divider()
            if updating || picking {
                if updating {
                    labeled(Copy.conclusion) { TextField(Copy.newConclusion, text: $conclusion, axis: .vertical).lineLimit(1...3).inputField() }
                    labeled(Copy.reason) { TextField(Copy.newReason, text: $reason, axis: .vertical).lineLimit(2...4).inputField() }
                    Toggle(Copy.next, isOn: $schedule)
                }
                if picking || schedule {
                    DatePicker(Copy.reviewDate, selection: $next, in: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!...,
                               displayedComponents: .date)
                }
                HStack {
                    Spacer()
                    Button(Copy.cancel) { picking = false; updating = false }
                    Button(Copy.save) { save(picking || schedule ? next : nil) }
                        .disabled(updating && [conclusion, reason].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                HStack {
                    Button(Copy.close) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Menu(Copy.postpone) {
                        Button(Copy.tomorrow) { postpone(.day) }
                        Button(Copy.week) { postpone(.weekOfYear) }
                        Button(Copy.month) { postpone(.month) }
                        Button(Copy.date) { picking = true }
                    }.optionMenu().fixedSize()
                    Button(Copy.change) { updating = true }
                    Button(Copy.valid) { save(nil) }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(22).frame(width: 480).controlStyles()
    }

    private func labeled(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).interfaceFont(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder private func field(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).interfaceFont(.caption).foregroundStyle(.secondary)
                Text(value)
            }
        }
    }

    private func postpone(_ unit: Calendar.Component) {
        save(Calendar.current.date(byAdding: unit, value: 1, to: .now))
    }

    private func save(_ date: Date?) {
        do {
            try Workspace(model.root).review(record, conclusion: updating ? conclusion : nil,
                                             reason: updating ? reason : nil, next: date)
            model.refresh()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
