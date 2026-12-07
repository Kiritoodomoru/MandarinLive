import SwiftUI
import AppKit

@main
struct MandarinLiveApp: App {
    @StateObject private var viewModel = AppViewModel()
    private let floatingController = FloatingSubtitleWindowController()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("MandarinLive") {
            ContentView(viewModel: viewModel)
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                    viewModel.onToggleFloatingOverlay = { isVisible in
                        if isVisible {
                            floatingController.show(viewModel: viewModel)
                        } else {
                            floatingController.hide()
                        }
                    }
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 960, height: 680)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task {
                        await viewModel.autoUpdater.checkForUpdates(silent: false)
                    }
                }
            }
        }
    }
}
