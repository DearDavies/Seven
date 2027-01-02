<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>一个免费开源的原生 macOS 菜单栏工具（安装包仅 ~3.3 MB），集截图、录屏、离线 OCR、剪贴板暂存架与 AI 翻译于一身。</strong>
</p>

<p align="center">
  <a href="https://appseven.top">官方网站</a> ·
  <a href="https://github.com/crismakes/Seven/releases/latest">下载最新版本</a> ·
  <a href="https://github.com/crismakes/Seven/issues">反馈问题 / 提建议</a>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

### 一个轻量原生应用，替代 4–5 个菜单栏工具

| 日常场景 | 常见同类 Mac 工具 | Seven（免费 · MIT 开源） |
| --- | --- | --- |
| 截图、滚动长截图与录屏 | CleanShot X / iShot / Snipaste / Shottr / PixPin / Xnip | 内置 —— 60fps 滚动长截图、无损标注、录中标注并导出 MP4 / GIF |
| 剪贴板历史与边缘暂存架 | Paste / PasteNow / Maccy / EcoPaste / Yoink / Dropover | 内置 —— 仅存本机的剪贴板历史 + 标准卡片 / 晾衣架式边缘暂存架 |
| 本机离线 OCR | TextSniper / OwlOCR / TRex / NormCap | 内置 —— 基于 Apple Vision 离线识字，自动多栏排版与二维码识别 |
| 划词、截图与原图翻译 | Bob / Easydict / Pot / DeepL / 欧路词典 / PopClip | 内置 —— 免 API Key 开箱即用（Apple / Google / 有道与离线词典），也支持自带 Key 接 OpenAI / Claude / Gemini / DeepSeek |
| 屏幕内容 → AI Agent | 手动打码、保存再切窗口粘贴 | **本机离线自动打码敏感凭据/邮箱 + 工具栏一键 Quick Paste 贴进 Claude / Cursor / 终端** |

## 设计理念

Seven 把日常高频衔接的屏幕工作流——翻译、截图、标注、录屏、钉图、剪贴板、OCR——放进一个**轻量、简洁、克制**的原生 macOS 工具中。我们的方向不是把功能越做越复杂，而是把最重要的事做得**更简洁、更顺手**。

在 AI 越来越强大的时代，许多重型复杂的功能其实并不需要。Seven 专注做好屏幕信息的采集与整理，让你更轻松地把文字、截图或视频递交给**其他应用或你的 AI Agent**，用完即走，不打扰你的专注。

## 核心功能

### 跨应用翻译与改写

- **划词、输入与截图翻译** —— 在任意应用选中文字，按快捷键或使用可选的鼠标划词即可翻译；也可呼出输入框或框选图片与字幕，自动在第一、第二语言间切换。
- **原图翻译** —— 把译文原位回填到图片中，可与原图对照，复制、保存或继续编辑。
- **翻译并替换** —— 在聊天框或编辑器里用母语起草，一键原地替换为译文。
- **多服务、AI 提示词与历史收藏** —— 内置 Apple 翻译、有道、Google 与离线英汉词典，可接入 OpenAI、Claude、Gemini、DeepSeek 等接口，支持自定义提示词、朗读与历史收藏。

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

- **区域、整窗与智能选区** —— 冻结屏幕后拖选区域、点选窗口或自动识别控件，也能取色复制 HEX。
- **无损标注** —— 箭头、形状、序号、文字、马赛克与聚焦高亮，按原分辨率导出 PNG / JPG 或系统分享。
- **滚动长截图** —— 边滚动边拼接预览，最高 60,000 像素，可直接输出或进入编辑器继续标注。
- **轻量录屏** —— 框选区域录制 MP4 或 GIF，录中可标注、暂停，结束后裁剪预览，一键复制、保存或送达其他 App。
- **悬浮钉图** —— 把截图、剪贴板图片或文字钉在屏幕最前，可缩放、调透明度并重新标注。
- **一键送达最近活跃的 App** —— 工具条显示你添加的常用 App，点一下就把截图或录屏送过去并尝试粘贴。[进一步了解](https://appseven.top/features/#quick-paste)
- **一键打码** —— 在本机识别凭据、邮箱与电话号码并自动打码，可逐块调整，或按 ⌘Z 撤销整批。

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
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="快捷粘贴演示" /><br />
      <sub><b>快捷粘贴</b> —— 点击工具条上的最近活跃 App 图标，一键复制并粘贴截图到目标应用</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="录屏演示" /><br />
      <sub><b>轻量录屏</b> —— 框选区域录制，录中标注，结束后裁剪并复制或保存为 MP4 / GIF</sub>
    </td>
  </tr>
</table>

### 暂存架与剪贴板管理

- **剪贴板历史** —— 开启后自动收录复制的文字、链接、图片和文件，与截图、录屏放在一起。
- **列表与搜索** —— 放进自己的列表，或用智能列表按条件自动归类，随时搜索找回。
- **随手取用** —— 从屏幕边缘或用快捷键唤出，单击复制、拖出使用，也可多选、预览；截图还能右键 OCR 与翻译。
- **两种样式** —— 可选标准卡片，或把内容夹在绳上的晾衣架。

<p align="center">
  <img src="Docs/assets/demo-screenshot-history.gif" width="800" alt="暂存架与剪贴板管理演示" /><br />
  <sub><b>暂存架</b> —— 从屏幕边缘唤出复制过的内容与截图，多选拖出、按列表查看，也可换成晾衣架样式</sub>
</p>

### 本机 OCR 与个性化设置

- **本机 OCR 与智能排版** —— Apple Vision 离线识别，不联网也能用。可在原图上直接划选文字，按分栏自动排版，结果一键送去翻译；也可以静默识别直接复制、识别二维码，或从访达、拖放和剪贴板导入图片。
- **AI 视觉识别（可选）** —— 本机识别不理想时，可接入视觉模型重新识别；只有你切换到 AI 来源或重新识别时，才会把当前图片发给所选服务。
- **主题外观与其他自定义** —— 浅色和深色可分别选用内置主题，菜单栏图标有四款可选，也可以隐藏。快捷键、翻译与 OCR 服务顺序、截图工具条按钮和菜单栏里显示的命令都能自己定，界面支持六种语言。
- **配置导入与导出** —— 可用 JSON 文件备份或迁移设置、快捷键、翻译和 OCR 服务配置，并可选择包含 API Key。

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

`text` 需做 UTF-8 百分号编码；`from`、`to` 可选，填 `en`、`zh-Hans`、`ja` 等语言代码或 `auto`，省略时沿用当前设置。

- **PopClip** — 选中下方 4 行片段（或下载 [Seven.popcliptxt](Tools/Seven.popcliptxt)），在 PopClip 中安装扩展。

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — 新建 Quicklink，填入 `seven://ocr` 或 `seven://translate?text={argument name="Text"}`。
- **快捷指令** — 添加「打开 URL」操作并填入上表中的任意 `seven://` 链接即可调用。

示例：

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

Seven 会自动检查更新，也可以在「设置 → 关于」手动检查。更新源：[Apple 芯片](appcast-arm64.xml)、[Intel](appcast-x86_64.xml)、[旧版通用](appcast.xml)。

首次打开时按引导授予权限即可：划词、翻译并替换和智能选区需要**辅助功能**权限，截图、录屏和截图 OCR 需要**屏幕录制**权限。

## 隐私

- **不自动上传诊断信息** —— Seven 没有崩溃上报。遇到问题时可在「设置 → 关于」导出诊断包，其中不含原文、译文、截图、API Key 等内容，是否发送由你决定。
- **凭据留在本机** —— API Key 保存在仅你可读的本地文件中，不会出现在导出内容和日志里。
- **剪贴板收录由你开启** —— 默认关闭，收录的内容只存在本机；自动收录会跳过密码框，也可排除指定应用。
- **本机 OCR 与按需联网** —— 文字识别默认在本机完成。使用在线翻译、朗读或你选择的 AI 视觉服务时，相应内容才会发给所选服务；语种难以判断时，最多 500 个字符可能发给联网检测服务，也可在设置中改为仅本机识别。
- **技术诊断** —— 本机日志只记录耗时、尺寸等技术指标，不含你的内容，只在你导出诊断包时离开本机。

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
