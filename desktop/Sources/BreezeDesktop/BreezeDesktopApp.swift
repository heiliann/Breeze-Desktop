import AppKit
import SwiftUI

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { model?.shutdown() }
}
@main
struct BreezeDesktopApp: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) var delegate
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup("Breeze Desktop") {
            ContentView(supervisor: model.supervisor, playback: model.playback)
                .environmentObject(model)
                .onAppear { delegate.model = model }
        }.defaultSize(width: 1180, height: 820)
        Settings { SettingsView().environmentObject(model) }
    }
}
