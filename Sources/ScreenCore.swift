import AppKit
import Carbon
import Vision

enum ScreenAction: String, CaseIterable, Codable, Identifiable {
    case capture, pin, captureTranslate, selectionTranslate
    var id: String { rawValue }
    var title: String {
        switch self {
        case .capture: return "常规截屏"
        case .pin: return "贴上次截图"
        case .captureTranslate: return "截屏翻译"
        case .selectionTranslate: return "划词翻译"
        }
    }
    var icon: String {
        switch self {
        case .capture: return "viewfinder"
        case .pin: return "pin"
        case .captureTranslate: return "text.viewfinder"
        case .selectionTranslate: return "character.cursor.ibeam"
        }
    }
    var detail: String {
        switch self {
        case .capture: return "框选区域，也可按空格选择窗口"
        case .pin: return "将上一次截图浮在屏幕上"
        case .captureTranslate: return "框选文字区域，识别后翻译"
        case .selectionTranslate: return "在其他应用选中文字后按快捷键"
        }
    }
    var defaultShortcut: ScreenShortcut {
        let code: UInt32
        let key: String
        switch self {
        case .capture: code = 0; key = "A"
        case .pin: code = 35; key = "P"
        case .captureTranslate: code = 17; key = "T"
        case .selectionTranslate: code = 2; key = "D"
        }
        let modifiers = UInt32(controlKey | optionKey) | (self == .selectionTranslate ? UInt32(cmdKey) : 0)
        return .init(keyCode: code, modifiers: modifiers, key: key)
    }
}

struct ScreenShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let key: String
    var label: String {
        var value = ""
        if modifiers & UInt32(controlKey) != 0 { value += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { value += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { value += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { value += "⌘" }
        return value + key
    }
    var hasCommandModifier: Bool { modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 }
    func conflicts(with other: ScreenShortcut) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }
}

enum PinDoubleClick: String, CaseIterable, Identifiable {
    case close, copy, reset
    var id: String { rawValue }
    var title: String {
        switch self { case .close: return "关闭贴图"; case .copy: return "复制贴图"; case .reset: return "恢复原尺寸" }
    }
}

enum PinWheel: String, CaseIterable, Identifiable {
    case zoom, opacity, none
    var id: String { rawValue }
    var title: String {
        switch self { case .zoom: return "缩放贴图"; case .opacity: return "调整透明度"; case .none: return "不操作" }
    }
}

enum ScreenImage {
    static func cgImage(_ image: NSImage) throws -> CGImage {
        guard let value = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw WorkbenchError.message("无法读取图片。")
        }
        return value
    }
    static func png(_ image: NSImage) throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: try cgImage(image))
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw WorkbenchError.message("无法生成 PNG 图片。")
        }
        return data
    }
    static func copy(_ image: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
    static func pinSize(_ size: NSSize, scale: CGFloat, maximum: NSSize) -> NSSize {
        let fit = min(1, maximum.width / max(1, size.width), maximum.height / max(1, size.height))
        let factor = min(4, max(0.1, scale)) * fit
        return NSSize(width: max(1, size.width * factor), height: max(1, size.height * factor))
    }
}

enum ScreenOCR {
    static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["en-US", "zh-Hans", "zh-Hant", "ja-JP", "ko-KR"].filter(supported.contains)
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
