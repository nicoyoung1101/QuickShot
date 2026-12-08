import AppKit
import Carbon.HIToolbox
import CoreImage

enum FinishAction { case copy, save, pin }

// MARK: - 一次截图会话：每块屏幕一个全屏覆盖窗口

@MainActor
final class CaptureController {
    private(set) var windows: [OverlayWindow] = []
    private(set) var views: [OverlayView] = []
    weak var activeView: OverlayView?
    let previousApp: NSRunningApplication?
    var onEnd: (() -> Void)?
    private var ended = false

    init(shots: [(NSScreen, CGImage)], windowRects: [CGRect], previousApp: NSRunningApplication?) {
        self.previousApp = previousApp
        for (screen, image) in shots {
            let f = screen.frame
            let local = windowRects.compactMap { r -> CGRect? in
                let i = r.intersection(f)
                guard !i.isNull, i.width >= 8, i.height >= 8 else { return nil }
                return i.offsetBy(dx: -f.minX, dy: -f.minY)
            }
            let w = OverlayWindow(screen: screen)
            let v = OverlayView(frame: CGRect(origin: .zero, size: f.size),
                                controller: self, screen: screen, image: image, windowRects: local)
            w.contentView = v
            windows.append(w)
            views.append(v)
        }
    }

    func show() {
        guard !windows.isEmpty else { end(restore: true); return }
        NSApp.activate(ignoringOtherApps: true)
        for w in windows { w.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        let idx = windows.firstIndex(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? 0
        focus(views[idx])
        views[idx].prime(atScreenPoint: mouse)
        NSCursor.crosshair.set()
    }

    func focus(_ v: OverlayView) {
        guard activeView !== v else { return }
        let old = activeView
        activeView = v
        v.window?.makeKeyAndOrderFront(nil)
        v.window?.makeFirstResponder(v)
        old?.needsDisplay = true
        v.needsDisplay = true
    }

    /// 某块屏幕开始框选：其它屏幕回到初始状态。
    func claim(_ v: OverlayView) {
        for o in views where o !== v { o.reset() }
        focus(v)
    }

    func cancel() { end(restore: true) }

    func complete(image: CGImage, pointSize: CGSize, screenRect: CGRect, screen: NSScreen, action: FinishAction) {
        switch action {
        case .copy:
            end(restore: true)
            if Output.copy(image, pointSize: pointSize) {
                Toast.show("已复制到剪贴板", on: screen)
            } else {
                Toast.show("复制失败", on: screen)
            }
        case .pin:
            end(restore: true)
            PinManager.shared.pin(image: image, pointSize: pointSize, frame: screenRect)
        case .save:
            end(restore: false)
            let prev = previousApp
            Output.save(image, pointSize: pointSize) {
                if let prev, prev != NSRunningApplication.current { prev.activate() }
            }
        }
    }

    private func end(restore: Bool) {
        guard !ended else { return }
        ended = true
        for w in windows { w.orderOut(nil) }
        if restore, let prev = previousApp, prev != NSRunningApplication.current {
            prev.activate()
        }
        // 延后释放，避免在窗口自身的事件处理中销毁它
        DispatchQueue.main.async { [self] in
            windows.removeAll()
            views.removeAll()
            onEnd?()
        }
    }
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - 覆盖层视图：框选、调整、标注

final class OverlayView: NSView, NSTextFieldDelegate {
    private enum State { case idle, selecting, selected }
    private enum Handle { case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight }
    private enum DragMode { case none, pendingClick, pendingReselect, newSelection, move, resize(Handle), annotate }

    private weak var controller: CaptureController?
    private let screenRef: NSScreen
    private let base: CGImage
    private let scale: CGFloat
    private let windowRects: [CGRect]
    private lazy var pixelated: CGImage? = makePixelated()

    private var state: State = .idle
    private var selection: CGRect = .zero
    private var hoverRect: CGRect?
    private var mouse: CGPoint = .zero
    private var dragMode: DragMode = .none
    private var dragStart: CGPoint = .zero
    private var dragOrigRect: CGRect = .zero
    private var drawing: Annotation?
    private var annotations: [Annotation] = []
    private var tool: Tool? { didSet { toolbar.update(tool: tool, color: color) } }
    private var color: NSColor = .systemRed { didSet { toolbar.update(tool: tool, color: color) } }
    private var textField: NSTextField?
    private var lastMouseUp: TimeInterval = 0
    private let toolbar = ToolbarView()

    init(frame: CGRect, controller: CaptureController, screen: NSScreen, image: CGImage, windowRects: [CGRect]) {
        self.controller = controller
        self.screenRef = screen
        self.base = image
        self.scale = CGFloat(image.width) / max(frame.width, 1)
        self.windowRects = windowRects
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
        toolbar.isHidden = true
        toolbar.onAction = { [weak self] in self?.handleToolbar($0) }
        toolbar.update(tool: nil, color: color)
        addSubview(toolbar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var isActive: Bool { controller?.activeView === self }

    func prime(atScreenPoint p: CGPoint) {
        mouse = CGPoint(x: p.x - screenRef.frame.minX, y: p.y - screenRef.frame.minY)
        updateHover()
        needsDisplay = true
    }

    func reset() {
        commitText()
        state = .idle
        selection = .zero
        annotations.removeAll()
        drawing = nil
        dragMode = .none
        tool = nil
        toolbar.isHidden = true
        hoverRect = nil
        needsDisplay = true
    }

    // MARK: 坐标辅助

    private func clampToBounds(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    private func snap(_ r: CGRect) -> CGRect {
        func s(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let minX = s(r.minX), minY = s(r.minY), maxX = s(r.maxX), maxY = s(r.maxY)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func updateHover() {
        hoverRect = windowRects.first(where: { $0.contains(mouse) }) ?? bounds
    }

    private func resizeHandle(at p: CGPoint) -> Handle? {
        let r = selection, t: CGFloat = 6
        guard state == .selected, r.insetBy(dx: -t, dy: -t).contains(p) else { return nil }
        let l = abs(p.x - r.minX) <= t, rt = abs(p.x - r.maxX) <= t
        let b = abs(p.y - r.minY) <= t, tp = abs(p.y - r.maxY) <= t
        switch (l, rt, b, tp) {
        case (true, _, _, true): return .topLeft
        case (_, true, _, true): return .topRight
        case (true, _, true, _): return .bottomLeft
        case (_, true, true, _): return .bottomRight
        case (true, _, _, _): return .left
        case (_, true, _, _): return .right
        case (_, _, true, _): return .bottom
        case (_, _, _, true): return .top
        default: return nil
        }
    }

    // MARK: 鼠标

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        controller?.focus(self)
        if state == .idle { updateHover() }
        updateCursor()
        needsDisplay = true
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }

    private func updateCursor() {
        if !toolbar.isHidden && toolbar.frame.contains(mouse) { NSCursor.arrow.set(); return }
        guard state == .selected else { NSCursor.crosshair.set(); return }
        if let h = resizeHandle(at: mouse) {
            switch h {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            default: NSCursor.crosshair.set()
            }
        } else if selection.contains(mouse) {
            switch tool {
            case nil: NSCursor.openHand.set()
            case .text: NSCursor.iBeam.set()
            default: NSCursor.crosshair.set()
            }
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = clampToBounds(convert(event.locationInWindow, from: nil))
        mouse = p
        if textField != nil {
            commitText()
            if tool == .text { return }
        }
        controller?.claim(self)
        dragStart = p

        switch state {
        case .idle, .selecting:
            dragMode = .pendingClick
        case .selected:
            if let h = resizeHandle(at: p) {
                dragMode = .resize(h)
                dragOrigRect = selection
                toolbar.isHidden = true
            } else if selection.contains(p) {
                if let tool {
                    if tool == .text {
                        beginText(at: p)
                        dragMode = .none
                    } else {
                        drawing = Annotation(tool: tool, color: color,
                                             lineWidth: tool == .pen ? 3 : 3, points: [p, p])
                        if tool == .pen { drawing?.points = [p] }
                        dragMode = .annotate
                    }
                } else {
                    dragMode = .move
                    dragOrigRect = selection
                    toolbar.isHidden = true
                    NSCursor.closedHand.set()
                }
            } else if annotations.isEmpty {
                // 选区外按下：只有真的拖动了才重新框选，单击（含触控板轻点）不会丢掉选区
                dragMode = .pendingReselect
            } else {
                dragMode = .none
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = clampToBounds(convert(event.locationInWindow, from: nil))
        mouse = p
        switch dragMode {
        case .pendingReselect:
            if hypot(p.x - dragStart.x, p.y - dragStart.y) > 3 {
                tool = nil
                toolbar.isHidden = true
                dragMode = .newSelection
                state = .selecting
                selection = rectFrom(dragStart, p)
            }
        case .pendingClick:
            if hypot(p.x - dragStart.x, p.y - dragStart.y) > 3 {
                dragMode = .newSelection
                state = .selecting
                selection = rectFrom(dragStart, p)
            }
        case .newSelection:
            selection = rectFrom(dragStart, p)
        case .move:
            var r = dragOrigRect.offsetBy(dx: p.x - dragStart.x, dy: p.y - dragStart.y)
            r.origin.x = min(max(0, r.origin.x), bounds.width - r.width)
            r.origin.y = min(max(0, r.origin.y), bounds.height - r.height)
            selection = r
        case .resize(let h):
            let o = dragOrigRect
            var minX = o.minX, maxX = o.maxX, minY = o.minY, maxY = o.maxY
            if [.left, .topLeft, .bottomLeft].contains(h) { minX = p.x }
            if [.right, .topRight, .bottomRight].contains(h) { maxX = p.x }
            if [.bottom, .bottomLeft, .bottomRight].contains(h) { minY = p.y }
            if [.top, .topLeft, .topRight].contains(h) { maxY = p.y }
            selection = CGRect(x: min(minX, maxX), y: min(minY, maxY),
                               width: abs(maxX - minX), height: abs(maxY - minY))
        case .annotate:
            let q = CGPoint(x: min(max(p.x, selection.minX), selection.maxX),
                            y: min(max(p.y, selection.minY), selection.maxY))
            if drawing?.tool == .pen {
                drawing?.points.append(q)
            } else {
                drawing?.points[1] = q
            }
        case .none:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        lastMouseUp = event.timestamp
        switch dragMode {
        case .pendingClick:
            // 没拖动 = 单击：选中鼠标下的窗口
            if let h = hoverRect {
                selection = snap(h.intersection(bounds))
                state = .selected
            }
        case .newSelection:
            if selection.width < 3 || selection.height < 3 {
                state = .idle
                updateHover()
            } else {
                selection = snap(selection)
                state = .selected
            }
        case .move, .resize:
            selection = snap(selection)
            if selection.width < 2 || selection.height < 2 { selection = snap(dragOrigRect) }
        case .annotate:
            if let d = drawing, d.isMeaningful { annotations.append(d) }
            drawing = nil
        case .none, .pendingReselect:
            break
        }
        if case .none = dragMode {} else { Log.write("松开鼠标：模式=\(dragMode) 状态=\(state) 选区=\(Int(selection.width))x\(Int(selection.height))") }
        dragMode = .none
        if state == .selected { showToolbar() }
        updateCursor()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        // 右键：有选区时取消选区，没有时退出截图
        Log.write("右键：状态=\(state)")
        if state == .selected && annotations.isEmpty {
            reset()
            mouse = convert(event.locationInWindow, from: nil)
            updateHover()
        } else if state == .idle {
            controller?.cancel()
        }
    }

    // MARK: 键盘

    override func keyDown(with event: NSEvent) {
        let code = Int(event.keyCode)
        let shift = event.modifierFlags.contains(.shift)
        switch code {
        case kVK_Escape:
            Log.write("取消：Esc")
            controller?.cancel()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if state == .selected { finish(.copy, via: "回车键") }
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            guard state == .selected, annotations.isEmpty else { return }
            let d: CGFloat = shift ? 10 : 1 / scale
            var r = selection
            switch code {
            case kVK_LeftArrow: r.origin.x -= d
            case kVK_RightArrow: r.origin.x += d
            case kVK_UpArrow: r.origin.y += d
            default: r.origin.y -= d
            }
            r.origin.x = min(max(0, r.origin.x), bounds.width - r.width)
            r.origin.y = min(max(0, r.origin.y), bounds.height - r.height)
            selection = r
            showToolbar()
            needsDisplay = true
        default:
            let ch = event.charactersIgnoringModifiers?.lowercased()
            if event.modifierFlags.contains(.command) {
                switch ch {
                case "c": copy(nil)
                case "z": undo(nil)
                case "s": saveDocument(nil)
                default: super.keyDown(with: event)
                }
            } else if ch == "c" && state != .selected {
                copyColor()
            } else if state == .selected, let n = Int(ch ?? ""), (1...Tool.allCases.count).contains(n) {
                handleToolbar(.tool(Tool.allCases[n - 1]))
            }
        }
    }

    // 编辑菜单的 ⌘C / ⌘Z / ⌘S 会走这里
    @objc func copy(_ sender: Any?) {
        guard state == .selected else { return }
        let since = ProcessInfo.processInfo.systemUptime - lastMouseUp
        if let reason = KeySource.rejectReason(event: NSApp.currentEvent) {
            Log.write("已忽略 ⌘C：\(reason)，距松开鼠标 \(Int(since * 1000))ms")
            return
        }
        finish(.copy, via: "⌘C（距松开鼠标 \(Int(since * 1000))ms）")
    }
    @objc func undo(_ sender: Any?) {
        if !annotations.isEmpty { annotations.removeLast(); needsDisplay = true }
    }
    @objc func saveDocument(_ sender: Any?) { if state == .selected { finish(.save, via: "⌘S") } }

    private func copyColor() {
        guard let (_, hex) = pixelColor(at: mouse) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
        Toast.show("已复制颜色 \(hex)", on: screenRef)
    }

    // MARK: 工具栏

    private func handleToolbar(_ action: ToolbarAction) {
        switch action {
        case .tool(let t):
            commitText()
            tool = (tool == t) ? nil : t
        case .color(let c):
            color = c
            textField?.textColor = c
        case .undo: undo(nil)
        case .pin: finish(.pin, via: "工具栏-贴图")
        case .save: finish(.save, via: "工具栏-保存")
        case .cancel: Log.write("取消：工具栏 ✕"); controller?.cancel()
        case .copy: finish(.copy, via: "工具栏-✓")
        }
        window?.makeFirstResponder(textField ?? self)
        needsDisplay = true
    }

    private func showToolbar() {
        let s = toolbar.frame.size
        var x = selection.maxX - s.width
        var y = selection.minY - s.height - 8
        if y < 4 {
            y = selection.maxY + 8
            if y + s.height > bounds.height - 4 { y = selection.minY + 8 }
        }
        x = min(max(4, x), bounds.width - s.width - 4)
        toolbar.frame.origin = CGPoint(x: x, y: y)
        toolbar.isHidden = false
        window?.invalidateCursorRects(for: self)
    }

    // MARK: 文字

    private func beginText(at p: CGPoint) {
        let font = Annotation.textFont(20)
        let f = NSTextField(string: "")
        f.font = font
        f.textColor = color
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.isEditable = true
        f.isSelectable = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.delegate = self
        f.wantsLayer = true
        f.layer?.borderColor = NSColor(white: 1, alpha: 0.7).cgColor
        f.layer?.borderWidth = 1
        f.layer?.cornerRadius = 2
        let h = ceil(font.ascender - font.descender + font.leading) + 6
        f.frame = CGRect(x: p.x - 2, y: p.y - h / 2, width: 60, height: h)
        addSubview(f)
        textField = f
        window?.makeFirstResponder(f)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = textField else { return }
        let w = f.attributedStringValue.size().width + 16
        f.frame.size.width = max(60, min(w, bounds.width - f.frame.minX))
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) || sel == #selector(NSResponder.insertNewline(_:)) {
            commitText()
            return true
        }
        return false
    }

    private func commitText() {
        guard let f = textField else { return }
        textField = nil
        let s = f.stringValue
        if !s.isEmpty {
            var r = f.frame
            r.origin.x += 2
            r.size.width += 40
            annotations.append(Annotation(tool: .text, color: f.textColor ?? color,
                                          points: [f.frame.origin], text: s, fontSize: 20, textRect: r))
        }
        f.delegate = nil
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: 完成

    private func finish(_ action: FinishAction, via trigger: String) {
        Log.write("完成：\(action) 触发方式=\(trigger) 选区=\(Int(selection.width))x\(Int(selection.height))pt")
        commitText()
        guard state == .selected, selection.width >= 1, selection.height >= 1,
              let img = renderSelection() else { return }
        let screenRect = selection.offsetBy(dx: screenRef.frame.minX, dy: screenRef.frame.minY)
        controller?.complete(image: img, pointSize: selection.size, screenRect: screenRect,
                             screen: screenRef, action: action)
    }

    /// 按原生像素把选区（含标注）渲染成图片。
    private func renderSelection() -> CGImage? {
        let r = selection
        let pw = Int((r.width * scale).rounded()), ph = Int((r.height * scale).rounded())
        guard pw > 0, ph > 0 else { return nil }
        let space = base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ?? CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx else { return nil }
        ctx.scaleBy(x: CGFloat(pw) / r.width, y: CGFloat(ph) / r.height)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        ctx.interpolationQuality = .none
        ctx.draw(base, in: bounds)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for a in annotations { a.draw(pixelated: pixelated, imageBounds: bounds) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private func makePixelated() -> CGImage? {
        let ci = CIImage(cgImage: base)
        guard let f = CIFilter(name: "CIPixellate") else { return nil }
        f.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        f.setValue(max(8, 9 * scale), forKey: kCIInputScaleKey)
        f.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let out = f.outputImage?.cropped(to: ci.extent) else { return nil }
        return CIContext(options: nil).createCGImage(out, from: ci.extent)
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .none
        ctx.draw(base, in: bounds)

        switch state {
        case .idle:
            if isActive, let h = hoverRect {
                dimOutside(h)
                NSColor.systemBlue.setStroke()
                let p = NSBezierPath(rect: h.insetBy(dx: 1.5, dy: 1.5))
                p.lineWidth = 3
                p.stroke()
                drawSizeLabel(for: h)
            } else {
                NSColor(white: 0, alpha: 0.4).setFill()
                bounds.fill()
            }
            if isActive { drawLoupe() }
        case .selecting, .selected:
            dimOutside(selection)
            ctx.saveGState()
            ctx.clip(to: selection)
            for a in annotations { a.draw(pixelated: pixelated, imageBounds: bounds) }
            drawing?.draw(pixelated: pixelated, imageBounds: bounds)
            ctx.restoreGState()

            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(rect: selection)
            border.lineWidth = 1.5
            border.stroke()
            if state == .selected { drawHandles() }
            drawSizeLabel(for: selection)
            switch dragMode {
            case .newSelection, .resize: drawLoupe()
            default: break
            }
        }
    }

    private func dimOutside(_ hole: CGRect) {
        NSColor(white: 0, alpha: 0.4).setFill()
        let p = NSBezierPath(rect: bounds)
        p.appendRect(hole)
        p.windingRule = .evenOdd
        p.fill()
    }

    private func drawHandles() {
        let r = selection
        let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                   CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY),
                   CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
        for p in pts {
            let c = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: c).fill()
            NSColor.systemBlue.setStroke()
            let b = NSBezierPath(ovalIn: c)
            b.lineWidth = 1.5
            b.stroke()
        }
    }

    private func drawSizeLabel(for r: CGRect) {
        let text = "\(Int((r.width * scale).rounded())) × \(Int((r.height * scale).rounded()))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        var box = CGRect(x: r.minX, y: r.maxY + 4, width: size.width + 12, height: size.height + 6)
        if box.maxY > bounds.height - 2 { box.origin.y = r.maxY - box.height - 4 }
        box.origin.x = min(max(2, box.origin.x), bounds.width - box.width - 2)
        NSColor(white: 0, alpha: 0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        s.draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3))
    }

    private func pixelColor(at p: CGPoint) -> (NSColor, String)? {
        let px = min(max(Int(p.x * scale), 0), base.width - 1)
        let py = min(max(Int((bounds.height - p.y) * scale), 0), base.height - 1)
        guard let c = base.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buf = [UInt8](repeating: 0, count: 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                      bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(c, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard ok else { return nil }
        let color = NSColor(srgbRed: CGFloat(buf[0]) / 255, green: CGFloat(buf[1]) / 255,
                            blue: CGFloat(buf[2]) / 255, alpha: 1)
        return (color, String(format: "#%02X%02X%02X", buf[0], buf[1], buf[2]))
    }

    /// 放大镜：显示鼠标附近像素、坐标和颜色值。
    private func drawLoupe() {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let n = 15, cell: CGFloat = 8
        let side = CGFloat(n) * cell
        let infoH: CGFloat = 40
        var origin = CGPoint(x: mouse.x + 20, y: mouse.y - 20 - side - infoH)
        if origin.x + side > bounds.width - 4 { origin.x = mouse.x - 20 - side }
        if origin.y < 4 { origin.y = mouse.y + 20 }
        let box = CGRect(x: origin.x, y: origin.y + infoH, width: side, height: side)
        let info = CGRect(x: origin.x, y: origin.y, width: side, height: infoH)

        let cx = Int(mouse.x * scale), cy = Int((bounds.height - mouse.y) * scale)
        let want = CGRect(x: cx - n / 2, y: cy - n / 2, width: n, height: n)
        let crop = want.intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))

        ctx.saveGState()
        NSColor.black.setFill()
        box.fill()
        if !crop.isNull, let img = base.cropping(to: crop) {
            let dest = CGRect(x: box.minX + (crop.minX - want.minX) * cell,
                              y: box.maxY - (crop.maxY - want.minY) * cell,
                              width: crop.width * cell, height: crop.height * cell)
            ctx.interpolationQuality = .none
            ctx.draw(img, in: dest)
        }
        // 十字准星
        NSColor.systemBlue.withAlphaComponent(0.35).setFill()
        CGRect(x: box.minX, y: box.maxY - CGFloat(n / 2 + 1) * cell, width: side, height: cell).fill()
        CGRect(x: box.minX + CGFloat(n / 2) * cell, y: box.minY, width: cell, height: side).fill()
        NSColor.white.setStroke()
        NSBezierPath(rect: CGRect(x: box.minX + CGFloat(n / 2) * cell,
                                  y: box.maxY - CGFloat(n / 2 + 1) * cell, width: cell, height: cell)).stroke()
        NSColor(white: 1, alpha: 0.9).setStroke()
        NSBezierPath(rect: box.insetBy(dx: 0.5, dy: 0.5)).stroke()

        NSColor(white: 0, alpha: 0.82).setFill()
        info.fill()
        let hex = pixelColor(at: mouse)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.white,
        ]
        NSAttributedString(string: "\(Int(mouse.x)), \(Int(bounds.height - mouse.y))", attributes: attrs)
            .draw(at: CGPoint(x: info.minX + 6, y: info.minY + 22))
        if let (c, h) = hex {
            c.setFill()
            CGRect(x: info.minX + 6, y: info.minY + 6, width: 12, height: 12).fill()
            NSAttributedString(string: "\(h)  C 复制", attributes: attrs)
                .draw(at: CGPoint(x: info.minX + 24, y: info.minY + 5))
        }
        ctx.restoreGState()
    }
}
