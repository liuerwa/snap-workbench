# SnapWorkbench 开发计划

目标：Mac 原生截图工具，GitHub 私有仓库，本地运行；本轮不制作 DMG。

| 批次 | 范围 | 分工 | 验收 |
| --- | --- | --- | --- |
| 0 | 私有仓库、Swift Package、应用构建脚本、接口约定 | 主任务 | 克隆成功、可重复构建 |
| 1A | 菜单栏、截图、选区、多屏、全局快捷键、设置 | 主任务 | 区域/窗口/全屏截图，权限引导 |
| 1B | 标注画布、撤销重做、图片导出 | 编辑器子任务 | 形状/文字/画笔/序号/马赛克/遮挡可用 |
| 1C | 贴图、OCR、截图历史 | 效率子任务 | 贴图缩放透明度、文本提取、历史回看 |
| 2A | 滚动长截图、手动拼接、取色 | 长图子任务 + 主任务 | 连续帧去重拼接，匹配失败可处理 |
| 2B | 录屏、系统音频、麦克风、裁剪 | 录制子任务 | 本地视频可播放，裁剪可导出 |
| 3 | 集成、核心测试、构建、启动、本地验证、文档 | 主任务 | 编译与测试通过，应用启动，提交推送 |

## 技术约定

Swift + AppKit + SwiftUI，macOS 14+，ScreenCaptureKit、Vision、AVFoundation；不引入云服务。

共享模块：`Core/ImageAction.swift` 定义图片操作及像素转换；`Capture/ScreenCaptureService.swift` 提供 `@MainActor ScreenCaptureService.capture(region: CGRect?) async throws -> NSImage`，region 为 AppKit 全局屏幕坐标（左下为原点），nil 表示鼠标所在屏幕。截图服务默认排除本应用窗口。

独立写入目录：Editor、Productivity、Scrolling、Recording。子任务不修改共享文件、Package.swift，不执行 git 提交。主任务集成统一接口并提交。

## 集成接口

- `AnnotationEditorWindowController(image: NSImage, onAction: @escaping (ImageAction, NSImage) -> Void)`
- `PinManager.shared.pin(_ image: NSImage)`
- `OCRService.recognize(image: NSImage) async throws -> String`
- `OCRResultWindowController(text: String)`
- `HistoryStore.shared.add(image: NSImage)` / `HistoryWindowController(onOpen: @escaping (NSImage) -> Void)`
- `ScrollingCaptureWindowController(region: CGRect, onComplete: @escaping (NSImage) -> Void)`
- `RecordingWindowController()`

## 验证约定

测试图像坐标/遮挡导出、撤销重做、长图匹配等核心逻辑。涉及系统录屏、麦克风权限的实机验证如受系统授权限制，如实记录状态。只将源码和文档上传；截图、音视频、签名凭证不上传。

## 执行记录

- 2026-12-10：创建私有仓库 `liuerwa/snap-workbench` 并克隆到当前目录。当前可用 Swift 与 Command Line Tools，采用 SwiftPM 构建 `.app`，不依赖完整 Xcode。
