# Seven 发版与公证

Seven 通过 GitHub Releases 按芯片架构分别分发 Apple 芯片（`arm64`）与 Intel（`x86_64`）安装包（另保留供旧通用版一次性迁移的 Universal 过渡发布模式），以 Sparkle 为已安装的正式版提供更新。构建和打包使用 Xcode 26 或更新版本，Swift 工具版本为 5.9。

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

在 [Info.plist](../Info.plist) 中设置新的 `CFBundleShortVersionString`，并将 `CFBundleVersion` 递增到高于 [appcast.xml](../appcast.xml)、[appcast-arm64.xml](../appcast-arm64.xml) 与 [appcast-x86_64.xml](../appcast-x86_64.xml) 已有的所有构建号。退出正在运行的 Seven，再执行：

```sh
./Tools/release.sh
```

默认模式会分别构建并签名 Apple 芯片（`arm64`）与 Intel（`x86_64`）单架构应用，在各自 `Info.plist` 中写入对应的 `appcast-arm64.xml` / `appcast-x86_64.xml`，通过 `-debug-prefix-map` 映射源码路径并扫描 DWARF 后将私有符号表分别归档到 `dist/symbols/Seven-<version>-arm64.dSYM.zip` 与 `dist/symbols/Seven-<version>-x86_64.dSYM.zip`（与公开发布目录 `dist/v<version>/` 隔离，勿上传到 GitHub Release），依次提交 Apple 公证、粘贴并验证公证票据，再用 Sparkle 为两份最终 ZIP 签名并更新各自更新源。加上 `--dmg` 可同时生成签名、公证的 `Seven-<version>-arm64.dmg` 与 `Seven-<version>-x86_64.dmg`（生成 DMG 需要可运行 Finder 的 macOS 桌面会话）。参阅[发布脚本](../Tools/release.sh)。

首次从通用包切换到分架构分发前，应先发布一个 Universal 过渡版（在 `appcast-arm64.xml` 与 `appcast-x86_64.xml` 尚未有发布条目时运行 `./Tools/release.sh --transition [--dmg]`）：

- 过渡版产物为 `Seven-<version>.zip`（可选 `Seven-<version>.dmg`）与 `dist/symbols/Seven-<version>.dSYM.zip`，只更新旧通用源 [appcast.xml](../appcast.xml)。
- 旧通用版（`0.20.6` 及更早版本）会先经 `appcast.xml` 升级到该过渡版；过渡版启动后由 `AppUpdater` 按本机芯片（含 Rosetta 2 下识别 Apple 芯片）自动改查 `appcast-arm64.xml` 或 `appcast-x86_64.xml`。
- 后续分架构版本的构建号必须高于 `appcast.xml` 中的过渡版构建号（脚本预检会强制校验 `appcast.xml` 最高构建号 `>= 87`，即已发布过渡版，否则中止并提示先运行 `--transition`），过渡版用户就会自动下载对应芯片的完整单架构 ZIP 完成迁移，此后只走同架构增量或全量更新。`appcast-arm64.xml` 或 `appcast-x86_64.xml` 一旦写入记录，脚本会拒绝再运行 `--transition`。
- 正式切换到分架构发布前，须先更新官网下载逻辑（避免旧官网只取首个资产导致下错芯片版本）。

### 还原用户发来的崩溃摘要

用户在「设置 → 关于 → 诊断信息」导出的压缩包中，`crash-<n>.txt` 记录崩溃版本、帧地址和 `Binary images`（镜像名、架构、加载地址与 UUID）。按崩溃架构解压对应版本的 `dist/symbols/Seven-<version>-<arch>.dSYM.zip`（通用过渡版及历史通用版为 `Seven-<version>.dSYM.zip`），先确认 Seven 镜像的 UUID 与架构一致：

```sh
xcrun dwarfdump --uuid Seven.dSYM
```

UUID 不一致说明符号表不属于这次构建，不能用于还原。一致时用摘要中的加载地址和帧地址还原到源码行：

```sh
atos -i -o Seven.dSYM/Contents/Resources/DWARF/Seven -arch <架构> -l <加载地址> <帧地址>...
```

应用包注册 `seven://`。使用 `./build-app.sh release --variant <name>` 构建的试用包使用独立的 Bundle ID 和 `seven-<name>://`。

Release 构建使用 Swift 的 `-Osize`、跨模块优化（`-cross-module-optimization`）与单 LLVM 模块输出（`-enable-single-module-llvm-emission`，让 `-Osize` 跨源文件提取重复指令，主要缩小 arm64 主程序；这是编译器隐藏参数，CI 用 `./build-app.sh --compile-only` 以相同参数编译，参数报错或未生效时失败），只导出主程序入口，完整调试符号单独归档后再剥离符号，并将体积更小的本地化 `.strings`/`.stringsdict` 转为二进制 plist。打包时只在嵌入的 Sparkle 副本中移除开发头文件、模块描述、非沙箱用不到的 `XPCServices/` 与 Seven 不支持的语言包（保留 `Base`、`en`、`zh_CN`、`zh_TW`、`ja`、`ko`、`es`）。正式 ZIP 使用 zlib 最高压缩级别（`9`），DMG 使用 `ULMO`（LZMA）压缩。单架构包（默认本机架构或 `--arch arm64|x86_64`）的框架与辅助程序跟随主程序架构并在正式签名时写入 `appcast-<arch>.xml`，通用过渡包（`--universal`）保留 `arm64` 和 `x86_64` 并保留 `appcast.xml`。

应用和 DMG 共用 [AppIcon.icns](../Resources/AppIcon.icns)，包含从 16 到 1024 像素的七个尺寸。打包时直接复制这个文件，`actool` 只编译应用内图片和符号。

### Sparkle 增量更新

- 发版时始终提供签名的完整 ZIP。Apple 芯片与 Intel 各用独立更新源（[appcast-arm64.xml](../appcast-arm64.xml) 与 [appcast-x86_64.xml](../appcast-x86_64.xml)），过渡版使用 [appcast.xml](../appcast.xml)。
- [更新源脚本](../Tools/release_appcast.py) 只在当前目标架构对应的更新源中按构建号选最近三个历史版本，增量包严格只从同架构历史 ZIP 生成（跨架构历史条目直接跳过）。发版前在当前工作区的 `dist/v<旧版本>/` 保留对应的 `Seven-<旧版本>-<arch>.zip`（过渡版为 `Seven-<旧版本>.zip`），缺失时可从已发布的 GitHub Release 取回原件。不要用本地重打包的文件替代。
- 缺少旧 ZIP、旧 Sparkle 版本不支持第 4 版补丁、旧框架可执行文件权限不是 `0755`，或补丁大于完整 ZIP 的 87.5% 时，该版本只用完整 ZIP。
- 旧 ZIP 先比对更新源中的长度并验签，再解包校验应用签名、标识、版本与 Mach-O 架构（主程序与 Sparkle 框架均须匹配目标架构）。新目标包还会核对 `SUFeedURL` 是否与目标更新源一致。校验失败时中止发版，取回原件或移走错误文件后重试。
- 每个补丁都用 Sparkle 的 `BinaryDelta apply` 在本机还原，再核对应用签名与目标文件内容。通过后才对补丁签名、验签，并将下载地址和来源构建号写入 `sparkle:deltas`。补丁生成、还原或签名失败时中止发版。
- 客户端由 Sparkle 选择匹配本机构建号的补丁。没有匹配项（例如从 Universal 过渡版升级到首个单架构版）时使用完整 ZIP，下载或应用补丁失败时回退到同一条目的完整 ZIP。
- 运行 `swift package resolve` 后可用 `/usr/bin/python3 -B Tools/test_release_appcast.py` 做离线验证。测试使用临时密钥和独立应用夹具，不使用发布钥匙串。

### 冒烟验收（必须）

每次发布 GitHub Release 前，使用待发布的 ZIP 包完整执行[冒烟清单](冒烟清单.md)中的 42 项实机验收，记录每项结果并恢复测试现场。有失败项时不发布。

## 4. 发布 GitHub Release 和更新源

- **分架构版本**：将 `dist/v<version>/` 中的 `Seven-<version>-arm64.zip`、`Seven-<version>-x86_64.zip`、全部同架构 `.delta` 和可选 `Seven-<version>-arm64.dmg`、`Seven-<version>-x86_64.dmg` 上传到 GitHub Release `v<version>`。确认 Release 已公开、全部文件均可下载且长度与更新源一致，再通过项目的合并流程将脚本更新的 [appcast-arm64.xml](../appcast-arm64.xml) 与 [appcast-x86_64.xml](../appcast-x86_64.xml) 发布到 `main`。若本次发布了 DMG，同时在 `crismakes/homebrew-tap` 更新 `Casks/seven.rb` 的 `version` 与 `arm` / `intel` 两个 `sha256`（`shasum -a 256 dist/v<version>/Seven-<version>-arm64.dmg dist/v<version>/Seven-<version>-x86_64.dmg`），安装命令保持 `brew install --cask crismakes/tap/seven` 不变。
- **Universal 过渡版本**：上传 `dist/v<version>/` 中的 `Seven-<version>.zip`、全部 `.delta` 和可选 `Seven-<version>.dmg`，确认可下载后提交 [appcast.xml](../appcast.xml)。
- 发布后分别从有补丁、无补丁及过渡版旧正式版通过「设置 → 关于」检查更新，确认都能升级到对应架构的目标构建。

官网在构建时读取 GitHub Releases。Release 公开后，[官网工作流](../.github/workflows/website.yml)等待 `Seven-*.zip` 上传完成（最多 10 分钟），再调用仓库 Secret `VERCEL_DEPLOY_HOOK` 触发重建；Release 修改或删除时立即重建，另每天定时重建一次以刷新 Star 数。

## 预览 DMG 安装窗口

在 macOS 桌面会话下，使用已打包的 `Seven.app` 生成预览镜像：

```sh
./Tools/build-dmg.sh Seven.app dist/preview/Seven-preview.dmg
```

预览 DMG 未签名，无需公证凭据。打开镜像即可在 Finder 中检查安装窗口。参阅 [DMG 打包脚本](../Tools/build-dmg.sh)。
