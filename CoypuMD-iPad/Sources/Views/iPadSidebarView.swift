import SwiftUI

struct iPadSidebarView: View {
    @ObservedObject var workspace: iPadWorkspaceManager

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $workspace.sidebarTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Label(tab.label, systemImage: tab.systemImage).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            switch workspace.sidebarTab {
            case .files:
                filesList
            case .toc:
                tocList
            case .pages:
                pagesAndFiguresList
            }
        }
        .navigationTitle("CoypuMD")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    workspace.showFilePicker = true
                } label: {
                    Image(systemName: "doc.badge.plus")
                }
                Button {
                    workspace.showFolderPicker = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
            }
        }
    }

    private var filesList: some View {
        List {
            if workspace.fileTree.isEmpty {
                ContentUnavailableView(
                    "暂无 Markdown 文件",
                    systemImage: "folder",
                    description: Text("点击右上角按钮从「文件」或 iCloud 云盘打开文件夹或 .md 文档")
                )
            } else {
                ForEach(workspace.fileTree) { node in
                    iPadFileNodeRow(node: node, workspace: workspace)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var tocList: some View {
        List {
            if workspace.tocItems.isEmpty {
                ContentUnavailableView("暂无目录标题", systemImage: "list.bullet.indent")
            } else {
                ForEach(workspace.tocItems) { item in
                    let active = workspace.activeHeadingId == item.id
                    Button {
                        workspace.activeHeadingId = item.id
                        workspace.scrollToHeadingSubject.send(item.id)
                    } label: {
                        HStack {
                            Text(item.text)
                                .font(.system(size: item.level == 1 ? 15 : 14, weight: item.level <= 2 ? .semibold : .regular))
                                .foregroundStyle(active ? Color.accentColor : .primary)
                                .padding(.leading, CGFloat(max(0, item.level - 1)) * 12)
                            Spacer()
                            Text("P.\(item.page)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var pagesAndFiguresList: some View {
        List {
            Section("OCR 分页 (\(workspace.pages.count))") {
                ForEach(workspace.pages) { page in
                    Button {
                        workspace.currentPage = page.page
                        workspace.scrollToPageSubject.send(page.page)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(page.label)
                                    .font(.subheadline.weight(workspace.currentPage == page.page ? .semibold : .regular))
                                    .foregroundStyle(workspace.currentPage == page.page ? Color.accentColor : .primary)
                                Spacer()
                                if page.figureCount > 0 {
                                    Label("\(page.figureCount)", systemImage: "photo")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if !page.preview.isEmpty {
                                Text(page.preview)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            Section("插图索引 (\(workspace.figures.count))") {
                ForEach(workspace.figures) { fig in
                    Button {
                        workspace.scrollToFigureSubject.send(fig.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: fig.missing ? "exclamationmark.triangle.fill" : "photo.fill")
                                .foregroundStyle(fig.missing ? .orange : Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fig.caption.isEmpty ? (fig.src as NSString).lastPathComponent : fig.caption)
                                    .font(.subheadline)
                                    .lineLimit(2)
                                Text("第 \(fig.page) 页 · \(fig.missing ? "路径缺失" : "已锚定")")
                                    .font(.caption2)
                                    .foregroundStyle(fig.missing ? .orange : .green)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct iPadFileNodeRow: View {
    let node: FileNode
    @ObservedObject var workspace: iPadWorkspaceManager

    var body: some View {
        if node.isDirectory, let kids = node.children {
            DisclosureGroup {
                ForEach(kids) { child in
                    iPadFileNodeRow(node: child, workspace: workspace)
                }
            } label: {
                Label(node.name, systemImage: "folder.fill")
            }
        } else {
            let selected = workspace.currentDocumentURL?.standardizedFileURL == node.url.standardizedFileURL
            Button {
                workspace.openDocument(node.url)
            } label: {
                HStack {
                    Label(node.displayName, systemImage: "doc.richtext")
                        .foregroundStyle(selected ? Color.accentColor : .primary)
                        .fontWeight(selected ? .semibold : .regular)
                    Spacer()
                    if node.annotationCount > 0 {
                        Text("\(node.annotationCount)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                    }
                }
            }
        }
    }
}
