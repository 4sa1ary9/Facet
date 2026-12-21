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

    private static let families = NSFontManager.shared.availableFontFamilies
    private static let fixedPitch = Set((NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? [])
        .compactMap { NSFont(name: $0, size: 13)?.familyName })

    var body: some View {
        let choices = monospaced ? Self.families.filter(Self.fixedPitch.contains) : Self.families
        Text(label).frame(maxWidth: .infinity, alignment: .leading)
        Picker(label, selection: $family) {
            Text(monospaced ? "系统等宽字体" : "系统字体").tag("")
            if !family.isEmpty && !choices.contains(family) {
                Text("\(family)（不可用）").tag(family)
            }
            Divider()
            ForEach(choices, id: \.self) { name in
                Text(verbatim: NSFontManager.shared.localizedName(forFamily: name, face: nil)).tag(name)
            }
        }
        .labelsHidden().frame(width: 210)
    }
}
