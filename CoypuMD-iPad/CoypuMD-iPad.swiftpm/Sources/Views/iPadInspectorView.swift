import SwiftUI

struct iPadInspectorView: View {
    @ObservedObject var workspace: iPadWorkspaceManager
    @State private var editingId: String?
    @State private var draftNote = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $workspace.inspectorTab) {
                    Text("批注 (\(workspace.annotations.count))").tag(InspectorTab.annotations)
                    Text("OCR 图片 (\(workspace.figures.count))").tag(InspectorTab.figures)
                }
                .pickerStyle(.segmented)
                .padding()

                Divider()

                if workspace.inspectorTab == .annotations {
                    annotationsList
                } else {
                    figuresList
                }
            }
            .navigationTitle("批注与 OCR 校验")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { workspace.showInspector = false }
                }
            }
        }
    }

    private var annotationsList: some View {
        List {
            if workspace.annotations.isEmpty {
                ContentUnavailableView(
                    "暂无批注",
                    systemImage: "highlighter",
                    description: Text("用手指或 Apple Pencil 选中正文文字即可高亮与批注，保存在独立侧车文件中。")
                )
            } else {
                ForEach(workspace.annotations) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Circle().fill(item.color.swiftUIColor).frame(width: 9, height: 9)
                            Text("第 \(item.page) 页").font(.caption.bold()).foregroundStyle(.secondary)
                            Spacer()
                            Button(role: .destructive) {
                                workspace.deleteAnnotation(id: item.id)
                            } label: {
                                Image(systemName: "trash").font(.caption)
                            }
                        }
                        Button {
                            workspace.showInspector = false
                            workspace.scrollToAnnotationSubject.send(item.id)
                        } label: {
                            Text(item.quote)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(4)
                        }
                        .buttonStyle(.plain)

                        if editingId == item.id {
                            TextField("输入批注...", text: $draftNote, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                            HStack {
                                Spacer()
                                Button("取消") { editingId = nil }
                                Button("保存") {
                                    workspace.updateAnnotation(id: item.id, note: draftNote)
                                    editingId = nil
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        } else if !item.note.isEmpty {
                            Text(item.note)
                                .font(.footnote)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                                .onTapGesture {
                                    draftNote = item.note
                                    editingId = item.id
                                }
                        } else {
                            Button("添加批注...") {
                                draftNote = ""
                                editingId = item.id
                            }
                            .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var figuresList: some View {
        List {
            ForEach(workspace.figures) { fig in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: fig.missing ? "exclamationmark.triangle.fill" : "photo.fill")
                            .foregroundStyle(fig.missing ? .orange : Color.accentColor)
                        Text(fig.caption.isEmpty ? "图 \(fig.index + 1)" : fig.caption)
                            .font(.subheadline.bold())
                            .lineLimit(2)
                    }
                    Text("第 \(fig.page) 页 · \(fig.src)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        Button("定位") {
                            workspace.showInspector = false
                            workspace.scrollToFigureSubject.send(fig.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("↑ 上一页") {
                            workspace.moveFigureAcrossPage(figureLine: fig.line, direction: -1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("↓ 下一页") {
                            workspace.moveFigureAcrossPage(figureLine: fig.line, direction: 1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if fig.missing {
                            Button("关联图片") {
                                workspace.pendingRelinkImage = (fig.src, fig.line)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}
