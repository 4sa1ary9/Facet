import Foundation

/// Typed read-only view over a merged settings map. Each accessor falls back to
/// the schema default when the stored value is missing or of the wrong type.
public struct SettingsValues {
    public let raw: [String: ConfigValue]
    public init(_ raw: [String: ConfigValue]) { self.raw = raw }

    private func num(_ key: String) -> Double {
        raw[key]?.numberValue ?? SettingsSchema.def(key)?.defaultValue.numberValue ?? 0
    }
    private func bool(_ key: String) -> Bool {
        raw[key]?.boolValue ?? SettingsSchema.def(key)?.defaultValue.boolValue ?? false
    }
    private func str(_ key: String) -> String {
        raw[key]?.stringValue ?? SettingsSchema.def(key)?.defaultValue.stringValue ?? ""
    }
    private func list(_ key: String) -> [String] {
        if let l = raw[key]?.listValue { return l }
        if let s = raw[key]?.stringValue { return [s] }
        return SettingsSchema.def(key)?.defaultValue.listValue ?? []
    }
    private func option<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
        T(rawValue: str(key)) ?? T(rawValue: SettingsSchema.def(key)?.defaultValue.stringValue ?? "") ?? fallback
    }

    // Editor
    public var editorFontSize: Double { num("editor.font-size") }
    public var editorLineHeight: Double { num("editor.line-height") }
    public var editorTabSize: Double { num("editor.tab-size") }
    public var editorAutoInsertDailyHeading: Bool { bool("editor.auto-insert-daily-heading") }
    public var editorShowOutline: Bool { bool("editor.show-outline") }
    public var editorShowHeadingChevrons: Bool { bool("editor.show-heading-chevrons") }
    public var editorSpellCheck: Bool { bool("editor.spell-check") }
    public var editorOpenAtEnd: Bool { bool("editor.open-at-end") }
    public var editorOutlineIndentPerLevel: Double { num("editor.outline-indent-per-level") }
    public var editorJumpToBottomAfterMinutes: Double { num("editor.jump-to-bottom-after-minutes") }
    public var editorHeadingSpaceBefore: Double { num("editor.heading-space-before") }
    public var editorHeadingSpaceAfter: Double { num("editor.heading-space-after") }
    public var editorSubheadingColor: String { str("editor.subheading-color") }
    public var editorParagraphSpacing: Double { num("editor.paragraph-spacing") }
    public var editorBulletSpacing: Double { num("editor.bullet-spacing") }
    // Status bar
    public var statusbarShowWords: Bool { bool("statusbar.show-words") }
    public var statusbarShowCharacters: Bool { bool("statusbar.show-characters") }
    public var statusbarShowParagraphs: Bool { bool("statusbar.show-paragraphs") }
    // Appearance
    public enum ThemePreference: String { case system, light, dark }
    public enum SidebarFileLabel: String { case title, filename }
    public enum EditorWidth: String { case full, narrow }
    public var appearanceTheme: ThemePreference { option("appearance.theme", .system) }
    public var appearanceSidebarWidth: Double { num("appearance.sidebar-width") }
    public var appearanceSidebarVisible: Bool { bool("appearance.sidebar-visible") }
    public var appearanceSidebarFileLabel: SidebarFileLabel { option("appearance.sidebar-file-label", .title) }
    public var appearanceSidebarShowSearch: Bool { bool("appearance.sidebar-show-search") }
    public var appearanceSidebarShowRecents: Bool { bool("appearance.sidebar-show-recents") }
    public var appearanceEditorWidth: EditorWidth { option("appearance.editor-width", .full) }
    // Fonts
    public var fontsUI: String { str("fonts.ui") }
    public var fontsEditor: String { str("fonts.editor") }
    public var fontsMono: String { str("fonts.mono") }
    // Theme
    public func themePreset(_ mode: ThemeMode) -> String { str("theme.\(mode.rawValue).preset") }
    public func themeAccent(_ mode: ThemeMode) -> String { str("theme.\(mode.rawValue).accent") }
    public func themeBackground(_ mode: ThemeMode) -> String { str("theme.\(mode.rawValue).background") }
    public func themeForeground(_ mode: ThemeMode) -> String { str("theme.\(mode.rawValue).foreground") }
    public func themeHeadingColor(_ mode: ThemeMode) -> String { str("theme.\(mode.rawValue).heading-color") }
    public func themeTranslucent(_ mode: ThemeMode) -> Double { num("theme.\(mode.rawValue).translucent") }
    public func themeContrast(_ mode: ThemeMode) -> Double { num("theme.\(mode.rawValue).contrast") }
    // Files
    public var filesAssociations: [String] { list("files.associations") }
    public var filesDefaultEncoding: String { str("files.default-encoding") }
    public var filesInsertFinalNewline: Bool { bool("files.insert-final-newline") }
    public var filesTrimTrailingWhitespace: Bool { bool("files.trim-trailing-whitespace") }
    // Workspace / window
    public var workspaceRestoreOpenFiles: Bool { bool("workspace.restore-open-files") }
    public var workspaceMaxRecentWorkspaces: Double { num("workspace.max-recent-workspaces") }
    public var windowRestoreWorkspace: Bool { bool("window.restore-workspace") }
    // Search
    public var searchDebounceMs: Double { num("search.debounce-ms") }
    public var searchMaxResults: Double { num("search.max-results") }

    /// `toggleTheme`: system → light → dark → system.
    public static func nextTheme(after current: ThemePreference) -> ThemePreference {
        switch current {
        case .system: return .light
        case .light: return .dark
        case .dark: return .system
        }
    }
}
