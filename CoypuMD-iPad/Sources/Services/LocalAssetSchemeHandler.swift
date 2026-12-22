import Foundation
import WebKit

/// Custom WKURLSchemeHandler (`coypumd://`) providing fast, zero-CORS local access to:
/// 1. `coypumd://bundle/<path>` -> bundled offline WebAssets (KaTeX, fonts, markdown-it, CSS, JS)
/// 2. `coypumd://doc-data?rev=<N>` -> active document JSON payload (supports multi-MB textbooks with zero JS IPC truncation!)
/// 3. `coypumd://doc-asset?src=<encoded>` -> OCR local images resolved via ImagePathResolver
final class LocalAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "coypumd"

    private let lock = NSLock()
    private var currentDocumentURL: URL?
    private var currentWorkspaceURL: URL?
    private var currentPayloadData: Data?
    private let webAssetsRoot: URL

    init(webAssetsRoot: URL) {
        self.webAssetsRoot = webAssetsRoot
        super.init()
    }

    func updateContext(documentURL: URL?, workspaceURL: URL?) {
        lock.lock()
        self.currentDocumentURL = documentURL
        self.currentWorkspaceURL = workspaceURL
        lock.unlock()
    }

    func updateDocumentPayload(_ data: Data) {
        lock.lock()
        self.currentPayloadData = data
        lock.unlock()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            sendNotFound(urlSchemeTask, url: URL(string: "coypumd://invalid")!)
            return
        }

        let host = url.host ?? ""

        if host == "doc-data" {
            lock.lock()
            let data = currentPayloadData ?? Data("{}".utf8)
            lock.unlock()
            sendData(data, mimeType: "application/json; charset=utf-8", url: url, task: urlSchemeTask, cacheControl: "no-store")
            return
        }

        if host == "bundle" {
            let relativePath = String(url.path.drop(while: { $0 == "/" }))
            let fileURL = webAssetsRoot.appendingPathComponent(relativePath).standardizedFileURL

            // Security: ensure bundle path stays inside webAssetsRoot
            guard fileURL.path.hasPrefix(webAssetsRoot.standardizedFileURL.path),
                  let data = try? Data(contentsOf: fileURL) else {
                sendNotFound(urlSchemeTask, url: url)
                return
            }

            sendData(data, mimeType: ImagePathResolver.mimeType(for: fileURL), url: url, task: urlSchemeTask, cacheControl: "public, max-age=3600")
            return
        }

        if host == "doc-asset" {
            lock.lock()
            let docURL = currentDocumentURL
            let wsURL = currentWorkspaceURL
            lock.unlock()

            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let rawSrc = components?.queryItems?.first(where: { $0.name == "src" })?.value ?? ""

            guard let resolvedURL = ImagePathResolver.resolve(rawPath: rawSrc, documentURL: docURL, workspaceURL: wsURL),
                  let data = try? Data(contentsOf: resolvedURL) else {
                sendNotFound(urlSchemeTask, url: url)
                return
            }

            let headers: [String: String] = [
                "Content-Type": ImagePathResolver.mimeType(for: resolvedURL),
                "Content-Length": "\(data.count)",
                "Cache-Control": "no-cache",
                "Access-Control-Allow-Origin": "*",
                "X-CoypuMD-Resolved": resolvedURL.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            ]
            if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            } else {
                sendNotFound(urlSchemeTask, url: url)
            }
            return
        }

        sendNotFound(urlSchemeTask, url: url)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // All local reads complete synchronously.
    }

    private func sendData(_ data: Data, mimeType: String, url: URL, task: WKURLSchemeTask, cacheControl: String) {
        let headers: [String: String] = [
            "Content-Type": mimeType,
            "Content-Length": "\(data.count)",
            "Cache-Control": cacheControl,
            "Access-Control-Allow-Origin": "*"
        ]
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        } else {
            sendNotFound(task, url: url)
        }
    }

    private func sendNotFound(_ task: WKURLSchemeTask, url: URL) {
        let body = Data("Not Found".utf8)
        let headers: [String: String] = [
            "Content-Type": "text/plain; charset=utf-8",
            "Content-Length": "\(body.count)",
            "Access-Control-Allow-Origin": "*"
        ]
        if let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: headers) {
            task.didReceive(response)
            task.didReceive(body)
            task.didFinish()
        } else {
            task.didFailWithError(NSError(domain: "CoypuMD", code: 404, userInfo: nil))
        }
    }
}
