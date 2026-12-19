import SwiftUI

struct InspectorView: View {
    @ObservedObject var workspace: WorkspaceManager
    @State private var editingNoteId: String?
    @State private var draftNoteText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $workspace.inspectorTab) {
                Text("批注 (\(workspace.annotations.count))").tag(InspectorTab.annotations)
                Text("OCR 图片 (\(workspace.figures.count))").tag(InspectorTab.figures)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider().opacity(0.5)

            switch workspace.inspectorTab {
            case .annotations:
                annotationsTab
            case .figures:
                figuresDiagnosticTab
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    // MARK: - Annotations Tab

    private var annotationsTab: some View {
        VStack(spacing: 0) {
            // Search & color filter bar
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                    TextField("搜索批注或划词...", text: $workspace.annotationSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !workspace.annotationSearchQuery.isEmpty {
                        Button {
                            workspace.annotationSearchQuery = ""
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

                HStack(spacing: 6) {
                    Button {
                        workspace.annotationColorFilter = nil
                    } label: {
                        Text("全部")
                            .font(.system(size: 11, weight: workspace.annotationColorFilter == nil ? .semibold : .regular))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(workspace.annotationColorFilter == nil ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08))
                            )
                            .foregroundStyle(workspace.annotationColorFilter == nil ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)

                    ForEach(HighlightColor.allCases) { color in
                        let selected = workspace.annotationColorFilter == color
                        Button {
                            workspace.annotationColorFilter = selected ? nil : color
                        } label: {
                            Circle()
                                .fill(color.swiftUIColor)
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle()
                                        .strokeBorder(selected ? Color.primary : Color.black.opacity(0.15), lineWidth: selected ? 2 : 0.7)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(color.label)
                    }

                    Spacer()

                    Button {
                        workspace.exportAnnotatedMarkdownDialog()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(workspace.currentDocumentURL == nil)
                    .help("导出带批注的 Markdown (⌘⇧E)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().opacity(0.5)

            let items = filteredAnnotations
            if items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "highlighter")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(workspace.annotations.isEmpty ? "暂无高亮与批注" : "无匹配批注")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("在阅读区选中任意文字即可高亮或添加批注，自动保存在侧车文件，不污染原 MD 正文。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { annotation in
                            annotationCard(annotation)
                        }
                    }
                    .padding(12)
                }
            }

            // Sidecar persistence hint footer
            Divider().opacity(0.5)
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                Text("独立侧车保存 · 原 MD 文件零侵入")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private var filteredAnnotations: [Annotation] {
        let q = workspace.annotationSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return workspace.annotations
            .filter { item in
                if let colorFilter = workspace.annotationColorFilter, item.color != colorFilter {
                    return false
                }
                if !q.isEmpty {
                    return item.quote.lowercased().contains(q) || item.note.lowercased().contains(q)
                }
                return true
            }
            .sorted { a, b in
                if a.page != b.page { return a.page < b.page }
                if a.blockLine != b.blockLine { return a.blockLine < b.blockLine }
                return a.createdAt < b.createdAt
            }
    }

    private func annotationCard(_ item: Annotation) -> some View {
        let isSelected = workspace.selectedAnnotationId == item.id
        let isEditing = editingNoteId == item.id

        return VStack(alignment: .leading, spacing: 8) {
            // Card top bar
            HStack(spacing: 6) {
                Circle()
                    .fill(item.color.swiftUIColor)
                    .frame(width: 8, height: 8)
                Text("第 \(item.page) 页")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)

                Spacer()

                // Quick color switcher dots
                HStack(spacing: 4) {
                    ForEach(HighlightColor.allCases) { c in
                        Button {
                            workspace.updateAnnotation(id: item.id, color: c)
                        } label: {
                            Circle()
                                .fill(c.swiftUIColor)
                                .frame(width: 9, height: 9)
                                .opacity(item.color == c ? 1.0 : 0.35)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    workspace.deleteAnnotation(id: item.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("删除批注")
            }

            // Highlighted quote excerpt (click to jump)
            Button {
                workspace.selectedAnnotationId = item.id
                workspace.scrollToAnnotationSubject.send(item.id)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(item.color.swiftUIColor)
                        .frame(width: 3)
                    Text(item.quote)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            // User Note section
            if isEditing {
                VStack(alignment: .trailing, spacing: 6) {
                    TextEditor(text: $draftNoteText)
                        .font(.system(size: 12))
                        .frame(minHeight: 56, maxHeight: 110)
                        .padding(4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                        )
                    HStack(spacing: 8) {
                        Button("取消") {
                            editingNoteId = nil
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                        Button("保存批注") {
                            workspace.updateAnnotation(id: item.id, note: draftNoteText)
                            editingNoteId = nil
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                }
            } else {
                if !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(item.note)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                        .onTapGesture {
                            draftNoteText = item.note
                            editingNoteId = item.id
                        }
                } else {
                    Button {
                        draftNoteText = ""
                        editingNoteId = item.id
                    } label: {
                        Label("添加批注...", systemImage: "square.and.pencil")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 0.8)
        )
    }

    // MARK: - OCR Figures Diagnostic & Placement Tab

    private var figuresDiagnosticTab: some View {
        VStack(spacing: 0) {
            // Diagnostic summary banner
            HStack(spacing: 8) {
                Image(systemName: workspace.missingFiguresCount == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(workspace.missingFiguresCount == 0 ? .green : .orange)
                    .font(.system(size: 14))
                VStack(alignment: .leading, spacing: 1) {
                    Text(workspace.missingFiguresCount == 0
                         ? "共 \(workspace.figures.count) 张图片已准确就位"
                         : "发现 \(workspace.missingFiguresCount) 张图片路径异常")
                        .font(.system(size: 12, weight: .semibold))
                    Text("支持跨页微调与一键修复 OCR 相对路径")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(10)
            .background(
                (workspace.missingFiguresCount == 0 ? Color.green : Color.orange).opacity(0.09)
            )

            Divider().opacity(0.5)

            if workspace.figures.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "photo.stack")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("未检测到图片")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("OCR 生成的 Markdown 图片（相对路径、HTML <img>、中文路径）会自动显示在此并校验页码。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(workspace.figures) { fig in
                            figureDiagnosticCard(fig)
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func figureDiagnosticCard(_ fig: FigureInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: fig.missing ? "photo.badge.exclamationmark" : "photo.fill")
                    .foregroundStyle(fig.missing ? .orange : .accentColor)
                    .font(.system(size: 13))
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(fig.caption.isEmpty ? "图 \(fig.index + 1)" : fig.caption)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(2)
                    Text("第 \(fig.page) 页 · 源码第 \(fig.line + 1) 行")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Text(fig.src)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(fig.missing ? .orange : .secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )

            // Action row: Locate, Move Up Page, Move Down Page, Relink, Reveal
            HStack(spacing: 6) {
                Button {
                    workspace.scrollToFigureSubject.send(fig.id)
                } label: {
                    Label("定位", systemImage: "scope")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    workspace.moveFigureAcrossPage(figureLine: fig.line, direction: -1)
                } label: {
                    Image(systemName: "arrow.up.doc")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("移至上一页（修正 OCR 跨页错位）")

                Button {
                    workspace.moveFigureAcrossPage(figureLine: fig.line, direction: 1)
                } label: {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("移至下一页（修正 OCR 跨页错位）")

                Spacer()

                if fig.missing {
                    Button {
                        workspace.relinkImage(oldSrc: fig.src, atLine: fig.line)
                    } label: {
                        Label("关联文件", systemImage: "link.badge.plus")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                } else if let resolved = fig.resolvedPath {
                    Button {
                        workspace.revealInFinder(resolved)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("在访达中显示原图")
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(fig.missing ? Color.orange.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
