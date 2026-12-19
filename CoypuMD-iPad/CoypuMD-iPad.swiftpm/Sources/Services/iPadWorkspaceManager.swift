import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class iPadWorkspaceManager: ObservableObject {
    @Published var workspaceURL: URL?
    @Published var fileTree: [FileNode] = []
    @Published var currentDocumentURL: URL?
    @Published var markdownText: String = ""
    @Published var savedMarkdownText: String = ""
    @Published var fileSearchQuery: String = ""
    @Published var tocSearchQuery: String = ""
    @Published var annotationSearchQuery: String = ""
    @Published var annotationColorFilter: HighlightColor? = nil

    @Published var tocItems: [TOCItem] = []
    @Published var pages: [PageInfo] = []
    @Published var figures: [FigureInfo] = []
    @Published var activeHeadingId: String?
    @Published var currentPage: Int = 1

    @Published var annotations: [Annotation] = []
    @Published var selectedAnnotationId: String?

    @Published var settings: ReaderSettings = ReaderSettings.load() {
        didSet { settings.save() }
    }
    @Published var viewMode: ViewMode = .reader
    @Published var sidebarTab: SidebarTab = .toc
    @Published var inspectorTab: InspectorTab = .annotations
    @Published var showInspector: Bool = false
    @Published var showSettingsPopover: Bool = false
    @Published var showFindBar: Bool = false
    @Published var findQuery: String = ""
    @Published var editingBlock: BlockEditRequest?
    @Published var statusToast: String?
    @Published var documentRevision: Int = 0
    @Published var assetReloadToken: Int = 0

    // iPadOS modal pickers & share sheet
    @Published var showFolderPicker: Bool = false
    @Published var showFilePicker: Bool = false
    @Published var pendingRelinkImage: (src: String, line: Int)?
    @Published var shareItems: [URL]?

    private var activeSecurityScopedURLs: [URL] = []
    private var undoStack: [String] = []
    private var redoStack: [String] = []
    private var autoSaveWorkItem: DispatchWorkItem?
    private var toastWorkItem: DispatchWorkItem?

    let scrollToHeadingSubject = PassthroughSubject<String, Never>()
    let scrollToPageSubject = PassthroughSubject<Int, Never>()
    let scrollToFigureSubject = PassthroughSubject<String, Never>()
    let scrollToAnnotationSubject = PassthroughSubject<String, Never>()
    let findInReaderSubject = PassthroughSubject<(String, Bool), Never>()
    let exportPDFSubject = PassthroughSubject<String, Never>()

    private let workspaceBookmarkKey = "CoypuMD.iPad.WorkspaceBookmark.v1"

    var isDirty: Bool { markdownText != savedMarkdownText }
    var canUndoEdit: Bool { !undoStack.isEmpty }
    var canRedoEdit: Bool { !redoStack.isEmpty }
    var documentTitle: String {
        currentDocumentURL?.deletingPathExtension().lastPathComponent ?? "CoypuMD"
    }
    var missingFiguresCount: Int {
        figures.filter { $0.missing }.count
    }

    init() {
        bootstrapWorkspace()
    }

    // MARK: - Initial Sample Provisioning & Security-Scoped Bookmark Restoration

    func bootstrapWorkspace() {
        let fm = FileManager.default
        if let bookmarkData = UserDefaults.standard.data(forKey: workspaceBookmarkKey) {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                if url.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURLs.append(url)
                }
                if fm.fileExists(atPath: url.path) {
                    openFolder(url, selectFirstIfNeeded: true)
                    return
                }
            }
        }

        // Copy bundled SampleOCR into iPad's Documents/SampleOCR so Files.app & annotations are writable
        let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let sampleDest = docsDir.appendingPathComponent("SampleOCR")
        if !fm.fileExists(atPath: sampleDest.path),
           let bundledSample = Bundle.module.url(forResource: "SampleOCR", withExtension: nil) {
            try? fm.copyItem(at: bundledSample, to: sampleDest)
        }
        if fm.fileExists(atPath: sampleDest.path) {
            openFolder(sampleDest, selectFirstIfNeeded: true)
        } else {
            openFolder(docsDir, selectFirstIfNeeded: true)
        }
    }

    func handlePickedFolder(_ url: URL) {
        if url.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs.append(url)
        }
        if let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: workspaceBookmarkKey)
        }
        openFolder(url, selectFirstIfNeeded: true)
        sidebarTab = .files
        showToast("已打开文件夹：\(url.lastPathComponent)")
    }

    func handlePickedFile(_ url: URL) {
        if url.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs.append(url)
        }
        let parent = url.deletingLastPathComponent()
        if workspaceURL == nil || !url.path.hasPrefix(workspaceURL!.path) {
            openFolder(parent, selectFirstIfNeeded: false)
        }
        openDocument(url)
    }

    func openFolder(_ url: URL, selectFirstIfNeeded: Bool) {
        workspaceURL = url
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
        if isDirty && settings.autoSave {
            saveCurrentDocument(silent: true)
        }
        guard let content = Self.readTextFileWithFallback(url) else {
            showToast("无法读取文档：\(url.lastPathComponent)")
            return
        }
        currentDocumentURL = url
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
            if !silent { showToast("已保存 \(url.lastPathComponent)") }
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }

    private func scheduleAutoSaveIfNeeded() {
        autoSaveWorkItem?.cancel()
        guard settings.autoSave, currentDocumentURL != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.saveCurrentDocument(silent: true) }
        }
        autoSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    // MARK: - Block Editing & Undo

    func requestBlockEdit(startLine: Int, endLine: Int, blockType: String) {
        let lines = splitLines(markdownText)
        guard !lines.isEmpty else { return }
        let s = max(0, min(startLine, lines.count - 1))
        let e = max(s + 1, min(endLine, lines.count))
        editingBlock = BlockEditRequest(
            startLine: s,
            endLine: e,
            blockType: blockType,
            originalMarkdown: lines[s..<e].joined(separator: "\n")
        )
    }

    func applyBlockEdit(_ request: BlockEditRequest, newMarkdown: String) {
        var lines = splitLines(markdownText)
        let s = max(0, min(request.startLine, lines.count))
        let e = max(s, min(request.endLine, lines.count))
        pushUndo()
        lines.replaceSubrange(s..<e, with: splitLines(newMarkdown))
        markdownText = lines.joined(separator: "\n")
        editingBlock = nil
        documentRevision += 1
        if settings.autoSave {
            saveCurrentDocument(silent: true)
            showToast("已更新并保存")
        } else {
            showToast("已更新内容")
        }
    }

    func undoLastEdit() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(markdownText)
        markdownText = prev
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

    private func pushUndo() {
        undoStack.append(markdownText)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    // MARK: - OCR Image Relink & Cross-Page Fix

    func handleRelinkImagePicked(_ pickedURL: URL) {
        guard let pending = pendingRelinkImage, let docURL = currentDocumentURL else { return }
        pendingRelinkImage = nil
        if pickedURL.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs.append(pickedURL)
        }
        // Copy into doc's images/ folder on iPad so access persists cleanly
        let docDir = docURL.deletingLastPathComponent()
        let imagesDir = docDir.appendingPathComponent("images")
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        let dest = imagesDir.appendingPathComponent(pickedURL.lastPathComponent)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.copyItem(at: pickedURL, to: dest)
        }
        let rel = "images/\(pickedURL.lastPathComponent)"
        var lines = splitLines(markdownText)
        pushUndo()
        let range = max(0, pending.line - 1)..<min(lines.count, pending.line + 3)
        var replaced = false
        for idx in range where lines[idx].contains(pending.src) {
            lines[idx] = lines[idx].replacingOccurrences(of: pending.src, with: rel)
            replaced = true
            break
        }
        markdownText = replaced ? lines.joined(separator: "\n") : markdownText.replacingOccurrences(of: pending.src, with: rel)
        assetReloadToken += 1
        documentRevision += 1
        if settings.autoSave { saveCurrentDocument(silent: true) }
        showToast("已重新关联图片：\(pickedURL.lastPathComponent)")
    }

    func moveFigureAcrossPage(figureLine: Int, direction: Int) {
        guard direction == -1 || direction == 1 else { return }
        var lines = splitLines(markdownText)
        guard figureLine >= 0 && figureLine < lines.count else { return }

        var blockStart = figureLine
        var blockEnd = figureLine + 1
        if blockEnd < lines.count && isLikelyCaption(lines[blockEnd].trimmingCharacters(in: .whitespaces)) {
            blockEnd += 1
        } else if blockEnd + 1 < lines.count && lines[blockEnd].trimmingCharacters(in: .whitespaces).isEmpty && isLikelyCaption(lines[blockEnd + 1].trimmingCharacters(in: .whitespaces)) {
            blockEnd += 2
        }

        let breaks = lines.indices.filter { isPageBreakLine(lines[$0]) }
        guard !breaks.isEmpty else {
            showToast("当前文档未检测到分页标记")
            return
        }
        let extracted = Array(lines[blockStart..<blockEnd])

        if direction < 0 {
            guard let prevBreak = breaks.last(where: { $0 < blockStart }) else {
                showToast("该图片已位于第 1 页")
                return
            }
            pushUndo()
            lines.removeSubrange(blockStart..<blockEnd)
            let insertAt = max(0, prevBreak)
            lines.insert(contentsOf: [""] + extracted + [""], at: insertAt)
            markdownText = lines.joined(separator: "\n")
            documentRevision += 1
            if settings.autoSave { saveCurrentDocument(silent: true) }
            showToast("已移至上一页")
        } else {
            guard let nextBreak = breaks.first(where: { $0 >= blockEnd }) else {
                showToast("该图片已位于最后一页")
                return
            }
            pushUndo()
            let count = blockEnd - blockStart
            lines.removeSubrange(blockStart..<blockEnd)
            let insertAt = min(lines.count, nextBreak - count + 1)
            lines.insert(contentsOf: [""] + extracted + [""], at: insertAt)
            markdownText = lines.joined(separator: "\n")
            documentRevision += 1
            if settings.autoSave { saveCurrentDocument(silent: true) }
            showToast("已移至下一页")
        }
    }

    // MARK: - Annotations CRUD & Export (PDF + Annotated MD via iPadOS Share Sheet)

    func addAnnotation(quote: String, prefix: String, suffix: String, page: Int, blockLine: Int, color: HighlightColor, note: String) {
        let item = Annotation(quote: quote, prefix: prefix, suffix: suffix, page: page, blockLine: blockLine, color: color, note: note)
        annotations.append(item)
        selectedAnnotationId = item.id
        persistAnnotations()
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
        guard let url = currentDocumentURL else { return }
        try? AnnotationStore.save(annotations, for: url)
        refreshFileTree()
    }

    func exportAnnotatedMarkdown() {
        let exported = AnnotatedMarkdownExporter.export(markdown: markdownText, annotations: annotations, documentTitle: documentTitle)
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(documentTitle)_带批注.md")
        do {
            try exported.write(to: tempURL, atomically: true, encoding: .utf8)
            shareItems = [tempURL]
        } catch {
            showToast("导出失败：\(error.localizedDescription)")
        }
    }

    func triggerExportPDF() {
        if viewMode == .editor { viewMode = .split }
        showToast("正在生成多页 PDF...")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self else { return }
            self.exportPDFSubject.send(self.documentTitle)
        }
    }

    func updateExtractedOutline(toc: [TOCItem], pages: [PageInfo], figures: [FigureInfo]) {
        self.tocItems = toc
        self.pages = pages
        self.figures = figures.map { fig in
            if fig.src.lowercased().hasPrefix("http://") || fig.src.lowercased().hasPrefix("https://") || fig.src.lowercased().hasPrefix("data:") {
                return fig
            }
            let resolved = ImagePathResolver.resolve(rawPath: fig.src, documentURL: currentDocumentURL, workspaceURL: workspaceURL)
            return FigureInfo(id: fig.id, index: fig.index, src: fig.src, resolvedPath: resolved?.path, caption: fig.caption, page: fig.page, line: fig.line, missing: resolved == nil)
        }
    }

    func showToast(_ message: String) {
        toastWorkItem?.cancel()
        statusToast = message
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) { self?.statusToast = nil }
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    // MARK: - Helpers

    private func buildTree(at directory: URL, depth: Int) -> [FileNode] {
        guard depth < 6 else { return [] }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var dirs: [FileNode] = []
        var files: [FileNode] = []
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey])
            if vals?.isDirectory == true {
                if ["images", "imgs", "assets", "figures"].contains(name.lowercased()) { continue }
                let kids = buildTree(at: item, depth: depth + 1)
                if !kids.isEmpty {
                    dirs.append(FileNode(id: item, url: item, name: name, isDirectory: true, children: kids))
                }
            } else if ["md", "markdown", "mdown", "mkd", "mdx"].contains(item.pathExtension.lowercased()) {
                files.append(FileNode(id: item, url: item, name: name, isDirectory: false, children: nil, annotationCount: AnnotationStore.count(for: item)))
            }
        }
        dirs.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return dirs + files
    }

    private func firstMarkdownFile(in nodes: [FileNode]) -> URL? {
        for node in nodes {
            if !node.isDirectory { return node.url }
            if let kids = node.children, let found = firstMarkdownFile(in: kids) { return found }
        }
        return nil
    }

    private static func readTextFileWithFallback(_ url: URL) -> String? {
        if let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        for enc in [String.Encoding.utf16, gb18030, .isoLatin1] {
            if let s = String(data: data, encoding: enc) { return s }
        }
        return nil
    }

    private func splitLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    }

    private func isPageBreakLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        let pats = [#"^<!--\s*(page|p\.?|第\s*\d+\s*页).*-->$"#, #"^\{\d+\}-{3,}$"#, #"^\\(pagebreak|newpage|clearpage)$"#, #"^<div[^>]*page-break"#, #"^<hr[^>]*page-break"#]
        return pats.contains { t.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    private func isLikelyCaption(_ t: String) -> Bool {
        guard !t.isEmpty, t.count < 240 else { return false }
        let s = t.trimmingCharacters(in: CharacterSet(charactersIn: "*_ "))
        return ["图 ", "图", "Figure ", "Fig. ", "Fig ", "表 ", "Table "].contains(where: { s.hasPrefix($0) })
            || (t.hasPrefix("*") && t.hasSuffix("*") && !t.hasPrefix("**"))
    }
}
