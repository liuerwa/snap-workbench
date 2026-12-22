# SnapWorkbench

原生 macOS 截图、标注、贴图、OCR、截图翻译、长截图、录屏和录音工具。Swift + AppKit + SwiftUI；图片与音视频在本机处理，集成 Sparkle 更新框架；截图与录制不使用云服务。

运行最低 macOS 14；构建需要 Swift 6 工具链和 macOS 26 SDK（例如 Xcode 26.x）。提供通用 macOS DMG/ZIP 和应用内签名更新；目前为测试分发，尚未配置 Developer ID 与 Apple 公证。

## 下载与自动更新

**[下载 SnapWorkbench 0.3.2 通用 DMG](https://github.com/liuerwa/snap-workbench/releases/download/v0.3.2/SnapWorkbench-0.3.2-universal.dmg)** · [发布说明与 ZIP](https://github.com/liuerwa/snap-workbench/releases/tag/v0.3.2) · [使用指南](docs/USAGE.md)

公开下载无需登录。打开 DMG 后将应用拖入“应用程序”。已安装 0.2.2 或更高版本的用户可从菜单栏选择“检查更新…”。

唯一活跃仓库为 [liuerwa/snap-workbench](https://github.com/liuerwa/snap-workbench)，统一维护源码、GitHub Releases DMG/ZIP 和 Sparkle 更新源。安装包的固定入口为 [最新版本下载页](https://github.com/liuerwa/snap-workbench/releases/latest)，更新源为 `https://github.com/liuerwa/snap-workbench/releases/latest/download/appcast.xml`。

`0.2.0` 开始支持 Sparkle 自动检查、签名下载和原生安装重启；应用菜单、菜单栏及“通用设置 → 版本与更新”提供入口。此前的开发版需手动安装一次。单仓库迁移版本为 `v0.2.2 / build 4`，`v0.2.0` 的标签与资源保持不可变。旧仓库 `liuerwa/snap-workbench-releases` 已发布一次性签名兼容 feed 并归档：已安装的 `0.2.0` 从旧源获取主仓库的 `0.2.2` ZIP，升级后改用新源；旧仓库不再承担日常开发或分发。

新版本继续使用 `./scripts/release.sh X.Y.Z` 发布。`vX.Y.Z` 标签触发同仓库构建、测试、签名和发布，使用工作流自身的 `github.token`，仅需 `SPARKLE_PRIVATE_KEY` secret，移除部署密钥与中转。单仓库 `v0.2.2` 已发布，五项资源已通过匿名下载、校验值和更新签名验证；具体流程见 [发布说明](docs/RELEASING.md) 和 [流水线说明](docs/RELEASE_PIPELINE.md)。

当前测试包未通过 Apple 公证，首次运行可能受到系统拦截；更新签名验证与 Apple 公证是两件不同的事。

## 本地运行

```sh
./scripts/run.sh
```

应用常驻菜单栏。首次启动显示侧栏工作台；之后可点击菜单栏图标，从“打开工作台…”重新打开。应用获得焦点时，“工具”菜单也提供各项功能。

无需屏幕权限即可使用示例图体验编辑器和 OCR：

```sh
./scripts/run.sh --demo
```

仅构建本地 `.app`：

```sh
./scripts/build-app.sh
./scripts/build-app.sh --release
./scripts/build-app.sh --release --universal
```

产物为 `build/SnapWorkbench.app`，使用本地 ad-hoc 签名。重新构建后如旧进程仍在运行，请从应用菜单退出，再打开新构建。此目录不上传 GitHub。第一次截图或录屏，需要在“系统设置 → 隐私与安全性 → 屏幕与系统音频录制”允许 SnapWorkbench；需要麦克风时再单独授权。修改构建签名后，系统可能要求重新授权。

## 界面与外观

打开工作台 → 截图 → 偏好设置 → **试用示例**，无需屏幕权限即可在内置示例上练习框选、标注和输出。标准截图按 `⌃⇧1`，拖动框选或单击选窗口；松开后工具栏留在选区旁，不再自动打开新窗口。按回车复制、`⌘S` 保存、`P` 贴图、`O` 识别、`L` 翻译、`E` 进入独立编辑器、`Esc` 取消。独立编辑器接收的是合成图。

**滚动长截图**：按 `⌃⇧4` 框选（或普通框选后按 `S`），在蓝框内向下滚动，按回车复制。浮条可切换自动滚动、编辑或保存。需要手动调整接缝时再开启“长截图使用高级面板”。

截图页分为“偏好设置”“带壳截图”“保存 & 动作”。可设置快捷键、预设尺寸、延时、辅助线、圆角、阴影、窗口外框、图片格式与双击动作。长截图行提供滚动采集和手动拼接入口。通用设置可切换系统、浅色、深色外观。

## 功能

所有功能免费开放，不需要账号、购买或订阅。详见[操作说明](docs/USAGE.md)。

- 区域、窗口、Shift 点选同屏多窗口、鼠标所在屏幕截图；冻结画面选区、尺寸提示、多显示器选择、Retina 像素换算、语音倒计时、上次选区。支持区域或全屏添加窗口、笔记本、桌面显示器外框。
- 矩形、椭圆、虚实线、单双向箭头、画笔、文字、序号、马赛克、实色遮挡、高亮、聚光灯和放大镜；可调整工具顺序与单键快捷键。选择移动、样式修改、撤销重做、缩放和适配。缩小预览保留完整坐标，导出保留原始像素。
- 保存 PNG/JPEG/TIFF，可选原图或 1× 分辨率、sRGB、复制时存盘，双击 Option 用指定应用打开。
- 多张置顶贴图、独立贴图库、重新标注、隐藏与恢复；拖动、滚轮缩放、透明度、锁定及可恢复的鼠标穿透。
- 本地中英文 OCR，二维码优先、连续追加、去除换行；结果可编辑、复制、保存 UTF-8 文本。macOS 14.4 起可调用系统翻译面板。
- 独立录音（麦克风或系统内部声音），支持暂停与继续，保存 AAC 编码的 M4A 文件。
- 向下滚动长截图：手动或自动向下滚动、自动采样匹配；重复帧去重，歧义匹配暂停。独立图片手动拼接入口无需屏幕权限，可调整重叠、固定头尾和撤销末帧。
- 屏幕取色，支持原生、通用 RGB、sRGB、Adobe RGB 和 Display P3；复制 HEX、RGB 或自定义格式。
- 可选本地截图历史，默认关闭，最多保留 100 张；支持回看、打开编辑器、删除和清空。
- 屏幕、窗口、单屏区域录制，帧率/质量/光标设置，可选系统音频与麦克风。保存 H.264 MOV/MP4，支持悬浮控制、鼠标点击效果（macOS 15+）和双音源混音，关闭窗口及正常退出前等待停止保存。
- 本地视频预览、起止时间/滑块裁剪、MOV/MP4 及可调缩放、帧率的 GIF 导出和取消。文件成功验证后才提交到目标路径。
- 自定义全局快捷键、登录时启动、权限设置入口。

| 默认快捷键 | 操作 |
| --- | --- |
| Control + Shift + 1 | 区域截图 |
| Control + Shift + 2 | 窗口截图 |
| Control + Shift + 3 | 全屏截图 |
| Control + Shift + 4 | 滚动长截图 |
| Control + Shift + 5 | 录屏与裁剪 |
| Control + Shift + 6 | 屏幕取色 |
| Control + Shift + 7 | 上次选区 |
| Control + Shift + 8 | 快速截图，松开即复制 |
| Control + Shift + 9 | 预设区域尺寸截图 |
| Control + Shift + 0 | 独立截取光标下的窗口 |
| Control + Shift + F | 带壳截图 |
| Control + Shift + O | 框选 OCR |
| Control + Shift + T | 截图翻译（macOS 14.4 起） |
| Control + Shift + P | 贴出剪贴板图片 |
| Control + Shift + A | 打开独立录音窗口 |
| Control + Shift + L | 贴图库 |
| Control + Shift + H | 隐藏／显示全部贴图 |

## 验证

```sh
./scripts/swift.sh test
```

测试使用 Swift Testing。包装脚本兼容当前本机 Command Line Tools 遗留的旧 SwiftPM 私有接口，并补齐 CLT 测试框架路径；仅写入本项目忽略的 `.build-cache/`，不修改系统 SDK。完整 Xcode 环境也可直接 `swift test --disable-xctest`。

自动测试覆盖截图坐标、标注状态与导出像素、马赛克与遮挡、历史存储、贴图生命周期、本地中英文 OCR、长图匹配及资源限制、录制时间轴与关闭、合成视频实际编码/裁剪/解码及双音轨混音。测试不申请屏幕或麦克风权限。

当前构建和实机交互结果见 [验证记录](docs/VERIFICATION.md)。真实屏幕采集、麦克风、音画同步及不同多屏排列，需要在系统授权后验证；没有把离线测试当作这些项目的通过证据。

## 使用边界

区域截图与区域录制一次选一个显示器；全屏截图捕获鼠标所在屏幕。长截图自动匹配仅支持向下滚动，自动滚动需要辅助功能权限，也可手动滚动；复杂动态页面可用手动接入。长图单帧最多 1200 万像素、高级面板存储原始帧合计 96 MiB、最多 200 帧，输出最高 60000 像素且总计不超过 2400 万像素。

标注支持移动和样式修改，暂无旋转和缩放手柄。录屏暂不支持暂停续录。GIF 上限为 600 帧、最长边 1920 像素。视频裁剪重新编码，精度受原视频帧率影响。贴图窗口与未保存编辑会话不跨重启恢复；启用贴图库可重新贴出历史图片。

## 项目结构

```text
Sources/SnapWorkbench/
  Capture/        屏幕捕获、冻结选区、窗口选择与坐标
  Editor/         标注模型、画布、预览与原始像素导出
  Productivity/   贴图、Vision OCR、本地历史
  Scrolling/      像素匹配、拼接引擎、长图面板
  Recording/      屏幕/音频采集、编码、裁剪、退出清理
  Settings/       Carbon 全局快捷键、自定义录入与偏好设置
  Core/           图片操作、保存、取色与错误类型
Tests/            Swift Testing 自动化测试
scripts/          构建、运行、工具链兼容与图标源代码
Resources/        应用信息、entitlements 与原生绘制图标
```

[开发计划](docs/PLAN.md) · [操作说明](docs/USAGE.md) · [验证清单与结果](docs/VERIFICATION.md)
