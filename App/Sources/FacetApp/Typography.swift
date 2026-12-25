import FloKit
import SwiftUI

struct InterfacePreferences: DynamicProperty {
    static let standardSize = 13
    @AppStorage("interfaceFamily") var family = ""
    @AppStorage("interfaceSize") var size = standardSize

    var isDefault: Bool { family.isEmpty && size == Self.standardSize }
}

private enum InterfaceFontsKey: EnvironmentKey {
    static let defaultValue: [Font.TextStyle: Font] = [:]
}

private extension EnvironmentValues {
    var interfaceFonts: [Font.TextStyle: Font] {
        get { self[InterfaceFontsKey.self] }
        set { self[InterfaceFontsKey.self] = newValue }
    }
}

struct InterfaceTypography: ViewModifier {
    private var preferences = InterfacePreferences()

    func body(content: Content) -> some View {
        let fonts = fonts()
        content.font(fonts[.body]).environment(\.interfaceFonts, fonts)
    }

    private func fonts() -> [Font.TextStyle: Font] {
        guard !preferences.isDefault else { return [:] }
        let styles: [Font.TextStyle: NSFont.TextStyle] = [
            .body: .body, .headline: .headline, .title: .title1, .title2: .title2,
            .title3: .title3, .callout: .callout, .caption: .caption1
        ]
        let scale = CGFloat(preferences.size) / NSFont.preferredFont(forTextStyle: .body).pointSize
        return styles.mapValues { style in
            let size = NSFont.preferredFont(forTextStyle: style).pointSize * scale
            let font = Font(EditorTheme.cssFont(families: [preferences.family], size: size))
            return style == .headline ? font.weight(.semibold) : font
        }
    }
}

private struct InterfaceFont: ViewModifier {
    @Environment(\.interfaceFonts) var fonts
    let style: Font.TextStyle

    func body(content: Content) -> some View {
        content.font(fonts[style] ?? .system(style))
    }
}

extension View {
    func interfaceFont(_ style: Font.TextStyle) -> some View {
        modifier(InterfaceFont(style: style))
    }
}

struct FontPicker: View {
    let label: String
    @Binding var family: String
    var monospaced = false

    private static let names = Dictionary(uniqueKeysWithValues: NSFontManager.shared.availableFontFamilies.map {
        ($0, NSFontManager.shared.localizedName(forFamily: $0, face: nil))
    })
    private static let families = names.keys.sorted { names[$0]!.localizedStandardCompare(names[$1]!) == .orderedAscending }
    private static let fixedPitch = Set((NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? [])
        .compactMap { NSFont(name: $0, size: 13)?.familyName })

    private func title(_ name: String) -> String {
        if name.isEmpty { return monospaced ? "系统等宽字体" : "系统字体" }
        return Self.names[name] ?? "\(name)（不可用）"
    }

    var body: some View {
        Text(label).frame(maxWidth: .infinity, alignment: .leading)
        let choices = monospaced ? Self.families.filter(Self.fixedPitch.contains) : Self.families
        SearchPicker(label: label, kind: "字体", names: [""] + choices, title: title, current: family,
                     choose: { family = $0 }) { name in
            Text(verbatim: title(name))
                .font(Font(EditorTheme.cssFont(families: [name], size: 14))).lineLimit(1)
        }.frame(width: 210)
    }
}

// FocusState 不能从设置窗口移到弹出框，打开后由 AppKit 聚焦搜索框，避免输入落到原来的输入框。
private struct SearchFocus: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, let content = window.contentView else { return }
                window.makeFirstResponder(Self.field(in: content))
            }
        }

        private static func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { Self.field(in: $0) }.first
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

struct SearchPicker<Row: View>: View {
    let label, kind: String
    let names: [String]
    let title: (String) -> String
    let current: String
    var allowInput = false
    var width: CGFloat = 290
    let choose: (String) -> Void
    @ViewBuilder var row: (String) -> Row
    @State private var showing = false
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    var body: some View {
        Button { query = ""; showing = true } label: {
            Text(verbatim: title(current))
        }
        .buttonStyle(ControlButtonStyle(menu: true))
        .accessibilityLabel(label).accessibilityValue(title(current))
        .popover(isPresented: $showing) {
            list
                .onExitCommand { showing = false }
        }
    }

    private func select(_ name: String) {
        choose(name)
        showing = false
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    // 按键回调可能停在上一次输入时的界面，结果要在用到时按当前输入计算。
    private var results: (names: [String], custom: Bool) {
        let term = term
        let matches = term.isEmpty ? names : names.filter {
            $0.localizedStandardContains(term) || title($0).localizedStandardContains(term)
        }
        let custom = allowInput && !term.isEmpty && !matches.contains { $0 == term || title($0) == term }
        return (custom ? matches + [term] : matches, custom)
    }

    private var list: some View {
        let (shown, custom) = results
        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索\(kind)", text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit {
                        let names = results.names
                        if names.indices.contains(selected) { select(names[selected]) }
                    }
                if !query.isEmpty {
                    Button("清除搜索", systemImage: "xmark.circle.fill") { query = ""; focused = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(12)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown.indices, id: \.self) { index in
                            let name = shown[index]
                            Button { select(name) } label: {
                                HStack {
                                    if custom && index == shown.count - 1 {
                                        Text("使用“\(name)”").lineLimit(1).truncationMode(.middle)
                                    } else {
                                        row(name)
                                    }
                                    Spacer()
                                    if current == name { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                                .padding(.horizontal, 9).frame(height: 30)
                                .background(.tint.opacity(index == selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(current == name ? .isSelected : [])
                        }
                    }.padding(6)
                }
                .frame(height: 222)
                .overlay { if shown.isEmpty { Text("未找到匹配的\(kind)").foregroundStyle(.secondary) } }
                .onAppear {
                    selected = names.firstIndex(of: current) ?? 0
                    reader.scrollTo(selected, anchor: .center)
                }
                .onChange(of: term) { selected = 0; reader.scrollTo(0, anchor: .top) }
                .onChange(of: selected) { reader.scrollTo(selected) }
            }
        }
        .frame(width: width)
        .background(SearchFocus())
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            selected = max(0, min(selected + (key.key == .upArrow ? -1 : 1), results.names.count - 1))
            return .handled
        }
    }
}
