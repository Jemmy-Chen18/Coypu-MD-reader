import Foundation

/// 8-tier OCR-aware local image path resolver for Markdown documents.
/// Handles MinerU, Marker, Mathpix, PaddleOCR, Docling, Obsidian, Windows backslashes,
/// URL-encoded characters, macOS NFC/NFD Unicode differences, and nested image folders.
enum ImagePathResolver {
    private static let imageExtensions = ["png", "jpg", "jpeg", "webp", "gif", "svg", "bmp", "tif", "tiff", "heic"]

    private static let commonSubdirectories = [
        "images", "image", "imgs", "img",
        "assets", "asset",
        "figures", "figure", "figs", "fig",
        "media", "pictures", "pics",
        "auto/images", "ocr_images"
    ]

    static func resolve(rawPath: String, documentURL: URL?, workspaceURL: URL?) -> URL? {
        let cleaned = normalizeRawPath(rawPath)
        guard !cleaned.isEmpty else { return nil }

        // Ignore remote URLs and data URIs
        let lower = cleaned.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("data:") {
            return nil
        }

        let fm = FileManager.default
        let docDir = documentURL?.deletingLastPathComponent()
        let docStem = documentURL?.deletingPathExtension().lastPathComponent

        // Tier 1: Direct relative path from document directory
        if let docDir = docDir {
            let direct = docDir.appendingPathComponent(cleaned).standardizedFileURL
            if isReadableFile(direct, fm: fm) { return direct }
        }

        // Tier 2: Direct absolute path (if OCR emitted absolute path)
        if cleaned.hasPrefix("/") {
            let absURL = URL(fileURLWithPath: cleaned).standardizedFileURL
            if isReadableFile(absURL, fm: fm) { return absURL }

            // Tier 3: Leading slash treated as relative to docDir or workspaceURL
            let trimmed = String(cleaned.drop(while: { $0 == "/" }))
            if let docDir = docDir {
                let relDoc = docDir.appendingPathComponent(trimmed).standardizedFileURL
                if isReadableFile(relDoc, fm: fm) { return relDoc }
            }
            if let workspaceURL = workspaceURL {
                let relWS = workspaceURL.appendingPathComponent(trimmed).standardizedFileURL
                if isReadableFile(relWS, fm: fm) { return relWS }
            }
        }

        // Tier 4: Direct relative path from workspace root
        if let workspaceURL = workspaceURL {
            let wsDirect = workspaceURL.appendingPathComponent(cleaned).standardizedFileURL
            if isReadableFile(wsDirect, fm: fm) { return wsDirect }
        }

        // Extract filename / basename for smart subdirectory lookups
        let fileName = (cleaned as NSString).lastPathComponent
        guard !fileName.isEmpty else { return nil }

        // Tier 5: Common OCR subdirectories under document directory and workspace directory
        var searchBases: [URL] = []
        if let docDir = docDir { searchBases.append(docDir) }
        if let docDir = docDir?.deletingLastPathComponent(), docDir.path != "/" {
            searchBases.append(docDir)
        }
        if let workspaceURL = workspaceURL, !searchBases.contains(workspaceURL) {
            searchBases.append(workspaceURL)
        }

        var candidateSubdirs = commonSubdirectories
        if let stem = docStem {
            candidateSubdirs.insert(contentsOf: [
                stem,
                "\(stem)_images",
                "\(stem).assets",
                "\(stem)_files",
                "\(stem)/images"
            ], at: 0)
        }

        for base in searchBases {
            // Check directly in base with basename
            let baseFile = base.appendingPathComponent(fileName).standardizedFileURL
            if isReadableFile(baseFile, fm: fm) { return baseFile }

            for sub in candidateSubdirs {
                let candidate = base.appendingPathComponent(sub).appendingPathComponent(fileName).standardizedFileURL
                if isReadableFile(candidate, fm: fm) { return candidate }
            }
        }

        // Tier 6 & 7: Depth-limited scan with Unicode NFC/NFD + case-insensitive matching & extension fallback
        let targetNFC = fileName.precomposedStringWithCanonicalMapping.lowercased()
        let targetStemNFC = ((fileName as NSString).deletingPathExtension).precomposedStringWithCanonicalMapping.lowercased()

        for base in searchBases {
            if let match = scanDirectory(base, maxDepth: 3, targetNameNFC: targetNFC, targetStemNFC: targetStemNFC, fm: fm) {
                return match
            }
        }

        return nil
    }

    static func normalizeRawPath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip angle brackets Markdown allows: ![alt](<path with spaces.png>)
        if s.hasPrefix("<") && s.hasSuffix(">") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }

        // Strip surrounding quotes if present
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            if s.count >= 2 { s = String(s.dropFirst().dropLast()) }
        }

        // Strip optional file:// scheme
        if s.lowercased().hasPrefix("file://") {
            if let url = URL(string: s), url.isFileURL {
                s = url.path
            } else {
                s = String(s.dropFirst(7))
            }
        }

        // Strip query or fragment if not a local literal filename
        if let qIndex = s.firstIndex(of: "?") {
            s = String(s[..<qIndex])
        }
        if let hashIndex = s.firstIndex(of: "#") {
            s = String(s[..<hashIndex])
        }

        // Percent-decode first (handles %20, %5C backslashes, and double-encoded UTF-8 Chinese filenames)
        for _ in 0..<2 {
            if let decoded = s.removingPercentEncoding, decoded != s {
                s = decoded
            } else {
                break
            }
        }

        // Convert Windows backslashes emitted by OCR pipelines AFTER percent-decoding
        s = s.replacingOccurrences(of: "\\", with: "/")

        // Strip leading "./"
        while s.hasPrefix("./") {
            s = String(s.dropFirst(2))
        }

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isReadableFile(_ url: URL, fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private static func scanDirectory(
        _ root: URL,
        maxDepth: Int,
        targetNameNFC: String,
        targetStemNFC: String,
        fm: FileManager
    ) -> URL? {
        var queue: [(URL, Int)] = [(root, 0)]
        var stemFallbackMatch: URL?
        var visitedCount = 0
        let maxVisited = 600

        while !queue.isEmpty && visitedCount < maxVisited {
            let (dir, depth) = queue.removeFirst()
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
                options: [.skipsPackageDescendants]
            ) else { continue }

            for item in items {
                visitedCount += 1
                if visitedCount >= maxVisited { break }

                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }

                let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory == true {
                    if depth < maxDepth {
                        queue.append((item, depth + 1))
                    }
                    continue
                }

                let itemNFC = name.precomposedStringWithCanonicalMapping.lowercased()
                // Exact NFC/case-insensitive match
                if itemNFC == targetNameNFC {
                    return item.standardizedFileURL
                }

                // Extension fallback match (e.g. .jpg saved as .png)
                if stemFallbackMatch == nil && !targetStemNFC.isEmpty {
                    let ext = item.pathExtension.lowercased()
                    if imageExtensions.contains(ext) {
                        let itemStemNFC = item.deletingPathExtension().lastPathComponent
                            .precomposedStringWithCanonicalMapping.lowercased()
                        if itemStemNFC == targetStemNFC {
                            stemFallbackMatch = item.standardizedFileURL
                        }
                    }
                }
            }
        }

        return stemFallbackMatch
    }

    static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "tif", "tiff": return "image/tiff"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }
}
