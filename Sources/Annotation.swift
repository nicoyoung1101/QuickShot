import AppKit

enum Tool: Int, CaseIterable {
    case rect, ellipse, arrow, pen, text, mosaic

    var symbol: String {
        switch self {
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .pen: return "scribble"
        case .text: return "textformat"
        case .mosaic: return "checkerboard.rectangle"
        }
    }

    var tip: String {
        switch self {
        case .rect: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .text: return "文字"
        case .mosaic: return "马赛克"
        }
    }
}

func rectFrom(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
}

struct Annotation {
    var tool: Tool
    var color: NSColor
    var lineWidth: CGFloat = 3
    var points: [CGPoint]
    var text: String = ""
    var fontSize: CGFloat = 20
    var textRect: CGRect = .zero

    var rect: CGRect { rectFrom(points.first ?? .zero, points.last ?? .zero) }

    var isMeaningful: Bool {
        switch tool {
        case .pen: return points.count > 1
        case .text: return !text.isEmpty
        case .arrow:
            guard let a = points.first, let b = points.last else { return false }
            return hypot(a.x - b.x, a.y - b.y) > 4
        default: return rect.width > 2 && rect.height > 2
        }
    }

    static func textFont(_ size: CGFloat) -> NSFont { .boldSystemFont(ofSize: size) }

    /// 在当前 NSGraphicsContext 里绘制（坐标与覆盖层视图一致）。
    func draw(pixelated: CGImage?, imageBounds: CGRect) {
        color.setStroke()
        color.setFill()
        switch tool {
        case .rect:
            let p = NSBezierPath(rect: rect)
            p.lineWidth = lineWidth
            p.lineJoinStyle = .round
            p.stroke()
        case .ellipse:
            let p = NSBezierPath(ovalIn: rect)
            p.lineWidth = lineWidth
            p.stroke()
        case .arrow:
            drawArrow()
        case .pen:
            guard let first = points.first else { return }
            let p = NSBezierPath()
            p.move(to: first)
            for pt in points.dropFirst() { p.line(to: pt) }
            p.lineWidth = lineWidth
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.stroke()
        case .text:
            let attrs: [NSAttributedString.Key: Any] = [.font: Annotation.textFont(fontSize), .foregroundColor: color]
            NSAttributedString(string: text, attributes: attrs).draw(in: textRect)
        case .mosaic:
            guard let px = pixelated, let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.interpolationQuality = .none
            ctx.draw(px, in: imageBounds)
            ctx.restoreGState()
        }
    }

    private func drawArrow() {
        guard let s = points.first, let e = points.last else { return }
        let dx = e.x - s.x, dy = e.y - s.y
        let len = hypot(dx, dy)
        guard len > 1 else { return }
        let headLen = min(max(16, lineWidth * 5), len)
        let angle = atan2(dy, dx)
        let spread = CGFloat.pi / 7
        let p1 = CGPoint(x: e.x - headLen * cos(angle - spread), y: e.y - headLen * sin(angle - spread))
        let p2 = CGPoint(x: e.x - headLen * cos(angle + spread), y: e.y - headLen * sin(angle + spread))
        let shaftEnd = CGPoint(x: e.x - headLen * 0.8 * cos(angle), y: e.y - headLen * 0.8 * sin(angle))
        let shaft = NSBezierPath()
        shaft.move(to: s)
        shaft.line(to: shaftEnd)
        shaft.lineWidth = lineWidth
        shaft.lineCapStyle = .round
        shaft.stroke()
        let head = NSBezierPath()
        head.move(to: e)
        head.line(to: p1)
        head.line(to: p2)
        head.close()
        head.fill()
    }
}

// MARK: - 工具栏

final class ClosureButton: NSButton {
    var handler: (() -> Void)?

    convenience init(symbol: String, tip: String, fallback: String, handler: @escaping () -> Void) {
        self.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(cfg) {
            image = img
            imagePosition = .imageOnly
            title = ""
        } else {
            title = fallback
        }
        isBordered = false
        contentTintColor = .white
        toolTip = tip
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

final class ColorDot: NSButton {
    var dotColor: NSColor = .red
    var isChosen = false { didSet { needsDisplay = true } }
    var handler: (() -> Void)?

    convenience init(color: NSColor, handler: @escaping () -> Void) {
        self.init(frame: NSRect(x: 0, y: 0, width: 22, height: 32))
        dotColor = color
        isBordered = false
        title = ""
        self.handler = handler
        target = self
        action = #selector(fire)
    }

    @objc private func fire() { handler?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = isChosen ? 16 : 12
        let r = CGRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)
        dotColor.setFill()
        NSBezierPath(ovalIn: r).fill()
        if isChosen || dotColor == .black {
            NSColor.white.setStroke()
            let p = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
            p.lineWidth = isChosen ? 2 : 1
            p.stroke()
        }
    }
}

enum ToolbarAction {
    case tool(Tool), color(NSColor), undo, pin, save, cancel, copy
}

final class ToolbarView: NSView {
    static let palette: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]

    private var toolButtons: [Tool: ClosureButton] = [:]
    private var dots: [ColorDot] = []
    var onAction: ((ToolbarAction) -> Void)?

    init() {
        super.init(frame: .zero)
        var x: CGFloat = 6
        func place(_ v: NSView) {
            v.frame.origin = CGPoint(x: x, y: 4)
            addSubview(v)
            x += v.frame.width
        }
        func gap() { x += 8 }

        for t in Tool.allCases {
            let b = ClosureButton(symbol: t.symbol, tip: t.tip, fallback: String(t.tip.prefix(1))) { [weak self] in
                self?.onAction?(.tool(t))
            }
            toolButtons[t] = b
            place(b)
        }
        gap()
        for c in ToolbarView.palette {
            let d = ColorDot(color: c) { [weak self] in self?.onAction?(.color(c)) }
            dots.append(d)
            place(d)
        }
        gap()
        place(ClosureButton(symbol: "arrow.uturn.backward", tip: "撤销 (⌘Z)", fallback: "撤") { [weak self] in
            self?.onAction?(.undo)
        })
        gap()
        place(ClosureButton(symbol: "pin", tip: "贴图到桌面", fallback: "贴") { [weak self] in
            self?.onAction?(.pin)
        })
        place(ClosureButton(symbol: "square.and.arrow.down", tip: "保存 (⌘S)", fallback: "存") { [weak self] in
            self?.onAction?(.save)
        })
        gap()
        place(ClosureButton(symbol: "xmark", tip: "取消 (Esc)", fallback: "✕") { [weak self] in
            self?.onAction?(.cancel)
        })
        let done = ClosureButton(symbol: "checkmark", tip: "复制到剪贴板 (↩ / ⌘C)", fallback: "✓") { [weak self] in
            self?.onAction?(.copy)
        }
        done.contentTintColor = .systemGreen
        gap()
        place(done)
        frame.size = CGSize(width: x + 6, height: 40)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(tool: Tool?, color: NSColor) {
        for (t, b) in toolButtons { b.contentTintColor = (t == tool) ? .systemBlue : .white }
        for d in dots { d.isChosen = (d.dotColor == color) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.13, alpha: 0.94).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {} // 吞掉工具栏空白处的点击
}
