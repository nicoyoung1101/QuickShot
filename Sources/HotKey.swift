import AppKit
import Carbon.HIToolbox

/// 一个全局快捷键（Carbon 键码 + Carbon 修饰键），可持久化。
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var display: String

    static let defaultRegion = Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey), display: "⌥A")
    static let defaultFull = Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey | shiftKey), display: "⌥⇧A")

    /// 去掉修饰符号后的按键名，例如 "A"、"F1"。
    var keyName: String {
        String(display.drop(while: { "⌃⌥⇧⌘".contains($0) }))
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        return f
    }

    private static let specialKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
    ]
    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
        kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16,
    ]

    /// 从录制时按下的键盘事件构造快捷键；没有修饰键（且不是 F 键）时返回 nil。
    static func from(event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        var disp = ""
        if flags.contains(.control) { carbon |= UInt32(controlKey); disp += "⌃" }
        if flags.contains(.option) { carbon |= UInt32(optionKey); disp += "⌥" }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey); disp += "⇧" }
        if flags.contains(.command) { carbon |= UInt32(cmdKey); disp += "⌘" }
        let code = Int(event.keyCode)
        if carbon == 0 && !functionKeys.contains(code) { return nil }
        if let name = specialKeys[code] {
            disp += name
        } else if let ch = event.charactersIgnoringModifiers, !ch.isEmpty,
                  ch.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            disp += ch.uppercased()
        } else {
            disp += "Key\(code)"
        }
        return Shortcut(keyCode: UInt32(code), modifiers: carbon, display: disp)
    }

    static func load(_ key: String, default def: Shortcut) -> Shortcut {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(Shortcut.self, from: data) else { return def }
        return s
    }

    func save(_ key: String) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// 基于 Carbon RegisterEventHotKey 的全局快捷键，不需要辅助功能权限。
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlerInstalled = false

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            let err = GetEventParameter(event,
                                        EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID),
                                        nil,
                                        MemoryLayout<EventHotKeyID>.size,
                                        nil,
                                        &hkID)
            if err == noErr {
                let id = hkID.id
                DispatchQueue.main.async { HotKeyCenter.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    private func fire(_ id: UInt32) {
        Log.write("收到快捷键 id=\(id)")
        handlers[id]?()
    }

    /// 最近一次注册的结果（id -> OSStatus），用于诊断。
    private(set) var lastStatus: [UInt32: OSStatus] = [:]

    @discardableResult
    func register(id: UInt32, shortcut: Shortcut, handler: @escaping () -> Void) -> Bool {
        installHandler()
        unregister(id: id)
        handlers[id] = handler
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x5153_4854), id: id) // 'QSHT'
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, hkID,
                                         GetApplicationEventTarget(), 0, &ref)
        lastStatus[id] = status
        if status == noErr, let ref {
            refs[id] = ref
            return true
        }
        Log.write("注册快捷键失败：\(shortcut.display) 错误码=\(status)")
        return false
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }

    func unregisterAll() {
        for id in Array(refs.keys) { unregister(id: id) }
    }
}
