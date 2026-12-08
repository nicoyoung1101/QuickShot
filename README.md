<p align="center"><img src="icon.png" width="128" alt="QuickShot 图标"></p>

# QuickShot

一个轻量的 macOS 菜单栏截图工具：按快捷键框选，按 ⌘C 或回车就复制到剪贴板，直接粘贴到微信、Slack、浏览器、Office 等任何地方。

## 功能

- **区域截图** ⌥A：拖动框选，或把鼠标停在窗口上单击自动选中整个窗口
- **全屏截图** ⌥⇧A：直接把鼠标所在屏幕复制到剪贴板
- **标注**：矩形、椭圆、箭头、画笔、文字、马赛克，6 种颜色，可撤销
- **贴图**：把截图钉在桌面上，方便对照
- **保存**为 PNG（⌘S）
- 快捷键可以在菜单栏图标 →「快捷键设置」里修改
- 可设为开机自动启动

## 下载安装

1. 到 [Releases](../../releases/latest) 下载 `QuickShot.zip`，双击解压。
2. 把 `QuickShot.app` 拖进「应用程序」文件夹。
3. 第一次打开：因为没有 Apple 开发者签名，macOS 会提示“无法验证开发者”。
   - 打开 **系统设置 → 隐私与安全性**，往下拉，在 QuickShot 那一行点 **仍要打开**；
   - 或者在终端运行：
     ```bash
     xattr -dr com.apple.quarantine /Applications/QuickShot.app
     ```
4. 按提示在 **系统设置 → 隐私与安全性 → 屏幕与系统录音** 里打开 QuickShot，然后**退出并重新打开** QuickShot。

QuickShot 没有 Dock 图标，运行后在屏幕顶部菜单栏显示一个取景框图标。

## 使用

| 操作 | 按键 |
| --- | --- |
| 开始区域截图 | ⌥A |
| 全屏截图并复制 | ⌥⇧A |
| 复制并结束 | ⌘C / 回车 / 工具栏 ✓ |
| 保存为文件 | ⌘S |
| 撤销标注 | ⌘Z |
| 取消 | Esc；右键（有选区时先清除选区） |

要求 macOS 14 或更新版本，Apple 芯片和 Intel 都可以。

## 常见问题

- **框选后自动消失、提示已复制但粘贴不出来**：一般是划词翻译类软件（例如有道翻译的“划词”）在你松开鼠标后自动模拟了 ⌘C。QuickShot 只接受真实键盘按下的 ⌘C，会忽略这类模拟按键。如果你用改键软件来按 ⌘C，也会被忽略，请改用回车或 ✓。
- **按 ⌥A 打出 å**：说明系统没有把快捷键交给任何程序。重启一次 Mac 通常就能恢复；也可以换一个快捷键。
- **诊断日志**：`~/Library/Logs/QuickShot.log`

## 从源码编译

需要安装 Xcode 命令行工具（`xcode-select --install`）。

```bash
./build.sh        # 生成 build/QuickShot.app
./build.sh zip    # 另外打包 build/QuickShot.zip
```

图标由 `tools/make_icon.swift` 生成：

```bash
swift tools/make_icon.swift build/QuickShot.iconset
iconutil -c icns build/QuickShot.iconset -o AppIcon.icns
```
