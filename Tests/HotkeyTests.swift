import AppKit
import Carbon

@main enum HotkeyTests {
    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--hold-hotkey") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(90, UInt32(controlKey | optionKey | cmdKey | shiftKey),
                                             EventHotKeyID(signature: 0x57425453, id: 1), GetApplicationEventTarget(),
                                             OptionBits(kEventHotKeyExclusive), &reference)
            guard status == noErr, let reference else { print("ERROR \(status)"); exit(1) }
            print("READY")
            fflush(stdout)
            _ = readLine()
            UnregisterEventHotKey(reference)
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        var received: [ScreenAction] = []
        let manager = try ScreenHotkeys { received.append($0) }

        var event: EventRef?
        let created = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                  GetCurrentEventTime(), EventAttributes(kEventAttributeUserEvent), &event)
        guard created == noErr, let event else { throw WorkbenchError.message("Cannot create test event.") }
        defer { ReleaseEvent(event) }
        var identifier = EventHotKeyID(signature: 0x57425343, id: 4)
        let parameter = SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                          MemoryLayout<EventHotKeyID>.size, &identifier)
        guard parameter == noErr else { throw WorkbenchError.message("Cannot set test hotkey ID.") }
        let dispatched = SendEventToEventTarget(event, GetEventDispatcherTarget())
        let deadline = Date().addingTimeInterval(0.4)
        while received.isEmpty && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard dispatched == noErr, received == [.selectionTranslate] else {
            throw WorkbenchError.message("FAIL: hotkey dispatch status \(dispatched), callbacks \(received.count).")
        }
        received.removeAll()
        let posted = PostEventToQueue(GetMainEventQueue(), event, EventPriority(kEventPriorityStandard))
        guard posted == noErr else { throw WorkbenchError.message("Cannot queue test hotkey event.") }
        let queueDeadline = Date().addingTimeInterval(0.4)
        while received.isEmpty && Date() < queueDeadline {
            if let input = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) {
                app.sendEvent(input)
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        withExtendedLifetime(manager) {}
        guard received == [.selectionTranslate] else {
            throw WorkbenchError.message("FAIL: AppKit's event loop did not deliver the queued hotkey; callbacks \(received.count).")
        }

        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        holder.arguments = ["--hold-hotkey"]
        let output = Pipe()
        let input = Pipe()
        holder.standardOutput = output
        holder.standardInput = input
        try holder.run()
        defer {
            if holder.isRunning { input.fileHandleForWriting.write(Data("\n".utf8)) }
            input.fileHandleForWriting.closeFile()
            holder.waitUntilExit()
        }
        let ready = output.fileHandleForReading.readData(ofLength: 6)
        guard String(decoding: ready, as: UTF8.self) == "READY\n" else { throw WorkbenchError.message("Cannot establish exclusive hotkey fixture.") }
        let occupied = ScreenShortcut(keyCode: 90, modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey), key: "F20")
        var rejected = false
        do { try manager.register(.selectionTranslate, shortcut: occupied) }
        catch { rejected = true }
        guard rejected else {
            throw WorkbenchError.message("FAIL: silently accepted a shortcut held exclusively by another process.")
        }
        print("PASS: direct/queued events reach selection translation; exclusive conflicts are rejected. No system input or text capture.")
    }
}
