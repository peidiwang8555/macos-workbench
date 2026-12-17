import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func rounded(_ rect: NSRect, radius: CGFloat, fill: NSColor, stroke: NSColor? = nil, width: CGFloat = 2) {
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    fill.setFill()
    path.fill()
    if let stroke { stroke.setStroke(); path.lineWidth = width; path.stroke() }
}

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let cyan = NSColor(srgbRed: 0.37, green: 0.94, blue: 0.82, alpha: 1)
    let edge = NSColor(srgbRed: 0.17, green: 0.28, blue: 0.29, alpha: 1)
    rounded(NSRect(x: 82, y: 72, width: 860, height: 860), radius: 192,
            fill: NSColor(srgbRed: 0.018, green: 0.027, blue: 0.035, alpha: 1))
    rounded(NSRect(x: 95, y: 89, width: 834, height: 834), radius: 181,
            fill: NSColor(srgbRed: 0.045, green: 0.069, blue: 0.082, alpha: 1), stroke: edge, width: 4)
    for (x, y) in [(CGFloat(258), CGFloat(258)), (534, 258), (534, 534)] {
        rounded(NSRect(x: x, y: y, width: 232, height: 232), radius: 49,
                fill: NSColor(srgbRed: 0.075, green: 0.12, blue: 0.135, alpha: 1), stroke: edge, width: 4)
        rounded(NSRect(x: x + 85, y: y + 85, width: 62, height: 62), radius: 15,
                fill: NSColor(srgbRed: 0.33, green: 0.48, blue: 0.49, alpha: 1))
    }
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = cyan.withAlphaComponent(0.32)
    glow.shadowBlurRadius = 38
    glow.shadowOffset = .zero
    glow.set()
    rounded(NSRect(x: 258, y: 534, width: 232, height: 232), radius: 49, fill: cyan)
    NSGraphicsContext.restoreGraphicsState()
    rounded(NSRect(x: 343, y: 619, width: 62, height: 62), radius: 15,
            fill: NSColor(srgbRed: 0.035, green: 0.12, blue: 0.12, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 2 ? "@2x" : ""
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
}
