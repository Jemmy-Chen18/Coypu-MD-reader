import AppKit
import SwiftUI

final class CoypuAppDelegate: NSObject, NSApplicationDelegate {
    var onOpenURLs: (([URL]) -> Void)?
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let handler = onOpenURLs {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    func drainPendingURLs() -> [URL] {
        let urls = pendingURLs
        pendingURLs.removeAll()
        return urls
    }
}

@main
struct CoypuMDApp: App {
    @NSApplicationDelegateAdaptor(CoypuAppDelegate.self) var appDelegate
    @StateObject private var workspace = WorkspaceManager()

    var body: some Scene {
        WindowGroup("Coypu MD") {
            ContentView(workspace: workspace)
                .frame(minWidth: 960, minHeight: 640)
                .preferredColorScheme(preferredScheme)
                .onAppear {
                    appDelegate.onOpenURLs = { urls in
                        if let first = urls.first {
                            Task { @MainActor in
                                workspace.openExternalURL(first)
                            }
                        }
                    }
                    let pending = appDelegate.drainPendingURLs()
                    if let first = pending.first {
                        workspace.openExternalURL(first)
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1320, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建 Markdown 文档...") {
                    workspace.createNewDocumentDialog()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("打开 Markdown 文件...") {
                    workspace.openFileDialog()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("打开文件夹工作区...") {
                    workspace.openFolderDialog()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("保存") {
                    workspace.saveCurrentDocument()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(workspace.currentDocumentURL == nil)

                Button("导出为 PDF...") {
                    workspace.exportPDFDialog()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(workspace.currentDocumentURL == nil)

                Button("导出带批注的 Markdown...") {
                    workspace.exportAnnotatedMarkdownDialog()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(workspace.currentDocumentURL == nil)

                Divider()

                Button("打印...") {
                    workspace.printDocumentSubject.send()
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(workspace.currentDocumentURL == nil)
            }

            CommandGroup(after: .undoRedo) {
                Divider()
                Button("撤销块编辑 / 图片移动") {
                    workspace.undoLastEdit()
                }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(!workspace.canUndoEdit)

                Button("重做块编辑 / 图片移动") {
                    workspace.redoLastEdit()
                }
                .keyboardShortcut("z", modifiers: [.command, .option, .shift])
                .disabled(!workspace.canRedoEdit)

                Divider()

                Button("在文档中查找...") {
                    workspace.showFindBar = true
                }
                .keyboardShortcut("f", modifiers: .command)
            }

            CommandMenu("视图") {
                Button("纯粹阅读模式") { workspace.viewMode = .reader }
                    .keyboardShortcut("1", modifiers: .command)

                Button("分屏实时编辑") { workspace.viewMode = .split }
                    .keyboardShortcut("2", modifiers: .command)

                Button("源码编辑模式") { workspace.viewMode = .editor }
                    .keyboardShortcut("3", modifiers: .command)

                Divider()

                Button("整页视图（单页适配）") {
                    workspace.settings.pageMode = .singlePage
                }
                .keyboardShortcut("f", modifiers: [.command, .option])

                Button("分页滚动视图") {
                    workspace.settings.pageMode = .paged
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button("连续滚动视图") {
                    workspace.settings.pageMode = .continuous
                }
                .keyboardShortcut("c", modifiers: [.command, .option])

                Divider()

                Button("上一页") {
                    workspace.goToPreviousPage()
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

                Button("下一页") {
                    workspace.goToNextPage()
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

                Button("显示 / 隐藏左侧导航栏") {
                    workspace.showSidebar.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])

                Button("显示 / 隐藏批注检查器") {
                    workspace.showInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Divider()

                Button("放大字号") {
                    workspace.settings.fontSize = min(23, workspace.settings.fontSize + 1)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("缩小字号") {
                    workspace.settings.fontSize = max(13, workspace.settings.fontSize - 1)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("重置字号") {
                    workspace.settings.fontSize = 16.5
                }
                .keyboardShortcut("0", modifiers: .command)
            }

            CommandMenu("导航") {
                Button("显示文件目录树") { workspace.sidebarTab = .files }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Button("显示文档标题目录 (TOC)") { workspace.sidebarTab = .toc }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("显示 OCR 页码与插图索引") { workspace.sidebarTab = .pages }
                    .keyboardShortcut("3", modifiers: [.command, .option])
            }
        }
    }

    private var preferredScheme: ColorScheme? {
        switch workspace.settings.theme {
        case .system: return nil
        case .paper, .sepia: return .light
        case .night: return .dark
        }
    }
}
