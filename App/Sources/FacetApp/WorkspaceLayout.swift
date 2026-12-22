import SwiftUI

// 拖动区域向两边各延伸 4 pt，分屏的点击监听应让出这一段。
let sidebarResizeInset: CGFloat = 4
private let sidebarWidths = 190.0...450.0
let rightPanelWidth: CGFloat = 392

extension BrowserModel {
    var minimumDetailWidth: CGFloat { companion != nil ? 762 : rightPanel == nil ? 460 : 376 }
    private var compact: Bool { windowWidth < minimumDetailWidth + rightPanelWidth + sidebarWidths.lowerBound }

    // 窄窗优先展示刚打开的一侧，临时收起文件栏不改写用户偏好。
    var showsSidebar: Bool {
        get { sidebarVisible && (rightPanel == nil || !compact) }
        set {
            sidebarVisible = newValue
            if newValue && compact { rightPanel = nil }
        }
    }

    func toggleSidebar() { showsSidebar.toggle() }

    func showSection(_ section: StudySection) {
        dismissPicker()
        self.section = section
        focusOnly = false
        showsSidebar = true
    }

    var showsDashboard: Bool {
        file == nil || companion.map { $0.file == nil } == true
    }

    func togglePanel(_ target: Panel, today: TodayModel) {
        dismissPicker()
        rightPanel = rightPanel == target ? nil : target
        if rightPanel == .agent {
            composerSelection = NSRange(location: today.draft.utf16.count, length: 0)
            today.loadPresets()
        }
    }
}

struct WorkspaceLayout<Sidebar: View, Detail: View>: View {
    let sidebarVisible: Bool
    let minimumDetailWidth: CGFloat
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

    @AppStorage(DefaultsKey.sidebarWidth) private var sidebarWidth = 240.0

    var body: some View {
        GeometryReader { window in
            let limit = max(sidebarWidths.lowerBound, min(sidebarWidths.upperBound, window.size.width - minimumDetailWidth))
            let width = max(sidebarWidths.lowerBound, min(sidebarWidth, limit))
            HStack(spacing: 0) {
                if sidebarVisible { sidebar().frame(width: width) }
                detail().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(alignment: .leading) {
                if sidebarVisible { Rectangle().fill(.regularMaterial).frame(width: width) }
            }
            .overlay(alignment: .leading) {
                if sidebarVisible {
                    resizeHandle(width: width, limit: limit).offset(x: width - sidebarResizeInset)
                }
            }
        }
        .frame(minWidth: minimumDetailWidth + (sidebarVisible ? sidebarWidths.lowerBound : 0), minHeight: 350)
        .coordinateSpace(name: "workspace")
    }

    private func resizeHandle(width: CGFloat, limit: CGFloat) -> some View {
        func resize(to value: CGFloat) {
            sidebarWidth = min(limit, max(sidebarWidths.lowerBound, value.rounded()))
        }
        return HStack { Divider() }
            .frame(width: 2 * sidebarResizeInset)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(coordinateSpace: .named("workspace")).onChanged { resize(to: $0.location.x) })
            .accessibilityLabel("边栏宽度")
            .accessibilityValue("\(Int(width)) 点")
            .accessibilityAdjustableAction { direction in
                resize(to: width + (direction == .increment ? 10 : -10))
            }
    }
}

extension View {
    func workspaceTab(background: some ShapeStyle) -> some View {
        interfaceFont(.body)
            .padding(.horizontal, 9).frame(height: 28)
            .background(background, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle()).pointerStyle(.link)
    }

    func workspaceHeader() -> some View {
        VStack(spacing: 0) {
            self.frame(height: 40)
            Divider()
        }
    }
}
