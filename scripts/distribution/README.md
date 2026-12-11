# SnapWorkbench 下载

原生 macOS 截图、标注、贴图、OCR、长截图和录屏工具。支持 **macOS 14 及以上版本**，通用安装包同时包含 **Apple Silicon 和 Intel** 架构。

**[下载最新版本](https://github.com/liuerwa/snap-workbench-releases/releases/latest)**

这个地址可以直接分享。下载无需源码仓库权限；此公开仓库只提供安装包和更新信息，应用源码保留私有。

## 安装

1. 在 Releases 中下载 `.dmg`，打开后把 **SnapWorkbench.app 拖入 Applications**。
2. 从 Applications 启动应用。需要截图或录屏时，按系统提示授予屏幕录制权限；开启麦克风录音时再授予麦克风权限。
3. 应用常驻菜单栏，点击取景框图标打开工作台。不要直接在只读 DMG 中运行并尝试更新。

也可以下载 `.zip`，解压后把应用移入 Applications。

当前版本为 **ad-hoc 签名的测试包，没有 Developer ID 签名或 Apple 公证**。macOS 可能阻止首次运行。如果确认信任下载来源，可按系统提供的“系统设置 → 隐私与安全性 → 仍要打开”流程处理。若系统提示恶意软件、文件损坏，或没有提供允许选项，请先停止并核对下载，不要关闭系统保护。参考 [Apple 官方说明](https://support.apple.com/en-us/102445)。

## 应用内更新

从 `0.2.0` 起内置 Sparkle 更新器。应用菜单、菜单栏或“通用设置 → 版本与更新”都可以检查新版本，默认每天自动检查。

更新下载完成后会校验签名，再安装并重启应用；录屏或导出视频期间会等待操作完成。旧开发版没有更新器，需要先手动安装一次 `0.2.0` 或更高版本。

## Release 文件

| 文件 | 用途 |
| --- | --- |
| `SnapWorkbench-X.Y.Z-universal.dmg` | 推荐的拖拽安装包 |
| `SnapWorkbench-X.Y.Z-universal.zip` | ZIP 安装包，同时供应用内更新使用 |
| `appcast.xml` | 签名的 Sparkle 更新信息 |
| `release.json` | 版本号和 build 信息 |
| `SHA256SUMS` | 下载文件完整性校验 |

GitHub 自动提供的 “Source code” 压缩包只包含此公开仓库的分发说明和工作流，不能代替 DMG 或 ZIP 安装包。更新签名用于校验更新内容，不等同于 Apple 公证。

固定更新源：`https://github.com/liuerwa/snap-workbench-releases/releases/latest/download/appcast.xml`。
