// 生成 QuickShot 的 App 图标：swift tools/make_icon.swift <输出目录>
import AppKit

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // 底板：macOS 图标网格（824pt 圆角方块，居中）
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = NSBezierPath(roundedRect: plate, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 24
    shadow.set()
    NSColor.black.setFill()
    platePath.fill()
    ctx.restoreGState()

    ctx.saveGState()
    platePath.addClip()
    let bg = NSGradient(colors: [NSColor(srgbRed: 0.18, green: 0.83, blue: 0.95, alpha: 1),
                                 NSColor(srgbRed: 0.16, green: 0.45, blue: 0.98, alpha: 1),
                                 NSColor(srgbRed: 0.36, green: 0.25, blue: 0.90, alpha: 1)])!
    bg.draw(in: plate, angle: -60)
    // 上半部轻微高光
    let gloss = NSGradient(colors: [NSColor(white: 1, alpha: 0.18), NSColor(white: 1, alpha: 0)])!
    gloss.draw(in: CGRect(x: 100, y: 512, width: 824, height: 412), angle: -90)
    ctx.restoreGState()

    // 取景框四角
    NSColor.white.setStroke()
    let inset: CGFloat = 250, len: CGFloat = 130, lw: CGFloat = 46
    let lo = inset, hi = 1024 - inset
    for (x, y, dx, dy) in [(lo, lo, 1.0, 1.0), (hi, lo, -1.0, 1.0), (lo, hi, 1.0, -1.0), (hi, hi, -1.0, -1.0)] {
        let p = NSBezierPath()
        p.move(to: CGPoint(x: x, y: y + dy * len))
        p.line(to: CGPoint(x: x, y: y))
        p.line(to: CGPoint(x: x + dx * len, y: y))
        p.lineWidth = lw
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        p.stroke()
    }

    // 中间的闪电
    let bolt = NSBezierPath()
    let pts: [CGPoint] = [(560, 760), (382, 488), (500, 488), (452, 264), (642, 552), (520, 552), (560, 760)]
        .map { CGPoint(x: $0.0, y: $0.1) }
    bolt.move(to: pts[0])
    for p in pts.dropFirst() { bolt.line(to: p) }
    bolt.close()
    bolt.lineJoinStyle = .round
    ctx.saveGState()
    let bs = NSShadow()
    bs.shadowColor = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.4, alpha: 0.35)
    bs.shadowOffset = NSSize(width: 0, height: -8)
    bs.shadowBlurRadius = 16
    bs.set()
    NSColor(srgbRed: 1, green: 0.86, blue: 0.25, alpha: 1).setFill()
    bolt.fill()
    ctx.restoreGState()
    NSColor.white.setStroke()
    bolt.lineWidth = 14
    bolt.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "QuickShot.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let data = render(base * scale).representation(using: .png, properties: [:])!
        try! data.write(to: out.appendingPathComponent(name))
    }
}
print("wrote \(out.path)")
