import Combine
import SwiftUI
import UIKit
import WebKit

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

struct iPadMarkdownWebView: UIViewRepresentable {
    @ObservedObject var workspace: iPadWorkspaceManager

    func makeCoordinator() -> Coordinator { Coordinator(workspace: workspace) }

    func makeUIView(context: Context) -> WKWebView {
        let webAssetsRoot = Self.locateWebAssetsRoot()
        let schemeHandler = LocalAssetSchemeHandler(webAssetsRoot: webAssetsRoot)
        schemeHandler.updateContext(documentURL: workspace.currentDocumentURL, workspaceURL: workspace.workspaceURL)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: LocalAssetSchemeHandler.scheme)

        let contentController = WKUserContentController()
        contentController.add(WeakScriptMessageHandler(context.coordinator), name: "coypu")
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.keyboardDismissMode = .interactive

        context.coordinator.webView = webView
        context.coordinator.schemeHandler = schemeHandler
        context.coordinator.bindWorkspaceSubjects()

        if let url = URL(string: "\(LocalAssetSchemeHandler.scheme)://bundle/reader.html") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.schemeHandler?.updateContext(
            documentURL: workspace.currentDocumentURL,
            workspaceURL: workspace.workspaceURL
        )
        context.coordinator.schedulePushStateIfNeeded()
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "coypu")
        webView.stopLoading()
    }

    static func locateWebAssetsRoot() -> URL {
        if let mainURL = Bundle.main.url(forResource: "WebAssets", withExtension: nil) {
            return mainURL
        }
        return Bundle.main.bundleURL
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let workspace: iPadWorkspaceManager
        weak var webView: WKWebView?
        var schemeHandler: LocalAssetSchemeHandler?

        private var isPageReady = false
        private var cancellables = Set<AnyCancellable>()
        private var lastPushedMarkdown = ""
        private var lastPushedDocPath = ""
        private var lastPushedSettings: ReaderSettings?
        private var lastPushedAnnotationsJSON = ""
        private var lastPushedAssetToken = -1
        private var bridgePayloadSeq = 0
        private var renderDebounce: DispatchWorkItem?

        init(workspace: iPadWorkspaceManager) {
            self.workspace = workspace
            super.init()
        }

        func teardown() {
            renderDebounce?.cancel()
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

            workspace.exportPDFSubject
                .sink { [weak self] title in
                    self?.exportMultiPagePDF(documentTitle: title)
                }
                .store(in: &cancellables)
        }

        /// Native iPadOS multi-page A4 vector PDF export using UIPrintPageRenderer + UIGraphicsPDFRenderer.
        private func exportMultiPagePDF(documentTitle: String) {
            guard let wv = webView else { return }

            wv.evaluateJavaScript("window.CoypuReader && window.CoypuReader.hydrateAllSync();") { [weak self] _, _ in
                Task { @MainActor in
                    self?.renderPDFDocument(webView: wv, documentTitle: documentTitle)
                }
            }
        }

        private func renderPDFDocument(webView wv: WKWebView, documentTitle: String) {
            let paperRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89) // A4 at 72 dpi
            let printableRect = paperRect.insetBy(dx: 32, dy: 36)

            let renderer = UIPrintPageRenderer()
            renderer.addPrintFormatter(wv.viewPrintFormatter(), startingAtPageAt: 0)
            renderer.setValue(NSValue(cgRect: paperRect), forKey: "paperRect")
            renderer.setValue(NSValue(cgRect: printableRect), forKey: "printableRect")

            let pdfData = NSMutableData()
            UIGraphicsBeginPDFContextToData(pdfData, paperRect, nil)
            renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
            let pageCount = max(1, renderer.numberOfPages)
            for pageIndex in 0..<pageCount {
                UIGraphicsBeginPDFPage()
                renderer.drawPage(at: pageIndex, in: UIGraphicsGetPDFContextBounds())
            }
            UIGraphicsEndPDFContext()

            let safeName = documentTitle.isEmpty ? "CoypuMD_Export" : documentTitle
            let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeName).pdf")
            do {
                try pdfData.write(to: outURL, options: .atomic)
                workspace.showToast("已生成 \(pageCount) 页 PDF")
                workspace.shareItems = [outURL]
            } catch {
                workspace.showToast("导出 PDF 失败：\(error.localizedDescription)")
            }
        }

        func schedulePushStateIfNeeded() {
            guard isPageReady else { return }
            let docPath = workspace.currentDocumentURL?.path ?? ""
            let md = workspace.markdownText
            let settings = workspace.settings
            let annotationsJSON = encodeAnnotations(workspace.annotations)
            let assetToken = workspace.assetReloadToken

            let docChanged = docPath != lastPushedDocPath
            let mdChanged = md != lastPushedMarkdown || assetToken != lastPushedAssetToken
            let settingsChanged = settings != lastPushedSettings
            let annChanged = annotationsJSON != lastPushedAnnotationsJSON

            if !docChanged && !mdChanged && !settingsChanged && !annChanged { return }

            if !docChanged && !mdChanged {
                if settingsChanged {
                    lastPushedSettings = settings
                    if let d = try? JSONEncoder().encode(settings), let j = String(data: d, encoding: .utf8) {
                        callJS("window.CoypuReader && window.CoypuReader.applySettings(\(j));")
                    }
                }
                if annChanged {
                    lastPushedAnnotationsJSON = annotationsJSON
                    callJS("window.CoypuReader && window.CoypuReader.setAnnotations(\(annotationsJSON));")
                }
                return
            }

            renderDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in self?.pushFullRender() }
            }
            renderDebounce = work
            if docChanged {
                DispatchQueue.main.async { [weak self] in self?.pushFullRender() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
            }
        }

        private func pushFullRender() {
            guard isPageReady else { return }
            let docPath = workspace.currentDocumentURL?.path ?? ""
            let docChanged = docPath != lastPushedDocPath
            let annotations = workspace.annotations
            let annotationsJSON = encodeAnnotations(annotations)

            lastPushedDocPath = docPath
            lastPushedMarkdown = workspace.markdownText
            lastPushedSettings = workspace.settings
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
                markdown: workspace.markdownText,
                documentName: workspace.documentTitle,
                documentPath: docPath,
                resetScroll: docChanged,
                assetToken: workspace.assetReloadToken,
                settings: workspace.settings,
                annotations: annotations
            )
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard let data = try? enc.encode(envelope) else { return }
            bridgePayloadSeq += 1
            schemeHandler?.updateDocumentPayload(data)
            callJS("window.CoypuReader && window.CoypuReader.loadFromBridge(\(bridgePayloadSeq));")
        }

        private func encodeAnnotations(_ list: [Annotation]) -> String {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            guard let d = try? enc.encode(list), let s = String(data: d, encoding: .utf8) else { return "[]" }
            return s
        }

        private func callJS(_ js: String) {
            webView?.evaluateJavaScript(js, completionHandler: nil)
        }

        private static func jsString(_ s: String) -> String {
            guard let d = try? JSONEncoder().encode(s), let j = String(data: d, encoding: .utf8) else { return "\"\"" }
            return j
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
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
            if url.scheme == "http" || url.scheme == "https" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.cancel)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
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
                let toc = decode(body["toc"], as: [TOCItem].self) ?? []
                let pages = decode(body["pages"], as: [PageInfo].self) ?? []
                let figures = decode(body["figures"], as: [FigureInfo].self) ?? []
                workspace.updateExtractedOutline(toc: toc, pages: pages, figures: figures)
            case "scrollState":
                if let h = body["activeHeadingId"] as? String, !h.isEmpty { workspace.activeHeadingId = h }
                if let p = body["currentPage"] as? Int, p >= 1 { workspace.currentPage = p }
            case "editBlock":
                workspace.requestBlockEdit(
                    startLine: body["startLine"] as? Int ?? 0,
                    endLine: body["endLine"] as? Int ?? 1,
                    blockType: body["blockType"] as? String ?? "paragraph"
                )
            case "addAnnotation":
                let quote = body["quote"] as? String ?? ""
                guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                workspace.addAnnotation(
                    quote: quote,
                    prefix: body["prefix"] as? String ?? "",
                    suffix: body["suffix"] as? String ?? "",
                    page: body["page"] as? Int ?? 1,
                    blockLine: body["blockLine"] as? Int ?? 0,
                    color: HighlightColor(rawValue: body["color"] as? String ?? "yellow") ?? .yellow,
                    note: body["note"] as? String ?? ""
                )
            case "updateAnnotation":
                guard let id = body["id"] as? String else { return }
                workspace.updateAnnotation(
                    id: id,
                    color: (body["color"] as? String).flatMap { HighlightColor(rawValue: $0) },
                    note: body["note"] as? String
                )
            case "deleteAnnotation":
                if let id = body["id"] as? String { workspace.deleteAnnotation(id: id) }
            case "selectAnnotation":
                if let id = body["id"] as? String {
                    workspace.selectedAnnotationId = id
                    workspace.showInspector = true
                    workspace.inspectorTab = .annotations
                }
            case "relinkImage":
                workspace.pendingRelinkImage = (body["src"] as? String ?? "", body["line"] as? Int ?? 0)
            case "moveFigure":
                workspace.moveFigureAcrossPage(figureLine: body["line"] as? Int ?? 0, direction: body["direction"] as? Int ?? 0)
            case "toggleFitSinglePage":
                workspace.settings.fitSinglePage.toggle()
            case "toast":
                if let msg = body["message"] as? String { workspace.showToast(msg) }
            default:
                break
            }
        }

        private func decode<T: Decodable>(_ raw: Any?, as type: T.Type) -> T? {
            guard let raw = raw, JSONSerialization.isValidJSONObject(raw),
                  let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
    }
}
