import AppKit

/// 识别别的程序（划词翻译等）模拟的 ⌘C。
/// 这类软件在你拖动鼠标后约 0.2 秒会替你按一次 ⌘C 来取选中的文字，
/// 而"拖动框选"在它看来和"选中文字"一样，于是截图会被误复制并关闭。
enum KeySource {
    /// 返回 nil 表示可以执行；否则返回拦截原因。
    /// 不看时间：卡顿时模拟按键会晚到，按时间判断会漏。
    static func rejectReason(event: NSEvent?) -> String? {
        guard let event, event.type == .keyDown else { return "不是键盘事件（可能由辅助功能触发菜单）" }
        let pid = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
        guard pid != 0 else { return nil } // 真实键盘的来源进程号为 0
        let name = NSRunningApplication(processIdentifier: pid_t(pid))?.localizedName ?? "未知程序"
        return "由 \(name)（pid \(pid)）模拟"
    }
}

/// 写剪贴板：写完核对、失败重试；2 秒内若被别的程序"恢复"成截图前的旧内容，就再写回来。
@MainActor
final class ClipboardWriter {
    static var shared = ClipboardWriter(pasteboard: .general)

    private struct Snapshot {
        let types: [NSPasteboard.PasteboardType]
        let string: String?
    }

    private let pb: NSPasteboard
    private var before: [Snapshot] = []
    private var previousPNG: Data?
    private var currentPNG: Data?
    private var generation = 0

    init(pasteboard: NSPasteboard) { pb = pasteboard }

    private func snapshot() -> Snapshot { Snapshot(types: pb.types ?? [], string: pb.string(forType: .string)) }

    /// 截图开始时记下剪贴板原来的内容。
    func beginSession() { before = [snapshot()] }

    func write(png: Data, tiff: Data?) -> Bool {
        before.append(snapshot())
        previousPNG = currentPNG
        currentPNG = png
        generation += 1
        let ok = put(png, tiff)
        watch(png: png, tiff: tiff, gen: generation, count: pb.changeCount, rewrites: 0, deadline: Date() + 2)
        return ok
    }

    private func put(_ png: Data, _ tiff: Data?) -> Bool {
        for attempt in 1...4 {
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            if let tiff { item.setData(tiff, forType: .tiff) }
            pb.clearContents()
            if pb.writeObjects([item]), pb.data(forType: .png) == png {
                Log.write("写入剪贴板成功（第\(attempt)次）PNG=\(png.count)字节")
                return true
            }
            Log.write("写入剪贴板失败（第\(attempt)次），重试")
            usleep(40_000)
        }
        return false
    }

    private func watch(png: Data, tiff: Data?, gen: Int, count: Int, rewrites: Int, deadline: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            guard gen == generation else { return } // 已经有新的截图
            var count = count, rewrites = rewrites
            if pb.changeCount != count {
                if isRestore(), rewrites < 3 {
                    rewrites += 1
                    Log.write("剪贴板被恢复成截图前的内容，重新写入（第\(rewrites)次）")
                    _ = put(png, tiff)
                    count = pb.changeCount
                } else {
                    Log.write("剪贴板有了新内容（不是恢复旧内容），不干预")
                    return
                }
            }
            guard Date() < deadline else {
                Log.write(pb.data(forType: .png) == png ? "2秒后剪贴板里仍是这张截图" : "⚠️ 2秒后剪贴板里不是这张截图")
                return
            }
            watch(png: png, tiff: tiff, gen: gen, count: count, rewrites: rewrites, deadline: deadline)
        }
    }

    /// 现在的内容是否等于截图前的旧内容（或被清空）。用户自己新复制的东西不算。
    private func isRestore() -> Bool {
        let now = snapshot()
        if now.types.isEmpty { return true }
        if let s = now.string { return before.contains { $0.string == s } }
        if let previousPNG, now.types.contains(.png) { return pb.data(forType: .png) == previousPNG }
        return false
    }
}
