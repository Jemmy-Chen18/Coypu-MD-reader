import SwiftUI
import UIKit

struct iPadMarkdownEditorPanel: View {
    @ObservedObject var workspace: iPadWorkspaceManager
    @State private var insertionTrigger: (id: UUID, snippet: String)?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("H1") { insert("# ") }
                    chip("H2") { insert("## ") }
                    chip("H3") { insert("### ") }
                    chip("**粗体**") { insert("**文本**") }
                    chip("$$公式$$") { insert("\n$$\n\\sum_{i=1}^{n} x_i\n$$\n") }
                    chip("表格") { insert("\n| 列1 | 列2 |\n| :--- | :---: |\n| 内容 | 数据 |\n") }
                    chip("分页符") {
                        let nextPage = max(2, workspace.pages.count + 1)
                        insert("\n\n<!-- Page \(nextPage) -->\n\n")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .background(Color(uiColor: .secondarySystemBackground))

            Divider()

            iPadTextView(
                text: Binding(
                    get: { workspace.markdownText },
                    set: { workspace.updateMarkdownFromEditor($0) }
                ),
                insertionTrigger: $insertionTrigger
            )
        }
    }

    private func insert(_ snippet: String) {
        insertionTrigger = (UUID(), snippet)
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct iPadTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var insertionTrigger: (id: UUID, snippet: String)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        tv.backgroundColor = .systemBackground
        tv.textColor = .label
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        if !context.coordinator.isEditing && uiView.text != text {
            uiView.text = text
        }
        if let trigger = insertionTrigger, trigger.id != context.coordinator.lastInsertionId {
            context.coordinator.lastInsertionId = trigger.id
            uiView.insertText(trigger.snippet)
            DispatchQueue.main.async { self.insertionTrigger = nil }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: iPadTextView
        var isEditing = false
        var lastInsertionId: UUID?
        init(_ parent: iPadTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            isEditing = true
            parent.text = textView.text
            isEditing = false
        }
    }
}
