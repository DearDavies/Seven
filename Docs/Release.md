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

### 还原用户发来的崩溃摘要

用户在「设置 → 关于 → 诊断信息」导出的压缩包中，`crash-<n>.txt` 记录崩溃版本、帧地址和 `Binary images`（镜像名、架构、加载地址与 UUID）。解压该版本的 `dist/symbols/Seven-<version>.dSYM.zip`，先确认 Seven 镜像的 UUID 与架构一致：

```sh
xcrun dwarfdump --uuid Seven.dSYM
```

UUID 不一致说明符号表不属于这次构建，不能用于还原。一致时用摘要中的加载地址和帧地址还原到源码行：

```sh
atos -o Seven.dSYM/Contents/Resources/DWARF/Seven -arch <架构> -l <加载地址> <帧地址>...
```

应用包注册 `seven://`。使用 `./build-app.sh release --variant <name>` 构建的试用包使用独立的 Bundle ID 和 `seven-<name>://`。

### 冒烟验收（必须）

每次发布 GitHub Release 前，使用待发布的 ZIP 包完整执行[冒烟清单](冒烟清单.md)中的 39 项实机验收，记录每项结果并恢复测试现场。有失败项时不发布。

## 4. 发布 GitHub Release 和更新源

将 `dist/v<version>/` 中的 `Seven-<version>.zip` 和生成的可选 `Seven-<version>.dmg` 上传到 GitHub Release `v<version>`。确认 Release 已公开且 ZIP 可下载，再通过项目的合并流程将脚本更新的 [appcast.xml](../appcast.xml) 发布到 `main`，让 Sparkle 读到可用的下载链接。若本次发布了 DMG，同时在 `crismakes/homebrew-tap` 更新 `Casks/seven.rb` 的 `version` 与 `sha256`（`shasum -a 256 dist/v<version>/Seven-<version>.dmg`）。发布后可在先前安装的正式版中通过「设置 → 关于」检查更新。

官网在构建时读取 GitHub Releases。Release 公开后，[官网工作流](../.github/workflows/website.yml)等待 `Seven-<version>.zip` 上传完成（最多 10 分钟），再调用仓库 Secret `VERCEL_DEPLOY_HOOK` 触发重建；Release 修改或删除时立即重建，另每天定时重建一次以刷新 Star 数。

## 预览 DMG 安装窗口

在 macOS 桌面会话下，使用已打包的 `Seven.app` 生成预览镜像：

```sh
./Tools/build-dmg.sh Seven.app dist/preview/Seven-preview.dmg
```

预览 DMG 未签名，无需公证凭据。打开镜像即可在 Finder 中检查安装窗口。参阅 [DMG 打包脚本](../Tools/build-dmg.sh)。
