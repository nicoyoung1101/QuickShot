import AppKit
import Carbon.HIToolbox

/// 贴图：把截图钉在屏幕最上层。拖动移动，滚轮缩放，双击 / Esc 关闭，右键菜单。
@MainActor
final class PinManager {
    static let shared = PinManager()
    private(set) var panels: [PinPanel] = []

    func pin(image: CGImage, pointSize: CGSize, frame: CGRect) {
        let p = PinPanel(image: image, pointSize: pointSize, frame: frame)
        p.onClose = { [weak self, weak p] in self?.panels.removeAll { $0 === p } }
        panels.append(p)
        p.orderFrontRegardless()
        p.makeKey()
    }

    func closeAll() {
        for p in panels { p.close() }
    }
}

final class PinPanel: NSPanel {
    var onClose: (() -> Void)?

    init(image: CGImage, pointSize: CGSize, frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = PinView(image: image, pointSize: pointSize)
        setFrame(frame, display: true)
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        onClose?()
        onClose = nil
    }
}

final class PinView: NSView {
    private let image: CGImage
    private let pointSize: CGSize
    private var zoom: CGFloat = 1

    init(image: CGImage, pointSize: CGSize) {
        self.image = image
        self.pointSize = pointSize
        super.init(frame: CGRect(origin: .zero, size: pointSize))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = zoom == 1 ? .none : .high
        ctx.draw(image, in: bounds)
        NSColor.systemBlue.withAlphaComponent(0.5).setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 2 {
            window?.close()
        } else {
            window?.performDrag(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let w = window else { return }
        let delta = event.scrollingDeltaY
        let factor = 1 + delta * (event.hasPreciseScrollingDeltas ? 0.004 : 0.05)
        zoom = min(max(zoom * factor, 0.1), 8)
        let newSize = CGSize(width: pointSize.width * zoom, height: pointSize.height * zoom)
        let f = w.frame
        let m = NSEvent.mouseLocation
        let rx = (m.x - f.minX) / f.width, ry = (m.y - f.minY) / f.height
        w.setFrame(CGRect(x: m.x - rx * newSize.width, y: m.y - ry * newSize.height,
                          width: newSize.width, height: newSize.height), display: true)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape {
            window?.close()
        } else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            copy(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "复制", action: #selector(copy(_:)), keyEquivalent: "").target = self
        m.addItem(withTitle: "保存…", action: #selector(saveImage), keyEquivalent: "").target = self
        m.addItem(withTitle: "恢复原始大小", action: #selector(resetZoom), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "关闭贴图", action: #selector(closePin), keyEquivalent: "").target = self
        return m
    }

    @objc func copy(_ sender: Any?) {
        if Output.copy(image, pointSize: pointSize) { Toast.show("已复制到剪贴板") }
    }

    @objc private func saveImage() { Output.save(image, pointSize: pointSize) }

    @objc private func resetZoom() {
        guard let w = window else { return }
        zoom = 1
        let f = w.frame
        w.setFrame(CGRect(x: f.minX, y: f.maxY - pointSize.height, width: pointSize.width, height: pointSize.height),
                   display: true)
        needsDisplay = true
    }

    @objc private func closePin() { window?.close() }
}
