<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>原生 macOS 選單列效率工具，整合 AI 翻譯、截圖標註與本機 OCR。</strong>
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

<p align="center">Apple 簽名與公證 · 內建應用程式自動更新 · MIT 開源</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <strong>繁體中文</strong> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

## 設計理念

Seven 把日常高頻銜接的螢幕工作流程——翻譯、截圖、標註、錄影、釘圖、OCR——放進一個**輕量、簡潔、克制**的原生 macOS 工具中。我們的方向不是把功能越做越複雜，而是把最重要的事做得**更簡潔、更順手**。

在 AI 越來越強大的時代，許多重型複雜的功能其實並不需要。Seven 專注做好螢幕資訊的擷取與整理，讓你更輕鬆地把文字、截圖或影片遞交給**其他應用程式或你的 AI Agent**，用完即走，不打擾你的專注。

## 核心功能

### 跨 App 翻譯與改寫

- **劃詞、輸入與截圖翻譯** —— 在任意 App 選取文字，透過快捷鍵或可選的滑鼠劃詞（劃詞後顯示翻譯圖示，支援點擊或懸停觸發、相容更多 App 與停用 App）快速翻譯，也可呼出輸入浮動視窗，或框選圖片與影片字幕翻譯，自動依第一、第二語言切換目標語。滑鼠劃詞的「相容更多 App」預設關閉。開啟後若無法直接讀取所選文字，會嘗試複製取詞，可能影響剪貼簿內容，所選文字也可能被剪貼簿歷史工具記錄。在「滑鼠劃詞 → 停用 App」中，按「＋」加入 App，選取後按「−」恢復該 App 的翻譯圖示。
- **原圖翻譯** —— 直接框選或從截圖工具列發起，將譯文原位回填到圖片中；支援原圖與譯圖切換，以及複製、儲存或繼續編輯。
- **翻譯並替換** —— 在聊天欄或編輯器選取文字後原地替換為譯文，以母語起草、一鍵送出外語。
- **多服務、AI 提示詞與歷史收藏** —— 內建 Apple 翻譯、有道、Google 與可下載的離線英漢詞典，支援串接 OpenAI、Claude、Gemini、DeepSeek 等相容介面，支援自訂提示詞、Markdown 排版、朗讀及匯出歷史與收藏。在「翻譯設定 → 歷史記錄與收藏」可選擇是否儲存歷史記錄。開啟後可設定保留上限，關閉後仍可查看既有記錄與收藏。可在翻譯設定中為「打開歷史記錄」設定快速鍵，也可從選單列選擇「歷史記錄」。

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

- **區域、視窗與智慧選取** —— 凍結螢幕後拖曳選取區域、點選視窗或智慧辨識控制項，支援組合多個視窗、恢復上次選區與複製 HEX 色碼。可在「截圖設定 → 操作與顯示」設定按兩下選取範圍內未標註區域時的動作、提示音、十字輔助線、放大鏡和陰影。在「截圖工具列」中，快速鍵右側的「顯示」控制對應按鈕是否可見。框選時會自動顯示快速鍵提示，指標靠近或選取範圍重疊時自動隱藏。
- **無損標註** —— 加入箭頭、形狀、編號標記、文字、馬賽克與聚光燈高亮，支援復原重做、依原始解析度並保留顯示器色彩匯出 PNG/JPG 及 macOS 系統分享（「拷貝」會複製一張原尺寸 PNG）。 長截圖編輯器支援捲動檢視。 超出選取範圍的標註在編輯與匯出時皆會裁切。
- **捲動長截圖** —— 向上或向下捲動時即時拼接並預覽，顯示目前拼接影像的像素尺寸，最高可拼接 60,000 像素。預覽框在選區右側時從選區頂邊向下增高，選區較高時可與選區等高。點「複製」「儲存」或 App 圖示會直接輸出，不經過編輯器；也可以進入編輯器繼續標註、釘圖或擷取文字。
- **輕量錄影** —— 可從截圖工具列進入錄影，或透過選單列或快速鍵的「區域錄影」框選範圍。在「錄影設定 → 儲存與匯出」中設定儲存位置、MP4 畫質與影格率、GIF 畫質。錄影範圍最小為 100 × 100 pt，過小的選區會在錄影前自動擴大。可拖曳微調選區並選擇 MP4（15/24/30/60 fps）或稀疏編碼 GIF，支援系統聲音與指定麥克風單軌混音、錄中暫停／繼續、自動淡出即時標註、點擊波紋與可選防密碼外洩快速鍵提示。開啟點擊波紋並錄製滑鼠指標時，影片中的指標會在按下時縮小，放開時輕微回彈。按一下勾號或再按一次錄影快速鍵即可完成並複製，也可直接儲存。開啟「錄製成功提示音」後，複製或儲存成功時會播放獨立的 macOS 系統音效。MP4 不限時。GIF 影格率依畫質自動調整，最多錄製 60 秒，最後 10 秒顯示倒數計時，時間到即自動停止並開啟編輯視窗。按一下剪刀圖示開啟預覽，右上角顯示目前畫質下的匯出像素尺寸。播放鍵與修剪列共用底板，檔案大小顯示在所選片段長度的右側。片段長度四捨五入至整秒，不足一秒時顯示「< 1秒」，不影響修剪精度。預覽支援 0.5× 到 2× 播放，不影響匯出速度。畫質只在設定頁選擇，錄影時生效，預覽左下角僅顯示格式與畫質。處理超過 400 毫秒時顯示「正在處理…」，期間仍可播放、修剪或關閉。準備完成後可使用系統分享（AirDrop），也可複製、儲存或快速傳送至最近使用的 App。
- **懸浮釘圖** —— 將截圖、剪貼簿圖片或純文字固定在其他視窗上方，支援縮放、不透明度調整與原位重新標註。拖曳任一邊緣或角落即可等比例縮放釘圖。從截圖編輯器釘圖時保持靜音。在「釘圖 → 操作與顯示」可設定滾輪操作、文字選取與複製及懸浮陰影。
- **暫存架** —— 一般截圖和長截圖成功複製、儲存或釘圖後，錄影（MP4 或 GIF）成功複製、快捷貼上或儲存後，成品預設存於本機。從選單列或螢幕頂邊、左右邊打開「暫存架」。卡片顯示截圖時間和像素尺寸。按一下卡片即可複製並收起，拖出可匯出 PNG，按卡片左上角的圓圈或 ⌘ 按一下可多選，再一起拖出或刪除，按右鍵可 OCR、原圖翻譯，或在 Finder 中顯示。錄影卡片標出格式和時長，按一下即複製檔案。在「設定 → 暫存架」可以關閉暫存架、選擇從哪條螢幕邊緣打開、在「容量」中設定截圖上限和錄影上限，或清空記錄。
- **一鍵送達最近使用的 App** —— 在「設定 → 截圖與錄影 → 快捷貼上」啟用功能。按「＋」選擇正在執行的應用程式，或按「其他應用程式…」從本機複選。選取後按「−」移除。工具列依最近使用順序，最多顯示三個正在執行的目標。按一下圖像，Seven 會複製截圖或錄影檔案，切換到該應用程式並嘗試貼上。沒有輔助使用權限時可手動按 ⌘V。[進一步瞭解](https://appseven.top/features/#quick-paste)
- **一鍵打碼** —— 在一般截圖、捲動長截圖成品或釘圖編輯的馬賽克選項中主動執行。Seven 在本機辨識常見憑證、電子郵件地址與電話號碼，套用目前的像素化或模糊樣式，可逐塊調整或刪除，也可按 ⌘Z 復原整批。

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
      <img src="Docs/assets/demo-screenshot-history.gif" width="400" alt="暫存架示範" /><br />
      <sub><b>暫存架</b> —— 從螢幕邊緣喚出最近截圖，支援單擊複製、拖出匯出、多選與右鍵 OCR／翻譯</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="快捷貼上示範" /><br />
      <sub><b>快捷貼上</b> —— 按一下工具列上的最近使用 App 圖示，一鍵複製並貼上截圖到目標應用程式</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="錄影示範" /><br />
      <sub><b>輕量錄影</b> —— 框選區域錄製，錄製中標註，結束後裁剪並拷貝或儲存為 MP4 / GIF</sub>
    </td>
  </tr>
</table>

### 本機 OCR 與個人化設定

- **本機 OCR 與智慧排版** —— Apple Vision 離線辨識文字，支援原圖直接選取、智慧分欄排版、靜默複製到剪貼簿，以及透過 Finder、拖放或剪貼簿匯入圖片。 可在 OCR 設定關閉自動辨識 QR Code、自動複製結果或原圖文字選取。 截圖可包含 OCR 視窗。啟動獨立 OCR 或開啟本機圖片進行編輯時，已釘住的 OCR 視窗會繼續顯示。在「辨識與結果」可設定靜默 OCR 成功提示音，在「OCR → 服務」的本機 OCR 中選擇辨識語言。
- **AI 視覺辨識（選用）** —— 初次辨識與靜默 OCR 始終使用本機 Vision；也可在設定中串接視覺模型服務，僅在你主動切換來源或重新辨識時將目前圖片傳送至所選端點。
- **外觀主題與自訂** —— 自由調整快捷鍵、翻譯與 OCR 服務順序、截圖工具列與六種介面語言；淺色／深色可分別選用內建主題，設定視窗保留 macOS 原生外觀，自有彈出視窗的主要按鈕也沿用主題強調色；可在基礎設定選擇四款選單列圖示之一或隱藏圖示。在翻譯、截圖、錄影和 OCR 的快速鍵設定中，可於「選單列」欄勾選要顯示的指令，取消勾選不影響快速鍵。翻譯視窗可在滑鼠所在螢幕置中開啟。截圖與錄影可分別設定儲存位置與完成提示音。在「翻譯設定 → 自動目標語言」選擇辨識方式、第一語言與第二語言。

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

請將 `text` 以 UTF-8 百分比編碼，解碼後最多 20,000 位元組。`from` 與 `to` 可省略，接受 `en`、`zh-Hans`、`zh-Hant`、`ja` 等支援的語言代碼，也可以用 `auto`。省略任一項即沿用對應的目前語言。參數只用於目前的視窗工作階段，已儲存的語言偏好維持原樣。

- **PopClip** — 直接選取下方 4 行片段（或下載 [Seven.popcliptxt](Tools/Seven.popcliptxt)），在 PopClip 中選擇安裝擴充功能。擴充功能會將選取的文字做 URL 編碼後傳給 Seven。 [PopClip](https://www.popclip.app/dev/url-actions)

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — 在 Raycast 中開啟 Create Quicklink，使用 `seven://ocr` 啟動截圖 OCR，或用 `seven://translate?text={argument name="Text"}` 在 Raycast 輸入要翻譯的文字。 [Raycast Quicklinks](https://manual.raycast.com/quicklinks)
- **捷徑** — 加入「打開 URL」動作並填入上表中的任一 `seven://` 連結即可呼叫。

在終端機執行以下範例。使用 `--variant <name>` 建置的試用版本使用 `seven-<name>://`。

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

Seven 會自動檢查更新。你也可以在「設定 → 關於」手動檢查，或開啟「自動下載並安裝」。已簽名並公證的版本列於更新來源（[Apple 晶片](appcast-arm64.xml)、[Intel](appcast-x86_64.xml)、[舊版通用](appcast.xml)）。

首次開啟 Seven 時，可以先設定權限和開機啟動，也可以直接按「繼續」。在「快速開始」查看翻譯、截圖、錄影和文字辨識的常用快速鍵。按「完成」後，從選單列開啟 Seven。

跨 App 劃詞、「翻譯並替換」與智慧選取需要**輔助使用**權限；截圖、長截圖、錄影、截圖翻譯與截圖 OCR 需要**螢幕錄影**權限。允許輔助使用後，框選時會自動辨識控制項。未授權時仍可手動框選或選擇整個視窗。

## 隱私

- **當機與診斷資訊不自動上傳** —— Seven 不內建任何當機回報服務。遇到問題時可在「設定 → 關於」匯出診斷資訊壓縮檔（版本與系統資訊、近期執行記錄和當機摘要），由你決定是否傳給開發者。匯出內容不包含原文、譯文、剪貼簿、OCR 內容、截圖、視窗標題、API Key 及含本機使用者名稱的路徑，你自行新增的服務網域記為 `custom`。Seven 意外結束後，若下次啟動時找到對應的系統當機報告，會提示一次匯出。
- **憑證留在本機** —— API Key 依服務實例儲存在本機檔案（目錄權限 `0700`，檔案權限 `0600`），匯出內容與記錄檔均不包含金鑰。
- **本機 OCR 與按需連線** —— 初次辨識與靜默 OCR 始終由 Apple Vision 於裝置本機完成；僅在你主動選擇遠端 AI 視覺辨識服務或重新辨識時，目前圖片才會傳送至所選端點。使用線上翻譯時，文本會傳送至你所選的服務。若本機語種判斷不確定，所選的線上偵測服務（預設為有道）最多可能收到 500 字元的翻譯輸入，亦可在設定中改為僅使用本機辨識。語音合成預設使用有道，僅在你主動點擊朗讀時發出請求。
- **技術診斷** —— 本機執行記錄僅保存技術事件、耗時、像素尺寸等指標，不記錄原文、譯文、剪貼簿或 OCR 內容、影像、視窗標題與憑證，只在你匯出診斷資訊時離開本機。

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
