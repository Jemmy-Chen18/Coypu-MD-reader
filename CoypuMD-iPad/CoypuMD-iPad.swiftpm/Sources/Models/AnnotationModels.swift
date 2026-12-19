import Foundation
import SwiftUI

enum HighlightColor: String, CaseIterable, Codable, Identifiable {
    case yellow
    case green
    case blue
    case pink
    case purple

    var id: String { rawValue }

    var label: String {
        switch self {
        case .yellow: return "暖黄"
        case .green: return "翠绿"
        case .blue: return "晴蓝"
        case .pink: return "樱粉"
        case .purple: return "淡紫"
        }
    }

    var swiftUIColor: Color {
        switch self {
        case .yellow: return Color(red: 0.98, green: 0.82, blue: 0.28)
        case .green: return Color(red: 0.42, green: 0.84, blue: 0.54)
        case .blue: return Color(red: 0.36, green: 0.72, blue: 0.98)
        case .pink: return Color(red: 0.98, green: 0.54, blue: 0.62)
        case .purple: return Color(red: 0.74, green: 0.58, blue: 0.98)
        }
    }

    var exportCSSHex: String {
        switch self {
        case .yellow: return "#FFF0A6"
        case .green: return "#C9F4D4"
        case .blue: return "#C7E6FF"
        case .pink: return "#FFD1DA"
        case .purple: return "#E5D6FF"
        }
    }
}

struct Annotation: Identifiable, Codable, Equatable {
    let id: String
    var quote: String
    var prefix: String
    var suffix: String
    var page: Int
    var blockLine: Int
    var color: HighlightColor
    var note: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: String = UUID().uuidString,
        quote: String,
        prefix: String = "",
        suffix: String = "",
        page: Int = 1,
        blockLine: Int = 0,
        color: HighlightColor = .yellow,
        note: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.page = page
        self.blockLine = blockLine
        self.color = color
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct AnnotationSidecarFile: Codable {
    var version: Int = 1
    var documentName: String
    var updatedAt: Date
    var annotations: [Annotation]
}

enum AnnotationStore {
    static func sidecarURL(for documentURL: URL) -> URL {
        let dir = documentURL.deletingLastPathComponent()
        let fileName = documentURL.lastPathComponent
        return dir.appendingPathComponent(".\(fileName).annotations.json")
    }

    static func load(for documentURL: URL) -> [Annotation] {
        let url = sidecarURL(for: documentURL)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let sidecar = try? decoder.decode(AnnotationSidecarFile.self, from: data) {
            return sidecar.annotations
        }
        return []
    }

    static func count(for documentURL: URL) -> Int {
        load(for: documentURL).count
    }

    static func save(_ annotations: [Annotation], for documentURL: URL) throws {
        let url = sidecarURL(for: documentURL)
        if annotations.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        let payload = AnnotationSidecarFile(
            version: 1,
            documentName: documentURL.lastPathComponent,
            updatedAt: Date(),
            annotations: annotations
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Annotated Markdown Exporter

enum AnnotatedMarkdownExporter {
    static func export(markdown: String, annotations: [Annotation], documentTitle: String) -> String {
        guard !annotations.isEmpty else { return markdown }

        var output = markdown
        let sorted = annotations.sorted { a, b in
            if a.page != b.page { return a.page < b.page }
            if a.blockLine != b.blockLine { return a.blockLine < b.blockLine }
            return a.createdAt < b.createdAt
        }

        // Inline highlight wrapping where exact quote appears safely in body text
        for (idx, item) in sorted.enumerated() {
            let trimmed = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, !trimmed.contains("\n") else { continue }
            let markerNum = idx + 1
            let noteRef = item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "[^note-\(markerNum)]"
            let replacement = "<mark style=\"background-color: \(item.color.exportCSSHex); padding: 0 2px; border-radius: 3px;\">\(trimmed)</mark>\(noteRef)"

            if let range = output.range(of: trimmed) {
                // Avoid corrupting math expressions or image URLs
                let before = output[..<range.lowerBound]
                let lastLine = before.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
                if !lastLine.contains("![") && !lastLine.contains("<img") {
                    output.replaceSubrange(range, with: replacement)
                }
            }
        }

        // Append structured annotations appendix + footnotes
        var appendix = "\n\n---\n\n## 阅读批注汇总（CoypuMD 导出）\n\n"
        appendix += "> 文档：\(documentTitle) · 共 \(sorted.count) 条高亮与批注\n\n"

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        for (idx, item) in sorted.enumerated() {
            let num = idx + 1
            let noteText = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            appendix += "### \(num). 第 \(item.page) 页 · \(item.color.label)\n\n"
            appendix += "> \(item.quote.replacingOccurrences(of: "\n", with: "\n> "))\n\n"
            if !noteText.isEmpty {
                appendix += "**批注**：\(noteText)\n\n"
                appendix += "[^note-\(num)]: **第 \(item.page) 页批注**：\(noteText.replacingOccurrences(of: "\n", with: " "))\n\n"
            }
            appendix += "<sub>记录于 \(formatter.string(from: item.updatedAt))</sub>\n\n"
        }

        return output + appendix
    }
}
