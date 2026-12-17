import AppKit
import Carbon
import SwiftUI

@MainActor final class ScreenHotkeys {
    private var references: [ScreenAction: EventHotKeyRef] = [:]
    private var registeredShortcuts: [ScreenAction: ScreenShortcut] = [:]
    private var handler: EventHandlerRef?
    private let action: (ScreenAction) -> Void

    init(action: @escaping (ScreenAction) -> Void) throws {
        self.action = action
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard result == noErr, identifier.signature == 0x57425343,
                  identifier.id > 0, identifier.id <= ScreenAction.allCases.count else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<ScreenHotkeys>.fromOpaque(context).takeUnretainedValue()
            let selected = ScreenAction.allCases[Int(identifier.id) - 1]
            Task { @MainActor in
                if let recorder = RecorderButton.active, let shortcut = manager.registeredShortcuts[selected] {
                    recorder.accept(shortcut)
                } else {
                    NSLog("Workbench shortcut delivered: %@", selected.rawValue)
                    manager.action(selected)
                }
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr, handler != nil else {
            NSLog("Workbench shortcut handler failed: %d", status)
            throw WorkbenchError.message("全局快捷键未能启动，请重新打开工作台。")
        }
    }

    func register(_ selected: ScreenAction, shortcut: ScreenShortcut) throws {
        let index = UInt32(ScreenAction.allCases.firstIndex(of: selected)! + 1)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: 0x57425343, id: index),
                                         GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &reference)
        guard status == noErr, let reference else {
            throw WorkbenchError.message("\(shortcut.label) 已被占用或不可用，请重新录制。")
        }
        if let old = references[selected] { UnregisterEventHotKey(old) }
        references[selected] = reference
        registeredShortcuts[selected] = shortcut
        NSLog("Workbench shortcut registered: %@", selected.rawValue)
    }

    func isRegistered(_ selected: ScreenAction) -> Bool { references[selected] != nil }

    deinit {
        for reference in references.values { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let shortcut: ScreenShortcut
    let record: (ScreenShortcut) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.target = button
        button.action = #selector(RecorderButton.beginRecording)
        return button
    }
    func updateNSView(_ button: RecorderButton, context: Context) {
        button.shortcut = shortcut
        button.record = record
        if !button.recording { button.title = shortcut.label }
        button.setAccessibilityLabel("录制快捷键，当前 \(shortcut.label)")
    }
}

final class RecorderButton: NSButton {
    static weak var active: RecorderButton?
    var shortcut = ScreenAction.capture.defaultShortcut
    var record: ((ScreenShortcut) -> Void)?
    var recording = false
    override var acceptsFirstResponder: Bool { true }

    @objc func beginRecording() {
        Self.active = self
        recording = true
        title = "按下组合键…"
        window?.makeFirstResponder(self)
    }
    override func resignFirstResponder() -> Bool {
        if Self.active === self { Self.active = nil }
        recording = false
        title = shortcut.label
        return super.resignFirstResponder()
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { _ = resignFirstResponder(); return }
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        let value = ScreenShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers,
                                   key: event.charactersIgnoringModifiers?.uppercased() ?? "?")
        guard value.hasCommandModifier else { title = "请加 ⌘ / ⌥ / ⌃"; return }
        accept(value)
    }
    func accept(_ value: ScreenShortcut) {
        guard recording else { return }
        recording = false
        Self.active = nil
        record?(value)
        title = shortcut.label
    }
}
