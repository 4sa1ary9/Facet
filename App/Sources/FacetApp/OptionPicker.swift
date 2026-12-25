import SwiftUI

struct OptionPicker<Value: Hashable>: View {
    private let label: String
    @Binding private var selection: Value
    private let options: [(value: Value, title: String)]

    init(_ label: String, selection: Binding<Value>, options: [(value: Value, title: String)]) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        let current = options.first { $0.value == selection }?.title ?? ""
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { Text(verbatim: $0.title).tag($0.value) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            Text(verbatim: current)
        }
        .optionMenu().accessibilityLabel(label).accessibilityValue(current)
    }
}

extension View {
    // 系统弹出按钮在窗口激活时用整块强调色画箭头，与界面的灰阶控件不搭，改用自绘外观。
    func optionMenu() -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(OptionButtonStyle())
    }

    func optionField(_ opacity: Double = 0.05) -> some View {
        modifier(OptionField(opacity: opacity))
    }
}

struct OptionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { OptionLabel(configuration: configuration) }
}

private struct OptionLabel: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            configuration.label.lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary).opacity(enabled ? 1 : 0.5).accessibilityHidden(true)
        }
        .optionField(!enabled ? 0.03 : configuration.isPressed ? 0.12 : hovered ? 0.085 : 0.05)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .onHover { hovered = $0 }
    }
}

private struct OptionField: ViewModifier {
    @Environment(\.controlSize) private var size
    let opacity: Double

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        content
            .padding(.horizontal, 9).frame(height: size == .small ? 22 : 26)
            .background(.primary.opacity(opacity), in: shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.08)) }
            .contentShape([.interaction, .focusEffect], shape)
    }
}
