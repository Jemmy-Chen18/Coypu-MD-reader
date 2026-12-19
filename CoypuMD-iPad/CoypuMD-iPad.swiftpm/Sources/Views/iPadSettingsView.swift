import SwiftUI

struct iPadSettingsView: View {
    @ObservedObject var workspace: iPadWorkspaceManager

    var body: some View {
        NavigationStack {
            Form {
                Section("外观主题") {
                    HStack(spacing: 10) {
                        ForEach(ReaderTheme.allCases) { theme in
                            let selected = workspace.settings.theme == theme
                            Button {
                                workspace.settings.theme = theme
                            } label: {
                                VStack(spacing: 5) {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(theme.swatchColor)
                                        .frame(height: 40)
                                        .overlay {
                                            Text("Aa")
                                                .font(.headline)
                                                .foregroundStyle(theme == .night ? .white : .primary)
                                        }
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2.5 : 1)
                                        )
                                    Text(theme.label)
                                        .font(.caption)
                                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("页面显示模式") {
                    Picker("显示方式", selection: $workspace.settings.pageMode) {
                        ForEach(ReaderPageMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    if workspace.settings.pageMode == .singlePage {
                        Toggle("自动缩放以完整适应整页窗口", isOn: $workspace.settings.fitSinglePage)
                    }
                    Toggle("页面栏宽铺满屏幕", isOn: $workspace.settings.fullWidth)
                }

                Section("字体与排版") {
                    Picker("字体", selection: $workspace.settings.fontFamily) {
                        ForEach(ReaderFontFamily.allCases) { f in
                            Text(f.label).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)

                    Stepper("字号：\(String(format: "%.1f", workspace.settings.fontSize)) pt",
                            value: $workspace.settings.fontSize, in: 13...24, step: 1)

                    VStack(alignment: .leading) {
                        Text("行间距：\(String(format: "%.2f×", workspace.settings.lineHeight))")
                            .font(.subheadline)
                        Slider(value: $workspace.settings.lineHeight, in: 1.4...2.2, step: 0.05)
                    }
                }

                Section("阅读辅助") {
                    Toggle("显示页脚页码信息", isOn: $workspace.settings.showPageFooters)
                    Toggle("编辑后自动保存", isOn: $workspace.settings.autoSave)
                }
            }
            .navigationTitle("排版与外观")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { workspace.showSettingsPopover = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct iPadInlineBlockEditorSheet: View {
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
        NavigationStack {
            iPadTextView(text: $draft, insertionTrigger: $insertionTrigger)
                .navigationTitle("快速编辑（第 \(request.startLine + 1)–\(request.endLine) 行）")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", action: onCancel)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("应用") { onSave(draft) }
                            .bold()
                    }
                }
        }
    }
}
