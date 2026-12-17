import ApplicationServices
import Foundation

enum SelectedTextReader {
    static func read(from pid: pid_t) -> String? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        var pending: [AXUIElement] = []
        if let focused = element(attribute(application, kAXFocusedUIElementAttribute)) { pending.append(focused) }
        if let focused = element(attribute(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)) {
            var owner: pid_t = 0
            if AXUIElementGetPid(focused, &owner) == .success, owner == pid { pending.append(focused) }
        }
        if let window = element(attribute(application, kAXFocusedWindowAttribute)) { pending.append(window) }
        var visited: [AXUIElement] = []
        let deadline = Date().addingTimeInterval(0.8)
        while !pending.isEmpty, visited.count < 120, Date() < deadline {
            let current = pending.removeFirst()
            guard !visited.contains(where: { CFEqual($0, current) }) else { continue }
            visited.append(current)
            if let text = nonempty(attribute(current, kAXSelectedTextAttribute)) { return text }
            if let marker = attribute(current, "AXSelectedTextMarkerRange"),
               let text = nonempty(parameter(current, "AXStringForTextMarkerRange", marker)) { return text }
            if let value = attribute(current, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
                let rangeValue = unsafeBitCast(value, to: AXValue.self)
                var range = CFRange()
                if AXValueGetType(rangeValue) == .cfRange, AXValueGetValue(rangeValue, .cfRange, &range), range.length > 0,
                   let text = nonempty(parameter(current, kAXStringForRangeParameterizedAttribute, rangeValue)) { return text }
            }
            if let children = attribute(current, kAXChildrenAttribute) as? [AXUIElement] {
                pending.append(contentsOf: children.prefix(120 - visited.count))
            }
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
    private static func parameter(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success else { return nil }
        return value
    }
    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }
    private static func nonempty(_ value: CFTypeRef?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
