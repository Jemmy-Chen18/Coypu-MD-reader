import SwiftUI

@main
struct CoypuMDiPadApp: App {
    @StateObject private var workspace = iPadWorkspaceManager()

    var body: some Scene {
        WindowGroup {
            iPadContentView(workspace: workspace)
                .preferredColorScheme(preferredScheme)
                .onOpenURL { url in
                    workspace.handlePickedFile(url)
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
