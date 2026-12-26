import FacetCore
import enum FloCore.RenderPlanner
import FloKit
import SwiftUI

// 在视图的 AppStorage 与启动、打开文件、定时处理之间共享的本机设置。
enum DefaultsKey {
    static let appearance = "appearance"
    static let automatic = "automatic"
    static let resumeOnLaunch = "resumeOnLaunch"
    static let expandProperties = "expandProperties"
    static let highlightStyle = "highlightStyle"
    static let highlightColor = "highlightColor"
    static let noteMode = "noteMode"
    static let wikiSuggestions = "wikiSuggestions"
    static let autosave = "autosave"
    static let newNotesAtRoot = "newNotesAtRoot"
    static let sidebarVisible = "sidebarVisible"
    static let dailyRecommendation = "dailyRecommendation"
    static let reminderRange = "reminderRange"
    static let eventRange = "eventRange"
}

extension RenderPlanner.Mode {
    static let displayOrder: [Self] = [.preview, .live, .source]

    var title: String {
        switch self {
        case .source: "源码"
        case .live: "实时"
        case .preview: "阅读"
        }
    }

    var symbol: String {
        switch self {
        case .source: "chevron.left.forwardslash.chevron.right"
        case .live: "pencil.line"
        case .preview: "book"
        }
    }
}

enum Appearance: String {
    case system, light, dark

    @MainActor func apply() {
        // 让标题栏、SwiftUI 和编辑器共用 AppKit 的外观继承链。
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum SidebarNames: String {
    case automatic, filename, title
}

struct SidebarPreferences: DynamicProperty {
    static let standardWidth = 240.0
    static let minimumWidth: CGFloat = 190

    static func clampedWidth(_ value: CGFloat, available: CGFloat) -> CGFloat {
        max(minimumWidth, min(value, available, 450))
    }

    @AppStorage("sidebarWidth") var width = standardWidth
    @AppStorage("sidebarPDF") var pdfs = SidebarPDF.documents
    @AppStorage("sidebarNames") var names = SidebarNames.automatic
}

struct EditorPreferences: DynamicProperty {
    @AppStorage("showReadingProgress") var showProgress = true
    @AppStorage("checkSpelling") var checkSpelling = false
    @AppStorage("textReplacement") var textReplacement = true
}

struct ReadingStyle: Equatable {
    static let sizes = 12...26
    static let regularLineHeight = 1.65
    static let standardWidth = 734

    var family = ""
    var codeFamily = ""
    var size = 16
    var lineHeight = regularLineHeight
    var paragraphSpacing = 0
    var width = standardWidth

    @MainActor func apply(to editor: EditorController, theme: NoteTheme, excerpt: Bool = false) {
        let palette = theme.palette
        editor.setReadingStyle(size: CGFloat(size), lineHeight: lineHeight, paragraphSpacing: CGFloat(paragraphSpacing),
            width: excerpt || width == 0 ? .greatestFiniteMagnitude : CGFloat(width),
            families: family.isEmpty ? [] : [family], codeFamily: codeFamily, colors: palette.colors, syntax: palette.syntax)
    }

    static func saved(from defaults: UserDefaults) -> Self {
        var style = Self()
        style.family = defaults.string(forKey: "textFamily") ?? (defaults.bool(forKey: "songti") ? "Songti SC" : "")
        style.codeFamily = defaults.string(forKey: "codeFamily") ?? ""
        style.size = defaults.object(forKey: "textSize") as? Int ?? style.size
        style.lineHeight = defaults.object(forKey: "lineHeight") as? Double ?? style.lineHeight
        style.paragraphSpacing = defaults.integer(forKey: "paragraphSpacing")
        style.width = defaults.object(forKey: "columnWidth") as? Int ?? style.width
        return style
    }

    func save(to defaults: UserDefaults) {
        defaults.set(family, forKey: "textFamily")
        defaults.set(codeFamily, forKey: "codeFamily")
        defaults.set(size, forKey: "textSize")
        defaults.set(lineHeight, forKey: "lineHeight")
        defaults.set(paragraphSpacing, forKey: "paragraphSpacing")
        defaults.set(width, forKey: "columnWidth")
    }
}

struct PreferenceRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.frame(minWidth: 58, alignment: .leading)
            Spacer(minLength: 0)
            configuration.content
        }
    }
}

struct AppearancePreferences: View {
    @Binding var style: ReadingStyle
    @AppStorage(DefaultsKey.appearance) private var appearance = Appearance.system
    private var themes = ThemeChoice()

    var body: some View {
        LabeledContent("界面模式") {
            OptionPicker("界面模式", selection: $appearance, options: [(.system, "跟随系统"), (.light, "浅色"), (.dark, "深色")])
            .frame(width: 170)
            .onChange(of: appearance) { _, mode in mode.apply() }
        }
        HStack(spacing: 18) {
            preview(themes.$light, dark: false)
            preview(themes.$dark, dark: true)
        }
    }

    private func preview(_ selection: Binding<NoteTheme>, dark: Bool) -> some View {
        let theme = selection.wrappedValue
        let palette = theme.palette
        let label = dark ? "深色主题" : "浅色主题"
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                if themes.active == theme {
                    Image(systemName: "checkmark").interfaceFont(.caption).fontWeight(.bold).foregroundStyle(.tint)
                        .accessibilityLabel("使用中")
                }
            }.interfaceFont(.callout)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("注意力机制")
                        .font(Font(EditorTheme.cssFont(families: [style.family], size: 14, weight: 600)))
                        .foregroundStyle(palette.heading)
                    Spacer()
                    Text("原文 ↗").interfaceFont(.caption).foregroundStyle(palette.link)
                }
                HStack(spacing: 0) {
                    Text("let ").foregroundStyle(Color(nsColor: palette.syntax["keyword"]!))
                    Text("name = ").foregroundStyle(palette.foreground)
                    Text("\"Attention\"").foregroundStyle(Color(nsColor: palette.syntax["string"]!))
                }
                .font(Font(EditorTheme.cssFont(families: [style.codeFamily], size: 11, mono: true)))
                .frame(maxWidth: .infinity, alignment: .leading).padding(7)
                .background(Color(nsColor: palette.colors.codeFill), in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(14)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.10)) }
            .accessibilityHidden(true)
            OptionPicker(label, selection: selection,
                         options: NoteTheme.allCases.filter { $0.isDark == dark }.map { ($0, $0.rawValue) })
        }
    }
}

struct FontPreferences: View {
    @Binding var style: ReadingStyle
    private var interface = InterfacePreferences()

    var body: some View {
        ReadingSample(style: style)
        SettingsGroup("字体") {
            HStack {
                FontPicker(label: "界面字体", family: interface.$family)
                sizeControl("界面字号", interface.$size, in: 11...17)
            }
            HStack {
                FontPicker(label: "正文字体", family: $style.family)
                sizeControl("正文字号", $style.size, in: ReadingStyle.sizes)
            }
            HStack {
                FontPicker(label: "代码字体", family: $style.codeFamily, monospaced: true)
                Text("随正文大小").interfaceFont(.callout).foregroundStyle(.secondary)
                    .frame(width: 104, alignment: .trailing)
            }
        }
        let standard = ReadingStyle(lineHeight: style.lineHeight, paragraphSpacing: style.paragraphSpacing, width: style.width)
        Button("恢复默认字体") {
            style = standard
            interface.family = ""
            interface.size = InterfacePreferences.standardSize
        }
        .disabled(style == standard && interface.isDefault)
    }

    private func sizeControl(_ label: String, _ size: Binding<Int>, in range: ClosedRange<Int>) -> some View {
        OptionStepper(label, value: size, in: range) { "\($0) 磅" }.frame(width: 104, alignment: .trailing)
    }
}

private struct ReadingSample: View {
    let style: ReadingStyle
    private var themes = ThemeChoice()

    var body: some View {
        let palette = themes.active.palette
        let size = CGFloat(style.size)
        VStack(spacing: CGFloat(style.paragraphSpacing)) {
            Text("行到水穷处，坐看云起时。")
                .font(Font(EditorTheme.cssFont(families: [style.family], size: size)))
                .frame(minHeight: size * style.lineHeight)
            Text(verbatim: "let count = 1024")
                .font(Font(EditorTheme.cssFont(families: [style.codeFamily], size: size, mono: true)))
                .padding(.horizontal, 8).frame(minHeight: size * style.lineHeight)
                .background(Color(nsColor: palette.colors.codeFill), in: RoundedRectangle(cornerRadius: 5))
        }
        .foregroundStyle(palette.foreground)
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 104)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ReadingPreferences: View {
    private var editor = EditorPreferences()
    @Binding var style: ReadingStyle

    var body: some View {
        ReadingSample(style: style)
        SettingsGroup("正文布局") {
            Toggle("显示阅读进度", isOn: editor.$showProgress)
            LabeledContent("行距") {
                OptionPicker("行距", selection: $style.lineHeight,
                             options: [(1.45, "紧凑"), (ReadingStyle.regularLineHeight, "适中"), (1.9, "宽松")])
                    .frame(width: 170)
            }
            LabeledContent("段间距") {
                OptionStepper("段间距", value: $style.paragraphSpacing, in: 0...16, step: 2) { "\($0) 磅" }
            }
            LabeledContent("正文宽度") {
                OptionPicker("正文宽度", selection: $style.width,
                             options: [(600, "窄"), (ReadingStyle.standardWidth, "标准"), (0, "随窗口")])
                    .frame(width: 170)
            }
        }
        let standard = ReadingStyle(family: style.family, codeFamily: style.codeFamily, size: style.size)
        Button("恢复默认排版") { style = standard }.disabled(style == standard)
    }
}

struct SidebarSettings: View {
    private var sidebar = SidebarPreferences()

    var body: some View {
        SettingsGroup("侧栏") {
            LabeledContent("笔记名称") {
                OptionPicker("笔记名称", selection: sidebar.$names,
                             options: [(.automatic, "自动"), (.filename, "文件名"), (.title, "笔记标题")])
                    .frame(width: 170)
                    .help("自动模式下，note.md 显示笔记标题，其他笔记显示文件名。")
            }
            LabeledContent("PDF") {
                OptionPicker("PDF", selection: sidebar.$pdfs,
                             options: [(.documents, "仅文档"), (.all, "全部显示"), (.none, "不显示")])
                    .frame(width: 170)
            }
            if sidebar.pdfs == .documents {
                Text("隐藏 assets 和 TeX 工程目录中的 PDF 配图。")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
