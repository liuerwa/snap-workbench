# 版本更新与安装包发布

> **私有仓库下载**：请在浏览器登录有仓库访问权限的 GitHub 账号，再从 Releases 下载 DMG 或 ZIP，退出旧版后手动替换。仓库私有时 Sparkle 无法匿名访问更新源；下文的自动升级流程仅在更新源可公开访问时适用。

唯一活跃仓库为 `liuerwa/snap-workbench`，统一维护源码、GitHub Releases DMG/ZIP 和 Sparkle feed。`v0.2.2 / build 4` 用于单仓库迁移；实际构建、发布和升级验证记录见 [VERIFICATION.md](VERIFICATION.md)。

- 固定下载入口：<https://github.com/liuerwa/snap-workbench/releases/latest>
- 固定更新源：<https://github.com/liuerwa/snap-workbench/releases/latest/download/appcast.xml>
- `v0.2.0` 的标签、版本/build 和已发布资源保持不可变。

## 安装与更新

下载 DMG，将 SnapWorkbench 拖入 Applications；也可解压 ZIP 后移入 Applications。请从 Applications 启动，不要在只读 DMG 内更新。

从 `0.2.0` 起，菜单栏、应用菜单和“通用设置 → 版本与更新”提供更新入口。后台检查默认开启，周期为一天；ZIP 和 appcast 使用 Ed25519 签名，客户端用内嵌公钥验证。安装与重启由原生 Sparkle 流程完成；录屏或视频导出期间推迟安装，等待操作结束。没有更新器的旧开发版需手动安装。

当前包使用 **ad-hoc 签名，没有 Developer ID 签名或 Apple 公证**。macOS 可能拦截首次运行；信任来源并核对下载后，按系统提供的“隐私与安全性 → 仍要打开”流程处理。Sparkle 更新签名不等于 Apple 公证。

## 准备新版本

在仓库的干净 `main` 工作区执行下一个版本命令，例如：

```sh
./scripts/release.sh 0.3.1
```

后续仍用 `./scripts/release.sh X.Y.Z`。脚本要求新版本大于当前版本，递增 build，更新 `Resources/Release.json` 与 Info.plist，运行测试，创建版本提交及 `vX.Y.Z` 标签，然后原子推送 main 与标签。首次迁移版本为 `0.2.2 / build 4`；后续不要提前手工递增后再由脚本重复递增。该命令会提交并推送版本，仅在准备正式发布时运行。

`Resources/Release.json` 是版本/build 的配置来源，构建时由 `configure-bundle.py` 写入应用。迁移版本的仓库配置和内嵌更新源均须改为主仓库，bundle ID 和 Sparkle 公钥保持一致，以便已有安装验证升级包。版本与 build 持续递增；不移动历史标签、不复用 build、不替换已发布资源。

## 同仓库发布流程

只有 `vX.Y.Z` 版本标签触发发布；普通 push 和 PR 只运行 CI。单个源码发布工作流负责：

1. 校验标签、版本/build 与仓库配置，运行应用测试和真实 Sparkle 签名测试。
2. 编译 arm64 与 x86_64 并合并为 universal 应用，嵌入 Sparkle.framework，执行 ad-hoc 签名与包内容检查。
3. 生成 DMG/ZIP，为 ZIP 和 appcast 签名，生成 `release.json` 与 `SHA256SUMS`。
4. 使用本仓库工作流自身的 `github.token`（`contents: write`）直接创建同标签的 GitHub Release，上传并校验五个资源，发布为 latest。

资源为 `SnapWorkbench-X.Y.Z-universal.dmg`、`SnapWorkbench-X.Y.Z-universal.zip`、`appcast.xml`、`release.json`、`SHA256SUMS`。所有下载及 appcast 中的 ZIP 地址指向 `liuerwa/snap-workbench`。不再使用跨仓库中转、部署密钥或第二个发布工作流。

## 0.2.0 的一次性兼容升级

先在主仓库发布并验证 `v0.2.2 / build 4`，再在旧 `liuerwa/snap-workbench-releases` 发布一次性的 `v0.2.2` 兼容 feed，使旧固定地址 `https://github.com/liuerwa/snap-workbench-releases/releases/latest/download/appcast.xml` 返回它。兼容 appcast 和更新 ZIP 均使用与 `0.2.0` 内嵌公钥匹配的原 Sparkle 私钥签名，appcast 的 enclosure 指向主仓库的 `https://github.com/liuerwa/snap-workbench/releases/download/v0.2.2/SnapWorkbench-0.2.2-universal.zip`，签名和长度必须对应这个 ZIP 的实际字节。

这是一份新增的兼容 feed，不修改 `v0.2.0` 的标签或资源，也不在旧仓库继续镜像安装包。已安装的 `0.2.0` 经旧源升级一次后，`0.2.2` 内嵌的新源负责后续更新。确认旧源可访问、签名验证通过且新包内嵌主仓库更新源后，归档旧仓库并保留该兼容入口供尚未升级的安装使用。真实跨版本安装重启作为独立人工验收项目记录。旧仓库此后不再开发或日常发布。

## 密钥与验证

唯一需要配置的发布 secret 为 `SPARKLE_PRIVATE_KEY`，存放在 `liuerwa/snap-workbench`；`github.token` 由 Actions 自动提供。移除旧 `RELEASE_DEPLOY_KEY`、部署公钥及 relay 配置，不需要跨仓库令牌。应用仅内嵌 `Resources/SparklePublicKey.txt`，私钥不进入源码、应用或下载包；继续安全备份原私钥，避免中断升级链。

发布前检查 universal 架构、包签名、框架与文件权限、版本/build、新更新源和五个资源的校验值。迁移还需用实际安装的 `0.2.0` 验证旧源 → 主仓库 ZIP → 原生安装重启 → 新源的完整路径。自动化测试不能替代真实升级或 Gatekeeper 行为验证；流水线约定见 [RELEASE_PIPELINE.md](RELEASE_PIPELINE.md)，实测记录见 [VERIFICATION.md](VERIFICATION.md)。

## 仓库可见性与验证

发布脚本不会更改仓库可见性。所有版本均核对标签、签名、清单、校验值和草稿下载。发布后，公开仓库逐项匿名回下载；私有仓库用 GitHub CLI 的已授权会话取回五个文件并逐字节比对，不向客户端写入任何凭据。
