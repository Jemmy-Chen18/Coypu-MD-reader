import Foundation
import SwiftUI

// MARK: - Workspace File Tree

struct FileNode: Identifiable, Hashable {
    let id: URL
    let url: URL
    let name: String
    let isDirectory: Bool
    var children: [FileNode]?
    var annotationCount: Int = 0

    var displayName: String {
        if isDirectory { return name }
        return url.deletingPathExtension().lastPathComponent
    }
}

// MARK: - Document Structure Extracted by Reader Engine

struct TOCItem: Identifiable, Codable, Hashable {
    let id: String
    let level: Int
    let text: String
    let line: Int
    let page: Int
}

struct PageInfo: Identifiable, Codable, Hashable {
    var id: Int { page }
    let page: Int
    let label: String
    let startLine: Int
    let endLine: Int
    let preview: String
    let figureCount: Int
}

struct FigureInfo: Identifiable, Codable, Hashable {
    let id: String
    let index: Int
    let src: String
    let resolvedPath: String?
    let caption: String
    let page: Int
    let line: Int
    let missing: Bool
}

// MARK: - Inline Block Edit Request

struct BlockEditRequest: Identifiable, Equatable {
    let id = UUID()
    let startLine: Int // 0-based inclusive
    let endLine: Int   // 0-based exclusive
    let blockType: String
    let originalMarkdown: String
}

// MARK: - Reader Display & Theme Settings

enum ReaderTheme: String, CaseIterable, Identifiable, Codable {
    case system
    case paper
    case sepia
    case night

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .paper: return "纸张白"
        case .sepia: return "护眼米黄"
        case .night: return "深邃暗黑"
        }
    }

    var swatchColor: Color {
        switch self {
        case .system: return Color(nsColor: .windowBackgroundColor)
        case .paper: return Color(red: 0.99, green: 0.99, blue: 0.99)
        case .sepia: return Color(red: 0.96, green: 0.93, blue: 0.86)
        case .night: return Color(red: 0.14, green: 0.14, blue: 0.16)
        }
    }
}

enum ReaderFontFamily: String, CaseIterable, Identifiable, Codable {
    case sans
    case serif
    case mono

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sans: return "苹方 / SF"
        case .serif: return "宋体 / New York"
        case .mono: return "等宽 / SF Mono"
        }
    }
}

enum ReaderPageMode: String, CaseIterable, Identifiable, Codable {
    case singlePage
    case paged
    case continuous

    var id: String { rawValue }

    var label: String {
        switch self {
        case .singlePage: return "整页视图"
        case .paged: return "分页滚动"
        case .continuous: return "连续滚动"
        }
    }

    var shortLabel: String {
        switch self {
        case .singlePage: return "整页"
        case .paged: return "分页"
        case .continuous: return "连续"
        }
    }

    var systemImage: String {
        switch self {
        case .singlePage: return "doc.viewfinder"
        case .paged: return "doc.richtext"
        case .continuous: return "scroll"
        }
    }
}

enum ViewMode: String, CaseIterable, Identifiable {
    case reader
    case split
    case editor

    var id: String { rawValue }

    var label: String {
        switch self {
        case .reader: return "阅读"
        case .split: return "分屏"
        case .editor: return "源码"
        }
    }

    var systemImage: String {
        switch self {
        case .reader: return "book.pages"
        case .split: return "rectangle.split.2x1"
        case .editor: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case files
    case toc
    case pages

    var id: String { rawValue }

    var label: String {
        switch self {
        case .files: return "文件"
        case .toc: return "目录"
        case .pages: return "页码与图"
        }
    }

    var systemImage: String {
        switch self {
        case .files: return "folder"
        case .toc: return "list.bullet.indent"
        case .pages: return "photo.on.rectangle.angled"
        }
    }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case annotations
    case figures

    var id: String { rawValue }

    var label: String {
        switch self {
        case .annotations: return "批注"
        case .figures: return "OCR 图片"
        }
    }
}

struct ReaderSettings: Codable, Equatable {
    var theme: ReaderTheme = .system
    var fontFamily: ReaderFontFamily = .sans
    var fontSize: Double = 16.5
    var lineHeight: Double = 1.75
    var contentWidth: Double = 780
    var fullWidth: Bool = false
    var pageMode: ReaderPageMode = .paged
    var fitSinglePage: Bool = true
    var autoSave: Bool = true
    var showPageFooters: Bool = true
    var showLineHints: Bool = false

    private static let defaultsKey = "CoypuMD.ReaderSettings.v2"

    static func load() -> ReaderSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(ReaderSettings.self, from: data) else {
            return ReaderSettings()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
