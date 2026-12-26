# 构建与发布（GitHub Actions）

构建和测试工作流都跑在 GitHub 托管的 `xcode-27` runner 上（Apple 芯片，macOS 27，默认 Xcode 27.1，带 Rust）。

- `.github/workflows/ci.yml`：手动运行（Actions → ci → Run workflow）和推 `v*` tag 时编核心、编 App，在 iPhone 模拟器上跑测试；推 `main` 和 PR 不跑。不要 secrets，fork 里也能跑。
- `.github/workflows/release.yml`：推 `v*` tag，或在 Actions 页手动运行时，编 Release、签名、上传到 App Store Connect，构建随后出现在 TestFlight；推 tag 时，在 GitHub 上批准后再自动提交审核，通过后自动上架。只在 `since2006/shellrs-ios` 里跑，fork 不会跑。
- `.github/workflows/app-store-status.yml`：手动运行，只读：App Store 上各版本的状态、最近几个构建和它们的加密合规回答。也用来确认 API 密钥还能用。

## 核心

`.github/actions/core` 是两个工作流共用的一步：

1. 读 `Packages/ShellRSCore/core-revision`；
2. 把 shell-rs（公开仓库）在这个提交检出到 `shell-rs/`；
3. 照它的 `rust-toolchain.toml` 装工具链和 iOS 目标；
4. 跑 `SHELLRS_DIR=shell-rs scripts/build-core.sh`。

- 编出的 xcframework 和 `ShellRSCore.swift` 按 core-revision 缓存，同一个核心只编一次。
- 编完后检查 `ShellRS/About/Licenses.json` 没变。核心的依赖变了，就要把新的清单一起提交。

更新核心：在 shell-rs 那边提交后，把提交号写进 `core-revision`，本机跑 `scripts/build-core.sh`，把 `Licenses.json` 和 `core-revision` 一起提交。

## 一次性设置

1. **App Store Connect API 密钥**：「用户和访问 › 集成 › App Store Connect API」，新建一个团队密钥，角色选 **Admin**。自动签名要在云端创建、取用分发证书，App Manager 角色不够。下载 `.p8` 文件，它只能下载一次。
2. **GitHub**：仓库的 Settings › Environments 新建 `app-store`。「Deployment branches and tags」选 Selected，只加分支 `main` 和 tag `v*`：别的分支上改过的工作流就拿不到这些值。这里不加 Required reviewers：上传到 TestFlight 不用批准。下面这些都加在这个 environment 里，不要加在仓库级：

   | 名称 | 类型 | 内容 |
   | --- | --- | --- |
   | `ASC_KEY_ID` | Secret | 密钥 ID，例如 `ABC123DEFG` |
   | `ASC_ISSUER_ID` | Secret | Issuer ID（UUID，在密钥列表上方） |
   | `ASC_KEY_P8` | Secret | `.p8` 文件的全部内容，包括 `-----BEGIN PRIVATE KEY-----` 那两行 |
   | `DEVELOPMENT_TEAM` | Variable | Team ID（10 位） |
   | `ADMOB_APP_ID` | Secret | AdMob 的 App ID，`ca-app-pub-…~…` |
   | `ADMOB_BANNER_AD_UNIT_ID` | Secret | 横幅广告单元 ID（主机页），`ca-app-pub-…/…` |
   | `ADMOB_NATIVE_AD_UNIT_ID` | Secret | 高级原生广告单元 ID（终端页、开始页），`ca-app-pub-…/…` |

   仓库里只有 Google 的测试 ID（见 [广告与去除广告](ADS.md#真实-id-不进仓库)），App Store 构建的真实 ID 只从这三个 Secret 来。ID 本身算不上秘密，发布的 App 里读得到；用 Secret 是因为仓库公开后谁都能看 Actions 的运行日志，Secret 在日志里显示成 `***`。没设、格式不对或还是测试 ID 时，工作流在构建前就失败。

3. **送审的批准**：再建一个 environment `app-store-review`，Required reviewers 加 since2006，「Deployment branches and tags」同上，不放任何 Secret。它只管批准：GitHub 的 Secret 读不回来，不能抄到第二个 environment 里，所以送审那一步批准后仍用 `app-store` 的密钥。
4. App Store Connect 里已有 Bundle ID 为 `com.shellrs.ios` 的 App 记录。

## 加密合规

`Config/Info.plist` 的 `ITSAppUsesNonExemptEncryption` 是 `NO`（不需要向苹果提交加密文件），上传的构建不会再问。依据是 2026-12-26 在 App Store Connect 走的问卷：不要求提交文件。App 自带标准加密算法（核心里的 russh、aws-lc 等），在法国上架。换用非标准的加密算法，或苹果改了要求时，重新走一遍问卷；要文件时改成 `YES`，并把苹果给的代码写进 `ITSEncryptionExportComplianceCode`。

## 发一个版本

1. 改 `Config/ShellRS.xcconfig` 的 `MARKETING_VERSION`（例如 `1.1`）。在 [CHANGELOG.md](../CHANGELOG.md) 和 [CHANGELOG.zh.md](../CHANGELOG.zh.md) 顶部分别用英文、中文写好 `## [1.1]`，送审前不填日期。两份日志与版本号一起提交到 `main`。
2. 打 tag 推上去：`git tag v1.1 && git push origin v1.1`。tag 必须是 `v` 加 `MARKETING_VERSION`，不一样时工作流直接失败。
3. 工作流做这几件事：
   - 核对两份日志的版本、顺序和日期，拒绝重复或空白条目。提取当前版本的 `notes.md` 和 `notes.zh.md`，保存到 `notes` 构件。
   - 检查三个 AdMob Secret 是这个 App 的真实 ID；
   - 构建号用 UTC 日期和时间（例如 `20261110.1537`），每次上传都更大，不用手改 `CURRENT_PROJECT_VERSION`；
   - `xcodebuild archive` 自动签名：`-allowProvisioningUpdates` 加 API 密钥；同时把真实的 AdMob ID 作为构建参数传进去，archive 后再核对 Info.plist；
   - `xcodebuild -exportArchive` 用 `Config/ExportOptions.plist`（`method = app-store-connect`、`destination = upload`），导出时直接上传；
   - dSYM 存为这次运行的 artifact。
4. 处理完成后（通常十几分钟），构建出现在 TestFlight，可以先装上试。没问题就在这次运行的页面点「Review deployments」，勾 `app-store-review` 批准。
5. 批准后 `scripts/app-store.py submit`（只用 Python 标准库和 openssl，密钥不经过第三方 Action）等苹果处理完构建，然后：建这个版本（已有正在准备的就用那个，版本号不同就改名），设成通过审核后自动上架，选上构建，按商店页面的语言填「此版本的新增内容」（`zh-*` 用中文日志，其他用英文，Markdown 转成纯文本，最多 4000 字），提交审核。截图、描述等沿用上一版，要改先在 App Store Connect 里改好再批准。

要人处理的情况它会停下，不提交，日志里说明原因：上一个版本还在审核；上次审核有问题没回复；App Store Connect 里有放着别的内容（例如内购）的草稿提交；构建没回答加密合规问题。处理好后点「Re-run failed jobs」，从停下的地方接着做；已经用这个构建送审的不会重复提交。被拒后在 App Store Connect 里看原因、回复。

同一版本要再上传一次（例如修了问题），在 Actions 页手动运行 `release`：默认只上传，勾上 `submit` 才接着送审。

## 上架后同步更新日志

在 App Store 确认版本可下载后，把两份日志的标题都改为 `## [1.1] - YYYY-MM-DD`，用实际的上架日期替换占位符，再推到 `main`。官网只展示已标注上架日期的版本，中文页读取中文日志，英文和日文页读取英文日志。

修改任一份日志会触发 `changelog` 工作流。它先检查两份日志，再通过仓库 Secret `SITE_DEPLOY_HOOK` 通知官网重建。该 Secret 使用与桌面版相同的官网生产部署挂钩。未配置时，官网下一次构建会读取这些改动。

若要同步发布 GitHub Release，在 Actions 里选 `changelog`，从 `main` 手动运行并勾选 `github_release`。它用最新已上架版本的英文说明和已有的同名标签创建 Release。普通推送不会创建 Release，也不会提交 App Store 审核。

## 本机做同样的事

```sh
scripts/build-core.sh
xcodebuild archive -project ShellRS.xcodeproj -scheme ShellRS -configuration Release \
  -destination generic/platform=iOS -archivePath build/ShellRS.xcarchive \
  -skipPackagePluginValidation -allowProvisioningUpdates
```

再在 Xcode 的 Organizer 里 Distribute App。Team 来自 `Config/Local.xcconfig` 的 `DEVELOPMENT_TEAM`。真实的 AdMob ID 也要在 `Local.xcconfig` 里写好，只对 Release（`SHELLRS_ADMOB_APP_ID[config=Release] = …`，见 [广告与去除广告](ADS.md#真实-id-不进仓库)）；没写就是测试广告，上架后没有收入。
