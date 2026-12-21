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
            .body: .body, .headline: .headline, .title2: .title2,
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

    @State private var showing = false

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
        Button { showing = true } label: {
            HStack {
                Text(verbatim: title(family)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 194)
        }
        .accessibilityLabel(label).accessibilityValue(title(family))
        .popover(isPresented: $showing) {
            let choices = monospaced ? Self.families.filter(Self.fixedPitch.contains) : Self.families
            FontSearch(names: [""] + choices, title: title, current: family) { name in
                family = name
                showing = false
            }
        }
    }
}

private struct FontSearch: View {
    let names: [String]
    let title: (String) -> String
    let current: String
    let choose: (String) -> Void
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = term.isEmpty ? names : names.filter {
            $0.localizedStandardContains(term) || title($0).localizedStandardContains(term)
        }
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索字体", text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit { if results.indices.contains(selected) { choose(results[selected]) } }
                if !query.isEmpty {
                    Button("清除搜索", systemImage: "xmark.circle.fill") { query = ""; focused = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(12)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results.indices, id: \.self) { index in
                            let name = results[index]
                            Button { choose(name) } label: {
                                HStack {
                                    Text(verbatim: title(name))
                                        .font(Font(EditorTheme.cssFont(families: [name], size: 14))).lineLimit(1)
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
                .overlay { if results.isEmpty { Text("未找到匹配的字体").foregroundStyle(.secondary) } }
                .onAppear {
                    selected = names.firstIndex(of: current) ?? 0
                    reader.scrollTo(selected, anchor: .center)
                    focused = true
                }
                .onChange(of: term) { selected = 0; reader.scrollTo(0, anchor: .top) }
                .onChange(of: selected) { reader.scrollTo(selected) }
            }
        }
        .frame(width: 290)
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
            selected = max(0, min(selected + (key.key == .upArrow ? -1 : 1), results.count - 1))
            return .handled
        }
    }
}
