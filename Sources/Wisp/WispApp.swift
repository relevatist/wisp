import AppKit
import SwiftUI
import WispCore

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
}

@main
struct WispApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup(WispCore.appName) {
            ContentView()
        }
    }
}

private struct ContentView: View {
    var body: some View {
        Color.clear
            .frame(minWidth: 720, minHeight: 480)
    }
}
