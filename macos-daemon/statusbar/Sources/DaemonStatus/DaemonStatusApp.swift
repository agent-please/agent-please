import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class StatusAppDelegate: NSObject, NSApplicationDelegate {
    let model = DaemonStatusModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--unregister-login-item") {
            try? SMAppService.mainApp.unregister()
            NSApplication.shared.terminate(nil)
            return
        }
        let applicationsPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .path
        if !DaemonStatusIO.isDebugBundle,
           Bundle.main.bundlePath.hasPrefix(applicationsPath),
           SMAppService.mainApp.status != .enabled {
            do {
                try SMAppService.mainApp.register()
            } catch {
                NSLog("Could not register the daemon status login item: \(error)")
            }
        }
        ProcessInfo.processInfo.disableAutomaticTermination(
            "The menu-bar status item must remain available."
        )
        model.start()
    }
}

@main
struct AgentPleaseDaemonStatusApp: App {
    @NSApplicationDelegateAdaptor(StatusAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            StatusMenuView(model: appDelegate.model)
        } label: {
            StatusBarIcon(state: appDelegate.model.state)
        }
        .menuBarExtraStyle(.window)
    }
}