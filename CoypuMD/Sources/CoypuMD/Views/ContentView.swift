import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var workspace: WorkspaceManager
    @State private var sidebarWidth: CGFloat = 256
    @State private var inspectorWidth: CGFloat = 290
    @State private var splitEditorRatio: CGFloat = 0.45
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            if workspace.showSidebar {
                SidebarView(workspace: workspace)
                    .frame(width: sidebarWidth)

                PaneResizeHandle(
                    value: $sidebarWidth,
                    range: 200...360,
                    inverted: false
                )
            }

            // Center Reader / Split / Source canvas
            ZStack(alignment: .bottom) {
                mainWorkspaceArea

                // Subtle bottom-right floating Apple HUD page indicator (hidden in singlePage mode since reader shows interactive pager bar)
                if workspace.currentDocumentURL != nil && workspace.pages.count > 0 && workspace.viewMode != .editor && workspace.settings.pageMode != .singlePage {
                    HStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Text("第 \(workspace.currentPage) / \(workspace.pages.count) 页")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .monospacedDigit()
                            if workspace.isDirty {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                    }
                    .allowsHitTesting(false)
                }

                // Floating Apple HUD toast feedback
                if let toast = workspace.statusToast {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(toast)
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThickMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.7))
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                    .padding(.bottom, 18)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: workspace.statusToast)

            if workspace.showInspector {
                PaneResizeHandle(
                    value: $inspectorWidth,
                    range: 240...420,
                    inverted: true
                )

                InspectorView(workspace: workspace)
                    .frame(width: inspectorWidth)
            }
        }
        .navigationTitle(workspace.documentTitle)
        .toolbar {
            toolbarItems
        }
        .sheet(item: $workspace.editingBlock) { request in
            InlineBlockEditorSheet(
                request: request,
                onSave: { updated in
                    workspace.applyBlockEdit(request, newMarkdown: updated)
                },
                onCancel: {
                    workspace.editingBlock = nil
                }
            )
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(Color.accentColor)
                            Text("松开以在 CoypuMD 中打开 Markdown 或文件夹")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(16)
            }
        }
    }

    // MARK: - Main Workspace (Reader / Split / Source)
    // Uses a persistent WKWebView instance & pure SwiftUI GeometryReader split instead of
    // nested AppKit NSSplitView to eliminate AutoLayout display-cycle crashes completely.

    @ViewBuilder
    private var mainWorkspaceArea: some View {
        VStack(spacing: 0) {
            if workspace.showFindBar {
                findBar
                Divider().opacity(0.6)
            }

            if workspace.currentDocumentURL == nil {
                welcomeView
            } else {
                GeometryReader { geo in
                    let totalW = max(1, geo.size.width)
                    let editorW = workspace.viewMode == .editor
                        ? totalW
                        : (workspace.viewMode == .split ? max(260, min(totalW - 300, totalW * splitEditorRatio)) : 0)

                    HStack(spacing: 0) {
                        if workspace.viewMode == .split || workspace.viewMode == .editor {
                            MarkdownEditorPanel(workspace: workspace)
                                .frame(width: editorW, height: geo.size.height)
                        }

                        if workspace.viewMode == .split {
                            RatioResizeHandle(ratio: $splitEditorRatio, totalWidth: totalW)
                        }

                        if workspace.viewMode == .reader || workspace.viewMode == .split {
                            MarkdownWebView(workspace: workspace)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Inline Find Bar (⌘F)

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 12))
            TextField("在当前文档中查找文字或公式...", text: $workspace.findQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .onSubmit {
                    workspace.findInReaderSubject.send((workspace.findQuery, false))
                }

            Button {
                workspace.findInReaderSubject.send((workspace.findQuery, true))
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("上一个")

            Button {
                workspace.findInReaderSubject.send((workspace.findQuery, false))
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("下一个")

            Button {
                workspace.showFindBar = false
                workspace.findQuery = ""
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    // MARK: - Empty Welcome State

    private var welcomeView: some View {
        VStack(spacing: 18) {
            Image(systemName: "book.pages.fill")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color.accentColor, Color.accentColor.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            VStack(spacing: 6) {
                Text("CoypuMD")
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                Text("原生 macOS Markdown · LaTeX 公式 · 表格 · OCR 图片精准分页阅读器")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button {
                    workspace.openFileDialog()
                } label: {
                    Label("打开 MD 文件", systemImage: "doc.text")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    workspace.openFolderDialog()
                } label: {
                    Label("打开文件夹", systemImage: "folder")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.top, 4)

            Text("提示：也可直接将 .md 文件或包含 OCR 图片的文件夹拖入此窗口")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Unified macOS Toolbar

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                workspace.showSidebar.toggle()
            } label: {
                Label("侧边栏", systemImage: "sidebar.left")
            }
            .help("显示 / 隐藏左侧导航栏 (⌘⌥S)")

            Button {
                workspace.openFileDialog()
            } label: {
                Label("打开文件", systemImage: "doc.badge.plus")
            }
            .help("打开 Markdown 文件 (⌘O)")

            Button {
                workspace.openFolderDialog()
            } label: {
                Label("打开文件夹", systemImage: "folder")
            }
            .help("打开工作区文件夹 (⌘⇧O)")
        }

        ToolbarItem(placement: .principal) {
            Picker("视图模式", selection: $workspace.viewMode) {
                ForEach(ViewMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
            .help("切换 阅读 (⌘1) / 分屏 (⌘2) / 源码 (⌘3)")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            // Page Display Mode Menu (整页视图 / 分页滚动 / 连续滚动)
            Menu {
                ForEach(ReaderPageMode.allCases) { mode in
                    Button {
                        workspace.settings.pageMode = mode
                        workspace.showToast("已切换为\(mode.label)")
                    } label: {
                        if workspace.settings.pageMode == mode {
                            Label("\(mode.label) ✓", systemImage: mode.systemImage)
                        } else {
                            Label(mode.label, systemImage: mode.systemImage)
                        }
                    }
                }
                if workspace.settings.pageMode == .singlePage {
                    Divider()
                    Button {
                        workspace.settings.fitSinglePage.toggle()
                    } label: {
                        Label(
                            workspace.settings.fitSinglePage ? "取消整页自动缩放 ✓" : "整页自动缩放适配窗口",
                            systemImage: "arrow.up.left.and.arrow.down.right"
                        )
                    }
                }
            } label: {
                Label(
                    workspace.settings.pageMode.shortLabel,
                    systemImage: workspace.settings.pageMode.systemImage
                )
            }
            .help("切换显示模式：整页视图 / 分页滚动 / 连续滚动")

            Button {
                workspace.showFindBar.toggle()
            } label: {
                Label("查找", systemImage: "magnifyingglass")
            }
            .help("在文档中查找 (⌘F)")

            Button {
                workspace.showSettingsPopover.toggle()
            } label: {
                Label("排版外观", systemImage: "textformat.size")
            }
            .help("字体、主题、整页显示与栏宽设置")
            .popover(isPresented: $workspace.showSettingsPopover, arrowEdge: .bottom) {
                SettingsPopoverView(workspace: workspace)
            }

            // Export Menu (PDF / Annotated Markdown / Print)
            Menu {
                Button {
                    workspace.exportPDFDialog()
                } label: {
                    Label("导出为 PDF...", systemImage: "doc.richtext")
                }

                Button {
                    workspace.exportAnnotatedMarkdownDialog()
                } label: {
                    Label("导出带批注的 Markdown...", systemImage: "highlighter")
                }

                Divider()

                Button {
                    workspace.printDocumentSubject.send()
                } label: {
                    Label("打印...", systemImage: "printer")
                }
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            .disabled(workspace.currentDocumentURL == nil)
            .help("导出为 PDF (⌘⇧D) 或带批注的 Markdown (⌘⇧E)")

            Button {
                workspace.saveCurrentDocument()
            } label: {
                Label("保存", systemImage: workspace.isDirty ? "square.and.arrow.down.fill" : "checkmark.circle")
            }
            .disabled(workspace.currentDocumentURL == nil || !workspace.isDirty)
            .help("保存 Markdown 修改 (⌘S)")

            Button {
                workspace.showInspector.toggle()
            } label: {
                Label("批注与图片检查器", systemImage: "sidebar.right")
            }
            .help("显示 / 隐藏批注与 OCR 图片检查器 (⌘⇧I)")
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var droppedURL: URL?
                    if let data = item as? Data {
                        droppedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        droppedURL = url
                    }
                    if let url = droppedURL {
                        Task { @MainActor in
                            workspace.openExternalURL(url)
                        }
                    }
                }
                return true
            }
        }
        return false
    }
}

// MARK: - Smooth Native macOS Hairline Resize Handles (Zero AppKit NSSplitView Constraint Collisions)

private struct PaneResizeHandle: View {
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    let inverted: Bool
    @State private var isHovering = false
    @State private var cursorPushed = false
    @State private var startValue: CGFloat?

    var body: some View {
        Rectangle()
            .fill(isHovering ? Color.accentColor.opacity(0.45) : Color(nsColor: .separatorColor).opacity(0.65))
            .frame(width: 1)
            .padding(.horizontal, 2)
            .frame(width: 5)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                if hovering && !cursorPushed {
                    NSCursor.resizeLeftRight.push()
                    cursorPushed = true
                } else if !hovering && cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { gesture in
                        let base = startValue ?? value
                        if startValue == nil { startValue = base }
                        let delta = inverted ? -gesture.translation.width : gesture.translation.width
                        value = min(range.upperBound, max(range.lowerBound, base + delta))
                    }
                    .onEnded { _ in
                        startValue = nil
                    }
            )
    }
}

private struct RatioResizeHandle: View {
    @Binding var ratio: CGFloat
    let totalWidth: CGFloat
    @State private var isHovering = false
    @State private var cursorPushed = false
    @State private var startRatio: CGFloat?

    var body: some View {
        Rectangle()
            .fill(isHovering ? Color.accentColor.opacity(0.5) : Color(nsColor: .separatorColor).opacity(0.75))
            .frame(width: 1)
            .padding(.horizontal, 2)
            .frame(width: 5)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                if hovering && !cursorPushed {
                    NSCursor.resizeLeftRight.push()
                    cursorPushed = true
                } else if !hovering && cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { gesture in
                        let base = startRatio ?? ratio
                        if startRatio == nil { startRatio = base }
                        let delta = gesture.translation.width / max(1, totalWidth)
                        ratio = min(0.72, max(0.25, base + delta))
                    }
                    .onEnded { _ in
                        startRatio = nil
                    }
            )
    }
}
