import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var session: CaptureController?
    private var capturing = false
    private var settings: SettingsWindowController?

    private(set) var regionShortcut = Shortcut.load("shortcut.region", default: .defaultRegion)
    private(set) var fullShortcut = Shortcut.load("shortcut.full", default: .defaultFull)

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "QuickShot") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "截"
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        registerHotkeys(reportFailure: true)
        Log.write("QuickShot 启动，快捷键 \(regionShortcut.display) / \(fullShortcut.display)")
        // 睡眠唤醒、解锁屏幕后重新注册快捷键，防止失效或被别的程序占去
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshHotkeys(reason: "唤醒") }
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshHotkeys(reason: "解锁") }
        }

        let granted = CGPreflightScreenCaptureAccess()
        if !granted { CGRequestScreenCaptureAccess() }
        // 没有 Dock 图标，菜单栏图标也可能被刘海挡住：首次运行或缺权限时弹出窗口，让用户知道它开着
        if !granted || !UserDefaults.standard.bool(forKey: "welcomeShown") {
            UserDefaults.standard.set(true, forKey: "welcomeShown")
            openSettings()
        }
    }

    /// 已在运行时再次双击 App：显示窗口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        refreshHotkeys(reason: "重新打开 App")
        openSettings()
        return false
    }

    // MARK: 菜单

    /// 主菜单只为了让 ⌘C / ⌘V / ⌘Z 在截图编辑和文字输入时生效。
    private func setupMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出 QuickShot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "保存", action: NSSelectorFromString("saveDocument:"), keyEquivalent: "s")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(shortcutItem("区域截图", regionShortcut, #selector(startRegion)))
        menu.addItem(shortcutItem("全屏截图并复制", fullShortcut, #selector(startFull)))
        if !PinManager.shared.panels.isEmpty {
            menu.addItem(withTitle: "关闭所有贴图（\(PinManager.shared.panels.count)）",
                         action: #selector(closePins), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "快捷键设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        let login = NSMenuItem(title: "开机自动启动", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(withTitle: "⚠️ 授予屏幕录制权限…", action: #selector(openPrivacy), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 QuickShot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func shortcutItem(_ title: String, _ s: Shortcut, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        let key = s.keyName
        if key.count == 1 {
            item.keyEquivalent = key.lowercased()
            item.keyEquivalentModifierMask = s.cocoaModifiers
        } else {
            item.title = "\(title)    \(s.display)"
        }
        return item
    }

    // MARK: 快捷键

    private func registerHotkeys(reportFailure: Bool) {
        let hk = HotKeyCenter.shared
        var failed: [String] = []
        if !hk.register(id: 1, shortcut: regionShortcut, handler: { [weak self] in self?.startRegion() }) {
            failed.append("区域截图 \(regionShortcut.display)")
        }
        if !hk.register(id: 2, shortcut: fullShortcut, handler: { [weak self] in self?.startFull() }) {
            failed.append("全屏截图 \(fullShortcut.display)")
        }
        if reportFailure && !failed.isEmpty {
            let a = NSAlert()
            a.messageText = "快捷键注册失败"
            a.informativeText = "以下快捷键可能被其他应用占用：\n\(failed.joined(separator: "\n"))\n\n可以在菜单栏图标 → 快捷键设置 中修改。"
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    func refreshHotkeys(reason: String) {
        HotKeyCenter.shared.unregisterAll()
        registerHotkeys(reportFailure: false)
        let st = HotKeyCenter.shared.lastStatus
        Log.write("重新注册快捷键（\(reason)）：区域=\(st[1] ?? -1) 全屏=\(st[2] ?? -1)（0 为成功）")
    }

    func pauseHotkeys(_ paused: Bool) {
        if paused { HotKeyCenter.shared.unregisterAll() } else { registerHotkeys(reportFailure: false) }
    }

    func updateShortcut(region: Shortcut? = nil, full: Shortcut? = nil) {
        if let region { regionShortcut = region; region.save("shortcut.region") }
        if let full { fullShortcut = full; full.save("shortcut.full") }
        registerHotkeys(reportFailure: true)
    }

    // MARK: 动作

    @objc func startRegion() {
        guard session == nil, !capturing else {
            Log.write("忽略截图请求：session=\(session != nil) capturing=\(capturing)")
            return
        }
        capturing = true
        let prev = NSWorkspace.shared.frontmostApplication
        ClipboardWriter.shared.beginSession()
        Task { @MainActor in
            defer { capturing = false }
            do {
                let rects = Capturer.windowRects()
                let shots = try await Capturer.capture(screens: NSScreen.screens)
                Log.write("开始区域截图：屏幕数=\(shots.count) 之前的前台程序=\(prev?.localizedName ?? "无")")
                let s = CaptureController(shots: shots, windowRects: rects, previousApp: prev)
                s.onEnd = { [weak self] in self?.session = nil }
                session = s
                s.show()
            } catch {
                Log.write("截图失败：\(error)")
                showPermissionAlert(error)
            }
        }
    }

    @objc func startFull() {
        guard session == nil, !capturing else { return }
        capturing = true
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        Task { @MainActor in
            defer { capturing = false }
            guard let screen else { return }
            do {
                let shots = try await Capturer.capture(screens: [screen])
                guard let (sc, img) = shots.first else { return }
                if Output.copy(img, pointSize: sc.frame.size) {
                    Toast.show("全屏截图已复制到剪贴板", on: sc)
                }
            } catch {
                showPermissionAlert(error)
            }
        }
    }

    @objc private func closePins() { PinManager.shared.closeAll() }

    @objc func openSettings() {
        if settings == nil { settings = SettingsWindowController(app: self) }
        settings?.present()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let a = NSAlert(error: error)
            a.informativeText = "设置开机启动失败：\(error.localizedDescription)\n建议先把 QuickShot.app 放到“应用程序”文件夹再试。"
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    @objc func openPrivacy() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showPermissionAlert(_ error: Error) {
        let a = NSAlert()
        a.messageText = "无法截图"
        a.informativeText = "QuickShot 需要“屏幕录制”权限。\n请到 系统设置 → 隐私与安全性 → 屏幕与系统录音 中打开 QuickShot，然后退出并重新打开本应用。\n\n（\(error.localizedDescription)）"
        a.addButton(withTitle: "打开系统设置")
        a.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { openPrivacy() }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
