import AppKit
// 사용: swift icon.swift <출력.iconset>
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (pt, scale) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let px = pt * scale, s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSGradient(starting: NSColor(red: 0.20, green: 0.22, blue: 0.30, alpha: 1), ending: NSColor(red: 0.09, green: 0.10, blue: 0.15, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18), angle: -90)
    let bars: [(CGFloat, CGFloat, NSColor)] = [(0.62, 0.44, .systemGreen), (0.47, 0.32, .systemPurple), (0.32, 0.50, .systemOrange)]
    for (y, w, c) in bars {
        c.setFill()
        NSBezierPath(roundedRect: NSRect(x: s * 0.24, y: s * y, width: s * w, height: s * 0.07), xRadius: s * 0.035, yRadius: s * 0.035).fill()
    }
    let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name))
}
