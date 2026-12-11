# SnapWorkbench 开发计划

## 当前发布架构（2026-12-11）

唯一活跃仓库为公开的 `liuerwa/snap-workbench`，统一维护源码、GitHub Releases DMG/ZIP 与 Sparkle feed。以下架构已完成，迁移版本 `v0.2.2 / build 4` 已公开发布；历史 `v0.2.0` 的标签与资源保持不可变。

- 固定下载入口：`https://github.com/liuerwa/snap-workbench/releases/latest`。
- 更新源：`https://github.com/liuerwa/snap-workbench/releases/latest/download/appcast.xml`；迁移版本内嵌此地址，保留 bundle ID 与原 Sparkle 公钥。
- 发布入口保留 `./scripts/release.sh X.Y.Z`；单个源码工作流由 `vX.Y.Z` 标签触发，测试、构建 universal、签名并直接发布到同仓库，使用自身 `github.token`，唯一发布 secret 为 `SPARKLE_PRIVATE_KEY`。
- 移除跨仓库 relay、`RELEASE_DEPLOY_KEY` 与旧部署公钥。旧 `liuerwa/snap-workbench-releases` 仅新增一次性的签名 `v0.2.2` 兼容 feed，指向主仓库同版本 ZIP；已安装的 `0.2.0` 升级一次后改用新源。兼容 feed、签名与包配置校验通过后已归档旧仓库，保留入口，不再开发或常规分发。
- 已完成公开下载、签名、包内容与新源检查；实际 `0.2.0` → `0.2.2` 的原生 Sparkle 安装重启待人工验收。仍采用 ad-hoc 签名，尚未配置 Developer ID 与 Apple 公证。

维护流程见 [RELEASING.md](RELEASING.md) 和 [RELEASE_PIPELINE.md](RELEASE_PIPELINE.md)，实测状态见 [VERIFICATION.md](VERIFICATION.md)。

## 历史：初始阶段（2026-12-10）

以下计划、分工及结果保留为历史记录，不代表当前仓库可见性或分发方式。初始目标为 Mac 原生截图工具、私有仓库、本地运行，当时不制作 DMG；该分发限制已于 2026-12-11 解除。

| 批次 | 范围 | 分工 | 验收 |
| --- | --- | --- | --- |
| 0 | 私有仓库、Swift Package、应用构建脚本、接口约定 | 主任务 | 克隆成功、可重复构建 |
| 1A | 菜单栏、截图、选区、多屏、全局快捷键、设置 | 主任务 | 区域/窗口/全屏截图，权限引导 |
| 1B | 标注画布、撤销重做、图片导出 | 编辑器子任务 | 形状/文字/画笔/序号/马赛克/遮挡可用 |
| 1C | 贴图、OCR、截图历史 | 效率子任务 | 贴图缩放透明度、文本提取、历史回看 |
| 2A | 滚动长截图、手动拼接、取色 | 长图子任务 + 主任务 | 连续帧去重拼接，匹配失败可处理 |
| 2B | 录屏、系统音频、麦克风、裁剪 | 录制子任务 | 本地视频可播放，裁剪可导出 |
| 3 | 集成、核心测试、构建、启动、本地验证、文档 | 主任务 | 编译与测试通过，应用启动，提交推送 |

## 历史：技术约定

Swift + AppKit + SwiftUI，macOS 14+，ScreenCaptureKit、Vision、AVFoundation；不引入云服务。

共享模块：`Core/ImageAction.swift` 定义图片操作及像素转换；`Capture/ScreenCaptureService.swift` 提供 `@MainActor ScreenCaptureService.capture(region: CGRect?) async throws -> NSImage`，region 为 AppKit 全局屏幕坐标（左下为原点），nil 表示鼠标所在屏幕。截图服务默认排除本应用窗口。

独立写入目录：Editor、Productivity、Scrolling、Recording。子任务不修改共享文件、Package.swift，不执行 git 提交。主任务集成统一接口并提交。

## 历史：集成接口

- `AnnotationEditorWindowController(image: NSImage, onAction: @escaping (ImageAction, NSImage) -> Void)`
- `PinManager.shared.pin(_ image: NSImage)`
- `OCRService.recognize(image: NSImage) async throws -> String`
- `OCRResultWindowController(text: String)`
- `HistoryStore.shared.add(image: NSImage)` / `HistoryWindowController(onOpen: @escaping (NSImage) -> Void)`
- `ScrollingCaptureWindowController(region: CGRect, onComplete: @escaping (NSImage) -> Void)`
- `RecordingWindowController()`

## 历史：验证约定

测试图像坐标/遮挡导出、撤销重做、长图匹配等核心逻辑。涉及系统录屏、麦克风权限的实机验证如受系统授权限制，如实记录状态。只将源码和文档上传；截图、音视频、签名凭证不上传。

## 历史：执行记录

- 2026-12-10：创建私有仓库 `liuerwa/snap-workbench` 并克隆到当前目录。当前可用 Swift 与 Command Line Tools，采用 SwiftPM 构建 `.app`，不依赖完整 Xcode。

## 历史：批次结果（2026-12-10）

| 批次 | 实现状态 | 验证状态 |
| --- | --- | --- |
| 0 | 已完成私有仓库、克隆、计划表及构建脚本 | Debug/Release 构建通过，SwiftPM 工具链兼容脚本通过 |
| 1A | 截图/选区/窗口/菜单栏/设置/快捷键已实现 | 坐标与默认快捷键测试通过；真实采集待系统授权 |
| 1B | 全部标注工具、状态管理及导出已实现 | 原始像素导出与交互测试通过；箭头/撤销 UI 通过 |
| 1C | 贴图/OCR/历史已实现 | 中英文OCR、存储与生命周期测试通过；贴图及OCR界面通过 |
| 2A | 滚动匹配/独立手动拼接/取色已实现 | 重复帧、固定头尾、歧义拒绝及资源限制测试通过；屏幕滚动待授权 |
| 2B | 屏幕/窗口/区域录制、双音源及裁剪已实现 | 合成视频编码/裁剪/解码/混音通过；真实音画待授权 |
| 3 | 集成、测试、文档及本地运行完成 | 详细结果见 VERIFICATION.md；不制作DMG |

## 历史：界面改版（2026-12-10）

| 子任务 | 范围 | 结果 |
| --- | --- | --- |
| 统一工作台 | 主窗口、截图分段设置、快捷键表、九项侧栏导航、外观设置 | 已实现，所有按钮连接实际功能 |
| 标注窗口 | 工具侧栏、样式分组、导出操作、画布缩放栏 | 已实现 |
| 录屏窗口 | 分段导航、采集参数、预览与裁剪分组 | 已实现 |
| 结果窗口 | OCR、历史、颜色结果的标题、卡片和操作区 | 已实现 |
| 集成 | 复用主窗口，保持快捷键录入生命周期；文档和回归测试 | 本地验证结果见 VERIFICATION.md |

视觉参考为用户提供的 iShot 设置截图；使用自己的青绿色强调色和系统深浅外观，不复制商业应用素材。未提供的购买、翻译或独立录音功能不展示入口。

## 历史：首次版本更新与分发方案（2026-12-11）

用户新增要求：支持应用内更新、GitHub Release 安装包和可对外分享的下载地址，原“不制作 DMG”限制已由本次请求解除。

- 已集成 Sparkle 2.10.1、自动及手动检查、签名验证、录屏/导出期间推迟安装。
- 已支持 arm64 + x86_64 通用构建、DMG/ZIP 打包和真实包内容校验。
- 当时建立独立公开下载仓库、受限部署密钥中转与标签发布流程，源码仓库保持私有。此双仓库方案现已被文首的单公开仓库架构取代。
- 详细使用与发布流程见 RELEASING.md，流水线技术说明见 RELEASE_PIPELINE.md，实际执行结果见 VERIFICATION.md。
