import AppKit
import Carbon.HIToolbox

/// 点击后录制一个新的快捷键。
final class RecorderButton: NSButton {
    var shortcut: Shortcut { didSet { refresh() } }
    var onChange: ((Shortcut) -> Void)?
    var onRecording: ((Bool) -> Void)?
    private var recording = false

    init(shortcut: Shortcut) {
        self.shortcut = shortcut
        super.init(frame: .zero)
        bezelStyle = .rounded
        target = self
        action = #selector(start)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        title = recording ? "请按下快捷键…（Esc 取消）" : shortcut.display
    }

    @objc private func start() {
        recording = true
        refresh()
        onRecording?(true)
        window?.makeFirstResponder(self)
    }

    private func stop() {
        guard recording else { return }
        recording = false
        refresh()
        onRecording?(false)
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        stop()
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if recording && event.type == .keyDown {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if Int(event.keyCode) == kVK_Escape && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            stop()
            return
        }
        if let s = Shortcut.from(event: event) {
            shortcut = s
            recording = false
            refresh()
            onChange?(s)
            onRecording?(false)
        } else {
            NSSound.beep()
        }
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let statusLabel = NSTextField(labelWithString: "")
    private let permissionButton = NSButton(title: "授予屏幕录制权限…", target: nil, action: nil)
    private let regionButton: RecorderButton
    private let fullButton: RecorderButton
    private weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        regionButton = RecorderButton(shortcut: app.regionShortcut)
        fullButton = RecorderButton(shortcut: app.fullShortcut)
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 300),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "QuickShot"
        w.isReleasedWhenClosed = false
        // 总是出现在当前桌面（包括全屏 App 所在的空间）
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.level = .floating
        super.init(window: w)

        let v = w.contentView!
        w.delegate = self

        statusLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        statusLabel.frame = CGRect(x: 28, y: 252, width: 370, height: 20)
        v.addSubview(statusLabel)
        permissionButton.target = self
        permissionButton.action = #selector(grant)
        permissionButton.bezelStyle = .rounded
        permissionButton.frame = CGRect(x: 22, y: 210, width: 170, height: 30)
        v.addSubview(permissionButton)
        let tryButton = NSButton(title: "截一张试试", target: self, action: #selector(tryCapture))
        tryButton.bezelStyle = .rounded
        tryButton.frame = CGRect(x: 196, y: 210, width: 120, height: 30)
        v.addSubview(tryButton)
        let sep = NSBox(frame: CGRect(x: 28, y: 196, width: 364, height: 1))
        sep.boxType = .separator
        v.addSubview(sep)
        func label(_ s: String, y: CGFloat) {
            let l = NSTextField(labelWithString: s)
            l.font = .systemFont(ofSize: 13)
            l.frame = CGRect(x: 28, y: y + 4, width: 110, height: 20)
            v.addSubview(l)
        }
        label("区域截图", y: 150)
        regionButton.frame = CGRect(x: 140, y: 148, width: 250, height: 30)
        v.addSubview(regionButton)
        label("全屏截图", y: 108)
        fullButton.frame = CGRect(x: 140, y: 106, width: 250, height: 30)
        v.addSubview(fullButton)

        let note = NSTextField(wrappingLabelWithString:
            "点击按钮后按下新的组合键（需包含 ⌘ ⌥ ⌃ ⇧ 之一，或使用 F1–F16）。\n全屏截图会把鼠标所在的屏幕直接复制到剪贴板。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.frame = CGRect(x: 28, y: 46, width: 370, height: 44)
        v.addSubview(note)

        let reset = NSButton(title: "恢复默认", target: self, action: #selector(resetDefaults))
        reset.bezelStyle = .rounded
        reset.frame = CGRect(x: 22, y: 12, width: 100, height: 30)
        v.addSubview(reset)

        regionButton.onChange = { [weak self] s in self?.app?.updateShortcut(region: s) }
        fullButton.onChange = { [weak self] s in self?.app?.updateShortcut(full: s) }
        let pause: (Bool) -> Void = { [weak self] rec in self?.app?.pauseHotkeys(rec) }
        regionButton.onRecording = pause
        fullButton.onRecording = pause
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func resetDefaults() {
        regionButton.shortcut = .defaultRegion
        fullButton.shortcut = .defaultFull
        app?.updateShortcut(region: .defaultRegion)
        app?.updateShortcut(full: .defaultFull)
    }

    private func refreshStatus() {
        if CGPreflightScreenCaptureAccess() {
            statusLabel.stringValue = "✅ QuickShot 正在菜单栏运行，按 \(app?.regionShortcut.display ?? "⌥A") 截图"
            statusLabel.textColor = .labelColor
            permissionButton.isEnabled = false
            permissionButton.title = "已获得屏幕录制权限"
        } else {
            statusLabel.stringValue = "⚠️ 还没有屏幕录制权限，开启后需重新打开 QuickShot"
            statusLabel.textColor = .systemOrange
            permissionButton.isEnabled = true
            permissionButton.title = "授予屏幕录制权限…"
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshStatus() }

    @objc private func grant() { app?.openPrivacy() }

    @objc private func tryCapture() {
        window?.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.app?.startRegion() }
    }

    func present() {
        refreshStatus()
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        window?.makeFirstResponder(nil)
    }
}
