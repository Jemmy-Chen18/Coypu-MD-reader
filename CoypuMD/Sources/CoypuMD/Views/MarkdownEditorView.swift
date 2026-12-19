import AppKit
import SwiftUI

struct MarkdownEditorPanel: View {
    @ObservedObject var workspace: WorkspaceManager
    @State private var insertionTrigger: (id: UUID, snippet: String)?

    var body: some View {
        VStack(spacing: 0) {
            // Compact Apple-style formatting ribbon
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    formatButton("H1", help: "一级标题") { insert("# ") }
                    formatButton("H2", help: "二级标题") { insert("## ") }
                    formatButton("H3", help: "三级标题") { insert("### ") }
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    iconFormatButton("bold", help: "加粗") { insert("**粗体文本**") }
                    iconFormatButton("italic", help: "斜体") { insert("*斜体文本*") }
                    iconFormatButton("quote.opening", help: "引用") { insert("\n> 引用内容\n") }
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    iconFormatButton("function", help: "插入公式块") { insert("\n$$\n\\sum_{i=1}^{n} x_i = S\n$$\n") }
                    iconFormatButton("tablecells", help: "插入表格") {
                        insert("\n| 列 1 | 列 2 | 列 3 |\n| :--- | :---: | ---: |\n| 内容 | 数据 | 数值 |\n")
                    }
                    iconFormatButton("photo.badge.plus", help: "插入本地图片") {
                        workspace.insertImageDialog()
                    }
                    iconFormatButton("doc.badge.plus", help: "插入 OCR 分页符") {
                        let nextPage = max(2, workspace.pages.count + 1)
                        insert("\n\n<!-- Page \(nextPage) -->\n\n")
                    }

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))

            Divider().opacity(0.6)

            NativeMarkdownTextView(
                text: Binding(
                    get: { workspace.markdownText },
                    set: { workspace.updateMarkdownFromEditor($0) }
                ),
                revision: workspace.documentRevision,
                insertionTrigger: $insertionTrigger
            )
        }
    }

    private func insert(_ snippet: String) {
        insertionTrigger = (UUID(), snippet)
    }

    private func formatButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func iconFormatButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct NativeMarkdownTextView: NSViewRepresentable {
    @Binding var text: String
    var revision: Int
    @Binding var insertionTrigger: (id: UUID, snippet: String)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 18, height: 18)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]

        textView.string = text
        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }

        // Only push external updates when document switched or edited externally (e.g. inline edit/undo)
        if !context.coordinator.isEditingInternally && textView.string != text {
            let selectedRanges = textView.selectedRanges
            textView.string = text
            let maxLen = (text as NSString).length
            let safeRanges = selectedRanges.compactMap { val -> NSValue? in
                let r = val.rangeValue
                let loc = min(r.location, maxLen)
                let len = min(r.length, maxLen - loc)
                return NSValue(range: NSRange(location: loc, length: len))
            }
            if !safeRanges.isEmpty {
                textView.selectedRanges = safeRanges
            }
        }

        if let trigger = insertionTrigger, trigger.id != context.coordinator.lastInsertionId {
            context.coordinator.lastInsertionId = trigger.id
            textView.insertText(trigger.snippet, replacementRange: textView.selectedRange())
            DispatchQueue.main.async {
                self.insertionTrigger = nil
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 420, height: 320))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeMarkdownTextView
        weak var textView: NSTextView?
        var isEditingInternally = false
        var lastInsertionId: UUID?

        init(_ parent: NativeMarkdownTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            isEditingInternally = true
            parent.text = tv.string
            isEditingInternally = false
        }
    }
}
