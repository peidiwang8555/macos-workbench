import AppKit
import SwiftUI
import Combine

@MainActor final class StatusBarController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private var recordingObserver: AnyCancellable?
    var isVisible: Bool { item.isVisible && item.button?.image != nil }

    init(monitor: Monitor, login: LoginLaunchService, screens: ScreenTools, recordings: RecordingService, appDelegate: AppDelegate) {
        super.init()
        item.autosaveName = "WorkbenchStatusItem"
        item.isVisible = true
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: "工具工作台")
            button.image?.isTemplate = true
            button.toolTip = "工具工作台 · 快捷控制台"
            button.target = self
            button.action = #selector(toggle)
        }
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = NSHostingController(rootView:
            QuickConsoleView(monitor: monitor, control: ControlService.shared, login: login, screens: screens, recordings: recordings, appDelegate: appDelegate) { [weak self] in
                self?.popover.performClose(nil)
                appDelegate.showConsole()
            }.preferredColorScheme(.dark)
        )
        screens.dismissPopover = { [weak self] in self?.popover.performClose(nil) }
        recordings.dismissPopover = { [weak self] in self?.popover.performClose(nil) }
        recordingObserver = recordings.$isRecording.sink { [weak self] active in
            self?.item.button?.image = NSImage(systemSymbolName: active ? "record.circle.fill" : "square.grid.2x2.fill", accessibilityDescription: active ? "工具工作台，正在录音" : "工具工作台")
            self?.item.button?.image?.isTemplate = true
            self?.item.button?.toolTip = active ? "工具工作台 · 正在录音" : "工具工作台 · 快捷控制台"
        }
    }

    @objc func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
}
