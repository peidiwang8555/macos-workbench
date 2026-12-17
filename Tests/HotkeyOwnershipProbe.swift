import AppKit
import Carbon

@main enum HotkeyOwnershipProbe {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let saved = CommandLine.arguments.contains("--saved")
            ? UserDefaults.standard.persistentDomain(forName: "com.windigo.workbench") : nil
        for action in ScreenAction.allCases {
            let shortcut = (saved?["screen.shortcut.\(action.rawValue)"] as? Data)
                .flatMap { try? JSONDecoder().decode(ScreenShortcut.self, from: $0) } ?? action.defaultShortcut
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                             EventHotKeyID(signature: 0x57425453, id: 1), GetApplicationEventTarget(),
                                             OptionBits(kEventHotKeyExclusive), &reference)
            print("\(action.rawValue) \(shortcut.label): \(status == noErr ? "available" : "unavailable (\(status))")")
            if let reference { UnregisterEventHotKey(reference) }
        }
    }
}
