<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>原生 macOS 菜单栏效率工具，集 AI 翻译、截图标注与本机 OCR 于一身。</strong>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<h3 align="center"><a href="https://github.com/crismakes/Seven/releases/latest">下载最新版本</a></h3>

<p align="center">Apple 签名公证 · 支持应用内自动更新 · MIT 开源</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

## 设计理念

Seven 把日常高频衔接的屏幕工作流——翻译、截图、标注、录屏、钉图、OCR——放进一个**轻量、简洁、克制**的原生 macOS 工具中。我们的方向不是把功能越做越复杂，而是把最重要的事做得**更简洁、更顺手**。

在 AI 越来越强大的时代，许多重型复杂的功能其实并不需要。Seven 专注做好屏幕信息的采集与整理，让你更轻松地把文字、截图或视频递交给**其他应用或你的 AI Agent**，用完即走，不打扰你的专注。

## 核心功能

### 跨应用翻译与改写

- **划词、输入与截图翻译** —— 在任意应用选中文字，通过快捷键或可选的鼠标划词（划词后显示翻译图标，支持点击或悬停触发、兼容更多应用与禁用应用）快速翻译，也可呼出输入浮窗，或框选图片与视频字幕翻译，自动按第一、第二语言切换目标语。鼠标划词默认关闭「兼容更多应用」。开启后，直接读取选中文字失败时会尝试复制取词，可能影响剪贴板内容，选中文字也可能被剪贴板历史工具记录。在「鼠标划词 → 禁用应用」中，点「＋」添加应用，选中后点「−」恢复该应用的划词图标。
- **原图翻译** —— 直接框选或从截图工具条发起，将译文原位回填到图片中；支持原图与译图切换，以及复制、保存或继续编辑。
- **翻译并替换** —— 在聊天框或编辑器选中文字后原地替换为译文，用母语起草、一键发出外语。
- **多服务、AI 提示词与历史收藏** —— 内置 Apple 翻译、有道、Google 与可下载的离线英汉词典，支持接入 OpenAI、Claude、Gemini、DeepSeek 等兼容接口，支持自定义提示词、Markdown 排版、朗读及导出历史与收藏。在「翻译设置 → 历史记录与收藏」中可开关历史保存。开启后可设置保留上限，关闭后已有记录和收藏仍可查看。可在翻译设置中为「打开历史记录」设置快捷键，也可从菜单栏选择「历史记录」。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="400" alt="划词翻译演示" /><br />
      <sub><b>划词翻译</b> —— 在任意应用选中文本，快捷键即时翻译</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="400" alt="截图翻译演示" /><br />
      <sub><b>截图翻译</b> —— 框选图片或字幕中的文字，本机识别并翻译</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-image-translation.gif" width="400" alt="原图翻译演示" /><br />
      <sub><b>原图翻译</b> —— 框选图片原地回填译文，支持原图 / 译图切换与导出</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-translate-replace.gif" width="400" alt="翻译并替换演示" /><br />
      <sub><b>翻译并替换</b> —— 在聊天或输入框用母语起草，一键原地替换为译文</sub>
    </td>
  </tr>
</table>

### 截图、标注与钉图

- **区域、整窗与智能选区** —— 冻结屏幕后拖选区域、点选窗口或智能识别控件，支持组合多窗口、恢复上次选区与复制 HEX 色值。可在「截图设置 → 操作与显示」中设置双击选区内未标注区域时的动作、提示音、十字辅助线、放大镜和阴影。在「截图工具条」中，快捷键右侧的「显示」控制对应按钮是否可见。框选时会自动显示快捷键提示，鼠标靠近或选区重叠时自动隐藏。
- **无损标注** —— 添加箭头、形状、序号、文字、马赛克与聚焦高亮，支持撤销重做、按原分辨率并保留显示器色彩导出 PNG/JPG 及 macOS 系统分享（「拷贝」复制一张原尺寸 PNG）。 长截图编辑器支持滚动查看。 超出选区的标注在编辑与导出时均会被裁切。
- **滚动长截图** —— 向上或向下滚动时实时拼接与预览，显示当前拼接图像的像素尺寸，最高可拼接 60,000 像素。预览框在选区右侧时从选区顶边向下增长，选区较高时可与选区等高。点「复制」「保存」或 App 图标会直接输出，不经过编辑器；也可以进入编辑器继续标注、钉图或提取文字。
- **轻量录屏** —— 可从截图工具条进入录制，也可用菜单栏或快捷键的「区域录制」框选范围。在「录制设置 → 保存与导出」中设置保存位置、MP4 画质与帧率、GIF 画质。录制区域最小为 100 × 100 pt，过小的选区会在录前自动扩展。可拖拽微调选区并选择 MP4（15/24/30/60 fps）或稀疏编码 GIF，支持系统声音与指定麦克风单轨混音、录中暂停/继续、自动淡出实时标注、点击波纹与可选防密码泄露快捷键提示。开启点击波纹并录制鼠标指针时，成片中的指针会在按下时缩小，松开时轻微回弹。点击对号或再按录屏快捷键即可完成并复制，也可直接保存。打开「录制成功提示音」后，复制或保存成功时会播放独立的 macOS 系统音效。MP4 不限时。GIF 帧率随画质自动调整，最多录制 60 秒，最后 10 秒显示倒计时，到时自动停录并打开编辑窗口。点击剪刀打开预览，右上角显示当前画质下的导出像素尺寸。播放键与修剪条共用底板，文件大小显示在所选时长右侧。所选时长四舍五入到秒，不足一秒时显示「< 1秒」，不影响修剪精度。预览支持 0.5× 至 2× 播放，不改变导出速度。画质只在设置页选择，录制时生效，预览左下角只读显示格式和画质。处理超过 400 毫秒时显示「正在处理…」，期间仍可播放、裁剪或关闭。准备完成后可使用系统共享（AirDrop），也可复制、保存或快捷送达最近活跃的 App。
- **悬浮钉图** —— 将截图、剪贴板图片或纯文字固定在屏幕最前，支持缩放、透明度调节与原位重新标注。拖动任意边缘或角即可等比缩放钉图。从截图编辑器钉图时静音。在「钉图 → 操作与显示」中可设置滚轮操作、文字选择与复制和悬浮阴影。
- **暂存架** —— 普通截图和长截图成功复制、保存或钉图后，录屏（MP4 或 GIF）成功复制、快捷粘贴或保存后，成品默认保存在本机。从菜单栏或屏幕顶边、左右边打开「暂存架」。卡片显示截图时间和像素尺寸。单击卡片复制并收起，拖出可导出 PNG，点卡片左上角的圆圈或 ⌘ 单击可多选，再一起拖出或删除，右键可 OCR、原图翻译，或在访达中显示。录屏卡片标出格式和时长，单击即复制文件。在「设置 → 暂存架」可关闭暂存架、选择从哪条屏幕边缘打开、在「容量」中设置截图上限和录屏上限，或清空记录。
- **一键送达最近活跃的 App** —— 在「设置 → 截图与录制 → 快捷粘贴」中开启功能。点「＋」选择正在运行的应用，或点「其他应用…」从本机多选。选中目标后点「−」移除。工具条按最近使用顺序显示最多三个运行中的目标应用。点击图标，Seven 会复制截图或录制文件，切换到目标应用并尝试粘贴。没有辅助功能权限时可手动按 ⌘V。[进一步了解](https://appseven.top/features/#quick-paste)
- **一键打码** —— 在普通截图、长截图成品或钉图编辑的马赛克选项中主动运行。Seven 在本机识别常见凭据、邮箱与电话号码，按当前像素马赛克或模糊样式加上标注，可逐块调整或删除，也可按 ⌘Z 撤销整批标注。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-annotate.gif" width="400" alt="截图标注演示" /><br />
      <sub><b>截图标注</b> —— 自由框选、无损标注并一键导出或复制</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-scrolling-capture.gif" width="400" alt="滚动长截图演示" /><br />
      <sub><b>滚动长截图</b> —— 60fps 流畅采集与实时预览，轻松拼接长页面</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-history.gif" width="400" alt="暂存架演示" /><br />
      <sub><b>暂存架</b> —— 从屏幕边缘唤出最近截图，支持单击复制、拖出导出、多选与右键 OCR / 翻译</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="快捷粘贴演示" /><br />
      <sub><b>快捷粘贴</b> —— 点击工具条上的最近活跃 App 图标，一键复制并粘贴截图到目标应用</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="录屏演示" /><br />
      <sub><b>轻量录屏</b> —— 框选区域录制，录中标注，结束后裁剪并复制或保存为 MP4 / GIF</sub>
    </td>
  </tr>
</table>

### 本机 OCR 与个性化设置

- **本机 OCR 与智能排版** —— Apple Vision 离线识别文字，支持原图直接划选、智能分栏排版、静默复制到剪贴板，以及通过 Finder、拖放或剪贴板导入图片。 可在 OCR 设置关闭自动识别二维码、结果自动复制或原图文字选择。 截图可以包含 OCR 窗口。启动独立 OCR 或打开本地图片编辑时，已钉住的 OCR 窗口继续显示。在「识别与结果」中可设置静默 OCR 成功提示音，在「OCR → 服务 → 本机 OCR」中选择识别语言。
- **AI 视觉识别（可选）** —— 初次识别与静默 OCR 始终使用本机 Vision；也可在设置中接入视觉模型服务，仅在你主动切换来源或重新识别时将当前图片发送到所选端点。
- **主题外观与自定义** —— 自由调整快捷键、翻译与 OCR 服务顺序、截图工具条与六种界面语言；浅色 / 深色可分别选用内置主题，设置窗口保留 macOS 原生外观，自有弹窗的主按钮也沿用主题强调色；在基础设置中可选择四款菜单栏图标之一或隐藏图标。翻译、截图、录制和 OCR 设置中的快捷键均可在「菜单栏」列勾选要显示的命令，取消勾选不影响快捷键。翻译窗可在鼠标所在屏幕居中弹出。截图和录制可分别设置保存位置与完成提示音。在「翻译设置 → 自动目标语言」中选择识别方式、第一语言和第二语言。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-ocr.gif" width="400" alt="OCR 提取文字演示" /><br />
      <sub><b>OCR 提取文字</b> —— 框选任意区域提取正文，支持原图对照、智能排版与送译</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-settings.gif" width="400" alt="设置与主题演示" /><br />
      <sub><b>设置与主题</b> —— 自由配置快捷键、翻译与 OCR 服务、工具条及主题外观</sub>
    </td>
  </tr>
</table>

## URL Scheme 与外部接入

| URL | 动作 |
| --- | --- |
| `seven://translate` | 输入翻译（可附带 `text`、`from`、`to` 直接翻译传入文本） |
| `seven://translate-selection` | 划词翻译 |
| `seven://translate-screenshot` | 截图翻译 |
| `seven://ocr` | 框选 OCR |
| `seven://screenshot` | 区域截图 |
| `seven://long-screenshot` | 长截图 |
| `seven://pin-clipboard` | 从剪贴板钉图 |
| `seven://settings` | 打开设置 |

请对 `text` 做 UTF-8 百分号编码，解码后最多 20,000 字节。`from` 和 `to` 可选，接受 `en`、`zh-Hans`、`zh-Hant`、`ja` 等受支持的语言代码，也可用 `auto`。省略哪一项就沿用对应的当前语言。参数只用于当前窗口会话，已保存的语言偏好保持原样。

- **PopClip** — 直接选中下方 4 行片段（或下载 [Seven.popcliptxt](Tools/Seven.popcliptxt)），在 PopClip 中选择安装扩展。扩展会将选中文字做 URL 编码后传给 Seven。 [PopClip](https://www.popclip.app/dev/url-actions)

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — 在 Raycast 中打开 Create Quicklink。用 `seven://ocr` 启动截图 OCR，或用 `seven://translate?text={argument name="Text"}` 在 Raycast 中输入要翻译的文字。 [Raycast Quicklinks](https://manual.raycast.com/quicklinks)
- **快捷指令** — 添加「打开 URL」操作并填入上表中的任意 `seven://` 链接即可调用。

在终端运行以下示例。使用 `--variant <name>` 构建的试用包使用 `seven-<name>://`。

```sh
open 'seven://translate?text=Hello%20Seven&from=en&to=ja'
```

## 下载

支持 **macOS 14.0（Sonoma）及以上版本**，兼容 Apple 芯片和 Intel Mac。

**使用 Homebrew 安装：**

```sh
brew install --cask crismakes/tap/seven
```

**或直接下载安装包：**

1. 在 **Assets** 中下载并打开 `.dmg`，也可以下载并解压 `.zip`。 [GitHub 最新版本](https://github.com/crismakes/Seven/releases/latest)
2. 将 **Seven** 拖入 **Applications（应用程序）**，再从应用程序文件夹打开。

Seven 会自动检查更新。你也可以在「设置 → 关于」手动检查，或开启「自动下载并安装」。已签名并公证的版本列在更新源中（[Apple 芯片](appcast-arm64.xml)、[Intel](appcast-x86_64.xml)、[旧版通用](appcast.xml)）。

首次打开 Seven 时，可以先设置权限和开机启动，也可以直接点「继续」。在「快速开始」查看翻译、截图、录制和文字识别的常用快捷键。点「完成」后，从菜单栏打开 Seven。

跨应用划词、「翻译并替换」和智能选区需要**辅助功能**权限。截图、长截图、录制、截图翻译和截图 OCR 需要**屏幕录制**权限。获得辅助功能权限后，框选时会自动识别控件。未授权时仍可手动框选或选择整窗。

## 隐私

- **崩溃与诊断信息不自动上传** —— Seven 不内置任何崩溃上报服务。遇到问题时可在「设置 → 关于」导出诊断信息压缩包（版本与系统信息、近期运行日志和崩溃摘要），由你决定是否发给开发者。导出内容不包含原文、译文、剪贴板、OCR 内容、截图、窗口标题、API Key 及含本机用户名的路径，你自行添加的服务域名记为 `custom`。Seven 意外退出后，若下次启动时找到对应的系统崩溃报告，会提示一次导出。
- **凭据留在本机** —— API Key 按服务实例存入本地文件，目录权限为 `0700`，文件权限为 `0600`。导出和日志均不包含密钥。
- **本机 OCR 与按需联网** —— 初次识别与静默 OCR 始终由 Apple Vision 在本机完成；仅在你主动选择远程 AI 视觉识别服务或重新识别时，当前图片才会发往所选端点。使用在线翻译时，文本会发给所选服务。若本机语种识别不确定，所选联网检测服务（默认有道）最多可收到 500 个字符的翻译输入，也可在设置中选择仅本机识别。语音合成默认使用有道，主动朗读时才请求在线语音。
- **技术诊断** —— 本机运行日志只记录技术事件、耗时、尺寸等指标，不记录原文、译文、剪贴板或 OCR 内容、图像、窗口标题和凭据，只在你导出诊断信息时离开本机。

## 从源码构建

<details>
<summary>构建、测试与打包 Seven</summary>

从源码构建和打包使用 **Xcode 26 或更新版本**，项目声明的 Swift 工具版本为 5.9。

```sh
git clone https://github.com/crismakes/Seven.git
cd Seven

swift build
swift test

# 没有 Developer ID Application 签名身份时执行一次
./setup-local-signing.sh

./build-app.sh release
open Seven.app
```

SwiftPM 首次构建时下载锁定的依赖。打包脚本优先使用 `SEVEN_SIGN_IDENTITY` 指定的证书全名或 SHA-1 指纹，其次查找钥匙串搜索列表中的 Developer ID Application，最后使用本机开发签名。可用 `--local-signing` 跳过 Developer ID 自动查找，用 `--arch arm64|x86_64` 指定单架构，或用 `--universal` 同时打包 Apple 芯片与 Intel 版本。需要独立的开发试用包时，运行 `./build-app.sh release --variant dev`。

参阅[工程规范](AGENTS.md)和[维护者发版指南](Docs/Release.md)。

</details>

## 致谢

Seven 的应用更新使用 [Sparkle](https://sparkle-project.org/)，原生 Markdown 排版使用 [swift-cmark](https://github.com/swiftlang/swift-cmark)，可选离线英汉词典数据来自 [ECDICT](https://github.com/skywind3000/ECDICT)。

产品体验也受到 Bob、Easydict、Snipaste 等优秀 macOS 工具的启发。

社区友链：[LINUX DO](https://linux.do/)。

## 开源协议与反馈

Seven 采用 [MIT 协议](LICENSE)开源。欢迎在 [GitHub Issues](https://github.com/crismakes/Seven/issues) 反馈问题或建议，在 [Discussions](https://github.com/crismakes/Seven/discussions) 交流用法与自定义 AI 提示词；安全或隐私漏洞请按 [SECURITY.md](SECURITY.md) 私密提交。
