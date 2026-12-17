import AppKit

@MainActor
final class UranusAppDelegate: NSObject, NSApplicationDelegate {
    private var controller: UranusController?
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure single instance of Uranus in the menu bar
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                NSApp.terminate(nil)
                return
            }
        }

        // Menu-bar only app (no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        let controller = UranusController()
        let statusBarController = StatusBarController(controller: controller)
        self.controller = controller
        self.statusBarController = statusBarController
        SessionHubDock.shared.restore()
    }

    func applicationWillTerminate(_ notification: Notification) {
        SessionHubDock.shared.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusBarController?.openPanel()
        return false
    }
}

@main
struct UranusMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = UranusAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
