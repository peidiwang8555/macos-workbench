import AppKit
import UniformTypeIdentifiers

@MainActor final class PinWindowController: NSWindowController, NSWindowDelegate {
    let id = UUID()
    let image: NSImage
    private weak var tools: ScreenTools?
    private var scale: CGFloat = 1
    private var airDropService: NSSharingService?

    init(image: NSImage, tools: ScreenTools) {
        self.image = image
        self.tools = tools
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let size = ScreenImage.pinSize(image.size, scale: 1,
                                       maximum: NSSize(width: screen.visibleFrame.width * 0.65, height: screen.visibleFrame.height * 0.65))
        let panel = PinPanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "贴图"
        panel.identifier = NSUserInterfaceItemIdentifier("pin-\(id.uuidString)")
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentAspectRatio = image.size
        panel.minSize = NSSize(width: 64, height: 48)
        panel.delegate = self
        let view = PinImageView(frame: NSRect(origin: .zero, size: size))
        view.owner = self
        panel.contentView = view
        let location = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: min(max(screen.visibleFrame.minX, location.x - size.width / 2), screen.visibleFrame.maxX - size.width),
                                     y: min(max(screen.visibleFrame.minY, location.y - size.height / 2), screen.visibleFrame.maxY - size.height)))
    }
    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) { tools?.pinClosed(id) }

    func doubleClick() {
        switch tools?.pinDoubleClick ?? .close {
        case .close: close()
        case .copy: copyImage()
        case .reset: resetSize()
        }
    }

    func scroll(_ event: NSEvent) {
        guard let window, let wheel = tools?.pinWheel, wheel != .none else { return }
        let opacity = (wheel == .opacity) != event.modifierFlags.contains(.shift)
        let delta = max(-8, min(8, event.scrollingDeltaY))
        if opacity {
            window.alphaValue = min(1, max(0.15, window.alphaValue + delta * 0.025))
        } else {
            scale = min(4, max(0.1, scale * (1 + delta * 0.04)))
            resize()
        }
    }

    private func resize() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let size = ScreenImage.pinSize(image.size, scale: scale,
                                       maximum: NSSize(width: screen.visibleFrame.width * 0.65, height: screen.visibleFrame.height * 0.65))
        let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
        window.setFrame(NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                               width: size.width, height: size.height), display: true)
    }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, action, key) in [("复制图片", #selector(copyImage), "c"), ("存储图片…", #selector(saveImage), "s"),
                                     ("隔空投送…", #selector(sendViaAirDrop), ""),
                                     ("识别并翻译", #selector(translateImage), ""), ("恢复初始大小", #selector(resetSize), "0")] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
        }
        let transparency = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let levels = NSMenu()
        for value in [100, 80, 60, 40, 20] {
            let item = levels.addItem(withTitle: "\(value)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.tag = value
            item.target = self
            item.state = abs((window?.alphaValue ?? 1) - Double(value) / 100) < 0.01 ? .on : .off
        }
        transparency.submenu = levels
        menu.addItem(transparency)
        menu.addItem(.separator())
        let close = menu.addItem(withTitle: "关闭贴图", action: #selector(closePin), keyEquivalent: "")
        close.target = self
        return menu
    }

    @objc func copyImage() { ScreenImage.copy(image) }
    @objc private func saveImage() { tools?.save(image) }
    @objc private func sendViaAirDrop() {
        do {
            let item = NSItemProvider(item: try ScreenImage.png(image) as NSData, typeIdentifier: UTType.png.identifier)
            item.suggestedName = "贴图.png"
            guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [item]) else {
                throw WorkbenchError.message("当前无法使用隔空投送，请检查系统的隔空投送设置。")
            }
            airDropService = service
            NSApp.activate(ignoringOtherApps: true)
            service.perform(withItems: [item])
        } catch {
            tools?.report("无法开始隔空投送：\(error.localizedDescription)", error: true)
            AppDelegate.openScreenshots?()
        }
    }
    @objc private func translateImage() { tools?.recognizeAndTranslate(image) }
    @objc private func resetSize() { scale = 1; window?.alphaValue = 1; resize() }
    @objc private func setOpacity(_ sender: NSMenuItem) { window?.alphaValue = Double(sender.tag) / 100 }
    @objc private func closePin() { close() }
}

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PinImageView: NSView {
    weak var owner: PinWindowController?
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        owner?.image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { owner?.doubleClick() }
        else { window?.performDrag(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = owner?.contextMenu() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
    override func scrollWheel(with event: NSEvent) { owner?.scroll(event) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.keyCode == 51 { owner?.close() }
        else { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            owner?.copyImage(); return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("屏幕贴图，可拖动；右键显示操作，双击执行自定义操作")
        toolTip = "拖动移动 · 滚轮操作 · 按住 Shift 切换缩放 / 透明度 · 右键更多操作 · Esc 关闭"
    }
}
