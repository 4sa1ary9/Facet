import struct FloCore.ThemePrimaries
import struct FloCore.ThemeTokens
import FloKit
import SwiftUI

struct ThemeChoice: DynamicProperty {
    @AppStorage("lightTheme") var light = NoteTheme.oneLight
    @AppStorage("darkTheme") var dark = NoteTheme.oneDark
    @Environment(\.colorScheme) private var scheme

    var active: NoteTheme { scheme == .dark ? dark : light }
}

enum NoteTheme: String, CaseIterable {
    case oneLight = "One Light"
    case githubLight = "GitHub Light"
    case latte = "Catppuccin Latte"
    case oneDark = "One Dark Pro"
    case githubDark = "GitHub Dark"
    case mocha = "Catppuccin Mocha"

    var isDark: Bool {
        switch self {
        case .oneDark, .githubDark, .mocha: true
        case .oneLight, .githubLight, .latte: false
        }
    }

    // 将各主题的编辑器和语法色映射到 FloKit 的 Markdown 与代码高亮角色。
    var palette: NotePalette {
        switch self {
        case .oneLight:
            NotePalette(self, background: "#FAFAFA", foreground: "#383A42", heading: "#B52B3A", link: "#146AC6",
                        keyword: "#A626A4", string: "#397A17", number: "#885D00", function: "#146AC6", type: "#885D00")
        case .oneDark:
            NotePalette(self, background: "#282C34", foreground: "#ABB2BF", heading: "#E06C75", link: "#61AFEF",
                        keyword: "#C678DD", string: "#98C379", number: "#D19A66", function: "#61AFEF", type: "#E5C07B")
        case .githubLight:
            NotePalette(self, background: "#FFFFFF", foreground: "#1F2328", heading: "#0550AE", link: "#0969DA",
                        keyword: "#CF222E", string: "#0A3069", number: "#0550AE", function: "#6639BA", type: "#953800")
        case .githubDark:
            NotePalette(self, background: "#0D1117", foreground: "#F0F6FC", heading: "#79C0FF", link: "#4493F8",
                        keyword: "#FF7B72", string: "#A5D6FF", number: "#79C0FF", function: "#D2A8FF", type: "#FFA657")
        case .latte:
            NotePalette(self, background: "#EFF1F5", foreground: "#4C4F69", heading: "#8839EF", link: "#1759CE",
                        keyword: "#8035DE", string: "#306F1C", number: "#AA4008", function: "#1759CE", type: "#8B5508")
        case .mocha:
            NotePalette(self, background: "#1E1E2E", foreground: "#CDD6F4", heading: "#CBA6F7", link: "#89B4FA",
                        keyword: "#CBA6F7", string: "#A6E3A1", number: "#FAB387", function: "#89B4FA", type: "#F9E2AF")
        }
    }
}

struct NotePalette {
    let colors: ThemeTokens
    let syntax: [String: NSColor]

    var background: Color { Color(nsColor: colors.bgBase.nsColor) }
    var foreground: Color { Color(nsColor: colors.fgBase.nsColor) }
    var heading: Color { Color(nsColor: colors.headingColor.nsColor) }
    var accent: Color { Color(nsColor: colors.accent.nsColor) }

    init(_ theme: NoteTheme, background: String, foreground: String, heading: String, link: String,
         keyword: String, string: String, number: String, function: String, type: String) {
        let base = ThemePrimaries(accent: link, background: background, foreground: foreground,
                                  headingColor: heading, translucent: 0, contrast: 25)
        colors = ThemeTokens(primaries: base, mode: theme.isDark ? .dark : .light)
        syntax = [
            "keyword": keyword, "atom": number, "literal": number, "string": string, "regexp": string,
            "definitionVariable": function, "localVariable": foreground, "typeNamespace": type,
            "className": type, "specialVariable": keyword, "definitionProperty": function
        ].mapValues { NSColor(hex: $0) }
    }
}
