import AppKit

@main enum MenuBarStartupTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                               object: app, queue: .main) { _ in
            DispatchQueue.main.async {
                ScreenTools.shared.shutdown()
                guard !app.windows.contains(where: { $0.identifier?.rawValue == "workbench" }) else {
                    fputs("FAIL: startup test unexpectedly created a main window.\n", stderr)
                    exit(1)
                }
                guard delegate.isMenuBarVisible else {
                    fputs("FAIL: launching without a main window did not create a visible menu bar item.\n", stderr)
                    exit(1)
                }
                print("PASS: menu bar item is visible at launch without creating or showing the main window.")
                exit(0)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            fputs("FAIL: application launch did not complete.\n", stderr)
            exit(1)
        }
        app.run()
    }
}
