# 单仓库发布流水线

> **私有仓库下载**：请在浏览器登录有仓库访问权限的 GitHub 账号，再从 Releases 下载 DMG 或 ZIP，退出旧版后手动替换。仓库私有时 Sparkle 无法匿名访问更新源；下文的自动升级流程仅在更新源可公开访问时适用。

唯一活跃仓库是 `liuerwa/snap-workbench`，同时承载源码、DMG/ZIP、Sparkle feed 和发布工作流。单仓库迁移版本为 `v0.2.2 / build 4`；实际验证结果记录在 VERIFICATION.md。

| 用途 | 地址 |
| --- | --- |
| 源码及发布工作流 | `liuerwa/snap-workbench` |
| 固定下载入口 | `https://github.com/liuerwa/snap-workbench/releases/latest` |
| Sparkle 更新源 | `https://github.com/liuerwa/snap-workbench/releases/latest/download/appcast.xml` |

## 触发、构建与发布

发布入口保留 `./scripts/release.sh X.Y.Z`。在干净的 main 上准备更高版本和递增 build，测试通过后创建版本提交与 `vX.Y.Z` 标签并推送。首次迁移在架构提交中设置 `0.2.2 / 4` 并创建对应标签；后续通过版本脚本准备更高版本。发布动作由精确匹配 `vX.Y.Z` 的标签触发，普通 push 和 PR 只跑 CI。

同一个源码工作流完成以下步骤：

1. 检出标签对应提交，验证标签、`Resources/Release.json`、应用版本/build 与主仓库配置一致。
2. 使用兼容的 Xcode 26.x 工具链运行应用测试，准备固定版本并校验过的 Sparkle 工具，运行真实签名测试。
3. 构建 arm64 + x86_64 通用应用，嵌入 Sparkle.framework，执行 ad-hoc 签名；检查架构、签名、框架符号链接、权限及 `--verify-update-setup`。
4. 打包 DMG/ZIP，为 ZIP 与 appcast 签名，生成 manifest 和校验文件，核对发布文件集合。
5. 以本仓库的 `github.token` 直接创建同标签的 draft Release，上传并校验资源后发布为 latest。下载地址、manifest 的 repository 与 appcast 的 enclosure 均指向 `liuerwa/snap-workbench`。

发布 job 使用 `contents: write`；签名所需的唯一自定义 secret 是 `SPARKLE_PRIVATE_KEY`。不需要个人令牌、部署密钥、relay、inbox 分支或另一仓库的 publisher，也不再维护“私有归档 Release + 公开分发 Release”两套状态。迁移时移除 `RELEASE_DEPLOY_KEY`、旧部署公钥及中转配置。

## 资源与签名约定

每个版本上传五个文件：

- `SnapWorkbench-X.Y.Z-universal.dmg`
- `SnapWorkbench-X.Y.Z-universal.zip`
- `appcast.xml`
- `release.json`
- `SHA256SUMS`

ZIP 是 Sparkle 更新包。appcast 中的版本/build、ZIP 长度及 Ed25519 签名必须与实际产物一致；ZIP 和 feed 都用原 Sparkle 私钥签名，应用继续内嵌对应公钥和原 bundle ID。`0.2.2` 的内嵌 feed 必须是主仓库的新地址。原生 Sparkle 负责安装与重启，录屏/视频导出结束后再安装。

`release.json` 记录 version、build、tag、repository 和 assets；迁移值为 `0.2.2`、`4`、`v0.2.2`、`liuerwa/snap-workbench`。assets 列出 DMG、ZIP、appcast 与 SHA256SUMS，不包含 manifest 自身。`SHA256SUMS` 覆盖 DMG、ZIP、appcast 和 release.json，不包含自身。GitHub 自动生成的源码归档来自同一源码仓库。

版本和 build 必须递增。`v0.2.0` 的标签及已发布资源不可变，迁移通过新增 `v0.2.2 / build 4` 完成。不要覆盖已发布安装包、修改历史标签或复用版本/build；失败草稿需核对现有资源字节后再恢复，若产物改变则准备更高版本。

## 旧仓库兼容与归档

旧 `liuerwa/snap-workbench-releases` 只承担一次迁移兼容，不再参与持续开发或常规分发。迁移顺序如下：

1. 主仓库发布 `v0.2.2 / build 4`，验证公开 DMG、ZIP、manifest、校验值和新 feed。
2. 在旧仓库新增一次性的 `v0.2.2` 兼容 feed，使旧 `releases/latest/download/appcast.xml` 返回该 feed。使用原 Sparkle 私钥签名；enclosure 指向 `https://github.com/liuerwa/snap-workbench/releases/download/v0.2.2/SnapWorkbench-0.2.2-universal.zip`，ZIP 的签名和长度取自主仓库已发布的同一文件。无需复制 ZIP 或 DMG 到旧仓库，也不改动旧 `v0.2.0` 资源。
3. 核验旧 feed 指向 build 4、签名和 ZIP 字节一致，并确认新应用内嵌主仓库 feed；真实跨版本安装与重启作为单独的人工验证项目记录。
4. 确认兼容入口可用后归档旧仓库，保留该一次性 feed，供尚未迁移的 `0.2.0` 使用；不再向旧仓库发布后续版本。

旧源只将 `0.2.0` 带到 `0.2.2`，后续升级由新源负责。保留原私钥与公钥配对是这条升级链的必要条件。

## 交付检查

迁移完成的依据是主仓库公开、同仓库标签发布成功、五个资源可公开下载、新 feed 与内嵌地址一致，以及旧入口兼容 feed 的版本、签名和下载指向验证通过。当前单仓库流程已在 `v0.2.2` 成功执行，旧仓库已发布兼容 feed 并归档。实际验证记录见 [VERIFICATION.md](VERIFICATION.md)。

当前仍采用 ad-hoc 签名，尚无 Developer ID 签名或 Apple 公证；Sparkle 签名不消除首次启动的 Gatekeeper 限制。安装、版本命令与维护说明见 [RELEASING.md](RELEASING.md)。

## 仓库可见性与验证

发布脚本不会更改仓库可见性。所有版本均核对标签、签名、清单、校验值和草稿下载。发布后，公开仓库逐项匿名回下载；私有仓库用 GitHub CLI 的已授权会话取回五个文件并逐字节比对，不向客户端写入任何凭据。

## 上传受阻时保留签名产物

如果发布步骤失败，工作流会将已经签名验证的五个文件保存为 `signed-vX.Y.Z`，保留两天。也可在 `main` 手动触发 `release.yml` 并勾选 `prepare_only`：仍然从已核对的版本标签构建和签名，但不创建或修改 Release。下载同一次运行的全部五个文件，检查版本、签名与校验值后，用有发布权限的本地 GitHub CLI 会话运行以下命令。不要混用不同构建的文件，不要改动已有的发布资源或标签。

```sh
gh run download RUN_ID -n signed-vX.Y.Z -D dist/vX.Y.Z
python3 scripts/publish-release.py --directory dist/vX.Y.Z --validate-only
python3 scripts/publish-release.py --directory dist/vX.Y.Z --sha "$(git rev-parse 'vX.Y.Z^{commit}')"
```
