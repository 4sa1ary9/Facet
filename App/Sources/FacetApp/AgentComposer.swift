import SwiftUI

struct AgentComposer: NSViewRepresentable {
    @Binding var text: String
    let browser: BrowserModel
    let send: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let field = Input(frame: .zero)
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.isRichText = false
        field.drawsBackground = false
        field.allowsUndo = true
        field.isHorizontallyResizable = false
        field.isVerticallyResizable = true
        field.autoresizingMask = [.width]
        field.textContainer?.widthTracksTextView = true
        field.textContainerInset = NSSize(width: 4, height: 6)
        field.setAccessibilityLabel("输入指令")
        field.toolTip = "回车发送，⇧回车换行"
        field.changed = { text = $0 }
        scroll.documentView = field
        browser.composer = field
        DispatchQueue.main.async { browser.focusComposer() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? Input else { return }
        field.send = send
        if field.string != text && !field.hasMarkedText() {
            field.string = text
            field.needsDisplay = true
            field.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let field = scroll.documentView as? Input,
              let font = field.font, let layout = field.layoutManager, let container = field.textContainer else { return nil }
        let line = layout.defaultLineHeight(for: font)
        container.containerSize.width = max(1, width - 2 * field.textContainerInset.width - 4)
        layout.ensureLayout(for: container)
        let height = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: ceil(min(8 * line, max(3 * line, height))) + 16)
    }

    final class Input: NSTextView {
        var changed: ((String) -> Void)?
        var send: (() -> Void)?

        override func didChangeText() {
            super.didChangeText()
            changed?(string)
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, let font, let container = textContainer else { return }
            let origin = NSPoint(x: textContainerOrigin.x + container.lineFragmentPadding, y: textContainerOrigin.y)
            NSString("输入指令，回车发送").draw(at: origin, withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
        }

        override func keyDown(with event: NSEvent) {
            if !handleReturn(event) { super.keyDown(with: event) }
        }

        func handleReturn(_ event: NSEvent) -> Bool {
            // 必须在输入法处理回车前检查组字，候选词上屏后标记就会消失。
            guard (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() else { return false }
            let flags = event.modifierFlags.intersection([.shift, .command, .control, .option])
            if flags == .shift { insertNewline(nil) }
            else if flags.isEmpty || flags == .command {
                if !event.isARepeat { send?() }
            } else { return false }
            return true
        }
    }
}
