<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>一款免費開源的原生 macOS 選單列工具（安裝包僅 ~3.3 MB），整合截圖、錄影、離線 OCR、剪貼簿暫存架與 AI 翻譯。</strong>
</p>

<p align="center">
  <a href="https://appseven.top">官方網站</a> ·
  <a href="https://github.com/crismakes/Seven/releases/latest">下載最新版本</a> ·
  <a href="https://github.com/crismakes/Seven/issues">回報問題 / 提建議</a>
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
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <strong>繁體中文</strong> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

### 一款輕量原生 App，替代 4–5 個選單列工具

| 日常場景 | 常見同類 Mac 工具 | Seven（免費 · MIT 開源） |
| --- | --- | --- |
| 截圖、捲動長截圖與 MP4 / GIF 錄影 | CleanShot X / Shottr / Snipaste / Kap / Xnip | 內建 —— 60fps 捲動長截圖、無損標註、錄影中標註並匯出 MP4 / GIF |
| 剪貼簿歷史與螢幕邊緣暫存架 | Paste / Maccy / PastePal / Yoink / Dropover | 內建 —— 僅存本機的剪貼簿歷史 + 標準卡片 / 晾衣架式邊緣暫存架 |
| 本機離線 OCR | TextSniper / OwlOCR / TRex / NormCap | 內建 —— 採用 Apple Vision 離線辨識，自動多欄排版與 QR Code 辨識 |
| 跨 App 翻譯與原圖翻譯 | DeepL / PopClip / Mate Translate / Easydict / Pot | 內建 —— 免 API Key 開箱即用（Apple / Google / 有道與離線詞典），另可自備 Key 接 OpenAI / Claude / Gemini / DeepSeek |
| 螢幕內容 → AI Agent 交付 | 手動打碼、儲存再切視窗貼上 | **本機離線自動打碼敏感憑證／電子郵件 + 工具列一鍵快捷貼上至 Claude、Cursor 或終端機** |

## 設計理念

Seven 把日常高頻銜接的螢幕工作流程——翻譯、截圖、標註、錄影、釘圖、剪貼簿、OCR——放進一個**輕量、簡潔、克制**的原生 macOS 工具中。我們的方向不是把功能越做越複雜，而是把最重要的事做得**更簡潔、更順手**。

在 AI 越來越強大的時代，許多重型複雜的功能其實並不需要。Seven 專注做好螢幕資訊的擷取與整理，讓你更輕鬆地把文字、截圖或影片遞交給**其他應用程式或你的 AI Agent**，用完即走，不打擾你的專注。

## 核心功能

### 跨 App 翻譯與改寫

- **劃詞、輸入與截圖翻譯** —— 在任意 App 選取文字，按快速鍵或使用選用的滑鼠劃詞即可翻譯；也可叫出輸入框或框選圖片與字幕，自動在第一、第二語言間切換。
- **原圖翻譯** —— 把譯文原位回填到圖片中，可與原圖對照，拷貝、儲存或繼續編輯。
- **翻譯並替換** —— 在聊天欄或編輯器裡用母語起草，一鍵原地替換為譯文。
- **多服務、AI 提示詞與歷史收藏** —— 內建 Apple 翻譯、有道、Google 與離線英漢詞典，可串接 OpenAI、Claude、Gemini、DeepSeek 等介面，支援自訂提示詞、朗讀與歷史收藏。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="400" alt="劃詞翻譯示範" /><br />
      <sub><b>劃詞翻譯</b> —— 在任意 App 選取文字，按下快捷鍵即時翻譯</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="400" alt="截圖翻譯示範" /><br />
      <sub><b>截圖翻譯</b> —— 框選圖片或字幕中的文字，本機辨識並翻譯</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-image-translation.gif" width="400" alt="原圖翻譯示範" /><br />
      <sub><b>原圖翻譯</b> —— 框選圖片原地回填譯文，支援原圖／譯圖切換與匯出</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-translate-replace.gif" width="400" alt="翻譯並替換示範" /><br />
      <sub><b>翻譯並替換</b> —— 在聊天或輸入欄位以母語起草，一鍵原地替換為譯文</sub>
    </td>
  </tr>
</table>

### 截圖、標註與釘圖

- **區域、視窗與智慧選取** —— 凍結螢幕後拖選區域、點選視窗或自動辨識控制項，也能取色拷貝 HEX。
- **無損標註** —— 箭頭、形狀、編號、文字、馬賽克與聚焦標示，以原解析度輸出 PNG / JPG 或透過系統分享。
- **捲動長截圖** —— 邊捲動邊拼接預覽，最高 60,000 像素，可直接輸出或進入編輯器繼續標註。
- **輕量錄影** —— 框選區域錄製 MP4 或 GIF，錄影中可標註、暫停，結束後裁剪預覽，一鍵拷貝、儲存或送達其他 App。
- **懸浮釘圖** —— 把截圖、剪貼簿圖片或文字釘在螢幕最上層，可縮放、調整透明度並重新標註。
- **一鍵送達最近使用的 App** —— 工具列顯示你加入的常用 App，按一下就把截圖或錄影送過去並嘗試貼上。[進一步瞭解](https://appseven.top/features/#quick-paste)
- **一鍵打碼** —— 在本機辨識憑證、電子郵件與電話號碼並自動打碼，可逐塊調整，或按 ⌘Z 復原整批。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-annotate.gif" width="400" alt="截圖標註示範" /><br />
      <sub><b>截圖與標註</b> —— 自由框選、無損標註並一鍵匯出或複製</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-scrolling-capture.gif" width="400" alt="捲動長截圖示範" /><br />
      <sub><b>捲動長截圖</b> —— 流暢 60fps 擷取與即時預覽，輕鬆拼接長頁面</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="快捷貼上示範" /><br />
      <sub><b>快捷貼上</b> —— 按一下工具列上的最近使用 App 圖示，一鍵複製並貼上截圖到目標應用程式</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="錄影示範" /><br />
      <sub><b>輕量錄影</b> —— 框選區域錄製，錄製中標註，結束後裁剪並拷貝或儲存為 MP4 / GIF</sub>
    </td>
  </tr>
</table>

### 暫存架與剪貼簿管理

- **剪貼簿歷史** —— 開啟後自動收錄拷貝的文字、連結、圖片和檔案，與截圖、錄影放在一起。
- **列表與搜尋** —— 放進自己的列表，或用智慧型列表按條件自動歸類，隨時搜尋找回。
- **隨手取用** —— 從螢幕邊緣或用快速鍵叫出，按一下拷貝、拖出使用，也可多選、預覽；截圖還能按右鍵進行 OCR 與翻譯。
- **兩種樣式** —— 可選標準卡片，或把內容夾在繩上的晾衣架。

<p align="center">
  <img src="Docs/assets/demo-screenshot-history.gif" width="800" alt="暫存架與剪貼簿管理示範" /><br />
  <sub><b>暫存架</b> —— 從螢幕邊緣叫出拷貝過的內容與截圖，多選拖出、按列表檢視，也可換成晾衣架樣式</sub>
</p>

### 本機 OCR 與個人化設定

- **本機 OCR 與智慧排版** —— Apple Vision 離線辨識，不連網也能用。可在原圖上直接選取文字，依分欄自動排版，結果一鍵送去翻譯；也可以靜默辨識直接拷貝、辨識 QR Code，或從 Finder、拖放和剪貼簿匯入圖片。
- **AI 視覺辨識（選用）** —— 本機辨識不理想時，可串接視覺模型重新辨識；只有你切換到 AI 來源或重新辨識時，才會把目前的圖片傳給所選服務。
- **外觀主題與其他自訂** —— 淺色和深色可分別選用內建主題，選單列圖示有四款可選，也可以隱藏。快速鍵、翻譯與 OCR 服務順序、截圖工具列按鈕和選單列中顯示的指令都能自己決定，介面支援六種語言。
- **設定匯入與匯出** —— 可用 JSON 檔案備份或移轉設定、快速鍵、翻譯和 OCR 服務設定，並可選擇包含 API Key。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-ocr.gif" width="400" alt="本機 OCR 擷取文字示範" /><br />
      <sub><b>本機 OCR</b> —— 框選任意區域擷取文字，支援原圖對照、智慧排版與送譯</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-settings.gif" width="400" alt="設定與自訂示範" /><br />
      <sub><b>設定與主題</b> —— 自由調整快捷鍵、翻譯與 OCR 服務、工具列及外觀主題</sub>
    </td>
  </tr>
</table>

## URL Scheme 與外部整合

| URL | 動作 |
| --- | --- |
| `seven://translate` | 輸入翻譯（可附帶 `text`、`from`、`to` 直接翻譯傳入文字） |
| `seven://translate-selection` | 劃詞翻譯 |
| `seven://translate-screenshot` | 截圖翻譯 |
| `seven://ocr` | 框選 OCR |
| `seven://screenshot` | 區域截圖 |
| `seven://long-screenshot` | 長截圖 |
| `seven://pin-clipboard` | 從剪貼簿釘圖 |
| `seven://settings` | 開啟設定 |

`text` 需以 UTF-8 百分比編碼；`from`、`to` 可省略，填 `en`、`zh-Hans`、`ja` 等語言代碼或 `auto`，省略時沿用目前設定。

- **PopClip** — 選取下方 4 行片段（或下載 [Seven.popcliptxt](Tools/Seven.popcliptxt)），在 PopClip 中安裝擴充功能。

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — 新增 Quicklink，填入 `seven://ocr` 或 `seven://translate?text={argument name="Text"}`。
- **捷徑** — 加入「打開 URL」動作並填入上表中的任一 `seven://` 連結即可呼叫。

範例：

```sh
open 'seven://translate?text=Hello%20Seven&from=en&to=ja'
```

## 下載

支援 **macOS 14.0（Sonoma）以上版本**，相容 Apple 晶片與 Intel Mac。

**使用 Homebrew 安裝：**

```sh
brew install --cask crismakes/tap/seven
```

**或直接下載安裝檔：**

1. 在 **Assets** 下載並開啟 `.dmg`，或下載並解壓縮 `.zip`。[GitHub 最新版本](https://github.com/crismakes/Seven/releases/latest)
2. 將 **Seven** 拖曳至 **Applications（應用程式）**，再從應用程式資料夾開啟。

Seven 會自動檢查更新，也可以在「設定 → 關於」手動檢查。更新來源：[Apple 晶片](appcast-arm64.xml)、[Intel](appcast-x86_64.xml)、[舊版通用](appcast.xml)。

首次開啟時依引導授予權限即可：劃詞、翻譯並替換與智慧選取需要**輔助使用**權限，截圖、錄影和截圖 OCR 需要**螢幕錄影**權限。

## 隱私

- **當機與診斷資訊不自動上傳** —— Seven 沒有當機回報。遇到問題時可在「設定 → 關於」匯出診斷包，其中不含原文、譯文、截圖、API Key 等內容，是否傳送由你決定。
- **憑證留在本機** —— API Key 儲存在只有你能讀取的本機檔案中，不會出現在匯出內容和記錄裡。
- **剪貼簿收錄由你開啟** —— 預設關閉，收錄的內容只存在本機；自動收錄會略過密碼欄位，也可排除指定的 App。
- **本機 OCR 與按需連線** —— 文字辨識預設在本機完成。使用線上翻譯、朗讀或你選擇的 AI 視覺服務時，相應內容才會傳給所選服務；語言難以判斷時，最多 500 個字元可能傳給連線偵測服務，也可在設定中改為僅本機辨識。
- **技術診斷** —— 本機記錄只保存耗時、尺寸等技術指標，不含你的內容，只在你匯出診斷包時離開本機。

## 從原始碼建置

<details>
<summary>建置、測試與封裝 Seven</summary>

從原始碼建置與封裝需使用 **Xcode 26 或更新版本**，套件宣告的 Swift 工具版本為 5.9。

```sh
git clone https://github.com/crismakes/Seven.git
cd Seven

swift build
swift test

# 若沒有 Developer ID Application 簽名身分，先執行一次
./setup-local-signing.sh

./build-app.sh release
open Seven.app
```

SwiftPM 會在首次建置時抓取鎖定的相依套件。封裝腳本優先使用 `SEVEN_SIGN_IDENTITY` 指定的憑證名稱或 SHA-1 指紋，其次搜尋鑰匙圈中的 Developer ID Application，最後回退至本機開發簽名。可加上 `--local-signing` 略過 Developer ID 自動偵測、使用 `--arch arm64|x86_64` 指定單一架構，或使用 `--universal` 同時封裝 Apple 晶片與 Intel 通用版；若需獨立的開發試用包，請執行 `./build-app.sh release --variant dev`。

詳見[工程規範](AGENTS.md)與[維護者發版指南（簡體中文）](Docs/Release.md)。

</details>

## 致謝

Seven 的應用程式更新採用 [Sparkle](https://sparkle-project.org/)，原生 Markdown 排版採用 [swift-cmark](https://github.com/swiftlang/swift-cmark)，可選的離線英漢詞典資料來自 [ECDICT](https://github.com/skywind3000/ECDICT)。

產品工作流程亦受到 Bob、Easydict、Snipaste 等優秀 macOS 工具的啟發。

社群連結：[LINUX DO](https://linux.do/)。

## 授權與回饋

Seven 採用 [MIT 授權](LICENSE)開源。歡迎在 [GitHub Issues](https://github.com/crismakes/Seven/issues) 回報問題或提出建議，在 [Discussions](https://github.com/crismakes/Seven/discussions) 分享自訂 AI 提示詞與交流用法；安全或隱私弱點請依 [SECURITY.md](SECURITY.md) 私密回報。
