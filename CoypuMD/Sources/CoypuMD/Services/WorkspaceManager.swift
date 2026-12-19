import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class WorkspaceManager: ObservableObject {
    // Workspace & Document
    @Published var workspaceURL: URL?
    @Published var fileTree: [FileNode] = []
    @Published var currentDocumentURL: URL?
    @Published var markdownText: String = ""
    @Published var savedMarkdownText: String = ""
    @Published var fileSearchQuery: String = ""
    @Published var tocSearchQuery: String = ""
    @Published var annotationSearchQuery: String = ""
    @Published var annotationColorFilter: HighlightColor? = nil

    // Extracted structure from rendered document
    @Published var tocItems: [TOCItem] = []
    @Published var pages: [PageInfo] = []
    @Published var figures: [FigureInfo] = []
    @Published var activeHeadingId: String?
    @Published var currentPage: Int = 1

    // Annotations (sidecar JSON)
    @Published var annotations: [Annotation] = []
    @Published var selectedAnnotationId: String?

    // UI State
    @Published var settings: ReaderSettings = ReaderSettings.load() {
        didSet { settings.save() }
    }
    @Published var viewMode: ViewMode = .reader
    @Published var sidebarTab: SidebarTab = .toc
    @Published var inspectorTab: InspectorTab = .annotations
    @Published var showSidebar: Bool = true
    @Published var showInspector: Bool = true
    @Published var showSettingsPopover: Bool = false
    @Published var showFindBar: Bool = false
    @Published var findQuery: String = ""
    @Published var editingBlock: BlockEditRequest?
    @Published var statusToast: String?
    @Published var documentRevision: Int = 0
    @Published var assetReloadToken: Int = 0

    // Undo / Redo for inline & OCR image operations
    private var undoStack: [String] = []
    private var redoStack: [String] = []
    private var autoSaveWorkItem: DispatchWorkItem?
    private var toastWorkItem: DispatchWorkItem?

    // Bridge commands to WKWebView
    let scrollToHeadingSubject = PassthroughSubject<String, Never>()
    let scrollToPageSubject = PassthroughSubject<Int, Never>()
    let scrollToFigureSubject = PassthroughSubject<String, Never>()
    let scrollToAnnotationSubject = PassthroughSubject<String, Never>()
    let scrollToLineSubject = PassthroughSubject<Int, Never>()
    let findInReaderSubject = PassthroughSubject<(String, Bool), Never>()
    let printDocumentSubject = PassthroughSubject<Void, Never>()
    let exportPDFSubject = PassthroughSubject<URL, Never>()

    private let lastWorkspaceKey = "CoypuMD.LastWorkspacePath.v1"
    private let lastDocumentKey = "CoypuMD.LastDocumentPath.v1"

    var isDirty: Bool {
        markdownText != savedMarkdownText
    }

    var canUndoEdit: Bool { !undoStack.isEmpty }
    var canRedoEdit: Bool { !redoStack.isEmpty }

    var documentTitle: String {
        currentDocumentURL?.deletingPathExtension().lastPathComponent ?? "未打开文档"
    }

    var missingFiguresCount: Int {
        figures.filter { $0.missing }.count
    }

    init() {
        restoreOrLoadSampleWorkspace()
    }

    // MARK: - Initial Workspace Discovery

    func restoreOrLoadSampleWorkspace() {
        let fm = FileManager.default

        // 1. Try previously opened workspace/file
        if let savedWS = UserDefaults.standard.string(forKey: lastWorkspaceKey),
           fm.fileExists(atPath: savedWS) {
            let wsURL = URL(fileURLWithPath: savedWS)
            openFolder(wsURL, selectFirstIfNeeded: false)
            if let savedDoc = UserDefaults.standard.string(forKey: lastDocumentKey),
               fm.fileExists(atPath: savedDoc) {
                openDocument(URL(fileURLWithPath: savedDoc))
                return
            }
            if let first = firstMarkdownFile(in: fileTree) {
                openDocument(first)
                return
            }
        }

        // 2. Discover bundled or sibling SampleOCR folder for an instant first-run experience
        var candidateDirs: [URL] = []
        let bundleDir = Bundle.main.bundleURL.deletingLastPathComponent()
        candidateDirs.append(bundleDir.appendingPathComponent("SampleOCR"))
        candidateDirs.append(bundleDir.deletingLastPathComponent().appendingPathComponent("SampleOCR"))
        if let resourceSample = Bundle.main.resourceURL?.appendingPathComponent("SampleOCR") {
            candidateDirs.append(resourceSample)
        }
        let cwdSample = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("SampleOCR")
        candidateDirs.append(cwdSample)

        for dir in candidateDirs {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
                openFolder(dir, selectFirstIfNeeded: true)
                return
            }
        }
    }

    // MARK: - Open / Create / Save

    func openFolderDialog() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "打开文件夹"
        panel.message = "选择包含 Markdown 与 OCR 图片的文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            openFolder(url, selectFirstIfNeeded: true)
            sidebarTab = .files
        }
    }

    func openFileDialog() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "md") ?? .plainText,
            UTType(filenameExtension: "markdown") ?? .plainText,
            .plainText
        ]
        panel.prompt = "打开文档"
        panel.message = "选择要阅读和批注的 Markdown 文件"
        if panel.runModal() == .OK, let url = panel.url {
            openExternalURL(url)
        }
    }

    func openExternalURL(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            openFolder(url, selectFirstIfNeeded: true)
            sidebarTab = .files
        } else {
            let parent = url.deletingLastPathComponent()
            if workspaceURL == nil || !url.path.hasPrefix(workspaceURL!.path) {
                openFolder(parent, selectFirstIfNeeded: false)
            }
            openDocument(url)
        }
    }

    func openFolder(_ url: URL, selectFirstIfNeeded: Bool) {
        workspaceURL = url
        UserDefaults.standard.set(url.path, forKey: lastWorkspaceKey)
        refreshFileTree()
        if selectFirstIfNeeded, let first = firstMarkdownFile(in: fileTree) {
            openDocument(first)
        }
    }

    func refreshFileTree() {
        guard let ws = workspaceURL else {
            fileTree = []
            return
        }
        fileTree = buildTree(at: ws, depth: 0)
    }

    func openDocument(_ url: URL) {
        // Save pending changes on previous doc if autoSave is enabled
        if isDirty && settings.autoSave {
            saveCurrentDocument(silent: true)
        }

        guard let content = Self.readTextFileWithFallback(url) else {
            showToast("无法读取文件：\(url.lastPathComponent)")
            return
        }

        currentDocumentURL = url
        UserDefaults.standard.set(url.path, forKey: lastDocumentKey)
        markdownText = content
        savedMarkdownText = content
        undoStack.removeAll()
        redoStack.removeAll()
        annotations = AnnotationStore.load(for: url)
        selectedAnnotationId = nil
        activeHeadingId = nil
        currentPage = 1
        documentRevision += 1
    }

    func createNewDocumentDialog() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "新建文档.md"
        panel.directoryURL = workspaceURL ?? currentDocumentURL?.deletingLastPathComponent()
        panel.prompt = "创建"
        if panel.runModal() == .OK, let url = panel.url {
            let template = """
            <!-- Page 1 -->
            # 新建文档

            在这里开始编写或粘贴您的 OCR Markdown 内容。

            $$
            E = mc^2
            $$
            """
            do {
                try template.write(to: url, atomically: true, encoding: .utf8)
                openExternalURL(url)
                refreshFileTree()
                viewMode = .split
                showToast("已创建 \(url.lastPathComponent)")
            } catch {
                showToast("创建失败：\(error.localizedDescription)")
            }
        }
    }

    func updateMarkdownFromEditor(_ newText: String) {
        guard newText != markdownText else { return }
        markdownText = newText
        scheduleAutoSaveIfNeeded()
    }

    func saveCurrentDocument(silent: Bool = false) {
        guard let url = currentDocumentURL else { return }
        do {
            try markdownText.write(to: url, atomically: true, encoding: .utf8)
            savedMarkdownText = markdownText
            if !silent {
                showToast("已保存 \(url.lastPathComponent)")
            }
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }

    private func scheduleAutoSaveIfNeeded() {
        autoSaveWorkItem?.cancel()
        guard settings.autoSave, currentDocumentURL != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.saveCurrentDocument(silent: true)
            }
        }
        autoSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    // MARK: - Inline Block Editing (Double-Click in Reader Mode)

    func requestBlockEdit(startLine: Int, endLine: Int, blockType: String) {
        let lines = splitLinesPreservingStructure(markdownText)
        guard !lines.isEmpty else { return }
        let safeStart = max(0, min(startLine, lines.count - 1))
        let safeEnd = max(safeStart + 1, min(endLine, lines.count))
        let slice = lines[safeStart..<safeEnd].joined(separator: "\n")
        editingBlock = BlockEditRequest(
            startLine: safeStart,
            endLine: safeEnd,
            blockType: blockType,
            originalMarkdown: slice
        )
    }

    func applyBlockEdit(_ request: BlockEditRequest, newMarkdown: String) {
        var lines = splitLinesPreservingStructure(markdownText)
        let safeStart = max(0, min(request.startLine, lines.count))
        let safeEnd = max(safeStart, min(request.endLine, lines.count))

        pushUndoSnapshot()
        let replacementLines = splitLinesPreservingStructure(newMarkdown)
        lines.replaceSubrange(safeStart..<safeEnd, with: replacementLines)
        markdownText = lines.joined(separator: "\n")
        editingBlock = nil
        documentRevision += 1

        if settings.autoSave {
            saveCurrentDocument(silent: true)
            showToast("已更新并保存")
        } else {
            showToast("已更新内容（按 ⌘S 保存）")
        }
    }

    func undoLastEdit() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(markdownText)
        markdownText = previous
        documentRevision += 1
        scheduleAutoSaveIfNeeded()
        showToast("已撤销修改")
    }

    func redoLastEdit() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(markdownText)
        markdownText = next
        documentRevision += 1
        scheduleAutoSaveIfNeeded()
        showToast("已重做修改")
    }

    private func pushUndoSnapshot() {
        undoStack.append(markdownText)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    // MARK: - OCR Image Relinking & Page Adjustment Tools

    func relinkImage(oldSrc: String, atLine line: Int) {
        guard let docURL = currentDocumentURL else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.directoryURL = docURL.deletingLastPathComponent()
        panel.prompt = "关联此图片"
        panel.message = "选择正确的本地图片以替换「\(oldSrc)」"

        guard panel.runModal() == .OK, let pickedURL = panel.url else { return }

        let docDir = docURL.deletingLastPathComponent().standardizedFileURL
        let newRelative = relativePath(from: docDir, to: pickedURL.standardizedFileURL)

        var lines = splitLinesPreservingStructure(markdownText)
        pushUndoSnapshot()

        // Prefer updating the exact line if found, otherwise replace first matching raw path
        let targetRange = max(0, line - 1)..<min(lines.count, line + 3)
        var replaced = false
        for idx in targetRange where lines[idx].contains(oldSrc) {
            lines[idx] = lines[idx].replacingOccurrences(of: oldSrc, with: newRelative)
            replaced = true
            break
        }
        if !replaced {
            markdownText = markdownText.replacingOccurrences(of: oldSrc, with: newRelative)
        } else {
            markdownText = lines.joined(separator: "\n")
        }

        assetReloadToken += 1
        documentRevision += 1
        if settings.autoSave { saveCurrentDocument(silent: true) }
        showToast("已关联图片：\(pickedURL.lastPathComponent)")
    }

    func revealInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// Moves an OCR image block (and its immediate caption line if present) across a page boundary.
    func moveFigureAcrossPage(figureLine: Int, direction: Int) {
        guard direction == -1 || direction == 1 else { return }
        var lines = splitLinesPreservingStructure(markdownText)
        guard figureLine >= 0 && figureLine < lines.count else { return }

        // Determine block extent: image line + optional adjacent caption line
        var blockStart = figureLine
        var blockEnd = figureLine + 1

        if blockEnd < lines.count {
            let nextTrim = lines[blockEnd].trimmingCharacters(in: .whitespaces)
            if isLikelyCaption(nextTrim) {
                blockEnd += 1
            } else if nextTrim.isEmpty && blockEnd + 1 < lines.count {
                let afterBlank = lines[blockEnd + 1].trimmingCharacters(in: .whitespaces)
                if isLikelyCaption(afterBlank) {
                    blockEnd += 2
                }
            }
        }
        if blockStart > 0 {
            let prevTrim = lines[blockStart - 1].trimmingCharacters(in: .whitespaces)
            if prevTrim.lowercased().hasPrefix("<figure") {
                blockStart -= 1
            }
        }
        if blockEnd < lines.count && lines[blockEnd].trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("</figure") {
            blockEnd += 1
        }

        let pageBreakIndices = lines.indices.filter { isPageBreakLine(lines[$0]) }
        guard !pageBreakIndices.isEmpty else {
            showToast("当前文档未检测到分页标记，可在源码中插入 <!-- Page 2 -->")
            return
        }

        let extracted = Array(lines[blockStart..<blockEnd])

        if direction < 0 {
            // Find the nearest page break BEFORE blockStart
            guard let prevBreak = pageBreakIndices.last(where: { $0 < blockStart }) else {
                showToast("该图片已位于第 1 页")
                return
            }
            pushUndoSnapshot()
            lines.removeSubrange(blockStart..<blockEnd)
            let insertAt = max(0, prevBreak)
            var payload = [""] + extracted + [""]
            if insertAt == 0 { payload.removeFirst() }
            lines.insert(contentsOf: payload, at: insertAt)
            markdownText = normalizeExcessBlankLines(lines.joined(separator: "\n"))
            documentRevision += 1
            if settings.autoSave { saveCurrentDocument(silent: true) }
            showToast("已将图片移至上一页（可按 ⌘Z 撤销）")
        } else {
            // Find the nearest page break AFTER blockEnd - 1
            guard let nextBreak = pageBreakIndices.first(where: { $0 >= blockEnd }) else {
                showToast("该图片已位于最后一页")
                return
            }
            pushUndoSnapshot()
            let count = blockEnd - blockStart
            lines.removeSubrange(blockStart..<blockEnd)
            let adjustedBreak = nextBreak - count
            let insertAt = min(lines.count, adjustedBreak + 1)
            lines.insert(contentsOf: [""] + extracted + [""], at: insertAt)
            markdownText = normalizeExcessBlankLines(lines.joined(separator: "\n"))
            documentRevision += 1
            if settings.autoSave { saveCurrentDocument(silent: true) }
            showToast("已将图片移至下一页（可按 ⌘Z 撤销）")
        }
    }

    // MARK: - Annotations CRUD (Sidecar JSON)

    func addAnnotation(quote: String, prefix: String, suffix: String, page: Int, blockLine: Int, color: HighlightColor, note: String) {
        let item = Annotation(
            quote: quote,
            prefix: prefix,
            suffix: suffix,
            page: page,
            blockLine: blockLine,
            color: color,
            note: note
        )
        annotations.append(item)
        selectedAnnotationId = item.id
        persistAnnotations()
        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showInspector = true
            inspectorTab = .annotations
        }
        showToast(note.isEmpty ? "已添加高亮" : "已保存批注")
    }

    func updateAnnotation(id: String, color: HighlightColor? = nil, note: String? = nil) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        if let color = color { annotations[idx].color = color }
        if let note = note { annotations[idx].note = note }
        annotations[idx].updatedAt = Date()
        persistAnnotations()
    }

    func deleteAnnotation(id: String) {
        annotations.removeAll { $0.id == id }
        if selectedAnnotationId == id { selectedAnnotationId = nil }
        persistAnnotations()
        showToast("已删除批注")
    }

    private func persistAnnotations() {
        guard let docURL = currentDocumentURL else { return }
        do {
            try AnnotationStore.save(annotations, for: docURL)
            refreshFileTree()
        } catch {
            showToast("批注保存失败：\(error.localizedDescription)")
        }
    }

    func exportPDFDialog() {
        guard let docURL = currentDocumentURL else { return }
        if viewMode == .editor {
            viewMode = .split
        }
        let stem = docURL.deletingPathExtension().lastPathComponent
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(stem).pdf"
        panel.directoryURL = docURL.deletingLastPathComponent()
        panel.prompt = "导出 PDF"
        panel.message = "将当前 Markdown 文档（含公式、表格、OCR 图片与高亮）导出为多页 PDF"

        if panel.runModal() == .OK, let dest = panel.url {
            showToast("正在生成 PDF...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.exportPDFSubject.send(dest)
            }
        }
    }

    func goToPreviousPage() {
        guard pages.count > 1 else { return }
        let target = max(1, currentPage - 1)
        currentPage = target
        scrollToPageSubject.send(target)
    }

    func goToNextPage() {
        guard pages.count > 1 else { return }
        let target = min(pages.count, currentPage + 1)
        currentPage = target
        scrollToPageSubject.send(target)
    }

    func exportAnnotatedMarkdownDialog() {
        guard let docURL = currentDocumentURL else { return }
        let stem = docURL.deletingPathExtension().lastPathComponent
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(stem)_带批注.md"
        panel.directoryURL = docURL.deletingLastPathComponent()
        panel.prompt = "导出"
        panel.message = "导出包含高亮与批注汇总的新 Markdown 文件（不会修改原文件）"

        if panel.runModal() == .OK, let dest = panel.url {
            let exported = AnnotatedMarkdownExporter.export(
                markdown: markdownText,
                annotations: annotations,
                documentTitle: documentTitle
            )
            do {
                try exported.write(to: dest, atomically: true, encoding: .utf8)
                showToast("已导出：\(dest.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Formatting Insertion Helpers

    func insertMarkdownSnippet(_ snippet: String) {
        pushUndoSnapshot()
        if !markdownText.hasSuffix("\n") && !markdownText.isEmpty {
            markdownText += "\n\n"
        }
        markdownText += snippet
        documentRevision += 1
        scheduleAutoSaveIfNeeded()
    }

    func insertImageDialog() {
        guard let docURL = currentDocumentURL else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.directoryURL = docURL.deletingLastPathComponent()
        panel.prompt = "插入图片"
        if panel.runModal() == .OK, let picked = panel.url {
            let rel = relativePath(from: docURL.deletingLastPathComponent(), to: picked)
            let caption = picked.deletingPathExtension().lastPathComponent
            insertMarkdownSnippet("\n![\(caption)](\(rel))\n*图：\(caption)*\n")
            showToast("已插入图片引用")
        }
    }

    // MARK: - Resolve Figure Status from WebView

    func updateExtractedOutline(toc: [TOCItem], pages: [PageInfo], figures: [FigureInfo]) {
        self.tocItems = toc
        self.pages = pages
        // Enrich figures with exact resolved path from Swift resolver
        self.figures = figures.map { fig in
            if fig.src.lowercased().hasPrefix("http://") || fig.src.lowercased().hasPrefix("https://") || fig.src.lowercased().hasPrefix("data:") {
                return fig
            }
            let resolved = ImagePathResolver.resolve(rawPath: fig.src, documentURL: currentDocumentURL, workspaceURL: workspaceURL)
            return FigureInfo(
                id: fig.id,
                index: fig.index,
                src: fig.src,
                resolvedPath: resolved?.path,
                caption: fig.caption,
                page: fig.page,
                line: fig.line,
                missing: resolved == nil
            )
        }
    }

    func showToast(_ message: String) {
        toastWorkItem?.cancel()
        statusToast = message
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) {
                self?.statusToast = nil
            }
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    // MARK: - Private Utilities

    private func buildTree(at directory: URL, depth: Int) -> [FileNode] {
        guard depth < 6 else { return [] }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var directories: [FileNode] = []
        var files: [FileNode] = []

        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }

            let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                let lower = name.lowercased()
                if ["images", "imgs", "assets", "figures", "node_modules", ".git", ".build"].contains(lower) {
                    continue
                }
                let children = buildTree(at: item, depth: depth + 1)
                if !children.isEmpty {
                    directories.append(FileNode(id: item, url: item, name: name, isDirectory: true, children: children))
                }
            } else {
                let ext = item.pathExtension.lowercased()
                if ["md", "markdown", "mdown", "mkd", "mdx"].contains(ext) {
                    let count = AnnotationStore.count(for: item)
                    files.append(FileNode(id: item, url: item, name: name, isDirectory: false, children: nil, annotationCount: count))
                }
            }
        }

        directories.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return directories + files
    }

    private func firstMarkdownFile(in nodes: [FileNode]) -> URL? {
        for node in nodes {
            if !node.isDirectory { return node.url }
            if let children = node.children, let found = firstMarkdownFile(in: children) {
                return found
            }
        }
        return nil
    }

    private static func readTextFileWithFallback(_ url: URL) -> String? {
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            return utf8
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        for enc in [String.Encoding.utf16, gb18030, .isoLatin1] {
            if let decoded = String(data: data, encoding: enc) {
                return decoded
            }
        }
        return nil
    }

    private func splitLinesPreservingStructure(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    private func isPageBreakLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return false }
        let patterns = [
            #"^<!--\s*(page|p\.?|第\s*\d+\s*页).*-->$"#,
            #"^\{\d+\}-{3,}$"#,
            #"^\\(pagebreak|newpage|clearpage)$"#,
            #"^<div[^>]*page-break[^>]*>.*</div>$"#,
            #"^<hr[^>]*page-break[^>]*/?>$"#,
            #"^\[page\s*\d+\]$"#
        ]
        for pat in patterns {
            if t.range(of: pat, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    private func isLikelyCaption(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty, trimmed.count < 240 else { return false }
        let stripped = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "*_ "))
        let prefixes = ["图 ", "图", "Figure ", "Fig. ", "Fig ", "表 ", "Table "]
        if prefixes.contains(where: { stripped.hasPrefix($0) }) {
            return true
        }
        if trimmed.hasPrefix("*") && trimmed.hasSuffix("*") && !trimmed.hasPrefix("**") {
            return true
        }
        return false
    }

    private func normalizeExcessBlankLines(_ text: String) -> String {
        text.replacingOccurrences(of: #"\n{4,}"#, with: "\n\n\n", options: .regularExpression)
    }

    private func relativePath(from baseDir: URL, to target: URL) -> String {
        let baseComps = baseDir.standardizedFileURL.pathComponents
        let targetComps = target.standardizedFileURL.pathComponents
        var i = 0
        while i < baseComps.count && i < targetComps.count && baseComps[i] == targetComps[i] {
            i += 1
        }
        let ups = Array(repeating: "..", count: baseComps.count - i)
        let downs = targetComps[i...]
        let rel = (ups + downs).joined(separator: "/")
        return rel.isEmpty ? target.lastPathComponent : rel
    }
}
