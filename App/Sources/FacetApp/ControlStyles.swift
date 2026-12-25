import SwiftUI

// 名称和数值与 Clewline 的 ControlStyles.swift 一致，改动时两边同步。
// 图标和操作用墨灰，进度、开关、新内容和笔记链接用低饱和的灰蓝。
extension ShapeStyle where Self == Color {
    static var ink: Color { Color(light: "#4A4D54", dark: "#B9BDC6") }
    static var accent: Color { Color(light: Color.accentHex.light, dark: Color.accentHex.dark) }
}

extension Color {
    static let accentHex = (light: "#4B7089", dark: "#7FAECB")

    fileprivate init(light: String, dark: String) {
        self.init(nsColor: NSColor(name: nil) {
            NSColor(hex: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }
}

// 系统控件在窗口激活时用整块强调色，与界面的灰阶不搭。全应用的按钮、选项和输入框改用这里的样式。
extension View {
    func controlStyles() -> some View {
        buttonStyle(.control).toggleStyle(CheckboxStyle())
    }

    func optionMenu() -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(ControlButtonStyle(menu: true))
    }

    func inputField() -> some View {
        textFieldStyle(.plain).modifier(InputField())
    }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: Self { QuietButtonStyle() }
}

// 图标按钮和文字操作平时没有底色，悬停时显示浅灰底。
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietLabel(configuration: configuration)
    }
}

private struct QuietLabel: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6).inset(by: -4)
        configuration.label
            .foregroundStyle(enabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .background(.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.12 : hovered ? 0.07 : 0), in: shape)
            .contentShape([.interaction, .focusEffect], shape)
            .onHover { hovered = $0 }
    }
}

extension ButtonStyle where Self == ControlButtonStyle {
    static var control: Self { ControlButtonStyle() }
    static var primaryControl: Self { ControlButtonStyle(primary: true) }
}

struct ControlButtonStyle: ButtonStyle {
    var primary = false
    var menu = false

    func makeBody(configuration: Configuration) -> some View {
        ControlLabel(configuration: configuration, primary: primary, menu: menu)
    }
}

private struct ControlLabel: View {
    let configuration: ButtonStyle.Configuration
    let primary: Bool
    let menu: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.keyboardShortcut) private var shortcut
    @State private var hovered = false

    var body: some View {
        let filled = enabled && (primary || shortcut == .defaultAction)
        let level = !enabled ? 0.03 : configuration.isPressed ? 0.12 : hovered ? 0.085 : 0.05
        HStack(spacing: 0) {
            configuration.label.lineLimit(menu ? 1 : nil).truncationMode(.middle)
            if menu {
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary).opacity(enabled ? 1 : 0.5).accessibilityHidden(true)
            }
        }
        .foregroundStyle(filled ? AnyShapeStyle(.background) : enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .modifier(ControlSurface(fill: AnyShapeStyle(.primary.opacity(filled ? 0.9 - level * 2 : level)),
                                 border: filled ? AnyShapeStyle(.clear) : nil))
        .onHover { hovered = $0 }
    }
}

struct ControlSurface: ViewModifier {
    var fill = AnyShapeStyle(.primary.opacity(0.05))
    var border: AnyShapeStyle?
    var inset: CGFloat?
    @Environment(\.controlSize) private var size

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        let (margin, height): (CGFloat, CGFloat) = switch size {
        case .mini, .small: (8, 22)
        case .large, .extraLarge: (14, 32)
        default: (9, 26)
        }
        content
            .padding(.horizontal, inset ?? margin).padding(.vertical, inset ?? 3).frame(minHeight: height)
            .background(fill, in: shape)
            .overlay { shape.strokeBorder(border ?? AnyShapeStyle(.primary.opacity(0.08))) }
            .contentShape([.interaction, .focusEffect], shape)
    }
}

private struct InputField: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused)
            .modifier(ControlSurface(border: focused ? AnyShapeStyle(.accent.opacity(0.7)) : nil))
            .onTapGesture { focused = true }
    }
}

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
            // 菜单项继承外层开关样式会丢失标题或重复显示勾选标记。
            ForEach(options, id: \.value) { option in
                Toggle(option.title, isOn: Binding(get: { selection == option.value }, set: { _ in selection = option.value }))
            }.toggleStyle(.automatic)
        } label: {
            Text(verbatim: current)
        }
        .optionMenu().accessibilityLabel(label).accessibilityValue(current)
    }
}

struct OptionSegments<Value: Hashable>: View {
    private let label: String
    @Binding private var selection: Value
    private let options: [(value: Value, title: String)]
    @Environment(\.colorScheme) private var scheme

    init(_ label: String, selection: Binding<Value>, options: [(value: Value, title: String)]) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                let thumb = RoundedRectangle(cornerRadius: 5)
                Button { selection = option.value } label: {
                    Text(verbatim: option.title).lineLimit(1).padding(.horizontal, 8)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 20)
                        .background {
                            if selected {
                                thumb.fill(scheme == .dark ? Color.white.opacity(0.16) : .white)
                                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.14), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape([.interaction, .focusEffect], thumb)
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .modifier(ControlSurface(inset: 3))
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

struct OptionStepper: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    let title: (Int) -> String

    init(_ label: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, title: @escaping (Int) -> String) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
        self.title = title
    }

    var body: some View {
        HStack(spacing: 0) {
            button("minus", by: -step)
            // 按最长的取值留宽，调整时两侧按钮不移动。
            Text(title(range.upperBound)).hidden().overlay { Text(title(value)) }.monospacedDigit().fixedSize()
            button("plus", by: step)
        }
        .modifier(ControlSurface(inset: 0))
        .accessibilityRepresentation {
            Stepper(label, value: $value, in: range, step: step).accessibilityValue(title(value))
        }
    }

    private func change(_ amount: Int) {
        value = min(max(value + amount, range.lowerBound), range.upperBound)
    }

    private func button(_ symbol: String, by amount: Int) -> some View {
        Button { change(amount) } label: {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).buttonRepeatBehavior(.enabled)
        .disabled(amount < 0 ? value <= range.lowerBound : value >= range.upperBound)
    }
}

struct SwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            Button { configuration.isOn.toggle() } label: {
                Capsule().fill(configuration.isOn ? AnyShapeStyle(.accent.opacity(0.85)) : AnyShapeStyle(.primary.opacity(0.13)))
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(2)
                    }
                    .animation(.snappy(duration: 0.18), value: configuration.isOn)
                    .contentShape([.interaction, .focusEffect], Capsule())
            }.buttonStyle(.plain).opacity(enabled ? 1 : 0.5)
        } label: {
            configuration.label
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

private struct CheckboxStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 7) {
                let shape = RoundedRectangle(cornerRadius: 4)
                shape.fill(configuration.isOn ? AnyShapeStyle(.accent.opacity(0.85)) : AnyShapeStyle(.primary.opacity(0.05)))
                    .strokeBorder(.primary.opacity(configuration.isOn ? 0 : 0.2))
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 15, height: 15)
                configuration.label
            }.opacity(enabled ? 1 : 0.5).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
        }
    }
}
