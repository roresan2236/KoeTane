import AppKit

// 種から芽が出る形の波形を、各解像度に直接描画する。
func draw(_ size: Int, to url: URL) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(size) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
    let tile = NSBezierPath(roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 190, yRadius: 190)
    let tint = NSColor(srgbRed: 0.13, green: 0.29, blue: 0.37, alpha: 1)
    let dark = NSColor(srgbRed: 0.03, green: 0.07, blue: 0.17, alpha: 1)
    NSGradient(starting: tint, ending: dark)!.draw(in: tile, angle: -65)
    let mint = NSColor(srgbRed: 0.47, green: 1, blue: 0.79, alpha: 1)
    for (i, h) in [120, 300, 370, 245, 120].enumerated() {
        (i == 2 ? mint : NSColor.white).setFill()
        let rect = NSRect(x: 232+i*120, y: 459-h/2, width: 80, height: h)
        NSBezierPath(roundedRect: rect, xRadius: 40, yRadius: 40).fill()
    }
    let leaf = NSBezierPath()
    leaf.move(to: NSPoint(x: 519, y: 675))
    leaf.curve(to: NSPoint(x: 713, y: 793), controlPoint1: NSPoint(x: 533, y: 776), controlPoint2: NSPoint(x: 617, y: 815))
    leaf.curve(to: NSPoint(x: 519, y: 675), controlPoint1: NSPoint(x: 697, y: 692), controlPoint2: NSPoint(x: 618, y: 652))
    mint.setFill()
    leaf.fill()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@2x"
        try draw(size * scale, to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
