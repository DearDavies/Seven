# Seven 发版与公证

Seven 通过 GitHub Releases 分发支持 Apple 芯片与 Intel 的通用包，以 Sparkle 为已安装的正式版提供更新。构建和打包使用 Xcode 26 或更新版本。项目声明的 Swift 工具版本为 5.9，锁定的 Markdown 依赖主清单声明 Swift 6.2（另附供旧工具链使用的 5.7 清单）。

## 1. 配置签名

在钥匙串中安装 **Developer ID Application** 证书及私钥。机器上有多张证书时，可用 `SEVEN_SIGN_IDENTITY` 指定证书全名或 SHA-1 指纹。

首次配置 Sparkle 更新签名时，在仓库根目录运行：

```sh
swift package resolve
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account seven
```

将输出的公钥填入 [Info.plist](../Info.plist) 的 `SUPublicEDKey`，私钥保留在钥匙串。后续发版沿用与已发布版本公钥匹配的私钥。使用其他现有账号时，通过 `SEVEN_SPARKLE_KEY_ACCOUNT` 指定账号。

## 2. 配置 Apple 公证

用 `notarytool` 将公证凭据保存到钥匙串。以下以 `seven-notary` 为配置名：

```sh
xcrun notarytool store-credentials seven-notary
export SEVEN_NOTARY_PROFILE=seven-notary
```

在交互提示中输入凭据。每次发版前，在运行脚本的终端将 `SEVEN_NOTARY_PROFILE` 设为对应的钥匙串配置名。

## 3. 构建发布产物

在 [Info.plist](../Info.plist) 中设置新的 `CFBundleShortVersionString`，并将 `CFBundleVersion` 递增到高于 [appcast.xml](../appcast.xml) 已有的所有构建号。退出正在运行的 Seven，再执行：

```sh
./Tools/release.sh
```

加上 `--dmg` 可在 ZIP 之外生成签名、公证的 DMG。生成 DMG 需要可运行 Finder 的 macOS 桌面会话。脚本会构建并签名 Universal 应用、通过 `-debug-prefix-map` 映射源码路径并扫描 DWARF 后将私有符号表归档到 `dist/symbols/Seven-<version>.dSYM.zip`（与公开发布目录 `dist/v<version>/` 隔离，勿上传到 GitHub Release）、提交 Apple 公证、粘贴并验证公证票据，再用 Sparkle 为最终 ZIP 签名。参阅[发布脚本](../Tools/release.sh)。

### 上传 Sentry 符号表（必须）

每次正式发版都必须把 `Seven.dSYM` 上传到 Sentry，否则线上崩溃栈只有地址、无法定位代码。`./Tools/release.sh` 在构建前检查 `sentry-cli`，未安装、未配置或上传失败时中止发布，不提供跳过开关。

每台用于发版的 Mac 需要一次性配置：安装 3.x 版 `sentry-cli`，在 Sentry 生成具有上传调试文件权限的 token，写入用户目录下的 `~/.sentryclirc`（不要写入仓库）。安装需要较新的 Command Line Tools，Sentry 的 tap 首次使用前需显式信任：

```sh
brew trust --formula getsentry/tools/sentry-cli@3
brew install getsentry/tools/sentry-cli@3
```

不要安装 `getsentry/tools/sentry`：它是 4.x 起改名为 `sentry` 的新工具，其中的 `sentry-cli` 只是提示改名的兼容入口，发布脚本按 3.x 的命令与 `~/.sentryclirc` 编写。

`~/.sentryclirc` 的内容：

```ini
[auth]
token=<auth-token>

[defaults]
org=<org-slug>
project=<project-slug>
```

`sentry-cli` 在任何 shell 中都会读取这个文件，不依赖环境变量是否加载。执行 `sentry-cli info` 能显示 org、project 且认证成功即配置完成。

### 匿名崩溃与日活诊断（可选）

正式发版如需启用 Sentry 崩溃与活跃诊断，在执行 `./Tools/release.sh`（或 `./build-app.sh release`）前通过环境变量注入 DSN（不要写入仓库）：

```sh
export SEVEN_SENTRY_DSN="https://<public-key>@<host>/<project-id>"
```

未设置 `SEVEN_SENTRY_DSN` 时正式包保持静默关闭，开发包（`DEBUG` 与 `--variant`）始终关闭上报。

应用包注册 `seven://`。使用 `./build-app.sh release --variant <name>` 构建的试用包使用独立的 Bundle ID 和 `seven-<name>://`。

### 冒烟验收（必须）

发布 GitHub Release 前，退出正在运行的 Seven，打开 `dist/v<version>/` 中待发布的包，按[冒烟清单](冒烟清单.md)「什么时候跑」执行。有失败项时不发布。

## 4. 发布 GitHub Release 和更新源

将 `dist/v<version>/` 中的 `Seven-<version>.zip` 和生成的可选 `Seven-<version>.dmg` 上传到 GitHub Release `v<version>`。确认 Release 已公开且 ZIP 可下载，再通过项目的合并流程将脚本更新的 [appcast.xml](../appcast.xml) 发布到 `main`，让 Sparkle 读到可用的下载链接。若本次发布了 DMG，同时在 `crismakes/homebrew-tap` 更新 `Casks/seven.rb` 的 `version` 与 `sha256`（`shasum -a 256 dist/v<version>/Seven-<version>.dmg`）。发布后可在先前安装的正式版中通过「设置 → 关于」检查更新。

官网在构建时读取 GitHub Releases。Release 公开后，[官网工作流](../.github/workflows/website.yml)等待 `Seven-<version>.zip` 上传完成（最多 10 分钟），再调用仓库 Secret `VERCEL_DEPLOY_HOOK` 触发重建；Release 修改或删除时立即重建，另每天定时重建一次以刷新 Star 数。

## 预览 DMG 安装窗口

在 macOS 桌面会话下，使用已打包的 `Seven.app` 生成预览镜像：

```sh
./Tools/build-dmg.sh Seven.app dist/preview/Seven-preview.dmg
```

预览 DMG 未签名，无需公证凭据。打开镜像即可在 Finder 中检查安装窗口。参阅 [DMG 打包脚本](../Tools/build-dmg.sh)。
