import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@MainActor
enum Capturer {
    /// 用 ScreenCaptureKit 对每块屏幕截一张原生分辨率的图（不含鼠标指针）。
    static func capture(screens: [NSScreen]) async throws -> [(NSScreen, CGImage)] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var result: [(NSScreen, CGImage)] = []
        for screen in screens {
            guard let id = screen.displayID,
                  let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.width = Int((screen.frame.width * scale).rounded())
            config.height = Int((screen.frame.height * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            result.append((screen, image))
        }
        return result
    }

    /// 当前屏幕上可见窗口的位置（Cocoa 全局坐标，从前到后），用于"悬停自动识别窗口"。
    static func windowRects() -> [CGRect] {
        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let primaryHeight = primary.frame.height
        var rects: [CGRect] = []
        for info in list {
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let name = info[kCGWindowName as String] as? String ?? ""
            guard pid != myPID, alpha > 0.01, layer >= 0, layer < 1000,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  b.width >= 8, b.height >= 8 else { continue }
            if owner == "Window Server" && name != "Menubar" { continue }
            let r = CGRect(x: b.minX, y: primaryHeight - b.maxY, width: b.width, height: b.height)
            // 非普通层级里铺满整屏的透明层（通知中心等）跳过
            if layer > 0 && NSScreen.screens.contains(where: { $0.frame == r }) { continue }
            rects.append(r)
        }
        return rects
    }
}

@MainActor
enum Output {
    static func bitmap(_ image: CGImage, pointSize: CGSize) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize // 让 PNG 带上正确的 DPI（Retina 下 144）
        return rep
    }

    static func pngData(_ image: CGImage, pointSize: CGSize) -> Data? {
        bitmap(image, pointSize: pointSize).representation(using: .png, properties: [:])
    }

    /// 写入剪贴板：同时放 PNG 和 TIFF，微信 / 浏览器 / Office / 预览 都能直接粘贴。
    @discardableResult
    static func copy(_ image: CGImage, pointSize: CGSize) -> Bool {
        let rep = bitmap(image, pointSize: pointSize)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return ClipboardWriter.shared.write(png: png, tiff: rep.tiffRepresentation)
    }

    static func defaultFileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "截图 \(f.string(from: Date())).png"
    }

    /// 弹出保存面板；completion 在面板关闭后调用。
    static func save(_ image: CGImage, pointSize: CGSize, completion: (() -> Void)? = nil) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = defaultFileName()
        if let dir = UserDefaults.standard.url(forKey: "lastSaveDir") {
            panel.directoryURL = dir
        } else {
            panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        }
        panel.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { resp in
            if resp == .OK, let url = panel.url, let data = pngData(image, pointSize: pointSize) {
                do {
                    try data.write(to: url)
                    UserDefaults.standard.set(url.deletingLastPathComponent(), forKey: "lastSaveDir")
                    Toast.show("已保存：\(url.lastPathComponent)")
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
            completion?()
        }
    }
}

/// 屏幕中央短暂出现的提示。
@MainActor
enum Toast {
    private static var window: NSWindow?

    static func show(_ text: String, on screen: NSScreen? = nil) {
        window?.orderOut(nil)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.sizeToFit()
        let size = CGSize(width: label.frame.width + 36, height: label.frame.height + 20)
        let target = screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        guard let vf = target?.visibleFrame else { return }
        let frame = CGRect(x: vf.midX - size.width / 2, y: vf.minY + vf.height * 0.22,
                           width: size.width, height: size.height)
        let w = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .statusBar
        w.ignoresMouseEvents = true
        w.hasShadow = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bg = NSView(frame: CGRect(origin: .zero, size: size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.85).cgColor
        bg.layer?.cornerRadius = 10
        label.frame.origin = CGPoint(x: 18, y: 10)
        bg.addSubview(label)
        w.contentView = bg
        w.orderFrontRegardless()
        window = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                w.animator().alphaValue = 0
            }, completionHandler: {
                w.orderOut(nil)
                if window === w { window = nil }
            })
        }
    }
}

/// 诊断日志：~/Library/Logs/QuickShot.log
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/QuickShot.log")

    static func write(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let line = "\(f.string(from: Date())) \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
