import SwiftUI

struct InlineBlockEditorSheet: View {
    let request: BlockEditRequest
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var draft: String
    @State private var insertionTrigger: (id: UUID, snippet: String)?

    init(request: BlockEditRequest, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.request = request
        self.onSave = onSave
        self.onCancel = onCancel
        self._draft = State(initialValue: request.originalMarkdown)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header bar
            HStack(spacing: 10) {
                Image(systemName: iconForBlockType)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("快速编辑 · \(localizedBlockType)")
                        .font(.system(size: 14, weight: .semibold))
                    Text("源码第 \(request.startLine + 1)–\(request.endLine) 行 · 修改将直接写回当前块")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Quick insert helper chips
                HStack(spacing: 5) {
                    chipButton("$$公式$$") { insertionTrigger = (UUID(), "$$\n\n$$") }
                    chipButton("行内$") { insertionTrigger = (UUID(), "$x$") }
                    chipButton("分页符") { insertionTrigger = (UUID(), "\n<!-- Page -->\n") }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            NativeMarkdownTextView(
                text: $draft,
                revision: 0,
                insertionTrigger: $insertionTrigger
            )
            .frame(minHeight: 220, idealHeight: 280)

            Divider()

            // Footer buttons
            HStack {
                Text("提示：支持直接修正 OCR 识别错字、LaTeX 公式或图片路径")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                Spacer()

                Button("取消") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("应用修改") {
                    onSave(draft)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 640, height: 420)
    }

    private func chipButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
    }

    private var localizedBlockType: String {
        switch request.blockType {
        case "heading": return "标题"
        case "math": return "数学公式块"
        case "table": return "表格"
        case "figure": return "图片与图注"
        case "code": return "代码块"
        case "blockquote": return "引用块"
        case "list": return "列表"
        default: return "正文段落"
        }
    }

    private var iconForBlockType: String {
        switch request.blockType {
        case "heading": return "textformat.size"
        case "math": return "function"
        case "table": return "tablecells"
        case "figure": return "photo"
        case "code": return "chevron.left.forwardslash.chevron.right"
        case "blockquote": return "quote.opening"
        case "list": return "list.bullet"
        default: return "text.alignleft"
        }
    }
}
