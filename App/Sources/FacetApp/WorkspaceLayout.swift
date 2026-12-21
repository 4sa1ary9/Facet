import SwiftUI

// 拖动区域向两边各延伸 4 pt，分屏的点击监听应让出这一段。
let sidebarResizeInset: CGFloat = 4

// 顶栏只排一行。侧栏、顶栏和拖动手柄共用窗口当前能容纳的宽度。
struct WorkspaceLayout<Controls: View, Tabs: View, Sidebar: View, Detail: View>: View {
    let sidebarVisible: Bool
    let showsTabs: Bool
    let minimumDetailWidth: CGFloat
    @ViewBuilder let controls: () -> Controls
    @ViewBuilder let tabs: () -> Tabs
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

    @AppStorage(DefaultsKey.sidebarWidth) private var sidebarWidth = 240.0
    private let widths = 190.0...450.0
    private let inset: CGFloat = 10
    private let barHeight: CGFloat = 40

    var body: some View {
        GeometryReader { window in
            let limit = max(widths.lowerBound, min(widths.upperBound, window.size.width - minimumDetailWidth))
            let width = max(widths.lowerBound, min(sidebarWidth, limit))
            VStack(spacing: 0) {
                if showsTabs {
                    HStack(spacing: 0) {
                        if sidebarVisible {
                            controls().padding(.trailing, inset).frame(width: width)
                        }
                        tabs().padding(.horizontal, inset)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.primary.opacity(0.025))
                    }
                    .frame(height: barHeight)
                    Divider()
                }
                HStack(spacing: 0) {
                    if sidebarVisible { sidebar().frame(width: width) }
                    detail().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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
        .frame(minWidth: minimumDetailWidth + (sidebarVisible ? widths.lowerBound : 0),
               minHeight: 350 + (showsTabs ? barHeight : 0))
        .coordinateSpace(name: "workspace")
    }

    private func resizeHandle(width: CGFloat, limit: CGFloat) -> some View {
        func resize(to value: CGFloat) {
            sidebarWidth = min(limit, max(widths.lowerBound, value.rounded()))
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
            self.frame(height: 54)
            Divider()
        }
    }
}
