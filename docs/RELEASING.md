# 版本更新与安装包发布

源码保留在私有仓库 `liuerwa/snap-workbench`。公开仓库 `liuerwa/snap-workbench-releases` 只存分发说明、发布工作流及 Release 资源；普通下载者无需源码仓库权限。

- 对外分享固定地址：<https://github.com/liuerwa/snap-workbench-releases/releases/latest>
- 更新源：<https://github.com/liuerwa/snap-workbench-releases/releases/latest/download/appcast.xml>
- `v0.2.0` 开始内置 Sparkle 2.10.1。之前的开发版没有更新器，需要手动安装一次新版本。

## 使用者如何安装与更新

下载 DMG，打开后把 SnapWorkbench 拖入 Applications。也可下载 ZIP，解压后把应用移入 Applications。不要直接在只读 DMG 内运行并更新。

菜单栏或应用菜单的“检查更新…”可手动检查；“通用设置 → 版本与更新”可以开关自动检查并打开发布页。后台检查默认开启，周期为一天。更新 ZIP 与 appcast 均使用 Ed25519 签名；客户端内嵌公钥，验证通过后才由 Sparkle 安装。升级需要重启应用；正在录屏或导出视频时会推迟安装，等待操作完成。

当前包是 ad-hoc 本地签名，**没有 Developer ID 签名或 Apple 公证**。macOS 可能阻止首次运行；只应在信任来源并核对下载后，由用户按系统提供的“隐私与安全性 → 仍要打开”流程处理。不提供关闭系统保护的命令。要面向普通用户无此提示地分发，需要后续配置 Apple Developer ID 证书和公证流程；设置一个代码签名身份不等于已经完成公证。

## 发布新版本

代码提交到私有 `main` 后，工作区干净时执行：

```sh
./scripts/release.sh 0.2.1
```

脚本要求新版本大于当前版本，自动递增 build，更新 `Resources/Release.json` 与 Info.plist，运行 Swift 测试和真实签名测试，创建版本提交及 `vX.Y.Z` 标签，然后原子推送 main 与标签。此命令会发布新版本，请只对准备交付的版本执行。若测试失败，不创建版本提交或标签，已修改的版本文件留在工作区供修复。

版本值与 build 的唯一配置为 `Resources/Release.json`；构建时由 `configure-bundle.py` 写入应用。`Info.plist` 模板同步记录版本以方便检查。所有发布版本使用同一 bundle ID 和更新公钥；不要覆盖历史标签、复用 build 或重新上传已发布资源。

标签触发私有仓库的 `Release macOS binaries` 工作流：

1. 校验版本标签及配置，运行测试，分别编译 arm64 与 x86_64，再合并为通用二进制。
2. 嵌入 Sparkle.framework，生成本地签名的 `.app`，打包 DMG 与 ZIP，校验签名、架构、挂载内容、框架符号链接和权限。
3. 为 ZIP 和更新源签名，写入 `release.json` 与 `SHA256SUMS`。
4. 使用只对公开下载仓库有写权限的部署密钥中转五个明确允许的文件。不会公开源码或私有 Git 历史，不把账号级令牌放入 CI。
5. 公开仓库工作流上传 Release 资源、发布并标为 latest，随后删除临时中转分支。源码仓库校验公开结果后发布同版本的私有 Release，便于在原仓库的 Releases 栏查看。

普通代码 push 和 PR 只跑 CI；只有版本标签会发布安装包。手动重跑发布工作流也必须对应现存的版本标签。失败保留日志和私有草稿；不要通过覆盖已发布包来重试，应修复后发布更高版本。

## 密钥与权限

- 更新器只内嵌 `Resources/SparklePublicKey.txt`；私钥不会进入源码、应用或下载包。
- CI 私密配置：`SPARKLE_PRIVATE_KEY`、`RELEASE_DEPLOY_KEY`，仅在私有源码仓库配置。
- 本机备份目录：`~/Library/Application Support/SnapWorkbenchReleaseKeys/`，目录权限 700，私钥文件权限 600。请另外安全备份 `sparkle.key`，丢失或随意更换会影响已有安装的升级链。
- `publisher_ed25519` 是只对下载仓库有效的部署密钥。可以单独撤销，不影响账号其他仓库。
- Sparkle 工具下载固定版本并校验 SHA-256。SwiftPM 依赖固定版本且提交 Package.resolved。

## 本机验证命令

```sh
python3 scripts/test-publication.py
./scripts/swift.sh test
./scripts/prepare-sparkle-tools.sh
python3 scripts/test-release.py --sign-tool "$PWD/.build-cache/SparkleTools/bin/sign_update"
./scripts/build-app.sh --release --universal
build/SnapWorkbench.app/Contents/MacOS/SnapWorkbench --verify-update-setup
./scripts/package-release.sh --app "$PWD/build/SnapWorkbench.app" --output "$PWD/dist"
```

打包脚本拒绝覆盖同名文件。签名与发布细节见仓库内的脚本；生产下载以成功的发布工作流产物为准。本地自动化验证不替代真实升级安装、Intel 机器运行或 Apple Gatekeeper、公证核验。
