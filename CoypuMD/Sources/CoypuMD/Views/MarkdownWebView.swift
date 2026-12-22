import AppKit
import Combine
import SwiftUI
import WebKit

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// AutoLayout-free host container preventing macOS SwiftUI / AppKit `_postWindowNeedsUpdateConstraints` loops.
final class WebViewHostContainer: NSView {
    let webView: WKWebView

    init(configuration: WKWebViewConfiguration) {
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        self.autoresizesSubviews = true
        self.translatesAutoresizingMaskIntoConstraints = true
        self.webView.translatesAutoresizingMaskIntoConstraints = true
        self.webView.autoresizingMask = [.width, .height]
        self.webView.frame = self.bounds
        self.addSubview(self.webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        if webView.frame != bounds {
            webView.frame = bounds
        }
    }
}

struct MarkdownWebView: NSViewRepresentable {
    @ObservedObject var workspace: WorkspaceManager

    func makeCoordinator() -> Coordinator {
        Coordinator(workspace: workspace)
    }

    func makeNSView(context: Context) -> WebViewHostContainer {
        let webAssetsRoot = Self.locateWebAssetsRoot()
        let schemeHandler = LocalAssetSchemeHandler(webAssetsRoot: webAssetsRoot)
        schemeHandler.updateContext(documentURL: workspace.currentDocumentURL, workspaceURL: workspace.workspaceURL)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: LocalAssetSchemeHandler.scheme)
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")

        let contentController = WKUserContentController()
        contentController.add(WeakScriptMessageHandler(context.coordinator), name: "coypu")
        config.userContentController = contentController

        let container = WebViewHostContainer(configuration: config)
        let webView = container.webView
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")

        context.coordinator.webView = webView
        context.coordinator.schemeHandler = schemeHandler
        context.coordinator.bindWorkspaceSubjects()

        if let url = URL(string: "\(LocalAssetSchemeHandler.scheme)://bundle/reader.html") {
            webView.load(URLRequest(url: url))
        }
        return container
    }

    func updateNSView(_ container: WebViewHostContainer, context: Context) {
        context.coordinator.schemeHandler?.updateContext(
            documentURL: workspace.currentDocumentURL,
            workspaceURL: workspace.workspaceURL
        )
        context.coordinator.schedulePushStateIfNeeded()
    }

    /// Explicitly accept SwiftUI's proposed size so AppKit never probes fittingSize during display cycles.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WebViewHostContainer, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 480))
    }

    static func dismantleNSView(_ nsView: WebViewHostContainer, coordinator: Coordinator) {
        coordinator.teardown()
        nsView.webView.navigationDelegate = nil
        nsView.webView.configuration.userContentController.removeScriptMessageHandler(forName: "coypu")
        nsView.webView.stopLoading()
    }

    static func locateWebAssetsRoot() -> URL {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL?.appendingPathComponent("WebAssets"),
           fm.fileExists(atPath: res.appendingPathComponent("reader.html").path) {
            return res
        }
        let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent()
        let candidates = [
            bundleParent.appendingPathComponent("CoypuMD/Resources/WebAssets"),
            bundleParent.appendingPathComponent("Resources/WebAssets"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("CoypuMD/Resources/WebAssets"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Resources/WebAssets")
        ]
        for dir in candidates {
            if fm.fileExists(atPath: dir.appendingPathComponent("reader.html").path) {
                return dir
            }
        }
        return Bundle.main.resourceURL ?? URL(fileURLWithPath: fm.currentDirectoryPath)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let workspace: WorkspaceManager
        weak var webView: WKWebView?
        var schemeHandler: LocalAssetSchemeHandler?

        private var isPageReady = false
        private var cancellables = Set<AnyCancellable>()
        private var lastPushedMarkdown: String = ""
        private var lastPushedDocPath: String = ""
        private var lastPushedSettings: ReaderSettings?
        private var lastPushedAnnotationsJSON: String = ""
        private var lastPushedAssetToken: Int = -1
        private var bridgePayloadSeq: Int = 0
        private var renderDebounceWorkItem: DispatchWorkItem?

        init(workspace: WorkspaceManager) {
            self.workspace = workspace
            super.init()
        }

        func teardown() {
            renderDebounceWorkItem?.cancel()
            renderDebounceWorkItem = nil
            cancellables.removeAll()
        }

        func bindWorkspaceSubjects() {
            cancellables.removeAll()

            workspace.scrollToHeadingSubject
                .sink { [weak self] id in
                    self?.callJS("window.CoypuReader && window.CoypuReader.scrollToHeading(\(Self.jsString(id)));")
                }
                .store(in: &cancellables)

            workspace.scrollToPageSubject
                .sink { [weak self] page in
                    self?.callJS("window.CoypuReader && window.CoypuReader.scrollToPage(\(page));")
                }
                .store(in: &cancellables)

            workspace.scrollToFigureSubject
                .sink { [weak self] id in
                    self?.callJS("window.CoypuReader && window.CoypuReader.scrollToFigure(\(Self.jsString(id)));")
                }
                .store(in: &cancellables)

            workspace.scrollToAnnotationSubject
                .sink { [weak self] id in
                    self?.callJS("window.CoypuReader && window.CoypuReader.scrollToAnnotation(\(Self.jsString(id)));")
                }
                .store(in: &cancellables)

            workspace.findInReaderSubject
                .sink { [weak self] query, backwards in
                    self?.callJS("window.CoypuReader && window.CoypuReader.findText(\(Self.jsString(query)), \(backwards ? "true" : "false"));")
                }
                .store(in: &cancellables)

            workspace.printDocumentSubject
                .sink { [weak self] in
                    guard let wv = self?.webView else { return }
                    let printInfo = Self.makeDocumentPrintInfo()
                    let op = wv.printOperation(with: printInfo)
                    op.showsPrintPanel = true
                    op.showsProgressPanel = true
                    if let window = wv.window {
                        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
                    }
                }
                .store(in: &cancellables)

            workspace.exportPDFSubject
                .sink { [weak self] destURL in
                    self?.exportToPDF(destinationURL: destURL)
                }
                .store(in: &cancellables)
        }

        private static func makeDocumentPrintInfo() -> NSPrintInfo {
            let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
            printInfo.paperSize = NSSize(width: 595.28, height: 841.89) // Standard A4
            printInfo.leftMargin = 32
            printInfo.rightMargin = 32
            printInfo.topMargin = 36
            printInfo.bottomMargin = 36
            printInfo.horizontalPagination = .fit
            printInfo.verticalPagination = .automatic
            printInfo.isHorizontallyCentered = true
            printInfo.isVerticallyCentered = false
            return printInfo
        }

        private var pendingPDFDestination: URL?

        private func exportToPDF(destinationURL: URL) {
            guard let wv = webView else {
                workspace.showToast("请先切换至阅读或分屏视图后再导出 PDF")
                return
            }

            // Ensure all progressively-loaded sections of large textbooks are hydrated before PDF pagination
            wv.evaluateJavaScript("window.CoypuReader && window.CoypuReader.hydrateAllSync();") { [weak self] _, _ in
                Task { @MainActor in
                    self?.runPDFPrintOperation(webView: wv, destinationURL: destinationURL)
                }
            }
        }

        private func runPDFPrintOperation(webView wv: WKWebView, destinationURL: URL) {
            let printInfo = Self.makeDocumentPrintInfo()
            printInfo.jobDisposition = .save
            printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = destinationURL

            let op = wv.printOperation(with: printInfo)
            op.showsPrintPanel = false
            op.showsProgressPanel = true
            pendingPDFDestination = destinationURL

            if let window = wv.window {
                op.runModal(
                    for: window,
                    delegate: self,
                    didRun: #selector(pdfExportOperationDidRun(_:success:contextInfo:)),
                    contextInfo: nil
                )
            } else {
                let ok = op.run()
                finishPDFExport(success: ok)
            }
        }

        @objc private func pdfExportOperationDidRun(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
            finishPDFExport(success: success)
        }

        private func finishPDFExport(success: Bool) {
            guard let dest = pendingPDFDestination else { return }
            pendingPDFDestination = nil
            if success && FileManager.default.fileExists(atPath: dest.path) {
                workspace.showToast("已导出 PDF：\(dest.lastPathComponent)")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } else {
                workspace.showToast("导出 PDF 失败，请重试")
            }
        }

        func schedulePushStateIfNeeded() {
            guard isPageReady else { return }

            let docPath = workspace.currentDocumentURL?.path ?? ""
            let md = workspace.markdownText
            let settings = workspace.settings
            let annotationsJSON = encodeAnnotationsJSON(workspace.annotations)
            let assetToken = workspace.assetReloadToken

            let docChanged = docPath != lastPushedDocPath
            let mdChanged = md != lastPushedMarkdown || assetToken != lastPushedAssetToken
            let settingsChanged = settings != lastPushedSettings
            let annotationsChanged = annotationsJSON != lastPushedAnnotationsJSON

            if !docChanged && !mdChanged && !settingsChanged && !annotationsChanged {
                return
            }

            // Instant update for settings-only or annotation-only changes
            if !docChanged && !mdChanged {
                if settingsChanged {
                    lastPushedSettings = settings
                    pushSettings(settings)
                }
                if annotationsChanged {
                    lastPushedAnnotationsJSON = annotationsJSON
                    pushAnnotations(annotationsJSON)
                }
                return
            }

            renderDebounceWorkItem?.cancel()
            let delay: TimeInterval = docChanged ? 0.0 : 0.16
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.pushFullRender()
                }
            }
            renderDebounceWorkItem = work
            if delay == 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.pushFullRender()
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        }

        private func pushFullRender() {
            guard isPageReady else { return }
            let docPath = workspace.currentDocumentURL?.path ?? ""
            let md = workspace.markdownText
            let settings = workspace.settings
            let annotations = workspace.annotations
            let annotationsJSON = encodeAnnotationsJSON(annotations)
            let docChanged = docPath != lastPushedDocPath

            lastPushedDocPath = docPath
            lastPushedMarkdown = md
            lastPushedSettings = settings
            lastPushedAnnotationsJSON = annotationsJSON
            lastPushedAssetToken = workspace.assetReloadToken

            struct BridgeEnvelope: Encodable {
                let markdown: String
                let documentName: String
                let documentPath: String
                let resetScroll: Bool
                let assetToken: Int
                let settings: ReaderSettings
                let annotations: [Annotation]
            }

            let envelope = BridgeEnvelope(
                markdown: md,
                documentName: workspace.documentTitle,
                documentPath: docPath,
                resetScroll: docChanged,
                assetToken: workspace.assetReloadToken,
                settings: settings,
                annotations: annotations
            )

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let payloadData = try? encoder.encode(envelope) else { return }

            // Transfer via custom binary scheme (`coypumd://doc-data`) instead of giant JS literal strings
            // so multi-MB textbooks (e.g. 400+ page calculus books) load instantly without IPC truncation.
            bridgePayloadSeq += 1
            schemeHandler?.updateDocumentPayload(payloadData)
            callJS("window.CoypuReader && window.CoypuReader.loadFromBridge(\(bridgePayloadSeq));")
        }

        private func pushSettings(_ settings: ReaderSettings) {
            guard let data = try? JSONEncoder().encode(settings),
                  let json = String(data: data, encoding: .utf8) else { return }
            callJS("window.CoypuReader && window.CoypuReader.applySettings(\(json));")
        }

        private func pushAnnotations(_ annotationsJSON: String) {
            callJS("window.CoypuReader && window.CoypuReader.setAnnotations(\(annotationsJSON));")
        }

        private func encodeAnnotationsJSON(_ annotations: [Annotation]) -> String {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(annotations),
                  let json = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return json
        }

        private func callJS(_ script: String) {
            webView?.evaluateJavaScript(script, completionHandler: nil)
        }

        private static func jsString(_ str: String) -> String {
            guard let data = try? JSONEncoder().encode(str),
                  let encoded = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            return encoded
        }

        // MARK: - WKNavigationDelegate

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // Gracefully recover if macOS terminates the WebContent helper process
            isPageReady = false
            lastPushedDocPath = ""
            if let url = URL(string: "\(LocalAssetSchemeHandler.scheme)://bundle/reader.html") {
                webView.load(URLRequest(url: url))
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            if url.scheme == LocalAssetSchemeHandler.scheme || url.scheme == "about" {
                decisionHandler(.allow)
                return
            }
            if url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.cancel)
        }

        // MARK: - WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }

            // Always defer state mutations onto the next main runloop turn so we never
            // re-enter an active AppKit display/layout cycle.
            DispatchQueue.main.async { [weak self] in
                self?.handleMessage(type: type, body: body)
            }
        }

        private func handleMessage(type: String, body: [String: Any]) {
            switch type {
            case "ready":
                isPageReady = true
                pushFullRender()

            case "outline":
                let toc = decodeList(body["toc"], as: [TOCItem].self) ?? []
                let pages = decodeList(body["pages"], as: [PageInfo].self) ?? []
                let figures = decodeList(body["figures"], as: [FigureInfo].self) ?? []
                workspace.updateExtractedOutline(toc: toc, pages: pages, figures: figures)

            case "scrollState":
                if let headingId = body["activeHeadingId"] as? String, !headingId.isEmpty {
                    if workspace.activeHeadingId != headingId {
                        workspace.activeHeadingId = headingId
                    }
                }
                if let page = body["currentPage"] as? Int, page >= 1 {
                    if workspace.currentPage != page {
                        workspace.currentPage = page
                    }
                }

            case "editBlock":
                let startLine = body["startLine"] as? Int ?? 0
                let endLine = body["endLine"] as? Int ?? (startLine + 1)
                let blockType = body["blockType"] as? String ?? "paragraph"
                workspace.requestBlockEdit(startLine: startLine, endLine: endLine, blockType: blockType)

            case "addAnnotation":
                let quote = body["quote"] as? String ?? ""
                let prefix = body["prefix"] as? String ?? ""
                let suffix = body["suffix"] as? String ?? ""
                let page = body["page"] as? Int ?? 1
                let blockLine = body["blockLine"] as? Int ?? 0
                let colorRaw = body["color"] as? String ?? "yellow"
                let note = body["note"] as? String ?? ""
                let color = HighlightColor(rawValue: colorRaw) ?? .yellow
                if !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    workspace.addAnnotation(
                        quote: quote,
                        prefix: prefix,
                        suffix: suffix,
                        page: page,
                        blockLine: blockLine,
                        color: color,
                        note: note
                    )
                }

            case "updateAnnotation":
                guard let id = body["id"] as? String else { return }
                let color = (body["color"] as? String).flatMap { HighlightColor(rawValue: $0) }
                let note = body["note"] as? String
                workspace.updateAnnotation(id: id, color: color, note: note)

            case "deleteAnnotation":
                guard let id = body["id"] as? String else { return }
                workspace.deleteAnnotation(id: id)

            case "selectAnnotation":
                guard let id = body["id"] as? String else { return }
                workspace.selectedAnnotationId = id
                workspace.showInspector = true
                workspace.inspectorTab = .annotations

            case "relinkImage":
                let src = body["src"] as? String ?? ""
                let line = body["line"] as? Int ?? 0
                workspace.relinkImage(oldSrc: src, atLine: line)

            case "moveFigure":
                let line = body["line"] as? Int ?? 0
                let direction = body["direction"] as? Int ?? 0
                workspace.moveFigureAcrossPage(figureLine: line, direction: direction)

            case "revealImage":
                let src = body["src"] as? String ?? ""
                if let resolved = ImagePathResolver.resolve(
                    rawPath: src,
                    documentURL: workspace.currentDocumentURL,
                    workspaceURL: workspace.workspaceURL
                ) {
                    workspace.revealInFinder(resolved.path)
                } else {
                    workspace.showToast("未在磁盘中找到该图片：\(src)")
                }

            case "toggleFitSinglePage":
                workspace.settings.fitSinglePage.toggle()

            case "toast":
                if let msg = body["message"] as? String {
                    workspace.showToast(msg)
                }

            default:
                break
            }
        }

        private func decodeList<T: Decodable>(_ raw: Any?, as type: T.Type) -> T? {
            guard let raw = raw,
                  JSONSerialization.isValidJSONObject(raw),
                  let data = try? JSONSerialization.data(withJSONObject: raw) else {
                return nil
            }
            return try? JSONDecoder().decode(type, from: data)
        }
    }
}
