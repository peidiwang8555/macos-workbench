# 截屏与翻译参考记录

日期：2026-10-27。

## 本地参考包

- Snipaste 2.11.3：本项目旁的 `snipaste-2.11.3-analysis/`。程序中的设置名称与界面文案包含复制到剪贴板、贴图、全局快捷键、双击行为、缩放、透明度等独立选项。本次参考这些操作分工。
- Bob 0.10.3（33）：用户提供的 `/Users/windigo/Downloads/Bob.app`。脚本字典 `Contents/Resources/Bob.sdef` 暴露文本翻译命令；程序包含 `AxSelectionHandler`、`getSelectedTextByAXAPI`、`AXSelectedText`、`SnipWindowController` 与 `OCRServiceManager` 等接口名称，可确认选中文字与截图 OCR 是不同的输入路径。

两个包都是编译产物。工作台使用独立原生实现，以上内容仅作为功能和操作参考。

## 工作台实现

| 环节 | 使用的本机接口 |
| --- | --- |
| 区域 / 窗口截屏 | macOS `/usr/sbin/screencapture -i -x -t png` |
| 图片与剪贴板 | AppKit NSImage / NSPasteboard / NSSavePanel |
| 屏幕贴图 | AppKit NSPanel，支持拖动、缩放、透明度和自定义双击行为 |
| 文字识别 | Vision VNRecognizeTextRequest，准确识别、自动语言检测 |
| 划词 | Accessibility 应用 / 系统焦点、AXSelectedText、网页选区标记和字符选区；在当前应用的焦点窗口内有界查找，仅由用户操作触发 |
| 翻译 | Apple Translation，自动识别原文，默认目标简体中文 |
| 全局快捷键 | Carbon RegisterEventHotKey，仅注册用户配置的组合键 |

接口声明以本机 macOS SDK 的公开头文件及 Swift module interface 核对。系统翻译需要 macOS 15 及以上；链接使用弱依赖，旧系统仍可使用其余工具。当前机器支持英语到简体中文，但首次检查时语言包尚未下载，需要通过系统翻译界面完成。

OCR 在本机运行；系统翻译由 macOS 管理语言包。截图仅保留最近一张到本应用缓存；用户可另行存储 PNG。划词直接读取所选文字，不会为了取词而改动剪贴板。
