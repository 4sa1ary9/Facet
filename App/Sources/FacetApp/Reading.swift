import FacetCore
import SwiftUI

// 在视图的 AppStorage 与启动、打开文件、定时处理之间共享的本机设置。
enum DefaultsKey {
    static let appearance = "appearance"
    static let automatic = "automatic"
    static let resumeOnLaunch = "resumeOnLaunch"
    static let expandProperties = "expandProperties"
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
    @AppStorage("sidebarPDF") var pdfs = SidebarPDF.documents
    @AppStorage("sidebarNames") var names = SidebarNames.automatic
}

struct ReadingStyle: Equatable {
    static let sizes = 12...26
    static let regularLineHeight = 1.65
    static let standardWidth = 734

    var songti = false
    var size = 16
    var lineHeight = regularLineHeight
    var paragraphSpacing = 0
    var width = standardWidth

    static func saved() -> Self {
        let defaults = UserDefaults.standard
        var style = Self()
        style.songti = defaults.bool(forKey: "songti")
        style.size = defaults.object(forKey: "textSize") as? Int ?? style.size
        style.lineHeight = defaults.object(forKey: "lineHeight") as? Double ?? style.lineHeight
        style.paragraphSpacing = defaults.integer(forKey: "paragraphSpacing")
        style.width = defaults.object(forKey: "columnWidth") as? Int ?? style.width
        return style
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(songti, forKey: "songti")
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

struct SettingsView: View {
    @Bindable var browser: BrowserModel
    let today: TodayModel

    private enum Page: String, CaseIterable {
        case appearance = "外观", reading = "排版", general = "通用"

        var symbol: String {
            switch self {
            case .appearance: "paintpalette"
            case .reading: "book"
            case .general: "gearshape"
            }
        }
    }

    @State private var page = Page.appearance

    var body: some View {
        HStack(spacing: 0) {
            List(Page.allCases, id: \.self, selection: $page) { item in
                Label(item.rawValue, systemImage: item.symbol).padding(.vertical, 3)
            }
            .listStyle(.sidebar)
            .frame(width: 142)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(page.rawValue).font(.system(size: 17, weight: .semibold))
                    switch page {
                    case .appearance: AppearancePreferences()
                    case .reading: ReadingPreferences(style: $browser.reading)
                    case .general: GeneralPreferences(model: today)
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .labeledContentStyle(PreferenceRow())
            }
        }
        .font(.body)
        .frame(width: 662, height: 454)
    }
}

private struct AppearancePreferences: View {
    @AppStorage(DefaultsKey.appearance) private var appearance = Appearance.system
    private var sidebar = SidebarPreferences()
    private var themes = ThemeChoice()

    var body: some View {
        LabeledContent("界面模式") {
            Picker("界面模式", selection: $appearance) {
                Text("跟随系统").tag(Appearance.system)
                Text("浅色").tag(Appearance.light)
                Text("深色").tag(Appearance.dark)
            }
            .labelsHidden().frame(width: 170)
            .onChange(of: appearance) { _, mode in mode.apply() }
        }
        HStack(spacing: 18) {
            preview(themes.$light, dark: false)
            preview(themes.$dark, dark: true)
        }
        Divider()
        VStack(alignment: .leading, spacing: 12) {
            Text("侧栏").fontWeight(.medium)
            LabeledContent("笔记名称") {
                Picker("笔记名称", selection: sidebar.$names) {
                    Text("自动").tag(SidebarNames.automatic)
                    Text("文件名").tag(SidebarNames.filename)
                    Text("笔记标题").tag(SidebarNames.title)
                }.labelsHidden().frame(width: 170)
                    .help("自动模式下，note.md 显示笔记标题，其他笔记显示文件名。")
            }
            LabeledContent("PDF") {
                Picker("PDF", selection: sidebar.$pdfs) {
                    Text("仅文档").tag(SidebarPDF.documents)
                    Text("全部显示").tag(SidebarPDF.all)
                    Text("不显示").tag(SidebarPDF.none)
                }.labelsHidden().frame(width: 170)
            }
            if sidebar.pdfs == .documents {
                Text("隐藏 assets 和 TeX 工程目录中的 PDF 配图。")
                    .font(.callout).foregroundStyle(.secondary)
            }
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
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.tint)
                        .accessibilityLabel("使用中")
                }
            }.font(.callout)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("注意力机制").font(.body.weight(.semibold)).foregroundStyle(palette.heading)
                    Spacer()
                    Text("原文 ↗").font(.caption).foregroundStyle(palette.accent)
                }
                HStack(spacing: 0) {
                    Text("let ").foregroundStyle(Color(nsColor: palette.syntax["keyword"]!))
                    Text("name = ").foregroundStyle(palette.foreground)
                    Text("\"Attention\"").foregroundStyle(Color(nsColor: palette.syntax["string"]!))
                }
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading).padding(7)
                .background(Color(nsColor: palette.colors.codeFill), in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(14)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.10)) }
            .accessibilityHidden(true)
            Picker(label, selection: selection) {
                ForEach(NoteTheme.allCases.filter { $0.isDark == dark }, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }.labelsHidden()
        }
    }
}

private struct ReadingPreferences: View {
    @Binding var style: ReadingStyle
    private var themes = ThemeChoice()

    var body: some View {
        let palette = themes.active.palette
        let size = CGFloat(style.size)
        VStack(spacing: CGFloat(style.paragraphSpacing)) {
            Text("行到水穷处，坐看云起时。").frame(height: size * style.lineHeight)
            Text("偶然值林叟，谈笑无还期。").frame(height: size * style.lineHeight)
        }
        .font(style.songti ? .custom("STSongti-SC-Regular", size: size) : .system(size: size))
        .foregroundStyle(palette.foreground)
        .frame(maxWidth: .infinity, minHeight: 116)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 10))
        VStack(spacing: 14) {
            LabeledContent("正文字体") {
                Picker("正文字体", selection: $style.songti) {
                    Text("系统字体").tag(false)
                    Text("宋体").tag(true)
                }.labelsHidden().frame(width: 170)
            }
            LabeledContent("字号") {
                HStack(spacing: 8) {
                    Text("\(style.size) 磅").monospacedDigit()
                    Stepper("字号", value: $style.size, in: ReadingStyle.sizes).labelsHidden()
                }
            }
            LabeledContent("行距") {
                Picker("行距", selection: $style.lineHeight) {
                    Text("紧凑").tag(1.45)
                    Text("适中").tag(ReadingStyle.regularLineHeight)
                    Text("宽松").tag(1.9)
                }.labelsHidden().frame(width: 170)
            }
            LabeledContent("段间距") {
                HStack(spacing: 8) {
                    Text("\(style.paragraphSpacing) 磅").monospacedDigit()
                    Stepper("段间距", value: $style.paragraphSpacing, in: 0...16, step: 2).labelsHidden()
                }
            }
            LabeledContent("正文宽度") {
                Picker("正文宽度", selection: $style.width) {
                    Text("窄").tag(600)
                    Text("标准").tag(ReadingStyle.standardWidth)
                    Text("随窗口").tag(0)
                }.labelsHidden().frame(width: 170)
            }
        }
        Button("恢复默认排版") { style = ReadingStyle() }
            .disabled(style == ReadingStyle())
    }
}
