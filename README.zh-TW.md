<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>一款原生 macOS 選單列工具，整合 AI 翻譯、截圖標註與本機文字辨識。</strong>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<h3 align="center"><a href="https://github.com/crismakes/Seven/releases/latest">下載最新版本</a></h3>

<p align="center">Apple 簽名與公證 · 內建應用程式自動更新</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <strong>繁體中文</strong> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/ui-overview-dark.png" />
    <img src="Docs/assets/ui-overview.png" width="840" alt="Seven 功能總覽：多服務翻譯、翻譯歷史與收藏、OCR 原圖對照、截圖標註、捲動長截圖與翻譯服務設定。" />
  </picture>
</p>

## 為什麼選擇 Seven

閱讀外語文件、以外語回覆訊息、替截圖加上標註，都能用同一個選單列工具完成。Seven 採用 MIT 授權開源，並通過 Apple 公證。

## 核心功能

### 跨 App 翻譯與改寫

- **跨 App 劃詞與輸入翻譯** —— 在其他 App 選取文字後按下快捷鍵即可翻譯，也能以快捷鍵開啟輸入浮動視窗。目標語言可依第一、第二常用語言自動判斷，或手動指定。
- **截圖翻譯** —— 按下快捷鍵框選網頁圖片、影片字幕等無法直接選取的文字。Seven 先在本機辨識，再將文字送入翻譯視窗。
- **原圖翻譯** —— 可直接框選範圍，框選提示與截圖翻譯一致。也可從截圖工具列發起。圖片文字由本機 OCR 辨識，處理期間掃光在選區內由上往下掃過，短暫停頓後再掃。翻譯服務起始預設為翻譯清單首項。設定點兩下釘圖後，可點兩下空白處釘住目前顯示的圖片。
- **翻譯並替換** —— 在可編輯的輸入欄位選取文字後按下快捷鍵。Seven 核對原輸入欄與選取範圍後，將譯文直接寫回原處。例如在通訊軟體或郵件裡先用中文打草稿，再原地換成英文。
- **翻譯服務與朗讀** —— 支援 Apple 翻譯、有道、Google 及可下載的離線英漢詞典。也能填入自己的 API Key 串接 OpenAI、Claude、Gemini、DeepSeek 等串流服務或相容介面。原文與結果皆可複製及朗讀。 在「翻譯服務」中點選[免費模型指南](https://crismakes.github.io/Seven/free-models/?lang=zh-Hant)，可查看免費額度、試用及本機模型的連接方式。
  Google 翻譯自動重試後仍顯示存取限制時，請切換網路節點後再試。
- **自訂 AI 提示詞** —— 在翻譯視窗中摘要、改寫或整理重點。結果支援原生 Markdown 排版，程式碼區塊可一鍵複製。
- **歷史記錄與收藏** —— 依原文或譯文搜尋多服務記錄，將常用結果另存收藏，並可將目前集合匯出為 JSON 或 Markdown。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="380" alt="劃詞翻譯示範" /><br />
      <sub><b>劃詞翻譯</b> —— 在任意 App 選取文字，按下快捷鍵即時翻譯</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="380" alt="截圖翻譯示範" /><br />
      <sub><b>截圖翻譯</b> —— 框選圖片或圖表中的文字，本機辨識並翻譯</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="Docs/assets/demo-translate-replace.gif" width="680" alt="翻譯並替換示範" /><br />
  <sub><b>翻譯並替換</b> —— 在聊天或輸入欄位以母語起草，一鍵原地替換為譯文</sub>
</p>

### 截圖、標註與釘圖

- **區域、視窗與智慧選取** —— 凍結螢幕後拖曳選取區域或點選視窗，亦可組合多個視窗、恢復上次選區或複製 HEX 色碼。開啟智慧選取後可直接選取視窗內的控制項。
- **無損標註** —— 加入箭頭、形狀、編號標記、文字、馬賽克或聚光燈高亮。支援復原與重做，可依原始解析度匯出 PNG/JPG，或透過 macOS 分享選單傳送。例如用箭頭標出網頁上需要同事調整的按鈕。
- **捲動長截圖** —— 向上或向下捲動時即時拼接並預覽。完成後可繼續標註、複製、儲存、分享、釘圖或擷取文字。
- **懸浮釘圖** —— 將截圖、剪貼簿圖片或文字固定在其他視窗上方。可調整縮放與不透明度，也能直接就地重新標註。做設計時可釘住參考圖，邊做邊對照。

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
</table>

### 在本機擷取文字

- **本機 OCR 與智慧排版** —— 透過 Apple Vision 在 Mac 本機辨識文字。辨識後可直接在原圖上選取文字，於側邊欄位編輯、重排段落、翻譯或匯出 TXT。想引用掃描檔中的一段話，可先對照原圖校對再複製到筆記。
- **靜默 OCR 與圖片匯入** —— 將辨識結果直接複製到剪貼簿，或透過 Finder「打開方式」、拖放與剪貼簿匯入圖片；亦可直接開啟本機圖片進行標註。

<p align="center">
  <img src="Docs/assets/demo-ocr.gif" width="680" alt="本機 OCR 擷取文字示範" /><br />
  <sub><b>本機 OCR</b> —— 框選任意區域擷取文字，支援原圖對照、智慧排版與送譯</sub>
</p>

### 依個人習慣自訂

- 在設定中調整常用語言、翻譯服務順序、全域快捷鍵與截圖工具列。翻譯視窗可跟隨游標、記住位置，或保持釘選。
- 支援系統外觀、淺色與深色主題、減少動態效果，以及六種介面語言（英文、簡體中文、繁體中文、日文、韓文、西班牙文）。

<p align="center">
  <img src="Docs/assets/demo-settings.gif" width="680" alt="設定與自訂示範" /><br />
  <sub><b>設定與主題</b> —— 自由調整快捷鍵、翻譯與 OCR 服務、工具列及外觀主題</sub>
</p>

## 下載

支援 **macOS 14.0（Sonoma）以上版本**，相容 Apple 晶片與 Intel Mac。

**使用 Homebrew 安裝：**

```sh
brew install --cask crismakes/tap/seven
```

**或直接下載安裝檔：**

1. 在 **Assets** 下載並開啟 `.dmg`，或下載並解壓縮 `.zip`。[GitHub 最新版本](https://github.com/crismakes/Seven/releases/latest)
2. 將 **Seven** 拖曳至 **Applications（應用程式）**，再從應用程式資料夾開啟。

Seven 會自動檢查更新。你也可以在「設定 → 關於」手動檢查，或開啟「自動下載並安裝」。已簽名並公證的版本列於[更新來源](appcast.xml)。

跨 App 劃詞、「翻譯並替換」與可選的智慧選取需要**輔助使用**權限；截圖、長截圖、截圖翻譯與螢幕 OCR 需要**螢幕錄影**權限。

<details>
<summary>預設快捷鍵</summary>

| 功能 | 預設快捷鍵 |
|---|---|
| 劃詞翻譯 | `⌥D` |
| 輸入翻譯 | `⌥A` |
| 截圖翻譯 | `⌥S` |
| 翻譯並替換 | `⌃⌥T` |
| 區域截圖 | `⌃⌥S` |
| 框選 OCR | `⌃⌥O` |
| 其他截圖、圖片、OCR 與釘圖動作 | 預設未指定 |

</details>

## 隱私

- **零遙測** —— Seven 不蒐集任何使用統計資料。
- **憑證留在本機** —— API Key 依服務實例儲存在本機檔案（目錄權限 `0700`，檔案權限 `0600`），匯出內容與記錄檔均不包含金鑰。
- **本機 OCR** —— Apple Vision 於裝置本機辨識文字。使用線上翻譯時，文本會傳送至你所選的服務。若本機語種判斷不確定，所選的線上偵測服務（預設為有道）最多可能收到 500 字元的翻譯輸入，亦可在設定中改為僅使用本機辨識。語音合成預設使用有道，僅在你主動點擊朗讀時發出請求。
- **技術診斷** —— 正式發行版隱藏診斷介面。開發版記錄檔僅保存技術事件、耗時、像素尺寸等指標，不記錄原文、譯文、剪貼簿或 OCR 內容、影像、視窗標題與憑證。

## 從原始碼建置

<details>
<summary>建置、測試與封裝 Seven</summary>

從原始碼建置與封裝需使用 **Xcode 26 或更新版本**。套件宣告的 Swift 工具版本為 5.9，鎖定的 Markdown 相依套件實際需要 **Swift 6.2 或更新版本**（已內含於 Xcode 26）。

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

SwiftPM 會在首次建置時抓取鎖定的相依套件。封裝腳本優先使用 `SEVEN_SIGN_IDENTITY` 指定的憑證名稱或 SHA-1 指紋，其次搜尋鑰匙圈中的 Developer ID Application，最後回退至本機開發簽名。可加上 `--local-signing` 略過 Developer ID 自動偵測，或使用 `--universal` 同時封裝 Apple 晶片與 Intel 通用版；若需獨立的開發試用包，請執行 `./build-app.sh release --variant dev`。

詳見[工程規範](AGENTS.md)與[維護者發版指南（簡體中文）](Docs/Release.md)。

</details>

## 致謝

Seven 的應用程式更新採用 [Sparkle](https://sparkle-project.org/)，原生 Markdown 排版採用 [swift-markdown](https://github.com/swiftlang/swift-markdown)，可選的離線英漢詞典資料來自 [ECDICT](https://github.com/skywind3000/ECDICT)。

產品工作流程亦受到 Bob、Easydict、Snipaste 等優秀 macOS 工具的啟發。

社群連結：[LINUX DO](https://linux.do/)。

## 授權與回饋

Seven 採用 [MIT 授權](LICENSE)開源。歡迎在 [GitHub Issues](https://github.com/crismakes/Seven/issues) 回報問題或提出建議，在 [Discussions](https://github.com/crismakes/Seven/discussions) 分享自訂 AI 提示詞與交流用法；安全或隱私弱點請依 [SECURITY.md](SECURITY.md) 私密回報。
