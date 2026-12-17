import AppKit
import ApplicationServices
import UniformTypeIdentifiers

@MainActor final class ScreenTools: ObservableObject {
    static let shared = ScreenTools()
    @Published private(set) var lastCapture: NSImage?
    @Published private(set) var busy = false
    @Published private(set) var pinCount = 0
    @Published var message: String?
    @Published var isError = false
    @Published private(set) var screenPermission = false
    @Published private(set) var selectionPermission = false
    @Published private(set) var shortcuts: [ScreenAction: ScreenShortcut] = [:]
    @Published private(set) var shortcutErrors: [ScreenAction: String] = [:]
    @Published private(set) var lastShortcutTrigger: String?
    @Published var copyAfterCapture: Bool {
        didSet { UserDefaults.standard.set(copyAfterCapture, forKey: "screen.autoCopy") }
    }
    @Published var pinDoubleClick: PinDoubleClick {
        didSet { UserDefaults.standard.set(pinDoubleClick.rawValue, forKey: "screen.pinDoubleClick") }
    }
    @Published var pinWheel: PinWheel {
        didSet { UserDefaults.standard.set(pinWheel.rawValue, forKey: "screen.pinWheel") }
    }
    var dismissPopover: (() -> Void)?
    private var hotkeys: ScreenHotkeys?
    private var pins: [UUID: PinWindowController] = [:]
    private var captureProcess: Process?
    private var translationWindow: NSWindowController?
    private var externalApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    private var shuttingDown = false
    private let cacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.windigo.workbench/last-capture.png")

    private init() {
        let defaults = UserDefaults.standard
        copyAfterCapture = defaults.object(forKey: "screen.autoCopy") as? Bool ?? true
        pinDoubleClick = PinDoubleClick(rawValue: defaults.string(forKey: "screen.pinDoubleClick") ?? "") ?? .close
        pinWheel = PinWheel(rawValue: defaults.string(forKey: "screen.pinWheel") ?? "") ?? .zoom
        lastCapture = NSImage(contentsOf: cacheURL)
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() { externalApp = app }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                               object: nil, queue: .main) { [weak self] notification in
            Task { @MainActor in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.processIdentifier != getpid() else { return }
                self?.externalApp = app
            }
        }
        for action in ScreenAction.allCases {
            let saved = defaults.data(forKey: "screen.shortcut.\(action.rawValue)")
                .flatMap { try? JSONDecoder().decode(ScreenShortcut.self, from: $0) }
            let shortcut = saved ?? action.defaultShortcut
            shortcuts[action] = shortcut
        }
        refreshPermissions()
    }

    func startHotkeys() {
        guard hotkeys == nil else { return }
        do {
            let manager = try ScreenHotkeys { [weak self] action in
                guard let self, !self.shuttingDown else { return }
                self.lastShortcutTrigger = "\(action.title) · \(Date().formatted(.dateTime.hour().minute().second()))"
                self.perform(action)
            }
            hotkeys = manager
            for action in ScreenAction.allCases {
                do {
                    try manager.register(action, shortcut: shortcuts[action] ?? action.defaultShortcut)
                    shortcutErrors[action] = nil
                } catch { shortcutErrors[action] = error.localizedDescription }
            }
        } catch {
            for action in ScreenAction.allCases { shortcutErrors[action] = error.localizedDescription }
        }
    }

    func refreshPermissions() {
        screenPermission = CGPreflightScreenCaptureAccess()
        selectionPermission = AXIsProcessTrusted()
    }
    func requestScreenPermission() {
        refreshPermissions()
        guard !screenPermission else { return }
        _ = CGRequestScreenCaptureAccess()
        refreshPermissions()
        if !screenPermission { openPrivacy("ScreenCapture") }
    }
    func requestSelectionPermission() {
        refreshPermissions()
        guard !selectionPermission else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refreshPermissions()
        if !selectionPermission { openPrivacy("Accessibility") }
    }
    private func openPrivacy(_ name: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(name)") { NSWorkspace.shared.open(url) }
    }

    func setShortcut(_ action: ScreenAction, shortcut: ScreenShortcut) {
        guard shortcut.hasCommandModifier else { return }
        if hotkeys == nil { startHotkeys() }
        guard let hotkeys else { return }
        if shortcuts.contains(where: { $0.key != action && $0.value.conflicts(with: shortcut) }) {
            shortcutErrors[action] = "这个组合已用于其他截屏操作。"
            return
        }
        if shortcuts[action] == shortcut, hotkeys.isRegistered(action) { shortcutErrors[action] = nil; return }
        do {
            try hotkeys.register(action, shortcut: shortcut)
            shortcuts[action] = shortcut
            shortcutErrors[action] = nil
            UserDefaults.standard.set(try JSONEncoder().encode(shortcut), forKey: "screen.shortcut.\(action.rawValue)")
        } catch { shortcutErrors[action] = error.localizedDescription }
    }

    func perform(_ action: ScreenAction) {
        switch action {
        case .capture: capture(translate: false)
        case .pin: pinLastCapture()
        case .captureTranslate: capture(translate: true)
        case .selectionTranslate: translateSelection()
        }
    }

    func capture(translate: Bool) {
        guard !busy else { return }
        refreshPermissions()
        guard screenPermission else {
            report("请先在截屏设置中允许屏幕录制，再开始框选。", error: true)
            AppDelegate.openScreenshots?()
            return
        }
        busy = true
        message = nil
        dismissPopover?()
        let mainWindow = NSApp.windows.first { $0.identifier?.rawValue == "workbench" }
        let returnToWorkbench = mainWindow?.isVisible == true && NSApp.isActive
        mainWindow?.orderOut(nil)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("workbench-capture-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", "-t", "png", output.path]
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.shuttingDown else { return }
                defer { try? FileManager.default.removeItem(at: output) }
                self.busy = false
                self.captureProcess = nil
                guard let image = NSImage(contentsOf: output) else {
                    self.report("已取消截屏，保留上一次截图。", error: false)
                    if returnToWorkbench { AppDelegate.openScreenshots?() }
                    return
                }
                self.lastCapture = image
                do {
                    try FileManager.default.createDirectory(at: self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try ScreenImage.png(image).write(to: self.cacheURL, options: .atomic)
                } catch { self.report("截图已获取，但无法保留到下次启动：\(error.localizedDescription)", error: true) }
                if !translate && self.copyAfterCapture { ScreenImage.copy(image) }
                if translate { self.recognizeAndTranslate(image) }
                else {
                    if self.message == nil { self.report(self.copyAfterCapture ? "截屏完成，已复制到剪贴板。" : "截屏完成，未改动剪贴板。", error: false) }
                    if returnToWorkbench { AppDelegate.openScreenshots?() }
                }
            }
        }
        captureProcess = process
        do { try process.run() }
        catch {
            busy = false
            captureProcess = nil
            report("无法开始截屏：\(error.localizedDescription)", error: true)
            if returnToWorkbench { AppDelegate.openScreenshots?() }
        }
    }

    func pinLastCapture() {
        guard let image = lastCapture else { report("先截一张图，再使用贴图。", error: true); AppDelegate.openScreenshots?(); return }
        dismissPopover?()
        let controller = PinWindowController(image: image, tools: self)
        pins[controller.id] = controller
        pinCount = pins.count
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
    }
    func pinClosed(_ id: UUID) { pins[id] = nil; pinCount = pins.count }
    func closeAllPins() {
        let active = Array(pins.values)
        for pin in active { pin.close() }
    }
    func copyLastCapture() { if let image = lastCapture { ScreenImage.copy(image); report("已复制上一次截图。", error: false) } }
    func save(_ image: NSImage) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        panel.nameFieldStringValue = "截屏-\(formatter.string(from: Date())).png"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try ScreenImage.png(image).write(to: url, options: .atomic) }
            catch { Task { @MainActor in self?.report("存储失败：\(error.localizedDescription)", error: true) } }
        }
    }
    func saveLastCapture() { if let image = lastCapture { save(image) } }

    func translateSelection() {
        guard !busy else { return }
        guard #available(macOS 15.0, *) else { report("系统翻译需要 macOS 15 或更新版本。", error: true); return }
        refreshPermissions()
        guard selectionPermission else {
            showTranslation(text: "", image: nil, title: "划词翻译", error: "划词翻译需要辅助功能权限，请在工作台的截屏设置中开启。也可直接在左侧粘贴原文。")
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        let app = front?.processIdentifier == getpid() ? externalApp : front
        guard let app, !app.isTerminated else {
            showTranslation(text: "", image: nil, title: "划词翻译", error: "请在其他应用中选中文字后按快捷键，或直接在左侧粘贴原文。")
            return
        }
        guard let text = SelectedTextReader.read(from: app.processIdentifier) else {
            showTranslation(text: "", image: nil, title: "划词翻译", error: "未能读取“\(app.localizedName ?? "当前应用")”中的选中文字。请重新选择，也可直接在左侧粘贴原文或使用截屏翻译。")
            return
        }
        showTranslation(text: text, image: nil, title: "划词翻译")
    }

    func recognizeAndTranslate(_ image: NSImage) {
        guard !busy else { return }
        guard #available(macOS 15.0, *) else { report("系统翻译需要 macOS 15 或更新版本。", error: true); return }
        dismissPopover?()
        busy = true
        let model = showTranslation(text: "", image: image, title: "截屏翻译")
        model?.recognizing = true
        do {
            let cgImage = try ScreenImage.cgImage(image)
            Task {
                let result = await Task.detached(priority: .userInitiated) { Result { try ScreenOCR.recognize(cgImage) } }.value
                busy = false
                model?.recognizing = false
                switch result {
                case .success(let text):
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        model?.error = "没有识别到文字，请框选更清晰的文字区域。"; return
                    }
                    model?.sourceText = text
                    model?.translate()
                case .failure(let error): model?.error = "文字识别失败：\(error.localizedDescription)"
                }
            }
        } catch { busy = false; model?.recognizing = false; model?.error = error.localizedDescription }
    }

    @available(macOS 15.0, *)
    @discardableResult private func showTranslation(text: String, image: NSImage?, title: String, error: String? = nil) -> TranslationModel? {
        dismissPopover?()
        let controller = TranslationWindowController(text: text, image: image, title: title, error: error)
        translationWindow?.close()
        translationWindow = controller
        controller.showWindow(nil)
        if image != nil { NSApp.activate(ignoringOtherApps: true) }
        controller.window?.makeKeyAndOrderFront(nil)
        controller.window?.orderFrontRegardless()
        return controller.model
    }

    func report(_ value: String, error: Bool) { message = value; isError = error }
    func shutdown() { shuttingDown = true; hotkeys = nil; captureProcess?.terminate(); closeAllPins() }
}
