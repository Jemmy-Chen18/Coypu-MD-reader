import SwiftUI
import UniformTypeIdentifiers

struct iPadContentView: View {
    @ObservedObject var workspace: iPadWorkspaceManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            iPadSidebarView(workspace: workspace)
        } detail: {
            ZStack(alignment: .bottom) {
                mainArea

                if let toast = workspace.statusToast {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThickMaterial, in: Capsule())
                    .shadow(radius: 10)
                    .padding(.bottom, 74)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: workspace.statusToast)
            .navigationTitle(workspace.documentTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarItems }
        }
        .sheet(isPresented: $workspace.showInspector) {
            iPadInspectorView(workspace: workspace)
        }
        .sheet(isPresented: $workspace.showSettingsPopover) {
            iPadSettingsView(workspace: workspace)
        }
        .sheet(item: $workspace.editingBlock) { req in
            iPadInlineBlockEditorSheet(
                request: req,
                onSave: { workspace.applyBlockEdit(req, newMarkdown: $0) },
                onCancel: { workspace.editingBlock = nil }
            )
        }
        .sheet(isPresented: $workspace.showFolderPicker) {
            DocumentPickerSheet(contentTypes: [.folder]) { url in
                workspace.handlePickedFolder(url)
            }
        }
        .sheet(isPresented: $workspace.showFilePicker) {
            DocumentPickerSheet(contentTypes: [UTType(filenameExtension: "md") ?? .plainText, .plainText]) { url in
                workspace.handlePickedFile(url)
            }
        }
        .sheet(isPresented: Binding(
            get: { workspace.pendingRelinkImage != nil },
            set: { if !$0 { workspace.pendingRelinkImage = nil } }
        )) {
            DocumentPickerSheet(contentTypes: [.image]) { url in
                workspace.handleRelinkImagePicked(url)
            }
        }
        .sheet(isPresented: Binding(
            get: { workspace.shareItems != nil },
            set: { if !$0 { workspace.shareItems = nil } }
        )) {
            if let items = workspace.shareItems {
                ShareSheetView(items: items)
            }
        }
    }

    @ViewBuilder
    private var mainArea: some View {
        if workspace.currentDocumentURL == nil {
            ContentUnavailableView {
                Label("CoypuMD for iPad", systemImage: "book.pages.fill")
            } description: {
                Text("支持 OCR 精准分页、离线 LaTeX 公式、复杂表格、Apple Pencil 划词批注与多页 PDF 导出")
            } actions: {
                HStack {
                    Button("打开 MD 文件") { workspace.showFilePicker = true }
                        .buttonStyle(.borderedProminent)
                    Button("打开文件夹") { workspace.showFolderPicker = true }
                        .buttonStyle(.bordered)
                }
            }
        } else {
            switch workspace.viewMode {
            case .reader:
                iPadMarkdownWebView(workspace: workspace)
            case .split:
                if sizeClass == .regular {
                    HStack(spacing: 0) {
                        iPadMarkdownEditorPanel(workspace: workspace)
                            .frame(maxWidth: .infinity)
                        Divider()
                        iPadMarkdownWebView(workspace: workspace)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        iPadMarkdownEditorPanel(workspace: workspace)
                            .frame(maxHeight: .infinity)
                        Divider()
                        iPadMarkdownWebView(workspace: workspace)
                            .frame(maxHeight: .infinity)
                    }
                }
            case .editor:
                iPadMarkdownEditorPanel(workspace: workspace)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("模式", selection: $workspace.viewMode) {
                ForEach(ViewMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 210)
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                ForEach(ReaderPageMode.allCases) { mode in
                    Button {
                        workspace.settings.pageMode = mode
                    } label: {
                        Label(
                            workspace.settings.pageMode == mode ? "\(mode.label) ✓" : mode.label,
                            systemImage: mode.systemImage
                        )
                    }
                }
            } label: {
                Image(systemName: workspace.settings.pageMode.systemImage)
            }

            Button {
                workspace.showSettingsPopover = true
            } label: {
                Image(systemName: "textformat.size")
            }

            Menu {
                Button {
                    workspace.triggerExportPDF()
                } label: {
                    Label("导出为多页 PDF...", systemImage: "doc.richtext")
                }

                Button {
                    workspace.exportAnnotatedMarkdown()
                } label: {
                    Label("导出带批注的 Markdown...", systemImage: "highlighter")
                }

                Divider()

                Button {
                    workspace.saveCurrentDocument()
                } label: {
                    Label("保存文档", systemImage: "square.and.arrow.down")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .disabled(workspace.currentDocumentURL == nil)

            Button {
                workspace.showInspector = true
            } label: {
                Image(systemName: "highlighter")
            }
        }
    }
}
