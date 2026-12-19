import SwiftUI

struct SidebarView: View {
    @ObservedObject var workspace: WorkspaceManager

    var body: some View {
        VStack(spacing: 0) {
            // Apple OS segmented tab switcher
            Picker("", selection: $workspace.sidebarTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Label(tab.label, systemImage: tab.systemImage)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Tab subtitle label bar
            HStack(spacing: 6) {
                Text(tabHeaderTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if workspace.sidebarTab == .files {
                    Button {
                        workspace.refreshFileTree()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("刷新文件夹")

                    Button {
                        workspace.openFolderDialog()
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("切换文件夹 (⌘⇧O)")
                } else if workspace.sidebarTab == .toc {
                    Text("\(workspace.tocItems.count) 项")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("\(workspace.pages.count) 页 · \(workspace.figures.count) 图")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            Divider().opacity(0.5)

            switch workspace.sidebarTab {
            case .files:
                filesTab
            case .toc:
                tocTab
            case .pages:
                pagesAndFiguresTab
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    private var tabHeaderTitle: String {
        switch workspace.sidebarTab {
        case .files:
            return workspace.workspaceURL?.lastPathComponent ?? "工作区文件"
        case .toc:
            return "文档目录大纲"
        case .pages:
            return "OCR 分页与插图"
        }
    }

    // MARK: - Tab 1: Files Tree

    private var filesTab: some View {
        VStack(spacing: 0) {
            searchField(text: $workspace.fileSearchQuery, placeholder: "筛选 Markdown 文件...")

            if workspace.fileTree.isEmpty {
                emptySidebarPlaceholder(
                    icon: "folder.badge.questionmark",
                    title: "尚未打开文件夹",
                    subtitle: "打开包含 .md 文档和 OCR 图片的目录，或直接拖入窗口。",
                    buttonTitle: "打开文件夹",
                    action: { workspace.openFolderDialog() }
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredFileNodes(workspace.fileTree)) { node in
                            FileTreeRow(node: node, depth: 0, workspace: workspace)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private func filteredFileNodes(_ nodes: [FileNode]) -> [FileNode] {
        let query = workspace.fileSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return nodes }
        return nodes.compactMap { node in
            if node.isDirectory {
                let kids = filteredFileNodes(node.children ?? [])
                guard !kids.isEmpty else { return nil }
                var copy = node
                copy.children = kids
                return copy
            } else {
                return node.name.lowercased().contains(query) ? node : nil
            }
        }
    }

    // MARK: - Tab 2: TOC Outline

    private var tocTab: some View {
        VStack(spacing: 0) {
            searchField(text: $workspace.tocSearchQuery, placeholder: "快速定位标题...")

            let filtered = filteredTOC
            if filtered.isEmpty {
                emptySidebarPlaceholder(
                    icon: "list.bullet.indent",
                    title: workspace.tocItems.isEmpty ? "暂无目录标题" : "无匹配标题",
                    subtitle: workspace.tocItems.isEmpty ? "文档中使用 # ~ ###### 标题后，此处将自动生成层级目录。" : "尝试更换关键词搜索。",
                    buttonTitle: nil,
                    action: {}
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filtered) { item in
                            tocRow(item)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private var filteredTOC: [TOCItem] {
        let q = workspace.tocSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return workspace.tocItems }
        return workspace.tocItems.filter { $0.text.lowercased().contains(q) }
    }

    private func tocRow(_ item: TOCItem) -> some View {
        let isActive = workspace.activeHeadingId == item.id
        let indent = CGFloat(max(0, item.level - 1)) * 12.0

        return Button {
            workspace.activeHeadingId = item.id
            workspace.scrollToHeadingSubject.send(item.id)
        } label: {
            HStack(spacing: 6) {
                if item.level > 1 {
                    Rectangle()
                        .fill(isActive ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.2))
                        .frame(width: 1.5, height: 14)
                        .padding(.leading, indent - 6)
                }
                Text(item.text)
                    .font(.system(
                        size: item.level == 1 ? 13 : (item.level == 2 ? 12.5 : 12),
                        weight: item.level <= 2 ? .medium : .regular
                    ))
                    .foregroundStyle(isActive ? Color.accentColor : (item.level == 1 ? .primary : .secondary))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 4)

                Text("P.\(item.page)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary.opacity(0.7))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule().fill(isActive ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08))
                    )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5.5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isActive ? Color.accentColor.opacity(0.12) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 3: Pages & Figures

    private var pagesAndFiguresTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Pages section
                VStack(alignment: .leading, spacing: 6) {
                    Text("页面导航 (\(workspace.pages.count))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)

                    if workspace.pages.isEmpty {
                        Text("打开文档后自动识别 OCR 分页")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 12)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(workspace.pages) { page in
                                pageRow(page)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                }

                Divider().padding(.horizontal, 12).opacity(0.5)

                // Figures index section
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("插图索引 (\(workspace.figures.count))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if workspace.missingFiguresCount > 0 {
                            Text("\(workspace.missingFiguresCount) 缺失")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.orange.opacity(0.15)))
                        }
                    }
                    .padding(.horizontal, 12)

                    if workspace.figures.isEmpty {
                        Text("当前文档不包含图片")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 12)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(workspace.figures) { fig in
                                figureRow(fig)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                }
            }
            .padding(.vertical, 10)
        }
    }

    private func pageRow(_ page: PageInfo) -> some View {
        let isCurrent = workspace.currentPage == page.page
        return Button {
            workspace.currentPage = page.page
            workspace.scrollToPageSubject.send(page.page)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11))
                        .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    Text(page.label)
                        .font(.system(size: 12.5, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    Spacer()
                    if page.figureCount > 0 {
                        Label("\(page.figureCount)", systemImage: "photo")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.secondary.opacity(0.1)))
                    }
                }
                if !page.preview.isEmpty {
                    Text(page.preview)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isCurrent ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isCurrent ? Color.accentColor.opacity(0.3) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func figureRow(_ fig: FigureInfo) -> some View {
        Button {
            workspace.scrollToFigureSubject.send(fig.id)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: fig.missing ? "exclamationmark.triangle.fill" : "photo.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(fig.missing ? .orange : .accentColor)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    Text(fig.caption.isEmpty ? (fig.src as NSString).lastPathComponent : fig.caption)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 6) {
                        Text("第 \(fig.page) 页")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(fig.missing ? "路径缺失" : "已锚定")
                            .font(.system(size: 10.5))
                            .foregroundStyle(fig.missing ? .orange : .green)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fig.missing ? Color.orange.opacity(0.08) : Color.secondary.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func searchField(text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func emptySidebarPlaceholder(
        icon: String,
        title: String,
        subtitle: String,
        buttonTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
            if let buttonTitle = buttonTitle {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

private struct FileTreeRow: View {
    let node: FileNode
    let depth: Int
    @ObservedObject var workspace: WorkspaceManager
    @State private var isExpanded: Bool = true

    var body: some View {
        if node.isDirectory {
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 12)
                        Image(systemName: isExpanded ? "folder.fill" : "folder")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                        Text(node.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.leading, CGFloat(depth) * 14 + 6)
                    .padding(.trailing, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isExpanded, let children = node.children {
                    ForEach(children) { child in
                        FileTreeRow(node: child, depth: depth + 1, workspace: workspace)
                    }
                }
            }
        } else {
            let isSelected = workspace.currentDocumentURL?.standardizedFileURL == node.url.standardizedFileURL
            Button {
                workspace.openDocument(node.url)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.richtext")
                        .font(.system(size: 12))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    Text(node.displayName)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if node.annotationCount > 0 {
                        Text("\(node.annotationCount)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(isSelected ? .white : .secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
                            )
                    }
                }
                .padding(.leading, CGFloat(depth) * 14 + 14)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.13) : Color.clear)
                )
            }
            .buttonStyle(.plain)
        }
    }
}
