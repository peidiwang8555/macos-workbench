import AppKit
import Carbon
import Foundation

@main enum ScreenToolsTests {
    static var checks = 0
    static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw WorkbenchError.message("FAIL: \(message)") }
        checks += 1
    }
    static func fixture(text: Bool) -> NSImage {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 420, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 420).fill()
        if text {
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 52), .foregroundColor: NSColor.black]
            NSAttributedString(string: "Hello, world!", attributes: attributes).draw(at: NSPoint(x: 55, y: 285))
            NSAttributedString(string: "Open the window.", attributes: attributes).draw(at: NSPoint(x: 55, y: 175))
            NSAttributedString(string: "你好，世界", attributes: attributes).draw(at: NSPoint(x: 55, y: 65))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: 1200, height: 420))
        image.addRepresentation(bitmap)
        return image
    }
    static func main() throws {
        let shortcuts = ScreenAction.allCases.map(\.defaultShortcut)
        try expect(shortcuts.allSatisfy(\.hasCommandModifier), "global shortcuts require command/control/option")
        for index in shortcuts.indices {
            try expect(!shortcuts.dropFirst(index + 1).contains { $0.conflicts(with: shortcuts[index]) }, "default shortcuts are distinct")
        }
        let shiftOnly = ScreenShortcut(keyCode: 0, modifiers: UInt32(shiftKey), key: "A")
        try expect(!shiftOnly.hasCommandModifier, "shift alone must not capture ordinary typing")
        let alias = ScreenShortcut(keyCode: shortcuts[0].keyCode, modifiers: shortcuts[0].modifiers, key: "different label")
        try expect(alias.conflicts(with: shortcuts[0]), "conflicts compare key codes, not display strings")
        try expect(try JSONDecoder().decode(ScreenShortcut.self, from: JSONEncoder().encode(shortcuts[0])) == shortcuts[0], "shortcut persistence round trip")

        let size = ScreenImage.pinSize(NSSize(width: 2000, height: 1000), scale: 1, maximum: NSSize(width: 600, height: 400))
        try expect(size == NSSize(width: 600, height: 300), "initial pin fits screen without changing aspect ratio")
        let thin = ScreenImage.pinSize(NSSize(width: 2000, height: 10), scale: 1, maximum: NSSize(width: 600, height: 400))
        try expect(abs(thin.width / thin.height - 200) < 0.001, "thin captures retain aspect ratio")

        let image = fixture(text: true)
        let png = try ScreenImage.png(image)
        let decoded = NSImage(data: png)!
        let cgImage = try ScreenImage.cgImage(decoded)
        try expect(cgImage.width == 1200 && cgImage.height == 420, "PNG round trip preserves pixels")
        let text = try ScreenOCR.recognize(cgImage)
        try expect(text.contains("Hello") && text.lowercased().contains("world"), "OCR recognizes English")
        try expect(text.contains("你好") && text.contains("世界"), "OCR recognizes Chinese")
        try expect(text.contains("Open the window"), "OCR preserves a second line")
        try expect(try ScreenOCR.recognize(ScreenImage.cgImage(fixture(text: false))).isEmpty, "empty images do not invent text")
        let directory = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".build")
        try png.write(to: directory.appendingPathComponent("ocr-fixture.png"))
        print("PASS: \(checks) screenshot/OCR checks; no screen capture, clipboard changes, or fan writes.")
        print("OCR: \(text.replacingOccurrences(of: "\n", with: " | "))")
    }
}
